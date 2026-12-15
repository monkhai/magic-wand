import CryptoKit
import Foundation

@main enum DirectMotionChecks {
    static func main() {
        var history = DirectMotionHistory()
        let key = SymmetricKey(size: .bits256)
        let original = Data([0, 1])
        let moves = (0..<9).map { ControlMessage.move(Double($0), .pi) }
        let frames = moves.enumerated().map { index, move in
            let id = UInt64(index)
            let payload = history.payload(move, id: id, original: original)
            let body = DirectLaneWire.counterBytes(id) + payload
            let wire = DirectLaneWire.seal(.clientInput, body, key: key)!
            precondition(DirectLaneWire.open(wire, key: SymmetricKey(size: .bits256)) == nil)
            let received = DirectLaneWire.open(wire, key: key)!
            let batch = InputMotionBatch.decode(received.dropFirst(8))!
            precondition(batch.map(\.0) == Array(UInt64(max(0, index - 3))...id))
            return batch
        }

        let order = OrderedInput()
        var emitted = [Int]()
        func apply(_ event: ControlMessage) {
            guard case let .move(x, y) = event, y == .pi else { fatalError("Motion changed") }
            emitted.append(Int(x))
        }
        func deliver(_ index: Int) {
            for (id, event) in frames[index] where order.isMissing(id) {
                precondition(order.receive(id, reliable: false, decode: { event }, emit: apply))
            }
        }
        deliver(0)
        deliver(4) // Three consecutive losses repaired before any reliable copy.
        precondition(emitted == Array(0...4))
        deliver(8)
        deliver(6)
        deliver(8)
        for (index, move) in moves.enumerated() {
            precondition(order.receive(UInt64(index), reliable: true, decode: { move }, emit: apply))
        }
        precondition(emitted == Array(0...8) && order.held == 0)

        // Losing four packets leaves a real hole. Never apply a later delta across it.
        let gap = OrderedInput()
        emitted.removeAll()
        for (id, event) in frames[4] {
            precondition(gap.receive(id, reliable: false, decode: { event }, emit: apply))
        }
        precondition(emitted.isEmpty && gap.held == 4)
        precondition(gap.receive(0, reliable: true, decode: { moves[0] }, emit: apply))
        precondition(emitted == Array(0...4))

        func scroll(_ id: UInt64) -> [UInt64] {
            let payload = history.payload(.scroll(-1, 0), id: id, original: original)
            return InputMotionBatch.decode(payload)!.map(\.0)
        }
        precondition(history.payload(.drag(true), id: 9, original: original) == original)
        precondition(scroll(10) == [10] && scroll(11) == [10, 11])
        precondition(scroll(15) == [15] && scroll(0) == [0])
        precondition(scroll(.max - 1) == [.max - 1])
        precondition(history.payload(.move(1, 2), id: .max, original: original) == original)
        precondition(scroll(0) == [0])
        print("Passed sealed direct motion, three-loss repair, reliable recovery, duplicates and boundaries")
    }
}
