import CryptoKit
import Foundation

// From the repository root, using the same TLS shim as the product
// (product/Checks/run.sh builds and runs all four checks):
// mkdir -p .build/checks
// xcrun clang -fobjc-arc -c product/Shared/TLSKey.m -o .build/checks/TLSKey.o
// xcrun swiftc -swift-version 5 -import-objc-header product/Shared/TLSKey.h product/Shared/{ControlLink,InputBluetooth}.swift product/Checks/BluetoothCreditChecks.swift .build/checks/TLSKey.o -o .build/checks/BluetoothCreditChecks
// .build/checks/BluetoothCreditChecks
@main enum BluetoothCreditChecks {
    private static func rejects(_ f: () throws -> Void) {
        do { try f(); fatalError("Expected rejection") } catch {}
    }

    private static func session(_ key: SymmetricKey) throws -> (InputBluetoothCipher, InputBluetoothCipher) {
        let client = InputBluetoothCipher(key: key, isServer: false)
        let server = InputBluetoothCipher(key: key, isServer: true)
        let hello = try server.opening()!
        guard case let .reply(proof) = try client.unpack(hello),
              case let .proved(answer?) = try server.unpack(proof),
              case .proved(nil) = try client.unpack(answer) else { fatalError("Handshake") }
        return (client, server)
    }

    private static func wire() throws {
        let key = SymmetricKey(size: .bits256)
        let (phone, mac) = try session(key)
        let empty = try phone.pack(Data())
        precondition(empty.count == 17)
        guard case let .data(body) = try mac.unpack(empty), body.isEmpty else { fatalError("Empty data") }
        rejects { _ = try mac.unpack(empty) }

        let full = Data(repeating: 0xff, count: InputBluetoothCipher.maxPayload)
        let record = try phone.pack(full)
        precondition(record.count == full.count + 17)
        rejects { _ = try phone.unpack(record) }  // Direction reflection.
        var damaged = record
        damaged[damaged.count - 1] ^= 1
        rejects { _ = try mac.unpack(damaged) }
        var retyped = record
        retyped[0] = 0x25
        rejects { _ = try mac.unpack(retyped) }
        guard case let .data(decoded) = try mac.unpack(record), decoded == full else { fatalError("Full frame") }
        rejects { _ = try phone.pack(full + Data([0])) }

        for n: UInt64 in [1, 255, 256, 768, UInt64.max] {
            let ack = try mac.packReceipt(n)
            guard case .receipt(n) = try phone.unpack(ack) else { fatalError("Cumulative receipt") }
            rejects { _ = try phone.unpack(ack) }
        }
        let fresh = try session(key)
        rejects { _ = try fresh.1.unpack(record) }  // Same offer, new channel challenges.
        _ = try fresh.0.pack(Data([0]))             // Drop one record.
        let next = try fresh.0.pack(Data([1]))
        rejects { _ = try fresh.1.unpack(next) }
        let other = try session(SymmetricKey(size: .bits256))
        rejects { _ = try other.1.unpack(empty) }

        // A genuine v1 hello is recognized, and a forged one cannot disable the lane.
        let v1Hello = Data([1]) + (try ChaChaPoly.seal(Data(repeating: 42, count: 16), using: key,
                                authenticating: Data([0x4d, 0x57, 1, 1]))).combined
        let oldProbe = InputBluetoothCipher(key: key, isServer: false)
        do { _ = try oldProbe.unpack(v1Hello); fatalError("v1 hello accepted") }
        catch InputBluetoothCipher.Invalid.legacyVersion {}
        var forged = v1Hello
        forged[forged.count - 1] ^= 1
        do { _ = try oldProbe.unpack(forged); fatalError("Forged hello accepted") }
        catch InputBluetoothCipher.Invalid.legacyVersion { fatalError("Unauthenticated downgrade") }
        catch {}
        let oldData = Data([4]) + (try ChaChaPoly.seal(full, using: key)).combined
        rejects { _ = try mac.unpack(oldData) }
        struct LegacyOffer: Codable { let service: UUID; let psm: UInt16; let key: Data }
        let old = LegacyOffer(service: UUID(), psm: 43, key: Data(repeating: 0, count: 32))
        let oldOffer = try JSONDecoder().decode(BluetoothOffer.self, from: JSONEncoder().encode(old))
        precondition(oldOffer.receiptVersion == nil)
        let current = BluetoothOffer(service: old.service, psm: old.psm, key: old.key, receiptVersion: 2)
        let oldView = try JSONDecoder().decode(LegacyOffer.self, from: JSONEncoder().encode(current))
        precondition(oldView.service == old.service)
    }

    private static func credit() throws {
        var credit = InputBluetoothCredit()
        for i in 0..<4 { precondition(credit.reserve(bytes: 80, now: UInt64(i))) }
        for i in 4..<120 { precondition(!credit.reserve(bytes: 80, now: UInt64(i))) }
        precondition(credit.submitted == 4)
        try credit.acknowledge(2)
        let deadline = credit.deadline
        try credit.acknowledge(2)  // Duplicate watermark leaves oldest deadline and credit unchanged.
        precondition(credit.confirmed == 2 && credit.deadline == deadline)
        rejects { try credit.acknowledge(5) }
        rejects { try credit.acknowledge(1) }
        precondition(credit.reserve(bytes: 80, now: 200))
        precondition(!credit.reserve(bytes: 120, now: deadline!))
        try credit.acknowledge(5)
        precondition(credit.deadline == nil)
        let muchLater: UInt64 = 200_000_000_000
        precondition(credit.reserve(bytes: 4105 + 19, now: muchLater))
        precondition(!credit.reserve(bytes: 20, now: muchLater + 1))
        try credit.acknowledge(6)
        precondition(credit.reserve(bytes: 450, now: muchLater + 2))
        precondition(!credit.reserve(bytes: 80, now: muchLater + 3))
        var reconnected = InputBluetoothCredit()
        rejects { try reconnected.acknowledge(6) }
        precondition(reconnected.reserve(bytes: 80, now: muchLater))
    }

    @MainActor private static func until(_ note: String, _ condition: () -> Bool) {
        let limit = Date().addingTimeInterval(2)
        while !condition() {
            precondition(Date() < limit, "Timed out: " + note)
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
    }

    @MainActor private static func pipe() throws {
        func bound() -> (InputStream, OutputStream) {
            var r: InputStream?, w: OutputStream?
            Stream.getBoundStreams(withBufferSize: 128, inputStream: &r, outputStream: &w)
            return (r!, w!)
        }
        let up = bound(), down = bound(), key = SymmetricKey(size: .bits256)
        let phone = InputBluetoothPipe(input: down.0, output: up.1, key: key, isServer: false)
        let mac = InputBluetoothPipe(input: up.0, output: down.1, key: key, isServer: true)
        var ready = 0
        var fromPhone = [Data](), fromMac = [Data]()
        phone.ready = { ready += 1 }; mac.ready = { ready += 1 }
        phone.receive = { fromMac.append($0) }; mac.receive = { fromPhone.append($0) }
        phone.failed = { fatalError("Phone pipe failed: " + String(describing: $0)) }
        mac.failed = { fatalError("Mac pipe failed: " + String(describing: $0)) }
        phone.start(); mac.start()
        until("proofs") { ready == 2 }

        for i in UInt8(0)..<4 {
            precondition(phone.send(Data([i])) && mac.send(Data([i + 4])))
        }
        precondition(!phone.send(Data([8])) && !mac.send(Data([9])))
        until("both-way delivery") { fromPhone.count == 4 && fromMac.count == 4 }
        let full = Data(repeating: 0xa5, count: InputBluetoothCipher.maxPayload)
        until("receipt releases credit") { phone.send(full) }
        until("fragmented maximum payload") { fromPhone.last == full }
        precondition(fromPhone.dropLast() == [Data([0]), Data([1]), Data([2]), Data([3])])
        precondition(fromMac == [Data([4]), Data([5]), Data([6]), Data([7])])
        // A quiet, acknowledged channel survives the receipt timeout.
        RunLoop.main.run(until: Date().addingTimeInterval(1.1))
        precondition(phone.send(Data([77])))
        until("first input after idle") { fromPhone.last == Data([77]) }
        // Leave the output writable while the receiver stops consuming bytes.
        // Four kernel-accepted writes cannot release a single application credit.
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        up.0.remove(from: .main, forMode: .common)
        var timedOut = false
        phone.failed = { _ in timedOut = true }
        mac.failed = { _ in }
        for _ in 0..<4 { precondition(phone.send(Data([88]))) }
        precondition(!phone.send(Data([89])))
        until("unanswered records close the optional pipe") { timedOut }
        precondition(!phone.send(Data([90])))
        phone.close(); mac.close()
    }

    @MainActor static func main() throws {
        try wire()
        try credit()
        try pipe()
        print("PASS v2 proof, 17-byte authenticated envelope, replay/tamper/loss, legacy rejection, bounded receipt window, idle/reconnect and duplex stream receipts")
    }
}
