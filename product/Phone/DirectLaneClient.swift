import CryptoKit
import Foundation
import Network

/// When Wi-Fi is intermittent, race every copy until a quiet boundary or
/// sustained recovery. Withdrawing a working lane mid-swipe can cost a
/// whole channel change. A hard loss still takes the normal rejoin path.
struct StrokeRecovery {
    static let stallAge: Duration = .milliseconds(40)
    enum Action { case normal, race, release }
    private var began: ContinuousClock.Instant?
    private var freshSince: ContinuousClock.Instant?

    var racing: Bool { began != nil }

    mutating func start(at now: ContinuousClock.Instant) {
        if began == nil { began = now }
        freshSince = nil
    }

    mutating func check(at now: ContinuousClock.Instant, lastWrite: ContinuousClock.Instant,
                        lastEcho: ContinuousClock.Instant) -> Action {
        guard let began else { return .normal }
        if lastWrite.duration(to: now) >= .milliseconds(180) { return .release }
        if lastEcho.duration(to: now) < Self.stallAge {
            if let freshSince {
                if freshSince.duration(to: now) >= .milliseconds(600) {
                    self = StrokeRecovery()
                    return .normal
                }
            } else { freshSince = now }
        } else { freshSince = nil }
        if began.duration(to: now) >= .seconds(3) { return .release }
        return .race
    }
}

/// The phone's end of the direct lane. It finds the Mac's lane on the peer-to-peer
/// interface, proves the offered key, then carries numbered input and keeps the route busy.
///
/// Created for one offer: joined once, stopped once. It has no deadline of its own. Until
/// the route is ready it keeps looking and retrying, so its owner must stop a lane that
/// does not join (`DirectLane` does, after four seconds).
@MainActor
final class DirectLaneClient {
    /// The route proved itself and carries traffic.
    var onJoined: (() -> Void)?
    /// A ready route was lost. The client rejoins as soon as this returns, unless the owner stops it.
    var onLost: (() -> Void)?
    /// The route keeps stalling, so the lane is costing more than it gives.
    var onDegraded: (() -> Void)?
    private(set) var isJoined = false

    /// A direct route expires after about four seconds without traffic and reports nothing,
    /// so the client keeps the route busy and treats a missing echo as a lost route.
    private static let keepaliveInterval: Duration = .milliseconds(250)
    private static let echoLimit: Duration = .milliseconds(1500)
    /// Fill quiet intervals between 60 Hz samples on a warm route. At 120 Hz
    /// most of these slots already carry movement.
    private static let warmMilliseconds = 8
    /// Beside flowing input, echoes this often tell the sender whether the route is carrying it.
    private static let probeInterval: Duration = .milliseconds(50)
    private static let stallWindow: Duration = .seconds(8)
    private static let stallsTolerated = 2
    private static let inputRecency: Duration = .milliseconds(100)
    private static let settling: Duration = .seconds(2)
    /// How often an unanswered hello or proof is sent again.
    private static let handshakeRetry: DispatchTimeInterval = .milliseconds(400)
    /// Connections tried per search, so a route that fails outright is not hammered.
    private static let attemptLimit = 3

    /// The flow to the Mac, with what the client tracks once it carries traffic.
    private final class Flow: DirectLaneFlow {
        var nextCounter: UInt64 = 0
        var lastEcho = ContinuousClock.now
        var echoed: UInt64?
        var probes = [(counter: UInt64, sent: ContinuousClock.Instant)]()
        var lastKeepalive = ContinuousClock.now
        var readySince = ContinuousClock.now
        var lastWrite = ContinuousClock.now
        var unanswered: ContinuousClock.Instant?
        var stalled = false
        var stalls = [ContinuousClock.Instant]()
        var recovery = StrokeRecovery()

        func requestedReceipt(at now: ContinuousClock.Instant) {
            if probes.count == 8 { probes.removeFirst() }
            probes.append((nextCounter, now))
            lastKeepalive = now
            if unanswered == nil { unanswered = now }
        }
    }

    private let key: SymmetricKey
    private let serviceName: String
    private var browser: NWBrowser?
    private var joinTimer: DispatchSourceTimer?
    private var endpoint: (NWEndpoint, NWInterface)?
    private var attempts = 0
    private var flow: Flow?
    private var keepaliveTimer: DispatchSourceTimer?
    private var warmUntil = ContinuousClock.now
    private var started = false
    private var stopped = false

    /// The offer must have arrived inside the authenticated control session.
    /// Nil when its key is not a key.
    init?(_ offer: DirectOffer) {
        guard offer.key.count == 32 else { return nil }
        key = SymmetricKey(data: offer.key)
        serviceName = offer.service.uuidString
    }

    deinit {
        // Every owner stops its lane. One dropped while running must still leave the radio alone.
        guard !stopped else { return }
        browser?.cancel()
        joinTimer?.cancel()
        keepaliveTimer?.cancel()
        flow?.connection.cancel()
    }

    func join() {
        guard !started, !stopped else { return }
        started = true
        startJoining()
    }

    func stop() {
        stopped = true
        endDiscovery()
        keepaliveTimer?.cancel()
        keepaliveTimer = nil
        flow?.close()
        flow = nil
        isJoined = false
        onJoined = nil
        onLost = nil
        onDegraded = nil
    }

    /// Input is under way or about to start: hold the dense schedule for this long.
    func keepWarm(for duration: Duration) {
        warmUntil = max(warmUntil, .now + duration)
    }

    /// Sends one numbered input. False when the route is not ready or did not take it.
    func send(_ payload: Data) -> Bool {
        guard !payload.isEmpty, payload.count <= DirectLaneWire.maxPayload, let flow, flow.ready,
              let trafficKey = flow.trafficKey, flow.nextCounter < UInt64.max else { return false }
        var body = DirectLaneWire.counterBytes(flow.nextCounter)
        body.append(payload)
        // While moving, the input itself can solicit a receipt. At 120 Hz
        // this is approximately every other sample, at 60 Hz every sample.
        let now = ContinuousClock.now
        let solicit = flow.lastKeepalive.duration(to: now) >= .milliseconds(12)
        guard flow.write(solicit ? .trackedInput : .clientInput, body, key: trafficKey) else { return false }
        if solicit { flow.requestedReceipt(at: now) }
        flow.nextCounter += 1
        flow.lastWrite = now
        return true
    }

    // MARK: Joining

    /// Looks for the Mac's lane and connects, until the route is ready or the lane is stopped.
    private func startJoining() {
        guard joinTimer == nil, !stopped else { return }
        attempts = 0
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + Self.handshakeRetry, repeating: Self.handshakeRetry)
        source.setEventHandler { [weak self] in self?.retryJoin() }
        joinTimer = source
        source.resume()
        browse()
    }

    private func browse() {
        let name = serviceName
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = true
        let search = NWBrowser(for: .bonjour(type: DirectLaneWire.serviceType, domain: "local."), using: parameters)
        browser = search
        search.browseResultsChangedHandler = { [weak self, weak search] results, _ in
            MainActor.assumeIsolated {
                guard let self, let search, self.browser === search else { return }
                for result in results {
                    guard case let .service(instance, type, domain, _) = result.endpoint, instance == name,
                          let interface = result.interfaces.first(where: { $0.name == DirectLaneWire.interfaceName })
                    else { continue }
                    self.endpoint = (.service(name: name, type: type, domain: domain, interface: interface), interface)
                    self.connectIfNeeded()
                    break
                }
            }
        }
        search.start(queue: .main)
    }

    private func endDiscovery() {
        joinTimer?.cancel()
        joinTimer = nil
        browser?.cancel()
        browser = nil
    }

    private func retryJoin() {
        guard joinTimer != nil else { return }
        if let flow, !flow.ready, flow.receiving { requestProof(flow) }
        connectIfNeeded()
    }

    private func connectIfNeeded() {
        guard joinTimer != nil, attempts < Self.attemptLimit,
              let (endpoint, interface) = endpoint, flow == nil else { return }
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = true
        parameters.requiredInterface = interface
        parameters.serviceClass = .responsiveData
        attempts += 1
        attach(NWConnection(to: endpoint, using: parameters))
    }

    private func attach(_ peer: NWConnection) {
        let flow = Flow(peer)
        flow.clientChallenge = DirectLaneWire.challenge()
        self.flow = flow
        flow.start(whenReceiving: { [weak self, weak flow] in
            guard let self, let flow else { return }
            self.requestProof(flow)
        }, onDatagram: { [weak self, weak flow] data in
            guard let self, let flow else { return }
            self.process(data, on: flow)
        }, onEnded: { [weak self, weak flow] in
            guard let self, let flow else { return }
            self.close(flow)
        })
    }

    private func close(_ flow: Flow) {
        guard flow.isOpen else { return }
        if self.flow === flow { self.flow = nil }
        flow.close()
        if flow.ready {
            isJoined = false
            onLost?()
            // Rejoin at once: the owner allows a lost route four seconds to come back.
            // It may also have stopped the lane in response.
            if !stopped { startJoining() }
        }
    }

    private func requestProof(_ flow: Flow) {
        if flow.serverChallenge.isEmpty {
            flow.write(.clientHello, flow.clientChallenge, key: key)
        } else {
            flow.write(.clientProof, flow.clientChallenge + flow.serverChallenge, key: key)
        }
    }

    private func process(_ data: Data, on flow: Flow) {
        guard let kind = DirectLaneWire.kind(of: data) else { return }
        switch kind {
        case .serverKeepalive:
            guard flow.ready, let trafficKey = flow.trafficKey,
                  let body = DirectLaneWire.open(data, key: trafficKey),
                  body.count == 16 else { return }
            let counter = DirectLaneWire.counter(body.prefix(8))
            // An echo counts once: for a counter this flow has sent, newer than the last one echoed.
            if counter < flow.nextCounter, flow.echoed.map({ counter > $0 }) ?? true {
                // Count only outstanding requests. Use their departure time so
                // a late receipt cannot make an old route look fresh.
                guard let probe = flow.probes.first(where: { $0.counter == counter }) else { return }
                flow.probes.removeAll { $0.counter <= counter }
                flow.lastEcho = probe.sent
                flow.echoed = counter
                flow.unanswered = nil
                flow.stalled = false
            }
        case .serverChallenge:
            guard let body = DirectLaneWire.openHandshake(data, key: key), !flow.ready, body.count == 32,
                  body.prefix(16) == flow.clientChallenge else { return }
            flow.serverChallenge = Data(body.suffix(16))
            requestProof(flow)
        case .serverReady:
            guard let body = DirectLaneWire.openHandshake(data, key: key), body.count == 32,
                  body == flow.clientChallenge + flow.serverChallenge, !flow.ready else { return }
            guard DirectLaneWire.isPeerToPeer(flow.connection.currentPath) else { close(flow); return }
            flow.trafficKey = DirectLaneWire.trafficKey(from: key, challenges: body)
            flow.ready = true
            flow.lastEcho = .now
            flow.readySince = .now
            attempts = 0
            isJoined = true
            startKeepalive()
            endDiscovery()
            onJoined?()
        case .clientHello, .clientProof, .clientInput, .trackedInput, .clientKeepalive:
            break
        }
    }

    // MARK: Keeping the route busy

    private func startKeepalive() {
        guard keepaliveTimer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        // The tick is the warm cadence; the slower keepalive and probe checks ride on it.
        let cadence = DispatchTimeInterval.milliseconds(Self.warmMilliseconds)
        source.schedule(deadline: .now() + cadence, repeating: cadence, leeway: .milliseconds(2))
        source.setEventHandler { [weak self] in self?.tick() }
        keepaliveTimer = source
        source.resume()
    }

    /// Keeps a ready route carrying traffic, drops a route whose echoes stopped, and
    /// counts its stalls.
    private func tick() {
        guard keepaliveTimer != nil, !stopped, let flow, flow.ready else { return }
        let now = ContinuousClock.now
        if flow.lastEcho.duration(to: now) > Self.echoLimit {
            close(flow)
            return
        }
        if let waiting = flow.unanswered, !flow.stalled, waiting.duration(to: now) > StrokeRecovery.stallAge,
           flow.lastWrite.duration(to: now) < Self.inputRecency, flow.readySince.duration(to: now) > Self.settling {
            // Count each stall once, however many echoes it delays, and only while input is
            // flowing on a settled route: an idle or newly joined route waits for sparse slots.
            flow.stalled = true
            flow.stalls.append(now)
            flow.stalls.removeAll { $0.duration(to: now) > Self.stallWindow }
            if flow.stalls.count > Self.stallsTolerated {
                flow.stalls.removeAll()
                flow.recovery.start(at: now)
            }
        }
        if flow.recovery.check(at: now, lastWrite: flow.lastWrite, lastEcho: flow.lastEcho) == .release {
            onDegraded?()
            return
        }
        let warm = now < warmUntil
        let sinceProbe = flow.lastKeepalive.duration(to: now)
        let due = sinceProbe >= Self.keepaliveInterval
            || (warm && (sinceProbe >= Self.probeInterval
                         || max(flow.lastKeepalive, flow.lastWrite).duration(to: now) >= .milliseconds(Self.warmMilliseconds)))
        guard due, let trafficKey = flow.trafficKey, flow.nextCounter < UInt64.max else { return }
        // A second zero word requests the protocol 3 cumulative receipt.
        let probe = DirectLaneWire.counterBytes(flow.nextCounter) + DirectLaneWire.counterBytes(0)
        if flow.write(.clientKeepalive, probe, key: trafficKey) {
            flow.requestedReceipt(at: now)
            flow.nextCounter += 1
        }
    }
}
