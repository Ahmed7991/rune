#!/bin/bash
# Build rune for macOS.
#   ./build.sh            → Release build at macos/build/Build/Products/Release/Rune.app
#   ./build.sh --install  → …and copy it to ~/Applications (replacing an older copy)
#   ./build.sh --test     → run the unit tests
set -euo pipefail
cd "$(dirname "$0")"
FLAGS=(-project Rune.xcodeproj -scheme Rune -derivedDataPath build -skipPackagePluginValidation -skipMacroValidation)

if [[ "${1:-}" == "--test" ]]; then
  xcodebuild "${FLAGS[@]}" test | grep -E "Test case|TEST (SUCCEEDED|FAILED)|error:" || true
  exit "${PIPESTATUS[0]}"
fi

xcodebuild "${FLAGS[@]}" -configuration Release build | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true
APP="build/Build/Products/Release/Rune.app"
[[ -d "$APP" ]] || { echo "Build failed — run xcodebuild without the filter to see why."; exit 1; }
echo "Built $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p "$HOME/Applications"
  osascript -e 'quit app id "io.github.ahmed7991.rune"' 2>/dev/null || true
  rm -rf "$HOME/Applications/Rune.app"
  cp -R "$APP" "$HOME/Applications/Rune.app"
  echo "Installed to ~/Applications/Rune.app"
  open "$HOME/Applications/Rune.app"
fi
