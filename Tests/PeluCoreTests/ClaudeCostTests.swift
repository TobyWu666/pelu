import Foundation
import Testing
@testable import PeluCore

private func reply(id: String, request: String, model: String = "claude-opus-5-5", at time: String,
                   input: Int = 0, output: Int = 0, write5m: Int = 0, write1h: Int = 0, read: Int = 0, speed: String = "standard") -> String {
    """
    {"type":"assistant","timestamp":"\(time)","requestId":"\(request)","message":{"id":"\(id)","model":"\(model)","content":[{"type":"text","text":"usage words"}],"usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_creation_input_tokens":\(write5m + write1h),"cache_read_input_tokens":\(read),"cache_creation":{"ephemeral_5m_input_tokens":\(write5m),"ephemeral_1h_input_tokens":\(write1h)},"speed":"\(speed)"}}}
    """
}

@Test func claudeCostPricesEachReplyOnce() throws {
    let lines = [
        #"{"type":"user","timestamp":"2026-12-05T01:00:00.000Z","message":{"role":"user","content":"hi"}}"#,
        reply(id: "m1", request: "r1", at: "2026-12-05T01:00:01.500Z", input: 1_000_000, output: 100_000),
        // Same reply logged again for its next content block.
        reply(id: "m1", request: "r1", at: "2026-12-05T01:00:02.000Z", input: 1_000_000, output: 100_000),
        reply(id: "m2", request: "r2", model: "claude-sonnet-5-5", at: "2026-12-05T02:10:00Z",
              write5m: 1_000_000, write1h: 1_000_000, read: 1_000_000),
        reply(id: "m3", request: "r3", at: "2026-12-05T02:20:00Z", output: 1_000_000, speed: "fast"),
        "not json",
    ]
    let replies = ClaudeCostReader.parse(Data(lines.joined(separator: "\n").utf8))
    #expect(replies.count == 3)
    // Opus 5.5: $4 input + 0.1M × $20 output.
    #expect(abs((replies["m1:r1"]?.usd ?? 0) - 6) < 0.0001)
    // Sonnet 5.5: 1.25 × $2 + 2 × $2 + $0.10.
    #expect(abs((replies["m2:r2"]?.usd ?? 0) - 6.6) < 0.0001)
    // Fast mode doubles the price.
    #expect(abs((replies["m3:r3"]?.usd ?? 0) - 40) < 0.0001)
}

@Test func claudeCostSumsByHourAndSkipsCopiedReplies() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pelu-cost-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = folder.appendingPathComponent("project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let first = reply(id: "m1", request: "r1", at: "2026-12-05T01:00:00Z", input: 1_000_000)
    try first.write(to: project.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
    // A resumed session repeats the earlier reply.
    try [first, reply(id: "m2", request: "r2", at: "2026-12-05T01:30:00Z", input: 500_000)]
        .joined(separator: "\n").write(to: project.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = try Date("2026-12-05T03:00:00Z", strategy: .iso8601)
    let reader = ClaudeCostReader(root: folder)
    let summary = reader.scan(now: now, calendar: calendar)
    #expect(summary.buckets.count == 1)
    #expect(abs(summary.usd(since: .distantPast) - 6) < 0.0001)
    #expect(summary.usdByModel.keys.sorted() == ["Opus"])
    // Unchanged files come from the cache and give the same answer.
    #expect(reader.scan(now: now, calendar: calendar) == summary)
}

@Test func claudePricesCoverKnownModels() {
    #expect(ClaudeModelPrice.forModel("claude-opus-5-5")?.input == 4)
    #expect(ClaudeModelPrice.forModel("claude-sonnet-4-6")?.output == 15)
    #expect(ClaudeModelPrice.forModel("claude-haiku-5-5")?.cacheRead == 0.01)
    #expect(ClaudeModelPrice.forModel("<synthetic>") == nil)
}
