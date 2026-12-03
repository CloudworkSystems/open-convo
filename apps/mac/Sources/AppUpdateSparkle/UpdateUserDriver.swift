import AppKit
import AppUpdate
import Foundation
import Sparkle

/// Sparkle's dialogs, in plain words (docs/plans/app-self-update.md).
///
/// - A new version: "Update Now", "Later" or "Skip This Version". Nothing is
///   downloaded or installed until the person chooses Update Now.
/// - The download shows a small progress window with Cancel.
/// - Ready: "Install and Relaunch" or "Install When I Quit".
/// - No dialog appears while something is being dictated (`QuietMoment`), and
///   the app never closes for an update before the unsaved-work question.
/// - When Sparkle ends the update while a question is open, the question
///   closes and its answer no longer counts.
/// - Errors go through `UpdateNotice`: a refused update always says so, with
///   "Copy details"; anything else is quiet unless the person asked.
@MainActor
final class UpdateUserDriver: NSObject, SPUUserDriver {
    private let log: AppUpdater.Log
    private let moment: QuietMoment
    private let confirmQuit: AppUpdater.ConfirmQuit
    private var userInitiated = false
    private var openQuestion: NSAlert?
    private let progress = UpdateProgressWindow()

    init(log: @escaping AppUpdater.Log, isBusy: @escaping @MainActor () -> Bool, confirmQuit: @escaping AppUpdater.ConfirmQuit) {
        self.log = log
        self.moment = QuietMoment(isBusy: isBusy)
        self.confirmQuit = confirmQuit
        super.init()
    }

    func markUserInitiated() { userInitiated = true }

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Normally never called: the app asks its own question first.
        moment.run {
            let alert = NSAlert()
            alert.messageText = UpdateQuestion.title
            alert.informativeText = UpdateQuestion.message
            alert.addButton(withTitle: UpdateQuestion.yesButton)
            alert.addButton(withTitle: UpdateQuestion.noButton)
            NSApp.activate(ignoringOtherApps: true)
            let yes = alert.runModal() == .alertFirstButtonReturn
            reply(SUUpdatePermissionResponse(automaticUpdateChecks: yes, sendSystemProfile: false))
        }
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        userInitiated = true
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let version = appcastItem.displayVersionString
        let informationOnly = appcastItem.isInformationOnlyUpdate
        let stage = state.stage
        let asked = userInitiated
        let reply = moment.untilDropped(reply)
        log("update.found", "version=\(version) stage=\(stage.rawValue)")
        moment.run { [self] in
            let alert = NSAlert()
            if informationOnly {
                alert.messageText = "True Convo \(version) is available."
                alert.informativeText = "This version can't be installed from here."
                alert.addButton(withTitle: "OK")
                NSApp.activate(ignoringOtherApps: true)
                ask(alert)
                reply(.dismiss)
                return
            }
            if stage != .notDownloaded {
                alert.messageText = "True Convo \(version) is ready to install."
                alert.informativeText = "You have version \(currentVersion). True Convo will close and open again."
                alert.addButton(withTitle: "Install and Relaunch")
                alert.addButton(withTitle: "Later")
                if !asked { Self.clearReturnKey(alert) }
                NSApp.activate(ignoringOtherApps: true)
                installIfChosen(ask(alert) == .alertFirstButtonReturn, reply)
                return
            }
            alert.messageText = "True Convo \(version) is available."
            alert.informativeText = "You have version \(currentVersion). Update now? Your settings and Desk stay as they are."
            alert.addButton(withTitle: "Update Now")
            alert.addButton(withTitle: "Later")
            alert.addButton(withTitle: "Skip This Version")
            if !asked { Self.clearReturnKey(alert) }
            NSApp.activate(ignoringOtherApps: true)
            switch ask(alert) {
            case .alertFirstButtonReturn: reply(.install)
            case .alertThirdButtonReturn: reply(.skip)
            default: reply(.dismiss)
            }
        }
    }

    @discardableResult
    private func ask(_ alert: NSAlert) -> NSApplication.ModalResponse {
        openQuestion = alert
        defer { openQuestion = nil }
        return alert.runModal()
    }

    /// The update has ended: nothing waiting appears, no late answer reaches
    /// Sparkle, and an open question closes. The app's own unsaved-work
    /// question stays until it is answered; that answer then does nothing.
    private func endQuestions() {
        moment.dropWaiting()
        if let openQuestion, NSApp.modalWindow === openQuestion.window { NSApp.abortModal() }
    }

    /// For a dialog that can appear while the person types in another app: a
    /// Return meant for that app must not say yes.
    private static func clearReturnKey(_ alert: NSAlert) {
        alert.buttons.first?.keyEquivalent = ""
    }

    /// Installing closes the app through Sparkle's own quit, which asks
    /// nothing. So the app's Quit question about unsaved work comes first;
    /// "keep" leaves the update for later.
    private func installIfChosen(_ chosen: Bool, _ reply: @escaping @MainActor (SPUUserUpdateChoice) -> Void) {
        guard chosen else { return reply(.dismiss) }
        moment.askToClose(confirmQuit) { [log] mayQuit in
            if !mayQuit { log("update.install-kept", "reason=unsaved-work") }
            reply(mayQuit ? .install : .dismiss)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let nsError = error as NSError
        endQuestions()
        show(UpdateNotice.classify(nsError, userInitiated: true), error: nsError, then: acknowledgement)
        userInitiated = false
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let nsError = error as NSError
        endQuestions()
        progress.close()
        let notice = UpdateNotice.classify(nsError, userInitiated: userInitiated)
        log("update.error", "notice=\(notice) " + UpdateDetails.text(for: nsError).replacingOccurrences(of: "\n", with: " | "))
        show(notice, error: nsError, then: acknowledgement)
        userInitiated = false
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        progress.show(title: "Downloading the update…", cancel: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        progress.expect(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        progress.received(length)
    }

    func showDownloadDidStartExtractingUpdate() {
        progress.show(title: "Checking the update…", cancel: nil)
    }

    func showExtractionReceivedProgress(_ value: Double) {
        progress.fraction(value)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        progress.close()
        let reply = moment.untilDropped(reply)
        moment.run { [self] in
            let alert = NSAlert()
            alert.messageText = "The update is ready."
            alert.informativeText = "Install it now? True Convo will close and open again."
            alert.addButton(withTitle: "Install and Relaunch")
            alert.addButton(withTitle: "Install When I Quit")
            Self.clearReturnKey(alert)
            NSApp.activate(ignoringOtherApps: true)
            installIfChosen(ask(alert) == .alertFirstButtonReturn, reply)
        }
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        progress.close()
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        endQuestions()
        progress.close()
        userInitiated = false
    }

    func showUpdateInFocus() {
        progress.bringToFront()
    }

    private func show(_ notice: UpdateNotice, error: NSError, then done: @escaping () -> Void) {
        guard let title = notice.title else { return done() }
        moment.run {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = notice.message ?? ""
            alert.addButton(withTitle: "OK")
            if notice.offersDetails { alert.addButton(withTitle: "Copy details") }
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertSecondButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(UpdateDetails.text(for: error), forType: .string)
            }
            done()
        }
    }
}

/// A small window with a progress bar and an optional Cancel button.
@MainActor
final class UpdateProgressWindow: NSObject {
    private var panel: NSPanel?
    private var label: NSTextField?
    private var bar: NSProgressIndicator?
    private var button: NSButton?
    private var cancelAction: (() -> Void)?
    private var expected: UInt64 = 0
    private var got: UInt64 = 0

    func show(title: String, cancel: (() -> Void)?) {
        if panel == nil { build() }
        label?.stringValue = title
        cancelAction = cancel
        button?.isHidden = cancel == nil
        expected = 0
        got = 0
        bar?.isIndeterminate = true
        bar?.startAnimation(nil)
        // Already showing: a new step never takes the focus again.
        guard panel?.isVisible != true else { return }
        panel?.center()
        bringToFront()
    }

    func expect(_ length: UInt64) {
        expected = length
        got = 0
        bar?.isIndeterminate = expected == 0
        bar?.doubleValue = 0
    }

    func received(_ length: UInt64) {
        got += length
        guard expected > 0 else { return }
        bar?.isIndeterminate = false
        bar?.doubleValue = min(1, Double(got) / Double(expected))
    }

    func fraction(_ value: Double) {
        bar?.isIndeterminate = false
        bar?.doubleValue = min(1, max(0, value))
    }

    func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        cancelAction = nil
    }

    @objc private func cancelPressed() {
        let action = cancelAction
        close()
        action?()
    }

    private func build() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 110),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "True Convo Update"
        panel.isReleasedWhenClosed = false
        let label = NSTextField(labelWithString: "")
        label.frame = NSRect(x: 20, y: 70, width: 320, height: 20)
        let bar = NSProgressIndicator(frame: NSRect(x: 20, y: 45, width: 320, height: 20))
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 1
        let button = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        button.frame = NSRect(x: 250, y: 8, width: 90, height: 30)
        panel.contentView?.addSubview(label)
        panel.contentView?.addSubview(bar)
        panel.contentView?.addSubview(button)
        self.panel = panel
        self.label = label
        self.bar = bar
        self.button = button
    }
}
