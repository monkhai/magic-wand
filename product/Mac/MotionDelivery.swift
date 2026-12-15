import Foundation

/// Forward the first motion immediately and combine compatible updates during a burst.
/// The pointer interval applies to unbuttoned moves. Scroll and drag use four milliseconds.
final class MotionDelivery {
    private let emitSingle: (ControlMessage) -> Void
    private let emitMoves: ([CGVector]) -> Void
    private let interval: UInt64 = 4_000_000
    private let pointerInterval: UInt64
    private var dragActive = false
    private var lastMotion: UInt64 = 0
    private var pending: ControlMessage?
    private var originalMoves = [CGVector]()
    private var scheduled: DispatchWorkItem?

    init(pointerInterval: UInt64, emitMoves: @escaping ([CGVector]) -> Void,
         emit: @escaping (ControlMessage) -> Void) {
        self.pointerInterval = pointerInterval
        self.emitMoves = emitMoves
        self.emitSingle = emit
    }

    func handle(_ message: ControlMessage) {
        guard message.isMotion else {
            flush()
            if case let .drag(active) = message { dragActive = active }
            emit(message)
            return
        }
        let delay = burstInterval(for: message)
        if let prior = pending {
            if let merged = prior.mergingMotion(message) {
                if case let .move(x, y) = prior, case let .move(dx, dy) = message {
                    if originalMoves.isEmpty { originalMoves.append(CGVector(dx: x, dy: y)) }
                    originalMoves.append(CGVector(dx: dx, dy: dy))
                }
                pending = merged
                if DispatchTime.now().uptimeNanoseconds >= lastMotion + delay { flush() }
                return
            }
            flush()
        }
        pending = message
        let deadline = DispatchTime(uptimeNanoseconds: lastMotion + delay)
        if DispatchTime.now() >= deadline {
            flush()
        } else {
            let work = DispatchWorkItem { [weak self] in self?.flush() }
            scheduled = work
            DispatchQueue.main.asyncAfter(deadline: deadline, execute: work)
        }
    }

    func reset() {
        scheduled?.cancel()
        scheduled = nil
        pending = nil
        originalMoves.removeAll()
        dragActive = false
        lastMotion = 0
    }

    func burstInterval(for motion: ControlMessage) -> UInt64 {
        if case .move = motion, !dragActive { return pointerInterval }
        return interval
    }

    private func emit(_ message: ControlMessage) {
        guard !originalMoves.isEmpty else {
            emitSingle(message)
            return
        }
        let moves = originalMoves
        originalMoves.removeAll()
        emitMoves(moves)
    }

    private func flush() {
        scheduled?.cancel()
        scheduled = nil
        guard let motion = pending else { return }
        pending = nil
        lastMotion = DispatchTime.now().uptimeNanoseconds
        emit(motion)
    }
}
