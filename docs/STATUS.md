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
| 7 | Output sinks: display per screen, DeckLink with weave, output transitions | `specs/4-render-pipeline.md` §10 | in progress | In progress on `area/sinks` since 2026-11-22, as bench verification and fixes (Adam's answer of 2026-11-04). That day a DeckLink SDI 4K went into the bench Mac with its SDI output cabled to its input, and a loopback test passed in every mode tried; its block in `docs/build-order.md` was written from that test and Adam said go the same day, taking every recommendation. **Paused on 2026-11-22** while Adam moves the card's chassis; it resumes when he has reconnected it. On the branch (fb607d1, pushed): three of the loopback's faults fixed with tests, the frame stamp, `oengine capture`, the bench machine root and `soak.sh --capture`. The first ten-minute run with capture, at 1080p60, passed A/V and failed frame accuracy, and found a fifth and a sixth fault in the engine, not yet fixed. The sinks, the encode pass and the switch and blackout mixes are on `main` since Area 4, the weave since Area 5, the embedded audio feed since Area 16. Area 17's branch touches the same files (the encode pass, the DeckLink sink, the frame plan, the engine process), additively; whichever merges second rebases. |
| 8 | Media pool: hash IDs, index, import by copy, poster frames, missing state | `specs/8-media-pool.md` | merged | Adam's `approved` on 2026-11-14 as built, with every reading in the brief and its recommended answers, and no spec correction proposed; `area/media` merged into `main` with `--no-ff` (2c1b3d6), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 9 | Cues, lists and playlists: write/clear/hold, Go and Time triggers, sections, linked items, live pointer, next | `specs/7-cues-lists-and-playlists.md` | merged | Adam's `approved` on 2026-11-10 as built, with every reading in the brief and its recommended answers; `area/playlists` merged into `main` with `--no-ff` (af2209e), with its Spec 1 §4, §5 and Spec 5 §2, §4 corrections (e538f2b); `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. The gaps it named are accepted: a folder operation that fails on disk is only logged, and Area 12 takes the kept copies when it restores the last state. |
| 10 | Text editor: whole-list text document with cue breaks | `specs/11-edit-mode.md` | merged | Adam's `approved` on 2026-11-28, given once pasted cues were named by their text (G-53), with the brief's recommended answers (its readings as built, Find in the text editor waiting for v1.5, G-54); every spec correction (G-46 to G-54, with Spec 10 §4 and §8) went on the branch before its code; `area/text` merged into `main` with `--no-ff` (6a47cc8), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 11 | Variables: Time, Date, Timer and Popup slots, captions over OSC | `specs/6-presets-and-text.md` | merged | Adam's `approved` on 2026-11-11 as built, with every reading in the brief and its recommended answers, and no spec correction proposed; `area/variables` merged into `main` with `--no-ff` (d4333fa), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Labeled slots, which Adam asked for at Area 17's second stop, are a proposed spec change (Needs Adam). |
| 12 | Log and saving: command log with sources, continuous save, launch snapshots | `specs/9-log-and-saving.md` | merged | Adam's `approved` on 2026-11-15 as built, with every reading in the brief and its recommended answers; the Spec 9 §6 and §10 correction applied on the branch (7dbdf7d), `area/saving` merged into `main` with `--no-ff` (327454f), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 13 | Show-mode UI (`app/`): three columns, grid, strip, preview and multiviewer, tabs, top bar, keyboard | `specs/10-show-mode-ui.md` | merged | Adam's `approved` on 2026-11-18 as built, with every reading in the brief and its recommended answers; the Spec 10 §14, §15 and §18 corrections applied on the branch (51abfca), `area/show` merged into `main` with `--no-ff` (02bff6f), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. He went over the app himself that day and found it generally ok, with problems pausing and seeking to track down later (Needs Adam, Decisions). The last stage's checks on a screen and the system's accessibility audit are still owed; Adam lifted his pause on display tests on 2026-11-18, in the Area 14 session, and neither has been run yet. Settings… and Bind a Key… are built on `area/settings` (Area 17); Lock Station and the lock tag wait for Area 18, each there and disabled. |
| 14 | Edit mode, minimal: the Cues page with the inspector and palette, stack editor, channel sheet, preset editor with text styles, small editors for grades, transitions, audio transitions and macros; the render and uses queries | `specs/11-edit-mode.md` | merged | Adam's `approved` on 2026-11-28, with a twenty-minute soak of ef279ac accepted in place of a green three-hour run; every spec correction (G-8 to G-45, Specs 3, 4 and 9, American spelling) went on the branch before its code; `area/edit` merged into `main` with `--no-ff` (a08c5d2), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 15 | Macros, basic: command lists without guards, the clears tab | `specs/2-commands.md` | merged | Adam's `approved` on 2026-11-10 as built, with every reading in the brief; `area/macros` merged into `main` with `--no-ff` (8ae03ef), with its Spec 2 §3, §5, §6, §9 and Spec 1 §2 corrections (1894f17); `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. |
| 16 | Audio, basic: routing to numbered outputs, gain | `specs/4-render-pipeline.md` §11 | merged | Adam's `approved` on 2026-11-04 with every reading as built; `area/audio` merged into `main` with `--no-ff` (89641e9), branch and worktree removed, task `shipped`. The hardware path (a real device unplugged, a card) waits for the bench. |
| 17 | Settings: outputs, audio outputs, key bindings, media, startup and backup, the lock page, variables, tracking, thumbnails and engine, network, command bar | `specs/10-show-mode-ui.md` | brief waiting for approval | In review on `area/settings` (00a6ad0, pushed; `swift test` green there, CI green) since 2026-11-28, built tests first in two stages with a stop for review after each, both answered by Adam the same day, the specs corrected on his answers to its plan before the code (0a4456d). On his try of 2026-11-29 the Settings window was fixed (a584637): fields keep their focus while the engine talks, a new key binding is no longer removed, the recorder counts down and stops on its own, audio channels, the fallback font and the time zone are menus, the OSC targets a row each. Then, on his word at the review, a binding's command is picked in the macro editor's command browser and the Key bindings page has a section per device (Spec 10 §11 corrected first, f9b264d; 00a6ad0). Its brief, the final message of its session, asks for the readings as built, two things Spec 10 §4 and §11 say that the app doesn't do yet, the labeled timer and popup slots he asked for at the second stop, the master clock chosen at launch recorded in Spec 4 §2, and a soak of the branch, which he has delayed to a graphics fix session he is planning (2026-11-29). |
| 18 | Operator lock: passcode in the Keychain, edit mode blocked | `specs/10-show-mode-ui.md` | not started | Spec 10 accepted 2026-11-08, its prompt block in `docs/build-order.md`, to start after Area 17 is merged and after the bench run unless Adam lifts the gate for it. Keeping the edit that turns the lock on off the undo stack (Spec 5 §8) is its work: Area 12's stack takes every applied edit. Area 19 keeps only the token's Keychain item, behind its seam (`SecretStore`), and answers `passcode`, `unlock`, `resetPasscode`, `token` and `newToken` with `notInV1` until then; `newToken` has to close every LAN connection. Area 17 refuses `operatorLock.enabled` with `notInV1` and shows the lock's controls and the Network page's token row disabled until this area. |
| 19 | Engine API and first run: the local socket and the LAN API, topics and queries, the preview channel, first run | `specs/10-show-mode-ui.md` §2, §3 and §13 | merged | Adam's `approved` on 2026-11-16 as built, with every reading in the brief and its recommended answers; the Spec 4 §12 and Spec 10 §13 corrections applied on the branch (6554d0c), `area/api` merged into `main` with `--no-ff` (73ab889), `swift test` green on the merged tree, pushed, branch and worktree removed, task `shipped`. Its leftovers for Area 17 (a new campus name or API port reaching Bonjour and the listener only at the next launch; a screen's mode change moving only the output's window) are built on `area/settings`. |
| v1.5 | After the pilot: runtime undo, library mode and local copies, NDI, live inputs, audio transitions, pre-flight report, optimize on import, macro guards and the scheduler, lookahead polish, distribution conventions | `docs/build-order.md` | not started | Specs wait until the pilot is scheduled. Each row has its own task in the Build tracker. |
| v2 | Slide designer, timelines and clocks, custom transitions, CCLI reporting | `docs/build-order.md` | not started | Deferred. |

## Now

**Area 17, settings, is in review on `area/settings`** (00a6ad0, pushed; `swift test` green
there, CI green): its brief is the final message of its session and waits for Adam's
`approved`. Adam lifted the bench-run gate for it on 2026-11-28 (207f338), and the specs
were corrected on his answers to its plan before any code (0a4456d: Spec 1 §3, Spec 4 §2
and §10, Spec 5 §1, §2 and §6, Spec 10 §3, §4, §7, §8, §9 and §11, the machine schema).
The engine side: the edits of outputs, audio outputs, key bindings and the machine
settings, with their checks and inverses; outputs added, remade, renumbered and removed
between ticks; an edit that needs another tick saved and reported as a restart waiting;
no outputs ticking at 60 Hz; a display sized from its screen's mode; the color range for
both kinds of output; audio outputs re-slotted while they play; every setting taken at
once, the LAN listener, Bonjour, the media root and the fallback font included; the
DeckLink master clock taken back after a remake. A hands-on check on the external screen
and the DeckLink loop, on Adam's go, passed after one fix it found. The app side: the
Settings window and its pages, drawn to the mockup he took
(`nimbalyst-local/mockups/settings-window.mockup.html`) and brought up to it after his
look at the second stop (every switch an Off/On pair, the missing controls added); §11's
questions as sheets on that window; "Restart waiting" and Save and Restart; the 15-second
confirmation of an output on the app's screen; Bind a Key… with the key recorder; every
way in. His try of 2026-11-29 found the fields losing their focus and a new key binding
removed every time: the page was drawn afresh after every change the show model reported,
several times a second while a show runs. Fixed with tests (a584637): the page keeps its
fields, Settings redraws only for what it shows, the recorder counts down and stops on its
own, and on his word audio channels became a menu of the device's pairs and channels; the
fallback font, the time zone and the OSC targets were brought to the mockup too. At his
look that followed he asked for the macro editor's command browser in place of typing a
binding's command, and for room for the menus to come: Spec 10 §11 corrected on his word
(f9b264d), then New Binding… and a row's Change Command… open the browser as a sheet on
Settings, one browser for cues, macros and keys with a scope each, and the page has a
Keyboard section and an Other devices section for v1.5's rows (00a6ad0). His try-out app
is the worktree's build, rebuilt from 00a6ad0
(`.claude/worktrees/area-settings/.build/xcode`), and the page renders are in the
worktree's `.build/a17-scratch/renders/`. None of Area 17's code or spec corrections is on
`main`. **Area 7 stays paused on `area/sinks`** (fb607d1) since 2026-11-22 while Adam moves
the card's chassis; faults 5 and 6 and the runs at 1080p60, 1080i60 and 2160p30 wait for
the card.

## Needs Adam

### Briefs waiting for approval

- **Area 17, settings.** The brief is the final message of the Area 17 session; the code is
  on `area/settings` at 00a6ad0, with the fixes from his try of 2026-11-29 and the command
  browser for key bindings he asked for after it. It asks:
  - *The readings* in the table below. Recommended: as built.
  - *Two things Spec 10 says that the app doesn't do yet.* The main window moves to a
    screen no output uses only on Keep (§11, his answer to the plan), but today it still
    moves by §4's rule before the confirmation is answered. Settings moves off an output's
    screen as the main window does (§4), but today it only opens on the main window's
    screen and doesn't move. Recommended: both built on the branch before the merge
    ("approved once those are made").
  - *Labeled timer and popup slots*, his ask at the second stop: the spec change under
    *Spec corrections proposed*. Recommended: the spec change first, then built on this
    branch before the merge, since the Variables page is this area's. The alternative is
    a session of its own after the merge.
  - *The master clock chosen at launch*: the correction to Spec 4 §2 below. Recommended:
    the engine kept as built and the spec made to say so.
  - *The black box reads the presents of the sinks made at launch*, so a run that remakes
    or adds an output doesn't count that output's frames there; the run's end summary
    already reads the current sinks. Recommended: fixed when Area 7 resumes on the sinks.
  - *A soak of the branch.* The area touches the frame path (the encode pass, the sinks,
    the frame plan), so the definition of done wants a green soak, and none has run: a
    soak runs only on his word. Adam, 2026-11-29: delayed; he will run it in a graphics fix
    session he is planning. Still open: whether the merge waits for it.

### Decisions

- **Pausing and seeking in the app** (Adam's try of 2026-11-18, on `/tmp/o-try`). He had
  problems with both and said they can be tracked down later.
  - *Seeking* is not in v1: the Transport tab's bar shows position only, and
    `channel N seek` waits for v1.5 (Spec 10 §7, choice U-5). If the bar reads as
    something to drag, that is a look to fix; if seeking is wanted sooner, it is new
    vocabulary with projection and engine work, and a spec change first.
  - *Pausing* should work. The engine's command log of that try has his pause, play and
    stop presses on channel 1, each answered `ok`, so the app sent them and the engine
    took them; what he saw go wrong is after that and not in the logs. Tracking it down
    wants the screen: a session on his word, with him saying what he pressed and what he
    saw.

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
    tested through their logic, not yet by hand on a screen, and join that session.

- **Where the media root may live, later.** Spec 8 keeps v1's media root on the startup
  volume, outside Desktop, Documents and Downloads (§2, M-8), because macOS asks an
  ad-hoc-signed engine again after every update before it reads an external drive, a
  share or those folders (ADR 0007). Adam asked on 2026-11-07 to look into the
  alternative later: a media root anywhere, with access granted again after each update,
  or kept once builds are signed. It belongs with ADR 0007's revisit when the pilot is
  scheduled. Area 8 built the check (`MediaPlaces`, on `main`), and Area 17's
  `edit machine mediaRoot` refuses such a root with it (on its branch).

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
  own black box folder. Adam lifted the gate for Areas 13, 14, 10 and 17 on his word
  (Areas 10's and 17's on 2026-11-28); Area 18 waits on it by its block. Since Area 19 a
  display output opens only on the screen its device names, so `oengine soak` gives its
  display outputs the screens `--screens` names, or every screen of the Mac left to right;
  it holds the engine's Mach channel with a client of its own for the whole run, so the
  previews and the channel pictures are in the GPU time it judges, and fails the run when
  that client was sent nothing; and it reads the login keychain and opens the LAN listener
  unless `--no-lan` is given.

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
  writes the first-run documents there. With Area 17 (on its branch) an edit of the audio
  outputs writes `machine/audio-outputs.json`. Running `oengine` against
  `tests/fixtures/library-v1` therefore changes the fixture in the repository; the tests run
  on temporary copies (the harness refuses a media worker on `tests/fixtures/`), and the
  spike runs through `soak.sh` on clones.
- **`oengine run` reaches the Keychain and the network** (since Area 19). Unless
  `--no-lan` is given it reads its token from the login keychain, making a "Project O"
  item for the machine at the first launch, opens a WebSocket listener on the machine's
  `apiPort` and advertises `_projecto._tcp`. macOS may ask about the keychain item after an
  update, about the local network, or about incoming connections. Hands-on runs on the dev
  Mac pass `--no-lan`; the one run with the LAN on, on 2026-11-16 at Adam's word, saw no
  refusal and left no item behind.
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
  `onscreen-released.sh`, `onscreen-soak-smoke.sh`); Area 17's are in its worktree's
  `.build/a17-scratch/`.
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
  rebuilt after each merge (Area 10's on 2026-11-28); while Area 17 is in review, his
  try-out of Settings is the same build in its worktree's `.build/xcode`. A debug engine
  misses frames under his 1080p backgrounds, so the app carries the release engine and no
  performance reading is taken from a debug one.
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
- **A bug outside Area 9:** `OEngineCommandLine.drive` passes `--library` where the machine
  root goes. To fix in a tooling session, as Adam's answer to the Area 9 brief took.
- **DM Sans on the dev and bench Mac.** It is installed there, as a variable font and as
  LCBC's static faces, so the engine uses the installed copy and logs the clash once at
  launch (T-7); the bundled copy draws where DM Sans isn't installed. The font tests inject
  the installed set, so they run alike everywhere.
- **The Build tracker mirrors `docs/build-order.md`** (5291cef, 2026-11-08): every task
  whose area has a block holds the common preamble and that block verbatim, with its
  dependencies from the block's "Starts after" line. Areas 14 and 10 are `shipped` since
  2026-11-28, each with its merge commit linked; Area 17's is `in review` and Area 7's
  `in progress`.
- **Interaction limit expires 2027-04-30** (16:00 UTC). Until then only collaborators can
  open issues and pull requests or comment on the public repository. Renew it before that
  date (Settings, Moderation options, Interaction limits: collaborators only, six months),
  or anyone with a GitHub account can open them.
- **Licence:** LCBC to choose before contributions open; set up a contributor agreement
  first.
- **The bench Mac is the only place the hardware tests run.** Since 962dd4b the hosted test
  step sets `O_HOSTED_RUNNER`, which makes the Metal and codec tests skip there with a
  visible message, because the runner's virtual GPU or VideoToolbox stalled some runs in a
  kernel call nothing could kill. Area 8's real-frame poster tests skip there too. Area
  19's Mach, socket and loopback WebSocket tests do run there; the runner is slower than the
  dev Mac, and tests of Area 19 that leaned on timing failed there until they were made to
  wait on what they were waiting for. A self-hosted runner on the bench Mac, without the
  variable, is what should run the goldens, the decode tests and the soak; until it exists,
  `swift test` on the bench by hand is the proof, as CLAUDE.md says. GitHub's macOS runner
  queue cancels a job after fifteen minutes of waiting when several pushes land together;
  `gh run rerun <id> --failed` is the remedy.
- **GitHub Actions billing** no longer blocks CI: on the public repository standard hosted
  runners are free. The ProductionLCBC account's payment problem (Settings, Billing and
  plans) matters again only if the repository goes private or a paid feature is wanted.
- **Tests that skip.** `EmbeddedAudioFeedTests`' unavailable-sink test skips wherever
  `vendor/DeckLinkSDK` is present ("a card may be present"), as in the main checkout and in
  a worktree with the SDK linked in; `MediaTrashTests`' real-Trash test skips everywhere
  unless `O_REAL_TRASH=1`.

### Spec interpretations made so far

Area 17's wait for Adam, with its brief; they are below. Its plan's readings were answered
in his form of 2026-11-28 and are in the specs' text since 0a4456d, on its branch. Area 10's,
approved on 2026-11-28 with its brief's recommended answers, are on this page as it stood
at 0576844, and its stops' and its review's answers in Spec 11 §14 (G-46 to G-54). Area
14's, approved on 2026-11-28, are on this page as it stood at 2f926fb, and Area 13's at
6fb5205. Earlier areas' readings were approved with their briefs and are in the specs'
text, the briefs, or this page as it stood before: Area 19's at 8a82ec6, Area 12's at
f60a952, Area 8's at a8e741b, Area 11's at 4096ede, Area 6's at a77bf69, Area 9's at
f4b43ac, Area 15's on 2026-11-10, Area 16's on 2026-11-04, Area 5's on 2026-11-03, and
Area 4's in 7032182.

| Spec | Left open | Chosen | Alternative |
| --- | --- | --- | --- |
| Spec 5 §4, Spec 1 §3, an output moved to the other kind of device | How a screen output becomes a card output, or back | One group of edits: the device emptied, the kind set, the new device named; each step passes the checks, and the output keeps its number and live stack (Area 17) | A verb of its own that sets the kind from the device it names |
| Spec 5 §6, Spec 4 §2, "never leaves the outputs as no tick could pace them" | Which edits are checked | Only an edit that changes a rate: a format, a new output, a deletion. On a machine already in two families, as the fixture library is, a label still changes, but a new output is refused (Area 17) | Every output edit, which would freeze such a machine's outputs until fixed by hand in `outputs.json` |
| Spec 5 §6, an audio output | A device channel named twice in one audio output | Refused as `duplicate` (Area 17) | `badValue` |
| Spec 10 §11, an import of the key table | Other devices' rows (MIDI, Stream Deck) and the scheduler's | Taken as data, unchecked, so an exported table comes back whole; written into §11's correction on the branch (Area 17) | Checked, the whole import refused if one fails |
| Spec 10 §3, the `engine` topic's `oscAt` | How finely it tells the time | The wall-clock time of the last OSC command, to the minute, sent at most once a minute while OSC keeps arriving (Area 17) | To the second |
| Spec 4 §10, the color range | The codes a full-range DeckLink output writes; what limited does to a display | Full writes 4 to 1019 in v210, clear of the codes SDI reserves; limited writes 64 to 940 on both kinds, so a limited display looks washed out unless what it feeds expects video levels (Area 17) | Full as 0 to 1023 |
| Spec 4 §11, a sound moved to a new mix graph | Its sync offset (the output's delay) | Taken up at its media time on a 20 ms ramp, without the delay applied a second time; a device whose outputs didn't change keeps its graph and its sound (Area 17) | The delay applied again, which repeats that much sound |
| Spec 10 §4, Reset Layout | The outputs kept with Keep (`keptOutputs` in `view.json`) | Kept, as the dismissed restore banner is (Area 17) | Cleared, so each such screen asks again |
| Spec 4 §2, the master clock | A DeckLink output added while running | It runs on the display's clock until the next start, since the clock is chosen at launch; a remade DeckLink sink takes the card's clock back at the same rate (Area 17; the spec correction below) | The card's clock adopted when the first DeckLink output arrives |

### Spec corrections proposed

- **Spec 4 §2, the master clock** (Area 17). The table says a DeckLink output makes the
  card's clock the master. The engine chooses its clock at launch, so a DeckLink output
  added while it runs stays on the display's clock until the next start; a remade one
  takes the card's clock back. The fix: a sentence beside "The tick is fixed for a run"
  saying the clock is chosen at launch too, as the engine does.
- **Spec 1 §3, Spec 6 §6 and §7, Spec 10 §7 and §11, labeled timer and popup slots**
  (Adam at Area 17's second stop, 2026-11-28: "variables should be able to be customized
  more; i.e. labeling rather than just having a defined number of them"). The specs give
  the machine `timers` and `popups` as counts, 1 to 16, and the slots are known only by
  number; the code builds exactly that. The proposal: each becomes a list of slots, each
  slot with a `label`, the count its length and a slot's number its place, which stays
  the address in commands (`timer 2 start`) and in text (`[Timer 2]`), so renaming a slot
  never breaks a preset; a count in an older file reads as that many unlabeled slots; the
  Variables page shows a row per slot with its label, + to add one at the end and Remove
  on the last, asked first while it runs or is shown; and the Popups tab, its timers
  included, and the top bar's popup tag show the label beside the number. The
  alternative is labels kept in the app's `view.json`, with no change to the format.

## Next

**Area 18 — Operator lock** (branch `area/lock`) starts after Area 17 is merged, in its own
session, and after the bench run unless Adam lifts the gate for it as he did for Areas 13,
14, 10 and 17. It runs from the common preamble in `docs/build-order.md` and its own block
there, verbatim:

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
Area: 18, operator lock. Spec: docs/specs/10-show-mode-ui.md §12, with §18's Area 18
tests; Spec 5 §2, §6, §7 and §8 as Spec 10 corrected them; ADR 0007 for the Keychain.
Starts after Area 17 is merged, whose pages it makes read-only. Build the engine side
first: the passcode, unlock, resetPasscode, token and newToken requests on the local
socket; the passcode's Keychain item as a salted PBKDF2 hash with the attempt count, and
the five-attempt lockout that holds across a restart; noPasscode and keychain for the
lock edit, which stays off the undo stack and safe from a hand edit of machine.json; the
library event with cause lock; the administrator's reset through Authorization Services;
and the Keychain behind a seam, tested with an in-memory store and one bench test against
the login keychain. Then the lock in the app: Lock Station, the unlock sheet, the lock
tag, the lock's controls on Roles and lock, and everything §12 disables. Tests first from
§18. Stop for review after the engine side.
```

**After Area 17:**

- **Area 17's merge** comes first, on Adam's `approved`, in the Area 17 session, after
  whatever he asks built on the branch before it.
- **Area 7** resumes on `area/sinks` in its own session when the card is reconnected; it
  rebases on whichever of it and Area 17 merges first.
- **The bench run with the card** happens whenever Adam sets a window, with the bench
  machine root copied again from the spike fixtures first. It must pass before Area 18
  starts, unless he lifts the gate for it, and before Area 7's bench verification; its
  DeckLink and capture lines are owed before the pilot.
- **Spec 5 has no area of its own.** Its engine side landed with Area 9 (the edit path, the
  writer and changes on disk), Area 8 (the media edits and the defaults edits), Area 12
  (edit undo and redo, and the restores), Area 14 (the edits of the library's and the
  machine's objects) and Area 17 (outputs, audio outputs, key bindings and the machine
  settings, on its branch).
