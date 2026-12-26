# AGENTS.md — Grids

Click-through proportion grid overlay for macOS (halves, quarters, golden ratio, thirds, 8-pt grid) in plain Swift + AppKit. No Xcode project; `./build` compiles directly with `swiftc`.

## Architecture

- `main.swift` — `Mode`, `guides()`, `GridView` (1-device-pixel snapped lines + shadow + contrast badges), borderless screen-saver-level click-through windows, `App` (its state: mode, on, while dragging; every change goes through `set`).
- `settings.swift` — the window's own rows: the grids as six small screens, Always / While Dragging, the keys to hold and their recording.
- `drag.swift` — `Hold` (the keys) and `DragWatch`: something is dragged in any app with the keys held. ⌃ ⌥ ⇧ ⌘ fn are polled while the button is down; any other key is a Carbon hot key registered only for the drag.
- `window.swift` — the small fixed window around the rows (icon, version, Open at Login, links, Quit), the login agent's start, a second copy handing over to the first.
- `cli.swift` — `grids-cli` (`lines`, `show`, `dragging`, `keys`, `hide`, `toggle`, `login`, `status`, `start`, `stop`, `update`, `--version`, `--help`): every control of the window is a command. `GridsControl`: `0600` Unix socket (`LOCAL_PEERTOKEN` verified); one command line in, answer lines `<state> <text>` out (ok, error; for `update` progress, current, installing, busy), closed after the last.
- `updates.swift` — Sparkle 2.10.1 updater (ephemeral `URLSession`). Its user driver passes everything to Sparkle's standard window, except a check asked by `grids-cli update`, which it answers itself (install) and reports over the socket.
- `icon.swift` — procedural icon generator.

## Build

- `./build` — `VERSION=0.0 FEED=http://127.0.0.1:PORT/appcast.xml ./build` only for the local update test. Builds ad-hoc signed `Grids.app` (`-target arm64-apple-macos13.0`). Works with Xcode Command Line Tools alone (`iconutil` fallback). Full Xcode is used for `Assets.car` (required when `SIGN_ID` is set).

## Invariants

- **State**: what the window shows (grid, when it shows, keys) in the app’s defaults, and Sparkle’s update check; nothing else on disk.
- **Zero permissions**: needs neither Accessibility nor Screen Recording. The keys are pressed once the drag has begun (⌃ before the button is a right click; a hot key pressed earlier is not told).
- **Customizing locally**: edit guide fractions/colours in `main.swift`, run `./build`, replace `/Applications/Grids.app`.
