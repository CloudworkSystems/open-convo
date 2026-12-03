import AppKit
import AppUpdate
import Foundation

/// The offer to move the app into an Applications folder (the person's own
/// when their account can't write to the Mac's) and open it from there
/// (docs/plans/app-self-update.md, "Carried To The Build" 4). It runs only
/// in the real app with its updater on, and only when the app runs from
/// outside an Applications folder: translocated, from the disk image, or
/// from a folder like Downloads.
@MainActor
enum MoveToApplications {
    static func offer(bundle: Bundle, location: AppLocation, log: @escaping AppUpdater.Log, confirmQuit: AppUpdater.ConfirmQuit) {
        let source = bundle.bundleURL
        let newer = AppReplacement.newerInstalled(
            than: source, among: AppLocation.installedPlaces(bundleName: source.lastPathComponent, home: NSHomeDirectory()))
        let alert = NSAlert()
        alert.messageText = newer == nil ? MoveQuestion.title : MoveQuestion.newerTitle
        alert.informativeText = newer == nil ? MoveQuestion.message : MoveQuestion.newerMessage
        alert.addButton(withTitle: newer == nil ? MoveQuestion.moveButton : MoveQuestion.newerButton)
        alert.addButton(withTitle: MoveQuestion.notNowButton)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            log("update.move-declined", "location=\(location.rawValue)")
            return
        }
        // Moving closes the app, so the unsaved-work question comes first.
        confirmQuit { mayQuit in
            guard mayQuit else { return log("update.move-kept", "reason=unsaved-work") }
            moveOrOpen(newer, source: source, location: location, log: log)
        }
    }

    private static func moveOrOpen(_ newer: URL?, source: URL, location: AppLocation, log: AppUpdater.Log) {
        if let newer {
            log("update.newer-installed", "location=\(location.rawValue)")
            relaunch(at: newer)
            return
        }
        let destination = AppLocation.destination(
            bundleName: source.lastPathComponent, home: NSHomeDirectory(),
            canWriteToSystemFolder: FileManager.default.isWritableFile(atPath: "/Applications"))
        do {
            try move(from: source, to: destination, trashSource: location == .elsewhere)
        } catch {
            log("update.move-failed", "location=\(location.rawValue) " + UpdateDetails.text(for: error as NSError).replacingOccurrences(of: "\n", with: " | "))
            let failed = NSAlert()
            failed.messageText = MoveQuestion.failedTitle
            failed.informativeText = MoveQuestion.failedMessage
            failed.addButton(withTitle: "OK")
            failed.runModal()
            return
        }
        log("update.moved", "from=\(location.rawValue)")
        relaunch(at: destination)
    }

    /// Puts the app in place (`AppReplacement`) and, for a copy that ran from
    /// a folder like Downloads, puts the original in the Trash. A copy that
    /// ran from the disk image or a translocated folder is left where it is.
    private static func move(from source: URL, to destination: URL, trashSource: Bool) throws {
        try AppReplacement.place(copyOf: source, at: destination)
        if trashSource {
            _ = try? AppReplacement.moveToTrash(source)
        }
    }

    /// Opens the app in its Applications folder once this one has quit, then quits.
    private static func relaunch(at destination: URL) {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"",
                            "sh", String(ProcessInfo.processInfo.processIdentifier), destination.path]
        try? waiter.run()
        NSApp.terminate(nil)
    }
}
