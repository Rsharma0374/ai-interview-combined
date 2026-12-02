#!/usr/bin/env bash
# Builds the app and wraps it in a signed .app bundle at "build/AI Interview Assistant.app".
#
#   ./scripts/build-app.sh                  # release build, ad-hoc signed
#   ./scripts/build-app.sh --debug          # debug build (faster to compile)
#   SIGN_IDENTITY="Apple Development: …" ./scripts/build-app.sh   # sign with your certificate
#   SANDBOX=0 ./scripts/build-app.sh        # sign without the App Sandbox entitlements
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=release
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --release) CONFIG=release ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

APP_NAME="AI Interview Assistant"
EXECUTABLE="AIInterviewAssistant"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Config/Info.plist)
APP="build/${APP_NAME}.app"

echo "▸ Building ($CONFIG)…"
swift build -c "$CONFIG" --product "$EXECUTABLE"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/$EXECUTABLE"

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXECUTABLE"
cp Config/Info.plist "$APP/Contents/Info.plist"

SIGN_ARGS=(--force --timestamp=none --options runtime)
if [ "${SANDBOX:-1}" = "1" ]; then
  SIGN_ARGS+=(--entitlements Config/AIInterviewAssistant.entitlements)
fi
if [ -n "${SIGN_IDENTITY:-}" ]; then
  SIGN_ARGS+=(--sign "$SIGN_IDENTITY")
else
  # Ad-hoc signatures normally identify the app by its code hash, which changes on every build,
  # so macOS would ask for Microphone/Speech permission (and Keychain access) again after each
  # rebuild. A designated requirement based on the bundle identifier keeps the identity stable
  # across local builds. For distribution, sign with a real certificate via SIGN_IDENTITY.
  SIGN_ARGS+=(--sign - --requirements "=designated => identifier \"$BUNDLE_ID\"")
fi
echo "▸ Signing"
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify "$APP"

echo "✓ Built: $APP"
