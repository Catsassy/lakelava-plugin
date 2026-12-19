# LakeLava

An all-in-one [DynamicLake Pro](https://dynamiclake.com) plugin for the MacBook notch. LakeLava combines [LakeSwitch](https://github.com/TanaponKaraipoom/lakeswitch-plugin), [PasteCal](https://github.com/TanaponKaraipoom/pastecal-plugin) and [LakeTools](https://github.com/TanaponKaraipoom/laketools-plugin) in one big lake with nine icon tabs, each using the full lake.

## Features

| Tab | What it does |
|---|---|
| Windows | Thumbnails of open windows. Click to switch and fill the screen. Right-click: Fill Screen, Full Screen, Switch Only, Left/Right Half, Hide, Quit. |
| Arrange | Multi-app layouts (side by side, wide left, top/bottom, three columns, main + stack, four corners): pick a preset, assign apps to slots, then arrange. Front-window actions: halves, corners, thirds, two-thirds, center, fill, grow/shrink, full screen, move to next display. Whole-screen actions: grid, columns, rows, main + side, cascade, maximize all, center all, hide/show others. Save and restore up to 3 layouts. Undo up to 15 steps. |
| Clipboard | History of text, files and images. Click to copy back. Right-click to pin or delete. Drag items out. |
| Calendar | Month view (blue mark = day has events) and the selected day's events. |
| Microphone | Mute/unmute every app, input volume, input device. Red mic icon in the notch while muted. |
| Close All | Quit every app (with confirmation) or one at a time. Lock apps you never want closed. |
| Quick Notes | Type a note or add one from the clipboard. Edit, pin, delete. |
| Translate | Thai and English, both ways, from the clipboard or typed text. |
| Screenshot | CleanShot X captures: area, full screen, window, previous area, OCR, scrolling, recording. QR code scanner. |

On first run LakeLava imports clipboard history from PasteCal and notes/translations from LakeTools, if they exist.

## Requirements

- macOS 14 or later, Apple Silicon or Intel
- DynamicLake Pro
- CleanShot X for the Screenshot tab: Settings > Advanced > API > *Allow applications to control CleanShot*

## Permissions

Permissions are granted to DynamicLake, not to the plugin.

| Permission | Used for |
|---|---|
| Accessibility | Switching, resizing, arranging and quitting apps; Paste After Copy |
| Calendar | Calendar tab |
| Screen Recording | Window thumbnails and QR scanning |

## Privacy

- Clipboard history, notes, layouts and logs stay on your Mac in `~/Library/Application Support/LakeLava/`. Nothing is written into the plugin bundle.
- Items that apps mark as concealed or transient (for example passwords from a password manager) are not saved.
- **Translate sends the text you translate to Google Translate** (`translate.googleapis.com`), up to 1,800 characters per request. No other feature uses the network.
- The QR scanner copies the result. The open button only opens `http` and `https` links.

## Install

Download `LakeLava-<version>.zip` from [Releases](../../releases), unzip it, then in DynamicLake Pro go to Settings > Plugins > **Install Local** and pick `LakeLava.dynamiclakeplugin`.

If you also have PasteCal, LakeSwitch or LakeTools installed, turn them off on the Plugins page, or clipboard items are saved twice and two mic icons appear.

## Build from source

Requires the Xcode Command Line Tools (`xcode-select --install`).

```sh
./build.sh
```

This compiles a universal binary (arm64 + x86_64) into `LakeLava.dynamiclakeplugin/`, ad-hoc signs it and writes `build/LakeLava-<version>.zip`. After changing the code, bump `version` in `plugin.json` and install again.

## Settings

Open On Tab, Window Click Action, Show Apps Without Windows, Maximum Windows, Window Gap, Close Lake After Arranging, Clipboard History, Paste After Copy, Events Shown, Show Muted Mic in Notch, Copy Translation Automatically, After Screenshot.

## Files

| File | Purpose |
|---|---|
| `Sources/main.swift` | All plugin code (Swift, no DynamicLakeKit needed) |
| `build.sh` | Builds the universal binary and the zip |
| `LakeLava.dynamiclakeplugin/plugin.json` | Plugin manifest |
| `LakeLava.dynamiclakeplugin/icon.png` | Plugin icon |

Log: `~/Library/Application Support/LakeLava/lakelava.log`

## License

[MIT](LICENSE)
