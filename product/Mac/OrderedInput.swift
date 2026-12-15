import Foundation

/// TLS carries all inputs in order.
/// A faster lane can deliver an input early or skip a write when its buffer is full.
final class OrderedInput {
    private var next: UInt64 = 0
    private var waiting = [UInt64: ControlMessage]()

    /// Only acknowledge the contiguous prefix, even when later movements arrive early.
    var nextExpected: UInt64 { next }

    /// Inputs that arrived ahead of one that is still missing.
    var held: Int { waiting.count }

    /// True when no copy of this input has arrived yet.
    func isMissing(_ sequence: UInt64) -> Bool { sequence >= next && waiting[sequence] == nil }

    func receive(_ sequence: UInt64, body: Data, reliable: Bool, emit: (ControlMessage) -> Void) -> Bool {
        receive(sequence, reliable: reliable, decode: { ControlLink.decode(body) }, emit: emit)
    }

    func receive(_ sequence: UInt64, reliable: Bool, decode: () -> ControlMessage?, emit: (ControlMessage) -> Void) -> Bool {
        guard sequence >= next else { return true }
        guard sequence != UInt64.max, !reliable || sequence == next else { return false }
        // Missing optional writes eventually arrive on TLS. Bound memory while waiting.
        guard sequence - next < 256 else { return !reliable }
        guard waiting[sequence] == nil else { return true }
        guard let event = decode(), event.isInput else { return false }
        waiting[sequence] = event
        while let event = waiting.removeValue(forKey: next) {
            next += 1
            emit(event)
        }
        return true
    }
}
