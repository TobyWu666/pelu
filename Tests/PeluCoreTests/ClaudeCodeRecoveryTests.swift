#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import PeluCore

@Test func recoveryOnlyStartsForExpiredCredentialsAndStaleData() {
    let now = Date()
    func allowed(enabled: Bool = true, expired: Bool = true, measured: Date? = nil,
                 last: Date? = nil, running: Bool = false) -> Bool {
        ClaudeCodeRecovery.shouldAttempt(enabled: enabled, expired: expired, measuredAt: measured,
                                         now: now, lastAttempt: last, running: running)
    }
    #expect(allowed(measured: now.addingTimeInterval(-UsageMetric.staleAfter)))
    #expect(allowed())
    #expect(!allowed(enabled: false))
    #expect(!allowed(expired: false))
    #expect(!allowed(measured: now))
    #expect(!allowed(running: true))
    #expect(!allowed(last: now.addingTimeInterval(-3599)))
    #expect(allowed(last: now.addingTimeInterval(-3600)))
    #expect(!allowed(last: now.addingTimeInterval(60)))
}

@Test func recoveryReadsClaudeCodesOwnTrustRecord() throws {
    let workspace = URL(fileURLWithPath: "/Users/someone/Library/Application Support/Pelu/ClaudeRecovery/Workspace")
    func config(_ trusted: Bool?) throws -> Data {
        var project: [String: Any] = [:]
        if let trusted { project["hasTrustDialogAccepted"] = trusted }
        return try JSONSerialization.data(withJSONObject: ["projects": [workspace.path: project]])
    }
    #expect(ClaudeCodeRecovery.isTrusted(configData: try config(true), workspace: workspace))
    #expect(!ClaudeCodeRecovery.isTrusted(configData: try config(false), workspace: workspace))
    #expect(!ClaudeCodeRecovery.isTrusted(configData: try config(nil), workspace: workspace))
    #expect(!ClaudeCodeRecovery.isTrusted(configData: nil, workspace: workspace))
    #expect(!ClaudeCodeRecovery.isTrusted(configData: Data("{".utf8), workspace: workspace))
}

@Test func recoverySpotsPromptsThroughTerminalEscapes() {
    let esc = "\u{1B}"
    #expect(ClaudeCodeRecovery.prompt(in: "\(esc)[2K\(esc)[1mDo you \(esc)[0mtrust the files in this folder?") == .needsTrust)
    #expect(ClaudeCodeRecovery.prompt(in: "\(esc)]0;claude\u{07}Invalid API key · Please run \(esc)[36m/login\(esc)[39m") == .needsLogin)
    #expect(ClaudeCodeRecovery.prompt(in: "Select login method:") == .needsLogin)
    #expect(ClaudeCodeRecovery.prompt(in: "\(esc)[?25l╭─ Welcome to Claude Code ─╮") == nil)
}

@Test func recoveryDropsClaudeSessionVariables() {
    let env = ClaudeCodeRecovery.childEnvironment([
        "PATH": "/usr/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli",
        "ANTHROPIC_API_KEY": "x", "TERM": "dumb",
    ])
    #expect(env == ["PATH": "/usr/bin", "TERM": "xterm-256color"])
}

// MARK: Hidden runs, with a fake `claude` in a real pty

private struct Sandbox {
    let folder: URL
    let defaults: UserDefaults
    let suite: String
    var workspace: URL { folder.appendingPathComponent("Recovery/Workspace") }
    var config: URL { folder.appendingPathComponent("claude.json") }
    var fake: URL { folder.appendingPathComponent("claude") }
    var refreshed: URL { folder.appendingPathComponent("refreshed") }
    var pidFile: URL { folder.appendingPathComponent("pid") }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Pelu recovery \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = "PeluRecoveryTests-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    func trust(_ trusted: Bool) throws {
        let projects = [workspace.path: ["hasTrustDialogAccepted": trusted]]
        try JSONSerialization.data(withJSONObject: ["projects": projects]).write(to: config)
    }

    /// `body` runs after the fake records its pid; it must stay in the foreground.
    func writeFake(_ body: String) throws {
        let script = """
        #!/bin/zsh
        print -r -- $$ > \(ClaudeCodeRecovery.quote(pidFile.path))
        \(body)
        """
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
    }

    func recovery(timeout: TimeInterval = 8) -> ClaudeCodeRecovery {
        let refreshed = refreshed
        return ClaudeCodeRecovery(
            defaults: defaults, directory: folder.appendingPathComponent("Recovery"), claudeConfig: config,
            backgroundTimeout: timeout, executable: { [fake] in fake },
            launch: { _ in Issue.record("Terminal must not open") },
            credentialsStamp: { try? refreshed.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate },
            tokenIsFresh: { FileManager.default.fileExists(atPath: refreshed.path) })
    }

    var fakeStillRunning: Bool {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return kill(pid, 0) == 0
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Starts a run and returns the outcome it finishes with.
private func outcome(of recovery: ClaudeCodeRecovery, start: (ClaudeCodeRecovery) -> Bool) async -> ClaudeCodeRecovery.Outcome? {
    await withCheckedContinuation { continuation in
        let once = OnceFlag()
        recovery.onStateChange = { state in
            if case .finished(let outcome) = state, once.take() { continuation.resume(returning: outcome) }
        }
        if !start(recovery), once.take() { continuation.resume(returning: nil) }
    }
}

@Test func hiddenRunStopsClaudeOnceTheLoginIsFresh() async throws {
    let box = try Sandbox()
    defer { box.cleanUp() }
    try box.trust(true)
    // Like Claude Code: refresh the stored login at start-up, then wait for input.
    try box.writeFake("""
    [[ -t 0 ]] || exit 4
    sleep 1
    : > \(ClaudeCodeRecovery.quote(box.refreshed.path))
    while true; do sleep 1; done
    """)
    let recovery = box.recovery()
    #expect(await outcome(of: recovery) { $0.recoverNow() } == .succeeded)
    #expect(!box.fakeStillRunning)
    #expect(box.defaults.object(forKey: ClaudeCodeRecovery.lastAttemptKey) != nil)
}

@Test func hiddenRunDoesNotStartInAnUntrustedFolder() async throws {
    let box = try Sandbox()
    defer { box.cleanUp() }
    try box.trust(false)
    try box.writeFake(": > \(ClaudeCodeRecovery.quote(box.refreshed.path))")
    #expect(await outcome(of: box.recovery()) { $0.recoverNow() } == .needsTrust)
    #expect(!FileManager.default.fileExists(atPath: box.pidFile.path))
}

@Test func hiddenRunStopsAtATrustPromptClaudeShowsAnyway() async throws {
    let box = try Sandbox()
    defer { box.cleanUp() }
    try box.trust(true)
    try box.writeFake("""
    print 'Do you trust the files in this folder?'
    while true; do sleep 1; done
    """)
    let started = Date()
    #expect(await outcome(of: box.recovery(timeout: 20)) { $0.recoverNow() } == .needsTrust)
    #expect(Date().timeIntervalSince(started) < 10)
    #expect(!box.fakeStillRunning)
}

@Test func hiddenRunRefusesAPopulatedWorkspace() async throws {
    let box = try Sandbox()
    defer { box.cleanUp() }
    try box.trust(true)
    try FileManager.default.createDirectory(at: box.workspace, withIntermediateDirectories: true)
    try Data().write(to: box.workspace.appendingPathComponent("unexpected"))
    try box.writeFake(": > \(ClaudeCodeRecovery.quote(box.refreshed.path))")
    #expect(await outcome(of: box.recovery()) { $0.recoverNow() } == .failed)
    #expect(!FileManager.default.fileExists(atPath: box.pidFile.path))
}

@Test func switchRunsKeepTheCooldownAndButtonRunsReportOnlyThemselves() async throws {
    let box = try Sandbox()
    defer { box.cleanUp() }
    try box.trust(false)
    let recovery = box.recovery()
    let now = Date()
    // Switch off: nothing starts and nothing is said.
    #expect(recovery.update(enabled: false, expired: true, measuredAt: nil, now: now) == nil)
    #expect(box.defaults.object(forKey: ClaudeCodeRecovery.lastAttemptKey) == nil)
    // Switch on: a hidden run starts and the hour's cooldown is stored.
    let result = await outcome(of: recovery) { recovery in
        recovery.update(enabled: true, expired: true, measuredAt: nil, now: now) == ClaudeCodeRecovery.note(for: .running)
    }
    #expect(result == .needsTrust)
    #expect(box.defaults.object(forKey: ClaudeCodeRecovery.lastAttemptKey) as? Date == now)
    #expect(recovery.update(enabled: true, expired: true, measuredAt: nil, now: now)?.contains("信任") == true)
    let relaunched = ClaudeCodeRecovery(defaults: box.defaults, executable: { fatalError("cooldown ignored") })
    #expect(relaunched.update(enabled: true, expired: true, measuredAt: nil, now: now) == nil)
    // Switch off: the switch's own result isn't shown…
    #expect(recovery.update(enabled: false, expired: true, measuredAt: nil, now: now) == nil)
    // …but a button run's is, until the login works again.
    #expect(await outcome(of: recovery) { $0.recoverNow() } == .needsTrust)
    #expect(recovery.update(enabled: false, expired: true, measuredAt: nil, now: now)?.contains("信任") == true)
    #expect(recovery.update(enabled: false, expired: false, measuredAt: nil, now: now) == nil)
    #expect(recovery.state == .idle)
}

@Test func aSecondPressWhileRunningDoesNothing() async throws {
    let box = try Sandbox()
    defer { box.cleanUp() }
    try box.trust(true)
    try box.writeFake("while true; do sleep 1; done")
    let recovery = box.recovery(timeout: 3)
    let result = await outcome(of: recovery) { recovery in
        let first = recovery.recoverNow()
        #expect(!recovery.recoverNow())
        #expect(!recovery.recoverInTerminal())
        return first
    }
    #expect(result == .timedOut)
    #expect(!box.fakeStillRunning)
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

@Test func recoveryTerminalCommandNeverSubmitsInputAndTimesOutOwnChild() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Pelu test '\(UUID().uuidString)")
    let workspace = folder.appendingPathComponent("Workspace")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let binary = folder.appendingPathComponent("claude")
    let result = folder.appendingPathComponent("result")
    let script = """
    #!/bin/zsh
    [[ -t 0 && -t 1 ]] || exit 4
    print -r -- ready > \(ClaudeCodeRecovery.quote(result.path))
    trap 'exit 0' TERM
    while true; do
      if read -t 0.1 line; then
        print -r -- unexpected-input > \(ClaudeCodeRecovery.quote(result.path))
        exit 5
      fi
    done
    """
    try script.write(to: binary, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
    let command = folder.appendingPathComponent("Recover.command")
    let text = ClaudeCodeRecovery.command(executable: binary, workspace: workspace, timeout: 1)
    // Claude Code (Bun) watches stdin with kqueue, which fails with EINVAL on
    // /dev/null and on the generic /dev/tty; it must get the Terminal's own pty.
    #expect(!text.contains("/dev/tty"))
    #expect(text.contains("exec 3<&0"))
    #expect(text.contains("<&3 3<&- &"))
    try text.write(to: command, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
    process.arguments = ["-q", "/dev/null", "/bin/zsh", command.path]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in finished.signal() }
    try process.run()
    let completed = finished.wait(timeout: .now() + 8) == .success
    if !completed { process.terminate() }
    #expect(completed)
    #expect(try String(contentsOf: result, encoding: .utf8) == "ready\n")
}
#endif
