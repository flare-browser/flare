# Contributing to Flare

Flare is an experimental native macOS browser on CEF. Small changes with reproducible checks are welcome.

## Development

Install Apple's Command Line Tools. Run the checks from the repository root:

```sh
./Tools/test-core.sh
./Tools/test-chromium-layout.sh
```

The shell build is described in [README.md](README.md#build) and [shell/README.md](shell/README.md).

Use a separate `FLARE_DATA_DIR` for interactive work.
Never use a contributor's daily browsing profile as test data.

The main directories are:

| Directory | Responsibility |
|---|---|
| `Sources/Core` | Documents, validation, transfer formats, and domain rules |
| `Sources/Engine` | Page ownership, persistence, and workflows |
| `Sources/App` | Shared UI pieces used by the Chromium shell |
| `shell` | Native Chromium shell (Swift, Objective-C++, CMake) and its tests |
| `engine` | CEF patch series, lock files, and engine tests |
| `Tests` | State, persistence, malformed-input, and loopback integration checks |
| `Tools` | Build, test, smoke, and source-packaging scripts |
| `Resources` | Bundle metadata used by tests and release checks |

Keep each state or resource under one clear owner.
Preserve live page identity when changing layouts.
Preserve unreadable user files before replacement, and report failed saves.
Use the applicable checks in [docs/TESTING.md](docs/TESTING.md).

## Changes

Explain the user-visible behavior and relevant validation in a pull request.
Distinguish physical GUI checks from offscreen views and simulated destination callbacks.
Do not claim verification that was not performed.

Submit only code and assets that you have permission to contribute.
Keep required upstream notices and update [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for new dependencies.
Unless explicitly stated otherwise, contributions use the project's MIT license.

Do not submit built apps, browsing profiles, credentials, personal screenshots, or local model files.
Do not include generated logs or local planning files in a source release.
