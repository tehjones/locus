# Locus

Locus is an experimental macOS app switcher scoped to the active display.

This first version replaces `Cmd+Tab` while Locus is running. It lists normal
visible app windows on the active display, shows a small switcher overlay, and
activates the selected app when Command is released.

## Build

```sh
swift build
```

## Run

```sh
swift run Locus
```

Use the menu bar item to run `Dump Active Display Windows`, then check the
process output.

## Shortcuts

- `Cmd+Tab`: open the switcher or move forward.
- `Cmd+Shift+Tab`: move backward.
- Release `Cmd`: switch to the selected app.
- `Esc`: cancel.
