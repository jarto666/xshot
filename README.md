<p align="center"><img src="Support/AppIcon.png" width="128" alt="XShot icon"></p>

# XShot

A small Mac menu bar app for screenshots, scrolling captures and screen recording, with an editor that keeps your annotations editable. Free and open source.

**Website:** https://xshot.dev

## What it does

- **Screenshots.** Drag an area or click a window. The screen freezes while you choose, so menus and hover states stay in the picture.
- **Scrolling capture.** Select an area and scroll down; XShot stitches one tall image and leaves sticky headers out.
- **Screen recording.** An area or the whole screen, with system audio, microphone, visible clicks and a camera bubble. A small floating bar stops or discards the recording. Trim, export a GIF, or compress afterwards.
- **Editor.** Arrows, lines, shapes, text, numbered steps, highlighter, pen, blur, pixelate, crop and a gradient backdrop. The original is kept, so annotations can be moved or removed later.
- **Stack and history.** Each capture is copied to the clipboard and shown as a card in the corner, ready to drag into any app. Everything stays in the history.
- **Shortcuts.** Global and configurable. Defaults: `⌃1` screenshot, `⌃2` scrolling capture, `⌃3` record area, `⌃4` record screen.

## Requirements

- macOS 26 or later
- Xcode 26 or later (Swift 6 toolchain) to build

## Build and run

```bash
./scripts/install.sh
```

This builds the app, installs it into `/Applications` and starts it. Use `./scripts/build-app.sh` to only build `build/XShot.app`.

On first use macOS asks for the Screen Recording permission. Microphone and Camera are requested only when you turn those options on.

The build is signed with the first Apple Development or Developer ID certificate in your keychain, so the permission survives rebuilds. Without one it falls back to ad hoc signing, and macOS will ask for the permission again after each rebuild.

## Project layout

| Path | What |
|---|---|
| `Sources/XShot` | The app: capture, editor, recording, scrolling capture, settings |
| `Support` | `Info.plist`, entitlements, app icon |
| `scripts` | Build, install, icon and release scripts |
| `site` | The xshot.dev landing page |

## Checks

```bash
.build/release/XShot --selftest /tmp/xshot-selftest
```

Renders an edited document and runs the scroll stitcher on synthetic frames. Two more modes exercise the real capture paths and need the app's Screen Recording permission: `open -n build/XShot.app --args --integration-test <dir>` and `--ui-snapshots <dir>`.

## Releasing

`./scripts/release.sh <version>` builds a notarized `.dmg` and updates the Sparkle appcast in `dist/`. It needs a Developer ID certificate, a notarytool keychain profile and a Sparkle signing key; see the comments at the top of the script and `release.env`.

## License

MIT. See [LICENSE](LICENSE).
