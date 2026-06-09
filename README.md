# Locus

Locus is an experimental macOS app switcher scoped to the active display.

This first version is a feasibility spike. It does not intercept `Cmd+Tab` yet.
It runs as a menu bar app and can print the normal visible app windows assigned
to the active display.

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
