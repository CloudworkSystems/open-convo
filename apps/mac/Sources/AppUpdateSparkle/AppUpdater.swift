import AppKit
import AppUpdate
import Foundation
import Sparkle
import TrueConvoIdentity

/// The real app's updater (docs/plans/app-self-update.md, Part 2).
///
/// `start` returns nil, adds no menu item and never touches Sparkle unless
/// `UpdatePolicy` allows it: never in True Convo Test, never without an
/// `https://` feed and a public update key, never with automatic install
/// allowed. Otherwise it adds "Check for Updates…" to the menu, offers to
/// move the app to Applications when it runs from anywhere else, asks once
/// whether to check automatically, and only then starts Sparkle.
@MainActor
public final class AppUpdater: NSObject, SPUUpdaterDelegate {
    public typealias Log = (_ event: String, _ detail: String) -> Void
    /// Asks whether the app may close, the way its Quit does, and answers.
    public typealias ConfirmQuit = @MainActor (_ answer: @escaping @MainActor (Bool) -> Void) -> Void

    private let bundle: Bundle
    private let log: Log
    private let driver: UpdateUserDriver
    private let moment: QuietMoment
    private let confirmQuit: ConfirmQuit
    private var updater: SPUUpdater?
    private var toggleItem: NSMenuItem?

    /// Starts the updater if the policy allows it, and puts "Check for
    /// Updates…" in `menu` at `index` (or at the end). No dialog appears while
    /// `isBusy`, and `confirmQuit` is asked before the app closes to update
    /// or move itself.
    public static func start(identity: AppIdentity, menu: NSMenu?, at index: Int?, log: @escaping Log,
                             isBusy: @escaping @MainActor () -> Bool, confirmQuit: @escaping ConfirmQuit) -> AppUpdater? {
        let bundle = Bundle.main
        let state = UpdatePolicy.state(
            info: bundle.infoDictionary ?? [:],
            isTestCopy: identity.isTest,
            isAppBundle: bundle.bundleURL.pathExtension == "app"
        )
        guard case .on = state else {
            if case .off(let reason) = state { log("update.off", "reason=\(reason.rawValue)") }
            return nil
        }
        let updater = AppUpdater(bundle: bundle, log: log, isBusy: isBusy, confirmQuit: confirmQuit)
        if let menu {
            let at = min(max(index ?? menu.numberOfItems, 0), menu.numberOfItems)
            let item = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
            item.target = updater
            menu.insertItem(item, at: at)
            let toggle = NSMenuItem(title: UpdateQuestion.menuToggle, action: #selector(toggleAutomaticChecks), keyEquivalent: "")
            toggle.target = updater
            menu.insertItem(toggle, at: at + 1)
            updater.toggleItem = toggle
            updater.refreshToggle()
        }
        updater.moment.run { updater.begin(userInitiated: false) }
        return updater
    }

    private init(bundle: Bundle, log: @escaping Log, isBusy: @escaping @MainActor () -> Bool, confirmQuit: @escaping ConfirmQuit) {
        self.bundle = bundle
        self.log = log
        self.driver = UpdateUserDriver(log: log, isBusy: isBusy, confirmQuit: confirmQuit)
        self.moment = QuietMoment(isBusy: isBusy)
        self.confirmQuit = confirmQuit
        super.init()
    }

    private var location: AppLocation {
        AppLocation.classify(bundlePath: bundle.bundleURL.path, home: NSHomeDirectory())
    }

    /// Moves the app first if it must, asks the first-run question once,
    /// then starts Sparkle. With `userInitiated`, also checks now.
    private func begin(userInitiated: Bool) {
        let where_ = location
        guard where_ == .applications else {
            log("update.not-in-applications", "location=\(where_.rawValue)")
            MoveToApplications.offer(bundle: bundle, location: where_, log: log) { [moment, confirmQuit] answer in
                moment.askToClose(confirmQuit, answer: answer)
            }
            return
        }
        let defaults = UserDefaults.standard
        if UpdateQuestion.needsAsking(storedChoice: defaults.object(forKey: UpdateQuestion.automaticChecksKey)) {
            let yes = askFirstRunQuestion()
            defaults.set(yes, forKey: UpdateQuestion.automaticChecksKey)
            log("update.first-run-choice", "automatic-checks=\(yes)")
            refreshToggle()
        }
        if updater == nil {
            let made = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: self)
            do {
                try made.start()
                updater = made
                log("update.started", "automatic-checks=\(made.automaticallyChecksForUpdates)")
            } catch {
                log("update.start-failed", UpdateDetails.text(for: error as NSError).replacingOccurrences(of: "\n", with: " | "))
                return
            }
        }
        if userInitiated { updater?.checkForUpdates() }
    }

    private func askFirstRunQuestion() -> Bool {
        let alert = NSAlert()
        alert.messageText = UpdateQuestion.title
        alert.informativeText = UpdateQuestion.message
        alert.addButton(withTitle: UpdateQuestion.yesButton)
        alert.addButton(withTitle: UpdateQuestion.noButton)
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Turns automatic checks on or off, any time after the first run (plan:
    /// "The user can turn checking off"). Stored where Sparkle reads it.
    @objc private func toggleAutomaticChecks() {
        let on = !(UserDefaults.standard.object(forKey: UpdateQuestion.automaticChecksKey) as? Bool ?? false)
        if let updater {
            updater.automaticallyChecksForUpdates = on
        } else {
            UserDefaults.standard.set(on, forKey: UpdateQuestion.automaticChecksKey)
        }
        log("update.automatic-checks", "on=\(on)")
        refreshToggle()
    }

    private func refreshToggle() {
        let on = UserDefaults.standard.object(forKey: UpdateQuestion.automaticChecksKey) as? Bool ?? false
        toggleItem?.state = on ? .on : .off
    }

    @objc private func checkForUpdates() {
        driver.markUserInitiated()
        moment.run { [self] in begin(userInitiated: true) }
    }

    // MARK: SPUUpdaterDelegate

    /// The app asks its own first-run question; Sparkle never asks.
    nonisolated public func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }

    /// Release notes are never fetched: the update dialog names the version only.
    nonisolated public func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate updateItem: SUAppcastItem) -> Bool { false }

    nonisolated public func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let text = UpdateDetails.text(for: error as NSError).replacingOccurrences(of: "\n", with: " | ")
        // Sparkle calls its delegate on the main thread.
        MainActor.assumeIsolated { log("update.aborted", text) }
    }
}
