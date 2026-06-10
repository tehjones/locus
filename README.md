# Locus

Locus is an experimental macOS app switcher scoped to the active display.

This first version replaces `Cmd+Tab` while Locus is running. It lists normal
visible app windows on the active display, shows a small switcher overlay, and
activates the selected app when Command is released.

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

For terminal diagnostics, run the SwiftPM executable:

```sh
swift run Locus
```

Locus needs both Accessibility and Input Monitoring permission before it can
replace `Cmd+Tab`.

After permissions are granted, Locus may take a few seconds to activate the
keyboard shortcut.

Use the menu bar item to run `Dump Active Display Windows`, then check the
process output.

Set `LOCUS_DEBUG=1` when running from a terminal to enable switcher diagnostics:

```sh
LOCUS_DEBUG=1 swift run Locus
```

## Shortcuts

- `Cmd+Tab`: open the switcher or move forward.
- `Cmd+Shift+Tab`: move backward.
- Left/right arrows: move backward or forward while the switcher is open.
- Click an item: switch to that app.
- `H`: hide the selected app.
- `Q`: quit the selected app.
- Release `Cmd`: switch to the selected app.
- `Esc`: cancel.
