import PeluCore
import PeluUI
import ServiceManagement
import SwiftUI

/// Settings panes, System Settings style: a sidebar on the left and one
/// grouped form per pane on the right.
enum SettingsPane: String, CaseIterable, Identifiable {
    case analysis
    case general
    case menuBar
    case panel
    case accounts
    case sync
    case about
    case developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .analysis: "用量分析"
        case .general: "一般"
        case .menuBar: "選單列"
        case .panel: "用量面板"
        case .accounts: "服務帳號"
        case .sync: "iCloud 同步"
        case .about: "關於"
        case .developer: "開發者"
        }
    }

    var symbol: String {
        switch self {
        case .analysis: "chart.xyaxis.line"
        case .general: "gearshape"
        case .menuBar: "menubar.rectangle"
        case .panel: "rectangle.grid.2x2"
        case .accounts: "person.crop.circle"
        case .sync: "icloud"
        case .about: "info.circle"
        case .developer: "person.crop.square"
        }
    }

    var subtitle: String {
        switch self {
        case .analysis: "額度用得多快、會不會用完。"
        case .general: "啟動與更新。"
        case .menuBar: "在選單列上一眼看到用量。"
        case .panel: "點選單列圖示後看到的面板。"
        case .accounts: "Pelu 讀取各服務用量的方式。"
        case .sync: "把用量同步到 iPhone。"
        case .about: "版本、說明資源與貢獻者。"
        case .developer: "做出 Pelu 的人。"
        }
    }
}

/// Standalone Settings window for the macOS app. Holds *all* user-facing
/// preferences so the menu bar popover stays a clean glance surface.
struct PeluMacSettingsView: View {
    @Bindable var monitor: UsageMonitor
    @ObservedObject var updater: PeluUpdater

    @AppStorage("pelu.onboardingCompleted") private var onboardingCompleted = true
    @AppStorage("pelu.mac.settingsPane") private var paneRaw = SettingsPane.general.rawValue
    @AppStorage("pelu.mac.quotaDisplayStyle") private var quotaDisplayStyle = "rings"
    @AppStorage("pelu.mac.panelProviders") private var panelProviders = MacPanelProviders.all
    @State private var iCloudInfo: CloudKitAccountChecker.AccountInfo = .init(
        status: .unknown(underlying: "checking"),
        userRecordName: nil
    )
    @State private var hookInstallToast: String?
    @State private var pendingLinkAlert = false
    @State private var launchAtLogin: Bool = LaunchAtLogin.isEnabled
    @State private var launchAtLoginError: String?

    private static let privacyPolicyURL: URL? = URL(string: "https://pelu.wutoby.com/privacy.html")
    private static let supportCenterURL: URL? = URL(string: "https://pelu.wutoby.com/support.html")
    private static let tutorialCenterURL: URL? = URL(string: "https://pelu.wutoby.com/tutorial.html")
    private static let phonePromoURL: URL? = URL(string: "https://pelu.wutoby.com/index.html#top")

    private var pane: SettingsPane { SettingsPane(rawValue: paneRaw) ?? .general }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 240)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
        }
        .navigationTitle("Pelu 設定")
        .frame(minWidth: 860, minHeight: 640)
        .task {
            iCloudInfo = await CloudKitAccountChecker().info()
        }
        .alert("尚未開放", isPresented: $pendingLinkAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("這個頁面還沒上線，敬請期待。")
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: Binding<SettingsPane?>(
            get: { pane },
            set: { if let new = $0 { paneRaw = new.rawValue } }
        )) {
            ForEach(SettingsPane.allCases) { item in
                Label(item.title, systemImage: item.symbol)
                    .tag(item)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 10) {
                Image("PeluLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pelu").font(.callout.weight(.semibold))
                    Text(Self.appVersion).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if pane == .developer {
            DeveloperPane()
        } else if pane == .analysis {
            PeluMacAnalysisView(snapshot: monitor.snapshot, history: monitor.history, historyError: monitor.historyError,
                                claudeCost: monitor.claudeCost, detectedClaudePlan: ClaudeUsageAPIClient.detectedPlan,
                                codexCost: monitor.codexCost, codexAccountUsage: monitor.codexAccountUsage,
                                detectedCodexPlan: monitor.codexPlan)
        } else {
            settingsForm
        }
    }

    private var settingsForm: some View {
        Form {
            Section {
                paneHeader
            }
            switch pane {
            case .analysis, .developer:
                EmptyView()
            case .general:
                AIToolsQuickSetupSection(monitor: monitor)
                launchSection
                updatesSection
            case .menuBar:
                menuBarStyleSection
                menuBarProvidersSection
            case .panel:
                panelStyleSection
                panelProvidersSection
            case .accounts:
                Section("Claude Code") {
                    ClaudeRecoverySettingsView(onChange: { monitor.refresh() })
                    hookRow
                }
                CursorAccountSection()
            case .sync:
                iCloudSection
                phonePromoSection
            case .about:
                aboutSection
                resourcesSection
                contributorsSection
                resetSection
            }
        }
        .formStyle(.grouped)
        .id(pane)
    }

    private var paneHeader: some View {
        HStack(spacing: 14) {
            Image(systemName: pane.symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(
                    LinearGradient(colors: [Color(nsColor: .systemGray), Color(nsColor: .systemGray).opacity(0.8)],
                                   startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(pane.title)
                    .font(.title2.weight(.semibold))
                Text(pane.subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 6)
    }

    // MARK: - General

    private var launchSection: some View {
        Section("啟動") {
            Toggle("登入時自動啟動 Pelu", isOn: Binding(
                get: { launchAtLogin },
                set: { newValue in
                    let result = LaunchAtLogin.setEnabled(newValue)
                    switch result {
                    case .success:
                        launchAtLogin = newValue
                        launchAtLoginError = nil
                    case .needsApproval:
                        launchAtLogin = newValue
                        launchAtLoginError = "已要求啟用，請在「系統設定 → 一般 → 登入項目」中允許 Pelu。"
                    case .failure(let message):
                        launchAtLogin = LaunchAtLogin.isEnabled
                        launchAtLoginError = message
                    }
                }
            ))
            if let launchAtLoginError {
                Text(launchAtLoginError)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var updatesSection: some View {
        Section {
            Toggle("自動檢查更新", isOn: Binding(
                get: { updater.automaticallyChecksForUpdates },
                set: { updater.automaticallyChecksForUpdates = $0 }
            ))
            if let readyVersion = updater.readyUpdateVersion {
                LabeledContent("Pelu \(readyVersion) 已下載") {
                    Button("重新啟動以更新") { updater.installAndRelaunch() }
                }
            }
            LabeledContent("目前版本") {
                HStack(spacing: 12) {
                    Text(Self.appVersion).foregroundStyle(.secondary)
                    Button("立即檢查更新…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
        } header: {
            Text("更新")
        } footer: {
            Text("從 \(Self.appcastDisplayHost) 取得新版本，驗證簽章後安裝。")
                .font(.caption)
        }
    }

    private static let appcastDisplayHost = "pelu.wutoby.com"

    // MARK: - Menu bar

    private var menuBarStyleSection: some View {
        Section {
            HStack(spacing: 12) {
                StyleChoiceCard(title: "文字", isSelected: monitor.menuBarStyle == "text") {
                    monitor.menuBarStyle = "text"
                } preview: {
                    MenuBarPreview {
                        Text(menuBarPreviewText)
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                StyleChoiceCard(title: "圓圈", isSelected: monitor.menuBarStyle == "rings") {
                    monitor.menuBarStyle = "rings"
                } preview: {
                    MenuBarPreview { Image(nsImage: MenuBarRings.image(items: menuBarPreviewRings, classic: monitor.menuBarClassicColors)) }
                }
            }
            .padding(.vertical, 4)
            if monitor.menuBarStyle == "rings" {
                Toggle(isOn: $monitor.menuBarClassicColors) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("使用經典配色")
                        Text("外圈用 1.x 的青綠色，內圈用天藍色，不跟系統強調色。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("顯示方式")
        } footer: {
            Text(monitor.menuBarStyle == "rings" ? "外圈是已用額度，內圈是週期已過時間。" : "顯示各服務的主要額度百分比。")
                .font(.caption)
        }
    }

    private var menuBarProvidersSection: some View {
        Section {
            ProviderToggleRow(provider: .claudeCode, detail: "C", isOn: $monitor.showClaude)
            ProviderToggleRow(provider: .codex, detail: "X", isOn: $monitor.showCodex)
            ProviderToggleRow(provider: .cursor, detail: "U", isOn: $monitor.showCursor)
            ProviderToggleRow(provider: .grokBot, detail: "G", isOn: $monitor.showGrokBot)
            ProviderToggleRow(provider: .antigravity, detail: "A", isOn: $monitor.showAntigravity)
        } header: {
            Text("顯示的服務")
        } footer: {
            Text("全部關閉時只顯示 Pelu 圖示。")
                .font(.caption)
        }
    }

    private var menuBarPreviewText: String { monitor.menuBarPreviewText }
    private var menuBarPreviewRings: [MenuBarRings.Item] { monitor.menuBarPreviewRings }

    // MARK: - Panel

    private var panelStyleSection: some View {
        Section {
            HStack(spacing: 12) {
                StyleChoiceCard(title: "雙環", isSelected: quotaDisplayStyle == "rings") {
                    quotaDisplayStyle = "rings"
                } preview: {
                    RingsStylePreview()
                }
                StyleChoiceCard(title: "橫條", isSelected: quotaDisplayStyle == "bars") {
                    quotaDisplayStyle = "bars"
                } preview: {
                    BarsStylePreview()
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("用量呈現")
        } footer: {
            Text("外環或上方橫條是已用額度，內環或下方橫條是週期已過時間。")
                .font(.caption)
        }
    }

    private var panelProvidersSection: some View {
        Section {
            ForEach(ProviderKind.allCases) { provider in
                let isLastVisible = panelProviders.isLastVisible(provider)
                ProviderToggleRow(provider: provider, isOn: Binding(
                    get: { panelProviders.includes(provider) },
                    set: { panelProviders = panelProviders.setting(provider, visible: $0) }
                ))
                .disabled(isLastVisible)
                .help(isLastVisible ? "至少保留一個服務" : "在用量面板顯示或隱藏此服務")
            }
        } header: {
            Text("顯示的服務")
        } footer: {
            Text("至少保留一個服務。")
                .font(.caption)
        }
    }

    // MARK: - Accounts

    private var hookRow: some View {
        LabeledContent {
            Button("重新安裝") {
                ClaudeHookInstaller.installIfNeeded()
                hookInstallToast = "已重新安裝"
            }
        } label: {
            Text("statusLine hook")
            if let hookInstallToast {
                Text(hookInstallToast).foregroundStyle(.green)
            } else {
                Text("終端機 session 的備援用量來源")
            }
        }
    }

    // MARK: - iCloud

    private var iCloudSection: some View {
        Section {
            LabeledContent {
                Text(CloudKitAccountChecker.displayMessage(for: iCloudInfo.status))
                    .foregroundStyle(.secondary)
            } label: {
                Label("狀態", systemImage: iCloudIconName)
                    .foregroundStyle(iCloudColor)
            }
            if let fingerprint = CloudKitAccountChecker.displayFingerprint(iCloudInfo.userRecordName) {
                LabeledContent("帳號 ID") {
                    Text(fingerprint)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        } header: {
            Text("iCloud")
        } footer: {
            if iCloudInfo.userRecordName != nil {
                Text("Mac 與 iPhone 顯示相同 ID，才是同一個 iCloud。")
                    .font(.caption)
            }
        }
    }

    private var iCloudIconName: String {
        switch iCloudInfo.status {
        case .available: return "checkmark.icloud"
        case .noAccount, .restricted: return "icloud.slash"
        case .unknown, .unexpected: return "icloud"
        }
    }

    private var iCloudColor: Color {
        switch iCloudInfo.status {
        case .available: return .green
        case .noAccount, .restricted: return .orange
        case .unknown, .unexpected: return .secondary
        }
    }

    private var phonePromoSection: some View {
        Section {
            Button {
                if let url = Self.phonePromoURL {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "iphone.gen3")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 36, height: 36)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iPhone 版 Pelu").foregroundStyle(.primary)
                        Text("把配額帶在身上，還有 Widget 與即時動態")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.right")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section {
            LabeledContent("版本", value: Self.appVersion)
            LabeledContent("最新用量", value: "存在你的 iCloud")
            LabeledContent("Mac 歷史紀錄", value: "本機保留 30 天")
        }
    }

    private var resourcesSection: some View {
        Section("資源") {
            linkRow(label: "教學中心", systemImage: "book", url: Self.tutorialCenterURL)
            linkRow(label: "支援中心", systemImage: "lifepreserver", url: Self.supportCenterURL)
            linkRow(label: "隱私權政策", systemImage: "hand.raised", url: Self.privacyPolicyURL)
        }
    }

    private var contributorsSection: some View {
        Section("貢獻者") {
            Button {
                paneRaw = SettingsPane.developer.rawValue
            } label: {
                HStack {
                    Label("開發者 TobyWu", systemImage: "person.crop.square")
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            linkRow(
                label: "@Danielweng0902",
                systemImage: "person.crop.circle",
                url: URL(string: "https://github.com/Danielweng0902")
            )
        }
    }

    private var resetSection: some View {
        Section {
            LabeledContent("首次啟動引導") {
                Button("重新顯示") { onboardingCompleted = false }
            }
        }
    }

    @ViewBuilder
    private func linkRow(label: String, systemImage: String, url: URL?) -> some View {
        Button {
            if let url {
                NSWorkspace.shared.open(url)
            } else {
                pendingLinkAlert = true
            }
        } label: {
            HStack {
                Label(label, systemImage: systemImage)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }
}

// MARK: - Building blocks

/// Provider icon, name and a switch.
private struct ProviderToggleRow: View {
    let provider: ProviderKind
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 10) {
                Image(provider.assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
                Text(provider.displayName)
                if let detail {
                    Text(detail)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
        }
    }
}

/// A selectable card with a preview of the style above its name.
struct StyleChoiceCard<Preview: View>: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let preview: Preview

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                preview
                    .frame(maxWidth: .infinity)
                    .frame(height: 76)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.25),
                                          lineWidth: isSelected ? 2 : 1)
                    }
                HStack(spacing: 5) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    Text(title)
                        .foregroundStyle(.primary)
                }
                .font(.callout)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A slice of menu bar to show the label on.
struct MenuBarPreview<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            content
            Image(systemName: "wifi").font(.system(size: 12)).fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(.bar, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .padding(.horizontal, 14)
    }
}

private struct RingsStylePreview: View {
    var body: some View {
        HStack(spacing: 18) {
            ring(used: 0.37, elapsed: 0.55)
            ring(used: 0.64, elapsed: 0.2)
        }
    }

    private func ring(used: Double, elapsed: Double) -> some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 5)
            Circle().trim(from: 0, to: used)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle().trim(from: 0, to: elapsed)
                .stroke(Color.primary.opacity(0.55), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(8)
        }
        .frame(width: 46, height: 46)
    }
}

private struct BarsStylePreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            bar(used: 0.37, elapsed: 0.55)
            bar(used: 0.64, elapsed: 0.2)
        }
        .padding(.horizontal, 26)
    }

    private func bar(used: Double, elapsed: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(Color.accentColor).frame(width: proxy.size.width * used)
                }
            }
            .frame(height: 7)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(Color.primary.opacity(0.55)).frame(width: proxy.size.width * elapsed)
                }
            }
            .frame(height: 3)
        }
    }
}

/// Menu bar previews shared by settings and onboarding: live numbers when
/// there are any, otherwise a plausible sample.
extension UsageMonitor {
    var menuBarPreviewProviders: [ProviderKind] {
        let enabled = [(ProviderKind.claudeCode, showClaude), (.codex, showCodex), (.cursor, showCursor), (.grokBot, showGrokBot), (.antigravity, showAntigravity)]
            .filter(\.1).map(\.0)
        return enabled.isEmpty ? [.claudeCode] : enabled
    }

    /// Live numbers when there are any, otherwise a plausible sample.
    func previewMetric(for provider: ProviderKind, index: Int) -> UsageMetric {
        if let live = snapshot.metric(for: provider), live.usedPercent != nil {
            return live
        }
        let samples: [Double] = [37, 12, 64, 8, 24]
        return UsageMetric(
            provider: provider,
            usedPercent: samples[index % samples.count],
            primaryWindowDurationMins: 300,
            resetDate: Date().addingTimeInterval(Double(60 + index * 50) * 60)
        )
    }

    var menuBarPreviewText: String {
        menuBarPreviewProviders.enumerated().compactMap { index, provider in
            previewMetric(for: provider, index: index).usedPercent.map { "\(provider.menuBarLetter) \(Int($0.rounded()))%" }
        }
        .joined(separator: " · ")
    }

    var menuBarPreviewRings: [MenuBarRings.Item] {
        menuBarPreviewProviders.enumerated().map { index, provider in
            MenuBarRings.Item(metric: previewMetric(for: provider, index: index))
        }
    }
}

/// 「一般」最上面的一鍵設定：找出這台 Mac 裝了哪些 AI 工具，把它們放進選單列
/// 與面板、裝好 Claude 的 statusLine 備援，需要時開 Cursor 登入。
struct AIToolsQuickSetupSection: View {
    @Bindable var monitor: UsageMonitor
    @AppStorage("pelu.mac.panelProviders") private var panelProviders = MacPanelProviders.all
    @State private var detection: ProviderDetector.Result?
    @State private var cursorSignedIn = false
    @State private var isWorking = false
    @State private var result: String?

    var body: some View {
        Section {
            if let detection {
                ForEach(ProviderKind.allCases, id: \.self) { provider in
                    row(provider, state: state(of: provider, in: detection))
                }
                HStack(spacing: 10) {
                    if let result {
                        Label(result, systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .symbolRenderingMode(.multicolor)
                            .transition(.opacity)
                    }
                    Spacer()
                    Button {
                        Task { await setUp() }
                    } label: {
                        if isWorking {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("一鍵設定")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking || installed(in: detection).isEmpty)
                }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在找這台 Mac 上的 AI 工具…").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("AI 工具")
        } footer: {
            Text("把找到的工具放進選單列和面板，裝好 Claude Code 的 statusLine 備援；Cursor 與 Grok Bot 需要時會開登入視窗。Antigravity 需要 agy CLI 1.5.22 以上。不會改動你已有的其他 statusLine。")
                .font(.caption)
        }
        .task { await detect() }
        .onReceive(NotificationCenter.default.publisher(for: CursorWebSession.didChange).receive(on: RunLoop.main)) { _ in
            cursorSignedIn = CursorWebSession.isSignedIn
        }
    }

    private enum ToolState {
        case notInstalled, ready, needsSignIn, needsCLI

        var text: String {
            switch self {
            case .notInstalled: "未安裝"
            case .ready: "已找到"
            case .needsSignIn: "需要登入 Cursor"
            case .needsCLI: "需要 agy CLI"
            }
        }
    }

    private func row(_ provider: ProviderKind, state: ToolState) -> some View {
        HStack(spacing: 10) {
            Image(provider.assetName)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .frame(width: 26, height: 26)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(state == .notInstalled ? 0.5 : 1)
            Text(provider.displayName)
                .foregroundStyle(state == .notInstalled ? .secondary : .primary)
            Spacer()
            if state != .notInstalled, isShown(provider) {
                Text("顯示中")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                Image(systemName: state == .ready ? "checkmark.circle.fill"
                      : state == .needsSignIn ? "person.crop.circle.badge.exclamationmark"
                      : state == .needsCLI ? "terminal"
                      : "minus.circle")
                Text(state.text)
            }
            .font(.callout)
            .foregroundStyle(state == .ready ? Color.accentColor
                             : (state == .needsSignIn || state == .needsCLI) ? PeluTheme.amber
                             : .secondary)
        }
    }

    private func state(of provider: ProviderKind, in detection: ProviderDetector.Result) -> ToolState {
        switch provider {
        case .claudeCode: return detection.claudeInstalled ? .ready : .notInstalled
        case .codex: return detection.codexInstalled || detection.codexBinarySource != .notFound ? .ready : .notInstalled
        case .cursor:
            guard detection.cursorInstalled else { return .notInstalled }
            return hasCursorAccess(.cursor) ? .ready : .needsSignIn
        case .grokBot:
            guard detection.grokBotInstalled else { return .notInstalled }
            return hasCursorAccess(.grokBot) ? .ready : .needsSignIn
        case .antigravity:
            guard detection.antigravityInstalled else { return .notInstalled }
            return detection.antigravityCLIInstalled ? .ready : .needsCLI
        }
    }

    /// Pelu's own sign-in, or Cursor's plaintext token already giving numbers.
    private func hasCursorAccess(_ provider: ProviderKind) -> Bool {
        cursorSignedIn || monitor.snapshot.metric(for: provider)?.measuredAt != nil
    }

    private func installed(in detection: ProviderDetector.Result) -> [ProviderKind] {
        ProviderKind.allCases.filter {
            let state = state(of: $0, in: detection)
            return state == .ready || state == .needsSignIn
        }
    }

    private func isShown(_ provider: ProviderKind) -> Bool {
        let menuBar: Bool = switch provider {
        case .claudeCode: monitor.showClaude
        case .codex: monitor.showCodex
        case .cursor: monitor.showCursor
        case .grokBot: monitor.showGrokBot
        case .antigravity: monitor.showAntigravity
        }
        return menuBar && panelProviders.includes(provider)
    }

    private func detect() async {
        let found = await Task.detached { ProviderDetector.detect() }.value
        cursorSignedIn = CursorWebSession.isSignedIn
        detection = found
    }

    private func setUp() async {
        isWorking = true
        defer { isWorking = false }
        await detect()
        guard let detection else { return }
        let tools = installed(in: detection)
        guard !tools.isEmpty else { return }

        monitor.showClaude = tools.contains(.claudeCode)
        monitor.showCodex = tools.contains(.codex)
        monitor.showCursor = tools.contains(.cursor)
        monitor.showGrokBot = tools.contains(.grokBot)
        monitor.showAntigravity = tools.contains(.antigravity)
        panelProviders = MacPanelProviders(rawValue: tools.map(\.rawValue).joined(separator: ","))

        var notes: [String] = []
        if tools.contains(.claudeCode), detection.python3Available {
            switch detection.claudeHookState {
            case .unconfigured:
                ClaudeHookInstaller.installIfNeeded()
                notes.append("已裝好 Claude 備援")
            case .conflict:
                notes.append("保留你原本的 statusLine")
            case .peluInstalled, .providerMissing:
                break
            }
        }
        let needsSignIn = tools.contains { state(of: $0, in: detection) == .needsSignIn }
        if needsSignIn {
            CursorSignInWindow.shared.show()
            notes.append("請在登入視窗登入 Cursor")
        }
        monitor.refresh()
        withAnimation {
            result = (["已顯示 \(tools.map(\.displayName).joined(separator: "、"))"] + notes).joined(separator: "，")
        }
    }
}
