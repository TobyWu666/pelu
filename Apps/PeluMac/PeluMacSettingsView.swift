import PeluCore
import PeluUI
import ServiceManagement
import SwiftUI

/// Standalone Settings window for the macOS app. Holds *all* user-facing
/// preferences so the menu bar popover stays a clean glance surface.
struct PeluMacSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var monitor: UsageMonitor
    @ObservedObject var updater: PeluUpdater

    @AppStorage("pelu.onboardingCompleted") private var onboardingCompleted = true
    @State private var iCloudInfo: CloudKitAccountChecker.AccountInfo = .init(
        status: .unknown(underlying: "checking"),
        userRecordName: nil
    )
    @AppStorage("pelu.mac.quotaDisplayStyle") private var quotaDisplayStyle = "rings"
    @AppStorage("pelu.mac.panelProviders") private var panelProviders = MacPanelProviders.all
    @State private var settingsTab = 0
    @State private var hookInstallToast: String?
    @State private var pendingLinkAlert = false
    @State private var launchAtLogin: Bool = LaunchAtLogin.isEnabled
    @State private var launchAtLoginError: String?

    private static let privacyPolicyURL: URL? = URL(string: "https://pelu.wutoby.com/privacy.html")
    private static let supportCenterURL: URL? = URL(string: "https://pelu.wutoby.com/support.html")
    private static let tutorialCenterURL: URL? = URL(string: "https://pelu.wutoby.com/tutorial.html")
    private static let phonePromoURL: URL? = URL(string: "https://pelu.wutoby.com/index.html#top")

    var body: some View {
        VStack(spacing: 0) {
            Picker("設定分類", selection: $settingsTab) {
                Text("一般").tag(0)
                Text("服務與同步").tag(1)
                Text("更新與關於").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(20)
            Form {
                switch settingsTab {
                case 0:
                    menuBarSection
                    panelProvidersSection
                    quotaAppearanceSection
                    launchSection
                case 1:
                    iCloudSection
                    phonePromoSection
                    advancedSection
                default:
                    brandSection
                    updatesSection
                    resourcesSection
                    aboutSection
                    contributorsSection
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .background(PeluTheme.background(for: colorScheme))
        .frame(minWidth: 460, idealWidth: 520, minHeight: 480, idealHeight: 560)
        .task {
            iCloudInfo = await CloudKitAccountChecker().info()
        }
        .alert("尚未開放", isPresented: $pendingLinkAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("這個頁面還沒上線，敬請期待。")
        }
        .navigationTitle("Pelu 設定")
    }

    private var panelProvidersSection: some View {
        Section {
            panelProviderToggle("Claude Code", provider: .claudeCode)
            panelProviderToggle("Codex", provider: .codex)
            panelProviderToggle("Cursor", provider: .cursor)
            panelProviderToggle("Grok Bot", provider: .grokBot)
        } header: {
            Text("面板顯示服務")
        } footer: {
            Text("至少保留一個服務。顯示多個服務時，面板上方會列出各自用量，點選即可查看詳細配額。Cursor 需在這台 Mac 安裝並登入才會出現；Grok Bot 透過同一個 Cursor 帳號讀取，有用量或裝了 Grok Bot 才會出現。")
                .font(.caption)
        }
    }

    private func panelProviderToggle(_ title: String, provider: ProviderKind) -> some View {
        let isLastVisible = panelProviders.isLastVisible(provider)
        return Toggle(title, isOn: Binding(
            get: { panelProviders.includes(provider) },
            set: { panelProviders = panelProviders.setting(provider, visible: $0) }
        ))
        .disabled(isLastVisible)
        .help(isLastVisible ? "至少保留一個服務；先開啟另一個服務即可關閉此項。" : "在用量面板顯示或隱藏此服務")
    }

    private var quotaAppearanceSection: some View {
        Section {
            Picker("用量呈現", selection: $quotaDisplayStyle) {
                Text("雙環").tag("rings")
                Text("橫條").tag("bars")
            }
            .pickerStyle(.segmented)
        } header: {
            Text("面板外觀")
        } footer: {
            Text("雙環的外環顯示已用額度，藍色內環顯示週期已過時間。選擇橫條可回到原本的呈現方式。")
                .font(.caption)
        }
    }

    // MARK: - Phone promo

    private var phonePromoSection: some View {
        Section {
            Button {
                if let url = Self.phonePromoURL {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "iphone.gen3")
                        .font(.system(size: 26, weight: .regular))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(PeluTheme.brandTeal(for: colorScheme))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("連動你的手機")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("下載 iPhone 版 Pelu，把配額帶在身上")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.right.square")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Brand

    private var brandSection: some View {
        Section {
            HStack(spacing: 12) {
                Image("PeluLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Pelu")
                        .font(.headline)
                    Text("Usage signal for Claude Code, Codex and Cursor")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Menu bar display

    private var menuBarSection: some View {
        Section {
            Picker("顯示方式", selection: $monitor.menuBarStyle) {
                Text("文字").tag("text")
                Text("圓圈").tag("rings")
            }
            .pickerStyle(.segmented)
            Toggle("Claude（C）", isOn: $monitor.showClaude)
            Toggle("Codex（X）", isOn: $monitor.showCodex)
            Toggle("Cursor（U）", isOn: $monitor.showCursor)
            Toggle("Grok Bot（G）", isOn: $monitor.showGrokBot)
        } header: {
            Text("選單列顯示")
        } footer: {
            Text(monitor.menuBarStyle == "rings"
                 ? "每個勾選的服務一個圓圈：外圈是主要額度已用，藍色內圈是週期已過時間，中間字母代表服務。"
                 : "勾選的項目會以百分比顯示在選單列上；全部不勾時只顯示 Pelu logo。")
                .font(.caption2)
        }
    }

    // MARK: - Launch at login

    private var launchSection: some View {
        Section {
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
        } header: {
            Text("啟動")
        } footer: {
            Text("開啟後，每次登入 macOS 都會自動啟動 Pelu。可在「系統設定 → 一般 → 登入項目」中關閉。")
                .font(.caption2)
        }
    }

    // MARK: - iCloud

    private var iCloudSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: iCloudIconName).foregroundStyle(iCloudColor)
                Text(CloudKitAccountChecker.displayMessage(for: iCloudInfo.status))
            }
            if let fingerprint = CloudKitAccountChecker.displayFingerprint(iCloudInfo.userRecordName) {
                LabeledContent("帳號 ID") {
                    Text(fingerprint).font(.callout.monospaced()).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("iCloud 同步")
        } footer: {
            if iCloudInfo.userRecordName != nil {
                Text("Mac 與 iPhone 看到一樣的 ID 才代表連到同一個 iCloud。")
                    .font(.caption2)
            }
        }
    }

    private var iCloudIconName: String {
        switch iCloudInfo.status {
        case .available: return "icloud.fill"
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

    // MARK: - Updates

    private var updatesSection: some View {
        Section {
            Toggle("自動檢查更新", isOn: Binding(
                get: { updater.automaticallyChecksForUpdates },
                set: { updater.automaticallyChecksForUpdates = $0 }
            ))
            Button("立即檢查更新…") {
                updater.checkForUpdates()
            }
            .disabled(!updater.canCheckForUpdates)
        } header: {
            Text("更新")
        } footer: {
            Text("Pelu 會從 \(Self.appcastDisplayHost) 取得新版本，下載後驗證簽章再安裝。")
                .font(.caption2)
        }
    }

    private static let appcastDisplayHost = "pelu.wutoby.com"

    // MARK: - Resource links

    private var resourcesSection: some View {
        Section("資源") {
            linkRow(label: "教學中心", systemImage: "book", url: Self.tutorialCenterURL)
            linkRow(label: "支援中心", systemImage: "lifepreserver", url: Self.supportCenterURL)
            linkRow(label: "隱私權政策", systemImage: "hand.raised", url: Self.privacyPolicyURL)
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
                Image(systemName: "arrow.up.right.square")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        Section("進階") {
            Button("重新安裝 Claude Code hook") {
                ClaudeHookInstaller.installIfNeeded()
                hookInstallToast = "已重新安裝 statusLine hook"
            }

            if let toast = hookInstallToast {
                Text(toast).font(.caption).foregroundStyle(.green)
            }

            Button("重設首次啟動引導") {
                onboardingCompleted = false
            }
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section("關於") {
            LabeledContent("版本", value: Self.appVersion)
            LabeledContent("最新用量", value: "你的 iCloud")
            LabeledContent("Mac 歷史紀錄", value: "本機保留 30 天")
        }
    }

    private var contributorsSection: some View {
        Section {
            linkRow(
                label: "@Danielweng0902",
                systemImage: "person.crop.circle",
                url: URL(string: "https://github.com/Danielweng0902")
            )
        } header: {
            Text("貢獻者名單")
        } footer: {
            Text("感謝協助改善 Pelu 的貢獻者。")
                .font(.caption)
        }
    }

    private static var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }
}
