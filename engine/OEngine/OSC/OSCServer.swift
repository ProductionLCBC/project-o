// OEngine — Spec 2 §6, OSC on a socket; Spec 4 §3, "OSC and API I/O" on the
// control side.

import Foundation
import Darwin
import OCore
import Synchronization

/// An OSC peer: host and port.
public struct OSCPeer: Hashable, Sendable {
    public var host: String
    public var port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

public enum OSCServerError: Error, Equatable {
    case socket(String)
    case bind(UInt16, String)
}

/// Spec 2 §6 — the OSC server: commands in over UDP on the machine's
/// `oscInPort` (Spec 1 §3), decoded with the codec and the mapping of OCore,
/// landing as groups on the next tick (Spec 2 §8); `/o/register`,
/// `/o/subscribe`, `/o/unsubscribe` and `/o/query`; errors back to the sender
/// as `/o/error`; feedback "to every configured OSC target (machine
/// settings) and to any client that registers ..., which lasts 60 seconds and
/// is renewed by repeating it."
public final class OSCServer: @unchecked Sendable {
    public private(set) var requestedPort: UInt16
    /// Spec 2 §6 — "every configured OSC target (machine settings)", which an
    /// edit changes at once (Spec 10 §11, Area 17). Under `lock`.
    public var targets: [OSCPeer] {
        lock.lock()
        defer { lock.unlock() }
        return peerTargets
    }
    private var peerTargets: [OSCPeer]
    private let enqueue: @Sendable (CommandGroup) -> Void
    /// Spec 2 §2 — the ids an abbreviated hash expands against; Spec 8 §9 —
    /// "the id set the OSC parser uses to expand abbreviated hashes" follows
    /// the indexes after every build that changed them. Under `lock`.
    private var parseOptions: ParseOptions
    /// The library revision the media ids were last taken at; the control side's own.
    private var mediaRevision = 0
    private let log: EngineLog
    private let now: @Sendable () -> MonotonicTime
    private var socket: Int32 = -1
    private var thread: Thread?
    private let running = Atomic<Bool>(false)
    private let lock = NSLock()
    private var registrations: [OSCPeer: MonotonicTime] = [:]
    /// Spec 2 §6 — "High-rate feedback is opt-in per address ...
    /// subscriptions expire with the client's registration": by the client's
    /// host, since a client registers the port it listens on and may send from
    /// another; they go to that host's peers and end once the host has neither
    /// a live registration nor a configured target.
    private var subscriptions: [String: Set<String>] = [:]
    /// Spec 2 §6 — "Errors go back to the sender": who sent each group still
    /// waiting for its build, and the address to name, with the order it came
    /// in so the oldest go first past `pendingLimit`.
    private var pending: [GroupID: (peer: OSCPeer, address: String, serial: Int)] = [:]
    private var pendingSerial = 0
    static let pendingLimit = 256
    public private(set) var boundPort: UInt16 = 0
    private let receivedCount = Atomic<Int64>(0)
    private let rejectedCount = Atomic<Int64>(0)
    private let sentCount = Atomic<Int64>(0)
    /// Spec 2 §6 — "Any client may ask for a current value with /o/query".
    public var queryHandler: (@Sendable (String) -> OSCMessage?)?
    /// Spec 2 §8 and §9 as corrected 2026-12-08 (Area 28) — a message that
    /// didn't parse goes on the `commands` topic as its address and
    /// arguments; the process hands it to the control loop
    /// (`ControlLoop.refuse`). A bundle refused whole is refused for each of
    /// its messages, each parsed one as its command.
    public var refused: (@Sendable (_ command: Command?, _ text: String, _ rejection: Rejection) -> Void)?
    /// Spec 10 §2 — the sends the system refused, waiting to go again: the newest message per address, by peer. Under `lock`.
    private var refusedSends: [OSCPeer: [String: OSCMessage]] = [:]
    private var retryTimer: DispatchSourceTimer?
    /// For the tests: stands in for the socket's `sendto`, answering 0 or the error.
    var transmit: (@Sendable (Data, OSCPeer) -> Int32)?

    public init(port: UInt16, targets: [OSCTarget], mediaIDs: Set<String>, log: EngineLog,
                now: @escaping @Sendable () -> MonotonicTime = { MonotonicClock.now() },
                enqueue: @escaping @Sendable (CommandGroup) -> Void) {
        requestedPort = port
        peerTargets = targets.map { OSCPeer(host: $0.host, port: UInt16(clamping: $0.port)) }
        self.enqueue = enqueue
        parseOptions = ParseOptions(mediaIDs: mediaIDs)
        self.log = log
        self.now = now
    }

    /// The parse options as the last build left them.
    var currentParseOptions: ParseOptions {
        lock.lock()
        defer { lock.unlock() }
        return parseOptions
    }

    /// Spec 8 §9 — the ids the indexes name now: entries and `replaced` keys.
    public func updateMediaIDs(_ ids: Set<String>) {
        lock.lock()
        parseOptions.mediaIDs = ids
        lock.unlock()
    }

    public var received: Int64 { receivedCount.load(ordering: .relaxed) }
    public var rejected: Int64 { rejectedCount.load(ordering: .relaxed) }
    public var sent: Int64 { sentCount.load(ordering: .relaxed) }

    // MARK: - Lifecycle

    public func start() throws {
        guard !running.exchange(true, ordering: .acquiringAndReleasing) else { return }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            running.store(false, ordering: .releasing)
            throw OSCServerError.socket(String(cString: strerror(errno)))
        }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = requestedPort.bigEndian
        address.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            let reason = String(cString: strerror(errno))
            close(fd)
            running.store(false, ordering: .releasing)
            throw OSCServerError.bind(requestedPort, reason)
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        boundPort = UInt16(bigEndian: actual.sin_port)
        socket = fd
        let thread = Thread { [self] in receiveLoop() }
        thread.name = "o.engine.osc"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
        // Spec 10 §2 — "retries a refused ... send every few seconds".
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + Self.retrySeconds, repeating: Self.retrySeconds)
        timer.setEventHandler { [weak self] in self?.retryRefused() }
        timer.resume()
        retryTimer = timer
        log.info("OSC listening on port \(boundPort)")
    }

    public func stop() {
        guard running.exchange(false, ordering: .acquiringAndReleasing) else { return }
        retryTimer?.cancel()
        retryTimer = nil
        if socket >= 0 {
            shutdown(socket, SHUT_RDWR)
            close(socket)
        }
        socket = -1
        thread = nil
    }

    /// Spec 10 §11 — the Network page's "OSC in port and out targets", each
    /// "an edit ... sent when the control commits, and applies at once": the
    /// feedback goes to the new targets from the next build, and a new in-port
    /// is bound in place of the old one, its registrations kept. Off the
    /// control and render threads.
    public func rebind(port: UInt16, targets: [OSCTarget]) throws {
        lock.lock()
        peerTargets = targets.map { OSCPeer(host: $0.host, port: UInt16(clamping: $0.port)) }
        lock.unlock()
        guard port != requestedPort else { return }
        let wasRunning = running.load(ordering: .acquiring)
        stop()
        requestedPort = port
        if wasRunning { try start() }
    }

    // MARK: - Receiving

    private func receiveLoop() {
        let capacity = 65_536
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        while running.load(ordering: .relaxed) {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(socket, buffer, capacity, 0, $0, &length) }
            }
            guard count > 0 else {
                if !running.load(ordering: .relaxed) { break }
                continue
            }
            autoreleasepool {
                let data = Data(bytes: buffer, count: count)
                let peer = OSCPeer(host: String(cString: inet_ntoa(from.sin_addr)), port: UInt16(bigEndian: from.sin_port))
                handle(data, from: peer)
            }
        }
    }

    /// One datagram: a message or a bundle, from a peer.
    func handle(_ data: Data, from peer: OSCPeer) {
        receivedCount.add(1, ordering: .relaxed)
        switch OSCPacket.decode(data) {
        case .failure(let error):
            rejectedCount.add(1, ordering: .relaxed)
            send(OSCFeedback.error(address: "", reason: "malformed packet: \(error)"), to: peer)
        case .success(.message(let message)):
            if let request = OSCClientRequest(message) {
                handle(request, from: peer)
                return
            }
            switch OSCMapping.command(from: message, options: currentParseOptions) {
            case .success(let command):
                let group = CommandGroup(id: GroupID.random(), source: CommandSource(kind: .osc), commands: [command],
                                         client: Self.client(peer))
                remember(group.id, peer: peer, address: message.address)
                enqueue(group)
            case .failure(let rejection):
                rejectedCount.add(1, ordering: .relaxed)
                refused?(nil, CommandRefusal.text(of: message), rejection)
                send(OSCFeedback.error(address: message.address, reason: rejection.message), to: peer)
            }
        case .success(.bundle(let bundle)):
            // Spec 2 §6 — "Bundles run as one group, in order, and either all validate or none run."
            switch OSCMapping.commands(from: bundle, options: currentParseOptions) {
            case .success(let commands):
                // A bundle with nothing in it runs nothing.
                guard !commands.isEmpty else { return }
                let group = CommandGroup(id: GroupID.random(), source: CommandSource(kind: .osc), commands: commands,
                                         client: Self.client(peer))
                remember(group.id, peer: peer, address: "#bundle")
                enqueue(group)
            case .failure(let rejection):
                rejectedCount.add(1, ordering: .relaxed)
                if let refused {
                    let options = currentParseOptions
                    for message in Self.messages(in: bundle) {
                        switch OSCMapping.command(from: message, options: options) {
                        case .success(let command): refused(command, CommandText.print(command) ?? command.cmd, rejection)
                        case .failure: refused(nil, CommandRefusal.text(of: message), rejection)
                        }
                    }
                }
                send(OSCFeedback.error(address: "#bundle", reason: rejection.message), to: peer)
            }
        }
    }

    private func handle(_ request: OSCClientRequest, from peer: OSCPeer) {
        switch request {
        case .register(let host, let port):
            let client = OSCPeer(host: host.isEmpty ? peer.host : host, port: UInt16(clamping: port))
            lock.lock()
            pruneLocked(now: now())
            registrations[client] = now().advanced(by: Int64(OSCClientRequest.registrationSeconds) * 1_000_000_000)
            lock.unlock()
        case .subscribe(let address):
            lock.lock()
            pruneLocked(now: now())
            subscriptions[peer.host, default: []].insert(address)
            lock.unlock()
        case .unsubscribe(let address):
            lock.lock()
            subscriptions[peer.host]?.remove(address)
            if subscriptions[peer.host]?.isEmpty == true { subscriptions[peer.host] = nil }
            lock.unlock()
        case .query(let address):
            if let reply = queryHandler?(address) {
                send(reply, to: peer)
            } else {
                send(OSCFeedback.error(address: address, reason: "nothing to query at that address"), to: peer)
            }
        }
    }

    /// A bundle's messages in order, its inner bundles' among them.
    static func messages(in bundle: OSCBundle) -> [OSCMessage] {
        bundle.elements.flatMap { packet -> [OSCMessage] in
            switch packet {
            case .message(let message): return [message]
            case .bundle(let inner): return messages(in: inner)
            }
        }
    }

    /// Spec 5 §5 — typing folds "from the same client": over OSC, the sender.
    static func client(_ peer: OSCPeer) -> String {
        "osc \(peer.host):\(peer.port)"
    }

    /// Recorded before the group is queued, so the build that runs it always
    /// finds its sender.
    private func remember(_ id: GroupID, peer: OSCPeer, address: String) {
        lock.lock()
        defer { lock.unlock() }
        pendingSerial += 1
        pending[id] = (peer, address, pendingSerial)
        if pending.count > Self.pendingLimit, let oldest = pending.min(by: { $0.value.serial < $1.value.serial })?.key {
            pending.removeValue(forKey: oldest)
        }
    }

    // MARK: - After a build

    /// Spec 2 §6 — what OSC does once a build has run the queued groups:
    /// feedback for the state they changed ("Feedback addresses mirror state,
    /// not commands"), and "Errors go back to the sender as `/o/error`
    /// `s:address` `s:reason`" for each group from this server the engine
    /// rejected (Spec 2 §8), naming the message's address, or `#bundle` for a
    /// bundle. Runs on the control side, after every build.
    public func afterBuild(_ control: ControlLoop, library: Library, machine: Machine) {
        // Spec 8 §9 — every index change raises the revision (Spec 5 §2), so the ids follow it.
        if control.revision != mediaRevision {
            mediaRevision = control.revision
            updateMediaIDs(MediaResolver.knownIds(library: library.mediaIndex, machine: machine.mediaLocal))
        }
        let executed = control.lastExecuted
        var messages: [OSCMessage] = []
        // Spec 3 §8 — a restored state's effects first: what the build's commands did came after it.
        if !control.lastReplaced.isEmpty {
            messages = OSCFeedbackDeriver.messages(forEffects: control.lastReplaced, state: control.model.state, library: library, machine: machine)
        }
        if !executed.isEmpty {
            messages += OSCFeedbackDeriver.messages(for: executed, state: control.model.state, library: library, machine: machine)
        }
        // Spec 7 §6 — the live position and the countdown, from the live reading.
        messages += control.lastLiveFeedback?.messages ?? []
        // Spec 6 §8 — the timers, to every target; Spec 2 §6 — the remaining time, to its subscribers.
        messages += control.lastTimerFeedback.map(\.message)
        messages += control.lastRemaining
        feedback(messages)
        let rejected = control.lastRejected
        guard !(executed.isEmpty && rejected.isEmpty) else { return }
        var replies: [(peer: OSCPeer, message: OSCMessage)] = []
        lock.lock()
        if !pending.isEmpty {
            for entry in executed { pending.removeValue(forKey: entry.group) }
            for group in rejected {
                guard let sender = pending.removeValue(forKey: group.id) else { continue }
                replies.append((sender.peer, OSCFeedback.error(address: sender.address, reason: group.rejection.message)))
            }
        }
        lock.unlock()
        for reply in replies {
            rejectedCount.add(1, ordering: .relaxed)
            send(reply.message, to: reply.peer)
        }
    }

    // MARK: - Sending

    /// Spec 2 §6 — feedback to every target and every live registration.
    public func feedback(_ messages: [OSCMessage]) {
        guard !messages.isEmpty else { return }
        lock.lock()
        pruneLocked(now: now())
        let peers = Set(peerTargets).union(registrations.keys)
        let subscribed = subscriptions
        lock.unlock()
        for message in messages {
            // Spec 2 §6 — "High-rate feedback is opt-in per address".
            let highRate = message.address.hasSuffix("/remaining")
            for peer in peers where !highRate || subscribed[peer.host]?.contains(message.address) == true {
                send(message, to: peer)
            }
        }
    }

    /// Spec 2 §6 — registrations last 60 seconds; "subscriptions expire with
    /// the client's registration". Called with the lock held.
    private func pruneLocked(now current: MonotonicTime) {
        registrations = registrations.filter { $0.value > current }
        let hosts = Set(peerTargets.map(\.host)).union(registrations.keys.map(\.host))
        subscriptions = subscriptions.filter { hosts.contains($0.key) }
    }

    /// The hosts with a subscription, for the tests.
    public var subscriptionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(now: now())
        return subscriptions.count
    }

    /// Spec 10 §2 — "macOS asks on behalf of the app that started the engine,
    /// may refuse Bonjour and OSC sends until someone answers, and may ask
    /// again after an update (ADR 0007), so the engine retries a refused
    /// registration or send every few seconds". A send the system refuses
    /// keeps its message, the newest per address for that peer (Area 19
    /// reading: feedback mirrors state, so only the latest value of an
    /// address is worth sending late), and `retryRefused` sends it again.
    public func send(_ message: OSCMessage, to peer: OSCPeer) {
        let code = transmitNow(message, to: peer)
        lock.lock()
        var firstRefusal = false
        if code == 0 {
            // This address's newest value has gone: an older one kept for it must not follow.
            refusedSends[peer]?[message.address] = nil
            if refusedSends[peer]?.isEmpty == true { refusedSends[peer] = nil }
        } else if Self.refusedCodes.contains(code) {
            firstRefusal = refusedSends.isEmpty
            if refusedSends[peer] != nil || refusedSends.count < Self.refusedPeerLimit {
                var kept = refusedSends[peer] ?? [:]
                if kept[message.address] != nil || kept.count < Self.refusedAddressLimit { kept[message.address] = message }
                refusedSends[peer] = kept
            }
        }
        lock.unlock()
        if firstRefusal {
            log.warning("OSC to \(peer.host):\(peer.port) was refused (\(String(cString: strerror(code)))); trying again every \(Int(Self.retrySeconds)) s")
        }
    }

    /// The errors a send gets while the system holds local-network traffic
    /// back, or the target can't be reached for now.
    static let refusedCodes: Set<Int32> = [EHOSTUNREACH, EPERM, ENETUNREACH, EHOSTDOWN, ENETDOWN]
    static let refusedPeerLimit = 64
    static let refusedAddressLimit = 256
    /// "every few seconds" (Area 19 reading: five).
    public static let retrySeconds = 5.0

    /// Spec 10 §2 — whether a send is being held back now; the `engine` topic shows the LAN as waiting meanwhile.
    public var sendsRefused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !refusedSends.isEmpty
    }

    /// Sends what was refused again: each peer's kept messages until one is refused again.
    func retryRefused() {
        lock.lock()
        let waiting = refusedSends
        lock.unlock()
        guard !waiting.isEmpty else { return }
        for (peer, messages) in waiting {
            for address in messages.keys.sorted() {
                guard let message = messages[address] else { continue }
                guard transmitNow(message, to: peer) == 0 else { break }
                lock.lock()
                // Only what was sent: a newer value refused meanwhile stays for the next round.
                if refusedSends[peer]?[address] == message {
                    refusedSends[peer]?[address] = nil
                    if refusedSends[peer]?.isEmpty == true { refusedSends[peer] = nil }
                }
                lock.unlock()
            }
        }
        if !sendsRefused { log.info("OSC sends are going out again") }
    }

    /// One datagram now: 0 when it went, else the error.
    private func transmitNow(_ message: OSCMessage, to peer: OSCPeer) -> Int32 {
        let data = message.encoded()
        if let transmit {
            let code = transmit(data, peer)
            if code == 0 { sentCount.add(1, ordering: .relaxed) }
            return code
        }
        guard socket >= 0 else { return EBADF }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = peer.port.bigEndian
        guard inet_pton(AF_INET, peer.host, &address.sin_addr) == 1 else { return EINVAL }
        var failure: Int32 = 0
        let sentBytes = data.withUnsafeBytes { raw in
            withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    let count = sendto(socket, raw.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    if count < 0 { failure = errno }
                    return count
                }
            }
        }
        guard sentBytes == data.count else { return failure == 0 ? EIO : failure }
        sentCount.add(1, ordering: .relaxed)
        return 0
    }

    public var liveRegistrations: [OSCPeer] {
        let current = now()
        lock.lock()
        defer { lock.unlock() }
        return registrations.filter { $0.value > current }.keys.sorted { ($0.host, $0.port) < ($1.host, $1.port) }
    }
}

/// Spec 2 §6 — "Feedback addresses mirror state, not commands": the messages
/// the engine sends after a tick's commands ran, derived from the effects.
/// The live position and the countdown come from the live reading instead
/// (Spec 7 §6, `LiveSnapshot`), since an edit or a reload changes them too.
public enum OSCFeedbackDeriver {
    public static func messages(for executed: [ExecutedCommand], state: ShowState, library: Library, machine: Machine) -> [OSCMessage] {
        messages(forEffects: executed.flatMap(\.effects), state: state, library: library, machine: machine)
    }

    /// Spec 2 §6 — the same messages from effects no command made: Spec 3
    /// §8's, when a restore replaced the state (Spec 9 §4), so a console
    /// hears the content, stacks, blackout, popups and locks that came back.
    public static func messages(forEffects effects: [Effect], state: ShowState, library: Library, machine: Machine) -> [OSCMessage] {
        var out: [OSCMessage] = []
        do {
            for effect in effects {
                switch effect {
                case .transition(let t):
                    out.append(OSCFeedback.channelContent(t.channel, kind: t.to.kind, label: label(of: t.to, library: library, machine: machine)))
                    out.append(OSCFeedback.channelState(t.channel, feedbackState(of: t.to)))
                case .applied(let command):
                    switch command {
                    case .channelTransport(let target, _), .channelEndBehavior(let target, _, _, _):
                        for number in numbers(target, state: state) {
                            if let content = state.channels[number]?.content { out.append(OSCFeedback.channelState(number, feedbackState(of: content))) }
                        }
                    case .channelLock(let target, let locked):
                        for number in numbers(target, state: state) { out.append(OSCFeedback.lock(number, locked: locked)) }
                    default:
                        break
                    }
                case .seek(let channel, _):
                    // Spec 2 §6 — "Transport or content changes": a seek leaves a stopped clip paused (Spec 3 §4).
                    if let content = state.channels[channel]?.content { out.append(OSCFeedback.channelState(channel, feedbackState(of: content))) }
                case .stackSwitch(let output, _, let new, _):
                    out.append(OSCFeedback.outputStack(output, stack: new))
                case .blackout(let stack, _, let new, _):
                    out.append(OSCFeedback.stackBlackout(stack, on: new))
                case .variable(let popup, let text, _):
                    out.append(OSCFeedback.popup(popup, text: text ?? ""))
                default:
                    break
                }
            }
        }
        return out
    }

    static func numbers(_ target: Target, state: ShowState) -> [Int] {
        switch target {
        case .number(let n): return [n]
        case .all: return state.channels.keys.sorted()
        }
    }

    /// Spec 2 §6 — `s:label`: the first line of text, the media item's name,
    /// the slide's or input's id. The item is the one the ref resolves to, in
    /// either index (Spec 8 §2); one whose file has no path is named by its id.
    static func label(of content: ContentInstance, library: Library, machine: Machine?) -> String {
        switch content {
        case .empty: return ""
        case .text(let t): return String((t.fields["body"] ?? t.fields.values.sorted().first ?? "").split(separator: "\n").first ?? "")
        case .media(let m):
            let path = MediaResolver.resolve(m.ref, library: library, machine: machine)?.entry.path ?? ""
            let name = path.isEmpty ? m.ref : path
            return String(name.split(separator: "/").last ?? Substring(name))
        case .slide(let s): return s.ref
        case .input(let i): return "input \(i.input)"
        }
    }

    /// Spec 2 §6 — `/o/channel/N/state`: "empty, playing, paused, held, missing".
    static func feedbackState(of content: ContentInstance) -> ChannelFeedbackState {
        switch content {
        case .empty: return .empty
        case .media(let m):
            if m.missing { return .missing }
            switch m.transport {
            case .playing: return .playing
            case .paused: return .paused
            case .stopped: return .held
            }
        case .text, .slide, .input: return .held
        }
    }
}
