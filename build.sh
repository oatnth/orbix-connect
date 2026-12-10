#!/bin/bash
set -e
cd "$(dirname "$0")"   # run from anywhere

APP_NAME="OrbixConnect"          # executable name: no spaces
DISPLAY_NAME="Orbix Connect"
BUILD_DIR="build"
APP="$BUILD_DIR/$DISPLAY_NAME.app"
# saved profiles, Settings and the notification permission are tied to this
BUNDLE_ID="com.oatnth.orbix-connect"
ARCH="$(uname -m)"
# a new build number every time, so macOS drops the icon it cached for older builds
BUILD_NUMBER="$(date +%Y%m%d%H%M%S)"

SOURCES=(
    Sources/App/Util.swift
    Sources/VPN/Profile.swift
    Sources/VPN/VPN.swift
    Sources/App/Setup.swift
    Sources/App/LoginItem.swift
    Sources/Settings/SettingsWindow.swift
    Sources/Settings/ProfilesPane.swift
    Sources/Settings/GeneralPane.swift
    Sources/Settings/AdvancedPane.swift
    Sources/App/main.swift
)

for f in "${SOURCES[@]}"; do
    [ -f "$f" ] || { echo "missing source file: $f"; exit 1; }
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>               <string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key>        <string>$DISPLAY_NAME</string>
    <key>CFBundleIdentifier</key>         <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>         <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>        <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>1.0</string>
    <key>CFBundleVersion</key>            <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>     <string>13.0</string>
    <key>LSUIElement</key>                <true/>
    <key>NSHighResolutionCapable</key>    <true/>
</dict>
</plist>
PLIST

if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" \
        "$APP/Contents/Info.plist" >/dev/null
    echo "icon: AppIcon.icns"
fi

# the privileged helper ships inside the bundle; the app installs it on first run
cp Helper/orbix-connect-runner.sh "$APP/Contents/Resources/"
chmod 755 "$APP/Contents/Resources/orbix-connect-runner.sh"
echo "helper: orbix-connect-runner.sh"

# menu bar icons: vector PDFs (plus any PNGs, if they ever come back)
shopt -s nullglob
ICONS=(Resources/MenuBar/*.pdf Resources/MenuBar/*.png)
shopt -u nullglob
if [ ${#ICONS[@]} -gt 0 ]; then
    cp "${ICONS[@]}" "$APP/Contents/Resources/"
    echo "menu bar icons: ${#ICONS[@]} files"
else
    echo "warning: no menu bar icons in Resources/MenuBar/ - the app will fall back to SF Symbols"
fi

# Build every slice we can, so the app also runs on the other kind of Mac.
# The macOS SDK is universal, so an Apple silicon machine can still emit x86_64
# and vice versa; if a slice will not build we just drop it.
echo "compiling ..."
WORK="$(mktemp -d)"
SLICES=()
for slice in arm64 x86_64; do
    if swiftc -O \
        -target "${slice}-apple-macos13.0" \
        -framework Cocoa \
        -framework ServiceManagement \
        -o "$WORK/$APP_NAME.$slice" \
        "${SOURCES[@]}" 2>"$WORK/$slice.log"; then
        SLICES+=("$WORK/$APP_NAME.$slice")
        echo "  $slice ok"
    else
        echo "  $slice skipped:"
        sed 's/^/    /' "$WORK/$slice.log" | tail -5
    fi
done

if [ ${#SLICES[@]} -eq 0 ]; then
    echo "nothing compiled - see the errors above"
    exit 1
fi

lipo -create -output "$APP/Contents/MacOS/$APP_NAME" "${SLICES[@]}"
rm -rf "$WORK"
echo "binary: $(lipo -info "$APP/Contents/MacOS/$APP_NAME" | sed 's/.*: //')"

# Ad-hoc signature. Enough for this Mac; another Mac also needs the quarantine
# flag cleared, which is what dist.sh explains.
codesign --force --sign - "$APP" 2>/dev/null || true

# tell Launch Services about this copy now, rather than whenever it next looks
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [ -x "$LSREGISTER" ]; then "$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true; fi
echo "build: $BUILD_NUMBER"

echo
echo "built: $(pwd)/$APP"
echo
echo "next:"
echo "  open \"$APP\"      # first launch finishes its own setup"
echo
echo "to put it on another Mac: ./dist.sh"
