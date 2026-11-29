import Foundation
import XCTest
import OCore
@testable import OEngine

/// Spec 4 §2 — "the master clock is adopted again at the same rate" when the
/// DeckLink sink that gives it is made again by an edit (Spec 5 §2 as
/// corrected 2026-11-28): the stand-in passes on the ticks of the clock it
/// follows, and moves to the new one without the scheduler starting again.
final class AdoptableClockTests: XCTestCase {
    private final class HandClock: MasterClock, @unchecked Sendable {
        let name: String
        private let lock = NSLock()
        private var handler: (@Sendable (TickTime) -> Void)?
        private(set) var startedAt: FrameRate?
        private(set) var stops = 0
        init(_ name: String) { self.name = name }
        func now() -> MonotonicTime { .zero }
        func start(rate: FrameRate, handler: @escaping @Sendable (TickTime) -> Void) {
            lock.withLock { self.handler = handler; startedAt = rate }
        }
        func stop() { lock.withLock { handler = nil; stops += 1 } }
        func fire(_ tick: Int64) { lock.withLock { handler }?(TickTime(tick: tick, reference: .zero, wake: .zero)) }
    }

    private final class Ticks: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Int64] = []
        func add(_ tick: Int64) { lock.withLock { list.append(tick) } }
        var all: [Int64] { lock.withLock { list } }
    }

    func test_theTicksComeFromTheAdoptedClockAtTheSameRate() {
        let card = HandClock("decklink:a")
        let remade = HandClock("decklink:a (remade)")
        let output = UUID()
        let master = AdoptableClock(card, output: output)
        let ticks = Ticks()
        master.start(rate: FrameRate(num: 60000, den: 1001)) { ticks.add($0.tick) }
        card.fire(1)
        XCTAssertEqual(master.name, "decklink:a")

        master.adopt(remade)
        XCTAssertEqual(card.stops, 1, "the old card clock stops")
        XCTAssertEqual(remade.startedAt, FrameRate(num: 60000, den: 1001), "at the same rate")
        card.fire(2)
        remade.fire(3)
        XCTAssertEqual(ticks.all, [1, 3])
        XCTAssertTrue(master.current === remade)
        XCTAssertEqual(master.output, output)
    }

    func test_aClockAdoptedBeforeTheStartStartsWithIt() {
        let card = HandClock("a")
        let remade = HandClock("b")
        let master = AdoptableClock(card)
        master.adopt(remade)
        XCTAssertNil(remade.startedAt, "nothing ticks before the scheduler starts")
        master.start(rate: FrameRate(num: 60)) { _ in }
        XCTAssertEqual(remade.startedAt, FrameRate(num: 60))
        XCTAssertNil(card.startedAt)
    }
}
