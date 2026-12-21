# Installing Peek: instructions for AI agents

You're an AI coding agent (Claude Code, Codex, Cursor or similar) helping someone install
Peek on their Mac. Follow these steps in order. Run the commands yourself. Where it says
**Tell the user**, pass that on in your own words, before the step it belongs to, so nothing
that pops up on their screen comes as a surprise.

Peek is a small menu bar app. In Mission Control it puts a blurred card with the app's icon
and name over every window. It's built from source on the user's Mac, takes under a minute,
and needs no account, no network access and no special permissions.

## 0. Before you start: what to tell the user

**Tell the user** (in short):

- Peek gets built from its source code on their Mac and copied to `/Applications`. Nothing
  is downloaded except the source code and, if needed, Apple's own developer tools.
- Peek isn't signed with an Apple developer certificate. That's the only reason macOS may
  call it an "unidentified developer" or flag it when it's added as a background item.
  It's not a sign of anything wrong. Since they build it themselves from code they can read,
  there's nothing to verify against.
- Everything stays on their Mac. Peek has no network code at all: it reads where windows
  are on screen, draws cards over them, and writes a small log file locally.
- Peek doesn't need Accessibility, Screen Recording, Input Monitoring or any other privacy
  permission. If any app ever asks for one of those during this install, that isn't Peek.

## 1. Check the Mac

```bash
sw_vers -productVersion   # macOS version
uname -m                  # arm64 (Apple Silicon) or x86_64 (Intel)
```

- macOS 14 (Sonoma) or newer is required. Peek is developed and tested on recent macOS
  (26 and 27) on Apple Silicon. Intel Macs and macOS 14-15 should work but are less tested:
  say so if that's what they have.
- If the version is older than 14, stop and tell the user Peek won't run on it.

## 2. Make sure Swift is available

```bash
xcrun --find swiftc
```

If that prints a path, go to step 3.

If it fails, Apple's free Command Line Tools need installing.

**Tell the user**: a macOS window will ask to install the Command Line Tools. These come from
Apple and are what lets their Mac build apps from source. They should click **Install** and
wait for it to finish (a few minutes, roughly 1-2 GB). Full Xcode is not needed.

```bash
xcode-select --install
```

Wait until the user confirms it finished, then check again with `xcrun --find swiftc`.

## 3. Get the source

```bash
git clone https://github.com/butter-computer/peek.git ~/peek
cd ~/peek
```

Use a different folder if the user prefers. If the clone fails with "repository not found"
or asks for credentials, the repository is private: the user needs access to it on GitHub.
If they have the GitHub CLI signed in, `gh repo clone butter-computer/peek ~/peek` works too.

If `~/peek` already exists from an earlier install, update it instead:
`cd ~/peek && git pull`.

## 4. Build and install

**Tell the user**: their Mac may show a notification like "Background Items Added: Peek".
That's Peek setting itself up to start at login and to restart itself if it ever crashes.
It's expected and safe, and they can turn it off any time from Peek's menu
("Open at Login") or in System Settings > General > Login Items & Extensions.

```bash
cd ~/peek
./build.sh --install
```

This compiles Peek, copies it to `/Applications/Peek.app` and starts it. It quits any copy
already running first, so it's also how you update.

What the install changes on the Mac, so you can answer questions about it:

| What | Where |
| --- | --- |
| The app | `/Applications/Peek.app` |
| Start at login / restart after a crash | `~/Library/LaunchAgents/dev.nihal.peek.keepalive.plist` |
| Settings (style, size, blur) | `defaults read dev.nihal.peek` |
| Log (about one line per Mission Control use, kept under 1 MB) | `~/Library/Logs/Peek.log` |

Nothing else is touched. No admin password (`sudo`) is needed and you shouldn't use one.

## 5. Check it's running

```bash
pgrep -x Peek && echo "Peek is running"
launchctl print gui/$(id -u)/dev.nihal.peek.keepalive | grep -m1 "state ="
```

You should see a process ID and `state = running`. If `launchctl` says it can't find the
service, Peek is still running, just without auto-restart: check the log (step 7) and see
Troubleshooting.

## 6. Have the user try it

**Tell the user**:

- Peek has no window. Its icon (three small rectangles) sits in the menu bar.
- To try it, open Mission Control: swipe up with three fingers (or four, depending on
  their trackpad settings), press Control + Up Arrow, or press the Mission Control key (F3).
  Each window should get a blurred card with the app's icon and name.
- The menu bar icon has options: **Style** (Clean, Glass, Pixelated, Sketch), **Show**
  (icon and name, icon only, name only), **Size** and **Blur**.

## 7. Confirm from the log

After they've opened Mission Control once:

```bash
tail -5 ~/Library/Logs/Peek.log
```

A working session looks like
`close after 1.4 s: 3 windows, 3 labelled, first at 120 ms`. "labelled" should match the
number of windows they could see.

## Troubleshooting

- **No cards appear.** Read `~/Library/Logs/Peek.log`. Lines starting with `no card` give each
  window's state. Lines like `unhealthy`, `restart` or `stage window not on this desktop`
  mean Peek noticed a problem and recovered by itself. Make sure they're opening
  Mission Control, not App Exposé (which shows one app's windows).
- **Peek isn't running.** `open /Applications/Peek.app`. If it keeps quitting, run
  `/Applications/Peek.app/Contents/MacOS/Peek` in a terminal to see any error.
- **Build fails.** Run `xcode-select -p`. If it points somewhere broken, run
  `xcode-select --install` again. If the user has full Xcode, they may need to open it once
  to accept its license.
- **"Open at Login" was turned off.** Peek won't start at login or restart itself until it's
  turned back on in Peek's menu.

## Updating

```bash
cd ~/peek && git pull && ./build.sh --install
```

## Uninstalling

Run these in order. The first one stops Peek and stops it restarting:

```bash
launchctl bootout gui/$(id -u)/dev.nihal.peek.keepalive 2>/dev/null
osascript -e 'quit app id "dev.nihal.peek"' 2>/dev/null
rm -f ~/Library/LaunchAgents/dev.nihal.peek.keepalive.plist
rm -rf /Applications/Peek.app
defaults delete dev.nihal.peek 2>/dev/null
rm -f ~/Library/Logs/Peek.log ~/Library/Logs/Peek.log.1
```

The source folder (`~/peek`) can then be deleted too.
