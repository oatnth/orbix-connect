#!/bin/bash
set -e
cd "$(dirname "$0")"   # run from anywhere

APP="build/Orbix Connect.app"
DIST_DIR="dist"
ZIP="$DIST_DIR/OrbixConnect.zip"
NOTE="$DIST_DIR/INSTALL-on-another-Mac.txt"

[ -d "$APP" ] || { echo "build it first: ./build.sh"; exit 1; }

echo "binary: $(lipo -info "$APP/Contents/MacOS/OrbixConnect" | sed 's/.*: //')"

mkdir -p "$DIST_DIR"
rm -f "$ZIP"
# ditto, not zip: it keeps the bundle's symlinks, permissions and the signature
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

cat > "$NOTE" <<'TXT'
Orbix Connect — installing on another Mac
=========================================

1. Unzip OrbixConnect.zip and drag Orbix Connect.app into /Applications.

2. Open Terminal and run:

       xattr -dr com.apple.quarantine "/Applications/Orbix Connect.app"

   The app is signed ad-hoc rather than with an Apple Developer ID. macOS marks
   anything that arrives from another machine — AirDrop, a download, a USB stick
   — with a quarantine flag, and refuses to launch an ad-hoc signed app that
   carries it, usually with "Orbix Connect is damaged and can't be opened". That
   message is about the flag, not about the app. The command above removes it.

3. Open Orbix Connect.

   - If openconnect is missing, the app says so and offers to copy
     `brew install openconnect` for you. Run it, then quit Orbix Connect and open it
     again.
   - It then asks for your login password once, to install its privileged
     helper. That is per-machine: the sudoers rule names whoever is logged in
     on that Mac.

4. Add a profile under Settings…

Notifications
-------------
- On first launch macOS asks whether Orbix Connect may send notifications. On newer
  macOS that question itself arrives as a small banner in the corner — click
  Options → Allow. If it was missed or declined, the menu shows
  "Turn On Notifications…", which opens the right page in System Settings.

- If a banner shows a blank or wrong icon, macOS is using an icon it cached for
  another copy of the app. Keep only one Orbix Connect.app on the Mac (check Downloads,
  empty the Trash), then run:

      /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/Orbix Connect.app"
      killall NotificationCenter

To remove everything later: Settings… → Advanced → Uninstall…
TXT

echo
echo "built:"
echo "  $(pwd)/$ZIP"
echo "  $(pwd)/$NOTE"
echo
echo "on the other Mac, after dragging the app into /Applications:"
echo "  xattr -dr com.apple.quarantine \"/Applications/Orbix Connect.app\""
