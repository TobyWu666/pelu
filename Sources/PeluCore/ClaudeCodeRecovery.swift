#if os(macOS)
import Darwin
import Foundation

/// Gets Claude Code to refresh its own login when Pelu finds it expired.
/// Normally it runs the installed `claude` in a hidden pseudo-terminal and
/// stops it as soon as the stored token is fresh again; when Claude Code needs
/// the person (folder trust, a new login) it says so, and a guided Terminal
/// session takes over. Pelu never submits a model prompt, never refreshes or
/// writes tokens, and never marks folders trusted on the person's behalf.
public final class ClaudeCodeRecovery: @unchecked Sendable {
    public enum Outcome: Equatable, Sendable {
        case succeeded
        /// Claude Code asks whether to trust Pelu's recovery folder.
        case needsTrust
        /// Claude Code wants a new login (`/login`).
        case needsLogin
        case timedOut
        case notInstalled
        case failed
    }

    public enum State: Equatable, Sendable {
        case idle
        /// Claude Code runs hidden; no window, no Terminal.
        case running
        /// A Terminal session is open for the person to answer Claude Code.
        case waitingForTerminal
        case finished(Outcome)
    }

    public static let enabledKey = "pelu.mac.claudeAutoRecovery"
    static let lastAttemptKey = "pelu.mac.claudeAutoRecovery.lastAttempt"
    static let cooldown: TimeInterval = 3600
    static let arguments = ["--safe-mode", "--tools", "", "--strict-mcp-config",
                            "--mcp-config", "{\"mcpServers\":{}}", "--setting-sources", ""]
    /// Long enough for the person to answer a trust prompt or log in.
    static let terminalTimeout = 300

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "org.tobywu.pelu.claude-recovery", qos: .utility)
    private let defaults: UserDefaults
    private let directory: URL
    private let claudeConfig: URL
    private let backgroundTimeout: TimeInterval
    private let executable: @Sendable () -> URL?
    private let launch: @Sendable (URL) throws -> Void
    private let credentialsStamp: @Sendable () -> Date?
    private let tokenIsFresh: @Sendable () -> Bool

    // Behind `lock`.
    private var _state = State.idle
    /// The auto-recovery switch is on and Claude is expired.
    private var allowed = false
    /// The current or last run came from the panel, not the switch.
    private var manualRun = false
    private var cancelRequested = false

    /// Called on every state change, off the main thread.
    public var onStateChange: (@Sendable (State) -> Void)?

    public init(defaults: UserDefaults = .standard,
                directory: URL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/Pelu/ClaudeRecovery", isDirectory: true),
                claudeConfig: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json"),
                backgroundTimeout: TimeInterval = 30,
                executable: @escaping @Sendable () -> URL? = ClaudeCodeRecovery.findExecutable,
                launch: @escaping @Sendable (URL) throws -> Void = ClaudeCodeRecovery.openTerminal,
                credentialsStamp: @escaping @Sendable () -> Date? = { ClaudeUsageAPIClient.credentialsStamp() },
                tokenIsFresh: @escaping @Sendable () -> Bool = { ClaudeUsageAPIClient.storedTokenIsFresh() }) {
        self.defaults = defaults
        self.directory = directory
        self.claudeConfig = claudeConfig
        self.backgroundTimeout = backgroundTimeout
        self.executable = executable
        self.launch = launch
        self.credentialsStamp = credentialsStamp
        self.tokenIsFresh = tokenIsFresh
    }

    public var state: State { lock.withLock { _state } }

    private var isBusy: Bool { _state == .running || _state == .waitingForTerminal }

    static func shouldAttempt(enabled: Bool, expired: Bool, measuredAt: Date?, now: Date,
                              lastAttempt: Date?, running: Bool) -> Bool {
        enabled && expired && !running
            && (measuredAt.map { now.timeIntervalSince($0) >= UsageMetric.staleAfter } ?? true)
            && (lastAttempt.map { now.timeIntervalSince($0) >= cooldown } ?? true)
    }

    /// Called on every refresh. Starts a hidden run when the switch allows it
    /// and returns the note for the Claude card, if any.
    public func update(enabled: Bool, expired: Bool, measuredAt: Date?, now: Date = Date()) -> String? {
        var start = false
        let note: String? = lock.withLock {
            allowed = enabled && expired
            guard expired else {
                if case .finished = _state { _state = .idle }
                manualRun = false
                return nil
            }
            if Self.shouldAttempt(enabled: enabled, expired: expired, measuredAt: measuredAt, now: now,
                                  lastAttempt: defaults.object(forKey: Self.lastAttemptKey) as? Date,
                                  running: isBusy) {
                defaults.set(now, forKey: Self.lastAttemptKey)
                manualRun = false
                cancelRequested = false
                _state = .running
                start = true
            }
            // With the switch off only a run from the panel reports back.
            guard enabled || manualRun else { return nil }
            return Self.note(for: _state)
        }
        if start {
            notify(.running)
            queue.async { self.finish(self.runHidden()) }
        }
        return note
    }

    static func note(for state: State) -> String? {
        switch state {
        case .idle, .finished(.succeeded): return nil
        case .running: return "正在背景更新 Claude Code 登入…"
        case .waitingForTerminal: return "請在終端機完成 Claude Code 的提示"
        case .finished(.needsTrust): return "Claude Code 需要你確認信任資料夾，按「立即恢復」查看步驟"
        case .finished(.needsLogin): return "Claude Code 需要重新登入，按「立即恢復」查看步驟"
        case .finished(.notInstalled): return "找不到 Claude Code，請先安裝"
        case .finished(.timedOut), .finished(.failed): return "背景更新沒有完成，按「立即恢復」重試"
        }
    }

    /// The panel's「立即恢復」: a hidden run now, whatever the switch and the
    /// hourly cooldown say. Counts as an attempt, so the switch doesn't start
    /// another right after.
    @discardableResult
    public func recoverNow(now: Date = Date()) -> Bool {
        guard begin(.running, now: now) else { return false }
        queue.async { self.finish(self.runHidden()) }
        return true
    }

    /// The guide's「在終端機完成」: opens Claude Code in Terminal for the
    /// person to answer, and finishes as soon as the login is fresh again.
    @discardableResult
    public func recoverInTerminal(now: Date = Date()) -> Bool {
        guard begin(.waitingForTerminal, now: now) else { return false }
        queue.async { self.finish(self.runInTerminal()) }
        return true
    }

    /// Stops a hidden run or stops waiting for Terminal (which ends on its own timer).
    public func cancel() {
        lock.withLock { if isBusy { cancelRequested = true } }
    }

    private func begin(_ state: State, now: Date) -> Bool {
        let started = lock.withLock {
            guard !isBusy else { return false }
            defaults.set(now, forKey: Self.lastAttemptKey)
            manualRun = true
            cancelRequested = false
            _state = state
            return true
        }
        if started { notify(state) }
        return started
    }

    private func finish(_ outcome: Outcome?) {
        let state: State = outcome.map(State.finished) ?? .idle
        lock.withLock { _state = state; cancelRequested = false }
        notify(state)
    }

    private func notify(_ state: State) { onStateChange?(state) }

    private var isCancelled: Bool { lock.withLock { cancelRequested } }

    // MARK: Hidden run

    /// nil when cancelled.
    private func runHidden() -> Outcome? {
        guard let executable = executable() else { return .notInstalled }
        guard let workspace = try? prepareWorkspace() else { return .failed }
        // A trust prompt can't be answered in a hidden terminal; don't start one.
        guard Self.isTrusted(configData: try? Data(contentsOf: claudeConfig), workspace: workspace) else {
            return .needsTrust
        }
        if tokenIsFresh() { return .succeeded }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        // `script` gives Claude a real pty, which its kqueue-based input needs; the
        // size keeps its layout sane. Our pipe stays open and is never written.
        process.arguments = ["-q", "/dev/null", "/bin/sh", "-c",
                             "stty cols 120 rows 40 2>/dev/null; exec \"$0\" \"$@\"", executable.path] + Self.arguments
        process.currentDirectoryURL = workspace
        process.environment = Self.childEnvironment(ProcessInfo.processInfo.environment)
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let screen = ScreenTail()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { screen.append(data) }
        }
        do { try process.run() } catch { return .failed }
        defer {
            Self.stop(process)
            output.fileHandleForReading.readabilityHandler = nil
            try? input.fileHandleForWriting.close()
        }

        let deadline = Date().addingTimeInterval(backgroundTimeout)
        var stamp = credentialsStamp()
        var promptSince: (Outcome, Date)?
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            if isCancelled { return nil }
            // Claude Code rewrites its credentials without refreshing too, so a
            // changed stamp only says when to check the token itself.
            let newStamp = credentialsStamp()
            if newStamp != stamp {
                stamp = newStamp
                if tokenIsFresh() { return .succeeded }
            }
            if let prompt = Self.prompt(in: screen.text) {
                // Give a refresh that's already under way a moment to land.
                if let seen = promptSince, seen.0 == prompt {
                    if Date().timeIntervalSince(seen.1) >= 2 { return tokenIsFresh() ? .succeeded : prompt }
                } else {
                    promptSince = (prompt, Date())
                }
            }
            if !process.isRunning {
                return tokenIsFresh() ? .succeeded : (Self.prompt(in: screen.text) ?? .failed)
            }
        }
        return tokenIsFresh() ? .succeeded : .timedOut
    }

    /// Ends `script` and the Claude Code it started (and only those).
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        let children = childProcessIDs(of: process.processIdentifier)
        process.terminate()
        children.forEach { kill($0, SIGTERM) }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, process.isRunning || children.contains(where: { kill($0, 0) == 0 }) {
            Thread.sleep(forTimeInterval: 0.1)
        }
        children.forEach { kill($0, SIGKILL) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private static func childProcessIDs(of parent: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 32)
        let count = proc_listchildpids(parent, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
        return count > 0 ? Array(buffer.prefix(Int(count))) : []
    }

    /// Claude Code's own record of the folder (`~/.claude.json` → projects).
    static func isTrusted(configData: Data?, workspace: URL) -> Bool {
        guard let configData,
              let object = try? JSONSerialization.jsonObject(with: configData) as? [String: Any],
              let projects = object["projects"] as? [String: Any]
        else { return false }
        let paths = [workspace.path, workspace.resolvingSymlinksInPath().path]
        return paths.contains { ((projects[$0] as? [String: Any])?["hasTrustDialogAccepted"] as? Bool) == true }
    }

    /// What Claude Code is waiting for, from its screen with escape codes and spacing removed.
    static func prompt(in screen: String) -> Outcome? {
        let plain = screen
            .replacingOccurrences(of: "\u{1B}\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?<>=]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{1B}.", with: "", options: .regularExpression)
            .lowercased()
            .filter { !$0.isWhitespace }
        if plain.contains("trust") { return .needsTrust }
        if plain.contains("/login") || plain.contains("loginmethod") || plain.contains("signin") || plain.contains("logintoclaude") {
            return .needsLogin
        }
        return nil
    }

    static func childEnvironment(_ environment: [String: String]) -> [String: String] {
        var env = environment.filter { key, _ in
            key != "CLAUDECODE" && !key.hasPrefix("CLAUDE_") && !key.hasPrefix("ANTHROPIC_")
        }
        env["TERM"] = "xterm-256color"
        return env
    }

    // MARK: Terminal

    /// nil when cancelled.
    private func runInTerminal() -> Outcome? {
        guard let executable = executable() else { return .notInstalled }
        do {
            let workspace = try prepareWorkspace()
            let file = directory.appendingPathComponent("Recover.command")
            // Replace atomically, so a preexisting symlink isn't followed.
            try Self.command(executable: executable, workspace: workspace, timeout: Self.terminalTimeout)
                .write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            try launch(file)
        } catch {
            // Never log command output or credential contents.
            return .failed
        }
        var stamp = credentialsStamp()
        let deadline = Date().addingTimeInterval(TimeInterval(Self.terminalTimeout))
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 1)
            if isCancelled { return nil }
            let newStamp = credentialsStamp()
            if newStamp != stamp {
                stamp = newStamp
                if tokenIsFresh() { return .succeeded }
            }
        }
        return tokenIsFresh() ? .succeeded : .timedOut
    }

    /// Pelu's own empty, private folder for Claude Code to start in.
    private func prepareWorkspace() throws -> URL {
        let workspace = directory.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard try FileManager.default.attributesOfItem(atPath: workspace.path)[.type] as? FileAttributeType == .typeDirectory,
              try FileManager.default.contentsOfDirectory(atPath: workspace.path).isEmpty
        else { throw CocoaError(.fileWriteInvalidFileName) }
        return workspace
    }

    // MARK: Helpers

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
    /// Claude gets the Terminal's own pty as stdin through fd 3: a background job
    /// would get /dev/null, and macOS kqueue rejects both /dev/null and the
    /// generic /dev/tty with EINVAL, which crashes Claude Code (Bun) on start.
    static func command(executable: URL, workspace: URL, timeout: Int = 45) -> String {
        let invocation = ([executable.path] + arguments).map(quote).joined(separator: " ")
        return """
        #!/bin/zsh
        set +m
        cd -- \(quote(workspace.path)) || exit 1
        printf '\\033]0;Pelu — Claude 登入恢復\\007'
        printf 'Pelu 正在啟動 Claude Code 更新登入，不會送出模型訊息。\\n• 問你是否信任這個資料夾：選擇信任\\n• 要求登入：輸入 /login，依瀏覽器完成\\nPelu 偵測到登入更新後就會完成，這個視窗之後可以關閉；\(timeout) 秒後自動結束。\\n'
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
        exec 3<&0
        \(invocation) <&3 3<&- &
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
}

/// The last 16 KB Claude Code drew, for spotting prompts. Kept in memory only.
private final class ScreenTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.withLock {
            data.append(chunk)
            if data.count > 16_384 { data = data.suffix(16_384) }
        }
    }

    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}
#endif
