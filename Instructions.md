# Work Instruction — ELAN Fingerprint Reader (04f3:0ca2) on Bazzite

**Applies to:** Bazzite (Fedora Atomic / immutable) on hardware with an ELAN ARM-M4 fingerprint sensor reporting USB ID `04f3:0ca2` (verified: LG Gram).
**Verified environment:** Bazzite 45, `fprintd-1.94.5`, `libfprint-1.94.100`, patch offset `0x26ee0`.
**Companion file:** `re-patch-elan.sh` (maintenance script, covers steps 4–6 automatically).

---

## Background

Stock `libfprint` does not list `04f3:0ca2`, but it fully supports the protocol-identical `04f3:0ca3`. The fix is to copy the stock library, binary-patch the USB ID table entry `0ca3 → 0ca2`, and point `fprintd` at the patched copy via `LD_LIBRARY_PATH`. Because Bazzite's `/usr` is immutable, the patched library lives in `/usr/local/lib64` (backed by `/var/usrlocal`), and the environment variable is injected with a systemd drop-in in `/etc`. Both locations persist across updates and reboots.

This approach replaces the older navycrow `bazzite-install.sh` method (compile elanmoc2 in Distrobox), which no longer works reliably on Bazzite 45.

---

## Procedure (fresh install)

### Step 1 — Verify the sensor is present

```bash
lsusb | grep -i 04f3
```

**Expected:** a line containing `04f3:0ca2`.
**If absent:** stop — wrong hardware/USB ID; this WI does not apply.

### Step 2 — Verify fprintd and libfprint are installed

```bash
rpm -q fprintd libfprint
ls -l /usr/lib64/libfprint-2.so.2.0.0
```

**Expected (Bazzite 45):** `fprintd-1.94.5-6.fc45.x86_64` and `libfprint-1.94.100-1.fc45.x86_64`; the `.so` file exists. (The `Jan 1 1970` timestamp is normal on ostree systems.)

**If missing:**

```bash
sudo rpm-ostree install fprintd fprintd-pam
sudo systemctl reboot
```

Re-run this step's checks after reboot.

### Step 3 — Establish the service override (drop-in)

Create a systemd drop-in so `fprintd` searches `/usr/local/lib64` first:

```bash
sudo systemctl edit fprintd
```

Enter exactly:

```ini
[Service]
Environment=LD_LIBRARY_PATH=/usr/local/lib64
```

Save and exit, then confirm:

```bash
sudo systemctl show fprintd -p Environment
```

**Expected:** `Environment=LD_LIBRARY_PATH=/usr/local/lib64`

Non-interactive alternative:

```bash
sudo mkdir -p /etc/systemd/system/fprintd.service.d
sudo tee /etc/systemd/system/fprintd.service.d/override.conf > /dev/null <<'EOF'
[Service]
Environment=LD_LIBRARY_PATH=/usr/local/lib64
EOF
```

### Step 4 — Build and install the patched library

Run the companion script (it creates the directory, copies the current stock library, patches `0ca3 → 0ca2`, installs to `/usr/local/lib64` with the correct soname symlink, restores SELinux labels, restarts fprintd, and verifies the sensor):

```bash
sudo /path/to/re-patch-elan.sh
```

**Expected output ends with:** `Done. Sensor is visible to fprintd.`
**Known-good patch offset on libfprint 1.94.100:** `0x26ee0`.

**If the script aborts with "0ca3 entry not found":** the stock libfprint's ID-table layout has changed — do not guess offsets. Refer to the reference implementation (github.com/omacom/omarchy discussion #5191) for the manual table-scan method.

**If the script warns that `override.conf` does not mention `/usr/local/lib64`:** Step 3 was skipped or uses a different path — fix the drop-in and re-run.

### Step 5 — Verify the patched library is actually loaded

`fprintd` is D-Bus-activated and short-lived (~30 s), so trigger and inspect in one command:

```bash
fprintd-list $USER & sleep 0.7; sudo grep libfprint /proc/$(pgrep -x fprintd)/maps | head -1
```

**Expected:** a path under `/var/usrlocal/lib64` (Bazzite's representation of `/usr/local/lib64`) — **not** `/usr/lib64`. A `/usr/lib64` path means SELinux or the drop-in is defeating the override; see Troubleshooting.

### Step 6 — Enroll a fingerprint

Always enroll from the CLI. The KDE System Settings fingerprint module has crashed during enrollment on this platform; the CLI is equally valid to PAM.

```bash
fprintd-delete $USER 2>/dev/null      # clear stale state; prevents PrintsNotDeletedFromDevice
fprintd-enroll -f right-index-finger
```

Place and lift the finger slowly and fully each time until `enroll-completed`. Additional fingers: repeat with `-f left-index-finger`, `right-middle-finger`, etc. Verify with `fprintd-list $USER`.

**If enrollment fails with `AlreadyInUse`:** a crashed GUI left a stuck claim — `sudo systemctl restart fprintd`, wait 2 s, retry.

### Step 7 — Enable fingerprint authentication in PAM

```bash
sudo authselect enable-feature with-fingerprint
sudo authselect apply-changes
```

### Step 8 — Test

1. Lock screen: **Meta+L** (Meta = Windows key) → unlock with the reader
2. `sudo ls` in a terminal → fingerprint prompt/auth
3. Optional: System Settings → Users shows the enrolled print (display only)

---

## Maintenance

All of the above survives reboots and normal updates. Only a change to the **stock libfprint package** invalidates the patch.

**Routine check after any major update/rebase:** `fprintd-list $USER`

- Works → nothing to do.
- `No devices available` → `sudo /path/to/re-patch-elan.sh`

Existing enrollments survive re-patching; re-enrollment is not required.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `No devices available`, maps shows `/usr/lib64/libfprint` | SELinux denies fprintd reading the patched library (`avc: denied { read } ... var_lib_t` or wrong label) | `sudo restorecon -Rv /usr/local/lib64`, restart fprintd |
| `No devices available`, maps shows `/usr/lib64/libfprint`, no AVCs | Drop-in not applied | Check `sudo systemctl show fprintd -p Environment`; recreate Step 3 |
| `No devices available`, maps shows `/var/usrlocal/lib64` | Patch not effective in loaded copy | Re-run script; verify offset output |
| `AlreadyInUse` on enroll | Stuck claim from crashed GUI | `sudo systemctl restart fprintd`, wait, retry |
| System Settings crashes during enrollment | Known KDE KCM issue | Use CLI enrollment (Step 6) |
| Script: "0ca3 entry not found" | libfprint ID-table layout changed in an update | Manual table scan per reference; do not guess |
| Login broken after changes | Enrollment/PAM mismatch | See recovery: delete prints with `sudo fprintd-delete $USER` |

**Diagnostic collection when stuck:**

```bash
sudo ausearch -m avc -ts recent | grep -i fprint
journalctl -u fprintd -b --no-pager | tail -20
fprintd-list $USER & sleep 0.7; sudo grep libfprint /proc/$(pgrep -x fprintd)/maps | head -1
getenforce
```

---

## Appendix A — Fully manual procedure (no script required)

Use this if the `re-patch-elan.sh` script is unavailable, cannot be transferred to
the target machine, or if auditing the exact operations performed is required.
Steps A1–A3 correspond to Step 3 of the main procedure (unchanged, repeated here for
completeness); A4–A6 replicate everything the script does, in the same order.

### A1 — Verify the sensor

Same as main Step 1: `lsusb | grep -i 04f3` must show `04f3:0ca2`.

### A2 — Create the target directory and copy the stock library

```bash
sudo mkdir -p /usr/local/lib64
sudo cp /usr/lib64/libfprint-2.so.2.0.0 /usr/local/lib64/
sudo ln -sf libfprint-2.so.2.0.0 /usr/local/lib64/libfprint-2.so.2
```

Notes:
- The symlink is mandatory: `fprintd` links against the soname `libfprint-2.so.2`,
  and the dynamic linker must find that exact name in `LD_LIBRARY_PATH`.
- `/usr/local/lib64` is writable on Bazzite (backed by `/var/usrlocal`) and persists
  across updates and reboots.

### A3 — Create the systemd drop-in

Identical to main Step 3 (either the interactive or non-interactive variant).
The drop-in must exist before the first fprintd restart, otherwise the daemon will
silently fall back to the stock `/usr/lib64` library.

### A4 — Patch the library

Patch every occurrence of the `0ca3`/`04f3` pair in the copied file:

```bash
sudo python3 - <<'EOF'
import struct
path = '/usr/local/lib64/libfprint-2.so.2.0.0'
data = bytearray(open(path, 'rb').read())
target = struct.pack('<II', 0x0ca3, 0x04f3)   # pid, vid of the supported entry
idxs, i = [], data.find(target)
while i != -1:
    idxs.append(i)
    i = data.find(target, i + 1)
if not idxs:
    raise SystemExit('0ca3 entry not found — libfprint ID table layout changed?')
for idx in idxs:
    data[idx:idx + 4] = struct.pack('<I', 0x0ca2)
    print(f'patched occurrence at offset 0x{idx:x}')
open(path, 'wb').write(data)
print('Patched to 0ca2.')
EOF
```

**Expected:** one occurrence (offset `0x26ee0` on libfprint 1.94.100) and
`Patched to 0ca2.`
**If "entry not found":** stop; do not guess offsets. Use the manual table-scan
method from the reference implementation (github.com/omacom/omarchy discussion
#5191): locate the table by searching for the first known entry (`0c7d`/`04f3`);
entries sit 32 bytes apart as `{uint32 pid, uint32 vid, uint64 driver_data}`.

### A5 — Restore SELinux labels

Skip only if `getenforce` reports `Disabled`.

```bash
sudo restorecon -Rv /usr/local/lib64
```

**If `restorecon` is missing:** `sudo rpm-ostree install policycoreutils` (requires
reboot), then re-run. Omitting this step causes the loader to silently skip the
patched library — the most time-consuming fault encountered on this platform.

### A6 — Apply, restart, and verify

```bash
sudo systemctl daemon-reload
sudo systemctl restart fprintd
sudo systemctl show fprintd -p Environment    # expect LD_LIBRARY_PATH=/usr/local/lib64
fprintd-list $USER                            # expect a device, not "No devices available"
fprintd-list $USER & sleep 0.7; sudo grep libfprint /proc/$(pgrep -x fprintd)/maps | head -1
                                              # expect a /var/usrlocal/lib64 path
```

On success, continue from main **Step 6 (Enroll)** — the procedures converge there.

### Manual-procedure pitfall checklist

These are the failure modes specific to performing the steps by hand; the script
automates all of them:

- Symlink missing or named wrong (`libfprint-2.so.2` exactly, pointing at the
  patched file) → loader falls back to stock
- Patch applied to the stock file in `/usr/lib64` instead of the copy (will be
  reverted by the next ostree deployment; also impossible on immutable `/usr`)
- Only one of several ID-table occurrences patched (the script patches all)
- Drop-in created after the first fprintd restart, then forgotten — environment
  shows correct value later but a stale daemon is still running
- SELinux labels skipped → silent fallback to `/usr/lib64`, no explicit error
- Forgetting `daemon-reload` after creating the drop-in manually

---

## Rollback / removal

```bash
sudo rm /etc/systemd/system/fprintd.service.d/override.conf
sudo systemctl daemon-reload
sudo rm -rf /usr/local/lib64/libfprint-2.so.2*
sudo fprintd-delete $USER
sudo systemctl restart fprintd
```
