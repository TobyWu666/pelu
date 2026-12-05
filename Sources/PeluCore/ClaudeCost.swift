import Foundation

/// Public Claude API prices (USD per million tokens), to turn Claude Code's
/// logged token counts into "what this would have cost on the API".
/// Cache writes follow the API's multipliers: 1.25× input for 5 minutes,
/// 2× for an hour.
public struct ClaudeModelPrice: Equatable, Sendable {
    public let input: Double
    public let output: Double
    public let cacheRead: Double

    public static func forModel(_ model: String) -> ClaudeModelPrice? {
        let id = model.lowercased()
        func has(_ part: String) -> Bool { id.contains(part) }
        func price(_ input: Double, _ output: Double, read: Double? = nil) -> ClaudeModelPrice {
            ClaudeModelPrice(input: input, output: output, cacheRead: read ?? input * 0.1)
        }
        if has("fable-5-2") || has("mythos-5-2") { return price(8, 40, read: 0.20) }
        if has("fable") || has("mythos") { return price(10, 50) }
        if has("opus-5-5") { return price(4, 20, read: 0.20) }
        if has("opus-5") || has("opus-4-8") || has("opus-4-7") || has("opus-4-6") || has("opus-4-5") { return price(5, 25) }
        if has("opus") { return price(15, 75) }
        if has("sonnet-5-5") { return price(2, 10, read: 0.10) }
        if has("sonnet-5") { return price(2, 10) }
        if has("sonnet") { return price(3, 15) }
        if has("haiku-5-5") { return price(0.10, 0.50, read: 0.01) }
        if has("haiku-4") { return price(1, 5) }
        if has("haiku") { return price(0.80, 4) }
        return nil
    }

    func cost(_ usage: ClaudeTokenUsage) -> Double {
        let perToken = 1.0 / 1_000_000
        return (Double(usage.input) * input
            + Double(usage.output) * output
            + Double(usage.cacheWrite5m) * input * 1.25
            + Double(usage.cacheWrite1h) * input * 2
            + Double(usage.cacheRead) * cacheRead) * perToken
    }
}

public struct ClaudeTokenUsage: Equatable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheWrite5m = 0
    public var cacheWrite1h = 0
    public var cacheRead = 0
    public var total: Int { input + output + cacheWrite5m + cacheWrite1h + cacheRead }
}

/// Claude subscription, for「省下多少」.
public enum ClaudePlan: String, CaseIterable, Sendable {
    case pro, max5, max20

    /// USD per month.
    public var monthlyUSD: Double {
        switch self {
        case .pro: 20
        case .max5: 100
        case .max20: 200
        }
    }

    public var title: String {
        switch self {
        case .pro: "Pro"
        case .max5: "Max 5x"
        case .max20: "Max 20x"
        }
    }

    /// From Claude Code's stored login (`subscriptionType`, `rateLimitTier`).
    public init?(subscriptionType: String?, rateLimitTier: String?) {
        switch subscriptionType?.lowercased() {
        case "pro": self = .pro
        case "max": self = (rateLimitTier?.contains("20x") ?? false) ? .max20 : .max5
        default: return nil
        }
    }
}

/// One hour of API-equivalent spend.
public struct ClaudeCostBucket: Equatable, Sendable, Identifiable {
    public let hour: Date
    public let usd: Double
    public let tokens: Int
    public var id: Date { hour }

    public init(hour: Date, usd: Double, tokens: Int) {
        self.hour = hour
        self.usd = usd
        self.tokens = tokens
    }
}

public struct ClaudeCostSummary: Equatable, Sendable {
    public let buckets: [ClaudeCostBucket]
    /// API-equivalent USD per model family, over everything read.
    public let usdByModel: [String: Double]
    public let scannedAt: Date

    public func usd(since start: Date) -> Double {
        buckets.filter { $0.hour >= start }.reduce(0) { $0 + $1.usd }
    }
}

/// Reads token counts from Claude Code's session logs
/// (`~/.claude/projects/**/*.jsonl`) and prices them. Only `message.usage`,
/// `message.model`, ids and timestamps are decoded; nothing else is kept.
/// Files that haven't changed since the last scan aren't read again.
public final class ClaudeCostReader: @unchecked Sendable {
    public static let window: TimeInterval = 31 * 86400

    private let root: URL
    private let lock = NSLock()
    private var files: [String: FileEntry] = [:]

    private struct FileEntry {
        let modified: Date
        let size: Int
        let replies: [String: Reply]
    }

    struct Reply: Equatable {
        let date: Date
        let model: String
        let usd: Double
        let tokens: Int
    }

    public init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")) {
        self.root = root
    }

    public func scan(now: Date = Date(), calendar: Calendar = .current) -> ClaudeCostSummary {
        let since = now.addingTimeInterval(-Self.window)
        var seen = Set<String>()
        var replies: [String: Reply] = [:]
        lock.withLock {
            var kept: [String: FileEntry] = [:]
            for url in Self.logFiles(under: root, modifiedSince: since) {
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let modified = values.contentModificationDate, let size = values.fileSize else { continue }
                let entry: FileEntry
                if let cached = files[url.path], cached.modified == modified, cached.size == size {
                    entry = cached
                } else {
                    entry = autoreleasepool {
                        FileEntry(modified: modified, size: size, replies: Self.read(url))
                    }
                }
                kept[url.path] = entry
                // Resumed sessions copy earlier replies into a new file.
                for (id, reply) in entry.replies where reply.date >= since && seen.insert(id).inserted {
                    replies[id] = reply
                }
            }
            files = kept
        }
        var byHour: [Date: (usd: Double, tokens: Int)] = [:]
        var byModel: [String: Double] = [:]
        for reply in replies.values {
            let hour = calendar.dateInterval(of: .hour, for: reply.date)?.start ?? reply.date
            byHour[hour, default: (0, 0)].usd += reply.usd
            byHour[hour, default: (0, 0)].tokens += reply.tokens
            byModel[Self.family(reply.model), default: 0] += reply.usd
        }
        return ClaudeCostSummary(
            buckets: byHour.map { ClaudeCostBucket(hour: $0.key, usd: $0.value.usd, tokens: $0.value.tokens) }
                .sorted { $0.hour < $1.hour },
            usdByModel: byModel,
            scannedAt: now
        )
    }

    static func logFiles(under root: URL, modifiedSince since: Date) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true, (values?.contentModificationDate ?? .distantPast) >= since else { continue }
            result.append(url)
        }
        return result
    }

    static func read(_ url: URL) -> [String: Reply] {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return [:] }
        return parse(data)
    }

    private static let usageMarker = Data("\"usage\"".utf8)
    private static let newline = UInt8(ascii: "\n")

    static func parse(_ data: Data) -> [String: Reply] {
        var result: [String: Reply] = [:]
        let decoder = JSONDecoder()
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: newline) ?? data.endIndex
            let line = data[start..<end]
            start = end < data.endIndex ? data.index(after: end) : end
            guard line.count < 8 << 20, line.range(of: usageMarker) != nil,
                  let entry = try? decoder.decode(LogLine.self, from: line),
                  entry.type == "assistant", let message = entry.message, let usage = message.usage,
                  let model = message.model, let date = entry.timestamp.flatMap(parseDate) else { continue }
            // One reply is logged once per content block, each with the same usage.
            let id = (message.id ?? "") + ":" + (entry.requestId ?? "")
            guard id != ":" else { continue }
            let tokens = usage.tokens
            let price = ClaudeModelPrice.forModel(model)
            let speed = usage.speed == "fast" ? 2.0 : 1.0
            result[id] = Reply(date: date, model: model, usd: (price?.cost(tokens) ?? 0) * speed, tokens: tokens.total)
        }
        return result
    }

    static func family(_ model: String) -> String {
        let id = model.lowercased()
        for name in ["fable", "mythos", "opus", "sonnet", "haiku"] where id.contains(name) {
            return name.prefix(1).uppercased() + name.dropFirst()
        }
        return "其他"
    }

    private static func parseDate(_ text: String) -> Date? {
        let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? withFraction.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    private struct LogLine: Decodable {
        let type: String?
        let timestamp: String?
        let requestId: String?
        let message: Message?
    }

    private struct Message: Decodable {
        let id: String?
        let model: String?
        let usage: Usage?
    }

    private struct Usage: Decodable {
        let input_tokens: Int?
        let output_tokens: Int?
        let cache_creation_input_tokens: Int?
        let cache_read_input_tokens: Int?
        let cache_creation: CacheCreation?
        let speed: String?

        var tokens: ClaudeTokenUsage {
            var usage = ClaudeTokenUsage()
            usage.input = input_tokens ?? 0
            usage.output = output_tokens ?? 0
            usage.cacheRead = cache_read_input_tokens ?? 0
            let written = cache_creation_input_tokens ?? 0
            if let split = cache_creation {
                usage.cacheWrite1h = split.ephemeral_1h_input_tokens ?? 0
                usage.cacheWrite5m = split.ephemeral_5m_input_tokens ?? max(0, written - usage.cacheWrite1h)
            } else {
                usage.cacheWrite5m = written
            }
            return usage
        }
    }

    private struct CacheCreation: Decodable {
        let ephemeral_5m_input_tokens: Int?
        let ephemeral_1h_input_tokens: Int?
    }
}
