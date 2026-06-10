# Locus Agent Notes

## Project Shape

Locus is a SwiftPM macOS menu-bar app. App/UI/runtime code lives in
`Sources/Locus`, and pure switcher logic lives in `Sources/LocusCore`.

## Build

Use the product-specific build command:

```sh
swift build --product Locus
```

For the packaged app:

```sh
./bundle.sh
```

## Tests

The current local toolchain does not provide `XCTest` or Swift Testing, so this
repo intentionally uses a runnable SwiftPM executable harness instead of a
standard `.testTarget`.

Run tests with:

```sh
swift run LocusCoreTests
```

Do not treat `swift test` as the verification command right now. It is expected
to report no tests because `LocusCoreTests` is an executable target. If you add
new checks, also register them in `LocusCoreTestRunner.main()`, otherwise they
will compile but not run.

Do not convert this harness to a normal `.testTarget` unless Sergey asks for
that or the repo is moved to a toolchain with working XCTest/Swift Testing.
