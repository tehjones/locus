<p align="left">
  <img src="Resources/Locus.iconset/icon_512x512.png" width="128" height="128" alt="Locus app icon">
</p>

# Locus

Locus is an experimental macOS app switcher scoped to the active display.

This first version replaces `Cmd+Tab` while Locus is running. It lists normal
visible app windows on the active display, shows a small switcher overlay, and
activates the selected app when Command is released.

## Download

Grab the latest release from [GitHub Releases](https://github.com/thefelixl/locus/releases/latest), unzip, and move `Locus.app` to `/Applications`. On first launch, right-click the app and choose **Open** — it is ad-hoc signed, so Gatekeeper will warn.

## Build

```sh
swift build --product Locus
```

## Test

```sh
swift run LocusCoreTests
```

## Run

For the normal app runtime, build the app bundle and launch `Locus.app`:

```sh
./bundle.sh
open Locus.app
```

By default, the bundle is signed ad hoc, so macOS may ask for Accessibility
permission again after a changed build. To preserve the permission, sign with a
stable identity:

```sh
LOCUS_SIGNING_IDENTITY="Apple Development: Your Name" ./bundle.sh
```

For terminal diagnostics, run the SwiftPM executable:

```sh
swift run Locus
```

Locus needs Accessibility permission to find and focus app windows and replace
`Cmd+Tab`.

Locus opens a setup window that explains the permission before requesting it.
Once setup is complete, use `Enable Locus` in the menu to pause or resume the
shortcut without quitting the app.

After permission is granted, Locus may reopen itself once if macOS does not
activate the shortcut in the running app. If activation still fails, use
`Try Again` from the menu.

Permission and relaunch diagnostics are written to
`~/Library/Logs/Locus/permission.log`. The file rotates at 256 KB and keeps one
backup at `permission.log.1`.

Set `LOCUS_DEBUG=1` when running from a terminal to enable switcher diagnostics:

```sh
LOCUS_DEBUG=1 swift run Locus
```

In debug mode, the menu also includes `Dump Active Display Windows`.

## Shortcuts

- `Cmd+Tab`: open the switcher or move forward.
- `Cmd+Shift+Tab`: move backward.
- Left/right arrows: move backward or forward while the switcher is open.
- Click an item: switch to that app.
- `H`: hide the selected app.
- `Q`: quit the selected app.
- Release `Cmd`: switch to the selected app.
- `Esc`: cancel.

## Sponsors

- **EzTranslate** — [翻譯拍照](https://eztranslate.com.tw/)，快速又精準
- [**Epub Translator**](https://epubtranslator.net/) — Translate complete EPUB books online
