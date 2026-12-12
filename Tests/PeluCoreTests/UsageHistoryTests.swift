import Foundation
import Testing
@testable import PeluCore

@Test func recordingTwiceOnSameDayOverwritesNotAppends() {
    var history = UsageHistory()
    let now = Date(timeIntervalSince1970: 1_800_000_000) // some Tuesday

    history.recordSnapshot(AggregateSnapshot.demo(now: now), now: now)
    history.recordSnapshot(AggregateSnapshot.demo(now: now.addingTimeInterval(3600)), now: now)

    #expect(history.entries.count == 1)
}

@Test func crossingMidnightCreatesNewEntry() {
    var history = UsageHistory()
    let calendar = Calendar(identifier: .gregorian)

    // Day 1: 23:50
    var components = DateComponents()
    components.year = 2026; components.month = 5; components.day = 20
    components.hour = 23; components.minute = 50; components.timeZone = .current
    let lateNight = calendar.date(from: components)!

    // Day 2: 00:10 (next calendar day)
    components.day = 21; components.hour = 0; components.minute = 10
    let nextMorning = calendar.date(from: components)!

    history.recordSnapshot(AggregateSnapshot.demo(), now: lateNight, calendar: calendar)
    history.recordSnapshot(AggregateSnapshot.demo(), now: nextMorning, calendar: calendar)

    #expect(history.entries.count == 2)
    // Newest first
    #expect(history.entries[0].date > history.entries[1].date)
}

@Test func emptyAggregateDoesNotOverwritePopulatedDay() {
    var history = UsageHistory()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    history.recordSnapshot(AggregateSnapshot.demo(now: now), now: now)
    let populated = history.entries.first?.macs ?? []
    #expect(!populated.isEmpty)

    // Simulate a CloudKit refresh that came back empty — common during
    // subscription registration races or temporary account hiccups.
    history.recordSnapshot(AggregateSnapshot(macs: []), now: now)

    #expect(history.entries.count == 1)
    #expect(history.entries[0].macs.count == populated.count)
}

@Test func historyKeepsOnly30Days() {
    var history = UsageHistory()
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    let calendar = Calendar(identifier: .gregorian)

    // 40 distinct days
    for offset in 0..<40 {
        let day = calendar.date(byAdding: .day, value: offset, to: base)!
        history.recordSnapshot(AggregateSnapshot.demo(), now: day, calendar: calendar)
    }

    #expect(history.entries.count == 30)
    // Entries are sorted newest-first, so [0] should be the most recent.
    let newest = history.entries[0].date
    let oldest = history.entries[29].date
    #expect(newest > oldest)
}

private func historyMac(_ id: String, at date: Date, metrics: [UsageMetric]) -> MacSnapshot {
    MacSnapshot(macId: id, label: id, snapshot: UsageSnapshot(generatedAt: date, source: .cloud, metrics: metrics))
}

@Test func unchangedCountersNeverBillYesterdayAgain() {
    let today = Calendar.current.startOfDay(for: Date())
    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
    let costs = [
        UsageMetric(provider: .claudeCode, usedPercent: 65, costTodayUSD: 5),
        UsageMetric(provider: .codex, usedPercent: 45,
                    tokenUsage: CodexTokenUsage(inputTokens: 0, cachedInputTokens: 0, outputTokens: 100_000))
    ]
    var history = UsageHistory()
    for date in [yesterday, today] {
        history.recordSnapshot(AggregateSnapshot(macs: [historyMac("a", at: date, metrics: costs)]), now: date)
    }
    let totals = history.dailyTotals(now: today)
    #expect(totals.map(\.claudeUSD) == [5, 0])
    #expect(totals.map(\.codexUSD) == [1, 0])
}

@Test func dailyEstimatesOverrideSessionTotalsAndSurviveCoding() throws {
    let today = Calendar.current.startOfDay(for: Date())
    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
    let buckets = [ClaudeCostBucket(hour: yesterday, usd: 12, tokens: 100),
                   ClaudeCostBucket(hour: today, usd: 3.5, tokens: 40)]
    let cost = UsageMetric(provider: .claudeCode, usedPercent: 42, costTodayUSD: 55)
        .withDailyCost(from: buckets, scannedAt: today, at: today)
    let codex = UsageMetric(provider: .codex, usedPercent: 35)
        .withDailyCost(from: buckets, scannedAt: today, at: today)
    #expect(cost.withDailyCost(from: buckets, scannedAt: yesterday, at: today).dailyCostUSD == 0)
    var history = UsageHistory()
    history.recordSnapshot(AggregateSnapshot(macs: [
        historyMac("a", at: yesterday, metrics: [UsageMetric(provider: .claudeCode, usedPercent: 10, costTodayUSD: 5)]),
        historyMac("b", at: yesterday, metrics: [UsageMetric(provider: .claudeCode, usedPercent: 30, costTodayUSD: 9)])
    ]), now: yesterday)
    history.recordSnapshot(AggregateSnapshot(macs: [
        historyMac("a", at: today, metrics: [cost, codex]),
        historyMac("b", at: today, metrics: [UsageMetric(provider: .claudeCode, usedPercent: 5, costTodayUSD: 2)]),
        historyMac("offline", at: yesterday, metrics: [cost])
    ]), now: today)
    let data = try JSONEncoder.peluAPI.encode(history)
    let totals = try JSONDecoder.peluAPI.decode(UsageHistory.self, from: data).dailyTotals(now: today)
    #expect(totals.map(\.claudeUSD) == [14, 5.5])
    #expect(totals.map(\.codexUSD) == [0, 3.5])
}
