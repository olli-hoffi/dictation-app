#!/usr/bin/env bash
# run-dev.sh -- build, sign, install and (re)launch the app for development.
# The event taps and TCC permissions only behave correctly from the signed .app bundle with the
# stable identity, so dev runs go through the real build path rather than `swift run`.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Kill any running instance so the fresh build takes over.
pkill -x DictationApp 2>/dev/null || true

bash "$ROOT/scripts/build-app.sh"

echo "==> launching"
open "/Applications/Dictation.app"
echo "    (menu-bar only app -- look for the icon in the menu bar; logs: Console.app, filter 'Dictation')"
