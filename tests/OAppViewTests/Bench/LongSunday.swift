import AppKit
import Foundation
import OCore
import OEngine

/// Area 20 — the fixture the UI benchmark runs on: "a long Sunday of about 15
/// items and 250 cues" (Adam's answer of 2026-12-02). It is made in code on a
/// temporary copy of `tests/fixtures/library-v1`, as the documents the engine
/// loads (Spec 1 §5), so the engine's own loader reads it and checks it:
///
/// - one playlist, "Sunday", of 15 items: 3 headers and 12 linked lists of 6
///   to 51 cues, 250 cues in all;
/// - cues with sections, Time and advance triggers, and notes;
/// - 6 channels, 2 stacks, 2 outputs and 150 media items;
/// - the fixture's second playlist and its library lists, for switching;
/// - made-up words only, no lyrics (CLAUDE.md);
/// - a thumbnail PNG for every cue and a tile for every picture in the pool,
///   written under the machine root, as the engine writes them (Spec 4 §10,
///   Spec 8 §5), so the app reads its pictures as it does on a show.
///
/// Nothing here is a copyrighted lyric or medium: the words are drawn from a
/// fixed list of everyday words, and the media files are a few bytes each.
struct LongSunday {
    /// The Sunday playlist, the fixture's own uuid, so its file is written over.
    static let sunday = "b1a70000-0000-4000-8000-000000000001"
    /// The fixture's second playlist, "Sunday Night".
    static let sundayNight = "b1a70000-0000-4000-8000-000000000010"
    /// The fixture's library lists: 42 and 7.
    static let list42 = "a9f00000-0000-4000-8000-00000000002a"
    static let list7 = "a9f00000-0000-4000-8000-000000000007"
    /// How many cues each of the twelve linked lists has: 250 in all, the longest 51.
    static let long = [6, 9, 12, 15, 18, 21, 24, 27, 30, 51, 17, 20]
    /// The same shape, small, for the smoke test the benchmark runs without `O_BENCH`: 46 cues.
    static let small = [2, 3, 3, 4, 3, 3, 3, 3, 4, 10, 4, 4]
    /// The thumbnail stack (the fixture's `thumbnailStack`).
    static let thumbnailStack = 1

    let folder: URL
    var libraryRoot: URL { folder.appendingPathComponent("library") }
    var machineRoot: URL { folder.appendingPathComponent("machine") }
    /// How many cues each linked list has.
    let counts: [Int]
    /// The twelve linked lists' uuids, in playlist order.
    let lists: [String]
    /// The longest list, of 51 cues, where the text editor is typed in.
    var longest: String { lists[counts.indices.max { counts[$0] < counts[$1] } ?? 0] }
    /// The media ids, videos first.
    let media: [String]

    /// Makes the fixture in a new temporary folder, its lists with these many cues.
    static func make(counts: [Int] = long) throws -> LongSunday {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oapp-bench-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: fixtureRoot, to: folder)
        var maker = Maker(folder: folder, counts: counts)
        try maker.write()
        return LongSunday(folder: folder, counts: counts, lists: maker.listUuids, media: maker.mediaIds)
    }

    /// The uuid of a list's cue, by the list's place among the twelve and the cue's index (Spec 1 §4's uuids, made up).
    static func cue(list index: Int, _ cue: Int) -> String {
        String(format: "c%03d0000-0000-4000-8000-%012d", 101 + index, cue + 1)
    }

    /// The roots as the engine loads them, refused when the loader reports an error.
    func load() throws -> LoadedRoots {
        let roots = try LoadedRoots.load(libraryRoot: libraryRoot, machineRoot: machineRoot)
        if roots.hasErrors { throw FixtureError.invalid(roots.issueLines.joined(separator: "\n")) }
        return roots
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }

    enum FixtureError: Error, CustomStringConvertible {
        case invalid(String)
        var description: String {
            switch self {
            case .invalid(let lines): return "the long Sunday didn't load: \(lines)"
            }
        }
    }

    static let fixtureRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // Bench
        .deletingLastPathComponent()   // OAppViewTests
        .deletingLastPathComponent()   // tests
        .appendingPathComponent("fixtures/library-v1")

    // MARK: - Pictures

    /// A PNG of one flat color with a band, at a thumbnail's size: what the
    /// engine's thumbnail job writes is a PNG of the stack's picture (Spec 4 §10).
    static func png(width: Int, height: Int, seed: Int) -> Data {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return Data() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let hue = CGFloat((seed * 37) % 360) / 360
        NSColor(calibratedHue: hue, saturation: 0.55, brightness: 0.35, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor(calibratedWhite: 0.9, alpha: 1).setFill()
        NSRect(x: width / 8, y: height / 3, width: width * 3 / 4, height: max(2, height / 10)).fill()
        NSRect(x: width / 6, y: height / 2, width: width * 2 / 3, height: max(2, height / 10)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    /// Where a cue's thumbnail of a given version sits under the machine root
    /// (`thumbnails/<stack>/<cue uuid>-<version>.png`, Spec 4 §10).
    static func thumbnailPath(cue: String, version: Int) -> String {
        "thumbnails/\(thumbnailStack)/\(cue)-\(version).png"
    }
}

// MARK: - Making it

/// Writes the documents. Every value is deterministic, so two runs measure the same show.
private struct Maker {
    let folder: URL
    let counts: [Int]
    var listUuids: [String] = []
    var mediaIds: [String] = []
    private var videos: [String] = []
    private var images: [String] = []
    private var sounds: [String] = []

    init(folder: URL, counts: [Int]) {
        self.folder = folder
        self.counts = counts
    }

    private var library: URL { folder.appendingPathComponent("library") }
    private var machine: URL { folder.appendingPathComponent("machine") }

    mutating func write() throws {
        try writeMachine()
        try writeChannelsAndStacks()
        try writeMedia()
        try writeLists()
        try writePlaylist()
        try writeThumbnails()
    }

    private func save(_ value: JSONValue, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((JSONCanonical.string(value) + "\n").utf8).write(to: url)
    }

    private func read(_ url: URL) throws -> [String: JSONValue] {
        guard let object = try JSONValue.parse(Data(contentsOf: url)).objectValue else { throw LongSunday.FixtureError.invalid(url.path) }
        return object
    }

    // MARK: Machine

    /// A writable machine with no startup macro, as the engine's tests run it, and two display outputs at 1080p60:
    /// the fixture's SDI output at 29.97 is another rate family, which no engine runs beside a 60p display.
    private func writeMachine() throws {
        var settings = try read(machine.appendingPathComponent("machine.json"))
        settings["libraryMode"] = .string("writable")
        settings["startupMacro"] = .null
        settings["dropChannels"] = .object(["audio": .number(6), "image": .number(1), "video": .number(1)])
        try save(.object(settings), to: machine.appendingPathComponent("machine.json"))

        var outputs = try read(machine.appendingPathComponent("outputs.json"))
        guard var list = outputs["outputs"]?.arrayValue, var first = list.first?.objectValue else { throw LongSunday.FixtureError.invalid("outputs.json") }
        var second = first
        first["defaultStack"] = .number(1)
        second["uuid"] = .string("0d7d0000-0000-4000-8000-000000000002")
        second["number"] = .number(2)
        second["label"] = .string("Confidence")
        second["defaultStack"] = .number(2)
        second["device"] = .string("display:FA21CBA0-0000-4000-8000-000000000002")
        list = [.object(first), .object(second)]
        outputs["outputs"] = .array(list)
        try save(.object(outputs), to: machine.appendingPathComponent("outputs.json"))
    }

    // MARK: Channels and stacks

    /// Six channels: the fixture's three, a lower third, a logo and a sound bed.
    private func writeChannelsAndStacks() throws {
        var channels = try read(library.appendingPathComponent("channels.json"))
        guard var list = channels["channels"]?.arrayValue, let template = list.last?.objectValue else { throw LongSunday.FixtureError.invalid("channels.json") }
        let more: [(number: Int, label: String, usual: String)] = [(4, "Lower Third", "text"), (5, "Logo", "media"), (6, "Sound", "media")]
        for channel in more {
            var made = template
            made["number"] = .number(Double(channel.number))
            made["label"] = .string(channel.label)
            made["usualContent"] = .string(channel.usual)
            made["defaultPreset"] = .number(1)
            made["uuid"] = .string(String(format: "8d1e0000-0000-4000-8000-%012d", channel.number))
            list.append(.object(made))
        }
        channels["channels"] = .array(list)
        try save(.object(channels), to: library.appendingPathComponent("channels.json"))

        var stacks = try read(machine.appendingPathComponent("stacks.json"))
        guard var stackList = stacks["stacks"]?.arrayValue, var main = stackList.first?.objectValue else { throw LongSunday.FixtureError.invalid("stacks.json") }
        func slot(_ channel: Int) -> JSONValue {
            .object(["channel": .number(Double(channel)), "mute": .bool(false), "opacity": .number(1), "preset": .null])
        }
        main["slots"] = .array([1, 2, 4, 5, 6].map(slot))
        stackList[0] = .object(main)
        stacks["stacks"] = .array(stackList)
        try save(.object(stacks), to: machine.appendingPathComponent("stacks.json"))
    }

    // MARK: Media

    /// 145 more items in the library's index, 150 with the fixture's five: videos, stills and sounds. Each file is a
    /// few bytes under the media root, so the engine finds it there (Spec 8 §2: a file there and not yet hashed
    /// counts present).
    private mutating func writeMedia() throws {
        var index = try read(library.appendingPathComponent("media-index.json"))
        var entries = index["entries"]?.arrayValue ?? []
        let mediaRoot = library.appendingPathComponent("media")
        for n in 1...145 {
            let kind: String
            let path: String
            switch n {
            case 1...90: kind = "video"; path = String(format: "motion/loop-%03d.mp4", n)
            case 91...130: kind = "image"; path = String(format: "stills/still-%03d.png", n)
            default: kind = "audio"; path = String(format: "sound/bed-%03d.wav", n)
            }
            let bytes = Data("project-o bench media \(n)".utf8)
            let id = "sha256:" + SHA256.hex(SHA256.digest(bytes))
            let file = mediaRoot.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file)
            var entry: [String: JSONValue] = [
                "addedAt": .string("2026-11-20T10:00:00Z"),
                "defaults": .object(["defaultChannel": kind == "audio" ? .number(6) : .number(1), "gain": .null, "grade": .null,
                                     "loop": .bool(kind == "video"), "syncOffsetMs": .null, "trimInMs": .null, "trimOutMs": .null]),
                "folder": .string((path as NSString).deletingLastPathComponent),
                "hasAlpha": .bool(false),
                "hasAudio": .bool(kind != "image"),
                "id": .string(id),
                "kind": .string(kind),
                "modified": .string("2026-11-20T09:59:58Z"),
                "path": .string(path),
                "size": .number(Double(bytes.count)),
            ]
            switch kind {
            case "video":
                entry["codec"] = .string("avc1")
                entry["durationMs"] = .number(Double(30_000 + n * 1000))
                entry["fps"] = .object(["den": .number(1), "num": .number(30)])
                entry["width"] = .number(1920)
                entry["height"] = .number(1080)
                entry["poster"] = .string(MediaPosters.posterPath(id: id, inMs: 0) ?? "")
                videos.append(id)
            case "image":
                entry["width"] = .number(1920)
                entry["height"] = .number(1080)
                images.append(id)
            default:
                entry["codec"] = .string("lpcm")
                entry["durationMs"] = .number(Double(120_000 + n * 1000))
                sounds.append(id)
            }
            entries.append(.object(entry))
            mediaIds.append(id)
        }
        index["entries"] = .array(entries)
        try save(.object(index), to: library.appendingPathComponent("media-index.json"))
        // The pool's tiles, as the media worker writes them (Spec 8 §5), for every picture in the index.
        let tiles = machine.appendingPathComponent(MediaPosters.tileFolder)
        try FileManager.default.createDirectory(at: tiles, withIntermediateDirectories: true)
        for (n, value) in entries.enumerated() {
            guard let object = value.objectValue, let entry = try? JSONCoding.decode(MediaEntry.self, from: .object(object)),
                  let name = MediaPosters.tileName(of: entry) else { continue }
            try LongSunday.png(width: 256, height: 144, seed: 1000 + n).write(to: tiles.appendingPathComponent(name))
        }
    }

    // MARK: Lists

    private static let words = ["morning", "river", "light", "open", "stone", "hollow", "bright", "wander", "harbor", "golden", "quiet",
                                "field", "lantern", "meadow", "window", "carry", "season", "gather", "ember", "valley", "rising", "shore",
                                "silver", "bread", "table", "garden", "north", "kindle", "steady", "song", "evening", "road", "home", "wide",
                                "clear", "deep", "rain", "cedar", "path", "near"]

    /// A line of made-up words, the same for the same seed.
    static func line(_ seed: Int) -> String {
        var state = UInt64(truncatingIfNeeded: seed &* 2_654_435_761 &+ 97)
        var picked: [String] = []
        for _ in 0..<(4 + seed % 3) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            picked.append(words[Int((state >> 33) % UInt64(words.count))])
        }
        let text = picked.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The sections a song runs through, and how many cues each takes.
    private static let sections: [(String, Int)] = [("Verse 1", 4), ("Chorus", 3), ("Verse 2", 4), ("Chorus", 3), ("Bridge", 2), ("Chorus", 3), ("Tag", 1)]

    private mutating func writeLists() throws {
        let folder = library.appendingPathComponent("lists/Worship")
        for (index, count) in counts.enumerated() {
            let number = 101 + index
            let uuid = String(format: "b0000000-0000-4000-8000-%012d", number)
            listUuids.append(uuid)
            let title = Self.line(number * 7).split(separator: " ").prefix(3).joined(separator: " ")
            var cues: [JSONValue] = []
            var section = 0
            var inSection = 0
            for n in 0..<count {
                let (name, length) = Self.sections[section % Self.sections.count]
                let cue = LongSunday.cue(list: index, n)
                var commands: [JSONValue] = []
                if n == 0 || n % 10 == 0 {
                    let video = videos[(number * 5 + n) % videos.count]
                    commands.append(.object(["channel": .number(1), "cmd": .string("channel.write"),
                                             "content": .object(["kind": .string("media"), "loop": .bool(true), "ref": .string(video)]),
                                             "transition": .object(["ms": .number(1000), "ref": .number(2), "scope": .string("once")])]))
                }
                if n == 0, index % 3 == 0 {
                    commands.append(.object(["channel": .number(6), "cmd": .string("channel.write"),
                                             "content": .object(["kind": .string("media"), "ref": .string(sounds[index % sounds.count])])]))
                }
                if n == 0, index % 4 == 1 {
                    commands.append(.object(["channel": .number(5), "cmd": .string("channel.write"),
                                             "content": .object(["kind": .string("media"), "ref": .string(images[index % images.count])])]))
                }
                commands.append(.object(["channel": .number(2), "cmd": .string("channel.write"),
                                         "content": .object(["kind": .string("text"),
                                                             "fields": .object(["body": .string(Self.line(number * 1000 + n) + "\n" + Self.line(number * 1000 + n + 500))])])]))
                if n % 8 == 3 {
                    commands.append(.object(["channel": .number(4), "cmd": .string("channel.write"),
                                             "content": .object(["kind": .string("text"), "fields": .object(["body": .string(Self.line(n + 77))])])]))
                }
                let timed = n % 9 == 5
                cues.append(.object([
                    "advanceAfterMs": n % 11 == 7 ? .number(12_000) : .null,
                    "commands": .array(commands),
                    "label": .string(name),
                    "note": .string(n % 7 == 2 ? "Lights to blue for " + Self.line(n).lowercased() : ""),
                    "section": .string(name),
                    "trigger": timed ? .object(["ms": .number(8000), "type": .string("time")]) : .object(["type": .string("go")]),
                    "uuid": .string(cue),
                ]))
                inSection += 1
                if inSection >= length {
                    section += 1
                    inSection = 0
                }
            }
            let list: JSONValue = .object([
                "app": .string(OCore.appVersion), "author": .string("Project O"), "ccli": .string(""), "copyright": .string("Made up for the benchmark"),
                "cues": .array(cues), "kind": .string("list"), "number": .number(Double(number)), "schema": .number(1), "timeline": .null,
                "title": .string(title), "trackThrough": .bool(false), "uuid": .string(uuid), "version": .number(1),
            ])
            try save(list, to: folder.appendingPathComponent(String(format: "%03d-bench-%d.json", number, number)))
        }
    }

    // MARK: The playlist

    private func writePlaylist() throws {
        var items: [JSONValue] = []
        let headers: [Int: String] = [0: "Pre-service", 3: "Worship", 8: "Response"]
        var list = 0
        for slot in 0..<15 {
            let item = String(format: "1e000000-0000-4000-8000-%012d", slot + 1)
            if let header = headers[slot] {
                items.append(.object(["kind": .string("header"), "label": .string(header), "uuid": .string(item)]))
            } else {
                items.append(.object(["kind": .string("linked"), "list": .number(Double(101 + list)), "listUuid": .string(listUuids[list]), "uuid": .string(item)]))
                list += 1
            }
        }
        var playlist = try read(machine.appendingPathComponent("playlists/sunday.json"))
        playlist["items"] = .array(items)
        try save(.object(playlist), to: machine.appendingPathComponent("playlists/sunday.json"))
    }

    // MARK: Thumbnails

    /// A thumbnail for every cue of the twelve lists, version 1 (Spec 4 §10's names). The fake engine writes the
    /// others' as they are first asked for.
    private func writeThumbnails() throws {
        let folder = machine.appendingPathComponent("thumbnails/\(LongSunday.thumbnailStack)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pictures = (0..<12).map { LongSunday.png(width: 320, height: 180, seed: $0) }
        for (index, count) in counts.enumerated() {
            for n in 0..<count {
                let cue = LongSunday.cue(list: index, n)
                try pictures[(index + n) % pictures.count].write(to: machine.appendingPathComponent(LongSunday.thumbnailPath(cue: cue, version: 1)))
            }
        }
    }
}
