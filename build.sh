#!/bin/zsh
# Builds Peek.app (and installs to /Applications with --install).
set -e
cd "$(dirname "$0")"
APP=build/Peek.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
swiftc -O -whole-module-optimization -target arm64-apple-macos14.0 Sources/*.swift -F /System/Library/PrivateFrameworks -framework SkyLight -framework MultitouchSupport -o "$APP/Contents/MacOS/Peek"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "built $APP"
if [[ "$1" == "--install" ]]; then
  # Quit it cleanly (exit 0) so launchd doesn't restart the old copy mid-swap.
  osascript -e 'quit app id "dev.nihal.peek"' 2>/dev/null || true
  sleep 0.5; pkill -x Peek || true
  rm -rf /Applications/Peek.app && cp -R "$APP" /Applications/
  open /Applications/Peek.app
  echo "installed /Applications/Peek.app"
fi
