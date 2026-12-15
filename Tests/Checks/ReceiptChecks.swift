import Foundation

@main enum ReceiptChecks {
    @MainActor static func main() {
        let now = ContinuousClock.now
        var recovery = StrokeRecovery()
        func step(_ ms: Int, silence: Int = 0, echoAge: Int = 5) -> StrokeRecovery.Action {
            let t = now + .milliseconds(ms)
            return recovery.check(at: t, lastWrite: t - .milliseconds(silence), lastEcho: t - .milliseconds(echoAge))
        }
        precondition(step(0) == .normal)
        recovery.start(at: now)
        precondition(step(1) == .race && recovery.racing)
        precondition(step(550, echoAge: 80) == .race)
        precondition(step(555) == .race && step(1154) == .race)
        precondition(step(1155) == .normal && !recovery.racing)
        recovery.start(at: now)
        precondition(step(179, silence: 179) == .race)
        precondition(step(180, silence: 180) == .release)
        recovery.start(at: now + .milliseconds(2400))
        precondition(step(3000, echoAge: 50) == .release)

        let order = OrderedInput()
        var emitted = [Int]()
        func deliver(_ id: UInt64, reliable: Bool = false) {
            let accepted = order.receive(id, reliable: reliable, decode: { .move(Double(id), 1) }) {
                guard case .move(let x, _) = $0 else { fatalError("unexpected input") }
                emitted.append(Int(x))
            }
            precondition(accepted)
        }

        // A received but out-of-order copy does not advance the receipt.
        deliver(1)
        precondition(order.nextExpected == 0)
        deliver(0)
        deliver(3)
        precondition(order.nextExpected == 2)
        deliver(2, reliable: true)
        deliver(1)
        deliver(3)
        precondition(order.nextExpected == 4 && emitted == [0, 1, 2, 3])

        // Start discovery only at a stroke boundary, once per request.
        var requests = [Bool]()
        let lane = DirectLane { requests.append($0) }
        for _ in 0..<120 { lane.noteInput() }
        precondition(requests.isEmpty)
        lane.noteInput(betweenStrokes: true)
        lane.noteInput()
        lane.noteInput(betweenStrokes: true)
        precondition(requests == [true])
        lane.stop()
        precondition(!lane.send(Data([1])))
        print("Passed ordered receipts, bounded recovery and discovery between strokes.")
    }
}
