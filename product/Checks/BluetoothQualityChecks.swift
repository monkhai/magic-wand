import Foundation

// From the repository root (product/Checks/run.sh builds and runs these checks):
// xcrun swiftc -swift-version 5 product/Mac/BluetoothDeliveryQuality.swift product/Checks/BluetoothQualityChecks.swift -o .build/checks/BluetoothQualityChecks
// .build/checks/BluetoothQualityChecks [folders of saved captures, each with a mac.log, to replay]
@main enum BluetoothQualityChecks {
    private struct Sample {
        let time: UInt64
        let id: UInt64
        let route: BluetoothDeliveryQuality.Route
    }

    private static func classify(_ samples: [Sample]) -> BluetoothDeliveryQuality.Decision? {
        let quality = BluetoothDeliveryQuality()
        for sample in samples.sorted(by: { $0.time < $1.time }) {
            if let decision = quality.receive(sample.id, via: sample.route, at: sample.time) { return decision }
        }
        return nil
    }

    private static func stream(delay: UInt64, sparse: Bool = false) -> [Sample] {
        (0...90).flatMap { i -> [Sample] in
            let t = UInt64(i) * 30_000_000, id = UInt64(i)
            var arrivals = [Sample(time: t, id: id, route: .tls)]
            if !sparse || i.isMultiple(of: 5) {
                arrivals.append(Sample(time: t + delay, id: id, route: .bluetooth))
            }
            return arrivals
        }
    }

    static func main() throws {
        precondition(classify(stream(delay: 60_000_000)) == .slow)
        precondition(classify(stream(delay: 45_000_000)) == .slow)
        precondition(classify(stream(delay: 44_000_000)) == .healthy)
        precondition(classify(stream(delay: 60_000_000, sparse: true)) == nil)
        // With cumulative receipts most TLS copies never go out. A lagging
        // copy that does arrive must not mask a 60 ms Bluetooth delay.
        let direct = stream(delay: 60_000_000).map { sample in
            Sample(time: sample.time, id: sample.id, route: sample.route == .tls ? .direct : .bluetooth)
        }
        precondition(classify(direct) == .slow)
        let delayed = direct.filter { $0.route == .direct }.map {
            Sample(time: $0.time + 40_000_000, id: $0.id, route: .tls)
        }
        precondition(classify(direct + delayed) == .slow)
        let delayedDirect = delayed.map { Sample(time: $0.time, id: $0.id, route: .direct) }
        precondition(classify(stream(delay: 60_000_000) + delayedDirect) == .slow)
        let nextLap = direct.map { Sample(time: $0.time, id: $0.id + 512, route: $0.route) }
        precondition(classify(nextLap + delayed) == .slow)
        let slowSparse = (0...72).flatMap { i -> [Sample] in
            let t = UInt64(i) * 100_000_000, id = UInt64(i)
            return [Sample(time: t, id: id, route: .tls), Sample(time: t + 65_000_000, id: id, route: .bluetooth)]
        }
        precondition(classify(slowSparse) == .slow)
        let earlierBluetooth = stream(delay: 60_000_000).map { sample in
            Sample(time: sample.time, id: sample.id, route: sample.route == .tls ? .bluetooth : .tls)
        }
        precondition(classify(earlierBluetooth) == .healthy)

        // Given folders of saved captures, reproduce each one's first decision from its
        // receipt timestamps. The tags name lines of a saved mac.log.
        for folder in CommandLine.arguments.dropFirst() {
            let file = URL(fileURLWithPath: folder).appendingPathComponent("mac.log")
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            func report(_ tag: String) throws -> [String: Any]? {
                guard let row = lines.first(where: { $0.hasPrefix(tag + " ") }) else { return nil }
                return try JSONSerialization.jsonObject(with: Data(row.dropFirst(tag.count + 1).utf8)) as? [String: Any]
            }
            guard let screen = try report("MW_REJOIN_SCREEN"), let capture = try report("MW_SWIPE_RX"),
                  let streams = capture["receipts"] as? [String: [[UInt64]]] else { continue }
            var samples = [Sample]()
            for (name, rows) in streams where name == "tls" || name == "bluetooth" {
                samples += rows.map { Sample(time: $0[1], id: $0[0], route: name == "tls" ? .tls : .bluetooth) }
            }
            let decision = classify(samples)
            if screen["classification"] as? String == "poor" { precondition(decision == .slow, folder) }
        }
        print("Bluetooth delay threshold, first Wi-Fi arrivals, sparse input and reversed delivery checks passed.")
    }
}
