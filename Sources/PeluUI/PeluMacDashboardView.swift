#if os(macOS)
import AppKit
import PeluCore
import SwiftUI

/// Providers shown in the menu-bar panel; never empty. Stored as
/// comma-separated raw values, and still reads the old "all" / "claude" /
/// "codex" values saved before Cursor existed.
public struct MacPanelProviders: RawRepresentable, Equatable, Sendable {
    public private(set) var providers: Set<ProviderKind>

    public init(rawValue: String) {
        switch rawValue {
        case "all": providers = Set(ProviderKind.allCases)
        case "claude": providers = [.claudeCode]
        case "codex": providers = [.codex]
        default: providers = Set(rawValue.split(separator: ",").compactMap { ProviderKind(rawValue: String($0)) })
        }
        if providers.isEmpty { providers = Set(ProviderKind.allCases) }
    }

    public var rawValue: String {
        ProviderKind.allCases.filter(providers.contains).map(\.rawValue).joined(separator: ",")
    }

    public static let all = MacPanelProviders(rawValue: "all")

    public func includes(_ provider: ProviderKind) -> Bool {
        providers.contains(provider)
    }

    public func isLastVisible(_ provider: ProviderKind) -> Bool {
        providers == [provider]
    }

    public func setting(_ provider: ProviderKind, visible: Bool) -> Self {
        var copy = self
        if visible {
            copy.providers.insert(provider)
        } else if !isLastVisible(provider) {
            copy.providers.remove(provider)
        }
        return copy
    }
}

/// Compact native menu-bar surface. With several providers, a strip of
/// tiles keeps every headline number in view and the selected provider gets
/// the full card, so adding a provider doesn't add a card's worth of height.
/// History belongs in a separate, larger view.
public struct PeluMacDashboardView: View {
    @AppStorage("pelu.mac.panelProviders") private var panelProviders = MacPanelProviders.all
    @AppStorage("pelu.mac.selectedProvider") private var selectedProvider = ProviderKind.claudeCode
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let snapshot: UsageSnapshot
    private let refreshAction: () -> Void
    private let analysisAction: (() -> Void)?
    private let claudeRecoveryAction: (() -> Void)?

    /// `claudeRecoveryAction` is set only while Claude Code's login has expired;
    /// the Claude card then offers「立即恢復」.
    public init(snapshot: UsageSnapshot, refreshAction: @escaping () -> Void, analysisAction: (() -> Void)? = nil,
                claudeRecoveryAction: (() -> Void)? = nil) {
        self.snapshot = snapshot
        self.refreshAction = refreshAction
        self.analysisAction = analysisAction
        self.claudeRecoveryAction = claudeRecoveryAction
    }

    public var body: some View {
        TimelineView(.periodic(from: Date(), by: 60)) { context in
            let metrics = visibleMetrics.map { $0.effective(at: context.date) }
            let selected = metrics.first { $0.provider == selectedProvider } ?? metrics[0]
            VStack(alignment: .leading, spacing: 12) {
                header
                if metrics.count > 1 {
                    HStack(spacing: metrics.count > 3 ? 6 : 8) {
                        ForEach(metrics) { metric in
                            MacProviderTile(metric: metric, isSelected: metric.provider == selected.provider, isCrowded: metrics.count > 3, now: context.date) {
                                selectedProvider = metric.provider
                            }
                        }
                    }
                }
                MacQuotaCard(metric: selected, now: context.date,
                             recoveryAction: selected.provider == .claudeCode ? claudeRecoveryAction : nil)
                    .id(selected.provider)
                footer
            }
            .padding([.horizontal, .top], 16)
            // Centres the footer on the settings button the app overlays 10pt from the corner.
            .padding(.bottom, 10)
        }
        .background {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                MenuBarGlass()
                    .overlay((colorScheme == .dark ? Color.black : Color.white).opacity(0.06))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(colorScheme == .dark ? 0.14 : 0.45), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }

    /// Cursor, Grok Bot and Antigravity only appear once the Mac reports them;
    /// Claude and Codex keep a placeholder so a missing source reads as "no data".
    private var visibleMetrics: [UsageMetric] {
        let metrics = ProviderKind.allCases
            .filter { panelProviders.includes($0) }
            .compactMap { provider -> UsageMetric? in
                if let metric = snapshot.metric(for: provider) { return metric }
                return provider.fitsLegacyPayload ? UsageMetric(provider: provider, usedPercent: nil, note: "尚無使用資料") : nil
            }
        return metrics.isEmpty
            ? [snapshot.metrics.first ?? UsageMetric(provider: .claudeCode, usedPercent: nil, note: "尚無使用資料")]
            : metrics
    }

    /// Last update on the left, the analysis link on the right; the trailing
    /// room is for the settings button the app overlays on this corner.
    private var footer: some View {
        HStack(spacing: 10) {
            Label("最後更新 \(UpdatedAtFormatter.string(from: snapshot.generatedAt))", systemImage: "clock")
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let analysisAction {
                Button(action: analysisAction) {
                    Label("用量分析", systemImage: "chart.bar.xaxis")
                }
                .buttonStyle(PanelPillButtonStyle())
            }
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.trailing, 28)
        .frame(height: 24)
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image("PeluLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 25, height: 25)
            Text("Pelu")
                .font(.system(size: 17, weight: .semibold))
            Text("用量概覽")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: refreshAction) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("重新整理用量")
            .help("重新整理用量")
        }
    }
}

/// One provider's headline in the selector strip: primary window large, the
/// secondary window as a footnote so a nearly spent weekly or Auto pool is
/// still visible while another provider is selected.
private struct MacProviderTile: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovered = false
    let metric: UsageMetric
    let isSelected: Bool
    /// Four tiles leave no room for the status dot; the gauge already carries the status color.
    var isCrowded = false
    var now = Date()
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(metric.provider.assetName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 14, height: 14)
                    Text(metric.provider.shortName)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if !isCrowded {
                        Spacer(minLength: 2)
                        Circle().fill(metric.status.panelTint).frame(width: 5, height: 5)
                    }
                }
                Text(PercentFormatter.string(from: metric.usedPercent))
                    .font(.system(size: 21, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                MacQuotaGauge(percent: metric.usedPercent, elapsed: nil, height: 4, markerRoom: 0)
                Text(footnote)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, isCrowded ? 8 : 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(fill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.8) : stroke, lineWidth: isSelected ? 1 : 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(metric.provider.displayName)
        .accessibilityValue("\(metric.windowTitle(secondary: false)) 已用 \(PercentFormatter.string(from: metric.usedPercent))，\(footnote)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var footnote: String {
        if let weekly = metric.weeklyPercent {
            return "\(metric.windowTitle(secondary: true, compact: true)) \(PercentFormatter.string(from: weekly))"
        }
        guard metric.usedPercent != nil else { return "尚無資料" }
        if let reset = metric.resetDate, reset > now {
            return ResetTimeFormatter.string(from: reset, now: now)
        }
        return metric.windowTitle(secondary: false, compact: true)
    }

    private var fill: Color {
        if reduceTransparency { return Color(nsColor: .controlBackgroundColor) }
        let base = colorScheme == .dark ? 0.055 : 0.32
        return Color.white.opacity(isSelected || isHovered ? base * 1.6 : base)
    }

    private var stroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.09) : Color.white.opacity(0.5)
    }
}

private struct MacQuotaCard: View {
    @AppStorage("pelu.mac.quotaDisplayStyle") private var displayStyle = "rings"
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let metric: UsageMetric
    let now: Date
    var recoveryAction: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(metric.provider.assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                Text(metric.provider.displayName)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if metric.dataSource == .localEstimate {
                    Text("本機估算")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.primary.opacity(0.07), in: Capsule())
                }
                HStack(spacing: 4) {
                    Circle().fill(metric.status.panelTint).frame(width: 5, height: 5)
                    Text(metric.status.label)
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 10, weight: .medium))
            }

            if displayStyle == "bars" {
                VStack(spacing: 12) {
                    quotaRow(
                        title: metric.windowTitle(secondary: false),
                        percent: metric.usedPercent,
                        duration: metric.resolvedPrimaryWindowDurationMins,
                        reset: metric.resetDate,
                        prominent: true
                    )
                    if metric.weeklyPercent != nil {
                        quotaRow(
                            title: metric.windowTitle(secondary: true),
                            percent: metric.weeklyPercent,
                            duration: metric.resolvedSecondaryWindowDurationMins,
                            reset: metric.weeklyResetDate,
                            prominent: false,
                            showsReset: !metric.sharesResetDate
                        )
                    }
                }
            } else {
                let sharedReset = metric.sharesResetDate && metric.weeklyPercent != nil
                VStack(spacing: 8) {
                    HStack(alignment: .top, spacing: 12) {
                        ringColumn(title: metric.windowTitle(secondary: false), percent: metric.usedPercent, duration: metric.resolvedPrimaryWindowDurationMins, reset: metric.resetDate, showsReset: !sharedReset)
                        if metric.weeklyPercent != nil {
                            ringColumn(title: metric.windowTitle(secondary: true), percent: metric.weeklyPercent, duration: metric.resolvedSecondaryWindowDurationMins, reset: metric.weeklyResetDate, showsReset: !sharedReset)
                        }
                    }
                    if sharedReset, let reset = metric.resetDate {
                        Text(ResetTimeFormatter.string(from: reset, now: now))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
            }

            if let credits = metric.resetCredits, credits.availableCount > 0 {
                MacResetCreditsRow(credits: credits, provider: metric.provider, now: now)
            }

            if visibleNote != nil || staleSince != nil || recoveryAction != nil {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: staleSince != nil ? "clock.badge.exclamationmark" : "info.circle")
                    VStack(alignment: .leading, spacing: 2) {
                        if let visibleNote {
                            Text(visibleNote).fixedSize(horizontal: false, vertical: true)
                        }
                        if let staleSince {
                            Text("資料更新於 \(UpdatedAtFormatter.string(from: staleSince))")
                                .foregroundStyle(.tertiary)
                        }
                    }
                    if let recoveryAction {
                        Spacer(minLength: 6)
                        Button("立即恢復", action: recoveryAction)
                            .controlSize(.small)
                            .help("開啟 Terminal 執行 Claude Code 更新登入，45 秒後自動結束")
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(reduceTransparency
                      ? Color(nsColor: .controlBackgroundColor)
                      : (colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.32)))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.09) : Color.white.opacity(0.5), lineWidth: 0.5)
        }
    }

    private var visibleNote: String? {
        guard let note = metric.note,
              metric.usedPercent == nil || staleSince != nil
        else { return nil }
        return note
    }

    private var staleSince: Date? {
        guard let measuredAt = metric.measuredAt, now.timeIntervalSince(measuredAt) >= UsageMetric.staleAfter else { return nil }
        return measuredAt
    }

    private func ringColumn(title: String, percent: Double?, duration: Int, reset: Date?, showsReset: Bool) -> some View {
        let progress = elapsed(reset: reset, duration: duration)
        return VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            MacQuotaRings(percent: percent, elapsed: progress)
                .frame(width: 92, height: 92)
            if showsReset {
                Text(reset.map { ResetTimeFormatter.string(from: $0, now: now) } ?? "重置時間未定")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Two lines per window: name, reset and the number, then the gauge.
    private func quotaRow(title: String, percent: Double?, duration: Int, reset: Date?, prominent: Bool, showsReset: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                if showsReset {
                    Text(percent == nil ? "尚無資料" : (reset.map { ResetTimeFormatter.string(from: $0, now: now) } ?? "重置時間未定"))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Text(PercentFormatter.string(from: percent))
                    .font(.system(size: prominent ? 22 : 17, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            MacQuotaGauge(percent: percent, elapsed: elapsed(reset: reset, duration: duration), height: prominent ? 6 : 5)
        }
    }

    private func elapsed(reset: Date?, duration: Int) -> Double? {
        guard let reset, duration > 0 else { return nil }
        // Once a reset passes, wait for the next source window before showing a marker.
        guard reset > now else { return nil }
        return min(1, max(0, 1 - reset.timeIntervalSince(now) / (Double(duration) * 60)))
    }
}

/// Free limit resets the account holds. Pelu never redeems them.
private struct MacResetCreditsRow: View {
    let credits: UsageResetCredits
    let provider: ProviderKind
    let now: Date

    private var helpText: String {
        switch provider {
        case .claudeCode:
            "帳號送的免費額度重置，在 Claude Code 撞到用量上限時可以選擇使用。Pelu 只顯示，不會替你使用。"
        default:
            "帳號送的免費額度重置，可在 Codex 裡使用，一張會把 5 小時與每週額度一起歸零。Pelu 只顯示，不會替你使用。"
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "ticket.fill")
                .foregroundStyle(Color.accentColor)
            Text("\(credits.availableCount) 張重置卷可用")
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            if let expiry = credits.nextExpiry {
                Text(expiryText(expiry))
                    .monospacedDigit()
                    .foregroundStyle(expiresSoon(expiry) ? PeluTheme.amber : .secondary)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help(helpText)
        .accessibilityElement(children: .combine)
    }

    private func expiresSoon(_ expiry: Date) -> Bool {
        expiry.timeIntervalSince(now) < 3 * 86400
    }

    private func expiryText(_ expiry: Date) -> String {
        let remaining = expiry.timeIntervalSince(now)
        if remaining < 86400 {
            return "最快 \(ResetTimeFormatter.remaining(until: expiry, now: now) ?? "不到一小時")後到期"
        }
        if remaining < 7 * 86400 {
            return "最快 \(Int(remaining / 86400)) 天後到期"
        }
        return "最快 \(expiry.formatted(.dateTime.month(.defaultDigits).day())) 到期"
    }
}

private extension UsageStatus {
    /// Healthy usage follows the system accent color in the panel; caution
    /// and warning keep their amber and coral.
    var panelTint: Color { self == .normal ? .accentColor : tintColor }
}

/// A quiet capsule that matches the settings button beside it.
private struct PanelPillButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.titleAndIcon)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(isHovered ? .primary : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(.primary.opacity(configuration.isPressed ? 0.14 : (isHovered ? 0.1 : 0.06)), in: Capsule())
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

private struct MacQuotaRings: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let percent: Double?
    let elapsed: Double?

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.08), lineWidth: 7)
            if let percent, percent.isFinite {
                Circle()
                    .trim(from: 0, to: min(1, max(0, percent / 100)))
                    .stroke(UsageStatus.from(percent: percent).panelTint, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Circle()
                .stroke(.primary.opacity(0.06), style: StrokeStyle(lineWidth: 4, dash: elapsed == nil ? [2, 4] : []))
                .padding(11)
            if let elapsed {
                Circle()
                    .trim(from: 0, to: min(1, max(0, elapsed)))
                    .stroke(.primary.opacity(0.45), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(11)
            }
            VStack(spacing: 2) {
                Text(PercentFormatter.string(from: percent))
                    .font(.system(size: 19, weight: .semibold)).monospacedDigit()
                Text("已用").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(4)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: percent)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: elapsed)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("雙環配額")
        .accessibilityValue("已用 \(PercentFormatter.string(from: percent))，" + (elapsed.map { "週期已過 \(Int($0 * 100))%" } ?? "週期進度未定"))
    }
}

private struct MacQuotaGauge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let percent: Double?
    let elapsed: Double?
    var height: CGFloat = 7
    /// Vertical room for the elapsed marker, reserved even without one so the row doesn't jump.
    var markerRoom: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.08))
                if let percent {
                    Capsule()
                        .fill(UsageStatus.from(percent: percent).panelTint)
                        .frame(width: geometry.size.width * min(1, max(0, percent / 100)))
                }
                if let elapsed {
                    Capsule()
                        .fill(.primary.opacity(0.8))
                        .frame(width: 2, height: height + 6)
                        .offset(x: min(max(0, geometry.size.width * elapsed - 1), max(0, geometry.size.width - 2)))
                }
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
        }
        .frame(height: height + markerRoom)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: percent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("配額用量")
        .accessibilityValue(accessibleValue)
    }

    private var accessibleValue: String {
        var value = percent.map { "已用 \(PercentFormatter.string(from: $0))" } ?? "尚無資料"
        if let elapsed {
            value += "，週期已過 \(Int(elapsed * 100))%"
        }
        return value
    }
}

/// Behind-window blending lets the desktop show through the menu-bar NSPanel.
private struct MenuBarGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = TransparentEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}

    private final class TransparentEffectView: NSVisualEffectView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isOpaque = false
            window?.backgroundColor = .clear
        }
    }
}

#Preview("Glass · Light") {
    PeluMacDashboardView(snapshot: .demo(), refreshAction: {})
        .frame(width: 392)
        .preferredColorScheme(.light)
}

#Preview("Glass · Dark") {
    PeluMacDashboardView(snapshot: .demo(), refreshAction: {})
        .frame(width: 392)
        .preferredColorScheme(.dark)
}

#Preview("With Cursor") {
    let now = Date()
    let demo = UsageSnapshot.demo(now: now)
    let cycleEnd = now.addingTimeInterval(29 * 86400)
    PeluMacDashboardView(snapshot: UsageSnapshot(generatedAt: now, source: .local, metrics: demo.metrics + [
        UsageMetric(
            provider: .cursor, usedPercent: 10, weeklyPercent: 1,
            primaryWindowDurationMins: 31 * 1440, secondaryWindowDurationMins: 31 * 1440,
            resetDate: cycleEnd, weeklyResetDate: cycleEnd,
            dataSource: .officialQuota, measuredAt: now
        ),
        UsageMetric(
            provider: .grokBot, usedPercent: 51,
            primaryWindowDurationMins: 7 * 1440,
            resetDate: now.addingTimeInterval(3 * 86400),
            dataSource: .officialQuota, measuredAt: now
        ),
    ]), refreshAction: {}, analysisAction: {})
    .frame(width: 392)
}
#endif
