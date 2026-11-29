import AppKit
import Sparkle

/// Auto-updates through Sparkle, with Tally's own Liquid Glass window in
/// place of Sparkle's standard one. Checks daily; by default updates download
/// in the background and install when Tally quits, and the menu offers to
/// restart into them sooner.
@MainActor
@Observable
final class Updates: NSObject {
    enum Phase: Equatable {
        case idle
        case checking
        /// Found; waiting for you to install, skip, or put it off.
        case available
        case downloading(received: UInt64, expected: UInt64?)
        case extracting(Double)
        case readyToInstall
        case installing
        case upToDate
        case failed(String)
    }

    struct Release: Equatable {
        let version: String
        let notes: String
        let date: Date?
        let critical: Bool
        /// Already downloaded, so installing is just a relaunch.
        let downloaded: Bool
    }

    private(set) var phase: Phase = .idle
    private(set) var release: Release?
    /// Downloaded in the background; installs when Tally quits, or now.
    private(set) var readyOnQuit: String?

    @ObservationIgnored private var updater: SPUUpdater?
    @ObservationIgnored private var choiceReply: ((SPUUserUpdateChoice) -> Void)?
    @ObservationIgnored private var cancel: (() -> Void)?
    @ObservationIgnored private var acknowledge: (() -> Void)?
    @ObservationIgnored private var installNow: (() -> Void)?
    @ObservationIgnored private lazy var window = UpdateWindow(updates: self)

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    /// An update is waiting for you, for the menu's banner.
    var hasPendingUpdate: Bool {
        readyOnQuit != nil || (phase == .available && release != nil)
    }

    func start() {
        // Only a real app bundle can update itself.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do {
            try updater.start()
            self.updater = updater
        } catch {
            NSLog("Tally: updater didn't start: \(error.localizedDescription)")
        }
    }

    var canCheck: Bool { updater?.canCheckForUpdates ?? false }
    var lastChecked: Date? { updater?.lastUpdateCheckDate }

    var automaticallyChecks: Bool {
        get { access(keyPath: \.phase); return updater?.automaticallyChecksForUpdates ?? false }
        set { updater?.automaticallyChecksForUpdates = newValue; phase = phase }
    }

    var automaticallyDownloads: Bool {
        get { access(keyPath: \.phase); return updater?.automaticallyDownloadsUpdates ?? false }
        set { updater?.automaticallyDownloadsUpdates = newValue; phase = phase }
    }

    // MARK: Actions from the UI

    func checkNow() {
        if hasPendingUpdate { showWindow(); return }
        updater?.checkForUpdates()
    }

    func checkInBackground() { updater?.checkForUpdatesInBackground() }

    func showWindow() { window.show() }

    func install() {
        if let installNow {
            self.installNow = nil
            phase = .installing
            showWindow()
            installNow()
        } else {
            reply(.install)
        }
    }

    func later() {
        switch phase {
        case .checking, .downloading, .extracting:
            cancel?()
            cancel = nil
            phase = .idle
            window.close()
        case .upToDate, .failed:
            acknowledge?()
            acknowledge = nil
            phase = .idle
            window.close()
        default:
            // Keep the release so the menu can still offer it.
            reply(.dismiss, keepRelease: true)
            window.close()
        }
    }

    func skip() {
        reply(.skip)
        release = nil
        window.close()
    }

    func windowClosed() {
        if case .available = phase, choiceReply != nil { reply(.dismiss, keepRelease: true) }
        if case .upToDate = phase { later() }
        if case .failed = phase { later() }
    }

    private func reply(_ choice: SPUUserUpdateChoice, keepRelease: Bool = false) {
        let reply = choiceReply
        choiceReply = nil
        if choice == .dismiss, keepRelease {
            phase = .available
        } else if choice != .install {
            phase = .idle
        }
        reply?(choice)
    }
}

// MARK: - Sparkle's user driver

extension Updates: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Info.plist turns checks on; this only runs if that's ever removed.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        cancel = cancellation
        phase = .checking
        showWindow()
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        choiceReply = reply
        release = Release(version: appcastItem.displayVersionString,
                          notes: appcastItem.itemDescription ?? "",
                          date: appcastItem.date,
                          critical: appcastItem.isCriticalUpdate,
                          downloaded: state.stage != .notDownloaded)
        phase = .available
        // A scheduled check waits in the menu instead of popping up a window.
        if state.userInitiated || appcastItem.isCriticalUpdate {
            showWindow()
        } else {
            Notifier.shared.updateAvailable(version: appcastItem.displayVersionString)
        }
        autoPressForTesting { $0.install() }
    }

    /// Testing aid: `defaults write com.mert.tally updateAutoInstall -bool YES`
    /// presses Update and Restart after a pause, for end-to-end tests.
    private func autoPressForTesting(_ action: @escaping (Updates) -> Void) {
        guard UserDefaults.standard.bool(forKey: "updateAutoInstall") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self.map(action) }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledge = acknowledgement
        phase = .upToDate
        showWindow()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledge = acknowledgement
        phase = .failed(error.localizedDescription)
        showWindow()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        cancel = cancellation
        phase = .downloading(received: 0, expected: nil)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        phase = .downloading(received: 0, expected: expectedContentLength > 0 ? expectedContentLength : nil)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        if case .downloading(let received, let expected) = phase {
            phase = .downloading(received: received + length, expected: expected)
        }
    }

    func showDownloadDidStartExtractingUpdate() {
        cancel = nil
        phase = .extracting(0)
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        phase = .extracting(progress)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        choiceReply = reply
        phase = .readyToInstall
        autoPressForTesting { $0.install() }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        phase = .installing
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdateInFocus() { showWindow() }

    func dismissUpdateInstallation() {
        cancel = nil
        choiceReply = nil
        if case .available = phase, release != nil { return }
        phase = .idle
        window.close()
    }
}

// MARK: - Delegate

extension Updates: SPUUpdaterDelegate {
    /// Testing aid: `defaults write com.mert.tally updateFeedURL <url>`.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        UserDefaults.standard.string(forKey: "updateFeedURL")
    }

    /// A background download is ready; it installs when Tally quits, or now
    /// from the menu.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        installNow = immediateInstallationBlock
        readyOnQuit = item.displayVersionString
        release = Release(version: item.displayVersionString, notes: item.itemDescription ?? "",
                          date: item.date, critical: item.isCriticalUpdate, downloaded: true)
        Notifier.shared.updateAvailable(version: item.displayVersionString)
        return true
    }
}
