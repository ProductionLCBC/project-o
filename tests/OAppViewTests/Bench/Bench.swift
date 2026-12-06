import AppKit
import Foundation
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Area 20 — the UI benchmark's harness: the window at 1440 by 900 points,
/// over the long Sunday and the engine behind it (`BenchEngine`), with a
/// clock the benchmark moves (`StepClock`) and a Mach channel whose meters
/// move (`BenchMach`). The window is ordered in, so AppKit displays it as it
/// does in the app, but fully transparent and letting every click through:
/// AppKit puts a window ordered in on a screen, and nothing may show there.
///
/// A moment is measured as the main thread's work, split three ways:
///
/// - **apply**: the action, then each message the engine sends back, one
///   pass each, as the socket's reader hands them over: the store, the
///   models and the regions' refreshes;
/// - **layout**: `layoutSubtreeIfNeeded` after each round trip, as the run
///   loop lays the window out once its passes are done;
/// - **draw**: AppKit's own display pass, `displayIfNeeded` and Core
///   Animation's commit (`CATransaction.flush`), where the views marked as
///   needing display draw into their layers and the layers made and removed
///   are committed. The views marked are counted by class beforehand.
///
/// The engine's own work and the files and pictures read off the main
/// thread are outside the timing. The views made and removed are counted by
/// walking the window's views outside the timing too.
///
/// With `O_BENCH=1` each moment runs on the long Sunday, `O_BENCH_WARMUPS`
/// times to warm up (2 by default), then `O_BENCH_RUNS` times (10 by
/// default), and the table goes to the
/// log and, as JSON, to the file `O_BENCH_OUT` names. Without it each moment
/// runs once, on a small Sunday of the same shape (`LongSunday.small`), as a
/// smoke test that the moment still works; no time is asserted.
/// `O_BENCH_ONLY` runs only the moments whose name contains it, to profile one.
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
    static var only: String? { ProcessInfo.processInfo.environment["O_BENCH_ONLY"].flatMap { $0.isEmpty ? nil : $0 } }

    /// The window over a Sunday with lists of `counts` cues: the long one under `O_BENCH=1`, else the small one.
    init(counts: [Int]? = nil) throws {
        // Each line reaches the log as it is printed, so a run that is stopped keeps what it measured.
        setvbuf(stdout, nil, _IOLBF, 0)
        // The running app draws its plain panels through their layers (Area 22), so the benchmark does too.
        Surface.layersDraw = true
        model = ShowModel(store: store, clock: clock)
        mach = MachLink(source: machSource, clock: clock, offMain: { work, done in MainActor.assumeIsolated { done(work()) } })
        window = MainWindowController(model: model, mach: mach, clock: clock)
        model.confirm = { _, reply in reply(true) }
        engine = try BenchEngine(store: store, clock: clock, counts: counts ?? (Self.isFull ? LongSunday.long : LongSunday.small))
        view.machineRoot = engine.sunday.machineRoot
        view.chooseFiles = { _, answer in answer([]) }
        view.reveal = { _ in }
        view.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        try engine.connect(model: model, mach: mach)
        // Ordered in so AppKit displays it, invisible and deaf to the pointer wherever AppKit puts it, never key.
        let shown = window.window
        shown.alphaValue = 0
        shown.ignoresMouseEvents = true
        shown.collectionBehavior = [.transient, .ignoresCycle]
        shown.orderFront(nil)
        view.refreshAll()
        settle()
    }

    func stop() {
        window.window.orderOut(nil)
        engine.stop()
        Surface.layersDraw = false
    }

    // MARK: - Setting a moment up (untimed)

    /// The conversation run until it is quiet, every picture read, the window laid out and drawn: where every run starts.
    func settle() {
        for _ in 0..<30 {
            let quiet: Bool = autoreleasepool {
                engine.exchange()
                let messages = engine.takeArrived()
                warm(messages)
                // One burst, in a pool of its own, as the app applies what arrives together.
                autoreleasepool { store.batch { for message in messages { session?.receive(message) } } }
                return messages.isEmpty && !engine.hasRequests
            }
            if quiet { break }
        }
        autoreleasepool {
            view.layoutSubtreeIfNeeded()
            warmShownPictures()
            view.layoutSubtreeIfNeeded()
            display()
        }
    }

    /// AppKit's display pass and Core Animation's commit.
    func display() {
        window.window.displayIfNeeded()
        CATransaction.flush()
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
        /// The views marked as needing display before each display pass, by their class.
        var drawn: [String: Int] = [:]
        /// Each step of a drag on its own: its action, layout and display together (Area 22).
        var steps: [Double] = []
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

        /// Timed main-thread work: an action, a key, a press. In an autorelease pool of its own, as the run loop
        /// gives each event one: what the pass let go of is freed at its end, and the freeing counts in its time.
        func act(_ work: () -> Void) {
            let start = Bench.now()
            autoreleasepool { work() }
            let spent = Bench.ms(since: start)
            run.apply += spent
            round += spent
            run.passes += 1
        }

        /// The engine takes what the app sent and answers; each message it sent is applied in its own pass, timed;
        /// then the window is laid out and drawn, timed. Repeated while the app has more to ask, up to `rounds`.
        func converse(rounds: Int = 12, ticks: Int = 1) {
            for index in 0..<rounds {
                let messages: [Incoming] = autoreleasepool {
                    bench.engine.exchange(ticks: index == 0 ? ticks : 1)
                    let arrived = bench.engine.takeArrived()
                    bench.warm(arrived)
                    return arrived
                }
                if messages.isEmpty, !bench.engine.hasRequests { break }
                deliver(messages)
                frame()
            }
        }

        /// Messages that arrived together, applied in one timed pass, as the app applies a burst (Adam's order of
        /// 2026-12-05). Each message's own time is kept by its kind, and the burst's end, where the regions refresh,
        /// as `burst end`.
        func deliver(_ messages: [Incoming]) {
            guard !messages.isEmpty else { return }
            let start = Bench.now()
            var applied = 0.0
            act {
                bench.store.batch {
                    for message in messages {
                        let one = Bench.now()
                        bench.session?.receive(message)
                        let spent = Bench.ms(since: one)
                        applied += spent
                        let kind = bench.engine.kind(of: message)
                        run.kinds[kind, default: 0] += 1
                        run.kindMs[kind, default: 0] += spent
                    }
                }
            }
            run.kinds["burst end", default: 0] += 1
            run.kindMs["burst end", default: 0] += Bench.ms(since: start) - applied
        }

        /// Captured messages, as one burst.
        func deliver(_ captured: [Bench.Captured]) {
            deliver(captured.map(\.incoming))
        }

        /// The run loop's turn ends: layout and display, timed.
        func frame() {
            let start = Bench.now()
            autoreleasepool { bench.view.layoutSubtreeIfNeeded() }
            let laid = Bench.ms(since: start)
            run.layout += laid
            // What AppKit will draw, counted by class outside the timing; the time is the display pass's.
            autoreleasepool {
                for marked in bench.marked() { run.drawn[marked, default: 0] += 1 }
            }
            let shown = Bench.now()
            autoreleasepool { bench.display() }
            let drawn = Bench.ms(since: shown)
            run.draw += drawn
            run.longest = max(run.longest, round + laid + drawn)
            round = 0
        }

        /// One step of a drag: its action, then the run loop's turn, timed as `act` and `frame` time them, so the
        /// moment's totals are what they were; the three together are also kept as the step's own time. Area 22:
        /// Area 20's 16 ms target for "one drag/zoom/divider step" is read on each step, not on a moment's total
        /// divided by its steps, which counts the end of the drag too.
        func step(_ work: () -> Void) {
            let before = run.total
            act(work)
            frame()
            run.steps.append(run.total - before)
        }
    }

    /// Measures a moment: `setUp` (untimed) then `body`, warm-up runs then measured runs.
    func moment(_ name: String, group: String, runs: Int = Bench.runs, setUp: () throws -> Void = {}, _ body: (Measure) throws -> Void) throws {
        if let only = Self.only, !name.contains(only) { return }
        var measured: [Run] = []
        for index in 0..<(Self.warmUps + runs) {
            try autoreleasepool {
                try setUp()
                settle()
                // Each view there now is tagged, holding no reference to it, so the views the moment lets go of are
                // freed inside its passes, as in the app, and still counted.
                let before = tagAll()
                let measure = Measure(bench: self)
                try body(measure)
                measure.frame()
                let (kept, untagged) = countTags()
                measure.run.made = untagged
                measure.run.removed = before - kept
                if index >= Self.warmUps { measured.append(measure.run) }
            }
        }
        var result = Result(name: name, group: group, runs: measured)
        result.footprintMB = Self.footprintMB()
        results.append(result)
        print("bench: " + result.line + String(format: "\tfootprint %.0f MB", result.footprintMB))
        if let steps = result.stepsLine { print("bench:   steps: " + steps) }
        // O_BENCH_STEPS=1 prints each run's steps in order, so a slow step can be found by its place in the drag.
        if ProcessInfo.processInfo.environment["O_BENCH_STEPS"] != nil {
            for run in measured where !run.steps.isEmpty {
                print("bench:   each step: " + run.steps.map { String(format: "%.1f", $0) }.joined(separator: " "))
            }
        }
        if !result.kinds.isEmpty { print("bench:   by message: " + result.kindsLine) }
        if !result.drawn.isEmpty { print("bench:   marked for redraw: " + result.drawnLine) }
    }

    // MARK: - Drawing

    /// The class of each view marked as needing display that shows now: what the display pass will draw.
    func marked() -> [String] {
        var out: [String] = []
        collectMarked(view, into: &out)
        return out
    }

    private func collectMarked(_ view: NSView, into out: inout [String]) {
        guard !view.isHidden else { return }
        if view.needsDisplay, view.visibleRect.width >= 1, view.visibleRect.height >= 1 { out.append(String(describing: type(of: view))) }
        for subview in view.subviews { collectMarked(subview, into: &out) }
    }

    // MARK: - Counting views

    private static var tagKey: UInt8 = 0
    private var runTag = 0

    /// Tags every view in the window with this run's number; returns how many there are.
    private func tagAll() -> Int {
        runTag += 1
        let tag = NSNumber(value: runTag)
        var count = 0
        withUnsafePointer(to: &Self.tagKey) { key in
            for view in allViews(view) {
                objc_setAssociatedObject(view, key, tag, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                count += 1
            }
        }
        return count
    }

    /// How many of the window's views carry this run's tag, and how many don't (made since).
    private func countTags() -> (tagged: Int, untagged: Int) {
        var tagged = 0
        var untagged = 0
        withUnsafePointer(to: &Self.tagKey) { key in
            for view in allViews(view) {
                if (objc_getAssociatedObject(view, key) as? NSNumber)?.intValue == runTag { tagged += 1 } else { untagged += 1 }
            }
        }
        return (tagged, untagged)
    }

    /// The process's memory footprint, as Activity Monitor counts it, in megabytes.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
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
        /// The process's footprint once the moment's runs are done: a view or a model that is never freed shows here.
        var footprintMB = 0.0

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

        /// Every step of every measured run, pooled: how many a run takes, the median step, the 90th percentile and
        /// the worst; nil for a moment that isn't a drag.
        var steps: (count: Int, median: Double, p90: Double, max: Double)? {
            let all = runs.flatMap(\.steps)
            guard !all.isEmpty else { return nil }
            let stats = Self.stats(all)
            return (all.count / max(1, runs.count), stats.median, stats.p90, stats.max)
        }

        var stepsLine: String? {
            steps.map { String(format: "%d a run, median %.2f ms, p90 %.2f ms, worst %.2f ms", $0.count, $0.median, $0.p90, $0.max) }
        }

        var kindsLine: String {
            kinds.map { String(format: "%@ %d× %.2f ms", $0.kind, $0.count, $0.ms) }.joined(separator: "; ")
        }

        /// The views marked for redraw by class: the median count, the most first, the top eight, and the total.
        var drawn: [(kind: String, count: Int)] {
            let names = Set(runs.flatMap { $0.drawn.keys })
            var out: [(kind: String, count: Int)] = []
            for name in names {
                let counts: [Double] = runs.map { Double($0.drawn[name] ?? 0) }
                out.append((name, Int(Self.stats(counts).median)))
            }
            out.sort { $0.count > $1.count }
            return out
        }

        var markedTotal: Int { Int(Self.stats(runs.map { Double($0.drawn.values.reduce(0, +)) }).median) }

        var drawnLine: String {
            "\(markedTotal) in all: " + drawn.prefix(8).map { "\($0.kind) \($0.count)" }.joined(separator: "; ")
        }

        var json: JSONValue {
            func phase(_ s: (median: Double, p90: Double, max: Double)) -> JSONValue {
                .object(["median": .number(s.median), "p90": .number(s.p90), "max": .number(s.max)])
            }
            var fields: [String: JSONValue] = ["name": .string(name), "group": .string(group), "runs": .number(Double(runs.count)), "total": phase(total),
                            "apply": phase(apply), "layout": phase(layout), "draw": phase(draw), "longest": phase(longest),
                            "passes": .number(Double(passes)), "made": .number(Double(made)), "removed": .number(Double(removed)),
                            "kinds": .array(kinds.map { .object(["kind": .string($0.kind), "count": .number(Double($0.count)), "ms": .number($0.ms)]) }),
                            "marked": .number(Double(markedTotal)), "footprintMB": .number(footprintMB.rounded()),
                            "markedByView": .array(drawn.map { .object(["view": .string($0.kind), "count": .number(Double($0.count))]) })]
            if let steps {
                fields["steps"] = .object(["count": .number(Double(steps.count)), "median": .number(steps.median), "p90": .number(steps.p90),
                                           "max": .number(steps.max)])
            }
            return .object(fields)
        }
    }

    static let header = ["group", "moment", "total ms (median)", "p90", "max", "apply", "layout", "draw", "longest stall", "passes", "views made",
                         "views removed"].joined(separator: "\t")

    /// The table, to the log, and to `O_BENCH_OUT` as JSON when it is set, appended to what earlier suites wrote.
    func report(suite: String) {
        print("bench: " + Self.header)
        for result in results {
            print("bench: " + result.line)
            if let steps = result.stepsLine { print("bench:   steps: " + steps) }
            if !result.kinds.isEmpty { print("bench:   by message: " + result.kindsLine) }
            if !result.drawn.isEmpty { print("bench:   marked for redraw: " + result.drawnLine) }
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
