import CloudKit
import Foundation
import Testing
@testable import PeluCore

/// Shape of `agy usage --json` from Antigravity CLI 1.5.30. No account data.
private let cliReport = """
{
  "conversation_id": "",
  "status": "SUCCESS",
  "response": "Gemini Models\\tWeekly Limit Remaining\\t98%\\t2026-12-20T03:09:07Z\\n",
  "duration_seconds": 0,
  "num_turns": 0,
  "usage": {"input_tokens": 0, "output_tokens": 0, "thinking_tokens": 0, "cache_read_tokens": 0, "total_tokens": 0},
  "command": {
    "name": "usage",
    "data": {
      "description": "Within each group, models share a weekly limit and a 5-hour limit.",
      "groups": [
        {
          "name": "Gemini Models",
          "description": "Models within this group: Gemini 4 Neon",
          "buckets": [
            {
              "id": "gemini-weekly",
              "name": "Weekly Limit Remaining",
              "description": "You have used some of your weekly limit.",
              "window": "weekly",
              "remaining_fraction": 0.9780069589614868,
              "reset_time": "2026-12-20T03:09:07Z"
            },
            {
              "id": "gemini-5h",
              "name": "Five Hour Limit Remaining",
              "description": "You have used some of your 5-hour limit.",
              "window": "5h",
              "remaining_fraction": 0.9720276594161987,
              "reset_time": "2026-12-13T09:38:36Z"
            }
          ]
        },
        {
          "name": "Claude and GPT models",
          "description": "Models within this group: Claude Opus 5.5",
          "buckets": [
            {"id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 1},
            {"id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 1}
          ]
        }
      ]
    }
  }
}
"""

private let fetchedAt = Date(timeIntervalSince1970: 1_797_138_000) // 2026-12-13

@Test func antigravityCLIReportMapsToTwoWindows() throws {
    let status = try AntigravityUsageParser().parse(data: Data(cliReport.utf8), fetchedAt: fetchedAt)
    #expect(status.groups.map(\.name) == ["Gemini Models", "Claude and GPT models"])

    let metric = try #require(status.metric(at: fetchedAt))
    #expect(metric.provider == .antigravity)
    #expect(abs((metric.usedPercent ?? 0) - 2.797234) < 0.001)
    #expect(abs((metric.weeklyPercent ?? 0) - 2.199304) < 0.001)
    #expect(metric.primaryWindowDurationMins == 300)
    #expect(metric.secondaryWindowDurationMins == 7 * 24 * 60)
    #expect(metric.windowTitle(secondary: false) == "5 小時")
    #expect(metric.windowTitle(secondary: true) == "7 日")
    #expect(metric.dataSource == .officialQuota)
    #expect(metric.measuredAt == fetchedAt)
    #expect(metric.resetDate == Date(timeIntervalSince1970: 1_797_154_716)) // 2026-12-13T09:38:36Z
    #expect(metric.weeklyResetDate == Date(timeIntervalSince1970: 1_797_736_147)) // 2026-12-20T03:09:07Z
}

@Test func antigravityUsesMostConstrainedGroupPerCadence() throws {
    let json = cliReport
        .replacingOccurrences(of: "\"remaining_fraction\": 0.9720276594161987", with: "\"remaining_fraction\": 0.5")
        .replacingOccurrences(of: "\"remaining_fraction\": 0.9780069589614868", with: "\"remaining_fraction\": 0.3")
        .replacingOccurrences(of: "\"id\": \"3p-weekly\", \"name\": \"Weekly Limit Remaining\", \"window\": \"weekly\", \"remaining_fraction\": 1", with: "\"id\": \"3p-weekly\", \"name\": \"Weekly Limit Remaining\", \"window\": \"weekly\", \"remaining_fraction\": 0.4")
        .replacingOccurrences(of: "\"id\": \"3p-5h\", \"name\": \"Five Hour Limit Remaining\", \"window\": \"5h\", \"remaining_fraction\": 1", with: "\"id\": \"3p-5h\", \"name\": \"Five Hour Limit Remaining\", \"window\": \"5h\", \"remaining_fraction\": 0.2")
    let metric = try #require(try AntigravityUsageParser().parse(data: Data(json.utf8), fetchedAt: fetchedAt).metric(at: fetchedAt))

    // Claude/GPT's five-hour pool is the fullest; Gemini's weekly pool is.
    #expect(abs((metric.usedPercent ?? 0) - 80) < 0.001)
    #expect(abs((metric.weeklyPercent ?? 0) - 70) < 0.001)
    #expect(metric.resetDate == nil) // the 3p bucket has no reset_time
    #expect(metric.weeklyResetDate == Date(timeIntervalSince1970: 1_797_736_147))
    #expect(metric.status == .caution)
}

@Test func antigravityMissingFractionsAreUnknownNotZero() throws {
    let json = cliReport
        .replacingOccurrences(of: ",\n              \"remaining_fraction\": 0.9780069589614868", with: "")
        .replacingOccurrences(of: ",\n              \"remaining_fraction\": 0.9720276594161987", with: "")
        .replacingOccurrences(of: ", \"remaining_fraction\": 1", with: "")
    let status = try AntigravityUsageParser().parse(data: Data(json.utf8), fetchedAt: fetchedAt)
    #expect(status.groups.flatMap(\.buckets).allSatisfy { $0.remainingFraction == nil })
    #expect(status.metric(at: fetchedAt) == nil)
}

@Test func antigravityFallsBackToWeeklyWhenFiveHourUnknown() throws {
    let json = cliReport
        .replacingOccurrences(of: ",\n              \"remaining_fraction\": 0.9720276594161987", with: "")
        .replacingOccurrences(of: ", \"remaining_fraction\": 1", with: "")
    let metric = try #require(try AntigravityUsageParser().parse(data: Data(json.utf8), fetchedAt: fetchedAt).metric(at: fetchedAt))
    #expect(abs((metric.usedPercent ?? 0) - 2.199304) < 0.001)
    #expect(metric.weeklyPercent == nil)
    #expect(metric.primaryWindowDurationMins == 7 * 24 * 60)
    #expect(metric.resetDate == Date(timeIntervalSince1970: 1_797_736_147))
}

@Test func antigravityEpochResetMeansNoScheduledReset() throws {
    let json = cliReport.replacingOccurrences(
        of: "\"reset_time\": \"2026-12-13T09:38:36Z\"",
        with: "\"reset_time\": \"1970-01-01T00:00:00Z\""
    )
    let metric = try #require(try AntigravityUsageParser().parse(data: Data(json.utf8), fetchedAt: fetchedAt).metric(at: fetchedAt))
    #expect(metric.resetDate == nil)
}

@Test func antigravityDisabledBucketIsNotUsed() throws {
    let json = cliReport.replacingOccurrences(
        of: "\"window\": \"5h\",\n              \"remaining_fraction\": 0.9720276594161987,",
        with: "\"window\": \"5h\",\n              \"disabled\": true,\n              \"remaining_fraction\": 0.01,"
    )
    let metric = try #require(try AntigravityUsageParser().parse(data: Data(json.utf8), fetchedAt: fetchedAt).metric(at: fetchedAt))
    // The disabled 1%-remaining Gemini bucket must not become the headline.
    #expect(abs((metric.usedPercent ?? 0) - 0) < 0.001)
}

@Test func antigravityAcceptsDirectCamelCaseGroups() throws {
    let json = """
    {"groups":[
      {"displayName":"Gemini Models","buckets":[
        {"bucketId":"gemini-5h","displayName":"Five Hour Limit Remaining","window":"5h",
         "remainingFraction":0.25,"resetTime":"2026-12-13T09:38:36.123Z"}
      ]}
    ]}
    """
    let status = try AntigravityUsageParser().parse(data: Data(json.utf8), fetchedAt: fetchedAt)
    let metric = try #require(status.metric(at: fetchedAt))
    #expect(abs((metric.usedPercent ?? 0) - 75) < 0.001)
    #expect(abs((metric.resetDate?.timeIntervalSince1970 ?? 0) - 1_797_154_716.123) < 0.001)
}

@Test func antigravityRejectsUnsuccessfulOrUnrelatedReports() {
    let error = cliReport.replacingOccurrences(of: "\"status\": \"SUCCESS\"", with: "\"status\": \"ERROR\"")
    #expect(throws: ParserError.self) {
        try AntigravityUsageParser().parse(data: Data(error.utf8), fetchedAt: fetchedAt)
    }
    let otherCommand = cliReport.replacingOccurrences(of: "\"name\": \"usage\"", with: "\"name\": \"chat\"")
    #expect(throws: ParserError.self) {
        try AntigravityUsageParser().parse(data: Data(otherCommand.utf8), fetchedAt: fetchedAt)
    }
    #expect(throws: ParserError.self) {
        try AntigravityUsageParser().parse(data: Data("not json".utf8), fetchedAt: fetchedAt)
    }
}

@Test func antigravityVersionParsing() {
    #expect(AntigravityCLIVersion.parse("1.5.30\n") == AntigravityCLIVersion(major: 1, minor: 5, patch: 30))
    #expect(AntigravityCLIVersion.parse("1.5.30-beta") == nil)
    #expect(AntigravityCLIVersion.parse("agy 1.5.30") == nil)
    #expect(AntigravityCLIVersion.parse("1.5") == nil)
    #expect(AntigravityCLIVersion(major: 1, minor: 5, patch: 22)
        < AntigravityCLIVersion(major: 1, minor: 5, patch: 30))
}

private func antigravityMac(measuredAt: Date, percent: Double) -> MacSnapshot {
    MacSnapshot(macId: "m", label: "Mac", snapshot: UsageSnapshot(
        generatedAt: measuredAt,
        source: .local,
        metrics: [
            UsageMetric(provider: .claudeCode, usedPercent: 37),
            UsageMetric(provider: .codex, usedPercent: 10),
            UsageMetric(
                provider: .antigravity,
                usedPercent: percent,
                weeklyPercent: 12,
                primaryWindowDurationMins: 300,
                secondaryWindowDurationMins: 10080,
                measuredAt: measuredAt
            ),
        ]
    ))
}

@Test func antigravityTravelsInOutsideLegacyPayload() throws {
    let now = Date(timeIntervalSince1970: 1_797_138_000)
    let record = try MacSnapshotRecord.makeRecord(from: antigravityMac(measuredAt: now, percent: 42), bundleVersion: "test")

    // iOS 1.1 decodes `payload` as a strict array; it must stay Claude/Codex only.
    let payload = try #require(record["payload"] as? Data)
    #expect(try JSONDecoder.peluAPI.decode([UsageMetric].self, from: payload).map(\.provider) == [.claudeCode, .codex])

    let decoded = try MacSnapshotRecord.decode(record)
    #expect(decoded.snapshot.metric(for: .antigravity)?.usedPercent == 42)
    #expect(decoded.snapshot.metric(for: .antigravity)?.weeklyPercent == 12)
}

@Test func aggregateUsesNewestAntigravityMeasurement() {
    let old = Date(timeIntervalSince1970: 1_797_138_000)
    let new = old.addingTimeInterval(600)
    let aggregate = AggregateSnapshot(macs: [
        MacSnapshot(macId: "a", label: "A", snapshot: UsageSnapshot(generatedAt: old, source: .cloud, metrics: [
            UsageMetric(provider: .antigravity, usedPercent: 80, measuredAt: old),
        ])),
        MacSnapshot(macId: "b", label: "B", snapshot: UsageSnapshot(generatedAt: new, source: .cloud, metrics: [
            UsageMetric(provider: .antigravity, usedPercent: 5, measuredAt: new),
        ])),
    ])
    #expect(aggregate.displaySnapshot(at: new)?.metric(for: .antigravity)?.usedPercent == 5)
}

@Test func aggregateIgnoresAntigravityPlaceholderFromAnotherMac() {
    let measured = Date(timeIntervalSince1970: 1_797_138_000)
    let later = measured.addingTimeInterval(600)
    let aggregate = AggregateSnapshot(macs: [
        MacSnapshot(macId: "a", label: "A", snapshot: UsageSnapshot(generatedAt: measured, source: .cloud, metrics: [
            UsageMetric(provider: .antigravity, usedPercent: 12, weeklyPercent: 5, measuredAt: measured),
        ])),
        MacSnapshot(macId: "b", label: "B", snapshot: UsageSnapshot(generatedAt: later, source: .cloud, metrics: [
            UsageMetric(provider: .antigravity, usedPercent: nil, note: "正在讀取 Antigravity 用量"),
        ])),
    ])
    #expect(aggregate.displaySnapshot(at: later)?.metric(for: .antigravity)?.usedPercent == 12)
}

@Test func antigravityStatusFollowsFullerWindowAndZeroesAfterReset() throws {
    let now = Date(timeIntervalSince1970: 1_797_138_000)
    let metric = UsageMetric(
        provider: .antigravity,
        usedPercent: 10,
        weeklyPercent: 95,
        primaryWindowDurationMins: 300,
        secondaryWindowDurationMins: 10080,
        resetDate: now.addingTimeInterval(3600),
        weeklyResetDate: now.addingTimeInterval(7200),
        status: UsageStatus.from(percent: 95),
        measuredAt: now
    )
    #expect(metric.status == .warning)

    let after = metric.effective(at: now.addingTimeInterval(8000))
    #expect(after.usedPercent == 0)
    #expect(after.weeklyPercent == 0)
    #expect(after.status == .normal)
}