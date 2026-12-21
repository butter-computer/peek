#!/bin/zsh
# Builds Peek.app (and installs to /Applications with --install).
set -e
cd "$(dirname "$0")"
APP=build/Peek.app
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swift isn't installed. Run: xcode-select --install   (Apple's free Command Line Tools), then run this again." >&2
  exit 1
fi
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
# Built for this Mac's chip (Apple Silicon or Intel).
xcrun swiftc -O -whole-module-optimization -target "$(uname -m)-apple-macos14.0" Sources/*.swift -F /System/Library/PrivateFrameworks -framework SkyLight -framework MultitouchSupport -o "$APP/Contents/MacOS/Peek"
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"; cp assets/Peek.icns "$APP/Contents/Resources/Peek.icns"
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
