#if os(macOS)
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

@Test func recoveryPersistsCooldownAndPreparesPrivateCommand() async throws {
    let suite = "PeluRecoveryTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let recovery = ClaudeCodeRecovery(defaults: defaults, directory: folder,
        executable: { URL(fileURLWithPath: "/usr/bin/false") }, launch: { command in
            let mode = try FileManager.default.attributesOfItem(atPath: command.path)[.posixPermissions] as? Int
            #expect(mode == 0o700)
            #expect(try String(contentsOf: command, encoding: .utf8).contains("--safe-mode"))
        })
    let now = Date()
    #expect(recovery.update(enabled: false, expired: true, measuredAt: nil, now: now) == nil)
    #expect(defaults.object(forKey: ClaudeCodeRecovery.lastAttemptKey) == nil)
    await withCheckedContinuation { continuation in
        recovery.onFinish = { continuation.resume() }
        _ = recovery.update(enabled: true, expired: true, measuredAt: nil, now: now)
    }
    #expect(recovery.update(enabled: true, expired: true, measuredAt: nil)?.contains("已開啟") == true)
    #expect(defaults.object(forKey: ClaudeCodeRecovery.lastAttemptKey) as? Date == now)
    let relaunched = ClaudeCodeRecovery(defaults: defaults, executable: { fatalError("cooldown ignored") })
    #expect(relaunched.update(enabled: true, expired: true, measuredAt: nil, now: now) == nil)
}

@Test func recoveryRejectsPopulatedWorkspace() async throws {
    let suite = "PeluRecoveryDirectoryTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let workspace = folder.appendingPathComponent("Workspace")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data().write(to: workspace.appendingPathComponent("unexpected"))
    let recovery = ClaudeCodeRecovery(defaults: defaults, directory: folder,
        executable: { URL(fileURLWithPath: "/usr/bin/false") }, launch: { _ in Issue.record("Unexpected launch") })
    await withCheckedContinuation { continuation in
        recovery.onFinish = { continuation.resume() }
        _ = recovery.update(enabled: true, expired: true, measuredAt: nil)
    }
    #expect(recovery.update(enabled: true, expired: true, measuredAt: nil)?.contains("不是空白") == true)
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
    try ClaudeCodeRecovery.command(executable: binary, workspace: workspace, timeout: 1)
        .write(to: command, atomically: true, encoding: .utf8)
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
