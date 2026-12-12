import Foundation

/// Fetches drive the idle counter. Cache notifications can wake idle polling
/// when quota changes, but never trigger an immediate second read.
public struct DashboardPolling: Sendable {
    private var lastSignature: [String]?
    private var stableTicks = 0
    public private(set) var nextPoll: Date?

    public init() {}

    public mutating func didFetch(_ aggregate: AggregateSnapshot, restart: Bool, now: Date = Date()) {
        let current = signature(aggregate)
        stableTicks = !restart && current == lastSignature ? stableTicks + 1 : 0
        lastSignature = current
        var interval: TimeInterval = stableTicks >= 5 ? 300 : 60
        // A heartbeat may already be several minutes old at fetch time.
        // Check again before the dashboard's five-minute offline threshold,
        // even when a silent push is delayed.
        if let latest = aggregate.newestGeneratedAt {
            let age = now.timeIntervalSince(latest)
            if (0..<300).contains(age) {
                interval = min(interval, max(60, 290 - age))
            }
        }
        nextPoll = now.addingTimeInterval(interval)
    }

    public mutating func didReceiveUpdate(_ aggregate: AggregateSnapshot, now: Date = Date()) {
        guard signature(aggregate) != lastSignature else { return }
        didFetch(aggregate, restart: true, now: now)
    }

    public mutating func didFail(now: Date = Date()) {
        stableTicks = 0
        nextPoll = now.addingTimeInterval(60)
    }

    private func signature(_ aggregate: AggregateSnapshot) -> [String] {
        aggregate.macs.flatMap { mac in
            mac.snapshot.metrics.map { metric in
                let primary = metric.usedPercent?.rounded() ?? -1
                let secondary = metric.weeklyPercent?.rounded() ?? -1
                return "\(mac.macId)|\(metric.provider.rawValue)|\(primary)|\(secondary)"
            }
        }.sorted()
    }
}
