import CoreGraphics
import Foundation

/// The pad only moves, scrolls or drags. Button clicks have their own control.
final class TrackpadGesture {
    var send: (ControlMessage) -> Void = { _ in }
    var finishMotion: () -> Void = {}
    var accelerated = true

    private enum State { case idle, resting, armed, moving, dragging, scrolling }
    private var state: State = .idle
    private var previous = CGPoint.zero
    private var previousTime = 0.0
    private var speed: Double?
    private var lastScrollDelta = CGVector.zero
    private var scrollRemainder = CGVector.zero
    private var emittedMotion = false

    func begin(fingers: Int, at point: CGPoint, time: Double) {
        if fingers == 2 { return beginScroll(at: point, time: time) }
        end()
        previous = point
        previousTime = time
        if fingers == 1 { state = .resting }
    }

    /// A thumb starting on Scroll and two fingers on the pad share the same gesture.
    func beginScroll(at point: CGPoint, time: Double) {
        end()
        previous = point
        previousTime = time
        state = .scrolling
    }

    /// A hold alone never sends mouse-down. The haptic means a drag is ready.
    func armDrag() -> Bool {
        guard state == .resting else { return false }
        state = .armed
        return true
    }

    func move(to point: CGPoint, time: Double, lifting: Bool = false) {
        let dx = point.x - previous.x
        let dy = point.y - previous.y
        guard dx != 0 || dy != 0 else { return }
        switch state {
        case .idle: return
        case .resting:
            guard !lifting, hypot(dx, dy) >= 2 else { return }
            state = .moving
        case .armed:
            // A lifting thumb can shift its centroid substantially. Only an
            // actual move callback may start a drag.
            guard !lifting, hypot(dx, dy) >= 6 else { return }
            state = .dragging
            send(.drag(true))
        case .scrolling:
            guard emittedMotion || (!lifting && hypot(dx, dy) >= 2) else { return }
            let elapsed = time - previousTime
            previous = point
            previousTime = max(previousTime, time)
            scroll(dx: dx, dy: dy, elapsed: elapsed, lifting: lifting)
            return
        case .moving, .dragging:
            break
        }

        let gain = accelerated ? pointerGain(distance: hypot(dx, dy), elapsed: time - previousTime) : 1.65
        previous = point
        previousTime = max(previousTime, time)
        send(.move(dx * gain, dy * gain))
        emittedMotion = true
    }

    func end() {
        let dragging = state == .dragging
        state = .idle
        speed = nil
        lastScrollDelta = .zero
        scrollRemainder = .zero
        if emittedMotion {
            emittedMotion = false
            finishMotion()
        }
        if dragging { send(.drag(false)) }
    }

    private func scroll(dx: Double, dy: Double, elapsed: Double, lifting: Bool) {
        // A slow correction after a flick must not inherit the flick's speed.
        if dx * lastScrollDelta.dx + dy * lastScrollDelta.dy < 0 {
            speed = nil
            scrollRemainder = .zero
        }
        lastScrollDelta = CGVector(dx: dx, dy: dy)
        let distance = hypot(dx, dy)
        let estimate = measuredSpeed(distance: distance, elapsed: elapsed)
        // Stay 1:1 through 120 pt/s. Ease toward 6x for short, fast swipes.
        // A change in contact shape on lift must never start a new burst.
        let velocity = lifting || elapsed <= 0 ? 0 : min(estimate, distance / elapsed * 1.25)
        let relative = max(0, velocity - 120) / 680
        let squared = relative * relative
        let gain = 1 + 5 * squared / (1 + squared)

        // macOS scroll events take whole pixels. Keep the fractional part in
        // output units so it doesn't change the speed of the next sample.
        let scaledX = dx * gain + scrollRemainder.dx
        let scaledY = dy * gain + scrollRemainder.dy
        let x = scaledX.rounded(.towardZero)
        let y = scaledY.rounded(.towardZero)
        scrollRemainder = CGVector(dx: scaledX - x, dy: scaledY - y)
        guard x != 0 || y != 0 else { return }
        send(.scroll(x, y))
        emittedMotion = true
    }

    /// Estimate speed in screen points per second before merging or transport.
    /// Smooth the gain only. Every delta is sent immediately, with no coast.
    private func measuredSpeed(distance: Double, elapsed: Double) -> Double {
        if elapsed > 0 {
            let measured = min(4_000, distance / elapsed)
            if let old = speed, elapsed < 0.08 {
                let fraction = 1 - exp(-elapsed / 0.016)
                speed = old + (measured - old) * fraction
            } else {
                // A pause spent positioning a finger does not carry speed.
                speed = measured
            }
        }
        return speed ?? 0
    }

    private func pointerGain(distance: Double, elapsed: Double) -> Double {
        let relative = measuredSpeed(distance: distance, elapsed: elapsed) / 620
        let squared = relative * relative
        return 0.83 + 7.17 * squared / (1 + squared)
    }
}
