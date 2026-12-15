import Foundation

/// Compare Bluetooth with the first Wi-Fi copy on the Mac's clock. A burst
/// counts once, at its newest movement. A consistently slow lane is reopened.
final class BluetoothDeliveryQuality {
    enum Route { case tls, direct, bluetooth }
    enum Decision { case healthy, slow }
    private typealias Arrival = (id: UInt64, time: UInt64)
    private var wifi = [Arrival?](repeating: nil, count: 512)
    private var bursts = [(id: UInt64, time: UInt64, lag: UInt64)]()
    private var start: UInt64?
    private var extended = false

    func receive(_ id: UInt64, via route: Route, at time: UInt64) -> Decision? {
        let duration: UInt64 = extended ? 4_000_000_000 : 2_000_000_000
        if let start, time - start >= duration {
            let decision = decision(since: start)
            self.start = nil
            bursts.removeAll(keepingCapacity: true)
            if let decision { return decision }
            // A slow link may provide fewer than twelve bursts per second. Keep the
            // same evidence requirement and observe longer when the first screen was sparse.
            extended = true
        }
        if start == nil { start = time }
        switch route {
        case .tls, .direct:
            let index = Int(id % UInt64(wifi.count))
            // A delayed duplicate must neither reset this ID's first arrival
            // nor displace a newer ID after the ring has wrapped.
            if let prior = wifi[index], prior.id > id || (prior.id == id && prior.time <= time) { break }
            wifi[index] = (id, time)
        case .bluetooth:
            var newest = id
            if let previous = bursts.last, time - previous.time <= 4_000_000 {
                newest = max(id, previous.id)
                bursts.removeLast()
            }
            let original = wifi[Int(newest % UInt64(wifi.count))]
            let lag: UInt64
            if let original, original.id == newest, original.time < time {
                lag = time - original.time
            } else {
                lag = 0
            }
            bursts.append((newest, time, lag))
        }
        return nil
    }

    private func decision(since start: UInt64) -> Decision? {
        func median(from lower: UInt64, until upper: UInt64) -> UInt64? {
            // The last four milliseconds can still belong to a burst that crosses the boundary.
            let lags: [UInt64] = bursts.compactMap { burst in
                let elapsed = burst.time - start
                guard elapsed >= lower, elapsed < upper - 4_000_000 else { return nil }
                return burst.lag
            }.sorted()
            guard lags.count >= 12 else { return nil }
            let left = lags[(lags.count - 1) / 2], right = lags[lags.count / 2]
            return left + (right - left) / 2
        }
        let split: UInt64 = extended ? 2_000_000_000 : 1_000_000_000
        guard let early = median(from: extended ? 0 : 300_000_000, until: split),
              let late = median(from: split, until: 2 * split) else { return nil }
        if min(early, late) >= 45_000_000 { return .slow }
        if max(early, late) < 45_000_000 { return .healthy }
        return nil
    }
}
