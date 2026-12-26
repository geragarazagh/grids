# AGENTS.md — Grids

Click-through proportion grid overlay for macOS (halves, quarters, golden ratio, thirds, 8-pt grid) in plain Swift + AppKit. No Xcode project; `./build` compiles directly with `swiftc`.

## Architecture

- `main.swift` — `Mode`, `guides()`, `GridView` (1-device-pixel snapped lines + shadow + contrast badges), menu bar `NSStatusItem`, borderless screen-saver-level click-through windows.
- `cli.swift` — `grids-cli` (`lines`, `show`, `hide`, `toggle`, `status`, `start`, `stop`, `update`, `--version`, `--help`): every menu item is a command. `GridsControl`: `0600` Unix socket (`LOCAL_PEERTOKEN` verified); one command line in, answer lines `<state> <text>` out (ok, error; for `update` progress, current, installing, busy), closed after the last.
- `updates.swift` — Sparkle 2.10.1 updater (ephemeral `URLSession`). Its user driver passes everything to Sparkle's standard window, except a check asked by `grids-cli update`, which it answers itself (install) and reports over the socket.
- `icon.swift` — procedural icon generator.

## Build

- `./build` — `VERSION=0.0 FEED=http://127.0.0.1:PORT/appcast.xml ./build` only for the local update test. Builds ad-hoc signed `Grids.app` (`-target arm64-apple-macos13.0`). Works with Xcode Command Line Tools alone (`iconutil` fallback). Full Xcode is used for `Assets.car` (required when `SIGN_ID` is set).

## Invariants

- **Next to no state on disk**: Sparkle’s update check and the ⌃⌥ While Dragging switch; every launch starts with `All`.
- **Zero permissions**: needs neither Accessibility nor Screen Recording.
- **Customizing locally**: edit guide fractions/colours in `main.swift`, run `./build`, replace `/Applications/Grids.app`.
