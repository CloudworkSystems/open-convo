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
/// - Errors go through `UpdateNotice`: a refused update always says so, with
///   "Copy details"; anything else is quiet unless the person asked.
@MainActor
final class UpdateUserDriver: NSObject, SPUUserDriver {
    private let log: AppUpdater.Log
    private var userInitiated = false
    private let progress = UpdateProgressWindow()

    init(log: @escaping AppUpdater.Log) {
        self.log = log
        super.init()
    }

    func markUserInitiated() { userInitiated = true }

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Normally never called: the app asks its own question first.
        let alert = NSAlert()
        alert.messageText = UpdateQuestion.title
        alert.informativeText = UpdateQuestion.message
        alert.addButton(withTitle: UpdateQuestion.yesButton)
        alert.addButton(withTitle: UpdateQuestion.noButton)
        NSApp.activate(ignoringOtherApps: true)
        let yes = alert.runModal() == .alertFirstButtonReturn
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: yes, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        userInitiated = true
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let version = appcastItem.displayVersionString
        log("update.found", "version=\(version) stage=\(state.stage.rawValue)")
        let alert = NSAlert()
        if appcastItem.isInformationOnlyUpdate {
            alert.messageText = "True Convo \(version) is available."
            alert.informativeText = "This version can't be installed from here."
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            reply(.dismiss)
            return
        }
        if state.stage != .notDownloaded {
            alert.messageText = "True Convo \(version) is ready to install."
            alert.informativeText = "You have version \(currentVersion). True Convo will close and open again."
            alert.addButton(withTitle: "Install and Relaunch")
            alert.addButton(withTitle: "Later")
            NSApp.activate(ignoringOtherApps: true)
            reply(alert.runModal() == .alertFirstButtonReturn ? .install : .dismiss)
            return
        }
        alert.messageText = "True Convo \(version) is available."
        alert.informativeText = "You have version \(currentVersion). Update now? Your settings and Desk stay as they are."
        alert.addButton(withTitle: "Update Now")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: reply(.install)
        case .alertThirdButtonReturn: reply(.skip)
        default: reply(.dismiss)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let nsError = error as NSError
        show(UpdateNotice.classify(domain: nsError.domain, code: nsError.code, userInitiated: true), error: nsError)
        userInitiated = false
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let nsError = error as NSError
        progress.close()
        let notice = UpdateNotice.classify(domain: nsError.domain, code: nsError.code, userInitiated: userInitiated)
        log("update.error", "notice=\(notice) " + UpdateDetails.text(for: nsError).replacingOccurrences(of: "\n", with: " | "))
        show(notice, error: nsError)
        userInitiated = false
        acknowledgement()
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
        let alert = NSAlert()
        alert.messageText = "The update is ready."
        alert.informativeText = "Install it now? True Convo will close and open again."
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Install When I Quit")
        NSApp.activate(ignoringOtherApps: true)
        reply(alert.runModal() == .alertFirstButtonReturn ? .install : .dismiss)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        progress.close()
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        progress.close()
        userInitiated = false
    }

    func showUpdateInFocus() {
        progress.bringToFront()
    }

    private func show(_ notice: UpdateNotice, error: NSError) {
        guard let title = notice.title else { return }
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
