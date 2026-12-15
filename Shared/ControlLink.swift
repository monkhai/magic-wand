import Foundation
import Network
import Security

struct BluetoothOffer: Codable {
    let service: UUID
    let psm: UInt16
    let key: Data
    var motionBatches: Bool? = nil
    var receiptVersion: UInt8? = nil
    var supportsRecovery: Bool? = nil
}

enum BluetoothRecoveryAction: String, Codable {
    case supported, retire, retired
}

/// The Mac's direct lane for this session: its Bonjour instance name and a fresh key.
struct DirectOffer: Codable {
    let service: UUID
    let key: Data
}

enum ControlMessage: Codable {
    /// The phone opens a session. The version is required: a hello without one does not decode.
    case hello(name: String, version: Int)
    case accepted(version: Int)
    case bluetoothOffer(BluetoothOffer)
    case bluetoothRecovery(BluetoothRecoveryAction, UUID)
    case directOffer(DirectOffer)
    /// From the phone: publish or withdraw the direct lane.
    case directLane(open: Bool)
    /// One numbered input, as the TLS session and the direct lane carry it.
    case input(UInt64, Data)
    case heartbeat
    case move(Double, Double)
    case scroll(Double, Double)
    case click(secondary: Bool)
    case drag(Bool)
    case text(String)
    case key(RemoteKey)

    var isInput: Bool {
        switch self {
        case .move, .scroll, .click, .drag, .text, .key: true
        default: false
        }
    }

    var isMotion: Bool {
        switch self {
        case .move, .scroll: true
        default: false
        }
    }

    /// Keep direction changes and the receiver's per-event range as ordering boundaries.
    func mergingMotion(_ next: Self) -> Self? {
        func sum(_ a: Double, _ b: Double) -> Double? {
            let value = a + b
            guard abs(value) <= 512, a * b >= 0 else { return nil }
            return value
        }
        switch (self, next) {
        case let (.move(x, y), .move(dx, dy)):
            guard let x = sum(x, dx), let y = sum(y, dy) else { return nil }
            return .move(x, y)
        case let (.scroll(x, y), .scroll(dx, dy)):
            guard let x = sum(x, dx), let y = sum(y, dy) else { return nil }
            return .scroll(x, y)
        default: return nil
        }
    }
}

enum RemoteKey: String, Codable, CaseIterable {
    case escape, tab, delete, enter, left, right, up, down
    case back, playPause
}

enum ControlLink {
    static let service = "_magicwand._tcp"
    /// Both apps are updated together. A peer that names another version, or none, is
    /// refused at the handshake. Builds before the version existed count as version 1.
    static let protocolVersion = 4
    private static let maxPayload = 4096
    // Ordered frames prefix an original input payload with a tag and a sequence number.
    private static let sequenceHeaderSize = 9
    private static let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!

    static func parameters(key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, suite)
        MagicWandAddTLSKey(options, key)
        // A resumed session skips the key exchange: a peer that proved the key once would
        // be let in once more without it.
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 3
        return NWParameters(tls: tls, tcp: tcp)
    }

    /// The Bonjour daemon restarted. A browser or listener that failed this way is dead,
    /// and a new one works again shortly.
    static func bonjourRestarted(_ error: NWError) -> Bool {
        if case let .dns(code) = error { return code == DNSServiceErrorType(kDNSServiceErr_DefunctConnection) }
        return false
    }

    static func isAuthenticated(_ connection: NWConnection) -> Bool {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition)
            as? NWProtocolTLS.Metadata else { return false }
        return sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata.securityProtocolMetadata) == suite
    }

    static func send(_ message: ControlMessage, to connection: NWConnection) {
        guard let payload = encode(message) else { return }
        sendPayload(payload, to: connection) { _ in }
    }

    static func encode(_ message: ControlMessage) -> Data? {
        if case let .input(sequence, body) = message {
            guard !body.isEmpty, body.count <= maxPayload else { return nil }
            var payload = Data([0])
            var id = sequence.bigEndian
            withUnsafeBytes(of: &id) { payload.append(contentsOf: $0) }
            payload.append(body)
            return payload
        }
        guard let data = try? JSONEncoder().encode(message), data.count <= maxPayload else { return nil }
        return data
    }

    static func decode(_ payload: Data) -> ControlMessage? {
        if payload.first == 0 {
            guard payload.count > sequenceHeaderSize, payload.count <= maxPayload + sequenceHeaderSize else { return nil }
            let sequence = payload.dropFirst().prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            return .input(sequence, Data(payload.dropFirst(sequenceHeaderSize)))
        }
        guard payload.count <= maxPayload else { return nil }
        return try? JSONDecoder().decode(ControlMessage.self, from: payload)
    }

    /// One payload as the control connection carries it: a four-byte length, then the payload.
    static func frame(_ payload: Data) -> Data {
        var length = UInt32(payload.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(payload)
        return frame
    }

    static func sendPayload(_ payload: Data, to connection: NWConnection, completion: @escaping (NWError?) -> Void) {
        connection.send(content: frame(payload), completion: .contentProcessed(completion))
    }

    static func receive(from connection: NWConnection, completion: @escaping (ControlMessage?) -> Void) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { header, _, _, error in
            guard error == nil, let header, header.count == 4 else {
                completion(nil)
                return
            }
            let length = header.reduce(0) { ($0 << 8) | Int($1) }
            guard (1...(maxPayload + sequenceHeaderSize)).contains(length) else {
                completion(nil)
                return
            }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
                guard error == nil, let data, data.count == length else {
                    completion(nil)
                    return
                }
                completion(decode(data))
            }
        }
    }
}
