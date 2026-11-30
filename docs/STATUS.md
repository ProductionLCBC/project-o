# Status

The one-page view. Every session starts by reading this page and ends by rewriting it
(`CLAUDE.md`, "Session contract"; `/wrap-up` does the rewrite). It lives on `main` and is
current on `main` after every session, even while an area's code waits on its branch. The
detail is elsewhere: the areas and their prompts in `docs/build-order.md`, mirrored by the
Build tracker in Nimbalyst; each area's brief as the final message of its session (Area 1's
predates that and is a file, `docs/reviews/area-1-projection.md`, which records Adam's
answers at the top); one line per session in `CHANGELOG.md`; the scope of the areas that
waited on a spec, as Adam settled it on 2026-11-04, in the Project O scope gaps doc
(https://claude.ai/artifact/2wd3EJdEYcY1uf3zpvFtW6).

## Areas

State is one of `not started`, `in progress`, `brief waiting for approval`, `merged`.

| # | Area | Spec | State | Last session, or what is left |
| --- | --- | --- | --- | --- |
| 1 | Channel state and projection (`core/`) | `specs/3-channel-state-and-projection.md` | merged | Adam's `approved` on 2026-10-27; spec corrections applied (e57728f), `area/projection` merged into `main` with `--no-ff` (d7465b8), `swift test` and CI green on `main`, branch and worktree removed, task `shipped`. |
| 2 | Object model and library format (`core/`, `formats/`) | `specs/1-objects-and-format.md` | merged | Adam's `approved` on 2026-10-28 with one reversal (a missing transition degrades to the channel default, then to a zero-second cut; 78902ef on the branch); spec corrections applied (cc404c0), `area/format` merged into `main` with `--no-ff` (70bf958), `swift test` and CI green on `main`, branch and worktree removed, task `shipped`. |
| 3 | Command vocabulary: grammar, parser and printer, validation, OSC mapping (`core/`) | `specs/2-commands.md` | merged | Adam's `approved` on 2026-10-28 with the recommended answers; spec corrections applied (fd2f4d2), `area/commands` merged into `main` with `--no-ff` (06a3ef1), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 4 | Engine spike (`engine/`): headless OEngine over OSC, two channels, two stacks, three hours clean | `specs/4-render-pipeline.md` §15 | merged | Adam's `approved` on 2026-10-31; `area/spike` merged (e735052); the soak fixes (2074bd6) and the §13 memory breakdown (87011b2) merged on his `approved`. Every display-side criterion of §15 held at the soak of 2026-11-02; the DeckLink criteria wait for the bench run with a card, which Adam has deferred to a window he sets aside. The display-only soak of 2026-11-16, the first of everything merged since, holds the display, GPU, audio and watchdog lines and fails late text and the two memory lines, both fixed on `main` since Area 14. |
| 5 | Render pipeline, the rest: 1080i weave, text cache, thumbnails, multiviewer, measurement | `specs/4-render-pipeline.md` | merged | Adam's `approved` on 2026-11-03 with every recommendation taken; Spec 4 §2, §10, §13, Spec 2 §6 and Spec 1 §5 corrected (e8e1e3f); `area/render` merged into `main` with `--no-ff` (5b3f6ed), branch and worktree removed, task `shipped`. The weave's capture-rig check (§16) joins the bench run. |
| 6 | Stacks and presets: slots, boxes, text styles, resolution order, blackout and mute, offset +1 | `specs/6-presets-and-text.md` | merged | Adam's `approved` on 2026-11-11 as built, with every reading in the brief and its recommended answers; the Spec 3 §6 correction and ADR 0008's acceptance on the branch (85b4e88), `area/presets` merged into `main` with `--no-ff` (af3c948), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Spec 1 §2's `weight` went into Area 11's block. |
| 7 | Output sinks: display per screen, DeckLink with weave, output transitions | `specs/4-render-pipeline.md` §10 | in progress | In progress on `area/sinks` since 2026-11-22, as bench verification and fixes (Adam's answer of 2026-11-04). That day a DeckLink SDI 4K went into the bench Mac with its SDI output cabled to its input, and a loopback test passed in every mode tried; its block in `docs/build-order.md` was written from that test and Adam said go the same day, taking every recommendation. Paused on 2026-11-22 while Adam moved the card's chassis; resumed on 2026-11-30 with the card reconnected. **At its stop for review since 2026-11-30** (a1b2e29; Now): faults 5 to 7, the display's latch beside a card master and the embedded audio's clock fixed with tests, the bars and clapper checks added, and the final runs on the loop clean for SDI frame accuracy, the bars and A/V at 1080p60, 1080i60 and 2160p30. On the branch since fb607d1: three of the loopback's faults fixed with tests, the frame stamp, `oengine capture`, the bench machine root and `soak.sh --capture`; the first ten-minute run with capture found the fifth and sixth faults, fixed since. The sinks, the encode pass and the switch and blackout mixes are on `main` since Area 4, the weave since Area 5, the embedded audio feed since Area 16. Adam's try of 2026-11-30, on the app built from the branch with the card at 2160p30 as the master, found his second screen repeating about one refresh in four for minutes (Decisions); traced next on the branch, which first rebases on `main` for the decoder fix merged that day (ca8d96a). |
| 8 | Media pool: hash IDs, index, import by copy, poster frames, missing state | `specs/8-media-pool.md` | merged | Adam's `approved` on 2026-11-14 as built, with every reading in the brief and its recommended answers, and no spec correction proposed; `area/media` merged into `main` with `--no-ff` (2c1b3d6), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 9 | Cues, lists and playlists: write/clear/hold, Go and Time triggers, sections, linked items, live pointer, next | `specs/7-cues-lists-and-playlists.md` | merged | Adam's `approved` on 2026-11-10 as built, with every reading in the brief and its recommended answers; `area/playlists` merged into `main` with `--no-ff` (af2209e), with its Spec 1 §4, §5 and Spec 5 §2, §4 corrections (e538f2b); `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. The gaps it named are accepted: a folder operation that fails on disk is only logged, and Area 12 takes the kept copies when it restores the last state. |
| 10 | Text editor: whole-list text document with cue breaks | `specs/11-edit-mode.md` | merged | Adam's `approved` on 2026-11-28, given once pasted cues were named by their text (G-53), with the brief's recommended answers (its readings as built, Find in the text editor waiting for v1.5, G-54); every spec correction (G-46 to G-54, with Spec 10 §4 and §8) went on the branch before its code; `area/text` merged into `main` with `--no-ff` (6a47cc8), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 11 | Variables: Time, Date, Timer and Popup slots, captions over OSC | `specs/6-presets-and-text.md` | merged | Adam's `approved` on 2026-11-11 as built, with every reading in the brief and its recommended answers, and no spec correction proposed; `area/variables` merged into `main` with `--no-ff` (d4333fa), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Labeled slots came with Area 17 (Spec 1 §3, Spec 6 §6–§7, as corrected 2026-11-29). |
| 12 | Log and saving: command log with sources, continuous save, launch snapshots | `specs/9-log-and-saving.md` | merged | Adam's `approved` on 2026-11-15 as built, with every reading in the brief and its recommended answers; the Spec 9 §6 and §10 correction applied on the branch (7dbdf7d), `area/saving` merged into `main` with `--no-ff` (327454f), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 13 | Show-mode UI (`app/`): three columns, grid, strip, preview and multiviewer, tabs, top bar, keyboard | `specs/10-show-mode-ui.md` | merged | Adam's `approved` on 2026-11-18 as built, with every reading in the brief and its recommended answers; the Spec 10 §14, §15 and §18 corrections applied on the branch (51abfca), `area/show` merged into `main` with `--no-ff` (02bff6f), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. He went over the app himself that day and found it generally ok, with problems pausing and seeking to track down later (Needs Adam, Decisions). The last stage's checks on a screen and the system's accessibility audit are still owed; Adam lifted his pause on display tests on 2026-11-18, in the Area 14 session, and neither has been run yet. Settings… and Bind a Key… came with Area 17, Lock Station and the lock tag with Area 18. |
| 14 | Edit mode, minimal: the Cues page with the inspector and palette, stack editor, channel sheet, preset editor with text styles, small editors for grades, transitions, audio transitions and macros; the render and uses queries | `specs/11-edit-mode.md` | merged | Adam's `approved` on 2026-11-28, with a twenty-minute soak of ef279ac accepted in place of a green three-hour run; every spec correction (G-8 to G-45, Specs 3, 4 and 9, American spelling) went on the branch before its code; `area/edit` merged into `main` with `--no-ff` (a08c5d2), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 15 | Macros, basic: command lists without guards, the clears tab | `specs/2-commands.md` | merged | Adam's `approved` on 2026-11-10 as built, with every reading in the brief; `area/macros` merged into `main` with `--no-ff` (8ae03ef), with its Spec 2 §3, §5, §6, §9 and Spec 1 §2 corrections (1894f17); `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 16 | Audio, basic: routing to numbered outputs, gain | `specs/4-render-pipeline.md` §11 | merged | Adam's `approved` on 2026-11-04 with every reading as built; `area/audio` merged into `main` with `--no-ff` (89641e9), branch and worktree removed, task `shipped`. The hardware path (a real device unplugged, a card) waits for the bench. |
| 17 | Settings: outputs, audio outputs, key bindings, media, startup and backup, the lock page, variables, tracking, thumbnails and engine, network, command bar | `specs/10-show-mode-ui.md` | merged | Adam's `approved` on 2026-11-29, after his answers to the brief took every recommendation and what they asked for was built on the branch: labeled timer and popup slots, the windows moving only on Keep, Spec 4 §2's clock chosen at launch; with the fixes from his tries (fields that keep the caret, checked by a sweep of every field in the app; a binding's command picked in the command browser). Every spec correction went on the branch before its code (0a4456d, f9b264d, 795f591); `area/settings` merged into `main` with `--no-ff` (94a3ffe), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Owed: the soak, in a graphics fix session Adam is planning; the black box's launch-only sinks, with Area 7. Its edit checks run in the engine since Area 18 filled them. |
| 18 | Operator lock: passcode in the Keychain, edit mode blocked | `specs/10-show-mode-ui.md` | merged | Adam's `approved` on 2026-11-29, given after he tried the lock by hand in the try-out app built from the branch, with the brief's readings as built; Spec 10 §3, §11 and §12 corrected on the branch before the code (9db1ec4), the bench-run gate lifted on `main` (2081a74); `area/lock` merged into `main` with `--no-ff` (f83da7b), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 19 | Engine API and first run: the local socket and the LAN API, topics and queries, the preview channel, first run | `specs/10-show-mode-ui.md` §2, §3 and §13 | merged | Adam's `approved` on 2026-11-16 as built, with every reading in the brief and its recommended answers; the Spec 4 §12 and Spec 10 §13 corrections applied on the branch (6554d0c), `area/api` merged into `main` with `--no-ff` (73ab889), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Its leftovers for Area 17 (a new campus name or API port reaching Bonjour and the listener only at the next launch; a screen's mode change moving only the output's window) came with Area 17. |
| v1.5 | After the pilot: runtime undo, library mode and local copies, NDI, live inputs, audio transitions, pre-flight report, optimize on import, macro guards and the scheduler, lookahead polish, distribution conventions | `docs/build-order.md` | not started | Specs wait until the pilot is scheduled. Each row has its own task in the Build tracker. |
| v2 | Slide designer, timelines and clocks, custom transitions, CCLI reporting | `docs/build-order.md` | not started | Deferred. |

## Now

**The A/V clock fix is in review since 2026-11-30**, on `fix/av-clock` (a9c2140, from
`main` at 7c4a7c5 and pushed; `swift test` green, CI green), from Adam's try of his baptism
clip (ProRes 4444 with alpha and sound) over the V/O that afternoon: a slight jitter, and
no sign anywhere in the app that anything had gone wrong. Two causes, both on `main` since
Areas 4 and 16: the clip's sound never opened (its 'chan' layout atom, padded to 64 bytes,
makes AVFoundation refuse a two-channel read that names no layout), so it played on a sound
clock with nothing behind it; and a clip with sound read its media time at the moment each
plan was built, so the build's own few milliseconds of wobble made frames hold one tick and
three by turns near each frame boundary. His answer: fix all on their own branch, and show
errors in the app both ways. Spec 4 §11 and §12 and Spec 10 §3, §7, §8 and §14 corrected
on the branch first (f9b7494). Built tests first, each test seen failing without its fix:
the decoder names the layout it reads in; the sound clock read at the frame's time (the
device's host time read once and advanced one tick a frame); a sound that can't be read
plays silent on the tick's clock from where it was, reported as `soundFailed` and logged
once in words; a clip played again after a pause no longer reads ahead by the pause; the
engine's `errors` badge; in the app, a red "Errors (N)" tag listing the errors of the last
five minutes with their times and Show Log, and a red "No sound" tag on the strip cell.
A try-out app built from the branch is in its worktree's `.build/xcode`, and the Desktop
shortcut opens it. Nothing of it is on `main` until his `approved`.

**The transport rework shipped on 2026-11-30** (7c4a7c5, on `main` and pushed, CI green),
on Adam's `approved`, given after he tried the app built from the branch, with the brief's
readings as built and its spec corrections (choice U-5's alternative; Spec 2 §3 and §6,
Spec 3 §4, §6 and §9, Spec 4 §6, Spec 10 §7 and §19). `main` now has `channel N seek
DURATION`, the Transport tab with its scrubber, and the fixes for a looping video frozen
after its first pass, play after stop holding its frame, and presses lost to redraws.
`swift test` green on the merged tree; `fix/transport` and its worktree removed; his try-out
app rebuilt from `main`.

**The decoder fix shipped on 2026-11-30** (ca8d96a, on `main` and pushed), on Adam's
`approved`, given after he tried the app built from the branch on his own media and found
it good, with the brief's readings as built. From his try that morning: a video on his
second screen looked jumpy and low in frame rate, with no drops counted. The cause had been
on `main` since Area 4: the decoder hands frames on in the order the file stores them, and
the frame queue's pick (Spec 4 §6) took them as presentation order, so a file with B-frames
got a new frame on about one tick in four, at uneven gaps. His message video (HEVC, 59.94
fps) and his H.264 backgrounds all have B-frames; the spike fixtures have none, so no soak
or capture run saw it. `main` now puts frames back in presentation order on the decode
thread, by the samples' decode times and the file's lead read from its sample table; the
out point waits for the B-frames before it; the demuxer's times are on the file's
timeline, after its edit list (every file with one lost its last frames at each loop's
end); the reader's empty edit marker is no longer sent to the decoder (the decode errors
every clip counted). `swift test` green on the merged tree; `fix/decode-order` and its
worktree removed; his try-out app rebuilt from `main`.

**Area 7, output sinks, is at its stop for review since 2026-11-30**, on `area/sinks`
(a1b2e29, rebased on `main` and pushed; `swift test` green but for one fixture-order
failure fixed in that commit), the card reconnected and the session resumed that night.
Fixed on the branch, each with tests: the sink sent the previous frame again while the card
still held two, and skipped the next (fault 5; now each frame once, in order, and again
only with under a frame of slack, counted in time); the card's clock gave the engine's
ticks its own time, so the watchdog read the Mac's uptime as a stall (fault 6; the card
paces the ticks, with Mac time as their reference); the run's first frames went to slots
already past (fault 7); the confidence screen, stepped on its own vsync beside a card
master, drifted into showing every second frame twice for minutes (now stepped on the
master's timeline, as Spec 4 §10 says); the embedded audio timed on the card's hardware
clock with a fixed three-frame lead (now its stream clock, leading by the picture's
measured latency); and the black box follows sinks an edit adds or remakes (Adam's answer
of 2026-11-29). The capture check gained the bars still (Spec 4 §16, Colour) and a clapper
scenario of 45 claps. The final runs on the loop, with ScreenConnect quiet: SDI frame
accuracy clean at 1080p60, 1080i60 (every woven frame's fields in order) and 2160p30,
nothing dropped or late on the card, no watchdog event; the bars exact (0 codes off) at all
three; A/V within a frame at all three (−6 to +11 ms at 1080p60, −23 to +11 at 1080i60, −7
to +17 at 2160p30). Still open: 2160p30 over the GPU budget on this iMac, as on `main`;
display re-presents at this card's drift (about one per 2.3 minutes, above Spec 4 §13's
"about one per five minutes"); three one-off events named in the stop's report; and, from
Adam's try of 2026-11-30, his second screen repeating about one refresh in four beside the
card at 2160p30 (Decisions). Records in the worktree's `.build/bench/`. The three-hour run
with capture waits for a window Adam sets, with the Mac to itself. The branch predates the
decoder fix and rebases on `main` before its next work.

Every other v1 area is merged, Area 18 the last on 2026-11-29 (f83da7b).

## Needs Adam

### Briefs waiting for approval

- **The A/V clock fix** (`fix/av-clock`, a9c2140; the brief is the final message of the
  session of 2026-11-30). It asks for `approved` to merge the branch into `main` with
  `--no-ff`, with its spec corrections (made on the branch first, on his word) and its
  readings (below) as built. Recommended: approve after a try of the app the Desktop
  shortcut now opens: the baptism clip over the V/O with its sound heard and no "No sound"
  tag, and a clip with sound paused and played again. The Errors tag shows only once the
  engine logs an error, so a good try may never show it; the tests and the render show it.

The transport rework's and the decoder fix's briefs were answered with `approved` on
2026-11-30, each after Adam's try of the app built from its branch.

### Decisions

- **Output 2 repeating beside a card master** (Adam's try of 2026-11-30). With output 1 on
  the card at 2160p30, the card is the master clock, and his second screen (output 2,
  1080p60) re-presented about one refresh in four for minutes from the moment the message
  video went up, each repeat followed by a jump of two ticks and standing in for a tick the
  card's output is due on; until then it had shown every tick. The black box rules out the
  ticks' GPU time and wobble in the card clock's tick stamps; the likelier cause is that
  tick's frame not finished on the GPU at the refresh that wants it, the card's 4K work
  queued before it, which needs the frames' completion times to show. His choice: traced
  right after the decoder fix, now merged, on `area/sinks` as part of Area 7's review,
  tests first. Until then, removing output 1 and relaunching makes the screen the master.

- **The soak Area 17 owes.** It touched the frame path (the encode pass, the sinks, the
  frame plan), so the definition of done wants a green soak; Adam delayed it to a graphics
  fix session he is planning and had the merge not wait for it (2026-11-29). It runs only
  on his word. Area 18 is off the frame path and owes none.

- **The black box's sinks.** It reads the presents of the sinks made at launch, so a run
  that remakes or adds an output doesn't count that output's frames there (the run's end
  summary reads the current sinks). Adam's answer: fixed when Area 7 resumes on the sinks.

- **Pausing and seeking in the app** (Adam's try of 2026-11-18, on `/tmp/o-try`). He had
  problems with both and said they can be tracked down later.
  - *Seeking* is on `main` since the transport rework (7c4a7c5), choice U-5 answered with
    its alternative on 2026-11-30.
  - *Pausing*: the engine's command log of that try has his pause, play and stop presses on
    channel 1, each answered `ok`, so what he saw went wrong after them. The transport
    rework fixed two faults that would show that way (play after stop held the frame it
    stopped on; a looping clip froze after its first pass), and `fix/av-clock` a third: a
    clip with sound, played again after a pause, read ahead by the length of the pause until
    the device's next buffer. He found the transport good on 2026-11-30.

- **What Area 13 still owes on a screen.** Display tests were paused when it shipped and
  Adam lifted the pause later on 2026-11-18; neither has run yet. Each wants a session of
  its own.
  - *The last stage by hand:* a real drag onto a cue, a strip cell and the pool; the list
    of channels, the small panels and the sheets; Import… and Replace with… with their
    file dialog; Reveal in Finder; the tags' lists and the banner; Tab, ⌥ with the arrows,
    ⌥Return and ⌃Return; VoiceOver listened to.
  - *The system's accessibility audit* (Spec 10 §18): a UI test under `xcodebuild`, not
    built. It takes the keyboard, the mouse and the screen, and this Mac needs his two
    commands once (Housekeeping). Area 17's confirmation panel and key recorder are
    tested through their logic, not yet by hand on a screen, and join that session. Adam
    tried Area 18's lock by hand on 2026-11-29 and found it good; whether that try took
    Forgot Passcode… through macOS's administrator dialog wasn't said, so that path, and
    the lock's sheets under VoiceOver, join it too.

- **Where the media root may live, later.** Spec 8 keeps v1's media root on the startup
  volume, outside Desktop, Documents and Downloads (§2, M-8), because macOS asks an
  ad-hoc-signed engine again after every update before it reads an external drive, a
  share or those folders (ADR 0007). Adam asked on 2026-11-07 to look into the
  alternative later: a media root anywhere, with access granted again after each update,
  or kept once builds are signed. It belongs with ADR 0007's revisit when the pilot is
  scheduled. Area 8 built the check (`MediaPlaces`, on `main`); Area 17's
  `edit machine mediaRoot` refuses such a root with it, in the running engine since Area
  18 filled the checks.

- **When the bench run happens.** Deferred by Adam on 2026-11-03 ("later") to a window he
  sets aside: the bench machine root (a copy of `tests/fixtures/spike/machine/` with the
  main output at the LED wall's format, as a DeckLink output if the bench has 12G) and
  `scripts/soak.sh tests/soak/spike.json`. He can run it without a session; its record
  answers the DeckLink criteria of §15, sets the §13 median window, shows whether the
  purgeable zone caps and what the thumbnail job costs, checks the weave on the capture
  rig, and the embedded audio feed against the clapper. The bench machine root is copied
  again from the spike fixtures first (Spec 6 §2): Area 6 changed the stacks, and in an
  older copy stack 2's default preset is preset 2, now the Clock, so the confidence screen
  would show only the time. Since Area 8, `soak.sh` runs the spike on APFS clones of both
  roots with `libraryMode` writable (Adam's answer to Area 8's plan), so the launch walk
  lands each generated file on its fixed id; the bench run is the first end-to-end run of
  that script change. Since Area 12, an `oengine run` on that root also writes its
  logs, its hourly black box, its snapshots and `state/last.json` there; the soak keeps its
  own black box folder. Adam lifted the gate for Areas 13, 14, 10, 17 and 18 on his word
  (Area 18's on 2026-11-29); Area 7's bench verification still waits on it. Since Area 19
  a display output opens only on the screen its device names, so `oengine soak` gives its
  display outputs the screens `--screens` names, or every screen of the Mac left to right;
  it holds the engine's Mach channel with a client of its own for the whole run, so the
  previews and the channel pictures are in the GPU time it judges, and fails the run when
  that client was sent nothing; and it reads the login keychain and opens the LAN listener
  unless `--no-lan` is given. The spike fixtures have no B-frames, so the bench run does
  not exercise the decoder fix; the real-file check does (Housekeeping).

### The attended run

- A second attended memory run is wanted only if the bench record shows the purgeable zone
  not capping: about ten minutes of the engine under Instruments' Allocations (`xctrace`,
  the purgeable category by call stack), in a window Adam sets aside. The display-only soak
  of 2026-11-16 showed it capping on this Mac: it grew from 23 MB to 57 MB over the first
  hour and a half and stood at 57 MB for the rest. So no attended run is wanted unless the
  bench record differs. The quick external check stays on `main`:
  `scripts/soak-memory-sample.sh`, with `--minutes 1 --at "0.25 0.75"` for a smoke run.

### Housekeeping

- **The engine writes to the roots it runs on.** Since Area 9 it writes edits; since Area 8
  every launch also walks the media and writes the hash cache (`machine/media-cache.json`),
  pool tiles (`machine/thumbnails/pool/`) and, on a writable machine, posters (`.posters/`)
  and index changes. With Area 12 a launched engine also writes `machine/logs/`,
  `machine/blackbox/`, `machine/snapshots/` and `machine/state/last.json`, removes the
  snapshots and logs retention no longer keeps, and a list restore writes a kept version
  under `library/versions/`. With Area 19 it also keeps `machine/.engine.lock` and
  `machine/engine.sock`, and a launch on a root without `library.json` or `machine.json`
  writes the first-run documents there. With Area 17 an edit of the audio
  outputs writes `machine/audio-outputs.json`. Since Area 18 it watches `machine.json` and
  writes its own back over a hand edit that changes the lock. Running `oengine` against
  `tests/fixtures/library-v1` therefore changes the fixture in the repository; the tests
  run on temporary copies (the harness refuses a media worker on `tests/fixtures/`), and
  the spike runs through `soak.sh` on clones.
- **`oengine run` reaches the Keychain and the network** (since Area 19). Unless
  `--no-lan` is given it reads its token from the login keychain, making a "Project O"
  item for the machine at the first launch, opens a WebSocket listener on the machine's
  `apiPort` and advertises `_projecto._tcp`. Since Area 18 it reads the passcode's item
  too (`passcode.<machine uuid>`), from the same thread, and with `--no-lan` keeps both in
  memory for the run and touches the Keychain not at all, so a hands-on run can try the
  lock. macOS may ask about the keychain items after an update, about the local network,
  or about incoming connections. Hands-on runs on the dev Mac pass `--no-lan`. The login
  keychain on the dev Mac holds "Project O" token items from earlier runs, the fixture
  machine's (`api-token.7a7a…`, written 2026-11-17) and Adam's own machine's
  (2026-11-24), and any passcode item his try of the lock made; the bench test of
  2026-11-29 left nothing behind.
- **Runs that open outputs** were paused on Adam's word on 2026-11-16 and allowed again by
  him later that day; paused again on 2026-11-18 as Area 13 shipped, and allowed again by
  him the same day in the Area 14 session. On 2026-11-28 he gave his go for Area 17's
  hands-on check on the external screen and the DeckLink loop, which ran that day. A soak,
  or any further run on the screens, still runs only on his word.
- **One run's watchdog events, not seen again.** After the engine began opening its audio
  devices beside its first frames (609b609, on `main` since Area 19's merge), one hands-on
  run with sound into BlackHole counted watchdog events, with no recovery and its outputs
  and meters as they should be, and that run's log wasn't kept. Every run since has counted
  none: the next one that day, then, once the pause was lifted, the same check repeated on
  the external screen, the relaunch and `--released` runs, a minute of the soak command,
  and Area 17's hands-on check. The three-hour soak logged a few one-off events of another
  kind, the external screen presenting nothing for just under fifty milliseconds, with no
  recovery, as the soak of 2026-11-02 did. The first run's stays one unexplained
  occurrence. The hand-check scripts of the Area 19 session are kept, uncommitted, in the
  main checkout's `.build/area-api-scratch/` (`onscreen-audio.sh`, `onscreen-relaunch.sh`,
  `onscreen-released.sh`, `onscreen-soak-smoke.sh`); Area 17's are in the main
  checkout's `.build/area-settings-scratch/`, and Area 18's renders in its
  `.build/area-lock-scratch/renders/`. Adam's try of 2026-11-30 logged watchdog events of
  that kind on both outputs (an output presenting nothing for 42 to 48 ms, no recovery),
  with the card at 2160p30 over the GPU budget.
- **GPU time on the dev Mac while it is in use.** On the evening of 2026-11-16 every
  on-screen run read a GPU time several times that morning's on the same scenario, near a
  whole tick at its worst, and so did runs with no window on a screen (`--released`). The
  frame path had not changed in between. The Mac was busy at the time, with a
  remote-control session capturing its screens and the window server working hard while no
  engine ran; that is the likely cause. Under it the engine did what Spec 4 §12 asks: every
  output frame was presented, none dropped or late, no watchdog event, no audio underrun,
  and the previews and channel pictures gave way. The three-hour soak that started minutes
  later, a release build with both screens covered, read a GPU time well inside its budget
  in every half hour. On 2026-11-21 that was separated out: a soak's stack pass read
  12.8 ms on every tick for the twenty-two minutes a ScreenConnect session captured the
  screens, starting and ending within a second of it (`log show` with the predicate
  `process == "ScreenConnect" OR process == "replayd"`), and under 1.2 ms before and after.
  The same day a passing memory warning from the system made the engine shrink its text
  cache, as Spec 4 §12 says, and a jump back to an old cue then counted late text; the
  run's `pressure:` and `text cache:` lines say when that happened. On 2026-11-27
  ScreenConnect was seen taking a ten-second capture every twenty minutes with nobody
  connected; one began nineteen minutes of slow stack passes and about 12 MB more
  footprint, with no frame dropped or late. Adam can't quit it and wants the engine to cope
  (2026-11-28), so a soak's GPU and footprint lines are read against `log show`'s capture
  times (`replayd`, `hasStarted=1`).
- **How the display-only soak was run** (2026-11-16): `scripts/soak.sh` unchanged, with
  `--no-lan`, `--screens` naming both screens and `--machine` a copy of the spike machine
  root whose audio output names BlackHole, so the audio path ran and the room stayed
  silent; both outputs at the fixture's 1920 by 1080, not the LED wall's format. The script
  removes its clone of the roots at the end, and the engine's own logs with it, so a copy
  of `machine/logs` was taken every two minutes while it ran.
- **An app test that timed out once.** `ScriptedEngineTests`' test that sends events to
  every client waited its five seconds for a client that never connected, once, in one run
  of the app's tests on 2026-11-17. It passed in twelve reruns of its suites and in every
  full run since. Nothing was changed for it.
- **Adam's try-out of the app.** He launches it himself: the Xcode-built app
  (`Build/Products/Debug/Project O.app`, built with
  `xcodebuild -project app/ProjectO.xcodeproj -scheme "Project O" -configuration Debug -derivedDataPath .build/xcode build`),
  on his roots in `~/Project O`, with his own motion backgrounds, which are licensed and
  never in the repository. It is built from `main` in the main checkout's `.build/xcode`,
  rebuilt after each merge (the transport rework's on 2026-11-30); its engine reads and writes
  the real login keychain. A debug engine misses frames under his 1080p backgrounds, so
  the app carries the release engine and no performance reading is taken from a debug
  one. A branch's own build, for a try before its merge, is in its worktree's
  `.build/xcode` (the `area/sinks` one he ran on 2026-11-30 is there still). He opens it
  from the Desktop shortcut "Project O (test build)", a Finder alias that
  `.build/desktop-icon/make <app>` in the main checkout repoints; since 2026-11-30 it opens
  the `fix/av-clock` build, and goes back to `main`'s when that branch merges or goes.
- **UI tests on this Mac** need two commands only Adam can give, once:
  `sudo DevToolsSecurity -enable` and
  `sudo automationmodetool enable-automationmode-without-authentication`. They take the
  keyboard, the mouse and the screen, so they run only on his go.
- **A thumbnail test that timed out once.** `ThumbnailTests`' warm-the-live-list test waits
  for the thumbnail job on a real GPU; in one full local run during Area 12 it gave up
  before the job finished, and it passed on the next full run and alone. It didn't recur
  since. Worth watching on the bench; nothing was changed for it.
- **The real-Trash check.** `O_REAL_TRASH=1 swift test --filter MediaTrashTests` moves a
  few-byte file into the Trash and back; it passed on the dev Mac on 2026-11-14 from a
  process without Full Disk Access, and ordinary runs skip it. Worth rerunning by hand after
  a macOS update.
- **The real-Keychain check** (since Area 18). `O_REAL_KEYCHAIN=1 swift test --filter
  KeychainTests` writes, reads and removes "Project O" items under made-up accounts in the
  login keychain, through the engine's store and its keeper; it passed on the dev Mac on
  2026-11-29 at Adam's go, leaving nothing behind, and ordinary runs skip it. Worth
  rerunning by hand after a macOS update.
- **The real-file playback check** (since the decoder fix).
  `O_PLAYBACK_FILE=<path> swift test --filter VideoSourceTests/test_aRealFilePlaysEveryFrame`
  plays a file through the decoder for twenty seconds of a 60 Hz tick and fails a repeat
  the file's rate doesn't explain, a frame out of order, a skipped frame or a decode error;
  licensed media stays out of the repository. It passed on 2026-11-30 for Adam's message
  video and two of his backgrounds, read from `~/Project O`. Worth running on a new kind of
  file before a service. The session's tools for reading a file's sample order, decode
  times and lead are kept, uncommitted, in the main checkout's
  `.build/decode-order-scratch/`.
- **A file's sound, by hand** (since the A/V clock fix). The probes that found why Adam's
  baptism clip's sound wouldn't open read a file's sound description and try the reader's
  settings on it, read-only: `audioopen` in the main checkout's `.build/jitter-scratch/`,
  and `variants`, `boxes.py` and `mono` in `fix/av-clock`'s worktree's
  `.build/layout-scratch/` (copied to the main checkout when the worktree goes). A file
  whose sound plays silent in the app is worth a run of them before a service. Only stereo
  and mono files were tried; a 5.1 file, which the decoder now asks to fold down to stereo,
  has not been.
- **A bug outside Area 9:** `OEngineCommandLine.drive` passes `--library` where the machine
  root goes. To fix in a tooling session, as Adam's answer to the Area 9 brief took.
- **DM Sans on the dev and bench Mac.** It is installed there, as a variable font and as
  LCBC's static faces, so the engine uses the installed copy and logs the clash once at
  launch (T-7); the bundled copy draws where DM Sans isn't installed. The font tests inject
  the installed set, so they run alike everywhere.
- **The Build tracker mirrors `docs/build-order.md`** (5291cef, 2026-11-08): every task
  whose area has a block holds the common preamble and that block verbatim, with its
  dependencies from the block's "Starts after" line. Areas 14 and 10 are `shipped` since
  2026-11-28 and Areas 17 and 18 since 2026-11-29, each with its merge commit linked;
  Area 7's is `in progress`. The decoder fix, the transport rework and the A/V clock fix
  are not areas and have no task.
- **Interaction limit expires 2027-04-30** (16:00 UTC). Until then only collaborators can
  open issues and pull requests or comment on the public repository. Renew it before that
  date (Settings, Moderation options, Interaction limits: collaborators only, six months),
  or anyone with a GitHub account can open them.
- **Licence:** LCBC to choose before contributions open; set up a contributor agreement
  first.
- **The bench Mac is the only place the hardware tests run.** Since 962dd4b the hosted test
  step sets `O_HOSTED_RUNNER`, which makes the Metal and codec tests skip there with a
  visible message, because the runner's virtual GPU or VideoToolbox stalled some runs in a
  kernel call nothing could kill. Area 8's real-frame poster tests skip there too, and so
  do the decoder fix's playback tests; its frame-order tests need no decoder and run
  there. Area 19's Mach, socket and loopback WebSocket tests do run there; the runner is
  slower than the dev Mac, and tests of Area 19 that leaned on timing failed there until
  they were made to wait on what they were waiting for. A self-hosted runner on the bench
  Mac, without the variable, is what should run the goldens, the decode tests and the
  soak; until it exists, `swift test` on the bench by hand is the proof, as CLAUDE.md says.
  GitHub's macOS runner queue cancels a job after fifteen minutes of waiting when several
  pushes land together, as it did to the decoder fix's branch run on 2026-11-30;
  `gh run rerun <id> --failed` is the remedy.
- **GitHub Actions billing** no longer blocks CI: on the public repository standard hosted
  runners are free. The ProductionLCBC account's payment problem (Settings, Billing and
  plans) matters again only if the repository goes private or a paid feature is wanted.
- **Tests that skip.** `EmbeddedAudioFeedTests`' unavailable-sink test skips wherever
  `vendor/DeckLinkSDK` is present ("a card may be present"), as in the main checkout and in
  a worktree with the SDK linked in; `MediaTrashTests`' real-Trash test skips everywhere
  unless `O_REAL_TRASH=1`, `KeychainTests`' bench test unless `O_REAL_KEYCHAIN=1`, and
  `VideoSourceTests`' real-file check unless `O_PLAYBACK_FILE` names a file.

### Spec interpretations made so far

The A/V clock fix's wait for Adam with its brief (2026-11-30); they are the first rows
below. The transport rework's and the decoder fix's were answered with their `approved` on
2026-11-30; they follow, then Area 18's, answered with its `approved` on 2026-11-29. Area
18's plan's readings
and decisions, answered in his form of 2026-11-29, are in Spec 10's text (9db1ec4); his
answers at its first stop (an administrator's authorization good for one reset; a
`machine.json` that doesn't read or goes while the station is locked written back; a
garbled or later version's passcode item read as unreadable) are built. Area 17's,
approved on 2026-11-29, are on this page as it stood at f7c087a, and its answers in the
specs' text (0a4456d, f9b264d, 795f591). Area 10's, approved on 2026-11-28, are on this
page as it stood at 0576844, and its answers in Spec 11 §14 (G-46 to G-54); Area 14's at
2f926fb, and Area 13's at 6fb5205. Earlier areas' readings were approved with their briefs
and are in the specs' text, the briefs, or this page as it stood before: Area 19's at
8a82ec6, Area 12's at f60a952, Area 8's at a8e741b, Area 11's at 4096ede, Area 6's at
a77bf69, Area 9's at f4b43ac, Area 15's on 2026-11-10, Area 16's on 2026-11-04, Area 5's
on 2026-11-03, and Area 4's in 7032182.

| Spec | Left open | Chosen | Alternative |
| --- | --- | --- | --- |
| Spec 4 §11 as corrected 2026-11-30, "advanced one tick per frame" | Which tick: the master's nominal period, or the time each tick's clock stamps | The master rate's nominal period, held per sounding instance; half a tick of drift from the device's clock reads it again, so a master a hair off its nominal rate shows as one uneven step now and then, as any rate mismatch does (A/V clock fix, waiting) | The master clock's own tick stamps, which share no timebase with a device on the card's stream clock or a software device |
| Spec 4 §11 as corrected 2026-11-30, "read again ... after a pause" | Whether a resumed sound's clock goes on from the last delivery or from the resume | From the resume: the device's host time is stamped as the sound plays again, so its media time stands where it paused (it had read ahead by the pause until the next buffer, a fault found on the way) (A/V clock fix, waiting) | Left as it was, the first frames after `play` running ahead for a buffer |
| Spec 4 §12 as corrected 2026-11-30, "A file's sound can't be read" | Where the tick's clock takes over, and whether the sound is tried again | At the time the picture was read at, so it goes on without a jump; the sound stays off for the rest of the write, a seek, a play after stop or an output edit not opening it again, so it is logged once; the reader's technical line is a warning and the control loop's sentence the one error (A/V clock fix, waiting) | Each seek trying the sound again, and logging again |
| Spec 4 §12 as corrected 2026-11-30, the same row | Which instances it covers | The live instance and the outgoing one of a transition; a sound tail already without its picture runs out its fade (A/V clock fix, waiting) | The live instance alone |
| Spec 4 §11, the decoder's output | The layout to name for the two channels it reads | Stereo for two, mono for one, the channels in order for more; a mono file reads the same both sides as before; a 5.1 file is folded down by AVFoundation, not tried (A/V clock fix, waiting) | Passthrough of the file's own format, with a conversion of the engine's own on the decode thread |
| Spec 10 §3 as corrected 2026-11-30, the `errors` badge | Which lines, in what order, on what clock, kept how long | Error and severe lines; `recent` newest first, as the app lists them; `at` in UTC to the second; the window read on the wall clock the lines are stamped by; the last thousand error lines kept for the count, apart from the log's other lines (A/V clock fix, waiting) | Warnings counted too; `recent` oldest first |
| Spec 10 §8 and §14 as corrected 2026-11-30, the Errors tag | Its list and Show Log, and edit mode | Each line "19:02  the engine's words", newest first, then "and N earlier errors, in the log" when there are more than the twenty sent, then Show Log, which reveals the machine root's `logs` folder (the root while there is none); shown in edit mode too, where it turns the engine pill amber (A/V clock fix, waiting) | A submenu under the engine pill in edit mode; Show Log opening the newest log file |
| Spec 10 §7 as corrected 2026-11-30, the "No sound" tag | Where on the cell | After "missing", before "reset", in red, while `soundFailed` stands (A/V clock fix, waiting) | Over the picture |
| Spec 10 §19, choice U-5 | Whether "the transport ... lack[s] a seeker head" (Adam, 2026-11-30) asks for seeking now | U-5's alternative: `channel N seek DURATION` with its projection and engine work, the specs corrected on the branch first (transport rework, approved 2026-11-30) | The bar redrawn as position only, seeking left for v1.5 |
| Spec 2 §3, `channel N seek DURATION` | Absolute or relative; its lock and undo classes | Absolute, from the in-point; Back 10 and Ahead 10 are the app's own sums from its position; passes lock and is runtime undo, as `play`, `pause` and `stop` (transport rework, approved 2026-11-30) | A relative form (`seek +10`) in the vocabulary |
| Spec 3 §4, a seek's state | What a seek changes in the state, and on what it does nothing | Nothing but a stopped clip's transport, which becomes paused so the frame sought shows; `noop` on text, empty, missing media and stills (transport rework, approved 2026-11-30) | A stopped clip left stopped on its poster, the position kept for Play, which needs a new state field |
| Spec 4 §6, Seeking | What shows while the new reader pre-rolls; where past the end goes | The picture held at its media time (a stopped clip's poster), its sound paused, then a cut to the frame showing at the position; past the end held a millisecond short of the out-point, so a seek never ends the item or fires its `clear` (transport rework, approved 2026-11-30) | Black or the poster at once; a seek to the end running the end behavior |
| Spec 4 §6, the decoder count | Whether a seek's second reader counts against the channel's decoder cap | Not counted: it lives only until its first frame, as a transition's incoming beside its outgoing (transport rework, approved 2026-11-30) | Counted, a seek refused or stepping on another instance at the cap |
| Spec 10 §7, the scrubber | Seek while dragging, or once | One seek where the head is let go, the time under it shown meanwhile, so the output takes one pre-roll; a click seeks at once (transport rework, approved 2026-11-30) | Seeks sent as the head moves, scrubbing on air |
| Spec 10 §7, the steps | How far Back, Ahead and the arrow keys move | Ten seconds for the buttons; five for VoiceOver's and the arrow keys' steps on the focused scrubber (transport rework, approved 2026-11-30) | Other steps, or a setting |
| Spec 10 §7, the head after a seek | Where the head stands until the engine reports the new position | At the position sought, counting on while the media plays, until the engine's next `channels` event for that channel (transport rework, approved 2026-11-30) | The app's estimate from the last report, which jumps back for up to a second |
| Spec 10 §7, "a press is never lost to a redraw" | How the strip and the other tabs, which draw themselves anew on every `channels` event, keep a press | While one of their buttons is held the region keeps its views, and draws anew on the window's next quarter-second tick after it is let go (transport rework, approved 2026-11-30) | Every cell and tile updated in place, a larger rewrite of the strip |
| Spec 4 §6, the frame queue: "takes the newest frame at or before the instance's media time" | The decoder hands frames on in the order the file stores them, which with B-frames isn't presentation order; where they are put back in order | On the decode thread, before the queue, so the queue and its pick stay as they were: the newest by presentation time is then the newest pushed (decoder fix, approved 2026-11-30) | A queue whose pick searches every frame by time, which breaks the ring's release of older frames |
| Spec 4 §6, the frame queue, with B-frames | When a decoded frame may go on to the queue | Once nothing still to be read can be shown before it: the samples' decode times less the file's lead (the most a sample is shown before its decode time), read from the file's sample table when the reader opens, the largest seen so far where the table can't be read; no more than sixteen held; a frame earlier than one already sent is dropped, counted and logged once (Spec 4 §12) (decoder fix, approved 2026-11-30) | A fixed reorder depth read from the codec's parameter sets, which needs a bitstream parser; VideoToolbox's own temporal processing, which didn't reorder on this Mac |
| Spec 4 §6, Trims, Loops and End of media | In and out points on which times, for a file with an edit list | The file's timeline after its edit list, as the decoder stamps its frames and as the asset's duration counts; the reader's empty edit marker skipped, not decoded (decoder fix, approved 2026-11-30) | The media's own times, as the demuxer gave them, which ended each pass early by the edit's offset |
| Spec 4 §6, Loops: "switches readers on the exact frame" | Where the reader stops when a frame shown after the out point is stored before B-frames shown before it | Once nothing still to be read is shown before the out point; a sample shown after it but stored earlier is decoded, as the B-frames need it, and its own frame dropped (decoder fix, approved 2026-11-30) | At the first sample shown at or after the out point, which loses the B-frames before it |
| Spec 4 §5, the decoder pool of eight | Where the frames held for reordering come from | The decoder's pool, inside its headroom: at most three held for Adam's files and the test clips, and the pool figure the metrics report left as it was (decoder fix, approved 2026-11-30) | A larger pool figure for files that need reordering |
| Spec 10 §12, "a salted hash (PBKDF2)" | The hash's parameters and the item's form | PBKDF2 with HMAC-SHA256 through the system's CommonCrypto (no package, no ADR, as CryptoKit needed none); a 16-byte random salt; 600,000 iterations for a new hash, the count kept in the item so any count checks; the passcode in its NFC form, so the same letters typed two ways match; the item JSON with sorted keys under `passcode.<machine uuid>` (Area 18, approved 2026-11-29) | Another count or function; a binary item |
| Spec 10 §2 and §12, reading the two items | In what order, and on what thread | One serial Keychain thread for both items, the passcode first, then the token; every write after on the same thread, in order; the LAN listener takes its token from there (Area 18, approved 2026-11-29) | Each item read on a thread of its own, as Area 19 read the token |
| Spec 10 §12, "Each request but `token` writes a note" | An `unlock` with the right passcode while the station isn't locked | Answered `ok`, with no note and no event, since nothing changed (Area 18, approved 2026-11-29) | An `unlocked` note anyway |
| Spec 10 §12, `resetPasscode` | A reset while the station isn't locked | The passcode forgotten and its item removed, noted `passcodeReset` with `unlocked` false (Area 18, approved 2026-11-29) | Refused, with nothing to unlock |
| Spec 10 §12 and §3, the unlock's answer | Whether `ok` comes before or after what the unlock changed | After that build's `library` event (cause `lock`) and `engine` event, so the app sees the station unlocked first (Area 18, approved 2026-11-29) | At once, from the request's own thread |
| Spec 10 §12 as corrected 2026-11-29, on disk | A hand change to `machine.json` that leaves the lock alone, while the engine runs | Not read, as before Area 18, and written over when the engine next writes `machine.json` for an edit of its own; it takes effect at the next launch only if nothing wrote over it (Area 18, approved 2026-11-29) | Read while the engine runs, which is a reload of the machine settings the engine has never done |
| Spec 10 §11 and Spec 5 §6, the checks Area 17 built | Where each fact comes from, and before it is read | The devices as the `devices` topic last read them; the fonts read at launch and at each `fonts` query; the media places and the machine root from the launch; the time zones Foundation knows; a check whose fact isn't read yet is left out, as the harness leaves them (Area 18, approved 2026-11-29) | Refusing the edit until every fact is read |
| Spec 10 §12, "after five, it says when to try again" | How, and what the controls do meanwhile | "Too many wrong passcodes. Try again in 0:42.", counting down each second on the app's clock; Unlock sends nothing until then; the line goes when the time is up (Area 18, approved 2026-11-29) | The time of day it opens again |
| Spec 10 §11, the token's row | What Show, Copy and New Token… show | Show until Hide or the page closes; Copy puts it on the pasteboard without showing it; New Token… shows the new one, to hand to the remotes (Area 18, approved 2026-11-29) | New Token… leaving it hidden |
| Spec 10 §4 and §12, when the lock's controls are disabled | Each one's rule | Lock Station: disabled while unlocked and the passcode can't be read; locked, it always opens the unlock sheet, which holds Forgot Passcode…, the way out. Set or Change Passcode… works under the lock (one of the lock's own controls); Forgot Passcode… is disabled only while unlocked with no passcode set (Area 18, approved 2026-11-29) | Lock Station disabled whenever the passcode can't be read |
| Spec 10 §11 as corrected 2026-11-29, Settings under the lock | Which of a page's actions that aren't edits keep working | Those §12 lists: Take a Snapshot Now, Reveal Snapshots in Finder, the token's Show and Copy; Login Items in System Settings… and Restore a Snapshot… stay disabled (Area 18, approved 2026-11-29) | Login Items enabled too, since it changes nothing of the show |
| Spec 10 §4, where the lock's sheets show | The window each opens on | From Lock Station, the menu and the tag, sheets on the main window; from Roles and lock, Set or Change Passcode… and the reset's message on the Settings window, and Unlock in its field on the page (Area 18, approved 2026-11-29) | Every lock sheet on the main window |
| Spec 10 §8, the lock tag | Its look and place | "Locked" as a red tag after the live position and Back to Live, on the left as §8 places it; hidden in edit mode, which the lock closes (Area 18, approved 2026-11-29) | Among the tags at the right |
| Spec 10 §12, the passcode sheet and the reset's message | The second field, the checks, the message's form | The second field reads "Type it again"; four characters and the two agreeing are checked before anything is sent; after a reset, a small sheet "Passcode removed" with the sentence and OK (Area 18, approved 2026-11-29) | An alert for the reset |

### Spec corrections proposed

The A/V clock fix's corrections were made on `fix/av-clock` before the code, on Adam's word
of 2026-11-30 (f9b7494), and reach `main` with its merge: Spec 4 §11, the audio clock read at
the frame's time and a sound that can't be read playing silent on the tick's clock; Spec 4
§12's row for it; Spec 10 §3's `soundFailed` and `errors` badge, §7's "No sound" tag, §8's
and §14's Errors tag. The transport rework's corrections were made on its branch before the
code, on Adam's word of 2026-11-30 (d504c0a), and are on `main` with its merge: Spec 10 §7's Transport tab
rewritten with the seek head and §19's U-5 answered with its alternative; Spec 2 §3's
`channel N seek DURATION` row and §6's OSC example; Spec 3 §4's seek semantics, §6's `seek`
effect and §9's rows 25 and 26; Spec 4 §6's Seeking paragraph, and its Loops paragraph
saying the queue is read at a time that keeps rising (the code had wrapped it).
The decoder fix follows Spec 4 §6 as written: "the newest frame at or before the
instance's media time" is what the old code broke. Area 18's corrections were each made
before the code they govern, on Adam's word: Spec 4 §15 and Spec 10 §16, the gate lifted
(2081a74); Spec 10 §3, §11 and §12, on its answers to the plan (9db1ec4).

## Next

**The A/V clock fix** waits for Adam's answer to its brief, after his try of the app the
Desktop shortcut opens on his baptism clip; on `approved` it merges into `main` with
`--no-ff` from that session, the Desktop shortcut goes back to `main`'s rebuilt app, and
`area/sinks` rebases on `main` with it and the transport rework.

**Area 7 — Output sinks** (branch `area/sinks`) is the one v1 area not yet merged. It is
at its stop for review since 2026-11-30; its next work, on Adam's choice of that day, is
tracing his second screen's repeats beside the card, tests first, after rebasing on `main`,
which has the decoder fix since that day (ca8d96a). It runs from the common preamble in
`docs/build-order.md` and its own block there, verbatim:

```
Read docs/STATUS.md, then CLAUDE.md. Work on exactly one area from
docs/build-order.md, named below. Set its task in the Build tracker to "in
progress". Read its spec in full and only the sections of other specs you need.
Propose a plan before writing code and wait for my OK. Then tests first, then the
implementation, in small commits that name the spec section. Every public function
gets a doc comment quoting the spec section it implements. When the spec is silent
or ambiguous, ask me before guessing. When swift test is green, run /wrap-up, which
commits the CHANGELOG.md line, the area's "in review" status and docs/STATUS.md on
main and leaves the code on the branch, then end with the brief as your final
message under the four headings in CLAUDE.md. Then stop. Merge only when I write
"approved".
```

```
Area: 7, output sinks, as bench verification and fixes (Adam's answer of 2026-11-04),
written from the loopback test of 2026-11-22. Spec: docs/specs/4-render-pipeline.md §10
and §15's DeckLink, capture and A/V lines, with §2 for the DeckLink clock, §11 for
embedded audio, §12's DeckLink row and §16's weave and colour tests; Spec 1 §3 for an
output's format. The bench Mac's DeckLink SDI 4K (decklink:154e100e; 6G, no 12G) has
its SDI output cabled to its own input: that loop is the capture rig. On main: the
display and DeckLink sinks, the encode pass with the switch and blackout mixes and the
weave, the embedded audio feed, and the soak command. Fix first, tests first, what the
loopback found: an interlaced output's frames scheduled for two frame periods, so 1080i
plays at half rate; embedded audio timed on the card's hardware clock while the picture
plays on its stream clock, a frame apart after the engine's start; a stop the sink asked
for reported as the card stopping; the card's mode rates listed unreduced. Then the
capture check: input capture in the DeckLink module's C face; a frame stamp the v210
encode writes into each field's first line, only under a test option; oengine capture,
which checks every stamp once and in order, the fields' order and pairing, a clapper
fixture's flash against its click, and a bars still's code values; soak.sh --capture.
Then the bench machine root, copied again from the spike fixtures with output 1 (stack
1) on the card at 1080p60 in place of the wall's display, since §15's wall assumed 12G
(Adam's answer of 2026-11-22; §15 corrected on the branch first), and short runs on the
loop at 1080p60, 1080i60 and 2160p30. Stop for review there. The three-hour run with
capture waits for a window Adam sets, with the Mac to itself.
```

**Besides Area 7:**

- **The bench run with the card** happens whenever Adam sets a window, with the bench
  machine root copied again from the spike fixtures first. It must pass before Area 7's
  bench verification; its DeckLink and capture lines are owed before the pilot.
- **The screen sessions Areas 13, 17 and 18 owe** (Decisions) and **the soak Area 17
  owes** run on Adam's word, each in a session of its own.
- **v1.5** waits for the pilot to be scheduled: each of its rows needs a spec first.
- **Spec 5 has no area of its own.** Its engine side landed with Area 9 (the edit path, the
  writer and changes on disk), Area 8 (the media edits and the defaults edits), Area 12
  (edit undo and redo, and the restores), Area 14 (the edits of the library's and the
  machine's objects), Area 17 (outputs, audio outputs, key bindings and the machine
  settings) and Area 18 (the lock's edit).
