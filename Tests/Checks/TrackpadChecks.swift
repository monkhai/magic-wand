import CoreGraphics
import Foundation

@main enum TrackpadChecks {
    private enum Event: Equatable {
        case down, up, move(Double, Double), scroll(Double, Double), finish
    }

    static func main() {
        let pad = TrackpadGesture()
        pad.accelerated = false
        var events = [Event]()
        pad.send = { message in
            switch message {
            case .move(let x, let y): events.append(.move(x, y))
            case .scroll(let x, let y): events.append(.scroll(x, y))
            case .drag(let active): events.append(active ? .down : .up)
            default: fatalError("Unexpected trackpad action")
            }
        }
        pad.finishMotion = { events.append(.finish) }

        // A tap, a long rest, and the centroid shift on lift cannot click.
        for count in 1...2 {
            pad.begin(fingers: count, at: .zero, time: 0)
            pad.move(to: CGPoint(x: 1, y: -1), time: 0.05)
            pad.move(to: CGPoint(x: 12, y: 9), time: 0.07, lifting: true)
            pad.end()
        }
        pad.begin(fingers: 1, at: .zero, time: 0)
        precondition(pad.armDrag())
        pad.move(to: CGPoint(x: 4, y: -1), time: 0.38)
        pad.move(to: CGPoint(x: 9, y: 0), time: 0.4, lifting: true)
        pad.end()
        precondition(events.isEmpty && !pad.armDrag())

        // The final delta must arrive before finishing the movement.
        pad.begin(fingers: 1, at: .zero, time: 0)
        pad.move(to: CGPoint(x: 4, y: 0), time: 0.02)
        precondition(!pad.armDrag())
        pad.move(to: CGPoint(x: 4, y: -1), time: 0.04, lifting: true)
        pad.end()
        precondition(events == [.move(6.6, 0), .move(0, -1.65), .finish])
        events.removeAll()

        // The second finger releases an active drag and takes over for scrolling.
        pad.begin(fingers: 1, at: .zero, time: 1)
        precondition(pad.armDrag() && events.isEmpty)
        pad.move(to: CGPoint(x: 10, y: 0), time: 1.5)
        pad.begin(fingers: 2, at: CGPoint(x: 20, y: 40), time: 1.51)
        precondition(events == [.down, .move(16.5, 0), .finish, .up])
        events.removeAll()
        pad.accelerated = true
        pad.move(to: CGPoint(x: 22.75, y: 30), time: 1.61)
        pad.move(to: CGPoint(x: 23.1, y: 30), time: 1.62, lifting: true)
        pad.end()
        precondition(events == [.scroll(2, -10), .scroll(1, 0), .finish])

        // Leaving the button, reversing, and lifting still produce only scroll deltas.
        let start = CGPoint(x: 60, y: 39)
        func scrollStroke(thumb: Bool) -> [Event] {
            events.removeAll()
            if thumb { pad.beginScroll(at: start, time: 0) }
            else { pad.begin(fingers: 2, at: start, time: 0) }
            precondition(!pad.armDrag())
            pad.move(to: CGPoint(x: 60, y: -101), time: 1.4)
            pad.move(to: CGPoint(x: 60, y: -61), time: 1.8)
            pad.move(to: CGPoint(x: -12.5, y: -61), time: 2.6)
            pad.move(to: CGPoint(x: -13, y: -68), time: 2.7, lifting: true)
            pad.end()
            pad.move(to: .zero, time: 3)
            return events
        }
        let thumb = scrollStroke(thumb: true)
        precondition(thumb == [.scroll(0, -140), .scroll(0, 40), .scroll(-72, 0), .scroll(-1, -7), .finish])
        precondition(thumb == scrollStroke(thumb: false))

        // A tap is silent. Cancellation flushes once and ignores any remaining movement.
        events.removeAll()
        pad.beginScroll(at: start, time: 0)
        pad.move(to: CGPoint(x: 60, y: 40), time: 0.01)
        pad.move(to: CGPoint(x: 60, y: 45), time: 0.02, lifting: true)
        pad.end()
        precondition(events.isEmpty)
        pad.beginScroll(at: start, time: 0)
        pad.move(to: CGPoint(x: 60, y: 42), time: 0.03)
        pad.end()
        pad.end()
        pad.move(to: .zero, time: 0.04)
        precondition(events == [.scroll(0, 3), .finish])

        // Keep travel fixed at 60 pt. Comparing totals also checks subpixel carry
        // at high sample rates where individual slow deltas are less than a point.
        func scrollDistance(speed: Int, hz: Int, thumb: Bool, pointerAcceleration: Bool) -> Double {
            events.removeAll()
            pad.accelerated = pointerAcceleration
            if thumb { pad.beginScroll(at: .zero, time: 0) }
            else { pad.begin(fingers: 2, at: .zero, time: 0) }
            let count = 60 * hz / speed
            for sample in 1...count {
                let y = 60.0 * Double(sample) / Double(count)
                pad.move(to: CGPoint(x: 0, y: y), time: Double(sample) / Double(hz))
            }
            pad.end()
            precondition(events.last == .finish)
            return events.dropLast().reduce(0.0) { total, event in
                guard case let .scroll(x, y) = event, x == 0, y > 0 else {
                    fatalError("Expected positive vertical scroll only")
                }
                return total + y
            }
        }
        let distances = [100, 400, 1200].map { speed in
            let distance = scrollDistance(speed: speed, hz: 60, thumb: true, pointerAcceleration: true)
            let fasterSampling = scrollDistance(speed: speed, hz: 120, thumb: true, pointerAcceleration: true)
            precondition(abs(distance - fasterSampling) <= 1)
            precondition(distance == scrollDistance(speed: speed, hz: 60, thumb: false, pointerAcceleration: true))
            precondition(distance == scrollDistance(speed: speed, hz: 60, thumb: true, pointerAcceleration: false))
            return distance
        }
        precondition(distances[0] == 60 && distances[0] < distances[1])
        precondition(distances[1] < distances[2] && distances[2] < 6 * 60)
        print("60 pt at 100, 400 and 1,200 pt/s sent \(distances.map { Int($0) }) scroll pixels.")

        // A slow correction after a fast swipe and a pause has no inherited boost.
        events.removeAll()
        pad.accelerated = true
        pad.beginScroll(at: .zero, time: 0)
        pad.move(to: CGPoint(x: 0, y: 12), time: 0.01)
        pad.move(to: CGPoint(x: 0, y: 9), time: 0.4)
        pad.move(to: CGPoint(x: 0, y: 8), time: 0.4001, lifting: true)
        pad.end()
        guard events.count == 4, case let .scroll(0, fastDelta) = events[0],
              case let .scroll(0, correction) = events[1], case let .scroll(0, lift) = events[2] else {
            fatalError("Lost a scroll reversal or lift")
        }
        precondition(fastDelta > 12 && abs(correction + 3) <= 1 && lift == -1 && events.last == .finish)

        // Cancellation is idempotent, even halfway through a drag.
        events.removeAll()
        pad.begin(fingers: 1, at: .zero, time: 2)
        precondition(pad.armDrag())
        pad.move(to: CGPoint(x: 8, y: 0), time: 2.4)
        pad.end()
        pad.end()
        precondition(events.count == 4 && events.suffix(2) == [.finish, .up])

        func gain(_ seconds: Double) -> Double {
            events.removeAll()
            pad.begin(fingers: 1, at: .zero, time: 0)
            pad.move(to: CGPoint(x: 6, y: -8), time: seconds)
            guard events.count == 1, case let .move(x, y) = events[0] else { fatalError("Delayed movement") }
            precondition(abs(x / 6 + y / 8) < 0.000001)
            pad.end()
            precondition(events.count == 2 && events.last == .finish)
            return x / 6
        }
        let slow = gain(0.2), ordinary = gain(0.04), fast = gain(0.008)
        precondition(0 < slow && slow < ordinary && ordinary < fast && fast < 8)
        precondition(gain(0) > 0 && gain(0.000001) <= 8)
        print("Passed click-free pad, hold-to-drag, thumb and two-finger scrolling, release, final movement and bounded acceleration.")
    }
}
