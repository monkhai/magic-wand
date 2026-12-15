import Foundation

/// Adjacent movement samples on a faster route. Component widths are chosen
/// independently, without rounding. Twelve worst-case samples fit in 214 bytes.
enum InputMotionBatch {
    static let marker: UInt8 = 0xb1
    static let maximum = 12

    static func sample(_ message: ControlMessage) -> Data? {
        let tag: UInt8
        let x: Double, y: Double
        switch message {
        case let .move(dx, dy): (tag, x, y) = (0, dx, dy)
        case let .scroll(dx, dy): (tag, x, y) = (16, dx, dy)
        default: return nil
        }
        guard x.isFinite, y.isFinite else { return nil }
        var bytes = Data([tag])
        let xKind = append(x, to: &bytes)
        let yKind = append(y, to: &bytes)
        bytes[0] |= xKind | (yKind << 2)
        return bytes
    }

    private static func append(_ value: Double, to bytes: inout Data) -> UInt8 {
        if value == 0 { return 0 }
        if let scaled = Int16(exactly: value * 256) {
            withUnsafeBytes(of: scaled.bigEndian) { bytes.append(contentsOf: $0) }
            return 1
        }
        if let small = Float(exactly: value) {
            withUnsafeBytes(of: small.bitPattern.bigEndian) { bytes.append(contentsOf: $0) }
            return 2
        }
        withUnsafeBytes(of: value.bitPattern.bigEndian) { bytes.append(contentsOf: $0) }
        return 3
    }

    static func encode(first: UInt64, samples: [Data]) -> Data {
        precondition((1...maximum).contains(samples.count))
        var data = Data([marker, UInt8(samples.count)])
        withUnsafeBytes(of: first.bigEndian) { data.append(contentsOf: $0) }
        for sample in samples { data.append(sample) }
        return data
    }

    static func decode(_ bytes: Data) -> [(UInt64, ControlMessage)]? {
        var cursor = bytes.startIndex
        func take(_ n: Int) -> UInt64? {
            guard bytes.endIndex - cursor >= n else { return nil }
            let end = cursor + n
            defer { cursor = end }
            return bytes[cursor..<end].reduce(0) { ($0 << 8) | UInt64($1) }
        }
        func coordinate(_ kind: UInt64) -> Double? {
            switch kind {
            case 0: return 0
            case 1: return take(2).map { Double(Int16(bitPattern: UInt16($0))) / 256 }
            case 2: return take(4).map { Double(Float(bitPattern: UInt32($0))) }
            default: return take(8).map(Double.init(bitPattern:))
            }
        }
        guard take(1) == UInt64(marker), let count = take(1), (1...UInt64(maximum)).contains(count),
              let first = take(8), first <= UInt64.max - count else { return nil }
        var inputs = [(UInt64, ControlMessage)]()
        for index in 0..<count {
            guard let tag = take(1), tag < 32, let x = coordinate(tag & 3),
                  let y = coordinate((tag >> 2) & 3), x.isFinite, y.isFinite else { return nil }
            inputs.append((first + index, tag & 16 == 0 ? .move(x, y) : .scroll(x, y)))
        }
        return cursor == bytes.endIndex ? inputs : nil
    }
}
