import Foundation

/// Keep compatible motion together while local writes are busy. Submit pending
/// motion ahead of a button, a change of direction, or another kind of input.
final class MotionSender {
    private let submit: (ControlMessage) -> Bool
    private var inFlight = 0
    private var pending: ControlMessage?

    init(submit: @escaping (ControlMessage) -> Bool) {
        self.submit = submit
    }

    @discardableResult
    func send(_ message: ControlMessage) -> Bool {
        if let pending {
            if let combined = pending.mergingMotion(message) {
                self.pending = combined
                return true
            }
            flushPendingMotion()
        }
        if inFlight >= 2 && message.isMotion {
            pending = message
            return true
        }
        return write(message)
    }

    func completed() {
        inFlight -= 1
        if inFlight < 2 { flushPendingMotion() }
    }

    func flushPendingMotion() {
        guard let motion = pending else { return }
        pending = nil
        _ = write(motion)
    }

    private func write(_ message: ControlMessage) -> Bool {
        guard submit(message) else { return false }
        inFlight += 1
        return true
    }
}

/// Use fewer Bluetooth writes while keeping the first motion and all input edges immediate.
/// Retain up to 100 ms at 120 Hz when the Bluetooth write window fills.
/// No extra bytes go over Bluetooth when it is keeping up.
final class BluetoothMotionSender {
    private let capacity: Int
    private var samples = [Data]()

    init(capacity: Int = InputMotionBatch.maximum) {
        precondition((1...InputMotionBatch.maximum).contains(capacity))
        self.capacity = capacity
    }
    private var first: UInt64 = 0
    private var releaseAttempted = false
    private var lastWrite: UInt64?

    func send(_ message: ControlMessage, id: UInt64, original: Data, now: UInt64, write: (Data) -> Bool) -> Bool {
        guard let sample = InputMotionBatch.sample(message) else {
            _ = flush(write)
            samples.removeAll(keepingCapacity: true)
            lastWrite = nil
            return write(original)
        }
        if samples.isEmpty { first = id }
        if samples.count == capacity {
            samples.removeFirst()
            first += 1
        }
        releaseAttempted = false
        samples.append(sample)
        // At 120 Hz two samples share one encrypted record. A final held sample is
        // backed by TLS and is included in the next write or flushed before a click.
        if let lastWrite, now - lastWrite < 15_000_000 { return false }
        guard flush(write) else { return false }
        lastWrite = now
        return true
    }

    /// Offer the retained real samples once at the gesture boundary. TLS backs
    /// unconfirmed samples. If busy, keep the ordinary bounded queue for its next input.
    func finishMotion(now: UInt64, write: (Data) -> Bool) {
        guard !releaseAttempted, !samples.isEmpty else { return }
        releaseAttempted = true
        if flush(write) { lastWrite = now }
    }

    private func flush(_ write: (Data) -> Bool) -> Bool {
        guard !samples.isEmpty, write(InputMotionBatch.encode(first: first, samples: samples)) else { return false }
        samples.removeAll(keepingCapacity: true)
        return true
    }
}
