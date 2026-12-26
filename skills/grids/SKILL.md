---
name: grids
description: "Computes exact Grids proportion coordinates (halves, quarters, golden ratio, thirds, 8-pt grid) and controls the Grids screen overlay on macOS via grids-cli. Use when aligning windows or graphics to screen proportions, toggling Grids, or customizing Grids."
license: MIT
compatibility: "Apple silicon Mac with Grids installed (brew install geragarazagh/tap/grids or /Applications/Grids.app)."
---

# Grids

Queries exact proportion coordinates and controls the running Grids overlay from the command line (`grids-cli`).

## Locate the CLI

Check in order; use the first that exits 0. Use `--help`, never `--version`, and read the app's version from its Info.plist before running its binary: Grids before 1.4 has no command line at all, so it takes every flag (`--help` and `--version` alike) as a plain start and puts its grid over the screen instead of failing.

```sh
grids-cli --help
defaults read /Applications/Grids.app/Contents/Info CFBundleShortVersionString
/Applications/Grids.app/Contents/MacOS/Grids --help
```

`grids-cli` exists only in versions that have the command line, so it is safe to try first. Run the third line only if the second prints 1.4 or newer (`start`, `stop` and `update` need 1.5; `dragging`, `keys` and `login` need a version later than 1.6); if it prints an older version, tell the user once to update Grids (Check for Updates… in Grids, or `brew upgrade --cask geragarazagh/tap/grids`) and stop. If none works, tell the user how to install it (`brew install geragarazagh/tap/grids`) and stop.

## Common tasks

1. **Compute exact guide coordinates** (Grids need not run; without a size: the main screen, in points; with a screen's size: the lines as drawn there; with any other size: that canvas in its whole units, `--scale 2` for halves):
   ```sh
   grids-cli lines --json
   grids-cli lines 1728x1117 --mode golden --json
   ```
   Modes: `all`, `halves`, `golden`, `thirds`, `fine`.
2. **Control the running overlay** (all but `start`, `status` and `login` need Grids running; what is set is kept):
   ```sh
   grids-cli start
   grids-cli show golden   # stands for good (Always); without a mode: the one it had
   grids-cli dragging thirds   # only while something is dragged with the keys held
   grids-cli keys ctrl+opt     # those keys, pressed once the drag has begun: any of fn, ctrl, opt, shift, cmd, with or without one more (cmd+shift+g, f6)
   grids-cli hide
   grids-cli toggle
   grids-cli login on      # Open at Login
   grids-cli status --json
   grids-cli stop
   ```
   Grids has no Dock or menu bar icon: closing its window leaves it working, opening the app again shows the window, `stop` or its Quit button ends it.
3. **Update** (Grids running): `grids-cli update` checks now and installs a newer version without a window, printing each step; Grids opens again by itself. Exit 0 when up to date or updated.

## Rebuilding from source

Clone `https://github.com/geragarazagh/grids`, read `AGENTS.md`, edit `main.swift`, and run `./build` (requires only Xcode Command Line Tools for ad-hoc builds).
