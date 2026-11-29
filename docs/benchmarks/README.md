# Benchmarks

`Tools/bench.swift` measures how quickly Flare opens and how much memory it uses. Each JSON file here is one run,
with every reading kept, not only the medians.

## Flare 1.0.0, 29 November 2026

MacBook Air (M3, 16 GB), macOS 27.2.1. File: [`2026-11-29.json`](2026-11-29.json).

| Median | Flare 1.0.0 |
|---|---|
| Launch, to a visible window | 0.57 s |
| Memory with one small page open | 307 MB |
| Memory with the ten pages in `TABS` open | 3,165 MB |

The ten pages include YouTube, BBC News and GitHub, which are heavy and change from day to day, so that number moves
between runs more than the others.

Two changes in 1.0.0 shortened launch, measured on the same Mac with the window counted as soon as it is on
screen: the median of seven starts went from 0.511 s to 0.456 s. Chromium no longer clones the app at each start,
and the default Dock icon is no longer redrawn before the first page frame.

## Flare 1.0.0 and Chrome, 29 November 2026

The same Mac, measured with Orbit's benchmark script, unchanged, so another browser's own method is the yardstick.
File: [`2026-11-29-chrome.json`](2026-11-29-chrome.json).

| Median | Flare 1.0.0 | Chrome 158 |
|---|---|---|
| Launch, to a visible window | 0.51 s | 0.31 s |
| Memory with example.com open | 307 MB | 416 MB |
| Memory with ten sites open | 1,952 MB | 1,483 MB (one reading; the run stopped) |

Chrome starts faster and used less memory with ten sites; Flare uses about a quarter less at rest. Safari and Brave
were not measured.

## Flare 1.1.0, Chrome and Brave, 29 November 2026 (evening)

The same Mac and Orbit's script, unchanged, with Flare 1.0.0 run again beside 1.1.0. The Mac was busy with other work
(load average about 14 throughout), so treat small differences as noise; every browser ran under the same load.
File: [`2026-11-29-1.1.0.json`](2026-11-29-1.1.0.json).

| Median | Flare 1.1.0 | Flare 1.0.0 | Chrome 158 | Brave 158 |
|---|---|---|---|---|
| Launch, to a visible window | 0.38 s | 0.45 s | 0.37 s | 0.36 s |
| Memory with example.com open | 255 MB | 309 MB | 414 MB | 212 MB |
| Memory with ten sites open | 1,724 MB | 1,474 MB | 1,304 MB | 1,658 MB |

Flare 1.1.0 opens about as fast as Chrome and Brave and uses less memory with one page than 1.0 and Chrome; Brave uses
the least. With ten sites open Flare 1.1.0 used the most of the four, and more than 1.0.0 in this run. Safari was not
measured.

## How it measures

- **Launch** runs from the moment the kernel started the process to the first window of at least 400 × 300 points
  that belongs to it and is visible (on screen, opacity above zero). It's the median of seven starts after one
  uncounted start that warms the disk cache, so these are warm starts.
- **Memory** is the physical footprint (what Activity Monitor shows as Memory) of Flare and every process it
  started, added up. It's the median of three runs, read 20 s after one page (example.com) opened, or 45 s after
  the ten pages opened one every 2 s.
- Every start gets an empty profile folder of its own (`--flare-data-root`), deleted afterwards, with the mock
  Keychain and no first-run screens. Nothing of anyone's own profile is read.
- The ten tabs are opened through the DevTools endpoint of that throwaway profile, which only exists in these runs.
  The everyday profile refuses remote debugging.
- Windows have to be drawn to be measured, so the tool refuses to run with the screen locked.

Not measured: page load speed, time until the window accepts typing, energy use, and cold starts after a reboot.

## Running it

```sh
swift Tools/bench.swift --app build/Flare.app --out docs/benchmarks/$(date +%F).json
```

Add `--compare chrome,brave` to measure installed Chromium browsers the same way, and `--wait-idle 600` to start only
after ten minutes without keyboard or mouse input (it stops if someone comes back). Close other apps first, and
don't use the Mac while it runs.
