import CoreBluetooth
import CryptoKit
import Foundation

// This companion lane is scoped to one authenticated TLS session. Only TLS carries
// the random offer key. Service advertisements identify connection candidates.
@MainActor
final class InputBluetooth: NSObject, @preconcurrency CBPeripheralManagerDelegate,
                            @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    var onOffer: ((BluetoothOffer) -> Void)?
    var onFrame: ((Data) -> Void)?

    private var publisher: CBPeripheralManager?
    private var central: CBCentralManager?
    private var peer: CBPeripheral?
    private var retirement: (manager: CBCentralManager, peer: CBPeripheral, done: () -> Void)?
    private var service: CBUUID?
    private var key: SymmetricKey?
    private var port: CBL2CAPPSM?
    private var advertising = false
    private var offerSent = false
    private var timer: DispatchWorkItem?
    private var active: InputBluetoothPipe?
    private var pipes: [InputBluetoothPipe] = []
    private var retryDelay: Double = 1

    // Only this TLS session's explicit retirement carries the hint into one replacement offer.
    struct RetiredPeer {
        fileprivate let identifier: UUID
        fileprivate let service: CBUUID
        fileprivate let keyDigest: SHA256.Digest

        fileprivate func accepts(_ offer: BluetoothOffer) -> Bool {
            CBUUID(nsuuid: offer.service) != service && SHA256.hash(data: offer.key) != keyDigest
        }
    }

    private var rejoinIdentifier: UUID?
    private var connectingKnownPeer = false

    var authenticatedPeerForRetirement: RetiredPeer? {
        guard active != nil, let peer, let service, let key else { return nil }
        return RetiredPeer(identifier: peer.identifier, service: service,
                           keyDigest: key.withUnsafeBytes { SHA256.hash(data: Data($0)) })
    }

    var isReady: Bool { active != nil }

    func publish() {
        stop()
        publisher = CBPeripheralManager(delegate: self, queue: .main)
    }

    @discardableResult
    func join(_ offer: BluetoothOffer, rejoining retired: RetiredPeer? = nil) -> Bool {
        guard offer.receiptVersion == InputBluetoothCipher.version, offer.psm != 0, offer.key.count == 32,
              retired?.accepts(offer) != false else { return false }
        stop()
        rejoinIdentifier = retired?.identifier
        service = CBUUID(nsuuid: offer.service)
        key = SymmetricKey(data: offer.key)
        port = offer.psm
        central = CBCentralManager(delegate: self, queue: .main)
        return true
    }

    @discardableResult
    func send(_ frame: Data) -> Bool {
        active?.send(frame) ?? false
    }

    /// Release this app's central connection before acknowledging a replacement offer.
    func retire(_ done: @escaping () -> Void) {
        guard retirement == nil else { return }
        guard let central, central.state == .poweredOn, let peer, peer.state != .disconnected else {
            stop()
            done()
            return
        }
        retirement = (central, peer, done)
        self.central = nil
        self.peer = nil
        peer.delegate = nil
        central.stopScan()
        closePipes()
        later(2) { [weak self, weak central] in
            guard let self, let central else { return }
            self.finishRetirement(of: central)
        }
        central.cancelPeripheralConnection(peer)
    }

    private func finishRetirement(of manager: CBCentralManager) {
        guard let retirement, retirement.manager === manager else { return }
        stop()
        retirement.done()
    }

    func stop() {
        rejoinIdentifier = nil
        connectingKnownPeer = false
        timer?.cancel()
        timer = nil
        retirement?.manager.delegate = nil
        retirement = nil
        if let central, central.state == .poweredOn {
            central.stopScan()
            if let peer { central.cancelPeripheralConnection(peer) }
        }
        peer?.delegate = nil
        peer = nil
        central?.delegate = nil
        central = nil
        if let publisher, publisher.state == .poweredOn {
            publisher.stopAdvertising()
            if let port { publisher.unpublishL2CAPChannel(port) }
            publisher.removeAllServices()
        }
        publisher?.delegate = nil
        publisher = nil
        closePipes()
        service = nil
        key = nil
        port = nil
        advertising = false
        offerSent = false
        retryDelay = 1
    }

    private func closePipes() {
        active = nil
        for pipe in pipes { pipe.close() }
        pipes.removeAll()
    }

    private func later(_ seconds: Double, _ action: @escaping @MainActor () -> Void) {
        timer?.cancel()
        let item = DispatchWorkItem { action() }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private var advertisedName: String {
        "MW-" + (service?.uuidString.prefix(6) ?? "")
    }

    func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        guard manager === publisher else { return }
        if manager.state != .poweredOn {
            closePipes()
            service = nil
            key = nil
            port = nil
            advertising = false
            offerSent = false
            return
        }
        guard service == nil else { return }
        let id = CBUUID(nsuuid: UUID())
        service = id
        key = SymmetricKey(size: .bits256)
        let entry = CBMutableService(type: id, primary: true)
        entry.characteristics = [CBMutableCharacteristic(
            type: CBUUID(string: "4A25DC33-6266-4918-AE61-F8CCE990BC1D"), properties: [.read],
            value: Data([1]), permissions: [.readable])]
        manager.add(entry)
        // The app authenticates and encrypts both directions, without system pairing.
        manager.publishL2CAPChannel(withEncryption: false)
    }

    func peripheralManager(_ manager: CBPeripheralManager, didAdd entry: CBService, error: Error?) {
        guard manager === publisher, manager.state == .poweredOn, entry.uuid == service else { return }
        guard error == nil else { stop(); return }
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [entry.uuid],
                                  CBAdvertisementDataLocalNameKey: advertisedName])
    }

    func peripheralManagerDidStartAdvertising(_ manager: CBPeripheralManager, error: Error?) {
        guard manager === publisher, manager.state == .poweredOn else { return }
        guard error == nil else { stop(); return }
        advertising = true
        offerIfReady()
    }

    func peripheralManager(_ manager: CBPeripheralManager, didPublishL2CAPChannel psm: CBL2CAPPSM,
                           error: Error?) {
        guard manager === publisher, manager.state == .poweredOn else { return }
        guard error == nil, psm != 0 else { stop(); return }
        port = psm
        offerIfReady()
    }

    private func offerIfReady() {
        guard !offerSent, advertising, let service, let id = UUID(uuidString: service.uuidString),
              let port, let key else { return }
        offerSent = true
        onOffer?(BluetoothOffer(service: id, psm: port, key: key.withUnsafeBytes { Data($0) },
                                receiptVersion: InputBluetoothCipher.version))
    }

    func peripheralManager(_ manager: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let channel else { return }
        guard manager === publisher, error == nil, offerSent, channel.psm == port,
              active == nil, pipes.count < 3, let key else {
            channel.inputStream?.close()
            channel.outputStream?.close()
            return
        }
        attach(channel, key: key, isServer: true)
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        if manager === retirement?.manager, manager.state != .poweredOn {
            finishRetirement(of: manager)
            return
        }
        guard manager === central else { return }
        if manager.state == .poweredOn {
            if peer == nil { scan() }
        } else {
            connectingKnownPeer = false
            timer?.cancel()
            peer?.delegate = nil
            peer = nil
            closePipes()
        }
    }

    private func scan() {
        guard let central, central.state == .poweredOn, peer == nil else { return }
        if let identifier = rejoinIdentifier {
            rejoinIdentifier = nil
            let candidates = central.retrievePeripherals(withIdentifiers: [identifier])
            if let candidate = candidates.first(where: { $0.identifier == identifier && $0.state != .disconnecting }) {
                connectingKnownPeer = true
                peer = candidate
                candidate.delegate = self
                central.connect(candidate)
                limitKnownPeerAttempt(to: 1.5)
                return
            }
        }
        central.scanForPeripherals(withServices: nil)
        later(8) { [weak self] in self?.retry() }
    }

    private func limitKnownPeerAttempt(to seconds: Double) {
        guard connectingKnownPeer else { return }
        later(seconds) { [weak self] in
            guard let self, self.connectingKnownPeer else { return }
            self.retry()
        }
    }

    private func retry() {
        guard let central, central.state == .poweredOn else { return }
        timer?.cancel()
        central.stopScan()
        let oldPeer = peer
        peer = nil
        oldPeer?.delegate = nil
        if let oldPeer { central.cancelPeripheralConnection(oldPeer) }
        closePipes()
        if connectingKnownPeer {
            // Retire the delegate too. A delayed disconnect from this attempt must not cancel the scan.
            connectingKnownPeer = false
            central.delegate = nil
            self.central = CBCentralManager(delegate: self, queue: .main)
            return
        }
        later(retryDelay) { [weak self] in self?.scan() }
        retryDelay = min(retryDelay * 2, 15)
    }

    func centralManager(_ manager: CBCentralManager, didDiscover candidate: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        guard manager === central, peer == nil, let service else { return }
        let ids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard ids.contains(service) || name == advertisedName else { return }
        manager.stopScan()
        peer = candidate
        candidate.delegate = self
        manager.connect(candidate)
        later(8) { [weak self] in self?.retry() }
    }

    func centralManager(_ manager: CBCentralManager, didConnect candidate: CBPeripheral) {
        guard manager === central, candidate === peer, let port else { return }
        limitKnownPeerAttempt(to: 0.65)
        candidate.openL2CAPChannel(port)
    }

    func centralManager(_ manager: CBCentralManager, didFailToConnect candidate: CBPeripheral, error: Error?) {
        connectionEnded(on: manager, peer: candidate)
    }

    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral candidate: CBPeripheral,
                        error: Error?) {
        connectionEnded(on: manager, peer: candidate)
    }

    private func connectionEnded(on manager: CBCentralManager, peer candidate: CBPeripheral) {
        if manager === retirement?.manager, candidate === retirement?.peer {
            finishRetirement(of: manager)
            return
        }
        if manager === central, candidate === peer { retry() }
    }

    func peripheral(_ candidate: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard candidate === peer, pipes.isEmpty else {
            channel?.inputStream?.close()
            channel?.outputStream?.close()
            return
        }
        guard let channel, error == nil, channel.psm == port, let key else {
            channel?.inputStream?.close()
            channel?.outputStream?.close()
            retry()
            return
        }
        timer?.cancel()
        limitKnownPeerAttempt(to: 0.65)
        attach(channel, key: key, isServer: false)
    }

    private func attach(_ channel: CBL2CAPChannel, key: SymmetricKey, isServer: Bool) {
        guard let input = channel.inputStream, let output = channel.outputStream else {
            channel.inputStream?.close()
            channel.outputStream?.close()
            if !isServer { retry() }
            return
        }
        let pipe = InputBluetoothPipe(input: input, output: output, key: key, isServer: isServer, channel: channel)
        pipes.append(pipe)
        pipe.ready = { [weak self, weak pipe] in
            guard let self, let pipe, self.pipes.contains(where: { $0 === pipe }) else { return }
            if self.connectingKnownPeer {
                self.timer?.cancel()
                self.connectingKnownPeer = false
            }
            self.active = pipe
            for other in self.pipes where other !== pipe { other.close() }
            self.pipes = [pipe]
            if isServer, let device = channel.peer as? CBCentral {
                self.publisher?.setDesiredConnectionLatency(.low, for: device)
            }
            self.retryDelay = 1
        }
        pipe.receive = { [weak self, weak pipe] frame in
            guard let self, let pipe, self.active === pipe else { return }
            self.onFrame?(frame)
        }
        pipe.failed = { [weak self, weak pipe] error in
            guard let self, let pipe, self.pipes.contains(where: { $0 === pipe }) else { return }
            self.pipes.removeAll { $0 === pipe }
            if self.active === pipe { self.active = nil }
            if !isServer {
                if error as? InputBluetoothCipher.Invalid == .legacyVersion { self.stop() }
                else { self.retry() }
            }
        }
        pipe.start()
    }
}

// Handshake records use the per-offer key and fresh random nonces. Each channel's
// two random challenges derive independent traffic keys for the two directions.
final class InputBluetoothCipher {
    static let version: UInt8 = 2
    static let maxPayload = 4096 + 9
    static let trafficOverhead = 1 + 16
    static let maxRecord = maxPayload + trafficOverhead
    private static let domain = Data([0x4d, 0x57, version])
    private enum Kind: UInt8 { case challenge = 0x21, clientProof, serverProof, data, receipt }
    private enum Phase { case challenge, clientProof, serverProof, ready }
    enum Action { case reply(Data), proved(Data?), data(Data), receipt(UInt64) }
    enum Invalid: Error { case record, legacyVersion }

    private let isServer: Bool
    private let master: SymmetricKey
    private let challenge = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    private var phase: Phase
    private var txKey: SymmetricKey?
    private var rxKey: SymmetricKey?
    private var txCounter: UInt64 = 0
    private var rxCounter: UInt64 = 0

    init(key: SymmetricKey, isServer: Bool) {
        self.isServer = isServer
        master = key
        phase = isServer ? .clientProof : .challenge
    }

    func opening() throws -> Data? {
        isServer ? try handshake(.challenge, challenge) : nil
    }

    private func handshake(_ kind: Kind, _ content: Data) throws -> Data {
        let box = try ChaChaPoly.seal(content, using: master, authenticating: Self.domain + [kind.rawValue])
        return Data([kind.rawValue]) + box.combined
    }

    private func deriveKeys(server: Data, client: Data) {
        func derive(toServer: Bool) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: master, salt: server + client,
                                   info: Self.domain + [toServer ? 1 : 0], outputByteCount: 32)
        }
        txKey = derive(toServer: !isServer)
        rxKey = derive(toServer: isServer)
    }

    private func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        let tail = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        return try ChaChaPoly.Nonce(data: Data(repeating: 0, count: 4) + tail)
    }

    private func traffic(_ kind: Kind, _ content: Data) throws -> Data {
        guard phase == .ready, let txKey, txCounter < .max else { throw Invalid.record }
        let box = try ChaChaPoly.seal(content, using: txKey, nonce: nonce(txCounter),
                                      authenticating: Self.domain + [kind.rawValue])
        txCounter += 1
        return Data([kind.rawValue]) + box.ciphertext + box.tag
    }

    func pack(_ payload: Data) throws -> Data {
        guard payload.count <= Self.maxPayload else { throw Invalid.record }
        return try traffic(.data, payload)
    }

    func packReceipt(_ count: UInt64) throws -> Data {
        guard count > 0 else { throw Invalid.record }
        let bytes = withUnsafeBytes(of: count.bigEndian) { Data($0) }
        return try traffic(.receipt, Data(bytes.drop(while: { $0 == 0 })))
    }

    func unpack(_ record: Data) throws -> Action {
        guard let byte = record.first else { throw Invalid.record }
        // Recognize only an authenticated v1 opening. The optional lane can then
        // stop immediately while this session's reliable TLS transport continues.
        if phase == .challenge, byte == 1, record.count == 45 {
            let box = try ChaChaPoly.SealedBox(combined: record.dropFirst())
            _ = try ChaChaPoly.open(box, using: master, authenticating: Data([0x4d, 0x57, 1, 1]))
            throw Invalid.legacyVersion
        }
        guard let kind = Kind(rawValue: byte) else { throw Invalid.record }
        if phase == .ready {
            guard kind == .data || kind == .receipt, let rxKey, rxCounter < .max,
                  (Self.trafficOverhead...Self.maxRecord).contains(record.count) else { throw Invalid.record }
            let box = try ChaChaPoly.SealedBox(nonce: nonce(rxCounter), ciphertext: record.dropFirst().dropLast(16),
                                               tag: record.suffix(16))
            let plain = try ChaChaPoly.open(box, using: rxKey, authenticating: Self.domain + [byte])
            rxCounter += 1
            if kind == .data { return .data(plain) }
            guard (1...8).contains(plain.count), plain.first != 0 else { throw Invalid.record }
            return .receipt(plain.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) })
        }
        let expected: Kind
        switch phase {
        case .challenge: expected = .challenge
        case .clientProof: expected = .clientProof
        case .serverProof: expected = .serverProof
        case .ready: throw Invalid.record
        }
        guard kind == expected, record.count == 29 + (kind == .clientProof ? 32 : 16) else { throw Invalid.record }
        let box = try ChaChaPoly.SealedBox(combined: record.dropFirst())
        let plain = try ChaChaPoly.open(box, using: master, authenticating: Self.domain + [byte])
        switch kind {
        case .challenge:
            deriveKeys(server: plain, client: challenge)
            phase = .serverProof
            return .reply(try handshake(.clientProof, plain + challenge))
        case .clientProof:
            guard plain.prefix(16) == challenge else { throw Invalid.record }
            let client = Data(plain.suffix(16))
            deriveKeys(server: challenge, client: client)
            phase = .ready
            return .proved(try handshake(.serverProof, client))
        case .serverProof:
            guard plain == challenge else { throw Invalid.record }
            phase = .ready
            return .proved(nil)
        case .data, .receipt: throw Invalid.record
        }
    }
}

// The writer can empty into the OS long before the Mac reads. Count each data
// record against this window until an authenticated cumulative receipt arrives.
struct InputBluetoothCredit {
    static let recordLimit = 4
    static let byteLimit = 512
    static let timeoutNs: UInt64 = 1_000_000_000
    private var outstanding: [(bytes: Int, time: UInt64)] = []
    private var bytes = 0
    private(set) var submitted: UInt64 = 0
    private(set) var confirmed: UInt64 = 0

    var deadline: UInt64? { outstanding.first.map { $0.time + Self.timeoutNs } }

    mutating func reserve(bytes size: Int, now: UInt64) -> Bool {
        guard size > 0, submitted < .max, outstanding.count < Self.recordLimit,
              (outstanding.isEmpty || bytes + size <= Self.byteLimit),
              deadline.map({ now < $0 }) ?? true else { return false }
        outstanding.append((size, now))
        bytes += size
        submitted += 1
        return true
    }

    mutating func acknowledge(_ count: UInt64) throws {
        guard count >= confirmed, count <= submitted else { throw InputBluetoothCipher.Invalid.record }
        let advance = Int(count - confirmed)
        for record in outstanding.prefix(advance) { bytes -= record.bytes }
        outstanding.removeFirst(advance)
        confirmed = count
    }
}

@MainActor
final class InputBluetoothPipe: NSObject, @preconcurrency StreamDelegate {
    var ready: (() -> Void)?
    var receive: ((Data) -> Void)?
    var failed: ((Error?) -> Void)?
    // Retain the Core Bluetooth channel for the lifetime of its Foundation streams.
    private let channel: CBL2CAPChannel?
    private let input: InputStream
    private let output: OutputStream
    private let cipher: InputBluetoothCipher
    private var timeout: DispatchWorkItem?
    private var credit = InputBluetoothCredit()
    private var received: UInt64 = 0
    private var receipted: UInt64 = 0
    private var partial = Data()
    private var pending = Data()
    private var closed = false

    init(input: InputStream, output: OutputStream, key: SymmetricKey, isServer: Bool, channel: CBL2CAPChannel? = nil) {
        self.channel = channel
        self.input = input
        self.output = output
        cipher = InputBluetoothCipher(key: key, isServer: isServer)
    }

    func start() {
        let work = DispatchWorkItem { [weak self] in self?.fail() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
        for stream in [input as Stream, output as Stream] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .common)
            stream.open()
        }
        do { if let hello = try cipher.opening() { try queue(hello) } } catch { fail(error) }
    }

    func close() {
        guard !closed else { return }
        closed = true
        timeout?.cancel()
        for stream in [input as Stream, output as Stream] {
            stream.delegate = nil
            stream.remove(from: .main, forMode: .common)
            stream.close()
        }
        partial.removeAll()
        pending.removeAll()
    }

    private func fail(_ error: Error? = nil) {
        guard !closed else { return }
        close()
        failed?(error)
    }

    private func armReceiptTimeout() {
        timeout?.cancel()
        timeout = nil
        guard let deadline = credit.deadline else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.credit.deadline == deadline else { return }
            self.fail()
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: deadline), execute: work)
    }

    func send(_ frame: Data) -> Bool {
        guard !closed, frame.count <= InputBluetoothCipher.maxPayload else { return false }
        do {
            try flush()
            let previous = credit.deadline
            guard pending.isEmpty,
                  credit.reserve(bytes: frame.count + InputBluetoothCipher.trafficOverhead + 2,
                                 now: DispatchTime.now().uptimeNanoseconds) else { return false }
            try queue(cipher.pack(frame))
            if previous == nil { armReceiptTimeout() }
            return true
        } catch {
            fail(error)
            return false
        }
    }

    private func framed(_ record: Data) -> Data {
        withUnsafeBytes(of: UInt16(record.count).bigEndian) { Data($0) } + record
    }

    private func queue(_ record: Data) throws {
        guard pending.isEmpty else { throw InputBluetoothCipher.Invalid.record }
        pending = framed(record)
        try flush()
    }

    private func flush() throws {
        while output.hasSpaceAvailable {
            if pending.isEmpty {
                guard received > receipted else { return }
                pending = framed(try cipher.packReceipt(received))
                receipted = received
            }
            let n = pending.withUnsafeBytes {
                output.write($0.bindMemory(to: UInt8.self).baseAddress!, maxLength: $0.count)
            }
            guard n >= 0 else { throw output.streamError ?? InputBluetoothCipher.Invalid.record }
            if n == 0 { return }
            pending.removeFirst(n)
        }
    }

    func stream(_ stream: Stream, handle event: Stream.Event) {
        guard !closed else { return }
        do {
            switch event {
            case .hasSpaceAvailable: try flush()
            case .hasBytesAvailable: try read()
            case .errorOccurred, .endEncountered: fail()
            default: break
            }
        } catch { fail(error) }
    }

    private func read() throws {
        var buffer = [UInt8](repeating: 0, count: 2048)
        while !closed && input.hasBytesAvailable {
            let n = input.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { throw input.streamError ?? InputBluetoothCipher.Invalid.record }
            partial.append(contentsOf: buffer.prefix(n))
            while !closed && partial.count >= 2 {
                let length = partial.prefix(2).reduce(0) { ($0 << 8) | Int($1) }
                guard (InputBluetoothCipher.trafficOverhead...InputBluetoothCipher.maxRecord).contains(length) else {
                    throw InputBluetoothCipher.Invalid.record
                }
                guard partial.count >= 2 + length else { break }
                let record = Data(partial.dropFirst(2).prefix(length))
                partial.removeFirst(2 + length)
                switch try cipher.unpack(record) {
                case let .reply(response): try queue(response)
                case let .proved(response):
                    if let response { try queue(response) }
                    timeout?.cancel()
                    timeout = nil
                    ready?()
                case let .data(frame):
                    guard received < UInt64.max else { throw InputBluetoothCipher.Invalid.record }
                    received += 1
                    receive?(frame)
                case let .receipt(count):
                    try credit.acknowledge(count)
                    armReceiptTimeout()
                }
            }
        }
        if !closed { try flush() }
    }
}
