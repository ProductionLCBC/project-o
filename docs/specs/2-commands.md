# Spec 2: Commands

2026-10-25 · @Adam Granby · Status: accepted 2026-10-25; corrected 2026-11-30 on Adam's word (§3 and §6, `channel N seek`, Spec 10 choice U-5), and 2026-12-07 on his answers for Area 25 (§3, the nearest section), and 2026-12-08 on his answers for Area 27 (§2, a media write's end action; §3, a clear's own transition and `channel N end`'s clear settings; §4, their object forms; §5, the end action's clear from the `engine`; §6, their OSC; §8, their checks) and for Area 28 (§3 and §6, `system crash` and `system hang`; §8, a refusal sent on the `commands` topic; §9, the fire record's `by`, `cue` and `label`, and the topic as the log's lines; §10, their tests) · Builds on Spec 1 (objects and format); Spec 3 (channel state and projection) defines what channel commands do to state

## 1. Purpose and scope

Everything an operator, a cue, a macro, a key, a console or a remote app does to Project O is a command. This spec defines the command language once: its grammar, its v1 vocabulary, how commands are stored (Spec 1) and spoken (OSC, the API, the command bar), where they come from, and what happens when they run. Spec 3 defines what channel commands do to channel state; this spec defines everything up to that boundary.

**In scope:** the canonical text grammar; the full v1 runtime vocabulary; the mapping between text and command objects; sources and selection expansion; the OSC address scheme and feedback; macro guards; execution rules (validation, errors, lock, ordering); the log entry; the API envelope.

**Out of scope:** library edit commands (Spec 5, Editing, defines their vocabulary, inverses and the edit log; this spec fixes only their shape), timeline and timecode commands (v2), and the UI's palette, which is a view over this vocabulary.

**Rules every command obeys**

- A command names its target by number, never by label. `channel 2 clear`, never `channel Foreground clear`.
- Every command has exactly one canonical text form and one object form, convertible both ways without loss.
- Commands are absolute. "Selected" is expanded to numbers before a command exists, so a macro, a cue or a log entry never depends on what someone had highlighted.
- Every input path emits the same vocabulary and nothing else. The UI composes and shows commands; it has no private verbs, apart from the few local requests that control the engine process, the lock and the operator's own screen (Spec 10 §3).
- A command either runs or is rejected with a reason before anything changes. There are no partial runs.
- Every executed command is logged with its source, and the log is the only history the app has.

## 2. Canonical text grammar

One command per line. Words are separated by spaces; case is ignored for keywords and significant inside quoted strings.

```
command   := target [number] verb [argument...] [rider...]
target    := channel | stack | output | audio | timer | popup | macro | history | playlist | list | item | system | edit | media
verb      := a keyword from the vocabulary table
argument  := integer | decimal | duration | string | ref | keyword | hash | json
rider     := transition REF [DURATION] SCOPE | audiotransition REF [DURATION] SCOPE
           | grade REF [DURATION] SCOPE | gain DECIBELS SCOPE | chase SCOPE | build INTEGER
scope     := once | track
```

Some verbs have no target number (`next`, `previous`, `undo`), and a few targets take two numbers (`item 4 cue 3`). The vocabulary table lists each exact form.

**Tokens**

| Token | Form | Examples |
| --- | --- | --- |
| integer | digits, optional sign | `2`, `-1` |
| decimal | digits with a point | `0.5`, `-6` (gain is decimal decibels) |
| duration | `MM:SS`, `H:MM:SS`, or a number of seconds; written to the object as ms | `5:00`, `0:30`, `1.5` |
| timecode | `HH:MM:SS:FF` | `01:00:00:00` |
| string | double-quoted, JSON escapes (`\n`, `\"`, `\\`) | `"Great is Thy faithfulness,\nO God my Father"` |
| ref | `media sha256:<hex>`, `slide:<uuid>`, `input N`, `text <string>` | `media sha256:9f2c...` |
| hash | `sha256:` and the hex, abbreviated to its first 12 hex characters in the command bar as in a ref | `sha256:9f2c...` |
| json | a JSON object or array: a structured value (Spec 5 §4) or a recorded inverse (Spec 8 §2) | `{…}` |
| keyword | an unquoted word from a fixed set | `on`, `off`, `toggle`, `loop`, `once`, `track` |

**Content expressions** follow `write`: `media sha256:... [in DURATION] [out DURATION] [loop | end hold | end clear [transition REF [DURATION]] [offset DURATION]] [gain DECIBELS] [sync MS]` (the end action added 2026-12-08 for Area 27; Spec 3 §4), `text "..."` for a body-only write or `text body "..." title "..."` for several fields, `slide:<uuid> [build N]`, `input N`, or `empty`. Hashes may be abbreviated to their first 12 hex characters in the command bar and are expanded on parse; stored and logged forms are always full.

**Riders** sit at the end of a write in any order, each ending in its scope. `once` applies to this write only; `track` holds until something writes the attribute again. A rider without a scope is an error, not a default, so the two meanings never get confused in a cue. Inside a media write, `gain DECIBELS` with no scope after it is the content's gain override; with a scope it is the rider. Likewise `transition REF [DURATION]` right after `end clear`, with no scope after it, is the end action's transition; with a scope it is the rider, so `end clear transition 3 1.0 once` is a Clear with the channel's transition and a `once` rider (Area 27). A standalone attribute write (`channel N transition`, `audiotransition`, `grade`, `gain`) is always tracked (Spec 3 §3 rule 2): the parser accepts a trailing `track`, rejects `once`, and prints neither.

**Examples**

```
channel 1 write media sha256:9f2c... loop transition 2 1.0 once
channel 2 write text "There is no shadow\nof turning with Thee"
channel 2 grade 5
channel 2 grade 5 2.0
channel 2 gain -6
channel 2 clear
channel 2 reset
output 1 stack 4
stack 2 blackout on
next
item 4 cue 3
list 42 cue 3
item 4 section "chorus"
timer 1 set 5:00
popup 3 set "Nursery: please come to room 12" clearafter 30
macro 12
```

## 3. The v1 vocabulary

The complete runtime vocabulary for v1. **Lock** says what happens when the target channel is locked: *blocked* means the command is refused when its source is a cue or a timeline and runs from any other source; *passes* means lock never applies. **Undo** is the history class: *runtime* commands snapshot channel state before they run (undo restores it, from v1.5), *none* are logged but not undoable; *edit* commands carry their inverse and are undone by edit undo (Spec 5 §8). `N` is the target's number; every channel command, `stack N blackout` and `audio N mute` also take the word `all`, for every channel, stack or audio output. With `all`, `toggle` turns every one on unless every one is already on, when it turns them all off (Spec 10 §7).

**Channels**

| Text form | Object | Effect | Lock | Undo |
| --- | --- | --- | --- | --- |
| `channel N write CONTENT [riders]` | `channel.write` | Writes content; riders write attributes once or tracked | blocked | runtime |
| `channel N clear [transition R [DURATION]]` | `channel.clear` | Writes empty content; attributes untouched; with `transition`, this clear alone goes with that transition, at that length or its own, and no attribute changes (Spec 3 §3 rule 5; added 2026-12-08 for Area 27) | blocked | runtime |
| `channel N reset` | `channel.reset` | Tracked attributes back to channel defaults; content untouched | passes | runtime |
| `channel N transition R [DURATION]` | `channel.transition` | Tracked transition write | blocked | runtime |
| `channel N audiotransition R [DURATION]` | `channel.audioTransition` | Tracked audio transition write | blocked | runtime |
| `channel N grade R` [DURATION] | `channel.grade` | Tracked grade write, interpolated over the optional duration (instant by default); `grade 0` means none | blocked | runtime |
| `channel N gain DECIBELS` | `channel.gain` | Tracked gain write | blocked | runtime |
| `channel N play`, `pause`, `stop` | `channel.transport` | Transport on the instance; stop is pause and rewind, poster frame stays | passes | runtime |
| `channel N seek DURATION` | `channel.seek` | Moves the instance's playhead to DURATION past its in-point, held inside the media; a stopped instance is left paused there (added 2026-11-30, Spec 10 choice U-5) | passes | runtime |
| `channel N end loop`, `hold`, `clear [transition R [DURATION]] [offset DURATION]` | `channel.endBehavior` | The instance's end action (Spec 3 §4, Spec 4 §6): `clear` sets the clear whole, its transition and offset as named, else the channel's transition at the start and that transition's length; `loop` and `hold` change the action and keep the clear's settings (corrected 2026-12-08 for Area 27) | passes | runtime |
| `channel N lock`, `unlock` | `channel.lock` | Operator state, outside tracking | passes | none |
| `channel N freeze on`, `off` | `channel.freeze` | Live sources only (v1.5) | passes | runtime |
| `channel N skip`, `back` | `channel.track` | Audio sets only (v1.5) | passes | runtime |

Also in the channel family: `channel N build K` (`channel.build`), which changes the build index of the current designed slide, is a `noop` on other content, passes lock, and is runtime-undoable.

**Stacks and outputs**

| Text form | Object | Effect | Lock | Undo |
| --- | --- | --- | --- | --- |
| `output N stack M` | `output.stack` | Switches the output's live stack with its switch transition | passes | runtime |
| `stack N blackout on`, `off`, `toggle` | `stack.blackout` | Mutes every slot with the output's blackout transition; video only; `stack all` for every stack, each with its own output's transition | passes | runtime |
| `stack N mute CHANNEL on`, `off`, `toggle` | `stack.mute` | Mutes one channel's slot in that stack | passes | runtime |

**Playlist and library navigation**

| Text form | Object | Effect | Lock | Undo |
| --- | --- | --- | --- | --- |
| `next`, `previous` | `playlist.next`, `playlist.previous` | Fires the next or previous cue; crosses item boundaries; nothing past the end | passes (the cue's writes obey lock) | runtime |
| `cue N [state]` | `playlist.cue` | Fires cue N of the live list; with `state`, after taking up the state its list leaves before it (Spec 3 §5) | passes | runtime |
| `item N cue M [state]` | `playlist.goto` | Fires that cue and makes its item live; `state` as for `cue` | passes | runtime |
| `item N section "NAME"` | `playlist.section` | Fires the first cue of the nearest section of that name in item N: the one the live cue is in, else the next after it, else the last before it (Spec 3 §5) | passes | runtime |
| `list N cue M [state]` | `list.goto` | Fires that cue in a library master; the list becomes live with lookahead confined to it; `state` as for `cue` | passes | runtime |
| `playlist "TITLE"` | `playlist.load` | Makes a playlist live with no cue fired; the first `next` fires its first cue (Spec 7 §3–§4) | passes | none |
| `disarm` | `playlist.disarm` | Clears the armed trigger, so nothing fires on its own; the engine sends it when a trigger's cue is no longer next at its time (Spec 7 §4) | passes | none |

**Timers, popups and audio**

| Text form | Object | Effect | Lock | Undo |
| --- | --- | --- | --- | --- |
| `timer N set DURATION [up]` | `timer.set` | Sets a countdown, or with `up` a count-up, and stops it (Spec 6 §6) | passes | none |
| `timer N start`, `pause`, `reset` | `timer.start`, `timer.pause`, `timer.reset` | Runs, pauses, returns to the set value and stops | passes | none |
| `popup N set "TEXT" [clearafter SECONDS]` | `popup.set` | Sets the slot; every `[Popup N]` box updates | passes | runtime |
| `popup N clear` | `popup.clear` | Clears the slot | passes | runtime |
| `audio N mute on`, `off`, `toggle` | `audio.mute` | Mutes a numbered audio output; `audio all` for every one | passes | runtime |

**Macros, history and system**

| Text form | Object | Effect | Lock | Undo |
| --- | --- | --- | --- | --- |
| `macro N` | `macro.run` | Runs the macro's commands in order; each inner command is logged and judged on its own | per inner command | per inner command |
| `undo`, `redo` | `history.undo`, `history.redo` | Runtime or edit undo depending on the filter in view; operator lock allows runtime, blocks edit. In v1, before runtime undo exists, both are edit undo (Spec 5 §8) | passes | none |
| `history jump N` | `history.jump` | Jumps to a point within the current filter. v1.5, with the history view; in v1 it is rejected with `notInV1` (Spec 5 §8) | passes | none |
| `system clearall` | `system.clearAll` | Clear content and reset attributes on every channel; the panic button, no confirmation | passes | runtime |
| `system preflight` | `system.preflight` | Runs the pre-flight report on the live playlist | passes | none |
| `system snapshot` | `system.snapshot` | Writes a snapshot of both roots' documents now (Spec 9 §3) | passes | none |
| `system crash engine` | `system.crash` `{target: "engine"}` | Ends the engine with a crash, to test the app's starting it again (Spec 10 §2): it answers `ok`, writes its line and sends it on the `commands` topic, and half a second later aborts on its control thread, never the render thread, so macOS writes a crash report and the run doesn't end clean (G-165). Added 2026-12-08 for Area 28, on Adam's answers: no setting guards it | passes | none |
| `system crash app` | `system.crash` `{target: "app"}` | Has the operator app crash, to test the engine's opening it again (Spec 10 §2): the engine sends `crash` to each connection that named the app, and the app aborts at once; `noop` when no app is connected (G-167). Added 2026-12-08 for Area 28 | passes | none |
| `system hang engine` | `system.hang` | Stops the engine answering, to test "The engine isn't responding" (Spec 10 §2): it answers `ok`, writes its line and sends it, then its control loop and its API stop for good, `ping` included, while the outputs keep running on what was live (Spec 4 §12), until the engine is ended (G-166). Added 2026-12-08 for Area 28 | passes | none |
| `system restore list N version V` | `system.restoreList` `{list, version}` | Replaces list N with one of its kept versions (Spec 9 §6) | passes | edit |
| `system restore snapshot "ID"` | `system.restoreSnapshot` `{id}` | Replaces the documents a snapshot covers with its copies (Spec 9 §6) | passes | edit |
| `media import "PATH"` | `media.import` `{path}` | Imports a file or a folder (Spec 8 §3). The result is `ok` with a `job` id once PATH is readable; the files' outcomes follow on the `media` topic (Spec 8 §7) | passes | none |
| `media rebuild` | `media.rebuild` | Walks the media folders now (Spec 8 §4) | passes | none |
| `media replace HASH HASH` | `media.replace` `{old, new}` | Points every reference at the new item and records the mapping (Spec 8 §6) | passes | edit |
| `media delete HASH` | `media.delete` `{id}` | Moves the item's files to the Trash and keeps its entry as deleted (Spec 8 §6) | passes | edit |
| `media undelete HASH {…}` | `media.undelete` `{id, files}` | Delete's inverse: puts the files back and clears the deletion | passes | edit |
| `media unreplace HASH HASH {…}` | `media.unreplace` `{old, new, refs, mapping, defaults}` | Replace's inverse: puts back the references, the mapping and the new item's defaults as they were | passes | edit |

**Edit commands** share the shape `edit OBJECT ADDRESS [VERB] [ARGUMENTS]`, where a field path after the address means `set` (`edit channel 2 label "Lyrics"`), each carrying its inverse in the log entry. Spec 5 defines them; this spec reserves the `edit` target so the grammar, the log and the API already accommodate them.

## 4. Text and object forms

The object form is what is stored (Spec 1) and sent over the API; the text form is what the command bar, the raw command view, the log view and OSC addresses use. One function each way, and `parse(print(x)) == x` for every object.

**Mapping rules**

- `cmd` is `target.verb` in camelCase; the target's number becomes a field named after the target (`"channel": 2`, `"output": 1`, `"timer": 1`). Two-number commands name both (`"item": 4, "cue": 3`).
- Keyword arguments become enum strings (`"state": "on"`, `"mode": "stop"`); numeric arguments keep their names from the vocabulary table (`"stack": 4`, `"db": -6`).
- Durations are written in text as `MM:SS` or seconds and stored as integer `ms`. Every spelling parses in every field; printing is canonical per field: in and out points and timers print clock style (`0:02`, `5:00`, `1:02:03` from an hour, `0:01.5` for a fraction), transition, audio transition and grade durations, and an end action's offset, print seconds with a decimal point (`1.0`, `0.25`). Timecode stays a string.
- Content expressions become the `content` object defined in Spec 1 section 6; riders become the `transition`, `audioTransition`, `grade`, `gain`, `chase` and `build` fields with `scope`. A clear's own transition is a `transition` field `{ref, ms}` with no `scope`; `channel.endBehavior` carries `mode` and, with `clear`, `transition` `{ref, ms}` and `offsetMs`; each part is left out when it isn't named, `ms` too (added 2026-12-08 for Area 27).
- Strings are JSON strings in both forms; the text form escapes them the same way JSON does.
- Printing is canonical: lowercase keywords, one space between tokens, full hashes, riders in the fixed order transition, audiotransition, grade, gain, chase, build. Any accepted spelling parses; only the canonical spelling is printed.

**Example, both ways**

```
channel 1 write media sha256:9f2c... in 0:02 loop transition 2 1.0 once grade 5 track
```

```json
{ "cmd": "channel.write", "channel": 1,
  "content": { "kind": "media", "ref": "sha256:9f2c...", "in": 2000, "loop": true },
  "transition": { "ref": 2, "ms": 1000, "scope": "once" },
  "grade": { "ref": 5, "scope": "track" } }
```

**Short forms** are accepted by the parser and expanded: `ch` for `channel`, `tr` for `transition`, abbreviated hashes, and a bare cue number in the live list (`7` for `cue 7`). None are ever printed.

## 5. Sources

Every command enters through one of these paths and is tagged with its source for the log and for lock decisions. No path has a private vocabulary.

| Source | How commands arrive | Notes |
| --- | --- | --- |
| `ui` | Buttons, clicks and drags in the operator app compose a command object and submit it through the engine's local socket (Spec 10 §2) | Selection expansion happens here, before submission |
| `key` | The app maps a key (with device) to one command through the key-binding table (Spec 10 §9); the scheduler is the same table keyed by day and time | Bindings are absolute: `channel 2 pause`, never "pause selected" |
| `osc` | OSC messages mapped one-to-one by the address scheme in section 6 | The primary external control path |
| `midi`, `streamdeck` | The binding table with a device column; a note, CC or button maps to one command | MIDI is v1.5 if cheap |
| `macro` | A macro's commands run in order; each inner command is logged with source `macro` and the macro number, or, in a macro a cue runs, with the cue's source and the macro number (Spec 3 §8) | A macro can call another macro; depth is capped at 8 and cycles are rejected at save (macro depth, below) |
| `cue` | Firing a cue runs its commands in order with source `cue`, the list and cue uuid | Subject to channel lock |
| `timeline` | v2; same rules as `cue` | Subject to channel lock |
| `scheduler` | Time-of-day entries in the binding table | Runs with source `scheduler` |
| `startup`, `shutdown` | The startup and shutdown macros from machine settings | Logged as such |
| `commandbar` | Typed text, parsed, shown canonically before Enter | Off by default |
| `api` | WebSocket clients on the local network (Spec 10 §2) | Section 9 |
| `restore` | Undo and history restores | Pass lock; show as "restored" in provenance |

One more source, `engine`, covers commands the engine issues to itself: an end action's clear, `channel N clear transition R DURATION` with the clear's transition and length (Spec 4 §6; corrected 2026-12-08 for Area 27), fallback and recovery actions. They are logged like any other, pass lock, and are never user-visible as buttons.

**Selection expansion.** `selected` is a UI token, never a command argument. When the operator presses a button that acts on the selection, the UI expands it to one command per selected channel at that moment (`channel 2 clear`, `channel 5 clear`) and submits them as a group, so the log shows exactly what happened and a macro recorded from the UI contains absolute numbers. Stack selection and channel selection are independent tokens with the same rule.

**Groups.** Commands submitted together (a cue's commands, a macro's, a UI expansion) carry a shared `group` id in their log entries, so undo treats them as one step and the history view shows them as one row that expands.

**Macro depth.** A macro can call another macro up to 8 deep. Every macro entered and every cue fired inside one group uses up one of the 8 levels; the cue that the group's own navigation fires (`next`, `cue N`, …) does not, so a cue's macros nest as deep as a key's. A macro runs whole or not at all: submitted directly, as from a key, OSC, the UI or the API, one that loops or nests too deep is rejected (§8); held by a cue, or reached where fewer levels are left, it runs nothing and is logged `noop`.

## 6. OSC

The OSC address is the text form with slashes: `/o/TARGET/NUMBER/VERB`, and the arguments are the rest of the command. Anyone who can read the vocabulary table can write the OSC without a second document.

**Addresses**

| Command | OSC |
| --- | --- |
| `channel 2 grade 5` | `/o/channel/2/grade` `i:5` |
| `channel 2 write media sha256:... loop transition 2 1.0 once` | `/o/channel/2/write` `s:"media sha256:... loop transition 2 1.0 once"` |
| `channel 2 clear` | `/o/channel/2/clear` (no arguments) |
| `channel 2 clear transition 2 5.0` | `/o/channel/2/clear` `s:"transition 2 5.0"` (Area 27) |
| `channel 2 end clear transition 2 5.0 offset 5.0` | `/o/channel/2/end` `s:"clear transition 2 5.0 offset 5.0"`; `end hold` is `s:"hold"` (Area 27) |
| `channel 2 seek 1:30` | `/o/channel/2/seek` `s:"1:30"`, `i:90` or `f:90.5` (seconds) |
| `output 1 stack 4` | `/o/output/1/stack` `i:4` |
| `stack 2 blackout toggle` | `/o/stack/2/blackout` `s:"toggle"` |
| `stack all blackout toggle` | `/o/stack/all/blackout` `s:"toggle"` |
| `next` | `/o/next` |
| `cue 7` | `/o/cue` `i:7` |
| `item 4 cue 3` | `/o/item/4/cue` `i:3` |
| `timer 1 set 5:00` | `/o/timer/1/set` `s:"5:00"` or `i:300` (seconds); `up` follows as `s:"up"`, as a cue's `state` does (`/o/list/42/cue` `i:3` `s:"state"`) |
| `popup 3 set "text" clearafter 30` | `/o/popup/3/set` `s:"text"` `i:30` |
| `macro 12` | `/o/macro/12` |
| `system clearall` | `/o/system/clearall` |
| `system crash engine` | `/o/system/crash` `s:"engine"`; `s:"app"` for the app |
| `system hang engine` | `/o/system/hang` `s:"engine"` |
| `system restore list 42 version 16` | `/o/system/restore` `s:"list 42 version 16"` |
| `media rebuild` | `/o/media/rebuild` |

**Argument rules.** Typed OSC arguments map positionally to the verb's arguments: integers for numbers and seconds, floats for decibels and decimal durations, strings for text and keywords. As an alternative for any command, a single string argument is parsed as the remainder of the text form, which is how a write with riders travels in one message; a single string is read as the remainder first and as the typed argument when that fails, so a caption's plain text still lands in `popup N set`. Both spellings reach the same command object; the log records the object. The address words are case-insensitive like keywords, and the `ch` and `tr` short forms expand there too. A value that does not survive a 32-bit float (`-6.1` dB) is sent and accepted as a double (`d`); integers and whole seconds are `i`.

**Bundles** run as one group (section 5), in order, and either all validate or none run.

**Feedback.** The engine sends state changes to every configured OSC target (machine settings) and to any client that registers with `/o/register s:host i:port`, which lasts 60 seconds and is renewed by repeating it. Feedback addresses mirror state, not commands:

| Address | Arguments | When |
| --- | --- | --- |
| `/o/live/playlist`, `/o/live/item`, `/o/live/cue`, `/o/live/label` | `s`, `i`, `i`, `s` | Live position changes, including an edit that renumbers it (Spec 7 §6) |
| `/o/live/armed` | `i:item` `i:cue` `i:ms`, or none | A trigger arms, or an edit moves its cue; no arguments when it disarms, lapses or fires (Spec 7 §6) |
| `/o/channel/N/content` | `s:kind` `s:label` | Content changes, including clear |
| `/o/channel/N/state` | `s` (`empty`, `playing`, `paused`, `held`, `missing`) | Transport or content changes |
| `/o/channel/N/remaining` | `i:ms` | Once a second while timed content plays, only to clients that subscribed to that channel's remaining time (see below) |
| `/o/output/N/stack` | `i` | Stack switches |
| `/o/stack/N/blackout` | `i:0 or 1` | Blackout changes |
| `/o/timer/N` | `s:formatted` `i:ms` | Once a second while running, and after every timer command that changes it; `i` is the value in milliseconds, signed for a countdown (Spec 6 §8) |
| `/o/popup/N` | `s` | Set or cleared |
| `/o/lock/N` | `i` | Channel lock changes |

High-rate feedback is opt-in per address: a client sends /o/subscribe s:"/o/channel/2/remaining" to start receiving it and /o/unsubscribe with the same address to stop; subscriptions expire with the client's registration. Everything else in the table is sent to every target on change. Any client may ask for a current value with `/o/query` `s:"/o/channel/2/state"` and receives the feedback message once; `/o/query` `s:"/o/metrics"` answers with the engine's live metrics summary (Spec 4 §13) as one string argument of JSON. Errors go back to the sender as `/o/error` `s:address` `s:reason`.

**Ports** default to 8000 in; out targets carry their own host and port. The `/o` prefix is fixed so console maps written for one campus work at every campus.

## 7. Guards

Any command in a macro can carry one guard. A guard is a comparison between a readable value and a constant; the command runs only when it holds. There is no else and no loop: an else is a second line with the opposite guard.

```
guard := when VALUE OPERATOR CONSTANT | when VALUE is empty | when VALUE is not empty
value := [Timer N] | [Popup N] | [Time] | [Date] | [Live Item] | [Live Cue] | [Live Title]
       | [Channel N Content] | [Channel N State] | [Output N Stack] | [Stack N Blackout] | [Channel N Lock]
operator := is | is not | greater than | less than
```

Examples:

```
when [Timer 1] is 0:00 channel 2 clear
when [Output 1 Stack] is 2 output 1 stack 1
when [Channel 2 Content] is empty channel 2 write text "Welcome"
```

In the object form a guard is a `when` field: `{"var": "Timer 1", "op": "is", "value": "0:00"}`. Values compare as durations when both sides parse as durations, as numbers when both parse as numbers, otherwise as case-insensitive strings. `[Channel N Content]` reads as the content kind plus its label (`"text: Verse 1"`), so `is empty` is the useful comparison.

Guards are evaluated at the moment the command would run, inside the macro's group, against the state as earlier commands in the same group have changed it. The palette shows a guard as a chip; the raw view shows the `when` clause. Guards on cue commands are reserved in the schema and rejected by the v1 validator, so the field exists without the behavior.

## 8. Execution semantics

A command passes through four stages: parse, validate, execute, log. The first two can reject; the last two cannot fail silently.

**Validate** checks, in order: the target number exists (or is `all`); referenced objects exist (a preset, a transition, a macro); arguments are in range (gain within ±60 dB, offsets within ±1000 ms, opacity 0–1); a media write says `loop` or `end`, never both, and an end action's or a clear's transition applies to pixels (Spec 1 §2), each refused `badValue` otherwise (added 2026-12-08 for Area 27); content references resolve in the media index (a missing file is allowed and produces the missing state, an unknown id is rejected); macro depth and cycles. A group validates as a whole, each command against the state the commands before it leave, so `playlist "TITLE"` then `item N cue M` fires a cue of that playlist (Spec 10 §6): one bad command rejects the group, and the rejection names the command and the reason.

**Lock.** A channel's lock blocks `write`, `clear` and tracked attribute writes whose source is `cue` or `timeline`. The blocked command is logged with result `blocked` and the cue still counts as fired; its other channels run. Every other source passes. Lock never enters tracking and is never restored by undo. An edit held by a cue, macro, key binding or scheduler entry that operator lock, library mode or a library changed since its holder was saved refuses at run time is logged `blocked` the same way, and the rest of its group runs (Spec 5 §2).

**Missing media.** A write of an id whose file is missing succeeds: the channel enters the missing state, shows the badge, and renders nothing for the pixel path while text fields, if any, still render. Pre-flight is the place this is meant to be caught.

**Decoder budget.** A write that would exceed the channel's decoder cap cuts the oldest content out, logs a `steppedOn` event with the write, and flashes the strip's transition bar red.

**Ordering within a group.** Commands run in array order, and later commands see earlier ones' effects. Within one cue the convention is content writes in channel-number order; the editor keeps that order and the validator does not require it.

**Timing.** Commands take effect on the next engine frame boundary after they are accepted, so a group of writes lands on the same frame. A `transition` rider's duration starts at that boundary; an audio transition offset is measured from the same point, which is what makes J and L cuts identical from a key, a Time trigger or timecode.

**Idempotence rules from the UX spec** are honored at execution, not at validation: writing the media already on a channel restarts it from its in-point with a dissolve from the current frame; writing identical text is a no-op with no transition; writing the same designed slide with a different build index animates to that build.

**Results.** Every executed command yields one of `ok`, `blocked`, `noop` or `steppedOn`; a rejected command yields `rejected` with a reason, which goes to its sender and on the `commands` topic (§9), and is never written to the log (corrected 2026-12-08 for Area 28, on Adam's answers: a refusal went only to its sender). A group refused whole is refused for each of its commands, each with the group's reason, which names the command that failed (G-158).

## 9. The log entry and the API envelope

**Log entry.** One JSON line per executed command or note (Spec 9 §2), appended to the day's log file, `machine/logs/commands-YYYY-MM-DD.jsonl`. The history view is this session's slice of it; runtime undo (v1.5) reads the `snapshot` reference.

```json
{ "ts": "2026-11-01T09:14:03.117-05:00", "seq": 4821, "group": "g-7f1a2b3c",
  "source": { "kind": "cue", "list": "a9f0...", "cue": "11aa...", "playlist": "2b2b..." },
  "kind": "runtime", "undo": "runtime", "result": "ok",
  "command": { "cmd": "channel.write", "channel": 1, "content": { "kind": "media", "ref": "sha256:9f2c..." } },
  "text": "channel 1 write media sha256:9f2c...",
  "snapshot": "s-4821",
  "fire": { "listTitle": "Great Is Thy Faithfulness", "ccli": "18723", "by": 4820, "cue": 1, "label": "Verse 1" } }
```

`fire` appears only on the first command of a cue group and snapshots the list's title and CCLI number at fire time, since masters change later; CCLI reporting is a query over these lines. It also keeps, at fire time (added 2026-12-08 for Area 28, on Adam's answer), `by`, the `seq` of the line that fired the cue (a navigation line such as `next` or a trigger's `next`, a click's `item N cue M`, or `cue N` in a macro or a cue), the cue's number, `cue`, and its `label`; each is written only when it has a value, so an older line reads as before. A cue fired inside a cue or a macro logs its group after its caller's lines, so `by`, not the order of lines, says what fired it; the command log shows a cue's lines under that line (Spec 10 §9). `kind` is `runtime`, `edit` or `note` (Spec 9 §2); edit entries carry `inverse`, another command object, and `undo: "edit"`. `group` is `g-` and eight hex characters, made by the engine. A macro's own line is logged with `undo: "none"`, followed by each inner command under the same group with source `macro` and the macro's number (with the cue's source and the macro's number when a cue ran the macro, so lock still applies, Spec 3 §8); a cue fired by `next` or any other navigation is logged as the navigation line, then the cue's commands as their own cue group. A command refused, from any source, is answered to its sender with result `rejected` and a `reason` of the form `code: message` (over OSC, `/o/error`, §6) and sent on the `commands` topic (below); it never reaches the runtime log (corrected 2026-12-08 for Area 28). Navigation that only browses (not in the vocabulary above, UI-only) reaches the log as a note the app sends (Spec 9 §2).

**API envelope.** The WebSocket API carries the same objects. A client sends a request and receives a response with the same `id`; the engine pushes `event` messages for state changes to subscribed clients. A connection carries answers and events in the order the engine produces them, so an answer reflects every event sent before it; an event carries the `seq` of the log line that caused it, or of the last line logged before it. The operator app is a client of the same API over the engine's local socket (Spec 10 §2). Until the API server exists (Area 19), the engine's areas publish their events and answer their queries and requests through the engine's own publisher, which their tests read in-process.

```json
{ "id": 17, "type": "command", "command": { "cmd": "channel.clear", "channel": 2 } }
{ "id": 17, "type": "result", "result": "ok", "seq": 4822 }
{ "id": 18, "type": "commands", "commands": [ ... ], "group": true }
{ "id": 19, "type": "subscribe", "topics": ["live", "channels", "timers", "commands"] }
{ "type": "event", "topic": "channels", "channel": 2, "state": "empty", "content": null, "seq": 4822 }
{ "id": 20, "type": "query", "what": "state" }
```

A `media import` result also carries the `job` its outcomes are reported under (Spec 8 §7). Spec 9 adds the `note` request (Spec 9 §2), the `versions` and `snapshots` queries (Spec 9 §6), and the `history` and `saving` topics (Spec 9 §5 and §7). Spec 10 §3 defines the `channels` topic, gives the `preview` topic its rate and adds the `outputs`, `audio`, `popups`, `thumbnails`, `engine` and `devices` topics, the `catalog`, `list`, `media`, `listUse`, `thumbnails`, `devices` and `fonts` queries, the requests only the local socket takes, and the `group` and `applied` an applied edit's result carries. A query is answered with its request's `id` as `{"id": …, "type": "answer", …}` and the fields its definition gives, and refused with the rejected result Spec 10 §3 shows. Spec 11 §3 adds the `render` and `uses` queries.

**Auth and discovery.** The engine listens on the LAN with a token from the Keychain; the first message on a connection must be `{"type": "auth", "token": "..."}` or the socket closes. The operator app connects instead over a local socket in the machine root that only the same macOS user can open, sends no token, and never reads the Keychain, which only the engine touches (Spec 10 §2). The service advertises over Bonjour as `_projecto._tcp` with the machine's campus name, so a remote finds it without an address. Nothing listens beyond the local network, and there is no cloud relay.

**The `commands` topic** (rewritten 2026-12-08 for Area 28, on Adam's answers) sends each line of the command log once, as it is written to the day's file (Spec 9 §2), with its own `seq` and `ts`: every executed command, a typing run as its one line when the run closes (Spec 5 §5), and every note. A build's lines go first among its events; a line written between builds, a note or a run closing, goes with the next build's. It also sends each refusal, from any source, as it happens: the line the command would have been, with `result: "rejected"` and its `reason`, the `source` and `ts`, and the `seq` of the last line logged before it, without `group`, `kind` or `undo`; with `command` and `text` when it parsed, else `text` alone, what was sent (an OSC message as its address and arguments, an API command that didn't read as its JSON), cut at 1,000 characters. A refusal is never written, and no answer holds one. The `commands` query (Spec 10 §3) answers with the lines the engine keeps (Spec 9 §2). The operator app shows the topic as its command log (Spec 10 §9); it also serves the two uses it was first reserved for, a warm-standby engine on a second Mac that subscribes and applies the same commands against the same library, and external loggers or CCLI tooling that want the fire stream live rather than from files.

```json
{ "type": "event", "topic": "commands", "ts": "2026-11-01T09:14:03.117-05:00", "seq": 4821, "group": "g-7f1a2b3c",
  "source": { "kind": "cue", "list": "a9f0...", "cue": "11aa...", "playlist": "2b2b..." },
  "kind": "runtime", "undo": "runtime", "result": "ok",
  "command": { "cmd": "channel.write", "channel": 1, "content": { "kind": "media", "ref": "sha256:9f2c..." } },
  "text": "channel 1 write media sha256:9f2c...",
  "fire": { "listTitle": "Great Is Thy Faithfulness", "ccli": "18723", "by": 4820, "cue": 1, "label": "Verse 1" } }
{ "type": "event", "topic": "commands", "ts": "2026-11-01T09:14:05.402-05:00", "seq": 4823,
  "source": { "kind": "osc" }, "result": "rejected", "reason": "unknownTarget: chanel is not a target",
  "text": "/o/chanel/2/clear" }
```

**Versioning.** The envelope carries `"api": 1` in the auth reply, and in `hello` on the local socket (Spec 10 §2). Adding fields never bumps it; changing a field's meaning does.

## 10. Tests this spec implies

- **Round trip.** For every row of the vocabulary table, a text example parses to the expected object and prints back to the canonical text; `parse(print(x)) == x` over a corpus that includes every rider, every short form, abbreviated hashes, escaped strings and both duration spellings.
- **Rejections.** Table-driven: unknown target, missing rider scope, out-of-range gain, unknown media id, macro cycle, guard on a cue command. Each yields `rejected` with the documented reason and nothing changes.
- **Selection expansion.** A UI action on channels {2, 5} produces exactly `channel 2 ...` and `channel 5 ...` in one group, in number order.
- **OSC mapping.** Every vocabulary row maps to its address and back; typed-argument and single-string forms produce the same object; a bundle with one invalid message runs nothing.
- **Feedback.** Each state change in section 6 emits exactly one message per registered target; `/o/query` returns the same payload; registration expires after 60 seconds without renewal.
- **Lock.** A locked channel refuses `write`, `clear` and tracked attribute writes from `cue` and `timeline` sources, logs `blocked`, and accepts the same commands from every other source.
- **Groups.** A cue's commands land on one frame boundary; a macro's commands run in order with each inner command logged under the macro's group id.
- **Log.** Every executed command produces one line with the fields in section 9; the first command of a cue group carries `fire`, with `by`, `cue` and `label` (Area 28). The `commands` topic sends each line once, as written, and each refusal; no refusal is written (Area 28, Spec 10 §18).
- **API.** A LAN connection without auth closes; a command yields a result with the same id; subscribed clients receive answers and events in the order the engine produced them.

## Resolved questions

- **`cue N`** fires in the live list, never the browsed one.
- **`audio all mute`** is a first-class command form; nothing in the vocabulary depends on built-in macros, which may change.
- **Bonjour service name** `_projecto._tcp` is a placeholder that follows the product name.
- **Per-channel remaining time** is opt-in: a client subscribes per channel with `/o/subscribe` (or the API's `channels` topic, which carries a playing channel's position once a second, Spec 10 §3) and receives it once a second only while subscribed, so nothing is chatty by default.
