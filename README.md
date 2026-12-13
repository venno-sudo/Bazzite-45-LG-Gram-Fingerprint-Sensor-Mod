This script will replace the Elan fingerprint sensor ID (04f3:0ca3) in the libfprint table with the ID of the sensor used in LG Gram 16 laptop (04f3:0ca2). They both use the same driver and it works as well as these cheap readers can.

This works on the latest Bazzite 45 version and will survive reboots and minor updates, but not major rpm ostree updates. You will have to rerun the script and re-enroll fingerprint.

I place mine in the user directory in a folder labelled 'bin' and make it executable, run with sudo. 

The script was created with the help of Lumo AI and used the following github repo's and discussions as a starting point:

https://github.com/omacom/omarchy/discussions/5191

https://github.com/navycrow/elan-fingerprint-linux#bazzite-and-other-fedora-atomic--immutable-systems
