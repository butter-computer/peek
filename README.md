<img src="assets/icon.png" alt="Peek app icon" width="128">

# Peek

Peek labels your windows in Mission Control. Swipe up and every window gets a blurred card
with the app's icon and name, so you can tell a dozen browser and editor windows apart at
a glance.

It's a tiny menu bar app for macOS. It has no window, no account and no network access.

![Peek's cards over every window, in the Clean style](assets/screenshots/clean.jpg)

| Without Peek | With Peek |
| --- | --- |
| ![Plain windows](assets/screenshots/before.jpg) | ![The same windows with cards](assets/screenshots/clean.jpg) |

### Styles

| Glass | Pixelated | Sketch |
| --- | --- | --- |
| ![Glass style](assets/screenshots/glass.jpg) | ![Pixelated style](assets/screenshots/pixelated.jpg) | ![Sketch style](assets/screenshots/sketch.jpg) |

<sub>Peek's own cards (Size: Large, Blur: 25%) rendered over a made-up demo desktop.</sub>

## Install

### With an AI agent (easiest)

Point your coding agent (Claude Code, Codex, Cursor...) at this repo:

> Install Peek from https://github.com/butter-computer/peek by following its AGENT-INSTALL.md

The agent checks your Mac, installs Apple's developer tools if needed, builds Peek, starts it
and checks it works. It also tells you about anything macOS will show you along the way.
The full steps are in [AGENT-INSTALL.md](AGENT-INSTALL.md).

### By hand

You need macOS 14 or newer and Apple's free Command Line Tools
(`xcode-select --install` if you don't have them).

```bash
git clone https://github.com/butter-computer/peek.git ~/peek
cd ~/peek
./build.sh --install
```

That builds Peek, copies it to `/Applications` and starts it. Its icon appears in the menu
bar. Open Mission Control (three-finger swipe up, Control + Up Arrow or F3) to see it.

## Permissions and safety

- **No privacy permissions.** Peek doesn't need Accessibility, Screen Recording, Input
  Monitoring or anything else in Privacy & Security. It only reads where windows are on
  screen (which any app can) and draws over them.
- **Nothing leaves your Mac.** There's no networking code. Settings are stored with
  `defaults` and a small log is written to `~/Library/Logs/Peek.log`.
- **"Unidentified developer" is only because it's unsigned.** Peek isn't signed with a paid
  Apple developer certificate, so macOS may label it as from an unidentified developer when
  it adds Peek as a background item. You build it yourself from the code in this repo, so
  there's nothing it would be checking against anyway.
- **"Background Items Added: Peek"** is Peek setting itself up to start at login and to
  restart if it ever crashes or hangs. Turn it off from the menu ("Open at Login") or in
  System Settings > General > Login Items & Extensions.
- No admin password is needed to install, run or remove it.

## Using it

Click the menu bar icon for:

- **Style**: Clean, Glass, Pixelated, Sketch
- **Show**: icon and name, icon only, or name only
- **Size**: Small to Extra Large
- **Blur**: Off to 100%
- **Open at Login**: start at login and keep running

Changes apply straight away, even with Mission Control open.

## Updating and uninstalling

Update:

```bash
cd ~/peek && git pull && ./build.sh --install
```

Uninstall:

```bash
launchctl bootout gui/$(id -u)/dev.nihal.peek.keepalive 2>/dev/null
osascript -e 'quit app id "dev.nihal.peek"' 2>/dev/null
rm -f ~/Library/LaunchAgents/dev.nihal.peek.keepalive.plist
rm -rf /Applications/Peek.app
defaults delete dev.nihal.peek 2>/dev/null
rm -f ~/Library/Logs/Peek.log ~/Library/Logs/Peek.log.1
```

## If something's off

`~/Library/Logs/Peek.log` has a line or two for every time you open Mission Control: how many
windows it saw, how many it labelled and how fast. If a window didn't get a card, it says why.
Peek also checks itself while it runs, and refreshes or restarts by itself if it gets stuck.

## How it works

- Mission Control's own window tells Peek when it's open. Peek then reads every window's
  position many times a second and places a card on each, following windows as they move in.
- Cards live in one transparent, click-through window per screen, so clicks go straight
  through to Mission Control.
- A launch agent (`~/Library/LaunchAgents/dev.nihal.peek.keepalive.plist`) starts Peek at
  login and restarts it if it exits for any reason other than Quit.
- Source: `Sources/main.swift` (tracking and placement), `Sources/Styles.swift` (settings and
  card looks), `Sources/Keeper.swift` (staying alive). `./build.sh` builds it with no
  Xcode project and no dependencies.
