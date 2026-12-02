import AppKit
import Foundation
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Area 20 — the UI benchmark's harness: the window at 1440 by 900 points,
/// on no screen, over the long Sunday and the engine behind it
/// (`BenchEngine`), with a clock the benchmark moves (`StepClock`) and a Mach
/// channel whose meters move (`BenchMach`).
///
/// A moment is measured as the main thread's work, split three ways:
///
/// - **apply**: the action, then each message the engine sends back, one
///   pass each, as the socket's reader hands them over: the store, the
///   models and the regions' refreshes;
/// - **layout**: `layoutSubtreeIfNeeded` after each round trip, as the run
///   loop lays the window out once its passes are done;
/// - **draw**: each view AppKit marked as needing display and that shows,
///   its own content drawn (`draw(_:)`) over the part of it that shows. Every
///   view of a window has its own layer on macOS, so a refresh redraws a
///   view's own content and not its subviews'; a view out of sight stays
///   marked until it shows, as AppKit leaves it.
///
/// The engine's own work, the files and the pictures read off the main
/// thread, and Core Animation's commit of the layers are outside the timing.
/// The views made and removed are counted by walking the window's views
/// outside the timing too.
///
/// With `O_BENCH=1` each moment runs on the long Sunday, `O_BENCH_WARMUPS`
/// times to warm up (2 by default), then `O_BENCH_RUNS` times (10 by
/// default), and the table goes to the
/// log and, as JSON, to the file `O_BENCH_OUT` names. Without it each moment
/// runs once, on a small Sunday of the same shape (`LongSunday.small`), as a
/// smoke test that the moment still works; no time is asserted.
@MainActor
final class Bench {
    let clock = StepClock()
    let store = ShowStore()
    let model: ShowModel
    let window: MainWindowController
    let machSource = BenchMach()
    let mach: MachLink
    let engine: BenchEngine
    var view: ShowWindowView { window.regions }
    var session: EngineSession? { engine.session }
    private(set) var results: [Result] = []
    /// Messages the engine sent for an action, held for a moment to apply (`capture`).
    var captured: [Captured] = []

    static var isFull: Bool { ProcessInfo.processInfo.environment["O_BENCH"] == "1" }
    static var runs: Int { isFull ? max(1, Int(ProcessInfo.processInfo.environment["O_BENCH_RUNS"] ?? "") ?? 10) : 1 }
    static var warmUps: Int { isFull ? max(0, Int(ProcessInfo.processInfo.environment["O_BENCH_WARMUPS"] ?? "") ?? 2) : 0 }

    init() throws {
        model = ShowModel(store: store, clock: clock)
        mach = MachLink(source: machSource, clock: clock, offMain: { work, done in MainActor.assumeIsolated { done(work()) } })
        window = MainWindowController(model: model, mach: mach, clock: clock)
        model.confirm = { _, reply in reply(true) }
        engine = try BenchEngine(store: store, clock: clock, counts: Self.isFull ? LongSunday.long : LongSunday.small)
        view.machineRoot = engine.sunday.machineRoot
        view.chooseFiles = { _, answer in answer([]) }
        view.reveal = { _ in }
        view.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        try engine.connect(model: model, mach: mach)
        view.refreshAll()
        settle()
        // The draw phase counts each view's own drawing, which holds only where every view has its own layer.
        print("bench: layer-backed: window \(view.layer != nil), a grid cell \(view.grid.document.cells.first?.layer != nil)")
    }

    func stop() {
        engine.stop()
    }

    // MARK: - Setting a moment up (untimed)

    /// The conversation run until it is quiet, every picture read, the window laid out and drawn: where every run starts.
    func settle() {
        for _ in 0..<30 {
            engine.exchange()
            let messages = engine.takeArrived()
            warm(messages)
            for message in messages { session?.receive(message) }
            if messages.isEmpty, !engine.hasRequests { break }
        }
        view.layoutSubtreeIfNeeded()
        warmShownPictures()
        view.layoutSubtreeIfNeeded()
        _ = drawDirty()
    }

    /// Moves the app's clock, running what falls due (the app's own timers: typing's sends, notices), untimed.
    func advance(_ seconds: TimeInterval) {
        clock.advance(by: seconds)
    }

    // MARK: - Measuring

    /// One run's numbers, in milliseconds.
    struct Run {
        var apply = 0.0
        var layout = 0.0
        var draw = 0.0
        var longest = 0.0
        var passes = 0
        var made = 0
        var removed = 0
        /// The passes of each kind of message (`event live`, `answer list`, `result`…): how many, and their milliseconds.
        var kinds: [String: Int] = [:]
        var kindMs: [String: Double] = [:]
        /// The views drawn, by their class: how many draws, and their milliseconds.
        var drawn: [String: Int] = [:]
        var drawnMs: [String: Double] = [:]
        var total: Double { apply + layout + draw }
    }

    /// What a moment's body does: its action and the round trips that follow, through these.
    @MainActor
    final class Measure {
        fileprivate unowned let bench: Bench
        fileprivate var run = Run()
        /// The work since the last layout and draw: the longest of these is the moment's longest stall.
        fileprivate var round = 0.0

        fileprivate init(bench: Bench) {
            self.bench = bench
        }

        /// Timed main-thread work: an action, a key, a press.
        func act(_ work: () -> Void) {
            let start = Bench.now()
            work()
            let spent = Bench.ms(since: start)
            run.apply += spent
            round += spent
            run.passes += 1
        }

        /// The engine takes what the app sent and answers; each message it sent is applied in its own pass, timed;
        /// then the window is laid out and drawn, timed. Repeated while the app has more to ask, up to `rounds`.
        func converse(rounds: Int = 12, ticks: Int = 1) {
            for index in 0..<rounds {
                bench.engine.exchange(ticks: index == 0 ? ticks : 1)
                let messages = bench.engine.takeArrived()
                if messages.isEmpty, !bench.engine.hasRequests { break }
                bench.warm(messages)
                deliver(messages)
                frame()
            }
        }

        /// Messages that have arrived, each in its own timed pass.
        func deliver(_ messages: [Incoming]) {
            for message in messages {
                let start = Bench.now()
                act { bench.session?.receive(message) }
                let kind = bench.engine.kind(of: message)
                run.kinds[kind, default: 0] += 1
                run.kindMs[kind, default: 0] += Bench.ms(since: start)
            }
        }

        /// Captured messages, each in its own timed pass.
        func deliver(_ captured: [Bench.Captured]) {
            deliver(captured.map(\.incoming))
        }

        /// The run loop's turn ends: layout and display, timed.
        func frame() {
            let start = Bench.now()
            bench.view.layoutSubtreeIfNeeded()
            let laid = Bench.ms(since: start)
            run.layout += laid
            let drawn = bench.drawDirty { name, ms in
                self.run.drawn[name, default: 0] += 1
                self.run.drawnMs[name, default: 0] += ms
            }
            run.draw += drawn
            run.longest = max(run.longest, round + laid + drawn)
            round = 0
        }
    }

    /// Measures a moment: `setUp` (untimed) then `body`, warm-up runs then measured runs.
    func moment(_ name: String, group: String, runs: Int = Bench.runs, setUp: () throws -> Void = {}, _ body: (Measure) throws -> Void) throws {
        var measured: [Run] = []
        for index in 0..<(Self.warmUps + runs) {
            try setUp()
            settle()
            let before = allViews(view)
            let measure = Measure(bench: self)
            try body(measure)
            measure.frame()
            let after = allViews(view)
            let beforeIds = Set(before.map(ObjectIdentifier.init))
            let afterIds = Set(after.map(ObjectIdentifier.init))
            measure.run.made = afterIds.subtracting(beforeIds).count
            measure.run.removed = beforeIds.subtracting(afterIds).count
            withExtendedLifetime(before) {}
            if index >= Self.warmUps { measured.append(measure.run) }
        }
        let result = Result(name: name, group: group, runs: measured)
        results.append(result)
        print("bench: " + result.line)
        if !result.kinds.isEmpty { print("bench:   by message: " + result.kindsLine) }
        if !result.drawn.isEmpty { print("bench:   by view drawn: " + result.drawnLine) }
    }

    // MARK: - Drawing

    /// Draws the own content of every view AppKit marked as needing display that shows now, over the part that
    /// shows, as a layer-backed window's refresh does; returns the milliseconds the drawing took. A view out of sight
    /// keeps its mark and is drawn when it shows.
    func drawDirty(each: (String, Double) -> Void = { _, _ in }) -> Double {
        var dirty: [NSView] = []
        collectDirty(view, into: &dirty)
        guard let context = canvas else { return 0 }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        var spent = 0.0
        for marked in dirty {
            guard !marked.isHiddenOrHasHiddenAncestor else { continue }
            let shown = marked.visibleRect
            guard shown.width >= 1, shown.height >= 1 else { continue }
            context.saveGraphicsState()
            // The view's own coordinates, as AppKit sets them up for its layer.
            let transform = NSAffineTransform()
            if marked.isFlipped {
                transform.translateX(by: -shown.minX, yBy: shown.maxY)
                transform.scaleX(by: 1, yBy: -1)
            } else {
                transform.translateX(by: -shown.minX, yBy: -shown.minY)
            }
            transform.concat()
            NSBezierPath(rect: shown).setClip()
            let start = Self.now()
            marked.draw(shown)
            let ms = Self.ms(since: start)
            spent += ms
            each(String(describing: type(of: marked)), ms)
            context.restoreGraphicsState()
            marked.needsDisplay = false
        }
        NSGraphicsContext.restoreGraphicsState()
        return spent
    }

    /// A bitmap as large as the window, which each view draws into in turn.
    private lazy var canvas: NSGraphicsContext? = {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2880, pixelsHigh: 1800, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        return NSGraphicsContext(bitmapImageRep: rep)
    }()

    private func collectDirty(_ view: NSView, into dirty: inout [NSView]) {
        if view.needsDisplay { dirty.append(view) }
        for subview in view.subviews { collectDirty(subview, into: &dirty) }
    }

    func allViews(_ root: NSView) -> [NSView] {
        var out: [NSView] = [root]
        var index = 0
        while index < out.count {
            out.append(contentsOf: out[index].subviews)
            index += 1
        }
        return out
    }

    // MARK: - Pictures

    /// The pictures the messages name, read into the app's picture store before they are applied, so the passes find
    /// them there: reading a file is off the main thread by design (Spec 10 §1) and isn't what is measured.
    func warm(_ messages: [Incoming]) {
        var paths: [String] = []
        for message in messages {
            switch message {
            case .event("thumbnails", let fields):
                if let file = fields["file"]?.stringValue { paths.append(file) }
            case .reply(_, .answer(let fields)):
                if let file = fields["file"]?.stringValue { paths.append(file) }
                for item in fields["thumbnails"]?.arrayValue ?? [] { if let file = item.objectValue?["file"]?.stringValue { paths.append(file) } }
                for item in fields["media"]?.arrayValue ?? [] { if let file = item.objectValue?["tile"]?.stringValue { paths.append(file) } }
            default:
                break
            }
        }
        read(paths)
    }

    /// Every picture the store names now.
    private func warmShownPictures() {
        var paths = store.thumbnails.values.flatMap(\.values)
        paths += store.media.compactMap(\.tile)
        read(paths)
    }

    private func read(_ paths: [String]) {
        let root = engine.sunday.machineRoot
        var waiting = 0
        for path in Set(paths) {
            let url = root.appendingPathComponent(path)
            // A file that isn't there never calls back (the store drops what it can't read).
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            if PictureStore.shared.picture(at: url, ready: { _ in waiting -= 1 }) == nil { waiting += 1 }
        }
        let deadline = Date(timeIntervalSinceNow: 5)
        while waiting > 0, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
        }
    }

    // MARK: - Time

    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
    static func ms(since start: UInt64) -> Double { Double(now() - start) / 1_000_000 }

    // MARK: - Results

    /// One moment's runs: each phase's median, 90th percentile and maximum.
    struct Result: Codable {
        var name: String
        var group: String
        var runs: [Run]

        static func stats(_ values: [Double]) -> (median: Double, p90: Double, max: Double) {
            guard !values.isEmpty else { return (0, 0, 0) }
            let sorted = values.sorted()
            func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int((q * Double(sorted.count - 1)).rounded()))] }
            return (at(0.5), at(0.9), sorted[sorted.count - 1])
        }

        var apply: (median: Double, p90: Double, max: Double) { Self.stats(runs.map(\.apply)) }
        var layout: (median: Double, p90: Double, max: Double) { Self.stats(runs.map(\.layout)) }
        var draw: (median: Double, p90: Double, max: Double) { Self.stats(runs.map(\.draw)) }
        var total: (median: Double, p90: Double, max: Double) { Self.stats(runs.map(\.total)) }
        var longest: (median: Double, p90: Double, max: Double) { Self.stats(runs.map(\.longest)) }
        var passes: Int { runs.map(\.passes).max() ?? 0 }
        var made: Int { Int(Self.stats(runs.map { Double($0.made) }).median) }
        var removed: Int { Int(Self.stats(runs.map { Double($0.removed) }).median) }

        /// Each kind of message's passes: the median count and the median milliseconds they took together, costliest first.
        var kinds: [(kind: String, count: Int, ms: Double)] {
            let names = Set(runs.flatMap { $0.kinds.keys })
            return names.map { name in
                (name, Int(Self.stats(runs.map { Double($0.kinds[name] ?? 0) }).median), Self.stats(runs.map { $0.kindMs[name] ?? 0 }).median)
            }.sorted { $0.ms > $1.ms }
        }

        var line: String {
            func f(_ value: Double) -> String { String(format: "%.2f", value) }
            return [group, name, f(total.median), f(total.p90), f(total.max), f(apply.median), f(layout.median), f(draw.median), f(longest.median),
                    String(passes), String(made), String(removed)].joined(separator: "\t")
        }

        var kindsLine: String {
            kinds.map { String(format: "%@ %d× %.2f ms", $0.kind, $0.count, $0.ms) }.joined(separator: "; ")
        }

        /// The views drawn by class: the median count and milliseconds, costliest first, the top eight.
        var drawn: [(kind: String, count: Int, ms: Double)] {
            let names = Set(runs.flatMap { $0.drawn.keys })
            var out: [(kind: String, count: Int, ms: Double)] = []
            for name in names {
                let counts: [Double] = runs.map { Double($0.drawn[name] ?? 0) }
                let times: [Double] = runs.map { $0.drawnMs[name] ?? 0 }
                out.append((name, Int(Self.stats(counts).median), Self.stats(times).median))
            }
            out.sort { $0.ms > $1.ms }
            return Array(out.prefix(8))
        }

        var drawnLine: String {
            drawn.map { String(format: "%@ %d× %.2f ms", $0.kind, $0.count, $0.ms) }.joined(separator: "; ")
        }

        var json: JSONValue {
            func phase(_ s: (median: Double, p90: Double, max: Double)) -> JSONValue {
                .object(["median": .number(s.median), "p90": .number(s.p90), "max": .number(s.max)])
            }
            return .object(["name": .string(name), "group": .string(group), "runs": .number(Double(runs.count)), "total": phase(total),
                            "apply": phase(apply), "layout": phase(layout), "draw": phase(draw), "longest": phase(longest),
                            "passes": .number(Double(passes)), "made": .number(Double(made)), "removed": .number(Double(removed)),
                            "kinds": .array(kinds.map { .object(["kind": .string($0.kind), "count": .number(Double($0.count)), "ms": .number($0.ms)]) }),
                            "drawn": .array(drawn.map { .object(["view": .string($0.kind), "count": .number(Double($0.count)), "ms": .number($0.ms)]) })])
        }
    }

    static let header = ["group", "moment", "total ms (median)", "p90", "max", "apply", "layout", "draw", "longest stall", "passes", "views made",
                         "views removed"].joined(separator: "\t")

    /// The table, to the log, and to `O_BENCH_OUT` as JSON when it is set, appended to what earlier suites wrote.
    func report(suite: String) {
        print("bench: " + Self.header)
        for result in results {
            print("bench: " + result.line)
            if !result.kinds.isEmpty { print("bench:   by message: " + result.kindsLine) }
            if !result.drawn.isEmpty { print("bench:   by view drawn: " + result.drawnLine) }
        }
        guard Self.isFull, let path = ProcessInfo.processInfo.environment["O_BENCH_OUT"], !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        var all = (try? JSONValue.parse(Data(contentsOf: url)).objectValue) ?? [:]
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        all["build"] = .string(build)
        all[suite] = .array(results.map(\.json))
        try? Data((JSONCanonical.string(.object(all)) + "\n").utf8).write(to: url)
    }
}

extension Bench.Run: Codable {}
