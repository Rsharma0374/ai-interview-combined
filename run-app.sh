#!/usr/bin/env bash
# Build and open AI Interview Assistant as a .app bundle (required for voice input).
# Same options as ai-interview-frontend/scripts/run-app.sh: --debug, --no-build, --logs.
exec "$(dirname "$0")/ai-interview-frontend/scripts/run-app.sh" "$@"
