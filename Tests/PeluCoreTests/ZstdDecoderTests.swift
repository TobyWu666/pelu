import Foundation
import XCTest
@testable import PeluCore

final class ZstdDecoderTests: XCTestCase {
    private func fixture(_ base64: String) -> Data {
        Data(base64Encoded: base64, options: .ignoreUnknownCharacters)!
    }

    func testDecodesMultiBlockFrameFromReferenceEncoder() throws {
        let output = try ZstdDecoder.decompress(fixture(ZstdFixtureData.big))
        XCTAssertEqual(output, ZstdFixture.rollout())
    }

    func testDecodesConcatenatedFramesWithAndWithoutChecksum() throws {
        let part = ZstdFixture.rollout().prefix(3000)
        XCTAssertEqual(try ZstdDecoder.decompress(fixture(ZstdFixtureData.multi)), part + part)
    }

    func testStreamsInSmallReadsAndBoundedBlocks() throws {
        let compressed = fixture(ZstdFixtureData.big)
        var offset = 0
        var output = Data()
        var largestEmit = 0
        try ZstdDecoder.decompress(read: { count in
            let end = min(compressed.count, offset + min(count, 7))
            defer { offset = end }
            return compressed[offset..<end]
        }, emit: { bytes in
            largestEmit = max(largestEmit, bytes.count)
            output.append(bytes)
        })
        XCTAssertEqual(output, ZstdFixture.rollout())
        XCTAssertLessThanOrEqual(largestEmit, 128 * 1024)
    }

    func testRejectsTruncatedInputAndOversizedWindow() {
        let compressed = fixture(ZstdFixtureData.big)
        XCTAssertThrowsError(try ZstdDecoder.decompress(compressed.prefix(compressed.count - 10)))
        XCTAssertThrowsError(try ZstdDecoder.decompress(Data("not zstd".utf8)))
        XCTAssertThrowsError(try ZstdDecoder.decompress(compressed, maximumWindowBytes: 1 << 20)) { error in
            XCTAssertEqual(error as? ZstdDecoder.Failure, .unsupported("window too large"))
        }
    }

    func testJSONLReaderReadsCompressedRollouts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pelu-zstd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let now = ISO8601DateFormatter().date(from: "2026-11-20T12:00:00Z")!
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let directory = root.appendingPathComponent(String(format: "sessions/%d/%02d/%02d", parts.year!, parts.month!, parts.day!))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("rollout-test.jsonl.zst")
        try fixture(ZstdFixtureData.big).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)

        let reader = CodexJSONLReader(codexDirectory: root, now: { now })
        let snapshot = reader.readSnapshot()
        let expected = ZstdFixture.expectedTotals()
        XCTAssertEqual(snapshot.tokenUsage, expected)
        XCTAssertEqual(snapshot.metric.dataSource, .localEstimate)
        XCTAssertEqual(reader.lastReadStatistics.bytesRead, ZstdFixture.rollout().count)
        _ = reader.readSnapshot()
        XCTAssertEqual(reader.lastReadStatistics.bytesRead, 0, "Unchanged compressed rollouts must not be decoded again")
    }
}

/// Deterministic Codex-like rollout: `turn_context` + `token_count` events
/// with filler messages. `ZstdFixtureData` holds it compressed by `zstd`.
enum ZstdFixture {
    static func expectedTotals() -> CodexTokenUsage {
        var result = CodexTokenUsage.zero
        for line in rollout().split(separator: 10) {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = object["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Int] else { continue }
            result = CodexTokenUsage(inputTokens: total["input_tokens"]!, cachedInputTokens: total["cached_input_tokens"]!,
                                     outputTokens: total["output_tokens"]!)
        }
        return result
    }

    static func rollout() -> Data {
        let words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet", "kilo", "lima",
                     "mike", "november", "oscar", "papa", "quebec", "romeo", "sierra", "tango", "{", "}", "\\\"", "0x7f", "λ", "測試"]
        var seed: UInt32 = 12345
        func next() -> Int { seed = seed &* 1_664_525 &+ 1_013_904_223; return Int(seed >> 8) }
        var text = ""
        var input = 0, cached = 0, output = 0
        for index in 0..<600 {
            let minute = index / 20, second = index % 60
            let stamp = String(format: "2026-11-20T10:%02d:%02d.000Z", minute, second)
            if index % 50 == 0 {
                text += "{\"timestamp\":\"\(stamp)\",\"type\":\"turn_context\",\"payload\":{\"model\":\"\(index < 300 ? "gpt-6.2-sol" : "gpt-6.1-terra")\"}}\n"
            }
            if index % 5 == 0 {
                let li = 1000 + next() % 400_000, lc = min(li, next() % 300_000), lo = next() % 5000
                input += li; cached += lc; output += lo
                text += "{\"timestamp\":\"\(stamp)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":\(input),\"cached_input_tokens\":\(cached),\"output_tokens\":\(output),\"total_tokens\":\(input + output)},\"last_token_usage\":{\"input_tokens\":\(li),\"cached_input_tokens\":\(lc),\"output_tokens\":\(lo),\"total_tokens\":\(li + lo)}},\"rate_limits\":{\"primary\":{\"used_percent\":\(index / 10).0,\"window_minutes\":300,\"resets_at\":1795778198}}}}\n"
            } else {
                let filler = (0..<(5 + next() % 60)).map { _ in words[next() % words.count] }.joined(separator: " ")
                text += "{\"timestamp\":\"\(stamp)\",\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"text\":\"\(filler)\"}}\n"
            }
        }
        return Data(text.utf8)
    }
}
