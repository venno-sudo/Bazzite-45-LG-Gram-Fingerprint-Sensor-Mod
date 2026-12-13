#!/usr/bin/env bash
# ============================================================
# re-patch-elan.sh — re-apply the ELAN 04f3:0ca2 libfprint patch
#
# Run this after a Bazzite major update / rebase IF the
# fingerprint reader stops working ("No devices available").
#
# What it does:
#   1. Copies the current stock libfprint from /usr/lib64
#   2. Binary-patches the USB ID table entry 0ca3 -> 0ca2
#   3. Installs it into the target dir and fixes the soname symlink
#   4. Restores SELinux labels (no-ops if SELinux is disabled)
#   5. Restarts fprintd and verifies the sensor is visible
#
# Usage:
#   sudo ./re-patch-elan.sh            # default target: /usr/local/lib64
#   sudo ./re-patch-elan.sh /var/lib/fprintd-elan   # custom target
#
# Requires: the fprintd systemd drop-in
#   (/etc/systemd/system/fprintd.service.d/override.conf)
# to point LD_LIBRARY_PATH at the same TARGET_DIR.
# ============================================================
set -euo pipefail

SRC="/usr/lib64/libfprint-2.so.2.0.0"
TARGET_DIR="${1:-/usr/local/lib64}"
TARGET_SO="$TARGET_DIR/libfprint-2.so.2.0.0"

msg()  { printf '%s\n' "==> $*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# --- Preconditions -----------------------------------------------------------
[[ $EUID -eq 0 ]] || fail "Run with sudo: sudo ./re-patch-elan.sh"
[[ -f "$SRC" ]]   || fail "Stock library not found at $SRC — did the libfprint package path change?"

command -v python3 >/dev/null || fail "python3 not found"
command -v systemctl >/dev/null || fail "systemctl not found"

mkdir -p "$TARGET_DIR"

# --- Skip if target already matches what we'd produce ------------------------
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
cp "$SRC" "$TMP"

if cmp -s "$SRC" "$TARGET_SO" 2>/dev/null; then
    msg "Target is identical to stock — applying patch."
elif python3 - "$TARGET_SO" <<'PYEOF' 2>/dev/null
import struct, sys
data = open(sys.argv[1], 'rb').read()
sys.exit(0 if struct.pack('<II', 0x0ca2, 0x04f3) in data else 1)
PYEOF
then
    msg "Target already patched for 0ca2 — nothing to do."
    msg "If the reader still fails, check the fprintd drop-in and journal."
    exit 0
else
    msg "Re-patching from current stock library."
fi

# --- Patch -------------------------------------------------------------------
msg "Patching $TMP (0ca3 -> 0ca2) ..."
python3 - "$TMP" <<'PYEOF'
import struct, sys
path = sys.argv[1]
data = bytearray(open(path, 'rb').read())
target = struct.pack('<II', 0x0ca3, 0x04f3)      # pid, vid of supported entry

idxs, i = [], data.find(target)
while i != -1:
    idxs.append(i)
    i = data.find(target, i + 1)

if not idxs:
    sys.exit("0ca3 entry not found — libfprint ID table layout changed. "
             "Investigate manually before forcing anything.")

for idx in idxs:
    data[idx:idx + 4] = struct.pack('<I', 0x0ca2)
    print(f"    patched occurrence at offset 0x{idx:x}")

open(path, 'wb').write(data)
print("    patch OK")
PYEOF

# --- Install -----------------------------------------------------------------
install -m 0755 "$TMP" "$TARGET_SO"
ln -sf libfprint-2.so.2.0.0 "$TARGET_DIR/libfprint-2.so.2"
msg "Installed: $TARGET_SO (+ soname symlink)"

# --- SELinux labels ----------------------------------------------------------
if command -v getenforce >/dev/null && [[ "$(getenforce)" != "Disabled" ]]; then
    if command -v restorecon >/dev/null; then
        restorecon -Rv "$TARGET_DIR" >/dev/null || true
        msg "SELinux labels restored on $TARGET_DIR"
    else
        msg "WARNING: SELinux is enforcing but restorecon is missing."
        msg "         If fprintd then falls back to the stock library,"
        msg "         install policycoreutils and re-run: restorecon -Rv $TARGET_DIR"
    fi
fi

# --- Drop-in sanity check ----------------------------------------------------
DROPIN="/etc/systemd/system/fprintd.service.d/override.conf"
if [[ -f "$DROPIN" ]]; then
    if grep -q "LD_LIBRARY_PATH=$TARGET_DIR" "$DROPIN"; then
        msg "Drop-in points at $TARGET_DIR — good."
    else
        msg "WARNING: $DROPIN does not mention $TARGET_DIR."
        msg "         Run 'sudo systemctl edit fprintd' and set:"
        msg "           Environment=LD_LIBRARY_PATH=$TARGET_DIR"
    fi
else
    msg "WARNING: no drop-in found at $DROPIN."
    msg "         Create one with 'sudo systemctl edit fprintd':"
    msg "           [Service]"
    msg "           Environment=LD_LIBRARY_PATH=$TARGET_DIR"
fi

# --- Restart & verify --------------------------------------------------------
msg "Restarting fprintd ..."
systemctl restart fprintd
sleep 2

if fprintd-list root >/dev/null 2>&1 || fprintd-list "${SUDO_USER:-$USER}" 2>&1 | grep -qi "no devices"; then
    :
fi

if fprintd-list "${SUDO_USER:-$USER}" 2>&1 | grep -qi "no devices available"; then
    msg "fprintd still reports no devices — check:"
    msg "  journalctl -u fprintd -b --no-pager | tail -20"
    exit 1
fi

msg "Done. Sensor is visible to fprintd."
msg "Existing enrollments live on the device/user DB and survive this patch."
