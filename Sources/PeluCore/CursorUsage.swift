import Foundation
#if os(macOS)
import SQLite3
#endif

/// Parses `GET https://cursor.com/api/usage-summary`, the undocumented
/// endpoint behind cursor.com/dashboard. Cursor splits a plan's included
/// usage into two pools over one billing cycle: named / API models
/// (`apiPercentUsed`) and Auto + Composer (`autoPercentUsed`). Either can run
/// out on its own, so both are kept and status follows the fuller one.
public struct CursorUsageParser: Sendable {
    public init() {}

    public func parse(data: Data, fetchedAt: Date, generatedAt: Date = Date()) throws -> UsageMetric {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let start = Self.date(object["billingCycleStart"]),
              let end = Self.date(object["billingCycleEnd"]), end > start
        else { throw ParserError.unreadableJSON }

        let cycleMins = Int((end.timeIntervalSince(start) / 60).rounded())
        if (object["isUnlimited"] as? Bool) == true {
            return UsageMetric(
                provider: .cursor,
                usedPercent: nil,
                primaryWindowDurationMins: cycleMins,
                secondaryWindowDurationMins: cycleMins,
                resetDate: end,
                weeklyResetDate: end,
                note: "目前方案不限用量",
                dataSource: .officialQuota,
                measuredAt: fetchedAt
            )
        }

        let plan = (object["individualUsage"] as? [String: Any])?["plan"] as? [String: Any]
        // Team seats may omit `plan`; the dashboard messages carry the same numbers.
        let api = (plan?["apiPercentUsed"] as? NSNumber)?.doubleValue
            ?? Self.percent(in: object["namedModelSelectedDisplayMessage"])
        let auto = (plan?["autoPercentUsed"] as? NSNumber)?.doubleValue
            ?? Self.percent(in: object["autoModelSelectedDisplayMessage"])
        guard api != nil || auto != nil else { throw ParserError.unreadableJSON }

        return UsageMetric(
            provider: .cursor,
            usedPercent: api,
            weeklyPercent: auto,
            primaryWindowDurationMins: cycleMins,
            secondaryWindowDurationMins: cycleMins,
            resetDate: end,
            weeklyResetDate: end,
            status: UsageStatus.from(percent: [api, auto].compactMap { $0 }.max()),
            dataSource: .officialQuota,
            measuredAt: fetchedAt
        ).effective(at: generatedAt)
    }

    private static func date(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    /// "You've used 10% of your included API usage" → 10.
    private static func percent(in value: Any?) -> Double? {
        guard let string = value as? String,
              let range = string.range(of: #"\d+(\.\d+)?(?=%)"#, options: .regularExpression)
        else { return nil }
        return Double(string[range])
    }
}

#if os(macOS)
/// Pelu's own cursor.com session, captured by the Mac app's sign-in window and
/// kept in Pelu's own Keychain item. Cursor 3.x encrypts the token in its state
/// database with its Keychain key, which Pelu leaves alone, so this is the way
/// to read Cursor / Grok Bot there. Never refreshed: when it expires the user
/// signs in again.
public enum CursorWebSession {
    public static let cookieName = "WorkosCursorSessionToken"
    /// Posted after `save` / `delete`; the usage clients drop cached tokens.
    public static let didChange = Notification.Name("org.tobywu.pelu.cursorWebSessionDidChange")
    private static let service = "org.tobywu.pelu.cursor-session"
    private static let account = cookieName

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Raw cookie value as cursor.com sets it (`<user>%3A%3A<jwt>`).
    public static func load() -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty
        else { return nil }
        return value
    }

    public static var isSignedIn: Bool { load() != nil }

    /// Expiry of the stored session, or nil when there is none or it carries no `exp`.
    public static func expiresAt() -> Date? {
        load().flatMap(CursorUsageClient.makeToken(sessionCookie:))?.expiresAt
    }

    @discardableResult
    public static func save(cookieValue: String) -> Bool {
        guard CursorUsageClient.makeToken(sessionCookie: cookieValue) != nil else { return false }
        let data = Data(cookieValue.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrLabel as String] = "Pelu – Cursor 用量登入"
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { return false }
        NotificationCenter.default.post(name: didChange, object: nil)
        return true
    }

    public static func delete() {
        SecItemDelete(query as CFDictionary)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Polls Cursor's usage summary with Pelu's own cursor.com session or, failing
/// that, the plaintext token older Cursor apps keep in their state database.
/// Never signs in or refreshes on Cursor's behalf.
public final class CursorUsageClient: @unchecked Sendable {
    public typealias UpdateHandler = @Sendable () -> Void

    private static let endpoint = URL(string: "https://cursor.com/api/usage-summary")!
    static let databaseURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    /// Spacing while Cursor is writing its state (the app is open and in use).
    static let activeInterval: TimeInterval = 300
    static let idleInterval: TimeInterval = 900
    private static let backoffSeconds: [TimeInterval] = [300, 900, 1800, 3600]

    private let queue = DispatchQueue(label: "org.tobywu.pelu.cursor-usage", qos: .utility)
    private let userAgent: String
    private let session: URLSession

    // Owned by `queue`.
    private var token: Token?
    private var nextAttemptAt = Date.distantPast
    private var lastAttemptAt: Date?
    private var consecutiveFailures = 0
    private var isInFlight = false
    private let stateLock = NSLock()
    private var latest: (data: Data, fetchedAt: Date)?
    private var problem: String?

    private var sessionObserver: NSObjectProtocol?

    public var onUpdate: UpdateHandler?

    public init(clientVersion: String) {
        userAgent = "Pelu/\(clientVersion)"
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpCookieStorage = nil
        session = URLSession(configuration: config)
        sessionObserver = NotificationCenter.default.addObserver(
            forName: CursorWebSession.didChange, object: nil, queue: nil
        ) { [weak self] _ in self?.sessionDidChange() }
    }

    deinit {
        sessionObserver.map(NotificationCenter.default.removeObserver)
    }

    /// Cursor is on this Mac, or the user signed in to Cursor from Pelu.
    public var isAvailable: Bool {
        FileManager.default.fileExists(atPath: Self.databaseURL.path) || CursorWebSession.isSignedIn
    }

    private func sessionDidChange() {
        queue.async {
            self.token = nil
            self.nextAttemptAt = .distantPast
            self.consecutiveFailures = 0
            self.stateLock.withLock {
                self.latest = nil
                self.problem = nil
            }
            self.onUpdate?()
        }
    }

    /// Latest reading, or a placeholder whose note explains what is missing.
    public func currentMetric(now: Date = Date()) -> UsageMetric {
        let (latest, problem) = stateLock.withLock { (latest, problem) }
        if let latest, let metric = try? CursorUsageParser().parse(data: latest.data, fetchedAt: latest.fetchedAt, generatedAt: now) {
            return metric
        }
        return UsageMetric(provider: .cursor, usedPercent: nil, note: problem ?? "正在讀取 Cursor 用量")
    }

    public func refreshIfDue() {
        queue.async { [weak self] in
            guard let self, !self.isInFlight, self.isAvailable else { return }
            let now = Date()
            guard ClaudeUsageAPIClient.isDue(
                now: now,
                nextAttemptAt: self.nextAttemptAt,
                lastAttemptAt: self.lastAttemptAt,
                lastActivityAt: Self.latestStateWrite(),
                activeInterval: Self.activeInterval,
                idleInterval: Self.idleInterval
            ) else { return }
            guard let token = self.currentToken(now: now) else {
                self.nextAttemptAt = now.addingTimeInterval(Self.backoffSeconds[0])
                self.onUpdate?()
                return
            }
            self.isInFlight = true
            self.lastAttemptAt = now
            self.fetch(token: token)
        }
    }

    private static func latestStateWrite() -> Date? {
        let wal = URL(fileURLWithPath: databaseURL.path + "-wal")
        return [databaseURL, wal]
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            .max()
    }

    private func fetch(token: Token) {
        var request = URLRequest(url: Self.endpoint)
        request.setValue(token.cookie, forHTTPHeaderField: "Cookie")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            self.queue.async {
                self.isInFlight = false
                let now = Date()
                if status == 200, let data,
                   (try? CursorUsageParser().parse(data: data, fetchedAt: now, generatedAt: now)) != nil {
                    self.stateLock.withLock {
                        self.latest = (data, now)
                        self.problem = nil
                    }
                    self.consecutiveFailures = 0
                    self.nextAttemptAt = .distantPast
                    self.onUpdate?()
                    return
                }
                // Cursor probably signed out or rotated its session; re-read it next time.
                let rejected = status == 401 || status == 403
                if rejected { self.token = nil }
                self.consecutiveFailures += 1
                let delay = Self.backoffSeconds[min(self.consecutiveFailures, Self.backoffSeconds.count) - 1]
                self.nextAttemptAt = now.addingTimeInterval(delay)
                self.setProblem(rejected ? token.source.rejectedNote : "暫時讀不到 Cursor 用量")
                NSLog("Pelu Cursor usage failed (HTTP \(status), \(error?.localizedDescription ?? "-")), retry in \(Int(delay))s")
            }
        }.resume()
    }

    private func setProblem(_ message: String) {
        stateLock.withLock { problem = message }
    }

    private func currentToken(now: Date) -> Token? {
        if let token, token.expiresAt.map({ $0 > now }) ?? true { return token }
        token = nil
        switch Self.lookupToken() {
        case .found(let found):
            guard found.expiresAt.map({ $0 > now }) ?? true else {
                setProblem(found.source.expiredNote)
                return nil
            }
            token = found
            return found
        case .encryptedInCursorApp:
            setProblem("新版 Cursor 會加密登入資訊，請在 Pelu 設定的「服務與同步」登入 Cursor")
            return nil
        case .missing:
            setProblem("請在 Pelu 設定的「服務與同步」登入 Cursor")
            return nil
        }
    }

    struct Token {
        enum Source {
            /// Pelu's own cursor.com session (`CursorWebSession`).
            case pelu
            /// The plaintext token in the Cursor app's state database.
            case cursorApp

            var expiredNote: String {
                self == .pelu ? "Cursor 登入已過期，請在 Pelu 設定重新登入" : "Cursor 登入已過期，請開啟 Cursor"
            }

            var rejectedNote: String {
                self == .pelu ? "Cursor 登入已失效，請在 Pelu 設定重新登入" : "Cursor 登入已失效，請開啟 Cursor 重新登入"
            }
        }

        let jwt: String
        let cookie: String
        let expiresAt: Date?
        var source: Source = .cursorApp
    }

    enum TokenLookup {
        case found(Token)
        /// Cursor 3.x keeps it as `cursor-safe-storage:v1:…`, encrypted with its Keychain key.
        case encryptedInCursorApp
        case missing
    }

    /// Pelu's own session first (the user chose it), then the Cursor app's token.
    static func lookupToken() -> TokenLookup {
        if let raw = CursorWebSession.load(), let token = makeToken(sessionCookie: raw) {
            return .found(token)
        }
        guard let stored = readDatabaseToken() else { return .missing }
        if stored.hasPrefix("cursor-safe-storage:") { return .encryptedInCursorApp }
        return makeToken(jwt: stored).map(TokenLookup.found) ?? .missing
    }

    /// cursor.com's session cookie value, `<user>::<jwt>` percent-encoded.
    static func makeToken(sessionCookie raw: String) -> Token? {
        let decoded = raw.removingPercentEncoding ?? raw
        guard let separator = decoded.range(of: "::", options: .backwards) else { return nil }
        let jwt = String(decoded[separator.upperBound...])
        guard let parsed = makeToken(jwt: jwt) else { return nil }
        return Token(jwt: jwt, cookie: "\(CursorWebSession.cookieName)=\(raw)", expiresAt: parsed.expiresAt, source: .pelu)
    }

    /// The dashboard authenticates with `WorkosCursorSessionToken=<user>::<jwt>`,
    /// where `<user>` is the JWT subject after its `provider|` prefix.
    static func makeToken(jwt: String) -> Token? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subject = claims["sub"] as? String,
              let user = subject.split(separator: "|").last, !user.isEmpty
        else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let value = "\(user)::\(jwt)".addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let expiresAt = (claims["exp"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return Token(jwt: jwt, cookie: "WorkosCursorSessionToken=\(value)", expiresAt: expiresAt)
    }

    private static func readDatabaseToken() -> String? {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        var statement: OpaquePointer?
        let sql = "SELECT value FROM ItemTable WHERE key = 'cursorAuth/accessToken' LIMIT 1"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(statement, 0)
        else { return nil }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        guard let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
        else { return nil }
        return value
    }
}
#endif // os(macOS)
