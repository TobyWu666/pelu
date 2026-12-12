import AppKit
import Combine
import Foundation
import Sparkle

/// SwiftUI-friendly wrapper around `SPUStandardUpdaterController`.
///
/// PeluMac is **not sandboxed** (we read `~/.claude/` and `~/.codex/`),
/// so Sparkle's plain in-place update flow works without the XPC installer
/// helper. Distribution is Developer ID + Notarize + Staple (see plan §八);
/// Sparkle verifies each downloaded zip with the embedded Ed25519 public key
/// (`SUPublicEDKey`) and that the new app is signed by the same Team ID.
@MainActor
final class PeluUpdater: ObservableObject {
    let controller: SPUStandardUpdaterController

    @Published private(set) var canCheckForUpdates: Bool = true
    /// Version Sparkle downloaded in the background and will install on quit.
    @Published private(set) var readyUpdateVersion: String?

    private let updaterDelegate: UpdaterDelegate
    private var installReadyUpdate: (() -> Void)?
    private var cancellables = Set<AnyCancellable>()

    init() {
        // Sparkle keeps the delegate weakly, so we own it.
        let delegate = UpdaterDelegate()
        updaterDelegate = delegate

        // startingUpdater: true — Sparkle reads SUFeedURL / SUPublicEDKey
        // from Info.plist on init. Automatic checks default to OFF in
        // Info.plist (SUEnableAutomaticChecks=NO); user opts in from Settings.
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: delegate,
            userDriverDelegate: nil
        )

        controller.updater
            .publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$canCheckForUpdates)

        delegate.onUpdateReady = { [weak self] version, install in
            self?.updateDidBecomeReady(version: version, install: install)
        }
    }

    /// Bound to the "自動檢查更新" toggle in Settings.
    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    /// Installs the downloaded update and relaunches Pelu.
    func installAndRelaunch() {
        installReadyUpdate?()
    }

    // MARK: - Install on quit

    /// With automatic downloads on, Sparkle only installs when the app quits.
    /// Pelu is a login-item menu bar app that almost never quits, so the
    /// update would wait indefinitely — ask the user to relaunch instead.
    private func updateDidBecomeReady(version: String, install: @escaping () -> Void) {
        readyUpdateVersion = version
        installReadyUpdate = install
        presentRelaunchAlert(version: version)
    }

    private func presentRelaunchAlert(version: String) {
        let alert = NSAlert()
        alert.messageText = "Pelu \(version) 已準備好"
        alert.informativeText = """
        新版本已下載並驗證完成，重新啟動 Pelu 就會換上新版，只需要幾秒。

        選擇「稍後」的話，可以之後在「設定 → 一般」重新啟動，或在下次結束 Pelu 時自動安裝。
        """
        alert.addButton(withTitle: "立即重新啟動")
        alert.addButton(withTitle: "稍後")

        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            installAndRelaunch()
        }
    }
}

private final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    var onUpdateReady: ((String, @escaping () -> Void) -> Void)?

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        guard let onUpdateReady else { return false }
        // Returning true takes over the prompt; Sparkle still installs on quit.
        onUpdateReady(item.displayVersionString, immediateInstallHandler)
        return true
    }
}
