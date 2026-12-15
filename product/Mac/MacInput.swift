import AppKit
import CoreGraphics
import Foundation
import IOKit.hidsystem

final class MacInput {
    private(set) var dragging = false
    private var lastClick: (time: ContinuousClock.Instant, point: CGPoint, secondary: Bool, count: Int)?
    private let readCursor: () -> CGPoint?
    private let displayBounds: (CGPoint) -> CGRect?
    private let clickTiming: () -> (ContinuousClock.Instant, Duration)
    private let post: (CGEvent) -> Void
    private var recentPositions: [(point: CGPoint, time: ContinuousClock.Instant)] = []

    init(readCursor: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
         displayBounds: @escaping (CGPoint) -> CGRect? = DisplayLayout.shared.bounds(at:),
         clickTiming: @escaping () -> (ContinuousClock.Instant, Duration) = {
             (.now, .seconds(NSEvent.doubleClickInterval))
         },
         post: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.readCursor = readCursor
        self.displayBounds = displayBounds
        self.clickTiming = clickTiming
        self.post = post
    }

    func handle(_ message: ControlMessage) {
        switch message {
        case let .move(dx, dy):
            guard dx.isFinite, dy.isFinite, let position = cursorPosition() else { return }
            move(to: CGPoint(x: position.x + limit(dx), y: position.y + limit(dy)), from: position)
        case let .scroll(dx, dy):
            guard dx.isFinite, dy.isFinite else { return }
            if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                   wheel1: Int32(limit(dy)), wheel2: Int32(limit(dx)), wheel3: 0) {
                post(event)
            }
        case let .click(secondary):
            guard !dragging, let point = cursorPosition() else { return }
            let button: CGMouseButton = secondary ? .right : .left
            let (now, interval) = clickTiming()
            var count = 1
            if let lastClick, lastClick.secondary == secondary,
               lastClick.time.duration(to: now) <= interval,
               hypot(lastClick.point.x - point.x, lastClick.point.y - point.y) <= 4 {
                count = lastClick.count == 3 ? 1 : lastClick.count + 1
            }
            lastClick = (now, point, secondary, count)
            mouse(secondary ? .rightMouseDown : .leftMouseDown, at: point, button: button, count: count)
            mouse(secondary ? .rightMouseUp : .leftMouseUp, at: point, button: button, count: count)
        case let .drag(active):
            guard dragging != active, let point = cursorPosition() else { return }
            dragging = active
            mouse(active ? .leftMouseDown : .leftMouseUp, at: point, button: .left)
        case let .text(text):
            for scalar in text.unicodeScalars {
                switch scalar {
                case "\n", "\r": key(36)
                case "\t": key(48)
                default:
                    guard !CharacterSet.controlCharacters.contains(scalar) else { continue }
                    key(0, unicode: Array(String(scalar).utf16))
                }
            }
        case let .key(remote):
            switch remote {
            case .escape: key(53)
            case .tab: key(48)
            case .delete: key(51)
            case .enter: key(36)
            case .left: key(123)
            case .right: key(124)
            case .up: key(126)
            case .down: key(125)
            case .back: key(33, flags: .maskCommand) // Command-[ in Safari and Finder.
            case .playPause: playPause()
            }
        case .hello, .accepted, .heartbeat, .bluetoothRecovery, .bluetoothOffer, .directOffer, .directLane, .input:
            break
        }
    }

    func release() {
        handle(.drag(false))
        // The next session must not inherit a held button, even when the cursor could not
        // be read to release it.
        dragging = false
        lastClick = nil
        recentPositions.removeAll()
    }

    /// Preserve the effect of clipping each wire movement against the displays in use at flush time.
    func handleMoves(_ moves: [CGVector]) {
        guard let first = moves.first else { return }
        let position = first.dx.isFinite && first.dy.isFinite ? cursorPosition() : nil
        if let position, let bounds = displayBounds(position) {
            var target = position
            let sameDisplay = moves.allSatisfy { movement in
                guard movement.dx.isFinite, movement.dy.isFinite else { return false }
                target.x += limit(movement.dx)
                target.y += limit(movement.dy)
                return bounds.contains(target)
            }
            if sameDisplay {
                move(to: target, from: position, insideDisplay: true)
                return
            }
        }
        // A gap in a stepped layout can clip an earlier sample before a later one enters its neighbor.
        if let position {
            move(to: CGPoint(x: position.x + limit(first.dx), y: position.y + limit(first.dy)), from: position)
        }
        for movement in moves.dropFirst() {
            handle(.move(movement.dx, movement.dy))
        }
    }

    private func move(to target: CGPoint, from position: CGPoint, insideDisplay: Bool = false) {
        let point = insideDisplay ? target : onscreen(target, from: position)
        if mouse(dragging ? .leftMouseDragged : .mouseMoved, at: point, button: .left) {
            let now = ContinuousClock.now
            if recentPositions.isEmpty { recentPositions.append((position, now)) }
            recentPositions.append((point, now))
        }
    }

    // Posted events reach WindowServer asynchronously. A burst can still observe its
    // starting point or an earlier event. An independent mouse movement takes precedence.
    private func cursorPosition() -> CGPoint? {
        guard let observed = readCursor() else { return nil }
        let cutoff = ContinuousClock.now - .milliseconds(20)
        recentPositions.removeAll { $0.time < cutoff }
        if let target = recentPositions.last?.point, recentPositions.contains(where: {
            abs($0.point.x - observed.x) < 1 && abs($0.point.y - observed.y) < 1
        }) { return target }
        recentPositions.removeAll(keepingCapacity: true)
        return observed
    }

    private func onscreen(_ target: CGPoint, from origin: CGPoint) -> CGPoint {
        if displayBounds(target) != nil { return target }
        guard let bounds = displayBounds(origin) else { return origin }
        return CGPoint(x: min(max(target.x, bounds.minX), bounds.maxX - 1),
                       y: min(max(target.y, bounds.minY), bounds.maxY - 1))
    }

    private func key(_ code: CGKeyCode, flags: CGEventFlags = [], unicode: [UInt16] = []) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            if !unicode.isEmpty {
                event.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode)
            }
            post(event)
        }
    }

    /// Send a complete media key press via the same event sink as other input.
    private func playPause() {
        for phase in [NX_KEYDOWN, NX_KEYUP] {
            // The upper word identifies the media key. The next byte carries
            // the key phase and the low byte stays zero for a non-repeating tap.
            let state = Int(phase) << 8
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state)),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS),
                data1: (Int(NX_KEYTYPE_PLAY) << 16) | state, data2: -1)
            if let key = event?.cgEvent { post(key) }
        }
    }

    @discardableResult
    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton, count: Int = 1) -> Bool {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: button) else { return false }
        if type != .mouseMoved && type != .leftMouseDragged {
            event.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        }
        post(event)
        return true
    }

    private func limit(_ value: Double) -> Double {
        min(max(value, -512), 512)
    }
}

/// The bounds of every online display, in the global coordinates events use. Asking
/// WindowServer blocks the main thread, so the answer is kept until the screens change
/// instead of being fetched for every move.
final class DisplayLayout {
    static let shared = DisplayLayout()

    private var displays: [CGRect]?

    private init() {
        // Never removed: this object lives as long as the app.
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.displays = nil
        }
    }

    /// The display that contains the point, as `CGGetDisplaysWithPoint` would find it.
    func bounds(at point: CGPoint) -> CGRect? {
        if displays == nil { displays = Self.onlineDisplays() }
        return displays?.first { $0.contains(point) }
    }

    /// Nil when the list cannot be read, so that the next move asks again.
    private static func onlineDisplays() -> [CGRect]? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success, count > 0 else { return nil }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }
}
