#!/usr/bin/env bash
# Builds AI Interview Assistant as a signed .app bundle and opens it.
#
# Use this whenever you need voice input. macOS grants Microphone and Speech Recognition
# permission to the .app itself; when the bare executable is started with `swift run` or from
# VS Code, macOS applies Terminal's/VS Code's permissions and stops the app at the speech request.
#
#   ./scripts/run-app.sh            # release build, then open the app
#   ./scripts/run-app.sh --debug    # debug build (faster compile)
#   ./scripts/run-app.sh --no-build # just (re)open the last build
#   ./scripts/run-app.sh --logs     # also stream the app's log output in this terminal
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD_ARGS=()
BUILD=1
LOGS=0
for arg in "$@"; do
  case "$arg" in
    --debug) BUILD_ARGS+=(--debug) ;;
    --release) BUILD_ARGS+=(--release) ;;
    --no-build) BUILD=0 ;;
    --logs) LOGS=1 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
  esac
done

APP="build/AI Interview Assistant.app"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Config/Info.plist)

# Quit a running copy first so the new build is the one that opens.
if pgrep -x AIInterviewAssistant >/dev/null; then
  echo "▸ Quitting the running app…"
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 50); do pgrep -x AIInterviewAssistant >/dev/null || break; sleep 0.1; done
  pkill -x AIInterviewAssistant 2>/dev/null || true
fi

if [ "$BUILD" = "1" ]; then
  ./scripts/build-app.sh ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}
elif [ ! -d "$APP" ]; then
  echo "No build found at $APP. Run without --no-build first." >&2; exit 1
fi

echo "▸ Opening $APP"
open "$APP"
echo "✓ Running. Voice input: allow the Speech Recognition and Microphone prompts on first use."

if [ "$LOGS" = "1" ]; then
  echo "▸ Streaming logs (Ctrl+C to stop; the app keeps running)…"
  exec log stream --style compact --level info --predicate 'process == "AIInterviewAssistant"'
fi
