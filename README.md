# Project O

A Metal-native macOS presenter with DeckLink SDI output, built by LCBC Church for a multi-campus church. Working name until the brand team names it.

**Status, 2026-12-08:** in development; it has not run a service yet. Every v1 area of `docs/build-order.md` has shipped: the playback engine, the operator app's show mode and edit mode, the Settings window and the operator lock. The work now is a round of changes from hands-on tries of the app, before a pilot at one campus. `docs/STATUS.md` is the current one-page view.

## What works today

- **The engine.** `OEngine` runs as its own process and owns the screens. It composites in linear light on Metal and outputs 10-bit to displays and to DeckLink SDI cards, interlaced formats included. Video is decoded by VideoToolbox. Audio is routed to numbered outputs with gain, on the audio device's clock. Every output gets a frame every refresh: a missing frame is a repeat, never black. Every tick is measured, and soak runs of up to three hours check it on a test bench.
- **One command vocabulary.** Keys, cues, macros, OSC, the API and every control in the app send the same commands. Each prints in one canonical text form and is logged with its source.
- **Cues, lists and playlists.** Write, clear and hold; Go and Time triggers; sections, each with its own color and its start marked in the grid; linked items; a live pointer and Next. Channel attributes track from cue to cue, as on a lighting console. Macros are command lists.
- **Presets and text.** Stacks of boxes with text styles, variables for the time, the date, timers and popups, and captions over OSC.
- **The media pool.** Media is identified by content hash, imported by copy and given poster frames. An item can have a thumbnail frame of its own, and its in and out points are set in an inspector that shows the frame at the playhead. At its end it loops, holds its last frame or clears, a clear taking a transition of its own and starting before the out-point so the picture fades out as the media ends. Missing media shows as missing instead of breaking the show.
- **Saving.** Every change is saved as it happens. The command log records each command's source, and snapshots are taken at launch and every ten minutes. Edits can be undone and redone, and after a crash the engine comes back with the last state.
- **The operator app.** Show mode has the cue grid, the strip, the preview and multiviewer, the tabs and keyboard control. Edit mode has the cue grid with tracking lanes, the inspector, editors for stacks, channels, presets, grades, transitions and macros, and a text editor for a list's words with a cue at each break. Then there are the Settings window and an operator lock whose passcode lives in the Keychain.
- **The API.** The app talks to the engine over a local socket. Other tools use a WebSocket API on the LAN, with a token and Bonjour, or OSC.

## Where it is going

| Stage | Areas | State |
| --- | --- | --- |
| v1: run a Sunday at one campus from a linked playlist | 1–19 | shipped |
| Before the pilot: changes from hands-on tries | 20–29 | 20, 22, 23, 24, 25, 26 and 27 shipped; 28 in progress; 21 and 29 not started |
| v1.5: after the pilot | — | specs to write |
| v2 | — | deferred |

- **Before the pilot:** UI performance (shipped); output performance and quality; a written design reference with every view moved onto it (shipped); tracking lanes per channel (shipped); cue tiles showing what each cue changes (shipped); sections with their own identity and colors (shipped); a seek step and an in/out inspector (shipped); end actions with an offset (shipped); a command log beside the command bar; every command in the command browser.
- **v1.5:** runtime undo, library mode and local copies, NDI output, live inputs, audio transitions, a pre-flight report, optimize on import, macro guards and a scheduler, lookahead polish, distribution between campuses, and export and import.
- **v2:** a slide designer, timelines and clocks (LTC, MTC, Art-Net), custom transitions, CCLI reporting.

## Read first

- `docs/STATUS.md`: where the work stands, on one page.
- `docs/build-order.md`: every area in order, with its status.
- `ARCHITECTURE.md`: the model on one page.
- `CLAUDE.md`: how work happens here (the loop, the hard rules, what runs unattended).
- `docs/specs/`: one page per area, the authority on detail; `docs/ux-spec.md` is the UX and system design spec they refine.
- `CHANGELOG.md`: one line per working session, newest first.

## Build

Requires a Mac on macOS 15 or later with Xcode 16 or later (Metal shaders need the full Xcode, not only the command-line tools), git, and optionally the GitHub CLI.

```sh
scripts/bootstrap.sh    # checks the toolchain, builds, runs the tests
swift build             # the core, the engine and the app's code
swift test              # every test
```

The app is an Xcode shell around the package's targets, with the engine embedded in it:

```sh
xcodebuild -project app/ProjectO.xcodeproj -scheme "Project O" -configuration Release -derivedDataPath .build/xcode build
```

Builds are signed ad hoc (`docs/decisions/0007-no-developer-program-yet.md`); there is no download yet.

`OCore` is pure Swift and also builds and tests on Linux, which CI uses to prove that no Apple framework has crept into the core.

## Layout

```
app/        the operator app (AppKit and SwiftUI): show mode, edit mode, settings; a client of the engine's API
engine/     OEngine: the playback engine as its own process (Metal, VideoToolbox, Core Audio, DeckLink)
core/       OCore: objects, commands, channel state and the projection; pure Swift, no Apple frameworks
formats/    the file boundary for the library and machine folders, and a JSON Schema for each document
tools/      Python tooling that will talk to the engine as an API client
scripts/    bootstrap, CI on a Mac, soak and golden-image runs
docs/       STATUS.md, build-order.md, specs/ (the authority), decisions/ (ADRs), mockups/, ux-spec.md
tests/      unit and view tests, golden images, soak scenarios, the fixture library
vendor/     where the DeckLink SDK goes (not included)
```

## Contributions

The project is early and not accepting contributions. Issues and pull requests are limited to collaborators.

## License

Copyright (c) 2026 LCBC Church. All rights reserved. The source is public to read; no license to use, copy, modify or distribute it is granted yet, beyond viewing and forking on GitHub under GitHub's Terms of Service. An open-source license will be chosen before contributions open.

The Blackmagic DeckLink SDK is not included and stays under Blackmagic Design's own terms; `vendor/README.md` says how to get it. Without it the engine still builds, with SDI output unavailable.
