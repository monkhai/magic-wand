import AppKit
import CloudKit
import Network

@MainActor
final class MacReceiver: ObservableObject {
    enum State: Equatable {
        case starting
        case needsAccessibility
        case checkingAccount
        case available
        case connected(phone: String)
        case paused
        /// The Mac is locked, asleep or switched to another user.
        case sessionInactive
        /// iCloud or the network refused, in the system's words.
        case unavailable(String)
    }

    @Published private(set) var state = State.starting
    @Published private(set) var advertisedName = Host.current().localizedName ?? "This Mac"
    @Published private(set) var phone: String?
    @Published private(set) var needsAccessibility = false
    @Published private(set) var paused = UserDefaults.standard.bool(forKey: "receivingPaused")

    private let input: MacInput
    private let delivery: MotionDelivery
    private var ordered: OrderedInput?
    private var bluetooth: InputBluetooth?
    private var bluetoothService: UUID?
    private var bluetoothQuality: BluetoothDeliveryQuality?
    private var checkedBluetooth = false
    private var pendingRetirement: UUID?
    private var retirementFallback: DispatchWorkItem?
    private var direct: DirectLaneServer?
    private var listener: NWListener?
    private var listenerRestart: Task<Void, Never>?
    private var listenerRestartDelay: Duration = .seconds(1)
    private var permissionWait: Task<Void, Never>?
    private var connection: NWConnection?
    private var setup: Task<Void, Never>?
    private var idleCheck: Task<Void, Never>?
    private var activity = ContinuousClock.now
    private var sessionBlocked = false
    private var screenLocked = false

    init() {
        let input = MacInput()
        self.input = input
        // The first pointer movement of a burst is posted at once and later ones are
        // combined over one millisecond.
        delivery = MotionDelivery(pointerInterval: 1_000_000, emitMoves: input.handleMoves, emit: input.handle)
    }

    func start() {
        stop()
        guard !paused else { state = .paused; return }
        guard !sessionBlocked, !screenLocked else { state = .sessionInactive; return }
        needsAccessibility = !CGPreflightPostEventAccess()
        guard !needsAccessibility else {
            state = .needsAccessibility
            waitForPermission()
            return
        }
        state = .checkingAccount
        setup = Task {
            do {
                let key = try await AccountTrust.loadKey()
                guard !Task.isCancelled else { return }
                try listen(key: key)
            } catch {
                guard !Task.isCancelled else { return }
                state = .unavailable(error.localizedDescription)
            }
        }
    }

    func allowAccessibility() {
        _ = CGRequestPostEventAccess()
        start()
    }

    /// Settings may have changed while the Mac was idle. Never interrupt a healthy session.
    func refreshAuthorization() {
        guard !paused, !sessionBlocked, !screenLocked else { return }
        let authorized = CGPreflightPostEventAccess()
        if authorized == needsAccessibility { start() }
    }

    /// Granting access in System Settings tells this app nothing, so look again until it is there.
    private func waitForPermission() {
        permissionWait = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                if CGPreflightPostEventAccess() {
                    self.start()
                    return
                }
            }
        }
    }

    /// Posting is no longer allowed: end the session and stop offering this Mac until
    /// access is granted again.
    private func permissionLost() {
        endSession()
        start()
    }

    func togglePause() {
        paused.toggle()
        UserDefaults.standard.set(paused, forKey: "receivingPaused")
        if paused {
            stop()
            state = .paused
        } else {
            start()
        }
    }

    func updateSession(active: Bool) {
        sessionBlocked = !active
        updateAvailability()
    }

    func updateLock(locked: Bool) {
        screenLocked = locked
        updateAvailability()
    }

    private func updateAvailability() {
        if sessionBlocked || screenLocked {
            stop()
            state = paused ? .paused : .sessionInactive
        } else if !paused {
            start()
        }
    }

    func disconnect() {
        endSession()
    }

    private func endSession() {
        direct?.stop()
        direct = nil
        bluetooth?.stop()
        bluetooth = nil
        bluetoothService = nil
        bluetoothQuality = nil
        checkedBluetooth = false
        pendingRetirement = nil
        retirementFallback?.cancel()
        retirementFallback = nil
        ordered = nil
        delivery.reset()
        input.release()
        idleCheck?.cancel()
        idleCheck = nil
        let closing = connection
        connection = nil
        closing?.cancel()
        phone = nil
        switch listener?.state {
        case .ready?: state = .available
        case let .waiting(error)?: state = .unavailable(error.localizedDescription)
        // Otherwise the caller is stopping or restarting, and sets the state.
        default: break
        }
    }

    private func stop() {
        permissionWait?.cancel()
        permissionWait = nil
        listenerRestart?.cancel()
        listenerRestart = nil
        setup?.cancel()
        setup = nil
        endSession()
        let closing = listener
        listener = nil
        closing?.cancel()
    }

    /// `stop` cancels this, and `start` decides whether the Mac may be found at all.
    /// The wait grows while the Bonjour daemon stays down.
    private func restartListenerSoon() {
        let delay = listenerRestartDelay
        listenerRestartDelay = min(delay * 2, .seconds(30))
        listenerRestart = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.start()
        }
    }

    private func listen(key: Data) throws {
        let parameters = ControlLink.parameters(key: key)
        let candidate = try NWListener(using: parameters)
        let name = Host.current().localizedName
        advertisedName = name ?? "This Mac"
        candidate.service = NWListener.Service(name: name, type: ControlLink.service)
        // Bonjour can suffix a duplicate name. Show exactly what appears on the phone.
        candidate.serviceRegistrationUpdateHandler = { [weak self, weak candidate] change in
            MainActor.assumeIsolated {
                guard let self, let candidate, self.listener === candidate,
                      case let .add(.service(actual, _, _, _)) = change else { return }
                self.advertisedName = actual
            }
        }
        candidate.stateUpdateHandler = { [weak self, weak candidate] state in
            MainActor.assumeIsolated {
                guard let self, let candidate, self.listener === candidate else { return }
                switch state {
                // A session under way keeps its own state; ending it reads the listener's.
                case .ready:
                    self.listenerRestartDelay = .seconds(1)
                    if self.phone == nil { self.state = .available }
                case let .waiting(error):
                    if self.phone == nil { self.state = .unavailable(error.localizedDescription) }
                case let .failed(error):
                    self.stop()
                    self.state = .unavailable(error.localizedDescription)
                    if ControlLink.bonjourRestarted(error) { self.restartListenerSoon() }
                default: break
                }
            }
        }
        candidate.newConnectionHandler = { [weak self, weak candidate] peer in
            MainActor.assumeIsolated {
                guard let self, let candidate, self.listener === candidate, self.connection == nil else {
                    peer.cancel()
                    return
                }
                self.accept(peer)
            }
        }
        listener = candidate
        candidate.start(queue: .main)
    }

    private func accept(_ peer: NWConnection) {
        connection = peer
        activity = .now
        peer.stateUpdateHandler = { [weak self, weak peer] state in
            MainActor.assumeIsolated {
                guard let self, let peer, self.connection === peer else { return }
                switch state {
                case .ready:
                    guard ControlLink.isAuthenticated(peer) else {
                        self.endSession()
                        return
                    }
                    self.read(peer)
                // A peer without this account's key fails here and never becomes a session.
                case .failed, .cancelled: self.endSession()
                default: break
                }
            }
        }
        idleCheck = Task { [weak self, weak peer] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled, let self, let peer, self.connection === peer else { return }
                // Asking for this permission is a blocking round trip to another process, so
                // it is checked here and at the hello, never per input.
                guard CGPreflightPostEventAccess() else {
                    self.permissionLost()
                    return
                }
                let limit: Duration = self.phone == nil || self.input.dragging ? .seconds(5) : .seconds(90)
                if self.activity.duration(to: .now) >= limit {
                    self.endSession()
                    return
                }
            }
        }
        peer.start(queue: .main)
    }

    private func read(_ peer: NWConnection) {
        ControlLink.receive(from: peer) { [weak self, weak peer] message in
            guard let self, let peer, self.connection === peer else { return }
            guard let message else {
                self.endSession()
                return
            }
            if case .heartbeat = message {
                if !self.input.dragging { self.activity = .now }
            } else {
                self.activity = .now
            }
            switch message {
            case let .hello(name, version) where self.phone == nil && !name.isEmpty:
                guard CGPreflightPostEventAccess() else {
                    self.permissionLost()
                    return
                }
                guard version == ControlLink.protocolVersion else {
                    // Answer with this Mac's version so the phone can say what is wrong, and hang
                    // up once the answer has left: cancelling straight after a send drops it.
                    guard let answer = ControlLink.encode(.accepted(version: ControlLink.protocolVersion)) else {
                        self.endSession()
                        return
                    }
                    ControlLink.sendPayload(answer, to: peer) { [weak self, weak peer] _ in
                        guard let self, let peer, self.connection === peer else { return }
                        self.endSession()
                    }
                    return
                }
                let displayName = String(name.prefix(60))
                self.phone = displayName
                self.state = .connected(phone: displayName)
                self.ordered = OrderedInput()
                ControlLink.send(.accepted(version: ControlLink.protocolVersion), to: peer)
                self.publishBluetoothLane(for: peer)
            case let .input(sequence, body) where self.phone != nil:
                guard self.apply(sequence, via: .tls, decode: { ControlLink.decode(body) }) else {
                    self.endSession()
                    return
                }
            case let .bluetoothRecovery(action, service) where self.phone != nil:
                if service == self.bluetoothService {
                    switch action {
                    case .supported where !self.checkedBluetooth && self.bluetoothQuality == nil:
                        self.bluetoothQuality = BluetoothDeliveryQuality()
                    case .retired where self.pendingRetirement == service:
                        self.republishBluetooth(after: service)
                    default: break
                    }
                }
            case let .directLane(open) where self.phone != nil:
                // The phone keeps the direct lane only while it is in use, so an idle
                // session leaves this Mac's radio on the access point's channel.
                if open {
                    // A repeated request must not replace a lane the phone is joining.
                    if self.direct == nil {
                        self.publishDirectLane(for: peer)
                    }
                } else if let lane = self.direct {
                    lane.stop()
                    self.direct = nil
                }
            case .heartbeat where self.phone != nil:
                break
            default:
                // Anything else is out of place here: a message only the Mac sends, a second
                // hello, input that is not numbered, or anything but a hello to begin with.
                self.endSession()
                return
            }
            self.read(peer)
        }
    }

    /// A malformed or out-of-order reliable input ends the session. An unusable
    /// optional copy can be ignored because TLS still carries every input.
    @discardableResult
    private func apply(_ id: UInt64, via route: BluetoothDeliveryQuality.Route,
                       decode: () -> ControlMessage?) -> Bool {
        guard let ordered else { return false }
        if route == .tls || (route == .direct && ordered.isMissing(id)) {
            observeDelivery(id, via: route)
        }
        return ordered.receive(id, reliable: route == .tls, decode: decode) { event in
            activity = .now
            delivery.handle(event)
        }
    }

    /// The direct lane and Bluetooth can also carry individual numbered frames.
    private func acceptFrame(_ data: Data, via route: BluetoothDeliveryQuality.Route) {
        guard case let .input(id, body)? = ControlLink.decode(data) else { return }
        apply(id, via: route) { ControlLink.decode(body) }
    }

    private func publishBluetoothLane(for peer: NWConnection) {
        let lane = InputBluetooth()
        bluetooth = lane
        lane.onOffer = { [weak self, weak peer] offer in
            guard let self, let peer, self.connection === peer else { return }
            var advertised = offer
            advertised.motionBatches = true
            advertised.supportsRecovery = true
            self.bluetoothService = offer.service
            ControlLink.send(.bluetoothOffer(advertised), to: peer)
        }
        lane.onFrame = { [weak self, weak peer] data in
            guard let self, let peer, self.connection === peer else { return }
            guard data.first == InputMotionBatch.marker else { self.acceptFrame(data, via: .bluetooth); return }
            guard let samples = InputMotionBatch.decode(data) else { return }
            if let newest = samples.last {
                self.observeDelivery(newest.0, via: .bluetooth)
            }
            for (id, motion) in samples {
                self.apply(id, via: .bluetooth) { motion }
            }
        }
        lane.publish()
    }

    // Opening a direct Wi-Fi service changes the radio's channel schedule.
    private func publishDirectLane(for peer: NWConnection) {
        guard connection === peer else { return }
        let lane = DirectLaneServer()
        direct = lane
        lane.nextExpected = { [weak self] in self?.ordered?.nextExpected ?? 0 }
        lane.onFrame = { [weak self, weak peer] data in
            guard let self, let peer, self.connection === peer else { return }
            guard data.first == InputMotionBatch.marker else { self.acceptFrame(data, via: .direct); return }
            guard let samples = InputMotionBatch.decode(data) else { return }
            // Most of a direct batch repeats earlier datagrams. Fill holes oldest first.
            for (id, motion) in samples where self.ordered?.isMissing(id) == true {
                self.apply(id, via: .direct) { motion }
            }
        }
        lane.onOffer = { [weak self, weak peer, weak lane] offer in
            guard let self, let peer, let lane, self.connection === peer, self.direct === lane else { return }
            ControlLink.send(.directOffer(offer), to: peer)
        }
        lane.onWithdrawn = { [weak self, weak lane] in
            guard let self, let lane, self.direct === lane else { return }
            self.direct = nil
        }
        lane.publish()
    }

    private func observeDelivery(_ id: UInt64, via route: BluetoothDeliveryQuality.Route) {
        guard let decision = bluetoothQuality?.receive(id, via: route, at: DispatchTime.now().uptimeNanoseconds),
              let service = bluetoothService, let peer = connection else { return }
        checkedBluetooth = true
        bluetoothQuality = nil
        guard decision == .slow else { return }
        pendingRetirement = service
        ControlLink.send(.bluetoothRecovery(.retire, service), to: peer)
        // If the optional lane goes away during retirement, TLS still delivers every input.
        let fallback = DispatchWorkItem { [weak self, weak peer] in
            guard let self, let peer, self.connection === peer else { return }
            self.republishBluetooth(after: service)
        }
        retirementFallback = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: fallback)
    }

    private func republishBluetooth(after service: UUID) {
        guard pendingRetirement == service, bluetoothService == service else { return }
        retirementFallback?.cancel()
        retirementFallback = nil
        pendingRetirement = nil
        bluetoothService = nil
        bluetooth?.publish()
    }
}
