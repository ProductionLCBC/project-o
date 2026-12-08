import AppKit
import Foundation
import OCore
@testable import OMach
@testable import OEngine
@testable import OApp

/// Area 20 — the engine the UI benchmark talks to: the real engine's control
/// side and API hub (the headless harness of Spec 4 §14, with no GPU and no
/// decoder) behind an in-memory connection, under the app's own
/// `EngineSession`. So what reaches the app is what the engine sends, in its
/// order (Spec 10 §3): the engine's own queries (`ApiQueries`), its edits
/// (`LibraryEditor`, through the control loop), its results, its `library`,
/// `history`, `saving`, `live` and `channels` events, and the app's own
/// re-asks and holds as they run against a real engine.
///
/// Three things the headless harness can't draw, it stands in for, as the
/// engine's thumbnail job and media worker would answer them:
///
/// - `thumbnails` queries are answered from the long Sunday's files, and a
///   `library` event that names a cue is followed by a `thumbnails` event for
///   that cue and every cue after it in its list (Spec 4 §10: a change redraws
///   the cue and what tracks from it);
/// - `render` queries (Spec 11 §3) are answered with a picture file;
/// - the `media` answer names each picture's pool tile (Spec 8 §5).
///
/// Nothing is timed here. The engine runs between the app's passes, on the
/// test's thread; what it sent waits, parsed as the app's reader thread
/// parses it, until the benchmark hands it to the app one message per pass,
/// as the socket's reader does (`EngineSupervisor`'s hop).
@MainActor
final class BenchEngine {
    let sunday: LongSunday
    let roots: LoadedRoots
    let headless: HeadlessEngine
    private let wire = AppSide()
    private let socket = EngineSide()
    private let connection: ApiConnection
    private let link: EngineLink
    private let inbox = Inbox()
    private(set) var session: EngineSession?
    private let store: ShowStore
    private let clock: any AppClock

    /// When true, a `thumbnails` query answers null for every cue and a
    /// `thumbnails` event follows for each, as for a list the engine has never
    /// drawn (a playlist's first thumbnails).
    var coldThumbnails = false
    /// When true, the `thumbnails` events drawn after an edit wait until it is false again.
    var holdDrawn = false
    /// What each request the app sent was, by its id: `query catalog`, `command`, `subscribe`…
    private var requests: [Int: String] = [:]
    /// The version of each cue's thumbnail file written so far.
    private var versions: [String: Int] = [:]
    /// `thumbnails` events drawn since the last exchange, sent with the next.
    private var drawn: [Data] = []
    private var renders = 0
    /// The request ids of `media` queries, whose answers get their tiles.
    private var mediaQueries: Set<Int> = []
    private var hub: ApiHub { headless.engine.api }

    init(store: ShowStore, clock: any AppClock, counts: [Int] = LongSunday.long) throws {
        self.store = store
        self.clock = clock
        sunday = try LongSunday.make(counts: counts)
        roots = try sunday.load()
        headless = try HeadlessEngine(library: roots.library, machine: roots.machine, media: roots.media)
        headless.attachDocuments(roots)
        headless.launch(machineRoot: sunday.machineRoot)
        headless.waitForSnapshots()
        // Spec 4 §13 — the `metrics` topic, once a second while the app listens, from a summary like the black box's.
        headless.engine.metricsSource = {
            var snapshot = MetricsSnapshot(tickNanoseconds: 16_666_667)
            snapshot.uptimeSeconds = 600
            snapshot.ticks = 36_000
            snapshot.outputs = [1, 2].map { MetricsSnapshot.OutputSnapshot(output: $0, presented: 36_000, rePresented: 0, dropped: 0, displayedLate: 0,
                                                                          latencyP50Ns: 8_000_000, latencyP99Ns: 12_000_000) }
            return snapshot
        }
        let hub = headless.engine.api
        hub.identify(ApiHub.Identity(machine: roots.machine.settings.uuid, run: UUID(uuidString: "51e251e2-0000-4000-8000-000000000002") ?? UUID(),
                                     mach: "org.lcbc.projecto.engine.bench"))
        connection = hub.accept(socket, origin: .local)
        link = EngineLink(transport: wire)
        let inbox = self.inbox
        link.start { incoming in inbox.add(incoming) }
    }

    /// The engine's `hello`, then a session over it, wired to the window's
    /// model as `SessionWiring` wires it, and the conversation it starts
    /// (subscribe; `state`, `catalog` and `media`; the lists to hold) run
    /// until the engine has nothing more to say.
    func connect(model: ShowModel, mach: MachLink?) throws {
        _ = connection.drain(seconds: 5)
        for line in socket.take() { wire.deliver(line) }
        guard case .hello(let hello)? = inbox.take().first else { throw BenchError.noHello }
        let session = EngineSession(link: link, hello: hello, store: store, clock: clock)
        self.session = session
        model.transmit = { [weak session] request, answer in
            guard let session else { return answer(nil) }
            session.send(request, completion: answer)
        }
        // Area 24 — the changes-only pictures asked for while the grid shows them, as `SessionWiring` has it.
        session.changesOnly = model.settings.showsChangesOnly
        model.showsChangesOnly = { [weak session] on in session?.changesOnly = on }
        model.hold = { [weak session] lists in session?.hold(lists: lists) }
        model.note = { [weak session] fields, text in session?.send(.note(fields, text: text)) }
        mach?.connect(name: hello.mach)
        session.start()
        settle()
    }

    enum BenchError: Error {
        case noHello
    }

    // MARK: - The conversation

    /// What has arrived and waits for the app, in order.
    var waiting: Int { inbox.count }

    /// Whether the app has sent anything the engine hasn't taken.
    var hasRequests: Bool { wire.hasLines }

    /// The messages that have arrived, taken to be handed to the app.
    func takeArrived() -> [Incoming] { inbox.take() }

    /// What a message is, for the benchmark's breakdown: `event live`, `answer list`, `reply command`…
    func kind(of message: Incoming) -> String {
        switch message {
        case .event(let topic, _): return "event " + topic
        case .reply(let id, _): return requests[id] ?? "reply"
        case .hello: return "hello"
        case .unknown: return "unknown"
        case .closed: return "closed"
        case .crash: return "crash"
        }
    }

    /// Hands the app's requests to the engine, runs `ticks` builds, and
    /// collects what the engine sent back, parsed. Returns how many messages
    /// arrived.
    @discardableResult
    func exchange(ticks: Int = 1) -> Int {
        var replies: [Data] = []
        for line in wire.take() {
            if let reply = standIn(for: line) { replies.append(reply) } else { hub.receive(line, from: connection) }
        }
        for _ in 0..<max(1, ticks) { headless.tick() }
        // An edit's documents are written on the writer's thread, and the next build says so (`saving`).
        headless.waitForWrites()
        headless.tick()
        hub.workers.sync {}
        _ = connection.drain(seconds: 10)
        let written = socket.take()
        var lines: [Data] = []
        if !holdDrawn {
            lines = drawn
            drawn = []
        }
        for line in written {
            lines.append(withTiles(line))
            drawThumbnails(after: line)
        }
        lines += replies
        for line in lines { wire.deliver(line) }
        return lines.count
    }

    /// Runs the conversation until the engine has nothing more to say and the
    /// app nothing more to ask: every message applied, untimed. For setting a
    /// moment up.
    func settle(rounds: Int = 30) {
        for _ in 0..<rounds {
            exchange()
            let messages = takeArrived()
            // One burst, as the app applies what arrives together.
            store.batch { for message in messages { session?.receive(message) } }
            if messages.isEmpty, !wire.hasLines, drawn.isEmpty || holdDrawn { return }
        }
    }

    /// The engine runs `ticks` builds with nothing asked: a second is 60.
    @discardableResult
    func idle(ticks: Int) -> Int {
        exchange(ticks: ticks)
    }

    // MARK: - What the harness can't draw

    /// A `thumbnails` or `render` query, answered as the thumbnail job would; nil for anything the engine answers.
    private func standIn(for line: Data) -> Data? {
        guard let request = try? JSONValue.parse(line).objectValue, let id = request["id"] else { return nil }
        let type = request["type"]?.stringValue ?? "?"
        if let number = id.intValue { requests[number] = type == "query" ? "answer " + (request["what"]?.stringValue ?? "?") : "reply " + type }
        guard type == "query" else { return nil }
        switch request["what"]?.stringValue {
        case "thumbnails":
            guard let list = list(named: request) else { return nil }
            let files: [JSONValue] = list.cues.map { cue in
                let uuid = cue.uuid.uuidString.lowercased()
                if coldThumbnails {
                    drawn.append(event(list: list, cue: uuid, version: nextVersion(of: uuid)))
                    return .object(["cue": .string(uuid), "file": .null])
                }
                return .object(["cue": .string(uuid), "file": .string(LongSunday.thumbnailPath(cue: uuid, version: currentVersion(of: uuid)))])
            }
            return encode(["id": id, "type": .string("answer"), "stack": .number(Double(LongSunday.thumbnailStack)), "thumbnails": .array(files)])
        case "render":
            renders += 1
            let file = "thumbnails/render/bench-\(renders % 4).png"
            write(picture: file, seed: renders, width: 640, height: 360)
            return encode(["id": id, "type": .string("answer"), "file": .string(file), "width": .number(640), "height": .number(360),
                         "overflow": .array([]), "fallbackFonts": .array([])])
        case "media":
            if let number = id.intValue { mediaQueries.insert(number) }
            return nil
        default:
            return nil
        }
    }

    /// The list a query names, as the engine holds it now.
    private func list(named request: [String: JSONValue]) -> List? {
        let library = headless.engine.control.library
        if let text = request["listUuid"]?.stringValue, let uuid = UUID(uuidString: text) { return library.list(uuid: uuid) }
        if let text = request["local"]?.stringValue, let uuid = UUID(uuidString: text) { return headless.engine.control.machine.localList(uuid: uuid) }
        if let number = request["list"]?.intValue { return library.list(number: number) }
        return nil
    }

    private func currentVersion(of cue: String) -> Int {
        if let version = versions[cue] { return version }
        // A cue the long Sunday didn't draw (the fixture's own lists, a new cue): drawn now, as the job's cache would hold it.
        versions[cue] = 1
        let path = LongSunday.thumbnailPath(cue: cue, version: 1)
        if !FileManager.default.fileExists(atPath: sunday.machineRoot.appendingPathComponent(path).path) {
            write(picture: path, seed: cue.hashValue & 0xff, width: 320, height: 180)
        }
        return 1
    }

    private func nextVersion(of cue: String) -> Int {
        let version = (versions[cue] ?? 1) + 1
        versions[cue] = version
        write(picture: LongSunday.thumbnailPath(cue: cue, version: version), seed: version, width: 320, height: 180)
        return version
    }

    private var pictures: [String: Data] = [:]

    private func write(picture path: String, seed: Int, width: Int, height: Int) {
        let key = "\(width)x\(height)-\(seed % 8)"
        let data = pictures[key] ?? LongSunday.png(width: width, height: height, seed: seed % 8)
        pictures[key] = data
        let url = sunday.machineRoot.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
    }

    /// Spec 10 §3, the `thumbnails` topic — "A cue thumbnail written, with its stack, list, cue and file".
    private func event(list: List, cue: String, version: Int) -> Data {
        encode(["type": .string("event"), "topic": .string("thumbnails"), "seq": .number(0), "stack": .number(Double(LongSunday.thumbnailStack)),
              "list": .number(Double(list.number)), "listUuid": .string(list.uuid.uuidString.lowercased()), "cue": .string(cue),
              "file": .string(LongSunday.thumbnailPath(cue: cue, version: version))])
    }

    /// A `library` event that names cues: the job draws each named cue and every cue after it in its list again,
    /// and a `thumbnails` event follows for each, with the next exchange.
    private func drawThumbnails(after line: Data) {
        guard let message = try? JSONValue.parse(line).objectValue, message["type"]?.stringValue == "event",
              message["topic"]?.stringValue == "library", let changed = message["changed"]?.arrayValue else { return }
        let library = headless.engine.control.library
        var from: [UUID: Int] = [:]
        // Each change carries its address beside `object` (Spec 5 §2): `list`, `listUuid`, `cue`.
        for change in changed.compactMap(\.objectValue) {
            guard let text = change["listUuid"]?.stringValue, let uuid = UUID(uuidString: text), let list = library.list(uuid: uuid) else { continue }
            let first = change["cue"]?.stringValue.flatMap { cue in list.cues.firstIndex { $0.uuid.uuidString.lowercased() == cue.lowercased() } } ?? 0
            from[uuid] = min(from[uuid] ?? first, first)
        }
        for (uuid, first) in from.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard let list = library.list(uuid: uuid) else { continue }
            for cue in list.cues[first...] {
                let id = cue.uuid.uuidString.lowercased()
                drawn.append(event(list: list, cue: id, version: nextVersion(of: id)))
            }
        }
    }

    /// The `media` answer with each picture's pool tile, as the media worker writes them (Spec 8 §5).
    private func withTiles(_ line: Data) -> Data {
        guard !mediaQueries.isEmpty, var message = try? JSONValue.parse(line).objectValue, message["type"]?.stringValue == "answer",
              let id = message["id"]?.intValue, mediaQueries.remove(id) != nil, let items = message["media"]?.arrayValue else { return line }
        message["media"] = .array(items.map { item in
            // Each item is its index entry with `index`, `presence`, `replacedBy`, `uses` and `tile` beside it (Spec 10 §3).
            guard var object = item.objectValue, let entry = try? JSONCoding.decode(MediaEntry.self, from: item),
                  let name = MediaPosters.tileName(of: entry) else { return item }
            let path = MediaPosters.tileFolder + "/" + name
            // Only the tiles written: the worker hasn't made one for a file it hasn't read.
            guard FileManager.default.fileExists(atPath: sunday.machineRoot.appendingPathComponent(path).path) else { return item }
            object["tile"] = .string(path)
            return .object(object)
        })
        return encode(message)
    }

    private func encode(_ fields: [String: JSONValue]) -> Data {
        Data(JSONCanonical.line(.object(fields)).utf8)
    }

    // MARK: - Ending

    func stop() {
        hub.closeAll()
        headless.stop()
        sunday.remove()
    }
}

// MARK: - The two ends of the connection

/// The app's end: what `EngineLink` writes to and reads from.
private final class AppSide: EngineTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [Data] = []
    private var onLine: (@Sendable (Data) -> Void)?

    func start(onLine: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable () -> Void) {
        lock.lock()
        self.onLine = onLine
        lock.unlock()
    }

    @discardableResult
    func send(_ line: Data) -> Bool {
        lock.lock()
        lines.append(line)
        lock.unlock()
        return true
    }

    func close() {}

    func take() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        let taken = lines
        lines = []
        return taken
    }

    var hasLines: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !lines.isEmpty
    }

    /// One line from the engine, read as the app's reader thread reads it.
    func deliver(_ line: Data) {
        lock.lock()
        let onLine = self.onLine
        lock.unlock()
        onLine?(line)
    }
}

/// The engine's end: what its connection's writer writes to.
private final class EngineSide: ApiTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [Data] = []

    func write(_ line: Data) -> Bool {
        lock.lock()
        lines.append(line)
        lock.unlock()
        return true
    }

    func close() {}

    func take() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        let taken = lines
        lines = []
        return taken
    }
}

/// What has arrived for the app, parsed, in order.
private final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Incoming] = []

    func add(_ incoming: Incoming) {
        lock.lock()
        items.append(incoming)
        lock.unlock()
    }

    func take() -> [Incoming] {
        lock.lock()
        defer { lock.unlock() }
        let taken = items
        items = []
        return taken
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return items.count
    }
}

// MARK: - The Mach channel

/// Spec 10 §2 — the meters "15 times a second, for each channel whose content
/// has sound", as the engine's Mach channel would hold them: a level that
/// moves every fourth display refresh. No surfaces: the pictures' cost is the
/// GPU's, not the main thread's.
final class BenchMach: MachSource, @unchecked Sendable {
    private let lock = NSLock()
    private var polls = 0
    /// The channels whose content has sound.
    var sounding: [Int] = [1, 6]

    func connect(name: String) throws {}
    func disconnect() {}

    var state: MachClient.State {
        lock.lock()
        polls += 1
        let step = polls / 4
        let channels = sounding
        lock.unlock()
        var state = MachClient.State()
        state.meters = channels.map { channel in
            let level = Float(0.2 + 0.6 * abs(sin(Double(step + channel) * 0.7)))
            return MeterReading(channel: channel, peak: level, rms: level * 0.7)
        }
        state.meterFrames = step
        return state
    }
}
