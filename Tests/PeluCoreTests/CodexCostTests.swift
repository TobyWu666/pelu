import Foundation
import XCTest
@testable import PeluCore

final class CodexCostTests: XCTestCase {
    func testPricesFollowPublishedTableAndLongContext() throws {
        let sol = try XCTUnwrap(CodexModelPrice.forModel("gpt-6.2-sol"))
        // 100K fresh input, 50K cached, 1K output at short-context rates.
        let short = CodexRequestUsage(input: 150_000, cachedInput: 50_000, output: 1_000)
        XCTAssertEqual(sol.cost(short), 0.2 + 0.005 + 0.01, accuracy: 1e-9)
        // Over 272K input: long-context rates for the whole request.
        let long = CodexRequestUsage(input: 300_000, cachedInput: 200_000, output: 1_000)
        XCTAssertEqual(sol.cost(long), 0.4 + 0.04 + 0.015, accuracy: 1e-9)

        XCTAssertEqual(CodexModelPrice.forModel("GPT-6.1-terra-2026-11-01"), CodexModelPrice.forModel("gpt-6.1-terra"))
        XCTAssertNotEqual(CodexModelPrice.forModel("gpt-6-sol"), CodexModelPrice.forModel("gpt-6.2-sol"))
        XCTAssertNil(CodexModelPrice.forModel("codex-auto-review"))
        XCTAssertNil(CodexModelPrice.forModel("gpt-6.2-solar"))
    }

    func testPlanFromQuotaPlanType() {
        XCTAssertEqual(CodexPlan(planType: .plus), .plus)
        XCTAssertEqual(CodexPlan(planType: .pro), .pro)
        XCTAssertEqual(CodexPlan(planType: .team), .business)
        XCTAssertNil(CodexPlan(planType: .free))
        XCTAssertNil(CodexPlan(planType: nil))
        XCTAssertEqual(CodexPlan.pro.monthlyUSD, 200)
    }

    func testReaderPricesRequestsOncePerModelAndSkipsRepeats() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pelu-codex-cost-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ISO8601DateFormatter().date(from: "2026-11-20T12:00:00Z")!
        let lines = [
            context("gpt-6.2-sol"),
            tokenCount("2026-11-20T10:00:00.000Z", total: 1_000_000, input: 1_000_000, cached: 0, output: 0),
            tokenCount("2026-11-20T10:00:01.000Z", total: 1_000_000, input: 1_000_000, cached: 0, output: 0), // repeat
            "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":null}}",
            context("codex-auto-review"),
            tokenCount("2026-11-20T11:30:00.000Z", total: 1_500_000, input: 400_000, cached: 0, output: 100_000),
            context("gpt-6.1-terra"),
            tokenCount("2026-11-20T11:40:00.000Z", total: 2_500_000, input: 0, cached: 0, output: 1_000_000),
            tokenCount("2026-09-01T00:00:00.000Z", total: 9_000_000, input: 1, cached: 0, output: 1), // too old
        ]
        let directory = root.appendingPathComponent("sessions/2026/11/20")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("rollout-a.jsonl")
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        // A fork copies the same events into a second file: counted once.
        try Data(lines.joined(separator: "\n").utf8).write(to: directory.appendingPathComponent("rollout-b.jsonl"))

        let reader = CodexCostReader(codexDirectory: root)
        let summary = reader.scan(now: now, calendar: Self.utc)
        // 1M fresh input on a long-context request at $4/M; 1M output at $5/M.
        XCTAssertEqual(summary.usdByModel["gpt-6.2-sol"] ?? 0, 4, accuracy: 1e-9)
        XCTAssertEqual(summary.usdByModel["gpt-6.1-terra"] ?? 0, 5, accuracy: 1e-9)
        XCTAssertEqual(summary.unpricedTokens, 500_000)
        XCTAssertEqual(summary.buckets.map(\.tokens), [1_000_000, 1_500_000])
        XCTAssertEqual(summary.usd(since: now.addingTimeInterval(-3600)), 5, accuracy: 1e-9)
        XCTAssertEqual(reader.scan(now: now, calendar: Self.utc), summary)
    }

    func testReaderReadsCompressedRollouts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pelu-codex-cost-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(base64Encoded: ZstdFixtureData.big, options: .ignoreUnknownCharacters)!
            .write(to: directory.appendingPathComponent("rollout-z.jsonl.zst"))

        let summary = CodexCostReader(codexDirectory: root).scan(now: ISO8601DateFormatter().date(from: "2026-11-21T00:00:00Z")!)
        let tokens = summary.buckets.reduce(0) { $0 + $1.tokens }
        let expected = ZstdFixture.expectedTotals()
        XCTAssertEqual(tokens, expected.inputTokens + expected.outputTokens)
        XCTAssertEqual(Set(summary.usdByModel.keys), ["gpt-6.2-sol", "gpt-6.1-terra"])
    }

    func testAccountUsageParsesDailyBuckets() throws {
        let json = """
        {"summary":{"lifetimeTokens":3334297923,"peakDailyTokens":1},
         "dailyUsageBuckets":[{"startDate":"2026-12-04","tokens":104511154},{"startDate":"2026-12-03","tokens":127618442},
                              {"startDate":"bad","tokens":1}],
         "threadUsage":null}
        """
        let usage = try CodexAccountTokenUsage(responseData: Data(json.utf8), fetchedAt: Date(), calendar: Self.utc)
        XCTAssertEqual(usage.days.map(\.tokens), [127_618_442, 104_511_154])
        XCTAssertEqual(usage.lifetimeTokens, 3_334_297_923)
        let dec4 = ISO8601DateFormatter().date(from: "2026-12-04T15:00:00Z")!
        XCTAssertEqual(usage.tokens(since: dec4, calendar: Self.utc), 104_511_154)

        let empty = try CodexAccountTokenUsage(responseData: Data("{\"summary\":{}}".utf8), fetchedAt: Date())
        XCTAssertTrue(empty.days.isEmpty)
        XCTAssertNil(empty.lifetimeTokens)
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func context(_ model: String) -> String {
        "{\"timestamp\":\"2026-11-20T09:00:00.000Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"\(model)\",\"cwd\":\"/x\"}}"
    }

    private func tokenCount(_ stamp: String, total: Int, input: Int, cached: Int, output: Int) -> String {
        """
        {"timestamp":"\(stamp)","type":"event_msg","payload":{"type":"token_count","info":{\
        "total_token_usage":{"input_tokens":\(total),"cached_input_tokens":0,"output_tokens":0,"total_tokens":\(total)},\
        "last_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cached),"output_tokens":\(output),"total_tokens":\(input + output)}}}}
        """
    }
}
