import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// Area 28 — the command log under a fader's burst (Spec 10 §9 as corrected 2026-12-08, "A fader's burst ... folds
/// into one line"): an OSC fader sending `channel 1 gain` thirty times a second, one send every two of the engine's
/// ticks, what each round brings back applied as one burst and the window laid out and drawn after it, as the run loop
/// does. With the bar off (no log shown, the store still keeping its lines), with the log open over the bar, and
/// collapsed; and the idle second with the log open. Read against Area 20's targets: a `channels` event 4 ms, the idle
/// second 2% (its total over 1000 ms).
@MainActor
final class CommandLogBenchTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try ViewStrings.install() }
    }

    func test_aFadersBurst() throws {
        let bench = try Bench()
        defer {
            bench.report(suite: "log")
            bench.stop()
        }
        try bench.goLive()

        try bench.moment("fader: a second of channel 1 gain at 30 a second, the bar off", group: "log", setUp: { bench.commandBar(false) }) { m in
            bench.fader(m)
        }
        try bench.moment("fader: a second of channel 1 gain at 30 a second, the log open", group: "log", setUp: {
            bench.commandBar(true)
            bench.model.setCommandLogOpen(true)
        }) { m in
            bench.fader(m)
        }
        try bench.moment("fader: a second of channel 1 gain at 30 a second, the log collapsed", group: "log", setUp: {
            bench.commandBar(true)
            bench.model.setCommandLogOpen(false)
        }) { m in
            bench.fader(m)
        }
        // "The idle second while a clip with sound plays: four ticks, one `channels` event, one `metrics` event and 60
        // display steps", with the log open over the bar.
        try bench.moment("the idle second, the log open", group: "log", setUp: {
            bench.commandBar(true)
            bench.model.setCommandLogOpen(true)
            bench.captureSecond()
        }) { m in
            let events = bench.captured.filter { $0.topic == "channels" || $0.topic == "metrics" }
            for step in 0..<60 {
                m.act { bench.view.drawPictures() }
                if step % 15 == 0 { m.act { bench.view.tick() } }
                if step == 30 { m.deliver(events) }
                m.frame()
            }
        }
        bench.commandBar(false)
    }
}

extension Bench {
    /// The machine's `commandBar` setting, edited as Settings ▸ General does, and the conversation run until quiet.
    func commandBar(_ on: Bool) {
        guard (store.catalog?.settings?.commandBar ?? false) != on else { return }
        engine.headless.send("edit machine commandBar \(on)", source: .ui)
        settle()
    }

    /// A second of an OSC fader: `channel 1 gain` sent, the engine run two ticks, and what came back applied as one
    /// burst then laid out and drawn; thirty times, a thirtieth of a second apart on the wall clock as a fader's sends
    /// are, the wait untimed. Back to back, each burst's redraw would wait on the window server for the layer the last
    /// one drew (Core Animation's backing store), a wait a real fader's spacing never meets.
    func fader(_ m: Measure, rounds: Int = 30) {
        for round in 0..<rounds {
            let started = Bench.now()
            defer {
                let left = 1.0 / 30 - Bench.ms(since: started) / 1000
                if left > 0 { Thread.sleep(forTimeInterval: left) }
            }
            engine.headless.send("channel 1 gain \(-30 + round % 24)", source: .osc)
            let messages: [Incoming] = autoreleasepool {
                engine.exchange(ticks: 1)
                let arrived = engine.takeArrived()
                warm(arrived)
                return arrived
            }
            m.deliver(messages)
            m.frame()
        }
    }
}
