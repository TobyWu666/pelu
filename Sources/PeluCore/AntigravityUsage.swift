import Foundation

/// One quota bucket from Antigravity's `agy usage --json` report. Antigravity
/// groups models (for example "Gemini Models" and "Claude and GPT models")
/// and gives each group a five-hour and a weekly allowance.
public struct AntigravityQuotaBucket: Equatable, Sendable {
    public enum Window: String, Equatable, Sendable {
        case fiveHour = "5h"
        case weekly
    }

    public let id: String
    public let name: String
    public let window: Window
    /// Fraction of the allowance left, 0...1. nil means the CLI omitted it
    /// (unknown), which must not be rendered as zero usage.
    public let remainingFraction: Double?
    public let resetDate: Date?
    public let isDisabled: Bool

    public init(
        id: String,
        name: String,
        window: Window,
        remainingFraction: Double?,
        resetDate: Date?,
        isDisabled: Bool = false
    ) {
        self.id = id
        self.name = name
        self.window = window
        self.remainingFraction = remainingFraction
        self.resetDate = resetDate
        self.isDisabled = isDisabled
    }
}

public struct AntigravityQuotaGroup: Equatable, Sendable {
    public let name: String
    public let buckets: [AntigravityQuotaBucket]

    public init(name: String, buckets: [AntigravityQuotaBucket]) {
        self.name = name
        self.buckets = buckets
    }
}

/// A successful `agy usage --json` reading. Kept as the raw groups so the UI
/// can later expose per-family detail; `metric()` maps it onto Pelu's two
/// windows.
public struct AntigravityUsageStatus: Equatable, Sendable {
    public let groups: [AntigravityQuotaGroup]
    public let fetchedAt: Date

    public init(groups: [AntigravityQuotaGroup], fetchedAt: Date) {
        self.groups = groups
        self.fetchedAt = fetchedAt
    }

    /// Pelu shows one primary and one secondary window per provider. For each
    /// cadence, use the most constrained known bucket across model groups, so
    /// a nearly exhausted Gemini or Claude/GPT allowance is never hidden by an
    /// idle sibling group. If the five-hour window is unavailable, fall back to
    /// the weekly one rather than showing an empty card.
    public func metric(at now: Date = Date()) -> UsageMetric? {
        let fiveHour = mostConstrained(.fiveHour)
        let weekly = mostConstrained(.weekly)
        let primary = fiveHour ?? weekly
        let secondary = fiveHour == nil ? nil : weekly
        guard let primary else { return nil }

        let used = Self.usedPercent(primary)
        let weeklyUsed = secondary.map(Self.usedPercent)
        let primaryDuration = primary.window == .fiveHour ? 5 * 60 : 7 * 24 * 60
        let secondaryDuration = secondary?.window == .weekly ? 7 * 24 * 60 : nil

        return UsageMetric(
            provider: .antigravity,
            usedPercent: used,
            weeklyPercent: weeklyUsed,
            primaryWindowDurationMins: primaryDuration,
            secondaryWindowDurationMins: secondaryDuration,
            resetDate: primary.resetDate,
            weeklyResetDate: secondary?.resetDate,
            status: UsageStatus.from(percent: [used, weeklyUsed].compactMap { $0 }.max()),
            dataSource: .officialQuota,
            measuredAt: fetchedAt
        ).effective(at: now)
    }

    private func mostConstrained(_ window: AntigravityQuotaBucket.Window) -> AntigravityQuotaBucket? {
        groups.lazy
            .flatMap(\.buckets)
            .filter { $0.window == window && !$0.isDisabled && $0.remainingFraction != nil }
            .min { ($0.remainingFraction ?? 1) < ($1.remainingFraction ?? 1) }
    }

    private static func usedPercent(_ bucket: AntigravityQuotaBucket) -> Double {
        let remaining = bucket.remainingFraction ?? 1
        return min(100, max(0, (1 - remaining) * 100))
    }
}

/// Parses the documented `agy usage --json` envelope (CLI 1.5.22+). Also
/// accepts a bare `groups` payload and camelCase keys, which older builds and
/// the equivalent `agy -p "/usage"` report may use.
public struct AntigravityUsageParser: Sendable {
    public init() {}

    public func parse(data: Data, fetchedAt: Date) throws -> AntigravityUsageStatus {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let report: CLIReport
        do {
            report = try decoder.decode(CLIReport.self, from: data)
        } catch {
            throw ParserError.unreadableJSON
        }

        let payload: QuotaSummaryPayload
        if let command = report.command {
            guard report.status?.uppercased() == "SUCCESS", command.name == "usage" else {
                throw ParserError.unsupportedPayload
            }
            payload = command.data
        } else if let groups = report.groups {
            guard report.status == nil else { throw ParserError.unsupportedPayload }
            payload = QuotaSummaryPayload(description: report.description, groups: groups)
        } else {
            throw ParserError.unreadableJSON
        }

        let groups = (payload.groups ?? []).compactMap(Self.group(from:))
        guard !groups.isEmpty else { throw ParserError.unreadableJSON }
        return AntigravityUsageStatus(groups: groups, fetchedAt: fetchedAt)
    }

    private static func group(from payload: QuotaGroupPayload) -> AntigravityQuotaGroup? {
        let name = (payload.displayName ?? payload.name)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let buckets = (payload.buckets ?? []).compactMap(Self.bucket(from:))
        guard !buckets.isEmpty else { return nil }
        return AntigravityQuotaGroup(
            name: name?.isEmpty == false ? name! : "Quota",
            buckets: buckets
        )
    }

    private static func bucket(from payload: QuotaBucketPayload) -> AntigravityQuotaBucket? {
        let id = (payload.bucketId ?? payload.id)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id, !id.isEmpty else { return nil }
        let name = (payload.displayName ?? payload.name)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let window = window(explicit: payload.window, id: id, name: name) else { return nil }
        let fraction = payload.remainingFraction.flatMap { value -> Double? in
            value.isFinite && (0...1).contains(value) ? value : nil
        }
        return AntigravityQuotaBucket(
            id: id,
            name: name?.isEmpty == false ? name! : id,
            window: window,
            remainingFraction: fraction,
            resetDate: payload.resetTime.flatMap(Self.date(from:)),
            isDisabled: payload.disabled ?? false
        )
    }

    private static func window(
        explicit: String?,
        id: String,
        name: String?
    ) -> AntigravityQuotaBucket.Window? {
        var candidates = [id]
        if let explicit, !explicit.isEmpty { candidates.insert(explicit, at: 0) }
        if let name, !name.isEmpty { candidates.append(name) }

        for raw in candidates {
            let normalized = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "_", with: "-")
            var variants = [normalized]
            if normalized.hasSuffix(" limit") {
                variants.append(String(normalized.dropLast(" limit".count)))
            }
            for value in variants {
                if value == "5h" || value == "5-hour" || value == "five hour" || value == "five-hour"
                    || value == "session"
                    || value.hasSuffix("-5h") || value.hasSuffix("-5-hour")
                    || value.hasSuffix("-five-hour") || value.hasSuffix("-session")
                    || value.hasPrefix("five hour") || value.hasPrefix("5-hour") || value.hasPrefix("5h") {
                    return .fiveHour
                }
                if value == "weekly" || value == "week"
                    || value.hasSuffix("-weekly") || value.hasSuffix("-week")
                    || value.hasPrefix("weekly") {
                    return .weekly
                }
            }
        }
        return nil
    }

    private static func date(from value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        guard let date = fractional.date(from: value) ?? plain.date(from: value),
              date.timeIntervalSince1970 > 0
        else { return nil }
        return date
    }
}

private struct CLIReport: Decodable {
    let status: String?
    let command: Command?
    let description: String?
    let groups: [QuotaGroupPayload]?

    struct Command: Decodable {
        let name: String
        let data: QuotaSummaryPayload
    }
}

private struct QuotaSummaryPayload: Decodable {
    let description: String?
    let groups: [QuotaGroupPayload]?
}

private struct QuotaGroupPayload: Decodable {
    let name: String?
    let displayName: String?
    let description: String?
    let buckets: [QuotaBucketPayload]?
}

private struct QuotaBucketPayload: Decodable {
    let id: String?
    let bucketId: String?
    let name: String?
    let displayName: String?
    let description: String?
    let window: String?
    let remainingFraction: Double?
    let remainingAmount: Double?
    let resetTime: String?
    let disabled: Bool?
}

#if os(macOS)
public struct AntigravityCLIVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// `agy --version` prints a bare `major.minor.patch`; anything else is
    /// treated as unknown so Pelu doesn't guess at CLI capabilities.
    public static func parse(_ output: String) -> Self? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else {
            return nil
        }
        let parts = text.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Self(major: parts[0], minor: parts[1], patch: parts[2])
    }
}

/// Runs the official `agy usage --json` command with agy's own login. Pelu
/// never reads Antigravity's credential files or calls Google's internal
/// quota endpoints. The CLI is the supported interface; older versions get an
/// update hint instead of a fallback to undocumented behavior.
public final class AntigravityUsageClient: @unchecked Sendable {
    public typealias UpdateHandler = @Sendable () -> Void

    public static let minimumCLIVersion = AntigravityCLIVersion(major: 1, minor: 5, patch: 22)
    /// Spacing while Antigravity's app / CLI files are changing.
    public static let activeInterval: TimeInterval = 300
    public static let idleInterval: TimeInterval = 900
    private static let backoffSeconds: [TimeInterval] = [300, 900, 1800, 3600]
    private static let outputLimit = 1_048_576

    private struct BinaryIdentity: Equatable {
        let path: String
        let modified: Date
        let size: UInt64
    }

    private struct ProcessOutput {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private let queue = DispatchQueue(label: "org.tobywu.pelu.antigravity-usage", qos: .utility)
    private let stateLock = NSLock()
    private var latest: AntigravityUsageStatus?
    private var problem: String?

    // Owned by `queue`.
    private var binaryURL: URL?
    private var versionIdentity: BinaryIdentity?
    private var cachedVersion: AntigravityCLIVersion?
    private var nextAttemptAt = Date.distantPast
    private var lastAttemptAt: Date?
    private var lastRunFinishedAt: Date?
    private var consecutiveFailures = 0
    private var isInFlight = false

    public var onUpdate: UpdateHandler?

    public init() {
        binaryURL = Self.locateBinary()
    }

    /// The official CLI is installed and executable.
    public var isAvailable: Bool { Self.locateBinary() != nil }

    public static func locateBinary(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL? {
        if let override = environment["ANTIGRAVITY_CLI_PATH"], !override.isEmpty {
            return fileManager.isExecutableFile(atPath: override) ? URL(fileURLWithPath: override) : nil
        }
        let home = fileManager.homeDirectoryForCurrentUser
        var candidates = [
            home.appendingPathComponent(".local/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
            URL(fileURLWithPath: "/usr/bin/agy"),
            URL(fileURLWithPath: "/Applications/Gemini.app/Contents/Helpers/agy"),
            home.appendingPathComponent("Applications/Gemini.app/Contents/Helpers/agy"),
        ]
        if let path = environment["PATH"] {
            candidates += path.split(separator: ":").map {
                URL(fileURLWithPath: String($0)).appendingPathComponent("agy")
            }
        }
        return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    /// Latest reading, a placeholder explaining what is missing, or nil when
    /// the CLI isn't installed and there is nothing to show.
    public func currentMetric(now: Date = Date()) -> UsageMetric? {
        let (latest, problem) = stateLock.withLock { (latest, problem) }
        if let latest {
            if let metric = latest.metric(at: now) { return metric }
            return UsageMetric(
                provider: .antigravity,
                usedPercent: nil,
                note: problem ?? "Antigravity 額度資料暫時無法取得"
            )
        }
        guard isAvailable else { return nil }
        return UsageMetric(
            provider: .antigravity,
            usedPercent: nil,
            note: problem ?? "正在讀取 Antigravity 用量"
        )
    }

    public func refreshIfDue() {
        queue.async { [weak self] in
            guard let self, !self.isInFlight else { return }
            if self.binaryURL == nil { self.binaryURL = Self.locateBinary() }
            guard let binary = self.binaryURL else { return }
            let now = Date()
            var activity = Self.latestActivity()
            // `agy usage` touches its own cache/log files. Don't let that look
            // like user activity and keep the fast cadence alive forever.
            if let finished = self.lastRunFinishedAt,
               activity.map({ $0 <= finished.addingTimeInterval(2) }) ?? false {
                activity = nil
            }
            guard ClaudeUsageAPIClient.isDue(
                now: now,
                nextAttemptAt: self.nextAttemptAt,
                lastAttemptAt: self.lastAttemptAt,
                lastActivityAt: activity,
                activeInterval: Self.activeInterval,
                idleInterval: Self.idleInterval
            ) else { return }
            self.isInFlight = true
            self.lastAttemptAt = now
            self.run(binary: binary)
            self.isInFlight = false
            self.lastRunFinishedAt = Date()
        }
    }

    // MARK: - CLI

    private func run(binary: URL) {
        let identity = Self.identity(of: binary)
        let version: AntigravityCLIVersion?
        if identity == versionIdentity {
            version = cachedVersion
        } else {
            version = Self.fetchVersion(binary: binary)
            versionIdentity = identity
            cachedVersion = version
        }
        guard let version else {
            fail("無法確認 Antigravity CLI 版本", retry: 3600)
            return
        }
        guard version >= Self.minimumCLIVersion else {
            fail("請更新 Antigravity CLI 到 1.5.22 以上", retry: 3600)
            return
        }

        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("pelu-agy-usage-" + UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            fail("暫時讀不到 Antigravity 用量", retry: nextBackoff())
            return
        }
        defer { try? fileManager.removeItem(at: directory) }

        var environment = ProcessInfo.processInfo.environment
        for key in [
            "ANTIGRAVITY_OAUTH_CREDENTIALS_JSON",
            "ANTIGRAVITY_OAUTH_CLIENT_ID",
            "ANTIGRAVITY_OAUTH_CLIENT_SECRET",
        ] {
            environment.removeValue(forKey: key)
        }
        // A signed-out `agy usage` must not open a browser login flow.
        for command in ["open", "xdg-open"] {
            let stub = directory.appendingPathComponent(command)
            guard fileManager.createFile(
                atPath: stub.path,
                contents: Data("#!/bin/sh\nexit 1\n".utf8),
                attributes: [.posixPermissions: 0o700]
            ) else { continue }
        }
        environment["BROWSER"] = directory.appendingPathComponent("open").path
        environment["PATH"] = directory.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true" // agy ignores "1".

        let result = Self.runProcess(
            binary: binary,
            arguments: ["usage", "--json"],
            environment: environment,
            directory: directory,
            timeout: 60,
            outputLimit: Self.outputLimit
        )

        switch result {
        case .success(let output) where output.status == 0:
            do {
                let status = try AntigravityUsageParser().parse(data: output.stdout, fetchedAt: Date())
                stateLock.withLock {
                    latest = status
                    problem = nil
                }
                consecutiveFailures = 0
                nextAttemptAt = .distantPast
                onUpdate?()
            } catch {
                fail("暫時讀不到 Antigravity 用量", retry: nextBackoff())
            }
        case .success(let output):
            // Raw stderr can contain account URLs; classify only, never log it.
            let text = String(decoding: output.stdout + output.stderr, as: UTF8.self).lowercased()
            if text.contains("unknown command") || text.contains("unknown flag") {
                fail("請更新 Antigravity CLI 到 1.5.22 以上", retry: 3600)
            } else if text.contains("api key") || text.contains("api-key") {
                fail("Antigravity CLI 使用 API key 時不提供用量", retry: 3600)
            } else if text.contains("not logged in") || text.contains("unauthorized")
                || text.contains("authentication") || text.contains("login") {
                fail("請先在終端機執行 agy 登入", retry: nextBackoff())
            } else {
                fail("暫時讀不到 Antigravity 用量", retry: nextBackoff())
            }
        case .failure:
            fail("暫時讀不到 Antigravity 用量", retry: nextBackoff())
        }
    }

    private func nextBackoff() -> TimeInterval {
        Self.backoffSeconds[min(consecutiveFailures, Self.backoffSeconds.count - 1)]
    }

    private func fail(_ message: String, retry: TimeInterval) {
        consecutiveFailures += 1
        nextAttemptAt = Date().addingTimeInterval(retry)
        stateLock.withLock { problem = message }
        onUpdate?()
    }

    private static func identity(of binary: URL) -> BinaryIdentity? {
        let path = binary.resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date,
              let size = (attributes[.size] as? NSNumber)?.uint64Value
        else { return nil }
        return BinaryIdentity(path: path, modified: modified, size: size)
    }

    private static func fetchVersion(binary: URL) -> AntigravityCLIVersion? {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("pelu-agy-version-" + UUID().uuidString, isDirectory: true)
        guard (try? fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )) != nil else { return nil }
        defer { try? fileManager.removeItem(at: directory) }
        let result = runProcess(
            binary: binary,
            arguments: ["--version"],
            environment: ProcessInfo.processInfo.environment,
            directory: directory,
            timeout: 5,
            outputLimit: 4096
        )
        guard case .success(let output) = result, output.status == 0 else {
            return nil
        }
        return AntigravityCLIVersion.parse(String(decoding: output.stdout, as: UTF8.self))
    }

    /// Runs a child with stdin closed, bounded output files, a timeout, and no
    /// inherited browser-launch path. Raw output is only for the caller's
    /// parser; it is never logged.
    private static func runProcess(
        binary: URL,
        arguments: [String],
        environment: [String: String],
        directory: URL,
        timeout: TimeInterval,
        outputLimit: Int
    ) -> Result<ProcessOutput, Error> {
        let fileManager = FileManager.default
        let stdoutURL = directory.appendingPathComponent("stdout.bin")
        let stderrURL = directory.appendingPathComponent("stderr.bin")
        fileManager.createFile(atPath: stdoutURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        fileManager.createFile(atPath: stderrURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        guard let stdoutHandle = try? FileHandle(forWritingTo: stdoutURL),
              let stderrHandle = try? FileHandle(forWritingTo: stderrURL)
        else {
            return .failure(ParserError.unreadableJSON)
        }

        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle

        let timeoutItem = DispatchWorkItem { [weak process] in
            guard let process, process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak process] in
                guard let process, process.isRunning else { return }
                kill(process.processIdentifier, SIGKILL)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

        do {
            try process.run()
            process.waitUntilExit()
            timeoutItem.cancel()
        } catch {
            timeoutItem.cancel()
            try? stdoutHandle.close()
            try? stderrHandle.close()
            return .failure(error)
        }
        try? stdoutHandle.close()
        try? stderrHandle.close()

        return .success(ProcessOutput(
            status: process.terminationStatus,
            stdout: readBounded(stdoutURL, limit: outputLimit),
            stderr: readBounded(stderrURL, limit: 4096)
        ))
    }

    private static func readBounded(_ url: URL, limit: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: limit)) ?? Data()
    }

    /// Newest mtime among Antigravity's app/IDE state and CLI conversation
    /// files. Directory mtimes are deliberately avoided for the CLI: running
    /// `agy usage` itself touches them.
    private static func latestActivity() -> Date? {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        var latest: Date?

        func consider(_ date: Date?) {
            guard let date else { return }
            if latest.map({ date > $0 }) ?? true { latest = date }
        }

        for relative in [".gemini/antigravity", ".gemini/antigravity-ide"] {
            let directory = home.appendingPathComponent(relative)
            guard let entries = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Array(keys)
            ) else { continue }
            for entry in entries {
                consider(try? entry.resourceValues(forKeys: keys).contentModificationDate)
            }
        }

        let conversations = home.appendingPathComponent(".gemini/antigravity-cli/conversations")
        if let entries = try? fileManager.contentsOfDirectory(
            at: conversations,
            includingPropertiesForKeys: Array(keys)
        ) {
            for entry in entries {
                let values = try? entry.resourceValues(forKeys: keys)
                guard values?.isRegularFile == true else { continue }
                consider(values?.contentModificationDate)
            }
        }
        return latest
    }
}
#endif // os(macOS)