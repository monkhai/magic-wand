import CryptoKit
import Foundation
import Network

/// The Mac's end of the direct lane. It advertises a peer-to-peer UDP service under a
/// fresh name and key, lets a flow prove the key, then accepts numbered input and echoes
/// keepalives on it.
///
/// Published once and ended once: by `stop`, or by withdrawing itself, which it reports
/// through `onWithdrawn` so that its owner never holds a lane that is no longer advertised.
@MainActor
final class DirectLaneServer {
    /// The lane is advertised. The offer goes to the phone inside the control session.
    var onOffer: ((DirectOffer) -> Void)?
    /// One authenticated input frame, delivered once however often it is repeated.
    var onFrame: ((Data) -> Void)?
    /// The session's first undelivered input, across all three routes.
    var nextExpected: () -> UInt64 = { 0 }
    /// The lane ended by itself and has already stopped.
    var onWithdrawn: (() -> Void)?

    /// The server withdraws a lane nobody joined or that fell silent, because its
    /// advertisement alone keeps this radio hopping.
    private static let unjoinedLimit: Duration = .seconds(5)
    private static let silentLimit: Duration = .seconds(3)
    private static let maxFlows = 8

    /// One flow at the listener, with its replay window.
    private final class Flow: DirectLaneFlow {
        private var highest: UInt64?
        private var recent: UInt64 = 0

        // Permit reordering and suppress repeated authenticated packets on this path.
        func accept(_ counter: UInt64) -> Bool {
            guard let last = highest else { highest = counter; recent = 1; return true }
            if counter > last {
                let advance = counter - last
                recent = (advance >= 64 ? 0 : recent << advance) | 1
                highest = counter
                return true
            }
            let age = last - counter
            guard age < 64 else { return false }
            let bit = UInt64(1) << age
            guard recent & bit == 0 else { return false }
            recent |= bit
            return true
        }
    }

    private let name = UUID()
    private let key = SymmetricKey(size: .bits256)
    private var listener: NWListener?
    private var flows = [Flow]()
    private var watchdog: DispatchSourceTimer?
    private var lastAuthenticated = ContinuousClock.now
    private var everJoined = false
    private var started = false
    private var stopped = false

    deinit {
        // Every owner stops its lane. One dropped while running must not stay advertised:
        // the advertisement alone keeps this radio hopping.
        guard !stopped else { return }
        listener?.cancel()
        watchdog?.cancel()
        for flow in flows { flow.connection.cancel() }
    }

    func publish() {
        guard !started, !stopped else { return }
        started = true
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = true
        parameters.serviceClass = .responsiveData
        guard let server = try? NWListener(using: parameters) else {
            withdraw()
            return
        }
        var service = NWListener.Service(name: name.uuidString, type: DirectLaneWire.serviceType)
        service.noAutoRename = true
        server.service = service
        listener = server
        server.stateUpdateHandler = { [weak self, weak server] state in
            MainActor.assumeIsolated {
                guard let self, let server, self.listener === server else { return }
                switch state {
                case .ready:
                    self.onOffer?(DirectOffer(service: self.name, key: self.key.withUnsafeBytes { Data($0) }))
                case .failed, .cancelled: self.withdraw()
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self, weak server] peer in
            MainActor.assumeIsolated {
                guard let self, let server, self.listener === server, self.flows.count < Self.maxFlows else {
                    peer.cancel()
                    return
                }
                self.attach(peer)
            }
        }
        server.start(queue: .main)
        lastAuthenticated = .now
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        source.setEventHandler { [weak self] in self?.checkLiveness() }
        watchdog = source
        source.resume()
    }

    func stop() {
        stopped = true
        watchdog?.cancel()
        watchdog = nil
        listener?.cancel()
        listener = nil
        for flow in flows { flow.close() }
        flows.removeAll()
        onOffer = nil
        onFrame = nil
        onWithdrawn = nil
    }

    private func withdraw() {
        let notify = onWithdrawn
        stop()
        notify?()
    }

    private func checkLiveness() {
        guard watchdog != nil, listener != nil else { return }
        let quiet = lastAuthenticated.duration(to: .now)
        guard quiet > (everJoined ? Self.silentLimit : Self.unjoinedLimit) else { return }
        withdraw()
    }

    private func attach(_ peer: NWConnection) {
        let flow = Flow(peer)
        flows.append(flow)
        flow.start(whenReceiving: {}, onDatagram: { [weak self, weak flow] data in
            guard let self, let flow else { return }
            self.process(data, on: flow)
            // A flow that has not opened with a valid hello is not the phone joining.
            if !flow.greeted { self.close(flow) }
        }, onEnded: { [weak self, weak flow] in
            guard let self, let flow else { return }
            self.close(flow)
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self, weak flow] in
            guard let self, let flow, flow.isOpen, !flow.ready else { return }
            self.close(flow)
        }
    }

    private func close(_ flow: Flow) {
        flows.removeAll { $0 === flow }
        flow.close()
    }

    private func process(_ data: Data, on flow: Flow) {
        guard let kind = DirectLaneWire.kind(of: data) else { return }
        switch kind {
        case .clientInput, .trackedInput:
            guard flow.ready, let trafficKey = flow.trafficKey,
                  let body = DirectLaneWire.open(data, key: trafficKey), body.count > 8 else { return }
            if flow.accept(DirectLaneWire.counter(body.prefix(8))) {
                lastAuthenticated = .now
                onFrame?(Data(body.dropFirst(8)))
                if kind == .trackedInput {
                    let reply = Data(body.prefix(8)) + DirectLaneWire.counterBytes(nextExpected())
                    flow.write(.serverKeepalive, reply, key: trafficKey)
                }
            }
        case .clientKeepalive:
            guard flow.ready, let trafficKey = flow.trafficKey,
                  let body = DirectLaneWire.open(data, key: trafficKey),
                  body.count == 8 || (body.count == 16 && DirectLaneWire.counter(body.suffix(8)) == 0)
            else { return }
            // Only a proven route with an unused counter earns a reply to its own address.
            if flow.accept(DirectLaneWire.counter(body.prefix(8))) {
                lastAuthenticated = .now
                // An eight-byte probe requests only an echo. An extra zero word
                // requests a cumulative receipt, sealed under the same flow key.
                var reply = Data(body.prefix(8))
                if body.count == 16 { reply.append(DirectLaneWire.counterBytes(nextExpected())) }
                flow.write(.serverKeepalive, reply, key: trafficKey)
            }
        case .clientHello:
            guard let body = DirectLaneWire.openHandshake(data, key: key), body.count == 16, !flow.ready,
                  DirectLaneWire.isPeerToPeer(flow.connection.currentPath),
                  !flow.greeted || flow.clientChallenge == body else { return }
            flow.clientChallenge = body
            if flow.serverChallenge.isEmpty { flow.serverChallenge = DirectLaneWire.challenge() }
            flow.write(.serverChallenge, body + flow.serverChallenge, key: key)
        case .clientProof:
            guard let body = DirectLaneWire.openHandshake(data, key: key), body.count == 32,
                  body == flow.clientChallenge + flow.serverChallenge else { return }
            if !flow.ready {
                guard DirectLaneWire.isPeerToPeer(flow.connection.currentPath) else { close(flow); return }
                // A changed client port may leave an old UDP flow at the listener.
                // Replace it only after proving the fresh server challenge.
                if let old = flows.first(where: { $0.ready }) { close(old) }
                flow.trafficKey = DirectLaneWire.trafficKey(from: key, challenges: body)
                flow.ready = true
                everJoined = true
                lastAuthenticated = .now
                flow.write(.serverReady, body, key: key)
            } else {
                // The ACK may have been lost. A repeated valid proof never resets counters.
                flow.write(.serverReady, body, key: key)
            }
        case .serverChallenge, .serverReady, .serverKeepalive:
            break
        }
    }
}
