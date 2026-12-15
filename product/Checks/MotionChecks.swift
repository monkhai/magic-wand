import AppKit
import Foundation

// From the repository root, using the same TLS shim as the product
// (product/Checks/run.sh builds and runs all four checks):
// mkdir -p .build/checks
// xcrun clang -fobjc-arc -c product/Shared/TLSKey.m -o .build/checks/TLSKey.o
// xcrun swiftc -swift-version 5 -import-objc-header product/Shared/TLSKey.h product/Shared/{ControlLink,InputMotionBatch}.swift product/Phone/MotionSender.swift product/Mac/{MotionDelivery,MacInput}.swift product/Checks/MotionChecks.swift .build/checks/TLSKey.o -o .build/checks/MotionChecks
// .build/checks/MotionChecks
@main
enum MotionChecks {
    /// Captures the exact CGEvents created by MacInput. WindowServer never receives an event.
    private final class DisplayRig {
        var observed: CGPoint?
        var screens: [CGRect]
        var events = [CGEvent]()
        var reads = 0
        var boundsQueries = 0
        lazy var input = MacInput(readCursor: {
            self.reads += 1
            return self.observed
        }, displayBounds: { point in
            self.boundsQueries += 1
            return self.screens.first { $0.contains(point) }
        }, post: { self.events.append($0) })

        init(_ origin: CGPoint, _ screens: [CGRect]) {
            observed = origin
            self.screens = screens
        }
    }

    private static func checkGroupGeometry() {
        let first = CGRect(x: 0, y: 0, width: 100, height: 100)
        let right = CGRect(x: 100, y: 80, width: 100, height: 100)
        let above = CGRect(x: -70, y: -100, width: 100, height: 100)
        let screens = [first, right, above]
        func compare(_ origin: CGPoint, _ steps: [CGVector], _ movementCount: Int) -> CGPoint {
            let reference = DisplayRig(origin, screens)
            let grouped = DisplayRig(origin, screens)
            let delivery = MotionDelivery(pointerInterval: 100_000_000, emitMoves: grouped.input.handleMoves,
                                          emit: grouped.input.handle)
            delivery.handle(.move(0, 0))
            grouped.events.removeAll()
            grouped.reads = 0
            grouped.boundsQueries = 0
            for step in steps {
                reference.input.handle(.move(step.dx, step.dy))
                delivery.handle(.move(step.dx, step.dy))
            }
            let click = ControlMessage.click(secondary: false)
            reference.input.handle(click)
            delivery.handle(click)
            precondition(grouped.events.filter { $0.type == .mouseMoved }.count == movementCount)
            let expected = reference.events.suffix(2).map(\.location)
            precondition(grouped.events.suffix(2).map(\.type) == [.leftMouseDown, .leftMouseUp])
            precondition(grouped.events.suffix(2).map(\.location) == expected)
            if movementCount == 1 {
                precondition(grouped.reads == 2 && grouped.boundsQueries == 1, "One geometry read and one post inside a display")
            } else {
                precondition(grouped.events.map(\.location) == reference.events.map(\.location))
            }
            return expected.last!
        }
        let ten = CGVector(dx: 10, dy: 10)
        precondition(compare(CGPoint(x: 98, y: 60), [ten, ten, ten], 3) == CGPoint(x: 119, y: 90))
        precondition(compare(CGPoint(x: 32, y: 2), [.init(dx: -2, dy: -8), .init(dx: -2, dy: -8)], 2) == CGPoint(x: 28, y: -8))
        precondition(compare(CGPoint(x: 93, y: 10), [.init(dx: 7, dy: 1), .init(dx: 2, dy: 1)], 2) == CGPoint(x: 99, y: 12))
        let fractional = CGVector(dx: 0.1, dy: 0.2)
        _ = compare(CGPoint(x: 20.3, y: 40.9), Array(repeating: fractional, count: 20), 1)

        // The local pointer and display arrangement can both change while a burst is waiting.
        let rig = DisplayRig(CGPoint(x: 20, y: 20), [first])
        let delivery = MotionDelivery(pointerInterval: 100_000_000, emitMoves: rig.input.handleMoves,
                                      emit: rig.input.handle)
        delivery.handle(.move(0, 0))
        delivery.handle(.move(10, 10))
        delivery.handle(.move(10, 10))
        rig.observed = CGPoint(x: 98, y: 60)
        rig.screens.append(right)
        delivery.handle(.click(secondary: true))
        precondition(rig.events.suffix(4).map(\.type) == [.mouseMoved, .mouseMoved, .rightMouseDown, .rightMouseUp])
        precondition(rig.events.suffix(4).map(\.location) == [
            .init(x: 99,y: 70), .init(x: 109,y: 80), .init(x: 109,y: 80), .init(x: 109,y: 80)])

        // Reset drops the complete retained group and the timer. A later session starts with one fresh delta.
        delivery.handle(.move(1, 1))
        delivery.handle(.move(1, 1))
        let posted = rig.events.count
        delivery.reset()
        rig.input.release()
        rig.observed = CGPoint(x: 20, y: 20)
        delivery.handle(.move(3, 4))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
        precondition(rig.events.count == posted + 1 && rig.events.last?.location == CGPoint(x: 23,y: 24))
    }

    private static func checkIntervalsAndDrag() {
        let rig = DisplayRig(CGPoint(x: 98, y: 60), [
            CGRect(x: 0,y: 0,width: 100,height: 100), CGRect(x: 100,y: 80,width: 100,height: 100)])
        let delivery = MotionDelivery(pointerInterval: 1_000_000, emitMoves: rig.input.handleMoves, emit: rig.input.handle)
        precondition(delivery.burstInterval(for: .move(1,1)) == 1_000_000)
        precondition(delivery.burstInterval(for: .scroll(1,1)) == 4_000_000)
        delivery.handle(.drag(true))
        precondition(delivery.burstInterval(for: .move(1,1)) == 4_000_000)
        delivery.handle(.move(0, 0))
        delivery.handle(.move(10, 10))
        delivery.handle(.move(10, 10))
        delivery.handle(.drag(false))
        precondition(rig.events.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseDragged, .leftMouseUp])
        precondition(rig.events.last?.location == CGPoint(x: 109,y: 80))
        precondition(delivery.burstInterval(for: .move(1,1)) == 1_000_000)
        delivery.handle(.drag(true))
        delivery.reset()
        rig.input.release()
        precondition(!rig.input.dragging && delivery.burstInterval(for: .move(1,1)) == 1_000_000)

        var points: [CGPoint?] = [nil, CGPoint(x: 1, y: 1)]
        var captured = [CGEvent]()
        let input = MacInput(readCursor: { points.removeFirst() }, displayBounds: { _ in .infinite },
                             post: { captured.append($0) })
        input.handleMoves([.init(dx: 1,dy: 1), .init(dx: CGFloat.nan,dy: 1), .init(dx: 2,dy: 3)])
        precondition(captured.map(\.location) == [CGPoint(x: 3, y: 4)])
    }

    static func main() {
        checkGroupGeometry()
        checkIntervalsAndDrag()
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let origin = CGPoint(x: bounds.midX, y: bounds.midY)
        var observed = origin
        var events = [CGEvent]()
        let input = MacInput(readCursor: { observed }, displayBounds: { bounds.contains($0) ? bounds : nil },
                             post: { events.append($0) })
        let delivery = MotionDelivery(pointerInterval: 4_000_000, emitMoves: input.handleMoves, emit: input.handle)
        var writes = 0
        let sender = MotionSender { message in
            writes += 1
            delivery.handle(message)
            return true
        }

        // Withhold write completions and keep the system cursor readback at its
        // original position, as can happen until WindowServer handles the posts.
        for _ in 0..<60 { precondition(sender.send(.move(2, 1))) }
        precondition(writes == 2 && events.first?.type == .mouseMoved)
        precondition(sender.send(.click(secondary: false)))
        let target = CGPoint(x: origin.x + 120, y: origin.y + 60)
        precondition(events.dropLast(2).last?.location == target)
        precondition(events.suffix(2).map(\.type) == [.leftMouseDown, .leftMouseUp])
        precondition(events.suffix(2).allSatisfy { $0.location == target })
        let burstWrites = writes
        for _ in 0..<burstWrites { sender.completed() }

        // A new physical mouse position immediately supersedes the remote burst.
        observed = CGPoint(x: origin.x - 40, y: origin.y)
        events.removeAll()
        sender.send(.drag(true))
        sender.send(.move(7, -2))
        sender.send(.move(-3, 1))
        sender.send(.drag(false))
        precondition(events.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp])
        precondition(events.first?.location == observed)
        precondition(events.last?.location == CGPoint(x: observed.x + 4, y: observed.y - 1))
        for _ in burstWrites..<writes { sender.completed() }

        // Completing a local write releases trailing motion even without a click.
        var sent = [ControlMessage]()
        let stalled = MotionSender { sent.append($0); return true }
        for _ in 0..<8 { stalled.send(.move(2, 0)) }
        precondition(sent.count == 2)
        stalled.completed()
        guard case .move(12, 0)? = sent.last, sent.count == 3 else { fatalError("Lost trailing movement") }
        precondition(ControlMessage.move(511, 0).mergingMotion(.move(2, 0)) == nil)
        precondition(ControlMessage.scroll(0, 10).mergingMotion(.scroll(0, -1)) == nil)
        precondition(ControlMessage.move(0, 1).mergingMotion(.scroll(0, 1)) == nil)

        var emitted = [ControlMessage]()
        let timer = MotionDelivery(pointerInterval: 4_000_000, emitMoves: { _ in fatalError("Unmerged moves grouped") },
                                   emit: { emitted.append($0) })
        timer.handle(.scroll(1, 2))
        timer.handle(.scroll(2, 3))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        guard case .scroll(2, 3)? = emitted.last, emitted.count == 2 else { fatalError("Timer lost a scroll") }
        timer.reset()
        timer.handle(.move(1, 1))
        timer.handle(.move(2, 2))
        timer.reset()
        let before = emitted.count
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        precondition(emitted.count == before)
        print("60 updates, \(burstWrites) writes including click, full 120 × 60 displacement before mouse-down and up")
        print("Drag, reversal, local mouse handoff, range, trailing delivery and disconnect checks passed")
        print("Interior grouping, stepped and changing displays, edge clicks, split drag, read failures and interval selection passed")
    }
}
