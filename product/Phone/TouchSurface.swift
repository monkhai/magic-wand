import SwiftUI
import UIKit

struct TouchSurface: UIViewRepresentable {
    let accelerated: Bool
    let send: (ControlMessage) -> Void
    let finishMotion: () -> Void
    /// A finger landed: input is about to start.
    let prepare: () -> Void
    var scrollOnly = false

    func makeUIView(context: Context) -> TrackpadView {
        let view = TrackpadView()
        view.scrollOnly = scrollOnly
        view.isMultipleTouchEnabled = !scrollOnly
        view.isExclusiveTouch = true
        NotificationCenter.default.addObserver(view, selector: #selector(TrackpadView.reset),
            name: UIApplication.willResignActiveNotification, object: nil)
        view.isAccessibilityElement = true
        if scrollOnly {
            view.accessibilityIdentifier = "remote.scroll"
            view.accessibilityLabel = "Scroll"
            view.accessibilityHint = "Drag from here to scroll. Keep sliding anywhere on the screen until you lift."
            view.accessibilityTraits = .adjustable
        } else {
            view.accessibilityIdentifier = "remote.trackpad"
            view.accessibilityLabel = "Trackpad"
            view.accessibilityHint = "Swipe to move. Hold until the vibration, then move to drag. Swipe with two fingers to scroll. Use the Click button to click."
        }
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: TrackpadView, context: Context) {
        view.pad.accelerated = accelerated
        view.pad.send = send
        view.pad.finishMotion = finishMotion
        view.prepare = prepare
    }

    static func dismantleUIView(_ view: TrackpadView, coordinator: ()) {
        view.reset()
    }
}

final class TrackpadView: UIView {
    let pad = TrackpadGesture()
    var prepare: () -> Void = {}
    var scrollOnly = false

    private var fingers = Set<UITouch>()
    private var peakCount = 0
    private var hold: Task<Void, Never>?
    private var refresh: CADisplayLink?
    private let haptic = UISelectionFeedbackGenerator()

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        hold?.cancel()
        if fingers.isEmpty {
            prepare()
            if let rate = window?.windowScene?.screen.maximumFramesPerSecond, rate > 60 {
                let link = CADisplayLink(target: TrackpadView.self, selector: #selector(Self.displayTick(_:)))
                let maximum = Float(min(rate, 120))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: maximum, preferred: maximum)
                link.add(to: .main, forMode: .common)
                refresh = link
            }
        }
        fingers.formUnion(touches)
        peakCount = max(peakCount, fingers.count)
        if scrollOnly {
            // UIKit delivers the original touch here even after it crosses the
            // button's bounds. Never arm a drag or hand it off to the main pad.
            pad.beginScroll(at: touchCentroid, time: sampleTime)
            backgroundColor = .white.withAlphaComponent(0.14)
            haptic.selectionChanged()
            return
        }
        pad.begin(fingers: peakCount, at: touchCentroid, time: sampleTime)
        if peakCount == 1 {
            haptic.prepare()
            hold = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard !Task.isCancelled, let self, self.pad.armDrag() else { return }
                self.haptic.selectionChanged()
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard fingers.count == peakCount, (1...2).contains(peakCount) else { return }
        pad.move(to: touchCentroid, time: sampleTime)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Use the original fingers for the last delta. A remaining scroll
        // finger stays inactive until lifted or joined by another finger.
        guard !fingers.isDisjoint(with: touches) else { return }
        hold?.cancel()
        if fingers.count == peakCount, (1...2).contains(peakCount) {
            pad.move(to: touchCentroid, time: sampleTime, lifting: true)
        }
        pad.end()
        fingers.subtract(touches)
        if fingers.isEmpty { reset() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        reset()
    }

    @objc func reset() {
        if scrollOnly { backgroundColor = .clear }
        refresh?.invalidate()
        refresh = nil
        hold?.cancel()
        hold = nil
        pad.end()
        fingers.removeAll()
        peakCount = 0
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { reset() }
    }

    override func accessibilityIncrement() {
        if scrollOnly { scrollStep(-120) } else { super.accessibilityIncrement() }
    }

    override func accessibilityDecrement() {
        if scrollOnly { scrollStep(120) } else { super.accessibilityDecrement() }
    }

    private func scrollStep(_ amount: Double) {
        prepare()
        pad.send(.scroll(0, amount))
        pad.finishMotion()
    }

    // UIKit can deliver finger movement on the faster ProMotion cadence while
    // this link runs. Input is sent only from actual touch callbacks.
    @objc private static func displayTick(_ link: CADisplayLink) {}

    private var sampleTime: TimeInterval {
        fingers.reduce(0) { max($0, $1.timestamp) }
    }

    private var touchCentroid: CGPoint {
        let total = fingers.reduce(CGPoint.zero) { sum, touch in
            // Button layout can move as the keyboard resizes. Track the thumb
            // in window coordinates for the entire scroll.
            let location = touch.location(in: scrollOnly ? nil : self)
            return CGPoint(x: sum.x + location.x, y: sum.y + location.y)
        }
        return CGPoint(x: total.x / CGFloat(fingers.count), y: total.y / CGFloat(fingers.count))
    }
}
