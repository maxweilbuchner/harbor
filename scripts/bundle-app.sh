#!/bin/sh
# Builds build/app/Harbor.app (release), signs it with the Developer ID identity under the hardened runtime,
# and verifies the signature. Notarize afterwards with scripts/notarize.sh.
#
#   scripts/bundle-app.sh            # sign with "Developer ID Application"
#   SIGN_IDENTITY=- scripts/bundle-app.sh   # ad-hoc (local testing only)
#   SIGN_IDENTITY=<SHA-1> scripts/bundle-app.sh   # one certificate of several (scripts/sign-runtime.sh reads it too)
#   HARBOR_RUNTIME_MANIFEST_URL=http://127.0.0.1:8765/runtime.json scripts/bundle-app.sh   # test server
#   HARBOR_UPDATE_FEED_URL=http://127.0.0.1:8765/appcast.xml HARBOR_UPDATE_TEST=1 scripts/bundle-app.sh   # update test
# Test servers and the update-test flag are written into this bundle's Info.plist. The app itself reads no such
# settings from its environment in release builds, and scripts/release-app.sh --publish refuses a test bundle.
set -eu
cd "$(dirname "$0")/.."
. scripts/versions.env
VERSION="${HARBOR_VERSION:-0.1.0}"
BUILD="${HARBOR_BUILD:-$(git rev-list --count HEAD)}"
IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
# Exactly one certificate may match: with a renewed certificate beside the old one, codesign calls the bare name
# ambiguous. SIGN_IDENTITY then takes the SHA-1 of the one to use (security find-identity -v -p codesigning).
if [ "$IDENTITY" != "-" ]; then
  n=$(security find-identity -v -p codesigning | grep -cF "$IDENTITY" || true)
  [ "$n" -eq 1 ] || { echo "bundle-app: $n certificates in the keychain match \"$IDENTITY\"; set SIGN_IDENTITY (docs/RELEASING.md)" >&2; exit 1; }
fi
BUNDLE_ID="io.github.maxweilbuchner.harbor"
# Published by scripts/publish-runtime.sh; override to test against another server.
RUNTIME_MANIFEST_URL="${HARBOR_RUNTIME_MANIFEST_URL:-https://github.com/maxweilbuchner/harbor/releases/download/runtime/runtime.json}"
# Sparkle appcast, committed in the public repo (scripts/release-app.sh updates it).
UPDATE_FEED_URL="${HARBOR_UPDATE_FEED_URL:-https://raw.githubusercontent.com/maxweilbuchner/harbor/main/updates/appcast.xml}"
if [ -z "${DEVELOPER_DIR:-}" ]; then export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; fi

# Native build system: the default one records the deployment target as the SDK version (see scripts/check.sh).
# (Not piped into grep directly: that would report grep's status and bundle a stale binary after a failed build.)
log=$(mktemp)
for product in Harbor harbor-signin; do
  if ! swift build -c release --build-system native --product "$product" > "$log" 2>&1; then
    grep -v "has been deprecated" "$log" >&2; rm -f "$log"; echo "bundle-app: build failed" >&2; exit 1
  fi
  grep -v "has been deprecated" "$log" || true
done
rm -f "$log"
BIN="$(swift build -c release --build-system native --show-bin-path 2>/dev/null)/Harbor"

APP=build/app/Harbor.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Harbor"
# Sparkle (app updates): SwiftPM links it via @loader_path; a bundle keeps frameworks in Contents/Frameworks.
mkdir -p "$APP/Contents/Frameworks"
ditto "$(dirname "$BIN")/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Harbor"
cp THIRD_PARTY_NOTICES.md LICENSE "$APP/Contents/Resources/"   # Harbor's own licence (GPL-3.0) and the notices
# Harbor's sentences (Sources/HarborKit/Resources/en.lproj), as SwiftPM compiled them: in the app's own Resources,
# where SwiftUI looks its texts up and HarborKit looks first (Strings.bundle). A missing table stops the build.
ditto "$(dirname "$BIN")/Harbor_HarborKit.bundle/en.lproj" "$APP/Contents/Resources/en.lproj"
[ -s "$APP/Contents/Resources/en.lproj/Localizable.strings" ] && [ -s "$APP/Contents/Resources/en.lproj/Localizable.stringsdict" ] \
  || { echo "bundle-app: the strings table is missing from the build" >&2; exit 1; }
# Sparkle's licence (MIT; the file also holds those of the code Sparkle embeds), out of the release SwiftPM took
# the framework from. A missing file stops the build.
mkdir -p "$APP/Contents/Resources/licenses/sparkle"
cp "$(dirname "$BIN")/../../artifacts/sparkle/Sparkle/LICENSE" "$APP/Contents/Resources/licenses/sparkle/"
# App icon: Design/Harbor.icon (the Icon Composer source) compiled into Assets.car; CFBundleIconName below names it.
# actool also writes a 256px Harbor.icns for older systems. Harbor needs macOS 26, so that one isn't bundled.
ICON_OUT=$(mktemp -d)
xcrun actool Design/Harbor.icon --compile "$ICON_OUT" --app-icon Harbor --platform macosx --target-device mac \
  --minimum-deployment-target 26.0 --output-partial-info-plist "$ICON_OUT/partial.plist" >/dev/null
[ -f "$ICON_OUT/Assets.car" ] || { echo "bundle-app: the app icon didn't compile" >&2; exit 1; }
cp "$ICON_OUT/Assets.car" "$APP/Contents/Resources/"; rm -rf "$ICON_OUT"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleName</key><string>Harbor</string>
  <key>CFBundleDisplayName</key><string>Harbor</string>
  <key>CFBundleExecutable</key><string>Harbor</string>
  <key>CFBundleIconName</key><string>Harbor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Free, non-commercial software. See THIRD_PARTY_NOTICES.md.</string>
  <key>HarborRuntimePublicKey</key><string>$(cat scripts/runtime-signing.pub)</string>
$( [ -f scripts/pilot-signing.pub ] && echo "  <key>HarborPilotPublicKey</key><string>$(cat scripts/pilot-signing.pub)</string>" )
  <key>HarborRuntimeManifestURL</key><string>$RUNTIME_MANIFEST_URL</string>
  <key>SUFeedURL</key><string>$UPDATE_FEED_URL</string>
  <key>SUPublicEDKey</key><string>$(cat scripts/sparkle-public.key)</string>
  <key>SUEnableAutomaticChecks</key><true/>
$( [ -n "${HARBOR_UPDATE_TEST:-}" ] && echo '  <key>HarborUpdateTest</key><true/>' )
$( [ -n "${RUNTIME_MIN_SEQUENCE:-}" ] && echo "  <key>HarborMinimumRuntimeSequence</key><integer>$RUNTIME_MIN_SEQUENCE</integer>" )
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>$BUNDLE_ID</string>
    <key>CFBundleURLSchemes</key><array><string>harbor</string></array>
  </dict></array>
</dict>
</plist>
EOF
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# The Microsoft sign-in helper (issue #97; Sources/harbor-signin), as an app of its own inside Harbor.app: while
# its window is open it is "Harbor" with Harbor's icon in the Dock, and it has Harbor's sentences in its Resources.
HELPER="$APP/Contents/Helpers/Harbor Sign-In.app"
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
cp "$(dirname "$BIN")/harbor-signin" "$HELPER/Contents/MacOS/"
ditto "$APP/Contents/Resources/en.lproj" "$HELPER/Contents/Resources/en.lproj"
cp "$APP/Contents/Resources/Assets.car" "$HELPER/Contents/Resources/"
cat > "$HELPER/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID.signin</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleName</key><string>Harbor</string>
  <key>CFBundleDisplayName</key><string>Harbor</string>
  <key>CFBundleExecutable</key><string>harbor-signin</string>
  <key>CFBundleIconName</key><string>Harbor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
plutil -lint "$HELPER/Contents/Info.plist" >/dev/null

# Hardened runtime, secure timestamp. Harbor spawns Wine as separate processes, so it needs no
# JIT/unsigned-memory/library-validation exceptions itself.
# Ad-hoc builds (local testing) skip the hardened runtime: its library validation rejects an ad-hoc
# Sparkle.framework ("different Team IDs") and the app dies at launch.
if [ "$IDENTITY" = "-" ]; then
  sign() { codesign --force --sign - "$@"; }
else
  sign() { codesign --force --options runtime --timestamp --sign "$IDENTITY" "$@"; }
fi
# Sparkle's helpers first, innermost out, as Sparkle's documentation prescribes (no --deep).
FW="$APP/Contents/Frameworks/Sparkle.framework"
sign "$FW/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$FW/Versions/B/XPCServices/Downloader.xpc"
sign "$FW/Versions/B/Autoupdate"
sign "$FW/Versions/B/Updater.app"
sign "$FW"
sign "$HELPER"
sign "$APP"
codesign --verify --deep --strict --verbose=2 "$APP" || { echo "bundle-app: signature verification failed" >&2; exit 1; }
codesign -dv "$APP" 2>&1 | grep -E 'Identifier|flags|TeamIdentifier' | sed -E 's/TeamIdentifier=.*/TeamIdentifier=(set)/'
echo "bundle-app: $APP ($VERSION build $BUILD)"
