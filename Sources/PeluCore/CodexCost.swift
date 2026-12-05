import Foundation

/// OpenAI API Standard-tier prices (USD per million tokens), from
/// https://developers.openai.com/api/docs/pricing (checked 2026-12-05).
/// Requests over 272K input tokens are billed at the long-context rates.
/// Codex logs no service tier for Standard, so Fast / Priority isn't priced.
public struct CodexModelPrice: Equatable, Sendable {
    public let input: Double
    public let cachedInput: Double
    public let output: Double
    public let longInput: Double
    public let longCachedInput: Double
    public let longOutput: Double
    /// 30-minute cache write.
    public let cacheWrite: Double

    public static let longContextThreshold = 272_000

    private static let table: [(String, CodexModelPrice)] = [
        ("gpt-6.2-astra", .init(8, 0.40, 40, 16, 0.80, 60, write: 10)),
        ("gpt-6.2-sol", .init(2, 0.10, 10, 4, 0.20, 15, write: 2.50)),
        ("gpt-6.1-terra", .init(1, 0.05, 5, 2, 0.10, 7.50, write: 1.25)),
        ("gpt-6.1-sol", .init(2, 0.10, 10, 4, 0.20, 15, write: 2.50)),
        ("gpt-6-astra", .init(10, 1, 50, 20, 2, 75, write: 12.50)),
        ("gpt-6-sol", .init(2, 0.20, 10, 4, 0.40, 15, write: 2.50)),
        ("gpt-6-luna", .init(0.10, 0.01, 0.50, 0.20, 0.02, 0.75, write: 0.125)),
        ("gpt-5.6-sol", .init(5, 0.50, 30, 10, 1, 45, write: 6.25)),
        ("gpt-5.6-terra", .init(2, 0.20, 12, 4, 0.40, 18, write: 2.50)),
        ("gpt-5.6-luna", .init(0.20, 0.02, 1.20, 0.40, 0.04, 1.80, write: 0.25)),
        // No long-context or cache-write price is published for it.
        ("gpt-5.3-codex", .init(1.75, 0.175, 14, 1.75, 0.175, 14, write: 1.75)),
    ]

    private init(_ input: Double, _ cachedInput: Double, _ output: Double,
                 _ longInput: Double, _ longCachedInput: Double, _ longOutput: Double, write: Double) {
        self.input = input
        self.cachedInput = cachedInput
        self.output = output
        self.longInput = longInput
        self.longCachedInput = longCachedInput
        self.longOutput = longOutput
        cacheWrite = write
    }

    /// Exact model id, or one with a suffix (`gpt-6.2-sol-2026-11-01`).
    /// Unpublished models (e.g. `codex-auto-review`) return nil.
    public static func forModel(_ model: String) -> CodexModelPrice? {
        let id = model.lowercased()
        return table.first { id == $0.0 || id.hasPrefix($0.0 + "-") }?.1
    }

    /// One request's `last_token_usage`. `input` includes cached and
    /// cache-write tokens; `output` includes reasoning.
    func cost(_ usage: CodexRequestUsage) -> Double {
        let long = usage.input > Self.longContextThreshold
        let fresh = max(0, usage.input - usage.cachedInput - usage.cacheWrite)
        return (Double(fresh) * (long ? longInput : input)
            + Double(usage.cachedInput) * (long ? longCachedInput : cachedInput)
            + Double(usage.cacheWrite) * cacheWrite
            + Double(usage.output) * (long ? longOutput : output)) / 1_000_000
    }
}

struct CodexRequestUsage: Equatable, Sendable {
    var input = 0
    var cachedInput = 0
    var cacheWrite = 0
    var output = 0
    var total: Int { input + output }
}

/// ChatGPT subscription, for「省下多少」. Business is the monthly-billed
/// Standard seat.
public enum CodexPlan: String, CaseIterable, Sendable {
    case plus, pro, business

    public var monthlyUSD: Double {
        switch self {
        case .plus: 20
        case .pro: 200
        case .business: 25
        }
    }

    public var title: String {
        switch self {
        case .plus: "Plus"
        case .pro: "Pro"
        case .business: "Business"
        }
    }

    /// From the plan type `account/rateLimits/read` reports.
    public init?(planType: CodexQuotaSnapshot.PlanType?) {
        switch planType {
        case .plus: self = .plus
        case .pro: self = .pro
        case .team, .business: self = .business
        default: return nil
        }
    }
}

public struct CodexCostSummary: Equatable, Sendable {
    /// Hourly API-equivalent spend (same bucket shape as Claude's).
    public let buckets: [ClaudeCostBucket]
    /// API-equivalent USD per model, over everything read.
    public let usdByModel: [String: Double]
    /// Tokens from models without a published API price.
    public let unpricedTokens: Int
    public let scannedAt: Date

    public func usd(since start: Date) -> Double {
        buckets.filter { $0.hour >= start }.reduce(0) { $0 + $1.usd }
    }
}

/// Account-wide daily token totals from Codex app-server `account/usage/read`.
public struct CodexAccountTokenUsage: Equatable, Sendable {
    public struct Day: Equatable, Sendable, Identifiable {
        /// Local midnight of `startDate`.
        public let date: Date
        public let tokens: Int
        public var id: Date { date }

        public init(date: Date, tokens: Int) {
            self.date = date
            self.tokens = tokens
        }
    }

    public let days: [Day]
    public let lifetimeTokens: Int?
    public let fetchedAt: Date

    public init(days: [Day], lifetimeTokens: Int?, fetchedAt: Date) {
        self.days = days
        self.lifetimeTokens = lifetimeTokens
        self.fetchedAt = fetchedAt
    }

    init(responseData: Data, fetchedAt: Date, calendar: Calendar = .current) throws {
        struct Response: Decodable {
            struct Bucket: Decodable { let startDate: String; let tokens: Int }
            struct Summary: Decodable { let lifetimeTokens: Int? }
            let dailyUsageBuckets: [Bucket]?
            let summary: Summary?
        }
        let response = try JSONDecoder().decode(Response.self, from: responseData)
        let days = (response.dailyUsageBuckets ?? []).compactMap { bucket -> Day? in
            let parts = bucket.startDate.prefix(10).split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
            return Day(date: date, tokens: max(0, bucket.tokens))
        }
        self.init(days: days.sorted { $0.date < $1.date }, lifetimeTokens: response.summary?.lifetimeTokens, fetchedAt: fetchedAt)
    }

    public func tokens(since start: Date, calendar: Calendar = .current) -> Int {
        let first = calendar.startOfDay(for: start)
        return days.filter { $0.date >= first }.reduce(0) { $0 + $1.tokens }
    }
}

/// Prices the per-request `last_token_usage` of every `token_count` event in
/// Codex rollouts (`~/.codex/sessions/**` and `archived_sessions`, plain or
/// `.zst`) modified in the last 31 days, using the model of the preceding
/// `turn_context`. Only those two event types are decoded; nothing else is
/// kept. Unchanged files aren't read again.
///
/// Only threads that ran on this Mac have rollouts here; cloud / remote
/// threads show up in `CodexAccountTokenUsage` instead.
public final class CodexCostReader: @unchecked Sendable {
    public static let window: TimeInterval = 31 * 86400
    static let maximumLineBytes = 1024 * 1024

    private let roots: [URL]
    private let lock = NSLock()
    private var files: [String: FileEntry] = [:]

    private struct FileEntry {
        let modified: Date
        let size: Int
        let requests: [String: Request]
    }

    struct Request: Equatable {
        let date: Date
        let model: String
        let usage: CodexRequestUsage
    }

    public init(codexDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")) {
        roots = [codexDirectory.appendingPathComponent("sessions"), codexDirectory.appendingPathComponent("archived_sessions")]
    }

    public func scan(now: Date = Date(), calendar: Calendar = .current) -> CodexCostSummary {
        let since = now.addingTimeInterval(-Self.window)
        var requests: [String: Request] = [:]
        lock.withLock {
            var kept: [String: FileEntry] = [:]
            for url in roots.flatMap({ Self.rolloutFiles(under: $0, modifiedSince: since) }) {
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let modified = values.contentModificationDate, let size = values.fileSize else { continue }
                let entry: FileEntry
                if let cached = files[url.path], cached.modified == modified, cached.size == size {
                    entry = cached
                } else {
                    entry = FileEntry(modified: modified, size: size, requests: Self.read(url))
                }
                kept[url.path] = entry
                // Forked threads copy earlier events into a new file.
                for (key, request) in entry.requests where request.date >= since && requests[key] == nil {
                    requests[key] = request
                }
            }
            files = kept
        }
        var byHour: [Date: (usd: Double, tokens: Int)] = [:]
        var byModel: [String: Double] = [:]
        var unpriced = 0
        for request in requests.values {
            let hour = calendar.dateInterval(of: .hour, for: request.date)?.start ?? request.date
            let price = CodexModelPrice.forModel(request.model)
            let usd = price?.cost(request.usage) ?? 0
            if price == nil { unpriced += request.usage.total }
            byHour[hour, default: (0, 0)].usd += usd
            byHour[hour, default: (0, 0)].tokens += request.usage.total
            if price != nil { byModel[request.model, default: 0] += usd }
        }
        return CodexCostSummary(
            buckets: byHour.map { ClaudeCostBucket(hour: $0.key, usd: $0.value.usd, tokens: $0.value.tokens) }
                .sorted { $0.hour < $1.hour },
            usdByModel: byModel,
            unpricedTokens: unpriced,
            scannedAt: now
        )
    }

    static func rolloutFiles(under root: URL, modifiedSince since: Date) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator where CodexRollout.isRolloutFile(url) {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true, (values?.contentModificationDate ?? .distantPast) >= since else { continue }
            result.append(url)
        }
        return result
    }

    static func read(_ url: URL) -> [String: Request] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? handle.close() }
        var parser = Parser()
        do {
            try CodexRollout.forEachLine(in: handle, compressed: CodexRollout.isCompressed(url),
                                         maximumLineBytes: maximumLineBytes) { parser.accept($0) }
        } catch {
            // Keep what decoded before a truncated or corrupt tail.
        }
        return parser.requests
    }

    /// Feed rollout lines in order.
    struct Parser {
        private(set) var requests: [String: Request] = [:]
        private var model = ""
        private var previousTotal: [String: Int]?

        private static let tokenCountMarker = Data("\"token_count\"".utf8)
        private static let turnContextMarker = Data("\"turn_context\"".utf8)

        mutating func accept(_ line: Data) {
            let isTokenCount = line.range(of: Self.tokenCountMarker) != nil
            guard isTokenCount || line.range(of: Self.turnContextMarker) != nil,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = object["payload"] as? [String: Any] else { return }
            if object["type"] as? String == "turn_context" {
                if let model = payload["model"] as? String { self.model = model }
                return
            }
            guard object["type"] as? String == "event_msg", payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let total = (info["total_token_usage"] as? [String: Any]).map(Self.integers),
                  let last = (info["last_token_usage"] as? [String: Any]).map(Self.integers),
                  let stamp = object["timestamp"] as? String, let date = Self.parseDate(stamp) else { return }
            // Codex repeats a token_count with unchanged totals (e.g. on a
            // rate-limit update); count each request once.
            guard total != previousTotal else { return }
            previousTotal = total
            let usage = CodexRequestUsage(input: last["input_tokens"] ?? 0, cachedInput: last["cached_input_tokens"] ?? 0,
                                          cacheWrite: last["cache_write_input_tokens"] ?? 0, output: last["output_tokens"] ?? 0)
            guard usage.total > 0 else { return }
            let key = stamp + "|" + String(total["total_tokens"] ?? 0)
            requests[key] = Request(date: date, model: model.isEmpty ? "unknown" : model, usage: usage)
        }

        private static func integers(_ object: [String: Any]) -> [String: Int] {
            object.compactMapValues { ($0 as? NSNumber)?.intValue }
        }

        private static func parseDate(_ text: String) -> Date? {
            let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            return (try? withFraction.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
        }
    }
}
