<div align="center">

<img src="assets/icon.png" alt="Peek app icon" width="128">

# Peek

Labels every window in Mission Control with its app's icon and name.<br>
A tiny menu bar app for macOS 14+.

</div>

![Peek's cards over every window](assets/screenshots/clean.jpg)

| Glass | Pixelated | Sketch |
| --- | --- | --- |
| ![Glass style](assets/screenshots/glass.jpg) | ![Pixelated style](assets/screenshots/pixelated.jpg) | ![Sketch style](assets/screenshots/sketch.jpg) |

<sub>Peek's own cards rendered over a demo desktop.</sub>

## Install

Tell your coding agent:

> Install Peek from https://github.com/butter-computer/peek by following its AGENT-INSTALL.md

Or do it yourself (needs Apple's Command Line Tools: `xcode-select --install`):

```bash
git clone https://github.com/butter-computer/peek.git ~/peek && ~/peek/build.sh --install
```

Then open Mission Control. Style, size and blur are in the menu bar icon.

## Is it safe?

Yes. It runs entirely on your Mac, with no network code and no privacy permissions. macOS may
say "unidentified developer" or "Background Items Added": Peek just isn't signed with a paid
Apple certificate, and it adds itself so it can start at login.

[Updating, uninstalling and troubleshooting](AGENT-INSTALL.md#troubleshooting)
