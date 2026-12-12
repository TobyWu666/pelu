import PeluCore
import PeluUI
import SwiftUI

struct PeluDashboardScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("pelu.liveActivityEnabled") private var liveActivityEnabled = false
    @State private var aggregate = AggregateSnapshot(macs: [])
    @State private var isRefreshing = false
    @State private var errorMessage: String?

    @State private var polling = DashboardPolling()

    private static let syncer = CloudKitSyncer(
        bundleVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    )

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                PeluAggregateDashboardView(aggregate: aggregate) {
                    await refresh(restart: true)
                }

                if let errorMessage {
                    errorBanner(errorMessage)
                        .padding()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .task {
                try? await Self.syncer.ensureSubscriptionRegistered()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                loadCachedAggregate()
                await refresh(restart: true)
            }
            .task(id: polling.nextPoll) {
                guard let deadline = polling.nextPoll else { return }
                do {
                    try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                } catch { return }
                guard scenePhase == .active, !Task.isCancelled else { return }
                await refresh(restart: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: .peluUsageDidUpdate)) { _ in
                // Our own fetch already returns the new aggregate below.
                guard !isRefreshing else { return }
                loadCachedAggregate()
                polling.didReceiveUpdate(aggregate)
            }
            .onChange(of: liveActivityEnabled) { _, enabled in
                if enabled {
                    Task { await refresh(restart: true) }
                } else {
                    LiveActivityManager.shared.end()
                }
            }
        }
    }

    // MARK: - Refresh

    private func loadCachedAggregate() {
        guard let store = AppGroupStore(),
              let cached = try? store.loadLatestAggregate() else { return }
        aggregate = cached
    }

    @MainActor
    private func refresh(restart: Bool) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            aggregate = try await UsageSurfaceUpdater.fetchFromCloud(
                updateLiveActivity: liveActivityEnabled
            )
            polling.didFetch(aggregate, restart: restart)
            errorMessage = nil
        } catch UsageSurfaceUpdater.UpdaterError.accountUnavailable(let status) {
            polling.didFail()
            errorMessage = CloudKitAccountChecker.displayMessage(for: status)
        } catch {
            polling.didFail()
            errorMessage = "暫時取不到資料，請確認 Mac 已開啟 Pelu。"
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
            Text(message).font(.footnote.weight(.medium)).foregroundStyle(.primary)
            Spacer()
            Button { errorMessage = nil } label: {
                Image(systemName: "xmark").font(.caption.weight(.bold))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

#Preview {
    PeluDashboardScreen()
}
