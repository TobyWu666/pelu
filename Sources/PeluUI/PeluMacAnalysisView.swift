#if os(macOS)
import Charts
import PeluCore
import SwiftUI

/// The settings window's「用量分析」pane. Answers, in order: how much is used
/// now, whether it will run out before the reset, how usage moved over time,
/// and when in the day it gets used.
public struct PeluMacAnalysisView: View {
    private let snapshot: UsageSnapshot
    private let history: MacUsageHistory
    private let historyError: String?
    private let claudeCost: ClaudeCostSummary?
    private let detectedClaudePlan: ClaudePlan?
    private let codexCost: CodexCostSummary?
    private let codexAccountUsage: CodexAccountTokenUsage?
    private let detectedCodexPlan: CodexPlan?
    @AppStorage("pelu.mac.claudePlan") private var claudePlanRaw = "auto"
    @AppStorage("pelu.mac.codexPlan") private var codexPlanRaw = "auto"
    @AppStorage("pelu.mac.analysisProvider") private var providerRaw = ProviderKind.claudeCode.rawValue
    @AppStorage("pelu.mac.analysisDays") private var days = 7
    @State private var selectedDate: Date?

    public init(snapshot: UsageSnapshot, history: MacUsageHistory, historyError: String? = nil,
                claudeCost: ClaudeCostSummary? = nil, detectedClaudePlan: ClaudePlan? = nil,
                codexCost: CodexCostSummary? = nil, codexAccountUsage: CodexAccountTokenUsage? = nil,
                detectedCodexPlan: CodexPlan? = nil) {
        self.snapshot = snapshot
        self.history = history
        self.historyError = historyError
        self.claudeCost = claudeCost
        self.detectedClaudePlan = detectedClaudePlan
        self.codexCost = codexCost
        self.codexAccountUsage = codexAccountUsage
        self.detectedCodexPlan = detectedCodexPlan
    }

    public var body: some View {
        TimelineView(.periodic(from: Date(), by: 60)) { context in
            content(now: context.date)
        }
    }

    private var provider: ProviderKind {
        let chosen = ProviderKind(rawValue: providerRaw) ?? .claudeCode
        return providers.contains(chosen) ? chosen : providers.first ?? .claudeCode
    }

    private var providers: [ProviderKind] {
        ProviderKind.allCases.filter { $0.fitsLegacyPayload || snapshot.metric(for: $0) != nil }
    }

    private func content(now: Date) -> some View {
        let metric = snapshot.metric(for: provider)?.effective(at: now)
        let windows = Self.windows(for: provider, metric: metric)
        let start = now.addingTimeInterval(-Double(days) * 86400)
        let series = windows.map { window in
            AnalysisSeries(window: window, points: history.points(provider: provider, secondary: window.secondary, since: start))
        }
        let primary = series.first

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let historyError {
                    Label(historyError, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                section("現在用了多少", caption: "長條是已用額度，直線刻度是這個週期已經過了多少時間。長條超過刻度，代表用得比平均快。") {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(windows) { window in
                            WindowCard(window: window, metric: metric, now: now)
                        }
                    }
                }

                if provider == .claudeCode {
                    claudeCostSection(start: start, now: now)
                } else if provider == .codex {
                    codexCostSection(start: start, now: now)
                }

                section("用量走勢", caption: trendCaption(windows)) {
                    VStack(alignment: .leading, spacing: 12) {
                        legend(windows)
                        if series.allSatisfy({ $0.points.isEmpty }) {
                            emptyHistory.frame(height: 220)
                        } else {
                            trendChart(series, start: start, now: now)
                        }
                    }
                }

                if let primary, !primary.points.isEmpty {
                    let stats = AnalysisStats(points: primary.points, days: days, now: now)
                    HStack(spacing: 12) {
                        statTile("用到上限", value: stats.limitHits == 0 ? "沒有" : "\(stats.limitHits) 次",
                                 detail: "\(primary.window.title)額度用完的次數",
                                 tint: stats.limitHits == 0 ? nil : PeluTheme.coral)
                        statTile(days == 1 ? "最高" : "平均每日最高", value: PercentFormatter.string(from: stats.averagePeak),
                                 detail: days == 1 ? "24 小時內最高用量" : "每天最高用量的平均")
                        statTile("最常用的時段", value: stats.busiestHour.map { Self.hourRange($0) } ?? "—",
                                 detail: "額度增加最多的時段")
                    }

                    section(days == 1 ? "每小時最高用量" : "每天最高用量",
                            caption: "\(primary.window.title)額度在\(days == 1 ? "每個小時" : "每一天")最高用到多少。橘色接近上限，紅色是快用完或已用完。") {
                        peakChart(stats.peaks, start: start, now: now)
                    }

                    section("一天中什麼時候在用", caption: "把\(days == 1 ? "過去 24 小時" : "過去 \(days) 天")的\(primary.window.title)額度增加量，依時段加總。越高代表那個時段用得越多。") {
                        hourChart(stats.hourly)
                    }
                }

                providerSection(metric: metric, start: start, now: now)

                Text("資料只存在這台 Mac，保留 30 天。Pelu 關閉或電腦睡眠時不會記錄，圖上會留白。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        }
        .onChange(of: providerRaw) { _, _ in selectedDate = nil }
        .onChange(of: days) { _, _ in selectedDate = nil }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("用量分析").font(.system(size: 22, weight: .semibold))
                Text("看額度用得多快、會不會在重置前用完。").foregroundStyle(.secondary)
            }
            HStack(alignment: .center, spacing: 12) {
                AnalysisSegmentedControl(
                    options: providers.map { ($0.rawValue, $0.displayName) },
                    selection: Binding(get: { provider.rawValue }, set: { providerRaw = $0 })
                )
                Spacer(minLength: 12)
                AnalysisSegmentedControl(
                    options: [(1, "24 小時"), (7, "7 天"), (30, "30 天")],
                    selection: $days
                )
            }
        }
    }

    // MARK: - Trend

    private func trendCaption(_ windows: [AnalysisWindow]) -> String {
        let reset = "線突然往下掉是額度重置；中間空白代表那段時間沒有量測。"
        return windows.count > 1
            ? "兩條線分別是\(windows.map(\.title).joined(separator: "和"))額度。" + reset
            : "\(windows.first?.title ?? "")額度隨時間的變化。" + reset
    }

    private func legend(_ windows: [AnalysisWindow]) -> some View {
        HStack(spacing: 14) {
            ForEach(windows) { window in
                HStack(spacing: 5) {
                    Capsule().fill(window.color).frame(width: 14, height: 4)
                    Text(window.title + "額度").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func trendChart(_ series: [AnalysisSeries], start: Date, now: Date) -> some View {
        let hovered = selectedDate.map { date in
            series.compactMap { s -> (AnalysisWindow, MacUsagePoint)? in
                guard let point = s.points.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }),
                      abs(point.date.timeIntervalSince(date)) < max(1800, Double(days) * 3600) else { return nil }
                return (s.window, point)
            }
        } ?? []
        return Chart {
            RuleMark(y: .value("上限", 100))
                .foregroundStyle(PeluTheme.coral.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .annotation(position: .top, alignment: .leading) {
                    Text("上限").font(.caption2).foregroundStyle(PeluTheme.coral)
                }
            ForEach(series) { s in
                ForEach(s.points) { point in
                    if s.window.secondary == false {
                        AreaMark(x: .value("時間", point.date), y: .value("已用", point.percent),
                                 series: .value("線", "\(s.window.id)-\(point.segment)"))
                            .foregroundStyle(LinearGradient(colors: [s.window.color.opacity(0.22), s.window.color.opacity(0.02)],
                                                            startPoint: .top, endPoint: .bottom))
                    }
                    LineMark(x: .value("時間", point.date), y: .value("已用", point.percent),
                             series: .value("線", "\(s.window.id)-\(point.segment)"))
                        .foregroundStyle(s.window.color)
                        .lineStyle(StrokeStyle(lineWidth: s.window.secondary ? 1.6 : 2))
                }
                ForEach(s.lonePoints) { point in
                    PointMark(x: .value("時間", point.date), y: .value("已用", point.percent))
                        .foregroundStyle(s.window.color)
                        .symbolSize(10)
                }
            }
            if let first = hovered.first {
                RuleMark(x: .value("選取", first.1.date))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(first.1.date.formatted(date: days == 1 ? .omitted : .abbreviated, time: .shortened))
                                .foregroundStyle(.secondary)
                            ForEach(hovered, id: \.0.id) { window, point in
                                HStack(spacing: 5) {
                                    Circle().fill(window.color).frame(width: 6, height: 6)
                                    Text("\(window.title) \(PercentFormatter.string(from: point.percent))")
                                }
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .padding(7)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                    }
                ForEach(hovered, id: \.0.id) { window, point in
                    PointMark(x: .value("時間", point.date), y: .value("已用", point.percent))
                        .foregroundStyle(window.color)
                        .symbolSize(36)
                }
            }
        }
        .chartYScale(domain: 0...105)
        .chartXScale(domain: start...now)
        .chartYAxis {
            AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine()
                AxisValueLabel { if let number = value.as(Int.self) { Text("\(number)%") } }
            }
        }
        .chartXAxis { timeAxis }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            if let frame = proxy.plotFrame {
                                selectedDate = proxy.value(atX: location.x - geometry[frame].minX)
                            }
                        case .ended:
                            selectedDate = nil
                        }
                    }
            }
        }
        .frame(height: 220)
        .padding(.top, 8)
    }

    private var timeAxis: some AxisContent {
        AxisMarks(values: .automatic(desiredCount: days == 1 ? 6 : days == 7 ? 7 : 6)) { value in
            AxisGridLine()
            AxisValueLabel {
                if let date = value.as(Date.self) {
                    Text(days == 1 ? date.formatted(date: .omitted, time: .shortened)
                                   : date.formatted(.dateTime.month(.defaultDigits).day()))
                }
            }
        }
    }

    // MARK: - Peaks & hours

    private func peakChart(_ peaks: [AnalysisPeak], start: Date, now: Date) -> some View {
        Chart(peaks) { peak in
            BarMark(x: .value("時間", peak.date, unit: days == 1 ? .hour : .day),
                    y: .value("最高", peak.percent))
                .foregroundStyle(Self.statusColor(peak.percent))
                .cornerRadius(3)
        }
        .chartYScale(domain: 0...100)
        .chartXScale(domain: start...now)
        .chartYAxis {
            AxisMarks(values: [0, 50, 100]) { value in
                AxisGridLine()
                AxisValueLabel { if let number = value.as(Int.self) { Text("\(number)%") } }
            }
        }
        .chartXAxis { timeAxis }
        .frame(height: 140)
    }

    private func hourChart(_ hourly: [AnalysisHour]) -> some View {
        let top = hourly.map(\.increase).max() ?? 0
        return Chart(hourly) { hour in
            BarMark(x: .value("時段", "\(hour.hour)"), y: .value("增加", hour.increase))
                .foregroundStyle(hour.increase == top && top > 0 ? Color.accentColor : Color.accentColor.opacity(0.35))
                .cornerRadius(2)
        }
        .chartXScale(domain: (0..<24).map { "\($0)" })
        .chartXAxis {
            AxisMarks { value in
                if let hour = value.as(String.self), let number = Int(hour), number % 3 == 0 {
                    AxisValueLabel { Text("\(number) 點") }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel { if let number = value.as(Double.self) { Text("\(Int(number))%") } }
            }
        }
        .frame(height: 120)
    }

    // MARK: - Cost

    private var claudePlan: (plan: ClaudePlan, detected: Bool) {
        if let chosen = ClaudePlan(rawValue: claudePlanRaw) { return (chosen, false) }
        return (detectedClaudePlan ?? .pro, detectedClaudePlan != nil)
    }

    private var codexPlan: (plan: CodexPlan, detected: Bool) {
        if let chosen = CodexPlan(rawValue: codexPlanRaw) { return (chosen, false) }
        return (detectedCodexPlan ?? .plus, detectedCodexPlan != nil)
    }

    private var rangeName: String { days == 1 ? "過去 24 小時" : "過去 \(days) 天" }

    @ViewBuilder
    private func claudeCostSection(start: Date, now: Date) -> some View {
        section("費用估算", caption: "把這台 Mac 上 Claude Code 的 Token 用量，用 Claude API 公開價格換算，看訂閱幫你省了多少。不含 claude.ai 網頁與手機上的對話；方案月費依天數平均分攤。") {
            if let cost = claudeCost {
                let plan = claudePlan
                costBody(apiUSD: cost.usd(since: start), planTitle: plan.plan.title, planMonthlyUSD: plan.plan.monthlyUSD,
                         buckets: cost.buckets, emptyText: rangeName + "沒有 Claude Code 用量", start: start, now: now) {
                    modelBreakdown(cost.usdByModel, unpricedTokens: 0)
                } picker: {
                    planPicker(title: plan.plan.title, raw: $claudePlanRaw, detected: plan.detected,
                               detectedTitle: detectedClaudePlan?.title,
                               options: ClaudePlan.allCases.map { ($0.rawValue, $0.title, $0.monthlyUSD) })
                }
            } else {
                loading("正在讀取 Claude Code 紀錄…")
            }
        }
    }

    @ViewBuilder
    private func codexCostSection(start: Date, now: Date) -> some View {
        section("費用估算", caption: "把這台 Mac 上執行的 Codex 工作階段，依各模型的 OpenAI API 公開價格（標準方案）換算，看訂閱幫你省了多少。雲端與其他電腦上的工作不在這裡，總量見下方「Token 用在哪裡」；方案月費依天數平均分攤。") {
            if let cost = codexCost {
                let plan = codexPlan
                costBody(apiUSD: cost.usd(since: start), planTitle: plan.plan.title, planMonthlyUSD: plan.plan.monthlyUSD,
                         buckets: cost.buckets, emptyText: rangeName + "這台 Mac 沒有 Codex 工作階段", start: start, now: now) {
                    modelBreakdown(cost.usdByModel, unpricedTokens: cost.unpricedTokens)
                } picker: {
                    planPicker(title: plan.plan.title, raw: $codexPlanRaw, detected: plan.detected,
                               detectedTitle: detectedCodexPlan?.title,
                               options: CodexPlan.allCases.map { ($0.rawValue, $0.title, $0.monthlyUSD) })
                }
            } else {
                loading("正在讀取 Codex 紀錄…")
            }
        }
    }

    private func loading(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
    }

    private func costBody<Breakdown: View, Picker: View>(
        apiUSD: Double, planTitle: String, planMonthlyUSD: Double, buckets: [ClaudeCostBucket], emptyText: String,
        start: Date, now: Date, @ViewBuilder breakdown: () -> Breakdown, @ViewBuilder picker: () -> Picker
    ) -> some View {
        let planUSD = planMonthlyUSD * Double(days) / 30
        let saved = apiUSD - planUSD
        let bars = Self.costBars(buckets, since: start, days: days)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                statTile("API 計價約", value: Self.usd(apiUSD), detail: rangeName + "，若改用 API 付費")
                statTile("方案費用", value: Self.usd(planUSD),
                         detail: "\(planTitle) $\(Int(planMonthlyUSD))／月" + (days == 30 ? "" : "，分攤 \(days) 天"))
                statTile(saved >= 0 ? "省下" : "多付", value: Self.usd(abs(saved)),
                         detail: planUSD > 0 && apiUSD > 0 ? "API 費用是方案的 \(Self.multiple(apiUSD / planUSD))" : "這段期間幾乎沒有使用",
                         tint: saved >= 0 ? Color.accentColor : PeluTheme.coral)
            }
            if bars.isEmpty {
                Text(emptyText).foregroundStyle(.secondary)
            } else {
                costChart(bars, planPerBar: planMonthlyUSD / (days == 1 ? 30 * 24 : 30), start: start, now: now)
            }
            HStack(alignment: .firstTextBaseline) {
                breakdown()
                Spacer()
                picker()
            }
        }
    }

    private func costChart(_ bars: [ClaudeCostBucket], planPerBar: Double, start: Date, now: Date) -> some View {
        Chart {
            ForEach(bars) { bar in
                BarMark(x: .value("時間", bar.hour, unit: days == 1 ? .hour : .day), y: .value("費用", bar.usd))
                    .foregroundStyle(PeluTheme.amber.gradient)
                    .cornerRadius(3)
            }
            RuleMark(y: .value("方案", planPerBar))
                .foregroundStyle(Color.accentColor)
                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                .annotation(position: .top, alignment: .trailing) {
                    Text("方案每\(days == 1 ? "小時" : "天") \(Self.usd(planPerBar))")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
        }
        .chartXScale(domain: start...now)
        .chartXAxis { timeAxis }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel { if let usd = value.as(Double.self) { Text(Self.usd(usd)) } }
            }
        }
        .frame(height: 140)
    }

    private func modelBreakdown(_ usdByModel: [String: Double], unpricedTokens: Int) -> some View {
        let parts = usdByModel.filter { $0.value >= 0.01 }.sorted { $0.value > $1.value }
        var text = parts.isEmpty ? "" : "近一個月各模型：" + parts.map { "\($0.key) \(Self.usd($0.value))" }.joined(separator: " · ")
        if unpricedTokens > 0 {
            text += (text.isEmpty ? "" : "\n") + "另有 \(unpricedTokens.formatted(.number.notation(.compactName))) Token 來自未公布價格的模型，未計入"
        }
        return Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func planPicker(title: String, raw: Binding<String>, detected: Bool, detectedTitle: String?,
                            options: [(raw: String, title: String, monthlyUSD: Double)]) -> some View {
        Menu {
            Picker("方案", selection: raw) {
                Text("自動偵測" + (detectedTitle.map { "（\($0)）" } ?? "")).tag("auto")
                ForEach(options, id: \.raw) { option in
                    Text("\(option.title)  $\(Int(option.monthlyUSD))／月").tag(option.raw)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text("方案：\(title)" + (raw.wrappedValue == "auto" ? (detected ? "（自動）" : "（預設）") : ""))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.caption)
    }

    /// Hourly buckets for 24 hours, daily ones otherwise.
    static func costBars(_ buckets: [ClaudeCostBucket], since start: Date, days: Int, calendar: Calendar = .current) -> [ClaudeCostBucket] {
        let recent = buckets.filter { $0.hour >= start }
        guard days > 1 else { return recent }
        var byDay: [Date: (usd: Double, tokens: Int)] = [:]
        for bucket in recent {
            let day = calendar.startOfDay(for: bucket.hour)
            byDay[day, default: (0, 0)].usd += bucket.usd
            byDay[day, default: (0, 0)].tokens += bucket.tokens
        }
        return byDay.map { ClaudeCostBucket(hour: $0.key, usd: $0.value.usd, tokens: $0.value.tokens) }.sorted { $0.hour < $1.hour }
    }

    static func usd(_ value: Double) -> String {
        value >= 100 ? "$\(Int(value.rounded()))" : String(format: "$%.2f", value)
    }

    static func multiple(_ ratio: Double) -> String {
        if ratio < 1 { return ratio < 0.01 ? "不到 1%" : "\(Int((ratio * 100).rounded()))%" }
        return ratio >= 10 ? "\(Int(ratio.rounded())) 倍" : String(format: "%.1f 倍", ratio)
    }

    // MARK: - Provider detail

    @ViewBuilder
    private func providerSection(metric: UsageMetric?, start: Date, now: Date) -> some View {
        switch provider {
        case .codex:
            section("Token 用在哪裡", caption: "上方是整個帳號每天用掉的 Token，包含雲端、其他電腦與 ChatGPT 裡的 Codex，由 Codex 提供。下方是這台 Mac 最近 24 小時有活動的工作階段，累計送出與產生的 Token；快取輸入是重複送出的內容，費用較低。") {
                VStack(alignment: .leading, spacing: 16) {
                    accountTokenPanel(start: start, now: now)
                    tokenPanel(metric?.tokenUsage)
                }
            }
        case .cursor:
            section("帳單週期", caption: "Cursor 方案分成兩個額度：API 用於指定模型，Auto 涵蓋 Auto 與 Composer。兩者分開計算，都在帳單週期結束時重置。") {
                periodRow(metric, label: "本期", now: now)
            }
        case .grokBot:
            section("每週額度", caption: "Grok Bot 每週重置，和 Cursor 方案額度分開計算，透過這台 Mac 上 Cursor 登入的帳號讀取。") {
                periodRow(metric, label: "本週", now: now)
            }
        case .antigravity:
            section("配額視窗", caption: "Antigravity 的 Gemini 與 Claude／GPT 模型群組各有 5 小時與每週額度；這裡顯示每個週期中最吃緊的一組，資料來自 agy CLI。") {
                periodRow(metric, label: "5 小時", now: now)
            }
        case .claudeCode:
            if let context = metric?.contextWindowPercent {
                section("目前對話的 Context", caption: "最近一次終端機工作階段的對話長度占 Context 上限多少，滿了 Claude Code 會壓縮對話。和帳號額度無關。") {
                    UsageBar(percent: context, color: Self.statusColor(context), marker: nil)
                    Text(PercentFormatter.string(from: context)).font(.title3.weight(.semibold).monospacedDigit())
                }
            }
        }
    }

    private func periodRow(_ metric: UsageMetric?, label: String, now: Date) -> some View {
        Group {
            if let reset = metric?.resetDate {
                let start = reset.addingTimeInterval(-Double(metric?.resolvedPrimaryWindowDurationMins ?? 0) * 60)
                LabeledContent(label, value: "\(start.formatted(date: .abbreviated, time: .omitted)) – \(reset.formatted(date: .abbreviated, time: .omitted))")
                LabeledContent("距離重置", value: ResetTimeFormatter.remaining(until: reset, now: now) ?? "已重置")
            } else {
                Text("尚無資料").foregroundStyle(.secondary)
            }
        }
    }

    private func tokenPanel(_ usage: CodexTokenUsage?) -> some View {
        Group {
            if let usage, !usage.isEmpty {
                let parts = [
                    TokenPart(name: "一般輸入", count: usage.inputTokens - usage.cachedInputTokens, color: Color.accentColor),
                    TokenPart(name: "快取輸入", count: usage.cachedInputTokens, color: Color.primary.opacity(0.55)),
                    TokenPart(name: "輸出", count: usage.outputTokens, color: PeluTheme.amber),
                ]
                let total = max(1, parts.map(\.count).reduce(0, +))
                HStack(spacing: 24) {
                    Chart(parts) { part in
                        SectorMark(angle: .value("Token", part.count), innerRadius: .ratio(0.62), angularInset: 1.5)
                            .foregroundStyle(part.color)
                            .cornerRadius(3)
                    }
                    .chartBackground { _ in
                        VStack(spacing: 0) {
                            Text(total.formatted(.number.notation(.compactName)))
                                .font(.title3.weight(.semibold).monospacedDigit())
                            Text("Token").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 130, height: 130)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(parts) { part in
                            HStack(spacing: 8) {
                                Circle().fill(part.color).frame(width: 8, height: 8)
                                Text(part.name)
                                Spacer()
                                Text(part.count.formatted(.number.notation(.compactName)))
                                    .monospacedDigit()
                                Text(PercentFormatter.string(from: Double(part.count) / Double(total) * 100))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, alignment: .trailing)
                            }
                        }
                    }
                    .font(.callout)
                }
            } else {
                Text("這台 Mac 最近 24 小時沒有 Codex 工作階段").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func accountTokenPanel(start: Date, now: Date) -> some View {
        if let usage = codexAccountUsage, !usage.days.isEmpty {
            // At least a week, so the 24-hour range still shows a trend.
            let chartStart = min(start, now.addingTimeInterval(-7 * 86400))
            let firstDay = Calendar.current.startOfDay(for: chartStart)
            let shown = usage.days.filter { $0.date >= firstDay }
            // Codex publishes a day's bucket after it ends, so show the latest one.
            let latest = usage.days.last!
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    statTile("最近一天", value: Self.tokens(latest.tokens),
                             detail: latest.date.formatted(.dateTime.month(.defaultDigits).day()) + "，整個帳號")
                    statTile(days == 1 ? "近 7 天" : rangeName.replacingOccurrences(of: "過去 ", with: "近 "),
                             value: Self.tokens(usage.tokens(since: chartStart)), detail: "每天平均 \(Self.tokens(usage.tokens(since: chartStart) / max(1, shown.count)))")
                    statTile("累計", value: usage.lifetimeTokens.map(Self.tokens) ?? "—", detail: "這個帳號用過的全部 Token")
                }
                Chart(shown) { day in
                    BarMark(x: .value("日期", day.date, unit: .day), y: .value("Token", day.tokens))
                        .foregroundStyle(Color.accentColor.gradient)
                        .cornerRadius(3)
                }
                .chartXScale(domain: firstDay...now)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 7)) { value in
                        AxisGridLine()
                        AxisValueLabel { if let date = value.as(Date.self) { Text(date.formatted(.dateTime.month(.defaultDigits).day())) } }
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine()
                        AxisValueLabel { if let count = value.as(Int.self) { Text(Self.tokens(count)) } }
                    }
                }
                .frame(height: 120)
                Text("更新於 \(usage.fetchedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        } else {
            Text("還沒讀到帳號的每日 Token：需要這台 Mac 的 Codex 已登入，Pelu 每 30 分鐘讀一次。").foregroundStyle(.secondary)
        }
    }

    static func tokens(_ count: Int) -> String { count.formatted(.number.notation(.compactName)) }

    // MARK: - Building blocks

    private var emptyHistory: some View {
        ContentUnavailableView("還沒有紀錄", systemImage: "chart.xyaxis.line",
                               description: Text("Pelu 開著的時候會自動記錄，過一陣子再回來看。"))
    }

    private func section<Content: View>(_ title: String, caption: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func statTile(_ title: String, value: String, detail: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint ?? .primary)
            Text(detail).font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    static func statusColor(_ percent: Double) -> Color {
        switch percent {
        case ..<70: Color.accentColor
        case 70..<90: PeluTheme.amber
        default: PeluTheme.coral
        }
    }

    static func hourRange(_ hour: Int) -> String {
        "\(hour)–\((hour + 1) % 24) 點"
    }

    static func windows(for provider: ProviderKind, metric: UsageMetric?) -> [AnalysisWindow] {
        let primary = AnalysisWindow(
            secondary: false,
            title: metric?.windowTitle(secondary: false) ?? "主要",
            percent: metric?.usedPercent,
            reset: metric?.resetDate,
            durationMins: metric?.resolvedPrimaryWindowDurationMins ?? 0,
            color: Color.accentColor
        )
        guard provider.hasSecondaryWindow else { return [primary] }
        return [primary, AnalysisWindow(
            secondary: true,
            title: metric?.windowTitle(secondary: true) ?? "次要",
            percent: metric?.weeklyPercent,
            reset: metric?.weeklyResetDate,
            durationMins: metric?.resolvedSecondaryWindowDurationMins ?? 0,
            color: Color.primary.opacity(0.55)
        )]
    }
}

// MARK: - Current window card

private struct WindowCard: View {
    let window: AnalysisWindow
    let metric: UsageMetric?
    let now: Date

    var body: some View {
        let elapsed = window.elapsed(at: now)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.title + "額度").font(.subheadline.weight(.medium))
                Spacer()
                if let reset = window.reset, reset > now {
                    Text((ResetTimeFormatter.remaining(until: reset, now: now) ?? "即將") + "後重置")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(PercentFormatter.string(from: window.percent))
                .font(.system(size: 34, weight: .semibold).monospacedDigit())
                .foregroundStyle(window.percent.map(PeluMacAnalysisView.statusColor) ?? .secondary)
            UsageBar(percent: window.percent ?? 0, color: window.percent.map(PeluMacAnalysisView.statusColor) ?? .secondary,
                     marker: elapsed)
            HStack {
                Text("已用 \(PercentFormatter.string(from: window.percent))")
                Spacer()
                if let elapsed {
                    Text("時間已過 \(PercentFormatter.string(from: elapsed * 100))")
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            Label(verdict.text, systemImage: verdict.symbol)
                .font(.callout)
                .foregroundStyle(verdict.tint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Straight-line projection from the window start to now.
    private var verdict: (text: String, symbol: String, tint: Color) {
        guard let percent = window.percent else {
            return ("尚無資料", "questionmark.circle", .secondary)
        }
        if percent >= 99.5 {
            let reset = window.reset.flatMap { ResetTimeFormatter.remaining(until: $0, now: now) }.map { "，\($0)後重置" } ?? ""
            return ("已用完" + reset, "xmark.octagon.fill", PeluTheme.coral)
        }
        guard let elapsed = window.elapsed(at: now), let reset = window.reset else {
            return ("沒有重置時間，無法估算", "minus.circle", .secondary)
        }
        if elapsed < 0.08 || percent < 1 {
            return ("週期剛開始，還看不出速度", "hourglass", .secondary)
        }
        let projected = percent / elapsed
        if projected <= 100 {
            let text = projected < 60 ? "很充裕，照這速度重置時約用到 \(Int(projected.rounded()))%"
                                      : "夠用，照這速度重置時約用到 \(Int(projected.rounded()))%"
            return (text, "checkmark.circle.fill", projected < 85 ? Color.accentColor : PeluTheme.amber)
        }
        // Time to reach 100% at the current average rate.
        let windowStart = reset.addingTimeInterval(-Double(window.durationMins) * 60)
        let perSecond = percent / now.timeIntervalSince(windowStart)
        let runOut = now.addingTimeInterval((100 - percent) / perSecond)
        let early = ResetTimeFormatter.remaining(until: reset, now: runOut).map { "，比重置早 \($0)" } ?? ""
        return ("照這速度會在 \(runOut.formatted(date: .omitted, time: .shortened)) 左右用完\(early)",
                "exclamationmark.triangle.fill", PeluTheme.coral)
    }
}

/// A used-quota bar with an optional tick for elapsed time.
private struct UsageBar: View {
    let percent: Double
    let color: Color
    let marker: Double?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color)
                    .frame(width: max(4, width * min(1, max(0, percent / 100))))
                if let marker {
                    Rectangle()
                        .fill(.primary.opacity(0.75))
                        .frame(width: 2, height: 16)
                        .offset(x: min(width - 2, max(0, width * marker - 1)))
                }
            }
        }
        .frame(height: 10)
    }
}

// MARK: - Models

struct AnalysisWindow: Identifiable {
    let secondary: Bool
    let title: String
    let percent: Double?
    let reset: Date?
    let durationMins: Int
    let color: Color
    var id: String { secondary ? "secondary" : "primary" }

    func elapsed(at now: Date) -> Double? {
        guard let reset, reset > now, durationMins > 0 else { return nil }
        return min(1, max(0, 1 - reset.timeIntervalSince(now) / (Double(durationMins) * 60)))
    }
}

private struct AnalysisSeries: Identifiable {
    let window: AnalysisWindow
    let points: [MacUsagePoint]
    var id: String { window.id }

    /// Readings with no neighbour in their segment; a line can't draw them.
    var lonePoints: [MacUsagePoint] {
        let counts = Dictionary(grouping: points, by: \.segment).mapValues(\.count)
        return points.filter { counts[$0.segment] == 1 }
    }
}

struct AnalysisPeak: Identifiable {
    let date: Date
    let percent: Double
    var id: Date { date }
}

struct AnalysisHour: Identifiable {
    let hour: Int
    let increase: Double
    var id: Int { hour }
}

/// Summaries of one window's readings over the chosen range.
struct AnalysisStats {
    let peaks: [AnalysisPeak]
    let hourly: [AnalysisHour]
    let limitHits: Int
    let averagePeak: Double?
    let busiestHour: Int?

    init(points: [MacUsagePoint], days: Int, now: Date, calendar: Calendar = .current) {
        let unit: Calendar.Component = days == 1 ? .hour : .day
        var peakByBucket: [Date: Double] = [:]
        for point in points {
            let bucket = calendar.dateInterval(of: unit, for: point.date)?.start ?? point.date
            peakByBucket[bucket] = max(peakByBucket[bucket] ?? 0, point.percent)
        }
        peaks = peakByBucket.map { AnalysisPeak(date: $0.key, percent: $0.value) }.sorted { $0.date < $1.date }
        averagePeak = days == 1
            ? points.map(\.percent).max()
            : peaks.isEmpty ? nil : peaks.map(\.percent).reduce(0, +) / Double(peaks.count)

        // Within a segment usage only climbs; each rise counts toward the hour it ended in.
        var increase = Array(repeating: 0.0, count: 24)
        var hitSegments = Set<Int>()
        for (previous, point) in zip(points, points.dropFirst()) where previous.segment == point.segment {
            let delta = point.percent - previous.percent
            if delta > 0 { increase[calendar.component(.hour, from: point.date)] += delta }
        }
        for point in points where point.percent >= 99.5 { hitSegments.insert(point.segment) }
        hourly = increase.enumerated().map { AnalysisHour(hour: $0.offset, increase: $0.element) }
        limitHits = hitSegments.count
        let top = increase.max() ?? 0
        busiestHour = top > 0 ? increase.firstIndex(of: top) : nil
    }
}

private struct TokenPart: Identifiable {
    let name: String
    let count: Int
    let color: Color
    var id: String { name }
}
/// A quiet segmented control: a faint track, the chosen option on a raised
/// neutral pill. The system one fills the selection with the accent color,
/// which is too loud for two of them stacked above charts.
private struct AnalysisSegmentedControl<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    @Namespace private var pill
    @State private var hovered: Value?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                let isSelected = value == selection
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = value }
                } label: {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : (hovered == value ? .primary : .secondary))
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.3 : 0.12), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? value : (hovered == value ? nil : hovered) }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.06)))
        .fixedSize()
    }
}
#endif
