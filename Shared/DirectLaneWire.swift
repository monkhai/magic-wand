import CryptoKit
import Foundation
import Network

/// The direct lane's wire format, shared by the phone's client and the Mac's server.
///
/// The lane is an input-only supplement to a live, authenticated control session. The Mac
/// offers a fresh key over TLS, and each UDP flow proves possession of it before it can
/// carry numbered input. Every datagram is sealed, and its header is authenticated.
enum DirectLaneWire {
    static let serviceType = "_mwinput._udp"
    /// The lane runs only over the peer-to-peer Wi-Fi interface.
    static let interfaceName = "awdl0"

    static let maxDatagram = 1200
    // Header, ChaChaPoly nonce and tag, and the flow's replay counter.
    static let maxPayload = maxDatagram - headerSize - 28 - 8
    /// A flow holds at most this many unsent datagrams. One more is a lost copy.
    static let maxPendingWrites = 4

    // The authenticated type distinguishes the direction and purpose of every record.
    enum Kind: UInt8 {
        case clientHello = 1, serverChallenge, clientProof, serverReady, clientInput, clientKeepalive, serverKeepalive, trackedInput
    }

    /// "MW", format 1, route 2. Peer-to-peer is the only route, and its number is part of
    /// the authenticated header and of the traffic key. The record kind follows.
    private static let route: UInt8 = 2
    private static let prefix: [UInt8] = [0x4d, 0x57, 1, route]
    private static let headerSize = 5
    /// The largest handshake record: header, nonce and tag, and two challenges.
    private static let maxHandshake = headerSize + 28 + 32

    static func isPeerToPeer(_ path: NWPath?) -> Bool {
        guard let path else { return false }
        let scoped = [path.localEndpoint, path.remoteEndpoint].compactMap { endpoint -> String? in
            guard case let .hostPort(host, _)? = endpoint else { return nil }
            return host.interface?.name
        }
        let interfaces = scoped.isEmpty ? path.availableInterfaces.map(\.name) : scoped
        guard !interfaces.isEmpty else { return false }
        return interfaces.allSatisfy { $0 == interfaceName }
    }

    static func challenge() -> Data {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    /// The record kind of a datagram that has this lane's header and a plausible size.
    static func kind(of datagram: Data) -> Kind? {
        guard datagram.count >= 33, datagram.count <= maxDatagram, datagram.starts(with: prefix) else { return nil }
        return Kind(rawValue: datagram[datagram.startIndex + 4])
    }

    static func open(_ datagram: Data, key: SymmetricKey) -> Data? {
        guard let box = try? ChaChaPoly.SealedBox(combined: datagram.dropFirst(headerSize)) else { return nil }
        return try? ChaChaPoly.open(box, using: key, authenticating: datagram.prefix(headerSize))
    }

    /// Opens a handshake record, which is sealed with the offered key and is never long.
    static func openHandshake(_ datagram: Data, key: SymmetricKey) -> Data? {
        guard datagram.count <= maxHandshake else { return nil }
        return open(datagram, key: key)
    }

    static func seal(_ kind: Kind, _ body: Data, key: SymmetricKey) -> Data? {
        let header = Data(prefix + [kind.rawValue])
        guard let sealed = try? ChaChaPoly.seal(body, using: key, authenticating: header) else { return nil }
        let datagram = header + sealed.combined
        return datagram.count <= maxDatagram ? datagram : nil
    }

    /// The key for input and keepalives on one flow, bound to both of its challenges.
    static func trafficKey(from key: SymmetricKey, challenges: Data) -> SymmetricKey {
        var context = Data("MagicWand UDP client input v1".utf8)
        context.append(route)
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: challenges, info: context, outputByteCount: 32)
    }

    static func counterBytes(_ counter: UInt64) -> Data {
        var number = counter.bigEndian
        return withUnsafeBytes(of: &number) { Data($0) }
    }

    static func counter<Bytes: Sequence>(_ bytes: Bytes) -> UInt64 where Bytes.Element == UInt8 {
        bytes.reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
    }
}

/// One UDP flow of the lane and the handshake state both ends keep for it.
@MainActor
class DirectLaneFlow {
    let connection: NWConnection
    /// Empty on the server until the flow's first valid hello.
    var clientChallenge = Data()
    var serverChallenge = Data()
    var trafficKey: SymmetricKey?
    var ready = false
    private(set) var receiving = false
    private(set) var isOpen = true
    private var pendingWrites = 0

    var greeted: Bool { !clientChallenge.isEmpty }

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    /// Starts the connection on the main queue. `whenReceiving` runs once, when datagrams
    /// can flow; `onDatagram` for each one that arrives; `onEnded` when the connection
    /// fails or a receive does. Nothing is called after `close`.
    func start(whenReceiving began: @escaping () -> Void, onDatagram datagram: @escaping (Data) -> Void,
               onEnded ended: @escaping () -> Void) {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                switch state {
                case .ready where !self.receiving:
                    self.receiving = true
                    self.receive(datagram, ended)
                    began()
                case .failed, .cancelled:
                    ended()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func receive(_ deliver: @escaping (Data) -> Void, _ ended: @escaping () -> Void) {
        connection.receiveMessage { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                guard error == nil else {
                    ended()
                    return
                }
                if let data { deliver(data) }
                if self.isOpen { self.receive(deliver, ended) }
            }
        }
    }

    /// Seals and sends one record. False when the flow has not said hello, its queue is
    /// full, or the record does not fit.
    @discardableResult
    func write(_ kind: DirectLaneWire.Kind, _ body: Data, key: SymmetricKey) -> Bool {
        guard greeted, pendingWrites < DirectLaneWire.maxPendingWrites else { return false }
        guard let datagram = DirectLaneWire.seal(kind, body, key: key) else { return false }
        let mtu = connection.maximumDatagramSize
        guard mtu == 0 || datagram.count <= mtu else { return false }
        pendingWrites += 1
        connection.send(content: datagram, completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated {
                // A refused datagram is a lost copy. Only missing echoes mean the route is gone.
                self?.pendingWrites -= 1
            }
        })
        return true
    }

    func close() {
        isOpen = false
        connection.cancel()
    }
}
