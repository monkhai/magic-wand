import CloudKit
import Network
import UIKit

@MainActor
final class PhoneRemote: ObservableObject {
    struct Mac: Identifiable {
        let endpoint: NWEndpoint
        let name: String
        let wifi: NWInterface?
        var id: NWEndpoint { endpoint }

        // Bonjour can return this service on several interfaces at once, including USB.
        var wifiEndpoint: NWEndpoint {
            guard let wifi, case let .service(instance, type, domain, _) = endpoint else { return endpoint }
            return .service(name: instance, type: type, domain: domain, interface: wifi)
        }
    }

    enum State: Equatable {
        case searching
        case choosing
        case checkingAccount
        case connecting(to: String)
        case connected
        case failed(Failure)
    }

    enum Failure: Equatable {
        case localNetworkDenied
        case browsing
        /// iCloud refused, in the system's words.
        case account(String)
        case timedOut
        case unverified
        case connectionFailed
        case connectionLost
        /// The Mac hung up before accepting the session.
        case unavailable
        case versionMismatch
        /// The Mac ended the session.
        case disconnected(by: String)
    }

    @Published private(set) var devices: [Mac] = []
    @Published private(set) var connected: Mac?
    @Published private(set) var state = State.searching

    private var selectedEndpoint: NWEndpoint?
    var retryTarget: Mac? {
        switch state {
        case .failed(.timedOut), .failed(.connectionFailed), .failed(.connectionLost), .failed(.unavailable):
            devices.first { $0.id == selectedEndpoint }
        default: nil
        }
    }

    private var browser: NWBrowser?
    private var browserRestart: Task<Void, Never>?
    private var browserRestartDelay: Duration = .seconds(1)
    private var connection: NWConnection?
    private var connectTask: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var sender: MotionSender?
    private var nextInputID: UInt64 = 0
    private var bluetooth: InputBluetooth?
    private var bluetoothMotion: BluetoothMotionSender?
    private var retiredBluetoothPeer: InputBluetooth.RetiredPeer?
    private var recoveryService: UUID?
    private var direct: DirectLane?
    private var reliableInFlight = 0
    private var directHistory = DirectMotionHistory()

    /// A fast lane's copy lets the touch surface keep sampling only while no more than
    /// this many reliable writes are waiting for the radio.
    private static let reliableBacklogLimit = 64

    func start() {
        browserRestart?.cancel()
        browserRestart = nil
        guard browser == nil else { return }
        let options = NWParameters.tcp
        // A development cable can also advertise the same Mac over USB.
        options.requiredInterfaceType = .wifi
        let candidate = NWBrowser(for: .bonjour(type: ControlLink.service, domain: "local."), using: options)
        candidate.browseResultsChangedHandler = { [weak self, weak candidate] results, _ in
            MainActor.assumeIsolated {
                guard let self, let candidate, self.browser === candidate else { return }
                self.devices = results.compactMap { result in
                    guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                    return Mac(endpoint: result.endpoint, name: name,
                               wifi: result.interfaces.first { $0.type == .wifi })
                }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }
        candidate.stateUpdateHandler = { [weak self, weak candidate] state in
            MainActor.assumeIsolated {
                guard let self, let candidate, self.browser === candidate else { return }
                // A session under way, or one being opened, keeps its own state.
                let idle = self.connection == nil && self.connectTask == nil
                switch state {
                case let .waiting(error):
                    if idle { self.state = .failed(self.browseFailure(error)) }
                case let .failed(error):
                    candidate.cancel()
                    self.browser = nil
                    self.devices = []
                    if idle { self.state = .failed(self.browseFailure(error)) }
                    if ControlLink.bonjourRestarted(error) { self.restartBrowserSoon() }
                case .ready:
                    self.browserRestartDelay = .seconds(1)
                    if idle { self.state = .choosing }
                default: break
                }
            }
        }
        // A restart during a session must not replace what the session shows.
        if connection == nil, connectTask == nil { state = .searching }
        browser = candidate
        candidate.start(queue: .main)
    }

    func stop() {
        endSession()
        browserRestart?.cancel()
        browserRestart = nil
        browserRestartDelay = .seconds(1)
        browser?.cancel()
        browser = nil
        devices = []
    }

    /// Only while browsing is still wanted: `stop` and `start` both cancel this.
    /// The wait grows while the Bonjour daemon stays down.
    private func restartBrowserSoon() {
        let delay = browserRestartDelay
        browserRestartDelay = min(delay * 2, .seconds(30))
        browserRestart = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.start()
        }
    }

    func connect(to mac: Mac) {
        endSession()
        selectedEndpoint = mac.id
        state = .checkingAccount
        connectTask = Task {
            do {
                let key = try await AccountTrust.loadKey()
                guard !Task.isCancelled else { return }
                connectTask = nil
                open(mac, key: key)
            } catch {
                guard !Task.isCancelled else { return }
                connectTask = nil
                state = .failed(.account(error.localizedDescription))
            }
        }
    }

    func disconnect() {
        endSession()
    }

    private func endSession() {
        direct?.stop()
        direct = nil
        directHistory = DirectMotionHistory()
        reliableInFlight = 0
        bluetooth?.stop()
        bluetooth = nil
        bluetoothMotion = nil
        recoveryService = nil
        retiredBluetoothPeer = nil
        nextInputID = 0
        connectTask?.cancel()
        connectTask = nil
        timeout?.cancel()
        timeout = nil
        heartbeat?.cancel()
        heartbeat = nil
        let closing = connection
        connection = nil
        closing?.cancel()
        sender = nil
        connected = nil
        state = .choosing
    }

    /// Refresh a working route without triggering discovery mid-stroke.
    func noteInput() {
        direct?.noteInput()
    }

    func prepareNextStroke() {
        direct?.noteInput(betweenStrokes: true)
    }

    @discardableResult
    func send(_ message: ControlMessage) -> Bool {
        if message.isInput { noteInput() }
        return sender?.send(message) ?? false
    }

    func finishMotion() {
        sender?.flushPendingMotion()
        prepareNextStroke()
        guard let bluetooth, bluetooth.isReady, let bluetoothMotion else { return }
        bluetoothMotion.finishMotion(now: DispatchTime.now().uptimeNanoseconds, write: bluetooth.send)
    }

    private func open(_ mac: Mac, key: Data, retry: Bool = false) {
        state = .connecting(to: mac.name)
        let parameters = ControlLink.parameters(key: key)
        parameters.requiredInterfaceType = .wifi
        let peer = NWConnection(to: retry ? mac.wifiEndpoint : mac.endpoint, using: parameters)
        connection = peer
        timeout = Task { [weak self, weak peer] in
            // Keep one eight-second budget. If resolution or transport setup stalls,
            // retry the same service on its Wi-Fi interface before the budget expires.
            if !retry {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !Task.isCancelled, let self, let peer, self.connection === peer else { return }
                switch peer.state {
                case .setup, .preparing, .waiting:
                    self.connection = nil
                    peer.cancel()
                    let target = self.devices.first { $0.id == mac.id } ?? mac
                    self.open(target, key: key, retry: true)
                    return
                default: break
                }
            }
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard !Task.isCancelled, let self, let peer, self.connection === peer else { return }
            self.loseConnection(.timedOut)
        }
        peer.stateUpdateHandler = { [weak self, weak peer] state in
            MainActor.assumeIsolated {
                guard let self, let peer, self.connection === peer else { return }
                switch state {
                case .ready:
                    guard ControlLink.isAuthenticated(peer) else {
                        self.loseConnection(.unverified)
                        return
                    }
                    let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
                    ControlLink.send(.hello(name: device, version: ControlLink.protocolVersion), to: peer)
                    self.awaitAcceptance(from: peer, for: mac)
                case .waiting(.tls), .failed(.tls):
                    self.loseConnection(self.connected == nil ? .unverified : .connectionLost)
                case .failed, .cancelled:
                    self.loseConnection(self.connected == nil ? .connectionFailed : .connectionLost)
                default: break
                }
            }
        }
        peer.start(queue: .main)
    }

    private func awaitAcceptance(from peer: NWConnection, for mac: Mac) {
        ControlLink.receive(from: peer) { [weak self, weak peer] message in
            guard let self, let peer, self.connection === peer else { return }
            guard case let .accepted(version)? = message else {
                self.loseConnection(.unavailable)
                return
            }
            guard version == ControlLink.protocolVersion else {
                self.loseConnection(.versionMismatch)
                return
            }
            self.timeout?.cancel()
            self.timeout = nil
            self.nextInputID = 0
            self.sender = MotionSender { [weak self, weak peer] message in
                guard let self, let peer else { return false }
                return self.submit(message, to: peer)
            }
            self.connected = mac
            self.state = .connected
            self.heartbeat = Task { [weak self, weak peer] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                    guard let self, let peer, self.connection === peer else { return }
                    self.send(.heartbeat)
                }
            }
            self.direct = DirectLane { [weak self, weak peer] open in
                guard let self, let peer, self.connection === peer else { return }
                ControlLink.send(.directLane(open: open), to: peer)
            }
            // Request the lane now, so it is up before the first stroke.
            self.prepareNextStroke()
            self.readSession(from: peer, for: mac)
        }
    }

    /// Sends one message on every lane that will take it. True when it was accepted;
    /// `MotionSender` is told separately when the write no longer holds back sampling.
    private func submit(_ message: ControlMessage, to peer: NWConnection) -> Bool {
        guard connection === peer, let body = ControlLink.encode(message) else { return false }
        var payload = body
        // Every input is numbered. The heartbeat is the only other message sent this way.
        let id = nextInputID
        let numbered = message.isInput
        if numbered {
            guard id < UInt64.max, let encoded = ControlLink.encode(.input(id, body)) else { return false }
            payload = encoded
            nextInputID = id + 1
        }
        // The faster links can keep sampling while reliable writes wait for the radio.
        let directPayload = numbered
            ? directHistory.payload(message, id: id, original: payload) : payload
        let overDirect = numbered && direct?.send(directPayload) == true
        var overBluetooth = false
        if numbered, let bluetooth {
            if let bluetoothMotion {
                overBluetooth = bluetoothMotion.send(message, id: id, original: payload,
                    now: DispatchTime.now().uptimeNanoseconds, write: bluetooth.send)
            } else {
                overBluetooth = bluetooth.send(payload)
            }
        }
        let releasedEarly = reliableInFlight < Self.reliableBacklogLimit && (overBluetooth || overDirect)
        // Enqueue the TLS copy immediately. The radio can switch channels
        // before a missing receipt would trigger a retransmission.
        reliableInFlight += 1
        ControlLink.sendPayload(payload, to: peer) { [weak self, weak peer] error in
            guard let self, let peer, self.connection === peer else { return }
            self.reliableInFlight -= 1
            if error != nil {
                self.loseConnection(.connectionLost)
            } else if !releasedEarly {
                self.sender?.completed()
            }
        }
        if releasedEarly {
            // Not before this call returns: MotionSender counts the write only then.
            DispatchQueue.main.async { [weak self, weak peer] in
                guard let self, let peer, self.connection === peer else { return }
                self.sender?.completed()
            }
        }
        return true
    }

    private func readSession(from peer: NWConnection, for mac: Mac) {
        ControlLink.receive(from: peer) { [weak self, weak peer] message in
            guard let self, let peer, self.connection === peer else { return }
            switch message {
            case let .bluetoothOffer(offer)?:
                let lane = InputBluetooth()
                guard lane.join(offer, rejoining: self.retiredBluetoothPeer) else { break }
                self.retiredBluetoothPeer = nil
                self.bluetooth?.stop()
                self.bluetooth = lane
                self.bluetoothMotion = offer.motionBatches == true
                    ? BluetoothMotionSender() : nil
                self.recoveryService = offer.supportsRecovery == true ? offer.service : nil
                if let service = self.recoveryService {
                    ControlLink.send(.bluetoothRecovery(.supported, service), to: peer)
                }
            case let .bluetoothRecovery(action, service)?:
                guard action == .retire, self.recoveryService == service, let lane = self.bluetooth else { break }
                self.retiredBluetoothPeer = lane.authenticatedPeerForRetirement
                self.recoveryService = nil
                self.bluetoothMotion = nil
                lane.retire { [weak self, weak peer, weak lane] in
                    guard let self, let peer, let lane, self.connection === peer, self.bluetooth === lane else { return }
                    self.bluetooth = nil
                    ControlLink.send(.bluetoothRecovery(.retired, service), to: peer)
                }
            case let .directOffer(offer)?:
                self.direct?.offered(offer)
            default:
                self.loseConnection(.disconnected(by: mac.name))
                return
            }
            self.readSession(from: peer, for: mac)
        }
    }

    private func loseConnection(_ failure: Failure) {
        endSession()
        state = .failed(failure)
    }

    private func browseFailure(_ error: NWError) -> Failure {
        // The system's policy-denied error: Local Network access is off for this app.
        if case let .dns(code) = error, code == -65570 { return .localNetworkDenied }
        return .browsing
    }
}
