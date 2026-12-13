import AppKit
import PeluCore
import PeluUI
import SwiftUI

/// Which release's「新功能」page a person has seen. A fresh install walks the
/// full setup and counts as having seen it; an update past `release` shows
/// only the new-features page once. Bump `release` for a minor or major
/// release that has something worth a page, not for bug-fix builds.
enum WhatsNew {
    static let release = 200 // 2.0
    static let displayVersion = "2.0"
    private static let key = "pelu.whatsNewSeen"

    static var isPending: Bool {
        UserDefaults.standard.bool(forKey: "pelu.onboardingCompleted")
            && UserDefaults.standard.integer(forKey: key) < release
    }

    static func markSeen() {
        UserDefaults.standard.set(release, forKey: key)
    }
}

/// The window Pelu opens by itself: first-time setup on a fresh install, or
/// only the new-features page after an update.
struct MacOnboardingView: View {
    let monitor: UsageMonitor

    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("pelu.onboardingCompleted") private var onboardingCompleted = false

    /// Decided once when the window opens, so finishing setup doesn't flip
    /// the page under the person.
    @State private var showsWhatsNewOnly = UserDefaults.standard.bool(forKey: "pelu.onboardingCompleted")
    @State private var step: SetupStep = .welcome
    @State private var installHook = true

    enum SetupStep: Int, CaseIterable { case welcome, providers, iCloud, menuBar, done }

    var body: some View {
        ZStack {
            if showsWhatsNewOnly {
                WhatsNewPage(monitor: monitor, openAnalysis: openAnalysis, finish: finish)
            } else {
                setupPage
                    .id(step)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(x: 28)),
                        removal: .opacity.combined(with: .offset(x: -28)).animation(.easeIn(duration: 0.16))
                    ))
            }
        }
        .frame(width: 600, height: 470)
        .background(.background)
    }

    @ViewBuilder
    private var setupPage: some View {
        switch step {
        case .welcome: WelcomePage { go(to: .providers) }
        case .providers: ProvidersPage(dots: dots, installHook: $installHook) { go(to: .iCloud) }
        case .iCloud: ICloudPage(dots: dots) { go(to: .menuBar) }
        case .menuBar: MenuBarPage(monitor: monitor, dots: dots, installHook: installHook) { go(to: .done) }
        case .done: DonePage(finish: finish)
        }
    }

    private var dots: some View {
        StepDots(count: 3, current: step.rawValue - 1)
    }

    private func go(to next: SetupStep) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.86)) {
            step = next
        }
    }

    private func finish() {
        onboardingCompleted = true
        WhatsNew.markSeen()
        dismissWindow(id: PeluMacApp.onboardingWindowID)
    }

    private func openAnalysis() {
        UserDefaults.standard.set(SettingsPane.analysis.rawValue, forKey: "pelu.mac.settingsPane")
        finish()
        openWindow(id: PeluMacApp.settingsWindowID)
        NSApp.activate()
    }
}

// MARK: - What's new

/// One page after an update: the version on the left around the person's own
/// usage ring, what's new on the right with their own numbers in the text.
private struct WhatsNewPage: View {
    let monitor: UsageMonitor
    let openAnalysis: () -> Void
    let finish: () -> Void
    @State private var shown = false

    private var live: UsageSnapshot? {
        monitor.snapshot.source == .demo ? nil : monitor.snapshot
    }

    var body: some View {
        HStack(spacing: 0) {
            hero
                .frame(width: 228)
                .frame(maxHeight: .infinity)
                .background(Color.accentColor.opacity(0.07))
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                Text("這一版的新東西")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .reveal(shown, order: 2)
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(features.enumerated()), id: \.offset) { index, feature in
                        FeatureRow(feature: feature)
                            .reveal(shown, order: 3 + index, slide: true)
                    }
                }
                .padding(.top, 18)
                Spacer(minLength: 0)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Spacer()
                    Button("打開用量分析", action: openAnalysis)
                        .buttonStyle(.link)
                    Button("繼續", action: finish)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                .reveal(shown, order: 9)
            }
            .padding(.leading, 30)
            .padding(.trailing, 28)
            .padding(.top, 44)
            .padding(.bottom, 22)
        }
        .onAppear { shown = true }
    }

    private var hero: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HeroRing(metric: primaryMetric, shown: shown)
                .frame(width: 118, height: 118)
            Text("Pelu \(WhatsNew.displayVersion)")
                .font(.system(size: 30, weight: .bold))
                .padding(.top, 22)
                .reveal(shown, order: 1)
            Text(heroCaption)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
                .reveal(shown, order: 2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
    }

    private var heroCaption: String {
        guard let metric = primaryMetric, let percent = metric.usedPercent else { return "已更新完成" }
        return "\(metric.provider.displayName) \(metric.windowTitle(secondary: false))額度\n目前用了 \(Int(percent.rounded()))%"
    }

    private var primaryMetric: UsageMetric? {
        guard let live else { return nil }
        return [ProviderKind.claudeCode, .codex, .cursor, .grokBot, .antigravity]
            .compactMap { live.metric(for: $0)?.effective() }
            .first { $0.usedPercent != nil }
    }

    private var features: [Feature] {
        let start = Date().addingTimeInterval(-30 * 86400)
        let usd = (monitor.claudeCost?.usd(since: start) ?? 0) + (monitor.codexCost?.usd(since: start) ?? 0)
        let credits = live?.metric(for: .codex)?.resetCredits
        let creditText: String = {
            guard let credits, credits.availableCount > 0 else { return "Codex 有免費重置卷時，面板會直接告訴你。" }
            let expiry = credits.nextExpiry.map { "，最快 \($0.formatted(.dateTime.month(.defaultDigits).day())) 到期" } ?? ""
            return "你現在有 \(credits.availableCount) 張 Codex 重置卷\(expiry)。"
        }()
        return [
            Feature(symbol: "chart.xyaxis.line", title: "用量分析",
                    detail: "看趨勢與時段，預測會不會在重置前用完。"),
            Feature(symbol: "dollarsign.circle", title: "費用估算",
                    detail: usd >= 1
                        ? "過去 30 天的用量，照 API 價格約 $\(Int(usd.rounded()))。"
                        : "換算成 API 價格，看訂閱幫你省了多少。"),
            Feature(symbol: "ticket", title: "重置卷", detail: creditText),
            Feature(symbol: "square.grid.2x2", title: "Cursor 與 Grok Bot",
                    detail: "四個服務放進同一個面板。"),
            Feature(symbol: "arrow.clockwise", title: "自動恢復 Claude",
                    detail: "Claude Code 登入過期時，在背景幫你更新。"),
        ]
    }
}

private struct Feature {
    let symbol: String
    let title: String
    let detail: String
}

private struct FeatureRow: View {
    let feature: Feature

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: feature.symbol)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26, alignment: .center)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title).font(.system(size: 14, weight: .semibold))
                Text(feature.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The panel's double ring: used share outside, elapsed time inside.
private struct HeroRing: View {
    let metric: UsageMetric?
    let shown: Bool

    var body: some View {
        let used = metric?.usedPercent.map { min(1, $0 / 100) } ?? 0.62
        let elapsed = metric?.primaryWindowElapsed() ?? 0.4
        let tint = metric.map { $0.status == .normal ? Color.accentColor : $0.status.tintColor } ?? .accentColor
        ZStack {
            Circle().stroke(.primary.opacity(0.08), lineWidth: 10)
            Circle()
                .trim(from: 0, to: shown ? max(0.02, used) : 0)
                .stroke(tint, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.spring(response: 1.3, dampingFraction: 0.9).delay(0.15), value: shown)
            Circle()
                .stroke(.primary.opacity(0.06), lineWidth: 5)
                .padding(16)
            Circle()
                .trim(from: 0, to: shown ? elapsed : 0)
                .stroke(.primary.opacity(0.4), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(16)
                .animation(.spring(response: 1.3, dampingFraction: 0.9).delay(0.35), value: shown)
            Image("PeluSimpleLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 34, height: 34)
                .scaleEffect(shown ? 1 : 0.6)
                .opacity(shown ? 1 : 0)
                .animation(.spring(response: 0.6, dampingFraction: 0.7).delay(0.55), value: shown)
        }
    }
}

// MARK: - Setup pages

private struct WelcomePage: View {
    let next: () -> Void
    @State private var shown = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(.primary.opacity(0.08), lineWidth: 11)
                Circle()
                    .trim(from: 0, to: shown ? 0.68 : 0)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.spring(response: 1.4, dampingFraction: 0.9).delay(0.15), value: shown)
                Circle()
                    .stroke(.primary.opacity(0.06), lineWidth: 5)
                    .padding(17)
                Circle()
                    .trim(from: 0, to: shown ? 0.45 : 0)
                    .stroke(.primary.opacity(0.45), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(17)
                    .animation(.spring(response: 1.4, dampingFraction: 0.9).delay(0.4), value: shown)
                Image("PeluSimpleLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 40, height: 40)
                    .scaleEffect(shown ? 1 : 0.6)
                    .opacity(shown ? 1 : 0)
                    .animation(.spring(response: 0.6, dampingFraction: 0.7).delay(0.6), value: shown)
            }
            .frame(width: 128, height: 128)

            Text("歡迎使用 Pelu")
                .font(.system(size: 28, weight: .semibold))
                .padding(.top, 26)
                .reveal(shown, order: 6)
            Text("把 Claude Code、Codex、Cursor、Antigravity 的用量放在選單列，\n同步到你的 iPhone。")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 8)
                .reveal(shown, order: 7)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                PrimaryButton(title: "開始設定", action: next)
            }
            .reveal(shown, order: 9)
        }
        .setupPadding()
        .onAppear { shown = true }
    }
}

private struct ProvidersPage<Dots: View>: View {
    let dots: Dots
    @Binding var installHook: Bool
    let next: () -> Void
    @State private var shown = false
    @State private var detection: ProviderDetector.Result?
    @State private var cursorSignedIn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupHeader(title: "找到這些工具", detail: "Pelu 只讀用量，不會送出任何訊息。", shown: shown)
            if let detection {
            VStack(spacing: 0) {
                row(.claudeCode, detail: "5 小時與 7 日額度", order: 2, divider: true) {
                    detected(detection.claudeInstalled)
                }
                if detection.claudeInstalled, canOfferHook(detection) {
                    hookToggle(detection)
                }
                row(.codex, detail: "ChatGPT app 或 Codex CLI", order: 3, divider: true) {
                    detected(detection.codexInstalled)
                }
                row(.cursor, detail: cursorSignedIn ? "已在 Pelu 登入" : "在 Pelu 登入一次 cursor.com", order: 4, divider: true) {
                    if cursorSignedIn {
                        detected(true)
                    } else {
                        Button("登入") { CursorSignInWindow.shared.show() }
                    }
                }
                row(.grokBot, detail: "登入 Cursor 後一起讀取", order: 5, divider: true) {
                    if cursorSignedIn {
                        detected(true)
                    } else {
                        Text("—").foregroundStyle(.tertiary)
                    }
                }
                row(.antigravity, detail: detection.antigravityCLIInstalled ? "agy CLI 額度" : "需安裝 agy CLI 1.5.22+", order: 6, divider: false) {
                    detected(detection.antigravityCLIInstalled)
                }
            }
            .padding(.horizontal, 14)
            .onboardingCard()
            .padding(.top, 18)

            if !detection.hasAnyProvider && !cursorSignedIn && !detection.antigravityInstalled {
                Label("還沒找到 Claude Code 或 Codex。裝好後 Pelu 會自動開始讀取。", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(PeluTheme.amber)
                    .padding(.top, 10)
                    .reveal(shown, order: 6)
            }
            }
            Spacer(minLength: 0)
            SetupFooter(dots: dots, title: "繼續", shown: shown, action: next)
        }
        .setupPadding()
        .task {
            let found = ProviderDetector.detect()
            cursorSignedIn = CursorWebSession.isSignedIn
            if case .conflict = found.claudeHookState { installHook = false }
            detection = found
            shown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: CursorWebSession.didChange).receive(on: RunLoop.main)) { _ in
            cursorSignedIn = CursorWebSession.isSignedIn
        }
    }

    private func canOfferHook(_ detection: ProviderDetector.Result) -> Bool {
        guard detection.python3Available else { return false }
        switch detection.claudeHookState {
        case .unconfigured, .conflict: return true
        case .peluInstalled, .providerMissing: return false
        }
    }

    private func hookToggle(_ detection: ProviderDetector.Result) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $installHook) {
                Text("同時安裝 statusLine 備援").font(.system(size: 12))
            }
            .toggleStyle(.checkbox)
            Group {
                if case .conflict = detection.claudeHookState {
                    Text("會取代你現有的 statusLine，原設定備份成 settings.json.pelu-bak。")
                } else {
                    Text("在 ~/.claude/settings.json 加一段 statusLine，API 讀不到時當備援。")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .padding(.leading, 42)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .reveal(shown, order: 2)
    }

    private func row<Trailing: View>(_ provider: ProviderKind, detail: String, order: Int, divider: Bool,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(provider.assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                    .frame(width: 30, height: 30)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.displayName).font(.system(size: 13, weight: .medium))
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                trailing()
            }
            .padding(.vertical, 10)
            if divider { Divider().padding(.leading, 42) }
        }
        .reveal(shown, order: order)
    }

    private func detected(_ found: Bool) -> some View {
        Group {
            if found {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
            } else {
                Text("未安裝").foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 15))
    }
}

private struct ICloudPage<Dots: View>: View {
    let dots: Dots
    let next: () -> Void
    @State private var shown = false
    @State private var status: CloudKitAccountChecker.Result?

    private static var phoneURL: URL? { URL(string: "https://pelu.wutoby.com/index.html#top") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupHeader(title: "同步到 iPhone", detail: "用量存在你自己的 iCloud。沒有伺服器，開發者也看不到。", shown: shown)
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    SymbolTile(symbol: "icloud")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("iCloud").font(.system(size: 13, weight: .medium))
                        Text(statusText).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let status, status != .available {
                        Button("重新檢查") { Task { await check() } }
                    }
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                }
                .padding(14)
                .onboardingCard()
                .reveal(shown, order: 2)

                Button {
                    if let url = Self.phoneURL { NSWorkspace.shared.open(url) }
                } label: {
                    HStack(spacing: 12) {
                        SymbolTile(symbol: "iphone.gen3")
                        VStack(alignment: .leading, spacing: 1) {
                            Text("iPhone 版 Pelu").font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
                            Text("Widget 與即時動態").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                    .onboardingCard()
                }
                .buttonStyle(.plain)
                .reveal(shown, order: 3)
            }
            .padding(.top, 18)

            if let status, status != .available {
                Text("沒有 iCloud 也能在 Mac 上使用，只是不會同步到 iPhone。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 10)
            }
            Spacer(minLength: 0)
            SetupFooter(dots: dots, title: "繼續", shown: shown, action: next)
        }
        .setupPadding()
        .onAppear { shown = true }
        .task { await check() }
    }

    private func check() async {
        status = nil
        status = await CloudKitAccountChecker().status()
    }

    private var statusText: String {
        switch status {
        case nil: "檢查中…"
        case .available: "已連線"
        case .noAccount: "這台 Mac 尚未登入 iCloud"
        case .restricted: "iCloud 被限制"
        default: "暫時無法確認"
        }
    }

    private var statusColor: Color {
        switch status {
        case nil: .secondary.opacity(0.4)
        case .available: .green
        case .noAccount, .restricted: PeluTheme.amber
        default: .secondary
        }
    }
}

private struct MenuBarPage<Dots: View>: View {
    @Bindable var monitor: UsageMonitor
    let dots: Dots
    let installHook: Bool
    let next: () -> Void
    @State private var shown = false
    @State private var launchAtLogin = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupHeader(title: "選單列樣式", detail: "之後可以在設定 › 選單列更改。", shown: shown)
            HStack(spacing: 12) {
                StyleChoiceCard(title: "文字", isSelected: monitor.menuBarStyle == "text") {
                    monitor.menuBarStyle = "text"
                } preview: {
                    MenuBarPreview {
                        Text(monitor.menuBarPreviewText)
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                StyleChoiceCard(title: "圓圈", isSelected: monitor.menuBarStyle == "rings") {
                    monitor.menuBarStyle = "rings"
                } preview: {
                    MenuBarPreview { Image(nsImage: MenuBarRings.image(items: monitor.menuBarPreviewRings, classic: monitor.menuBarClassicColors)) }
                }
            }
            .padding(.top, 20)
            .reveal(shown, order: 2)

            Toggle("登入時自動啟動 Pelu", isOn: $launchAtLogin)
                .toggleStyle(.checkbox)
                .padding(.top, 20)
                .reveal(shown, order: 3)
            Spacer(minLength: 0)
            SetupFooter(dots: dots, title: "完成", shown: shown) {
                if launchAtLogin != LaunchAtLogin.isEnabled {
                    LaunchAtLogin.setEnabled(launchAtLogin)
                }
                if installHook {
                    let detection = ProviderDetector.detect()
                    switch detection.claudeHookState {
                    case .unconfigured, .conflict:
                        if detection.python3Available { ClaudeHookInstaller.installIfNeeded() }
                    case .peluInstalled, .providerMissing:
                        break
                    }
                }
                next()
            }
        }
        .setupPadding()
        .onAppear { shown = true }
    }
}

private struct DonePage: View {
    let finish: () -> Void
    @State private var shown = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack {
                Circle()
                    .trim(from: 0, to: shown ? 1 : 0)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.8).delay(0.1), value: shown)
                CheckShape()
                    .trim(from: 0, to: shown ? 1 : 0)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    .frame(width: 28, height: 22)
                    .animation(.easeOut(duration: 0.4).delay(0.75), value: shown)
            }
            .frame(width: 72, height: 72)
            Text("在右上角等你")
                .font(.system(size: 26, weight: .semibold))
                .padding(.top, 24)
                .reveal(shown, order: 5)
            Text("點選單列的 Pelu 看用量，設定裡的「用量分析」看趨勢與費用。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 6)
                .reveal(shown, order: 6)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                PrimaryButton(title: "開始使用", action: finish)
            }
            .reveal(shown, order: 8)
        }
        .setupPadding()
        .onAppear { shown = true }
    }
}

private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.width * 0.38, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

// MARK: - Pieces

private struct SetupHeader: View {
    let title: String
    let detail: String
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .reveal(shown, order: 0)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .reveal(shown, order: 1)
        }
    }
}

private struct SetupFooter<Dots: View>: View {
    let dots: Dots
    let title: String
    let shown: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            dots
            Spacer()
            PrimaryButton(title: title, action: action)
                .reveal(shown, order: 6)
        }
    }
}

private struct PrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
    }
}

private struct StepDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? Color.accentColor : .primary.opacity(0.15))
                    .frame(width: index == current ? 16 : 6, height: 6)
            }
        }
    }
}

private struct SymbolTile: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .frame(width: 30, height: 30)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private extension View {
    /// Fades in and rises a little, one element after another.
    func reveal(_ shown: Bool, order: Int, slide: Bool = false) -> some View {
        modifier(Reveal(shown: shown, order: order, slide: slide))
    }

    func onboardingCard() -> some View {
        background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
            }
    }

    func setupPadding() -> some View {
        padding(.horizontal, 36)
            .padding(.top, 44)
            .padding(.bottom, 24)
    }
}

private struct Reveal: ViewModifier {
    let shown: Bool
    let order: Int
    var slide = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let hidden = !shown && !reduceMotion
        return content
            .opacity(shown ? 1 : 0)
            .offset(x: hidden && slide ? 16 : 0, y: hidden && !slide ? 10 : 0)
            .animation(
                reduceMotion
                    ? .easeOut(duration: 0.25)
                    : .spring(response: 0.55, dampingFraction: 0.85).delay(0.08 + Double(order) * 0.06),
                value: shown
            )
    }
}
