import Foundation

/// One window per authenticated session. Send the newest motion immediately and
/// repeat up to three predecessors so the next datagram can repair a lost one.
/// The original sequence numbers let OrderedInput suppress overlapping copies.
struct DirectMotionHistory {
    private var samples = [Data]()
    private var next: UInt64?

    mutating func payload(_ message: ControlMessage, id: UInt64, original: Data) -> Data {
        guard id < UInt64.max, let sample = InputMotionBatch.sample(message) else {
            // Never repeat a button, drag edge, key or text as motion.
            samples.removeAll(keepingCapacity: true)
            next = nil
            return original
        }
        if id != next { samples.removeAll(keepingCapacity: true) }
        if samples.count == 4 { samples.removeFirst() }
        let first = id - UInt64(samples.count)
        samples.append(sample)
        next = id + 1
        return InputMotionBatch.encode(first: first, samples: samples)
    }
}
