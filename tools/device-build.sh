#!/bin/bash
# Release build signed for the phone. Runs on the Mac, over SSH.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:$HOME/dev/bin:$PATH"
source ~/.appstoreconnect/asc.env
mkdir -p artifacts
xcodegen generate --quiet
sudo -n launchctl asuser "$(id -u)" sudo -n -u "$USER" \
  xcodebuild -project PiCompanion.xcodeproj -scheme PiCompanion -configuration Release \
  -destination generic/platform=iOS -derivedDataPath "$PWD/.build/device" \
  -allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  build > artifacts/device-build.log 2>&1 || { grep -E "error:|BUILD FAILED" artifacts/device-build.log | head -40; exit 1; }
APP="$PWD/.build/device/Build/Products/Release-iphoneos/PiCompanion.app"
codesign --verify --deep --strict "$APP"
security cms -D -i "$APP/embedded.mobileprovision" > /tmp/pi5c-profile.plist 2>/dev/null
echo "bundle   $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist") $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist"))"
echo "profile  $(/usr/libexec/PlistBuddy -c 'Print :Name' /tmp/pi5c-profile.plist) expires $(/usr/libexec/PlistBuddy -c 'Print :ExpirationDate' /tmp/pi5c-profile.plist)"
echo "phone    $(grep -c "$(cat .phone-udid 2>/dev/null || echo none)" /tmp/pi5c-profile.plist) match"
du -sh "$APP" | cut -f1 | sed 's/^/size     /'
