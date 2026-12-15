import Foundation

// From the repository root, using the same TLS shim as the product
// (product/Checks/run.sh builds and runs all four checks):
// mkdir -p .build/checks
// xcrun clang -fobjc-arc -c product/Shared/TLSKey.m -o .build/checks/TLSKey.o
// xcrun swiftc -swift-version 5 -import-objc-header product/Shared/TLSKey.h product/Shared/{ControlLink,InputMotionBatch}.swift product/Phone/MotionSender.swift product/Mac/OrderedInput.swift product/Checks/InputOrderingChecks.swift .build/checks/TLSKey.o -o .build/checks/InputOrderingChecks
// .build/checks/InputOrderingChecks
@main enum InputOrderingChecks {
    /// The handshake as builds before the protocol version sent it.
    private enum UnversionedHandshake: Codable {
        case hello(String, orderedInput: Bool? = nil, directInput: Bool? = nil)
        case accepted(orderedInput: Bool? = nil, directInput: Bool? = nil)
    }

    static func main() throws {
        let coordinates = [0.0, -0.25, 127.99609375, -130.25, Double(Float.pi), Double.pi, 0.1, 1e200]
        for x in coordinates {
            for y in coordinates {
                let motion = InputMotionBatch.sample(.move(x, y))!
                let scroll = InputMotionBatch.sample(.scroll(-x, -y))!
                let batch = InputMotionBatch.encode(first: 7, samples: [motion, scroll])
                guard let unpacked = InputMotionBatch.decode(batch), unpacked.count == 2,
                      unpacked[0].0 == 7, case .move(x, y) = unpacked[0].1,
                      unpacked[1].0 == 8, case let .scroll(a, b) = unpacked[1].1, a == -x, b == -y,
                      InputMotionBatch.decode(batch.dropLast()) == nil,
                      InputMotionBatch.decode(batch + Data([0])) == nil else { fatalError("Motion batch round trip") }
            }
        }
        let rate = BluetoothMotionSender()
        var writes = [Data]()
        var blocked = false
        func submit(_ data: Data) -> Bool {
            if !blocked { writes.append(data) }
            return !blocked
        }
        let original = Data([0, 4])
        func copy(_ id: UInt64, _ message: ControlMessage) -> Bool {
            rate.send(message, id: id, original: original, now: id * 8_333_333, write: submit)
        }
        precondition(copy(0, .move(1, 0)) && !copy(1, .move(2, 0)) && copy(2, .move(3, 0)))
        precondition(InputMotionBatch.decode(writes[1])?.map(\.0) == [1, 2])
        blocked = true
        for id in UInt64(3)...9 { precondition(!copy(id, .scroll(1, 1))) }
        blocked = false
        precondition(copy(10, .scroll(0, 2)))
        precondition(InputMotionBatch.decode(writes.last!)?.map(\.0) == Array(UInt64(3)...10))
        precondition(!copy(11, .move(2, 0)) && copy(12, .click(secondary: false)))
        precondition(InputMotionBatch.decode(writes[writes.count - 2])?.first?.0 == 11 && writes.last == original)
        let congested = BluetoothMotionSender()
        for id in UInt64(0)..<20 {
            precondition(!congested.send(.move(Double.pi, -Double.pi), id: id, original: original, now: id) { _ in false })
        }
        var recovered = [UInt64]()
        congested.finishMotion(now: 20) { data in
            recovered = InputMotionBatch.decode(data)!.map(\.0)
            return true
        }
        precondition(recovered == Array(UInt64(8)..<20))
        // Both messages carry the version, and one from another version still decodes so
        // that the receiver can compare it and refuse.
        let version = ControlLink.protocolVersion
        let currentHello = ControlLink.encode(.hello(name: "phone", version: version))!
        guard case .hello("phone", version)? = ControlLink.decode(currentHello),
              case .accepted(version)? = ControlLink.decode(ControlLink.encode(.accepted(version: version))!),
              case let .hello("phone", other)? = ControlLink.decode(ControlLink.encode(.hello(name: "phone", version: version + 1))!),
              other != version
        else { fatalError("The handshake must carry the protocol version") }
        // A build without the version cannot start a session in either direction.
        let coder = JSONEncoder()
        for old in [UnversionedHandshake.hello("old phone"), .hello("old phone", orderedInput: true, directInput: true),
                    .accepted(), .accepted(orderedInput: true, directInput: true)] {
            let wire = try coder.encode(old)
            precondition(ControlLink.decode(wire) == nil, "A peer without a version must be refused")
        }
        precondition(ControlLink.decode(Data(#"{"hello":{"name":"phone"}}"#.utf8)) == nil)
        precondition(ControlLink.decode(Data(#"{"accepted":{}}"#.utf8)) == nil)
        precondition((try? JSONDecoder().decode(UnversionedHandshake.self, from: currentHello)) == nil,
                     "An unversioned Mac must not read the current hello")

        let order = OrderedInput()
        var events = [Int]()
        func accept(_ id: UInt64, _ value: Int, reliable: Bool) -> Bool {
            let body = ControlLink.encode(.move(Double(value), 0))!
            let wire = ControlLink.encode(.input(id, body))!
            guard case let .input(i, b)? = ControlLink.decode(wire), i == id, b == body else { return false }
            return order.receive(id, body: b, reliable: reliable) { message in
                guard case let .move(x, _) = message else { fatalError("Unexpected input") }
                events.append(Int(x))
            }
        }
        precondition(accept(2, 2, reliable: false) && events.isEmpty)
        precondition(accept(0, 0, reliable: false) && events == [0])
        precondition(accept(0, 0, reliable: true) && events == [0])
        precondition(accept(1, 1, reliable: true) && events == [0, 1, 2])
        precondition(accept(2, 2, reliable: true) && events == [0, 1, 2])
        precondition(accept(3 + 256, 8, reliable: false) && events.count == 3)
        precondition(!accept(4, 4, reliable: true))
        precondition(accept(3, 3, reliable: true) && events == [0, 1, 2, 3])
        precondition(!order.receive(4, body: currentHello, reliable: false) { _ in fatalError("Control injection") })
        precondition(ControlLink.decode(Data([0, 1])) == nil)
        let maxBody = Data(repeating: 0x61, count: 4096)
        guard case let .input(73, received)? = ControlLink.decode(ControlLink.encode(.input(73, maxBody))!),
              received == maxBody, ControlLink.encode(.input(73, maxBody + Data([0]))) == nil
        else { fatalError("Legacy payload size changed") }
        print("Passed version handshake, unversioned-peer refusal, ordered duplicates, optional loss, bounds, control rejection and full-size payloads")
    }
}
