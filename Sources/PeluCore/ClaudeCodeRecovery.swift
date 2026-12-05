#if os(macOS)
import Foundation

/// Opens an installed Claude Code in its own Terminal session. Claude Code owns
/// OAuth refresh; Pelu never submits a model prompt or refreshes tokens itself.
public final class ClaudeCodeRecovery: @unchecked Sendable {
    public static let enabledKey = "pelu.mac.claudeAutoRecovery"
    static let lastAttemptKey = "pelu.mac.claudeAutoRecovery.lastAttempt"
    static let cooldown: TimeInterval = 3600
    static let arguments = ["--safe-mode", "--tools", "", "--strict-mcp-config",
                            "--mcp-config", "{\"mcpServers\":{}}", "--setting-sources", ""]
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "org.tobywu.pelu.claude-recovery", qos: .utility)
    private let defaults: UserDefaults
    private let directory: URL
    private let executable: @Sendable () -> URL?
    private let launch: @Sendable (URL) throws -> Void
    private var preparing = false
    private var allowed = false
    private var lastNote: String?
    public var onFinish: (@Sendable () -> Void)?

    public init(defaults: UserDefaults = .standard,
                directory: URL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/Pelu/ClaudeRecovery", isDirectory: true),
                executable: @escaping @Sendable () -> URL? = ClaudeCodeRecovery.findExecutable,
                launch: @escaping @Sendable (URL) throws -> Void = ClaudeCodeRecovery.openTerminal) {
        self.defaults = defaults
        self.directory = directory
        self.executable = executable
        self.launch = launch
    }

    static func shouldAttempt(enabled: Bool, expired: Bool, measuredAt: Date?, now: Date,
                              lastAttempt: Date?, running: Bool) -> Bool {
        enabled && expired && !running
            && (measuredAt.map { now.timeIntervalSince($0) >= UsageMetric.staleAfter } ?? true)
            && (lastAttempt.map { now.timeIntervalSince($0) >= cooldown } ?? true)
    }

    public func update(enabled: Bool, expired: Bool, measuredAt: Date?, now: Date = Date()) -> String? {
        lock.withLock {
            allowed = enabled && expired
            guard enabled, expired else { lastNote = nil; return nil }
            if Self.shouldAttempt(enabled: enabled, expired: expired, measuredAt: measuredAt, now: now,
                                  lastAttempt: defaults.object(forKey: Self.lastAttemptKey) as? Date,
                                  running: preparing) {
                defaults.set(now, forKey: Self.lastAttemptKey)
                preparing = true
                queue.async { self.prepare() }
            }
            return preparing ? "正在開啟 Terminal 更新 Claude Code 登入…" : lastNote
        }
    }

    public static func findExecutable() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [home.appendingPathComponent(".local/bin/claude")]
            + ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"].map { URL(fileURLWithPath: $0) }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// `open` opens only our command file; no AppleScript / Terminal automation permission.
    public static func openTerminal(_ command: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", command.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + 10) == .success else {
            process.terminate()
            throw CocoaError(.executableRuntimeMismatch)
        }
        guard process.terminationStatus == 0 else { throw CocoaError(.executableNotLoadable) }
    }

    static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// A real Terminal supplies Claude's controlling TTY and terminal capability replies.
    /// The watchdog signals only this shell's own child, never another Claude session.
    static func command(executable: URL, workspace: URL, timeout: Int = 45) -> String {
        let invocation = ([executable.path] + arguments).map(quote).joined(separator: " ")
        return """
        #!/bin/zsh
        set +m
        cd -- \(quote(workspace.path)) || exit 1
        printf '\\033]0;Pelu — Claude 登入恢復\\007'
        printf 'Pelu 正在啟動 Claude Code 更新登入，不會送出模型訊息。\\n若出現信任資料夾或登入提示，請依畫面完成；\(timeout) 秒後自動結束。\\n'
        for name in ${(k)parameters}; do
          case "$name" in CLAUDECODE|CLAUDE_*|ANTHROPIC_*) unset "$name" ;; esac
        done
        claude_pid=''
        watchdog_pid=''
        cleanup() {
          [[ -n "$watchdog_pid" ]] && kill -TERM "$watchdog_pid" 2>/dev/null
          if [[ -n "$claude_pid" ]]; then
            kill -TERM "$claude_pid" 2>/dev/null
            sleep 2
            kill -KILL "$claude_pid" 2>/dev/null
          fi
        }
        trap cleanup EXIT
        trap 'exit 130' INT TERM HUP
        \(invocation) < /dev/tty &
        claude_pid=$!
        (
          trap - EXIT INT TERM HUP
          sleep \(timeout)
          kill -TERM "$claude_pid" 2>/dev/null
          sleep 2
          kill -KILL "$claude_pid" 2>/dev/null
        ) &
        watchdog_pid=$!
        wait "$claude_pid"
        claude_pid=''
        kill -TERM "$watchdog_pid" 2>/dev/null
        watchdog_pid=''
        printf '\\nClaude 恢復工作階段已結束，Pelu 會依原本排程重新讀取用量。\\n'
        """
    }

    private func prepare() {
        var note: String? = "無法開啟 Claude Code，請在終端機執行 claude"
        defer {
            lock.withLock { preparing = false; lastNote = note }
            onFinish?()
        }
        guard let executable = executable() else {
            note = "找不到 Claude Code，請先安裝或在終端機執行 claude"
            return
        }
        do {
            let workspace = directory.appendingPathComponent("Workspace", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                note = "Claude 恢復資料夾不是一般資料夾，請在終端機執行 claude"
                return
            }
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard try FileManager.default.attributesOfItem(atPath: workspace.path)[.type] as? FileAttributeType == .typeDirectory else {
                note = "Claude 恢復工作資料夾不是一般資料夾，請在終端機執行 claude"
                return
            }
            guard try FileManager.default.contentsOfDirectory(atPath: workspace.path).isEmpty else {
                note = "Claude 恢復工作資料夾不是空白資料夾，請在終端機執行 claude"
                return
            }
            let file = directory.appendingPathComponent("Recover.command")
            // Replace atomically, so a preexisting symlink isn't followed.
            try Self.command(executable: executable, workspace: workspace).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            // If the user disabled the feature during preparation, don't open Terminal.
            guard lock.withLock({ allowed }) else { note = nil; return }
            try launch(file)
            note = "已開啟 Terminal；若有登入提示，請在恢復工作階段完成"
        } catch { /* Never log command output or credential contents. */ }
    }
}
#endif
