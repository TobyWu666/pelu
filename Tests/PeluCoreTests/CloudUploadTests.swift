import Foundation
import Testing
@testable import PeluCore

@Test func cloudHeartbeatIgnoresRefreshIdentityButSendsRealChanges() {
    let base = Calendar.current.startOfDay(for: Date())
    func reading(_ seconds: Double, percent: Double = 40, label: String = "Mac", cost: Decimal? = 0) -> MacSnapshot {
        let date = base.addingTimeInterval(seconds)
        let metric = UsageMetric(provider: .codex, usedPercent: percent, dailyCostUSD: cost, measuredAt: date)
        return MacSnapshot(macId: "a", label: label, snapshot: UsageSnapshot(generatedAt: date, source: .local, metrics: [metric]))
    }
    let saved = reading(0)
    #expect(saved.shouldUpload(after: nil))
    #expect(!reading(60).shouldUpload(after: saved))
    #expect(!reading(179).shouldUpload(after: saved))
    #expect(reading(180).shouldUpload(after: saved))
    #expect(reading(1, percent: 0).shouldUpload(after: saved))
    #expect(reading(1, label: "Renamed").shouldUpload(after: saved))
    #expect(reading(1, cost: 5).shouldUpload(after: saved))
    #expect(saved.shouldUpload(after: reading(-1)))
}
