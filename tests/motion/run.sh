#!/usr/bin/env bash
# Motion on the Mac, as a small Mac Catalyst app: the real tweak against a
# stand-in Home Screen (pages and a dock).
set -euo pipefail
cd "$(dirname "$0")"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SDK="$(xcrun --sdk macosx --show-sdk-path)"
CC=(xcrun --sdk macosx clang -target "$(uname -m)-apple-ios18.0-macabi" -g)
OBJC=(-fobjc-arc -iframework "$SDK/System/iOSSupport/System/Library/Frameworks"
    -Wno-objc-method-access -Wno-nullability-completeness -Wno-deprecated-declarations
    -framework UIKit -framework QuartzCore -framework Foundation -framework CoreGraphics)
T=../../Cyanide/tweaks
app="$TMP/motion.app/Contents"
mkdir -p "$app/MacOS"
"${CC[@]}" -O1 test_motion.m "$T/motion.m" "${OBJC[@]}" -o "$app/MacOS/t"
cat > "$TMP/motion.app/Contents/Info.plist" <<P
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.motion.test</string><key>CFBundleExecutable</key><string>t</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleName</key><string>MotionTest</string><key>UIDeviceFamily</key><array><integer>2</integer><integer>6</integer></array><key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><true/></dict></dict></plist>
P
codesign -fs - "$TMP/motion.app" 2>/dev/null
# Zombies: an object used after it was freed fails here instead of by chance.
NSZombieEnabled=YES "$app/MacOS/t"
