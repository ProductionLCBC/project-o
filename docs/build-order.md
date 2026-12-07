# Build order and session prompts

The one place to see what has shipped and what is next. Status is one of: `not started`, `spec needed` (write the spec in Cowork before any code), `in progress`, `in review` (the brief has been posted as the final message of the area's session, waiting for Adam's `approved`), `shipped` (merged to `main`). Claude Code flips the status, writes the `CHANGELOG.md` line and rewrites `docs/STATUS.md` (`/wrap-up`, at the end of every session); Adam only ever writes `approved`. This file is the plan of record; the Build tracker in Nimbalyst has one task per area with the same statuses and mirrors it (`CLAUDE.md`, "Working in Nimbalyst"). No dates, no estimates; the hours in the planning doc were only for ordering.

To start an area: open its task in the Build tracker and start a new Nimbalyst worktree session on `~/Developer/project-o` from it, with the prompt from the section below (Fable, Plan mode, max effort; after approving the plan, Accept edits, high effort; branch `area/<name>`). One area per session; the session sets the task to `in progress`. The session ends by running `/wrap-up`, which puts the status documents on `main` while the code stays on the branch, and then the brief as its final message; Adam reads the brief, asks questions, and writes `approved` in the session, and the same session merges, marks the task `shipped` and removes its worktree. The next area starts in its own session.

## v1 — run a Sunday at one campus from a linked playlist

| # | Area | Spec | Status |
| --- | --- | --- | --- |
| 1 | Channel state and projection (`core/`) | `specs/3-channel-state-and-projection.md` | shipped |
| 2 | Object model and library format (`core/`, `formats/`) | `specs/1-objects-and-format.md` | shipped |
| 3 | Command vocabulary: grammar, parser and printer, validation, OSC mapping (`core/`) | `specs/2-commands.md` | shipped |
| 4 | Engine spike (`engine/`): headless OEngine over OSC, two channels, two stacks, three hours clean | `specs/4-render-pipeline.md` §15 | shipped |
| 5 | Render pipeline, the rest: 1080i weave, text cache, thumbnails, multiviewer, measurement | `specs/4-render-pipeline.md` | shipped |
| 6 | Stacks and presets: slots, boxes, text styles, resolution order, blackout and mute, offset +1 | `specs/6-presets-and-text.md` | shipped |
| 7 | Output sinks: display per screen, DeckLink with weave, output transitions | `specs/4-render-pipeline.md` §10 | shipped |
| 8 | Media pool: hash IDs, index, import by copy, poster frames, missing state | `specs/8-media-pool.md` | shipped |
| 9 | Cues, lists and playlists: write/clear/hold, Go and Time triggers, sections, linked items, live pointer, next | `specs/7-cues-lists-and-playlists.md` | shipped |
| 10 | Text editor: whole-list text document with cue breaks | `specs/11-edit-mode.md` | shipped |
| 11 | Variables: Time, Date, Timer and Popup slots, captions over OSC | `specs/6-presets-and-text.md` | shipped |
| 12 | Log and saving: command log with sources, continuous save, launch snapshots | `specs/9-log-and-saving.md` | shipped |
| 13 | Show-mode UI (`app/`): three columns, grid, strip, preview and multiviewer, tabs, top bar, keyboard | `specs/10-show-mode-ui.md` | shipped |
| 14 | Edit mode, minimal: the Cues page with the inspector and palette, stack editor, channel sheet, preset editor with text styles, small editors for grades, transitions, audio transitions and macros; the render and uses queries | `specs/11-edit-mode.md` | shipped |
| 15 | Macros, basic: command lists without guards, the clears tab | `specs/2-commands.md` | shipped |
| 16 | Audio, basic: routing to numbered outputs, gain | `specs/4-render-pipeline.md` §11 | shipped |
| 17 | Settings: outputs, audio outputs, key bindings, media, startup and backup, the lock page, variables, tracking, thumbnails and engine, network, command bar | `specs/10-show-mode-ui.md` | shipped |
| 18 | Operator lock: passcode in the Keychain, edit mode blocked | `specs/10-show-mode-ui.md` | shipped |
| 19 | Engine API and first run: the local socket and the LAN API, topics and queries, the preview channel, first run | `specs/10-show-mode-ui.md` §2, §3 and §13 | shipped |

Gate between 4 and 5: nothing in `app/` starts until the spike passes every criterion in Spec 4 §15. Lifted for Area 13 on Adam's word, 2026-11-17, for Area 14 on his word, 2026-11-18, for Area 10 on his word, 2026-11-28, for Area 17 on his word the same day, and for Area 18 on his word, 2026-11-29 (Spec 4 §15). The bench run with the card was Area 7's own, with capture, an hour on his word of 2026-12-01.

## v1, from Adam's tries — before the pilot

Adam's tries of 2026-11-30 asked for Areas 20 to 27; he asked for 28 and 29 on 2026-12-07 and answered their scope the same day. None has a spec of its own: each area corrects the specs it names, proposed in its plan and put on its branch before its code, as Areas 10, 14 and 17 did. The areas that change the format or the engine (24, 25, 27) stop for review on the correction alone, before any code; a new engine query (26, 28) stops for review before its code. The areas that change what the app looks like draw it first as a Nimbalyst mockup in `nimbalyst-local/mockups/` (the main checkout's) and stop for Adam's look. Order: 20 first, with 21 alongside it whenever Adam sets the bench Mac aside; 22 after 20, so the look goes onto the views that stay; 23 to 26, 28 and 29 after 22; 27 after 26.

| # | Area | Spec | Status |
| --- | --- | --- | --- |
| 20 | UI performance (`app/`): measured first, then the grid, the strip, the tabs and edit mode updated in place | `specs/10-show-mode-ui.md`, `specs/11-edit-mode.md` | shipped |
| 21 | Output performance and quality (`engine/`): what Adam sees on the outputs, measured, then fixed | `specs/4-render-pipeline.md` | not started |
| 22 | Look and consistency (`app/`): a written design reference, every view moved onto it, the playhead area | `specs/10-show-mode-ui.md` §4 | shipped |
| 23 | Tracking lanes per channel (edit mode): a toggle on each channel, every tracked attribute with its default, values set from the lane | `specs/11-edit-mode.md` §4 | shipped |
| 24 | Cue tiles (show mode): chips for what a cue changes, a tile size, changes-only thumbnails | `specs/10-show-mode-ui.md` §6, `specs/4-render-pipeline.md` §10 | shipped |
| 25 | Sections: a start of their own, distinct copies, the start marked, changeable colors | `specs/7-cues-lists-and-playlists.md` | in progress |
| 26 | Seek step and the in/out inspector | `specs/10-show-mode-ui.md` §7, `specs/11-edit-mode.md` §4 | in progress |
| 27 | End actions with an offset: a transition at the end, started before the out-point | `specs/4-render-pipeline.md` §6 | not started |
| 28 | The command log: every command the engine runs, from every source, in a log beside the command bar | `specs/10-show-mode-ui.md` §9 | not started |
| 29 | Every command in the command browser: each command and each edit with a form, for macros and key bindings | `specs/11-edit-mode.md` §4 | not started |

## v1.5 — after the pilot

| Area | Status |
| --- | --- |
| Runtime undo: channel snapshots with playheads and pointer, restore provenance | spec needed |
| Library mode and local copies: detach, promote, relink, where used, version history | spec needed |
| NDI output and key/fill | spec needed |
| Live inputs: SDI, NDI and camera sources, freeze, no-signal | spec needed |
| Audio transitions: the sync-offset UI and the strip's split transition bar | spec needed |
| Pre-flight report | spec needed |
| Optimize on import: transcode, sync check, audio sets | spec needed |
| Macro guards and the scheduler | spec needed |
| Lookahead and multiviewer polish: negative offsets, ring buffer | spec needed |
| Distribution: Syncthing run by Project O, the folder layout, pausing a location's updates, local-copy reports | spec needed |
| Export and import: lists and playlists with what they use, media included | spec needed |

For the last two specs, from Adam's tries of 2026-11-30: a location computer must be able to stop taking content updates from central, and take them again later ("pause syncing"); he asked whether Project O could run Syncthing itself and manage all of it, which the spec decides with an ADR for the dependency. And "export and import", which today exists only for key bindings (Spec 10 §11): what a file carries, how media goes with it (ids are content hashes, Spec 8), and what an import does with a uuid already here.

## v2

Slide designer; timelines and clocks (LTC, MTC, Art-Net, chase, playlist timeline); custom transitions; CCLI reporting. Deferred entirely: arrangements, lyric generator, Planning Center service import, remote app, Windows, Bibles.

## Session prompts

Every prompt starts the same way; the per-area part follows.

```
Read docs/STATUS.md, then CLAUDE.md. Work on exactly one area from
docs/build-order.md, named below. Set its task in the Build tracker to "in
progress". Read its spec in full and only the sections of other specs you need.
Propose a plan before writing code and wait for my OK. Then tests first, then the
implementation, in small commits that name the spec section. Every public function
gets a doc comment quoting the spec section it implements. When the spec is silent
or ambiguous, ask me before guessing. When scripts/ci-local.sh and the branch's full
hosted run (gh workflow run ci.yml --ref <branch>) are green, run /wrap-up, which
commits the CHANGELOG.md line, the area's "in review" status and docs/STATUS.md on
main and leaves the code on the branch, then end with the brief as your final
message under the four headings in CLAUDE.md. Then stop. Merge only when I write
"approved".
```

**Area 1 — Channel state and projection** (branch `area/projection`)

```
Area: 1, channel state and projection. Spec: docs/specs/3-channel-state-and-projection.md.
Build in core/: the value types from §10, the projection from §6, the 24 rows of
the §9 test table as individual XCTest cases named after their row numbers, the
determinism property test, and the ShowState Codable round-trip test. Where the
projection needs object or command shapes, take them from Spec 1 §2–3 and §6 and
Spec 2 §3–4, defining only what this area uses.
```

**Area 2 — Object model and library format** (branch `area/format`)

```
Area: 2, object model and library format. Spec: docs/specs/1-objects-and-format.md.
Build in core/ (documents, loader, writer, validator, migrations) and formats/
(JSON schemas). Start by creating the fixture library in tests/fixtures/library-v1/
from the worked examples in §9, then the tests in §10 (round trip, identity,
cue addressing, validation report, migration, atomic writes, stack rule), then
the code. Reuse the types Area 1 created; extend, do not duplicate. Also close
the Area 1 brief's deviation 1: add the media index to ProjectionContext.library
so a media write falls back to the pool item's defaults (Spec 3 §4 Media, §6),
with a test.
```

**Area 3 — Command vocabulary** (branch `area/commands`)

```
Area: 3, command vocabulary. Spec: docs/specs/2-commands.md.
Build in core/: the canonical text grammar (§2), the full v1 vocabulary as Command
objects (§3), parse and print with parse(print(x)) == x (§4), validation and
results (§8), selection expansion and groups (§5), the OSC address mapping both
ways (§6, as pure functions; no sockets in core/), guards (§7), and the log entry
shape (§9). Tests from §10 first. Also close the Area 1 brief's deviation 2: the
command decoder accepts the bare cmd names Spec 1 §6 used before its correction
("next", "macro") on input and prints only the Spec 2 §3 object names.
```

**Area 4 — Engine spike** (branch `area/spike`)

```
Area: 4, the engine spike. Spec: docs/specs/4-render-pipeline.md, §15 defines the
scope and §1–§13 the rules. Build the headless OEngine process in engine/ with the
seams in §14 as protocols, the master tick, the frame plan builder over core/'s
projection, one video ContentSource, the still source, the channel pass, the
per-line text rasterizer, the stack pass with the +1 offset slot, the display and
DeckLink sinks, the audio graph for one device, the metrics ring, black box and
watchdog, and the headless harness with a software clock and capturing sink.
Before any Metal code, write the headless harness tests and the golden-image
scaffolding. The DeckLink SDK is in vendor/DeckLinkSDK (see vendor/README.md).
Stop for review at each of: the tick and harness, the channel pass, the stack
pass, each sink. Nothing here runs unattended.
```

**Area 5 — Render pipeline, the rest** (branch `area/render`)

```
Area: 5, the render pipeline, the rest. Spec: docs/specs/4-render-pipeline.md, §1–§13
are the rules. The spike (Area 4) is on main and holds every display-side criterion of
§15; the DeckLink criteria wait for the bench run with the card, which is deferred.
Build the card-independent parts first and the weave last: what §8 still wants of the
text cache (variables re-laid-out no more than once a second and the box transition on
change, memory pressure shrinking the caches per §12, the substitution record for
pre-flight); the thumbnail and multiviewer aux passes of §10 (IOSurface-backed, rate
limited, the PNG thumbnail cache keyed by cue, stack and library version, skipped first
under pressure per §4); the measurement of §13 the spike left out (the live summary
under the metrics topic, per-output present latency, the thermal and memory-pressure
notes of §12); then the 1080i weave of §10, field-correct on a motion fixture in the
harness, verified on the capture rig when the card run happens (§16). Keep the five
guarantees of §1 and the render thread rules of §3; a new pass is a plan pass type, not a
change to the render loop (§4). Tests first from §16's list; goldens for the aux passes
and the weave. Stop for review at each of: the text cache, the aux passes, the
measurement, the weave. Nothing here runs unattended.
```

**Area 6 — Stacks and presets** (branch `area/presets`)

```
Area: 6, stacks and presets. Spec: docs/specs/6-presets-and-text.md §2–§4 and §9, with
§11's Area 6 tests; Spec 1 §2 and §3, Spec 3 §2, §4 and §7 and Spec 4 §8 and §9 as it
corrected them. On main: the stack pass with fit modes, opacity and mute, the shared
SlotResolver, the +1 slot with its text rasterized a cue ahead, Preset 1 built in. Build
the core changes first: the slot loses its offset and the box gains one (written on
every box), a later slot for a channel is ignored and reported, and the provenance
records the cue's list, with an identical text write from another cue or list updating
it (Spec 3 §2 and §4). Then the engine: offset boxes, with fallback per offset and the
fold within the list in thumbnails; field boxes falling back to the list's title,
author, copyright and ccli; static boxes on an empty channel; the text style's
verticalAlignment, the units with the shadow padding scaled, whole-line overflow with
the ellipsis, tabular digits with the flag in the cache key; DM Sans bundled and
registered in the engine at launch, an installed copy winning a name clash. Last,
Preset 1's "2" layout, the Clock preset, and the fixtures and JSON Schemas of §9
(library-v1 and spike; no schema bump, §2). Tests first from §11's Area 6 list, with
goldens for the anchor, the overflow and the confidence stack. Stop for review after the
core changes and again after the fixtures. Nothing in app/.
```

**Area 7 — Output sinks: bench verification and fixes** (branch `area/sinks`)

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

**Area 8 — Media pool** (branch `area/media`)

```
Area: 8, media pool. Spec: docs/specs/8-media-pool.md, with §11's tests; Spec 1 §3, §5,
§7 and §8, Spec 2 §2, §3, §6 and §9, Spec 3 §4, §6 and §8, Spec 4 §10 and Spec 5 §1, §2
and §6–§8 as Spec 8 corrected them. Starts after Area 9 is merged: media replace, media
delete and the edits of an item's defaults ride its edit path. On main: the two index
types, a resolver that reads every path under the media root, SHA-256 hashing, a missing
set computed once at launch, the poster loader, and the decoders Spec 4 §6 plays. Build
the core changes first: the resolver returns a location (the media root, machine/media/
or an override) and follows both indexes' replaced maps to the end of the chain with the
repeat check; the machine index gains its replaced map and an entry gains deletedAt;
media-local.json's paths read against machine/media/ (no schema bump, §9); the media
target and the hash token (the edit target and json values come with Area 9's edit
parser) and the six media commands in the grammar, parser, printer and OSC form;
dropChannels in machine settings; the projection's media defaults read from the entry a
ref resolves to. Then the file work on a background worker: import (§3) with staging,
hash first, the kinds v1 takes, numbered names, the hidden copy checked against its
hash, diskFull; the walk (§4) at launch, on media rebuild and from the watcher, with the
two-second settle, the hash cache, moves, landings, copies, ids the other folder's index
holds, pruning in the launch walk only and the undo steps it drops; presence per
location after every walk and index reload, with the missing set, the thumbnail keys and
the OSC hash expansion following it; the media root refused off the startup volume (§2,
M-8). Then posters at the in-point and pool tiles (§5), delete and replace with their
inverses as edits, groups included (§6), the media topic and mediaUse (§7), the defaults
edits (Spec 7 §7), and §9's fixtures. Tests first from §11; the clauses marked Area 12
wait for edit undo. Stop for review after the core changes, after the walk, and after
delete and replace. Nothing in app/: the app's staging copy and the pool tab come with
Area 13.
```

**Area 9 — Cues, lists and playlists** (branch `area/playlists`)

```
Area: 9, cues, lists and playlists. Spec: docs/specs/7-cues-lists-and-playlists.md, with
§10's tests; Spec 5 §2–§7 and §10 for the edit path this area builds (Spec 7 §7); Spec 1
§2–§5 and §8, Spec 2 §3 and §6, Spec 3 §5 and §6 and Spec 6 §5 as Spec 7 corrected them.
On main: the live pointer with list boundaries; next and previous across items, skipping
headers and missing or empty lists; Go and Time triggers with the armed state, which the
control loop fires as next; section jumps; the fire record; playlist load by title and
date; the atomic writer and the versions folder. Build the core changes first: the
pointer's item becomes itemUuid and the armed trigger gains itemUuid; playlist items
gain a uuid (UUIDv5 for hand-made files) and linked items a listUuid they resolve by;
`playlist "TITLE"` loads by title alone, with §3's order for clashes; `disarm` in the
grammar, parser, printer and OSC form; list folders in the format (the loader walks
lists/ and its folders, skipping dot-folders, records empty folders, applies §2's
tie-breaks and never replaces another file; a save keeps a list in its folder); playlist
files named from their titles. Then the edit path of §7: Spec 5's parser and printer for
the edit family, with the move by position of a child that has no address of its own,
such as a cue's command (Spec 5 §4 as Spec 11 corrected it), the one queue, validation,
with a cue's uuid unique in its list (Spec 5 §6), inverses logged with each edit, groups
and typing, the library event, operator lock and library mode, and the debounced write
with E-3's version cadence, with kept versions filed by list uuid and never written over
(Spec 9 §6), for lists, cues, folders and playlists, archive included (other objects'
edits wait for Areas 8, 14 and 17 and are rejected until then); changes on disk, with
the three-second window for moves and the conflicts folder. Then the live pointer of §4:
the kept copies, the place rules and the reads table, the armed trigger sending next or
disarm, and §6's feedback with /o/live/armed and the live event. Last, §8's fixtures and
the playlist schema. Tests first from §10. Stop for review after the core changes, after
the edit path, and after the live pointer. Nothing in app/.
```

**Area 10 — Text editor** (branch `area/text`)

```
Area: 10, text editor. Spec: docs/specs/11-edit-mode.md §5, with §13's Area 10 tests,
and §1, §2 and §10 for the rules every page follows, the frame and accessibility; Spec 5
§4 and §5 for the channel edit, groups and typing, Spec 3 §3 and §7 for tracking and the
cue view, and Spec 10 §6, §9 and §15 for the app's fold of a list, the keys and
accessibility, all as Spec 11 corrected them. Starts after Area 14 is merged: the text
editor is edit mode's Text page and joins its frame and Cues page. On main: Spec 5's
edit path with typing folded a second at a time (Area 9), the app's fold of a list from
its top and the scripted engine (Area 13), and edit mode's frame and Cues page (Area
14). Build the document first: a chunk per cue on the chosen channel, in each state a
cue can leave it, with the sections in the margin and the thumbnails; then typing (whole
bodies at most four times a second and once on leaving, composed text held back, an
emptied chunk sent as a clear that keeps its track riders, typing into held text as a
copy of the held write, the three chunks after the live cue sent only on leaving),
selection within a chunk, and other clients' changes. Then breaks: split, merge and
moved breaks as Spec 5 §5's groups, with the questions a merge asks. Then paste: breaks
at blank lines and section lines, repeats, SongSelect's footer, a paste into an empty
list or into a chunk, the question a long paste with no breaks asks, and Paste as
Two-Line Cues. Last, undo as the library's while the last change is the editor's own,
the keys, and Open in Text Editor in the list menus. Tests first from §13, against the
fixture library's lists and the lyric sheets §11 names. Stop for review after typing,
after breaks, and after paste.
```

**Area 11 — Variables** (branch `area/variables`)

```
Area: 11, variables. Spec: docs/specs/6-presets-and-text.md §5–§8, with §11's Area 11
tests; Spec 1 §3 (the playlist's serviceTime) and Spec 2 §3 and §6 as it corrected them.
Starts after Area 6 is merged: its context values read the provenance Area 6 adds. On
main: [Time], [Date] and [Popup N] in static boxes behind the once-a-second gate, and
popup N set over OSC. Build the core changes first: `timer N set DURATION up` in the
grammar, parser, printer and OSC form, and the playlist's serviceTime with its schema.
Then the variable language (names in any case, the fixed formats, overrun, doubled
brackets, other bracketed text printed as written, numbers above the slot count
resolving empty); variables in text content and, one level deep, in a popup's text; the
v1 set, with the six context values read from the state being drawn and [Service In]
from the live playlist's serviceTime; the adoption pacing (context values at once,
popups at most every 100 ms, the clock and timers once a wall-clock second); timers on
the monotonic clock, counting down and up, with overrun and the noop cases; clearafter
logged from source engine; the /o/timer/N and timers-topic feedback and
/o/channel/N/remaining. Also Spec 1 §2's weight, which Area 6 left: a text style's
weight sets a variable font's wght axis when its variations name none, and picks the
family's nearest face for a static font, with tests of its own. Tests first from §11's
Area 11 list. Stop for review after the core changes and again after the adoption
pacing. Nothing in app/.
```

**Area 12 — Log and saving** (branch `area/saving`)

```
Area: 12, log and saving. Spec: docs/specs/9-log-and-saving.md, with §10's tests; Spec 5
§8 and §9 for edit undo and the restores; Spec 1 §3–§5, Spec 2 §3, §6 and §9, Spec 3 §3
and §8, Spec 4 §12 and §13, Spec 5 §2, §6 and §9, Spec 6 §7, Spec 7 §2 and Spec 8 §2 as
Spec 9 corrected them. Starts after Area 9 is merged: it builds on Area 9's edit path,
its debounced write and its versions filed by list uuid. On main: LogEntry and its line,
the atomic writer and write plans, the versions file, the restoreLastState and snapshots
settings, Machine.lastState read from state/last.json, the black box writing to the
folder the command line names, and EngineLog in unified logging. Build the core changes
first: LogEntry's note lines and its undoes and redoes fields; the two restore commands
in the grammar, parser, printer and OSC form; last.json's new keys. Then the logs (§2):
the command log and the engine log per local day, a group's lines in one write, synced
each second, a partial last line ended on opening, seq per run, the engine's notes, the
API's note request with its cap, and the black box moved to machine/blackbox/ in hourly
files, trimmed within the day, its reader following. Then the last state (§4): its
writes, the clean and restored flags, the minute refresh, the pending clears, the
two-hour limit and the once-only guard, Spec 3 §8's replacement of ShowState, and the
launch order. Then snapshots (§3), edit undo and redo with the history topic (§5), and
the restore commands with the two queries, the renumber check and the worker and queue
handling (§6). Last, retention, the low and full disk and the saving topic (§7), and
§8's fixture. Tests first from §10. Stop for review after the logs, after the last
state, and after the restore commands. Nothing in app/.
```

**Area 13 — Show-mode UI** (branch `area/show`)

```
Area: 13, show-mode UI. Spec: docs/specs/10-show-mode-ui.md §1–§10, §14 and §15, and
§13's app side (the first-run sheet and the first window's line), with §18's Area 13
tests; the UX spec (docs/ux-spec.md) and the clickable demo for look and feel where the
spec is silent, asking before guessing. Starts after Area 19 is merged; the bench-run
gate (Spec 4 §15) was lifted for this area on Adam's word, 2026-11-17. The app is new: an
Xcode project in app/ that depends on the package at the root, with AppKit and SwiftUI as
CLAUDE.md divides them. Build the engine connection first: the roots in the app's
preferences, with the first-run sheet that sets them (§13); finding, starting and
restarting the engine with the curtains and the restart rule (§2, choice U-7); Quit; the
scripted engine on a local socket that the tests drive; and the models fed by §3's topics
and queries. Then the window and its regions (§4–§8), with the previews, the channel
pictures and the meters from the Mach channel; the keys with their precedence and the
fixed keys (§9); the edits of §10 with undo and redo; drops from the Finder that import
and then write (choice U-8); the restore sheets and the tags (§14); the notes and
view.json; and VoiceOver labels and the string catalog from the first build (§15). Edit
mode is Area 14's, Bind a Key… waits for Area 17, and Lock Station and the lock tag for
Area 18: their entries stay disabled until then. Tests first from §18. Stop for review
after the engine connection, after the grid and the strip, and after the keys.
```

**Area 14 — Edit mode** (branch `area/edit`)

```
Area: 14, edit mode. Spec: docs/specs/11-edit-mode.md §1–§4 and §6–§11, with §13's Area
14 tests; the UX spec (docs/ux-spec.md) and the clickable demo's cue inspector for look
and feel where the spec is silent, asking before guessing; Spec 5 §2 and §4–§6 for the
edits, when they show, their checks and inverses, Spec 6 §2–§4 for stacks, presets and
text styles, Spec 4 §10 for the thumbnail job, and Spec 10 §2–§4, §9, §10 and §15 for
the app it joins, all as Spec 11 corrected them. Starts after Area 13 is merged; the
bench-run gate (Spec 4 §15) was lifted for this area on Adam's word, 2026-11-18. On
main: Spec 5's edit path with the list, cue, folder and playlist
edits and the move by position (Area 9), the thumbnail job that draws a cue's projected
state with the normal stack pass (Area 5), the API's queries with their answer shape
(Area 19), and the app's window, models and scripted engine (Area 13). Build the engine
side first: the edits Spec 7 §7 gives this area (channels, stacks, presets, text styles,
grades, transitions and macros), with those of audio transitions and of an output's
default stack and transitions, their checks, warnings and inverses, a macro's move
between the roots, stack edits between ticks, a box's move by position, and the channel
list rebuilt between ticks when a channel is added, removed or resized, which lifts the
notInV1 Area 12's snapshot restore answers for a snapshot with another channel list
(Spec 9 §6, Adam's answer of 2026-11-14); then the
render query on the thumbnail job's queue, with its canvases, files and errors, on the
local socket only, and the uses query over both roots (§3). Then the app: the frame with
its regions, the ways in and out, the lock and the keys (§2), turning on the ways in
that Area 13 left disabled (Spec 10 §16); the Cues page with the cue grid, Fire, the
Preview monitor, the cells and their chips, the inspector, the palette, commands as text
and multi-cue editing (§4); the stack editor (§6); the channel sheet (§7); the preset
editor with its canvas, sample, boxes and text styles (§8); and the small editors (§9),
with VoiceOver and the string catalog as §10 says. Open in Text Editor stays disabled
until Area 10. Tests first from §13. Stop for review after the engine side, after the
frame and the Cues page, and after the preset editor.
```

**Area 15 — Macros, basic** (branch `area/macros`)

```
Area: 15, macros, basic. Spec: docs/specs/2-commands.md §3 (the macro row), §5 (groups
and macro expansion, the depth cap, the cycle check) and §9 (the macro's own log line
then each inner command under the same group). The runner on main already expands a
macro into its commands with the cap and the check; Area 15 gives the engine the
machine-level and library macros as first-class objects it can run from a key, OSC
and a cue (no guards: Spec 2 §7's guards are v1.5); the clears tab sends its commands
directly (Spec 10 §7). Add `stack all blackout on | off | toggle` to the vocabulary,
one grammar row like `channel all` with its OSC address, for the clears tab's
"blackout stack and all" (Adam's word, 2026-11-04); its `toggle` with `all` follows
Spec 2 §3, and `audio all mute toggle` is made to as well (Spec 10 §7); propose the
Spec 2 §3 and §6 correction in the plan before any code. Tests first from §10's groups
and log rows. Nothing in app/.
```

**Area 16 — Audio, basic** (branch `area/audio`)

```
Area: 16, audio, basic. Spec: docs/specs/4-render-pipeline.md §11 is the rule, with the
audio row of §12 and the audio line of §16; Spec 1 §3 for the Audio Output object (kind
device or sdiEmbedded, device, channels, delayMs, fallbackDevice). The mix graph for one
device is on main since Area 4: routing to numbered outputs, gain with its ramp, the
three audio transitions, the delay line, mute, the clock from delivered samples, the
preroll. Build what §11 still wants: one graph per distinct device, each with its own
render callback, the first-numbered device the clock when a channel is routed to more
than one; device loss while running per §12 (the fallback device if one is configured,
otherwise silence with a badge and a log line, and the device taken back when it
reappears, never a guess); the SDI-embedded feed (an Audio Output whose device is a
DeckLink output: the same graph on a timer thread, scheduled against the card's stream
time through the sink's scheduleAudio, so embedded audio and the picture share one
clock); audio underruns per device in the minute record (§13). Tests first from §16's
audio line, on the software device: sample-exact crossfades, ramps and the delay line
stay green; device loss simulated and recovered with the documented response and log
line; the embedded feed's samples landing on the right stream time against a fake
card. Keep §3's thread rules: nothing on the render thread, nothing blocking in a
render callback. Nothing here runs unattended; the dev Mac has BlackHole for a silent
device and no card, so the hardware path waits for the bench.
```

**Area 17 — Settings** (branch `area/settings`)

```
Area: 17, settings. Spec: docs/specs/10-show-mode-ui.md §11, with §18's Area 17 tests,
and §9 for the key names and the key recorder; Spec 5 §4 for the edits of machine
objects, and Spec 1 §3 and Spec 4 §10 as Spec 10 corrected them. Starts after Areas 13
and 14 are merged. Build the engine side first: the edits of outputs (but for their
default stack and transitions, which are Area 14's), audio outputs, key bindings and the
machine settings through Area 9's edit path (Spec 7 §7), the key-name checks with
reserved keys refused as badValue, and output and audio-output changes applied between
ticks. Then the settings window and its pages in SwiftUI, each change an edit sent when
its control commits, with §11's ask-first rules; the confirmation of an output on the
app's own screen, which defaults to Revert and reverts with the result's inverses after
15 seconds; and Bind a Key… with the key recorder. The lock's controls on the Roles and
lock page come with Area 18. Tests first from §18. Stop for review after the engine side
and again after the pages.
```

**Area 18 — Operator lock** (branch `area/lock`)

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

**Area 19 — Engine API and first run** (branch `area/api`)

```
Area: 19, engine API and first run. Spec: docs/specs/10-show-mode-ui.md §2 (the engine
side), §3, §13 and §16, with §18's Area 19 tests; Spec 2 §5, §8 and §9, Spec 4 §2, §5,
§10, §12 and §14, Spec 5 §6 and Spec 9 §2–§5 as Spec 10 corrected them. Starts after
Area 12 is merged: until then Areas 8, 9, 11 and 12 publish their topics and answer their
queries and requests through the engine's own publisher, and this area puts them on the
API. It is engine-only and needs no bench run. On main: the engine driven over OSC, a
quarter-size preview texture per stack backed by an IOSurface (Area 5), cue thumbnails
and pool tiles as files, and EngineProcess, whose screen(for:) falls back to the next
screen. Prove the Mach call first, on the dev Mac: bootstrap_check_in, or
bootstrap_register behind its seam, looked up from an app that didn't start the engine;
stop for review there, and if neither works, propose the per-user launchd agent before
anything else. Then the engine as a process (§2): the local socket with its owner-only
mode, the peer check, and hello once the engine takes commands; sources taken from that
socket only; the lock file with the process id and exit status 3; the console log
trimmed in place; the accessory process with its activity and sleep assertions; output
windows as non-activating panels on every Space that absorb clicks; and display outputs
that wait for their own screen. Then §3: subscriptions with answers and events in the
order produced and their seq, the topics and the queries, each answered with its
request's id or refused (Spec 2 §9 as Spec 11 corrected it), results with group and
applied, the requests the LAN refuses with localOnly, the notes, and Spec 2 §8's group
validation against the state the earlier commands leave. Then the Mach channel's
payloads: three preview surfaces per stack and three picture surfaces per channel with
their frame messages and the pictures' aux pass (choice U-3), and the meters. Then the
LAN listener with the token read on a background thread, Bonjour and the preview topic;
the first-run writer of §13 with output detection and --campus; the relaunch rule with
--relaunch and --released (Spec 9 §4 as corrected); the soak client that holds the Mach
channel; and the fixture's clear-all binding moved to shift+escape (§16). Tests first
from §18. Stop for review after the Mach proof, after the socket and §3, and after first
run. Nothing in app/.
```

**Area 20 — UI performance** (branch `area/ui-performance`)

```
Area: 20, UI performance. Spec: docs/specs/10-show-mode-ui.md §3–§8 and §10 and
docs/specs/11-edit-mode.md §2–§4, for what each region shows and when: what the app
shows stays as the specs say, and only what it costs changes. From Adam's tries of
2026-11-30: "UI performance is a problem", "UI is pretty bad", "we need to look for
major optimizations overall". Start by asking Adam which moments feel slow (firing
cues, scrolling the grid, switching playlists, opening edit mode, typing, dragging),
then measure before changing anything: a benchmark in the app's tests over a fixture
with a long playlist, timing the main thread's work for a fire, a batch of thumbnails,
a channel update, a list edit and a switch between modes; and a Time Profiler run
(xctrace) of the try-out app through the moments he names. A read of main on 2026-11-30
found these suspects, to confirm or rule out: ShowModel.storeChanged rebuilds the grid's
model on any live, thumbnail, media, engine or list change, and GridModel.make folds
every list it shows from its top (CueFold.steps) each time; GridView's document.set
removes and remakes every header and cue cell; the strip and some of the right column's
tabs remake their cells on each update; in edit mode every store change also raises
.edit, and refreshEdit refreshes all eight of edit mode's regions. Stop for review with
the numbers, a ranked list of fixes and the target you propose for each moment. Then fix
in that order, for example: cells updated in place, with only what changed remade; a
list's fold kept until its document, the catalog or the media it reads change; the strip
and the tabs updated in place; edit mode refreshing only the regions a change touches.
Tests first: that a fire, a thumbnail and a channel update touch only their own cells,
that each input of the fold's cache invalidates it, and the benchmark, with its before
and after numbers in the brief. Stop for review again after the grid. App only: if the
measurement points into core/ or engine/, stop and ask before touching it.
```

**Area 21 — Output performance and quality** (branch `area/output-performance`)

```
Area: 21, output performance and quality. Spec: docs/specs/4-render-pipeline.md, with
§1's five guarantees and §3's thread rules unchanged, §2 for pacing, §12 for failures and
§13 for the measurement, and §15 and §16 for the soak and the capture rig. From Adam's
tries of 2026-11-30: "output could def be better". Start by asking Adam what he sees and
where: stutter or repeats, tearing, softness or scaling, color, text, latency; on which
output, at which format, with which media. Then measure before changing anything: the
soak on the bench Mac with its metrics and, on the card's loop, capture
(scripts/soak.sh tests/soak/spike.json --machine <bench root> --capture --no-lan, the
root from scripts/bench-machine.py), and a short run with his own media. That run is also
the soak Area 17 owes (docs/STATUS.md, Decisions). Known already: at 2160p30 this iMac is
over the GPU budget; a display beside the card re-presents at the card's drift, about
once in three minutes, accepted with Area 7; on 2026-11-30, with no card in the machine,
output 2 showed watchdog lines of 41 to 49 ms about a dozen times in forty-five minutes.
Stop for review with the numbers and a ranked list of causes and fixes; Adam picks which
go in. Then each fix tests first, with golden images where a render changes, and a green
soak before the brief. It runs on the bench Mac in windows Adam sets aside, independent of
the app areas. Nothing here runs unattended. Nothing in app/.
```

**Area 22 — Look and consistency** (branch `area/look`)

```
Area: 22, look and consistency. Spec: docs/specs/10-show-mode-ui.md §4 ("Appearance") and
docs/specs/11-edit-mode.md §2 and §10, the rules every page follows. Starts after Area 20
is merged, so the views it reworks are the ones that stay. From Adam's tries of
2026-11-30: "overall UI/design consistency", "UI is pretty bad", "the area around the
playhead is rough". On main: Palette, with the four colors that carry meaning, the
surfaces and the section hues; Kit; AppFonts; and views that still make their own colors
and font sizes. First write the design reference as a Spec 10 §4 correction: the spacing
and type scales; control sizes and their states (rest, hover, pressed, disabled,
selected, focus); how panels, headers, buttons, segmented controls, fields, chips,
scrubbers and the seek head draw; the four colors keeping their meanings. Draw it as
Nimbalyst mockups in ~/Developer/project-o/nimbalyst-local/mockups/: the show window,
edit mode's Cues page and the Transport tab's scrubber with its seek head, each as it is
and as proposed. Stop for Adam's look; on his OK the correction goes on the branch before
any code. Then Palette, Kit and AppFonts carry the tokens and the shared components, and
every view moves onto them: show mode, edit mode and the settings window, with a test
that fails on a color or a font size made outside them. Fix the playhead area: the
Transport tab's scrubber and seek head (redrawn 2026-11-30) and the playhead on the
Objects page's stage; ask Adam if he meant another. From Area 20's review (2026-12-05):
a step of the right column's divider takes 16.6 ms against its 16 ms target; see that the
drag lays out only what it moves, and run Area 20's benchmark (tests/OAppViewTests/Bench)
before and after. Screenshots of each region before and after go in the brief. Stop for
review after the reference and again after show mode. App only.
```

**Area 23 — Tracking lanes per channel** (branch `area/lanes`)

```
Area: 23, tracking lanes per channel. Spec: docs/specs/11-edit-mode.md §4 (the Tracking
switch, G-45, and the Channel column's attribute chips), with Spec 3 §2 and §3 for the
tracked attributes. Starts after Area 22 is merged. From Adam's tries of 2026-11-30:
normal channel content in the cue grid is fine, but transition, grade, audio transition
and the rest should be reached on each channel "rather than only being added from the
bottom right menu"; "I basically just mean the lanes but as a toggle for a channel and
showing default"; "it should track as it currently does"; transitions and grades track.
On main: one Tracking switch for every list; lanes only for the attributes some cue of
the list sets; the channel's default shown as nothing; a click on a block selects the cue
that set it; values set only through the attribute chips in the inspector's Channel
column. Propose the Spec 11 §4 correction in the plan: a toggle on each channel row's
header opens that channel's lanes, one per tracked attribute (transition, audio
transition, grade, gain) whether or not a cue sets it; each lane's header shows the
channel's default; blocks and lines track as now; a click on a lane's cell opens the same
popover as the attribute chip and sends the same edit.cueChannel. Ask Adam whether the
grid-wide switch stays, and whether the toggles are kept by channel number for every
list, as hidden rows are. Draw it first as a Nimbalyst mockup in
~/Developer/project-o/nimbalyst-local/mockups/ and stop for his look; on his OK the
correction goes on the branch before the code. Tests first, from §13's Tracking tests,
extended. App only: the edits it sends exist.
```

**Area 24 — Cue tiles** (branch `area/cue-tiles`)

```
Area: 24, cue tiles. Spec: docs/specs/10-show-mode-ui.md §6 (a cue cell's thumbnail and
chips, and the View menu's Compact) and docs/specs/4-render-pipeline.md §10 (the thumbnail
job and its cache), with Spec 11 §3's render query and its hide list. Starts after Area 22
is merged. From Adam's tries of 2026-11-30: the chips under each cue are "too much, or at
least cannot show blank channels that it is just holding as it gets too full";
"resizable cues on the show view"; "a way to view only what a cue adds on the thumbnail",
and "aren't cue thumbnails static images? So that's only a 1 time render". On main: a
chip for every channel in number order, a held one outlined in gray even when it holds
nothing, and "+N" past eight; tiles a fixed 212 points wide, Compact dropping the
thumbnails; edit mode's cue grid sized by its zoom slider and a pinch. Propose in the
plan, as Spec 10 §6 and Spec 4 §10 corrections: chips only for what the cue changes (new
content, clears, redundant writes, attribute writes), asking Adam whether held channels
go entirely or only the empty ones; a tile size set like edit mode's zoom and kept in
view.json, with Compact kept; and a View menu toggle for changes-only thumbnails, the
cue's projected state with only the channels it writes new content to, rendered once per
cue and cached like the full thumbnail. Propose how the engine makes them (a variant of
the thumbnail job with its own cache key, or the render query's hide list) with the
trade-off. Draw the tile first as a Nimbalyst mockup in
~/Developer/project-o/nimbalyst-local/mockups/ and stop for Adam's look and the
corrections; on his OK they go on the branch before any code. Tests first, from Spec 10
§18's grid tests and Spec 11 §13's render tests, extended, beside the engine's thumbnail
tests. Stop for review after the engine side. Nothing in the engine runs unattended.
```

**Area 25 — Sections** (branch `area/sections`)

```
Area: 25, sections. Spec: docs/specs/7-cues-lists-and-playlists.md (sections), Spec 1 §2
(a cue's section), Spec 5 §4 (edit.section: duplicate, move, remove), Spec 3 §5 (section
jumps), Spec 10 §6 (the edge and its hues) and Spec 11 §4 and §5 (the cue grid's section
band; the text editor's margin, its section lines and repeats). Starts after Area 22 is
merged. From Adam's tries of 2026-11-30: "ability to change color of section markers";
"more clarity on how sections are marked (perhaps bolding the origin section track
origin)"; "ability to copy sections and for them to be able to be distinguished from one
next to it". On main: a section is a run of consecutive cues that share a section label,
so Duplicate Section, which puts the copy just after the original under the same label,
makes one section of the two (one band, one color, and the next duplicate, move or remove
takes both), as a pasted repeat in the text editor does; the hues come from a fixed
palette of eight, common names always the same hue and other names a hue by a hash; a
jump fires the first cue whose section matches. This changes the format and the edit
path, so the first stage is the spec correction alone: a section with a start of its own,
so two adjacent sections with one label stay two (for example a flag on the cue that
starts a section, or the label kept only on that cue), with the migration of existing
lists; Duplicate Section and repeats making distinct sections; a section's start drawn
in bold in the show grid, the cue grid and the text editor's margin; colors that can be
changed, by name across the library, per section, or both (ask Adam); what a jump does
with two sections of one label. Draw the marking as a Nimbalyst mockup in
~/Developer/project-o/nimbalyst-local/mockups/. Stop for review; on Adam's OK the
correction goes on the branch before any code. Then core (the format, the migration, the
fold) and the engine's edit path, tests first; stop for review; then the app. Nothing in
core/ or engine/ runs unattended.
```

**Area 26 — Seek step and the in/out inspector** (branch `area/in-out`)

```
Area: 26, seek step and the in/out inspector. Spec: docs/specs/10-show-mode-ui.md §7 (the
Transport tab) and §6 (a pool tile's Defaults…), docs/specs/11-edit-mode.md §4 (the
content popover's trim and loop, choice A-6), and Spec 8 §2 for an item's defaults.
Starts after Area 22 is merged. From Adam's tries of 2026-11-30: "ability to change seek
jump amount by right clicking" and "a better way to set in/out points (some kind of
inspector)". On main: Back 10 and Ahead 10, ten seconds as approved on 2026-11-30 with
"other steps, or a setting" as the alternative (docs/STATUS.md, Spec 10 §7, the steps);
in and out typed as seconds in a cue's content popover and in a tile's Defaults….
Propose the Spec 10 §7 and Spec 11 §4 corrections in the plan: a right-click on Back or
Ahead offers the step (ask Adam for the list), the choice kept for the station in
view.json and shown on the buttons; one media inspector for both a cue's media write and
an item's defaults: the scrubber with in and out handles, the frame at the head, In and
Out set at the head with I and O, the typed fields and loop kept. Where its frames come
from is a plan question (the engine's posters and render query, or the app reading the
file): propose with the trade-off and ask; a new engine query stops for review before its
code. Draw it as a Nimbalyst mockup in ~/Developer/project-o/nimbalyst-local/mockups/
and stop for Adam's look; on his OK the corrections go on the branch before the code.
Tests first. Leave room in the inspector for Area 27's end action.
```

**Area 27 — End actions with an offset** (branch `area/end-actions`)

```
Area: 27, end actions with an offset. Spec: docs/specs/4-render-pipeline.md §6 ("End of
media"), docs/specs/3-channel-state-and-projection.md §3 and §4 (endBehavior, the clear
and its transition), Spec 2 §3 (channel N end), Spec 1 §2 and §6 (the media write), Spec
8 §2 (an item's defaults), Spec 10 §7 and Spec 11 §4. Starts after Area 26 is merged,
whose inspector it adds to. From Adam's tries of 2026-11-30: "ability to set video
transitions on end (fade to black etc)", and "we need to be able to add an offset for
cases like a 5 second dissolve; needs to start 5 seconds before the media ends". On main:
a media instance's endBehavior is loop, hold or clear, starting as loop when the write
says loop and as hold otherwise; a cue's media write can say only loop; channel N end sets
it live from the Transport tab; at the out-point, clear issues channel N clear from
source engine, which dissolves with the channel's tracked transition, so the dissolve
fades a held last frame. The first stage is the spec correction alone: the end action
set in a cue's media write, in an item's defaults and live; a transition for the clear;
an offset before the out-point that defaults to that transition's duration, so the end
finishes on the last frame, and can be set; the engine starting the end action at the
out-point less the offset; what a pause, a seek or a scrub into or past that point does;
what "fade to black" means when there is content below. Stop for review; on Adam's OK the
correction goes on the branch before any code. Then core (the format, the commands, the
projection) and the engine, tests first, with harness tests that the end starts on the
frame at the out-point less the offset; stop for review; then the Transport tab and the
inspector. Nothing in core/ or engine/ runs unattended.
```

**Area 28 — The command log** (branch `area/command-log`)

```
Area: 28, the command log. Spec: docs/specs/10-show-mode-ui.md §9 (the command bar), §3
(topics and queries), §4 (view.json and the design reference) and §15; Spec 2 §5 (the
sources) and §9 (the commands topic); Spec 9 §2 (the command log's lines). Starts after
Area 22 is merged. Adam's word of 2026-12-07: "a way to view recently run commands when
the command bar is enabled, some kind of scrolling log presumably above it", and "a log
of all commands run not just by direct user input". On main: the command bar, off by
default (commandBar), is a field across the top of the center; Return sends the command
with source commandbar and shows the result beside it; up and down arrows recall the
last fifty commands typed in the run. The engine already streams every command it runs,
from every source, on the commands topic, each as its log line (time, seq, group,
source, result, the command and its canonical text); the app subscribes to it and shows
none of it. His answers of 2026-12-07: while the bar is on, a scrolling log of every
command the engine runs, whatever its source (a cue, a macro, a key, OSC, the API, the
command bar, the app, the engine itself); each line its time, its source, the command in
canonical text and its result (ok, blocked, stepped on, noop, or refused with the
reason), with a cue's or a macro's commands indented under it; when the app connects,
the run's recent lines filled in from the engine, so an app restart doesn't empty it; a
filter by source; a search of the text; a click on a line puts its command in the bar,
unsent; lines can be copied; the log resizes and collapses, kept in view.json. Propose
the Spec 10 §9, §3 and §4 corrections in the plan: where the log sits (his "presumably
above it"), how many lines it keeps, how a line is tied to the cue or macro that ran it
(its group, the fire record, or a new field), whether notes (Spec 9 §2) show, and the
query that fills it in (its name, how many lines, whether a LAN client may ask), merged
with the live events by seq as Spec 10 §3 merges answers. Draw it as a Nimbalyst mockup
in ~/Developer/project-o/nimbalyst-local/mockups/ on Spec 10 §4's reference and stop for
Adam's look; on his OK the corrections go on the branch before the code. The new query
stops for review before its code; nothing in engine/ runs unattended. Tests first: the
lines made from topic events, the fill-in merged without a line lost or shown twice, the
indenting, the filter, the search, the click into the bar, and a burst (an OSC fader
sending gain thirty times a second) measured with Area 20's benchmark
(tests/OAppViewTests/Bench), the grid and the strip keeping their targets.
```

**Area 29 — Every command in the command browser** (branch `area/command-browser`)

```
Area: 29, every command in the command browser. Spec: docs/specs/11-edit-mode.md §4 (the
palette's command browser) and §9 (the macro editor), docs/specs/10-show-mode-ui.md §11
(Key bindings: a binding's command is picked in the browser), Spec 2 §3 and §4 (the v1
vocabulary and its text forms) and Spec 5 §3 and §4 (the edit commands). Starts after
Area 22 is merged. Adam's word of 2026-12-07: "the full list of commands being in the gui
selection for features like macros and key bindings". On main: the browser offers
Playback (next, previous, cue N, a list's or an item's cue, an item's section, playlist
load, disarm), Channels in a macro and a binding (write media or text, clear, reset,
play, pause and stop, seek, end behavior, lock, freeze, grade, transition, audio
transition, gain), Stacks and outputs, Audio, Macros, Timers, Popups and System
(clearall, preflight, snapshot, undo, redo); anything else only typed in canonical text
at the browser's foot; no edits (Spec 11 §4). Not offered as a form: a cue's state (cue N
state, and an item's or a list's), stack all and audio all, a write's in, out and loop
and its riders (transition, audio transition, grade, gain, once or track), system
restore list and system restore snapshot, media import, rebuild, replace and delete, and
every edit. His answer of 2026-12-07: every Spec 2 §3 command and every edit, each with
a form, in a macro's browser and a key binding's. Propose the Spec 11 §4 and §9 and Spec
10 §11 corrections in the plan: how the edits are laid out (for example by object, then
the address from what exists, then the field or verb with a form for its type, as edit
machine operatorLock.enabled true locks the station); what is left out or marked (the
inverses media undelete and unreplace; what v1 refuses with notInV1, as history jump;
freeze, offered today though live sources are v1.5); and whether a cue's palette takes
the same list (Spec 11 §4: it offers no edits; Spec 5 §2: an edit in a cue is
permanent): ask Adam. Draw the browser with its new groups as a Nimbalyst mockup in
~/Developer/project-o/nimbalyst-local/mockups/ on Spec 10 §4's reference and stop for
Adam's look; on his OK the corrections go on the branch before the code. Tests first,
with one that fails when a command or an edit in OCore's vocabulary has no form in the
browser, and every form's command round-tripping through the printer and the parser
(parse(print(x)) == x). App only: the engine already takes every command and every edit
from every source (Spec 5 §2).
```

**Areas marked `spec needed`**: open Cowork with this repo folder connected and ask for the spec first; it is written in `docs/specs/` and reviewed before its prompt is added here.
