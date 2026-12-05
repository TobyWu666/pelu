import AppKit
import PeluCore
import SwiftUI

/// The guide behind the panel's「立即恢復」. Claude Code runs hidden first; the
/// window only asks for something when Claude Code needs the person (trusting
/// Pelu's folder, logging in), and then walks them through it in Terminal.
@MainActor
final class ClaudeRecoveryWindow: NSObject, NSWindowDelegate {
    static let shared = ClaudeRecoveryWindow()

    private var window: NSWindow?

    func show(monitor: UsageMonitor) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let view = ClaudeRecoveryGuide(monitor: monitor) { [weak self] in self?.window?.close() }
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 220),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "恢復 Claude 連線"
        window.titlebarAppearsTransparent = true
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.delegate = self
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

private struct ClaudeRecoveryGuide: View {
    let monitor: UsageMonitor
    let close: () -> Void

    var body: some View {
        let state = monitor.claudeRecoveryState
        VStack(alignment: .leading, spacing: 14) {
            header(for: state)
            if let steps = steps(for: state) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 14, alignment: .trailing)
                            Text(step)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.callout)
            }
            HStack {
                Spacer()
                buttons(for: state)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 30)
        .padding(.bottom, 18)
        .frame(width: 400, alignment: .leading)
        .task(id: state) {
            guard state == .finished(.succeeded) else { return }
            try? await Task.sleep(for: .seconds(1.8))
            close()
        }
    }

    @ViewBuilder
    private func header(for state: ClaudeCodeRecovery.State) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                switch state {
                case .idle, .running, .waitingForTerminal:
                    ProgressView().controlSize(.small)
                case .finished(.succeeded):
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .finished:
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                }
            }
            .font(.title2)
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title(for: state)).font(.headline)
                if let detail = detail(for: state) {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func title(for state: ClaudeCodeRecovery.State) -> String {
        switch state {
        case .idle, .running: "正在更新 Claude Code 登入"
        case .waitingForTerminal: "請在終端機完成"
        case .finished(.succeeded): "Claude 已重新連線"
        case .finished(.needsTrust): "需要你確認一次"
        case .finished(.needsLogin): "需要重新登入 Claude"
        case .finished(.notInstalled): "找不到 Claude Code"
        case .finished(.timedOut), .finished(.failed): "背景更新沒有完成"
        }
    }

    private func detail(for state: ClaudeCodeRecovery.State) -> String? {
        switch state {
        case .idle, .running: "在背景啟動 Claude Code，不會送出任何訊息，通常不到半分鐘。"
        case .waitingForTerminal: "完成後這個視窗會自動關閉。"
        case .finished(.succeeded): nil
        case .finished(.needsTrust): "Claude Code 要你確認是否信任 Pelu 的恢復資料夾。Pelu 不會替你回答。"
        case .finished(.needsLogin): "Claude Code 的登入已失效，要在瀏覽器重新登入。"
        case .finished(.notInstalled): "請先安裝 Claude Code，再回來按「立即恢復」。"
        case .finished(.timedOut), .finished(.failed): "可以再試一次，或在終端機手動完成。"
        }
    }

    private func steps(for state: ClaudeCodeRecovery.State) -> [String]? {
        switch state {
        case .finished(.needsTrust):
            ["按「在終端機完成」", "Claude Code 問是否信任這個資料夾時，選擇信任", "完成後 Pelu 會自動更新，終端機可以關掉"]
        case .finished(.needsLogin):
            ["按「在終端機完成」", "在 Claude Code 輸入 /login", "在瀏覽器完成登入，Pelu 會自動更新"]
        case .waitingForTerminal:
            ["問是否信任資料夾：選擇信任", "要求登入：輸入 /login，依瀏覽器完成"]
        default:
            nil
        }
    }

    @ViewBuilder
    private func buttons(for state: ClaudeCodeRecovery.State) -> some View {
        switch state {
        case .idle, .running, .waitingForTerminal:
            Button("取消") {
                monitor.cancelClaudeRecovery()
                close()
            }
            .keyboardShortcut(.cancelAction)
        case .finished(.succeeded):
            Button("完成", action: close).keyboardShortcut(.defaultAction)
        case .finished(.needsTrust), .finished(.needsLogin):
            Button("關閉", action: close).keyboardShortcut(.cancelAction)
            Button("在終端機完成") { monitor.recoverClaudeInTerminal() }
                .keyboardShortcut(.defaultAction)
        case .finished(.timedOut), .finished(.failed):
            Button("在終端機完成") { monitor.recoverClaudeInTerminal() }
            Button("重試") { monitor.recoverClaudeNow() }
                .keyboardShortcut(.defaultAction)
        case .finished(.notInstalled):
            Button("關閉", action: close).keyboardShortcut(.defaultAction)
        }
    }
}
