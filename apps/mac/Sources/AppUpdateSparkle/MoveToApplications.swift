import AppKit
import AppUpdate
import Darwin
import Foundation

/// The offer to move the app into an Applications folder (the person's own
/// when their account can't write to the Mac's) and open it from there
/// (docs/plans/app-self-update.md, "Carried To The Build" 4). It runs only
/// in the real app with its updater on, and only when the app runs from
/// outside an Applications folder: translocated, from the disk image, or
/// from a folder like Downloads.
@MainActor
enum MoveToApplications {
    static func offer(bundle: Bundle, location: AppLocation, log: AppUpdater.Log) {
        let alert = NSAlert()
        alert.messageText = MoveQuestion.title
        alert.informativeText = MoveQuestion.message
        alert.addButton(withTitle: MoveQuestion.moveButton)
        alert.addButton(withTitle: MoveQuestion.notNowButton)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            log("update.move-declined", "location=\(location.rawValue)")
            return
        }
        let source = bundle.bundleURL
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

    /// Copies the app into place (an older copy there goes to the Trash
    /// first), clears the download quarantine mark on the copy so macOS
    /// doesn't run it from a read-only translocated copy again, and, for a
    /// copy that ran from a folder like Downloads, puts the original in the
    /// Trash. A copy that ran from the disk image or a translocated folder is
    /// left where it is.
    private static func move(from source: URL, to destination: URL, trashSource: Bool) throws {
        let files = FileManager.default
        // A person's own Applications folder may not exist yet.
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if files.fileExists(atPath: destination.path) {
            try files.trashItem(at: destination, resultingItemURL: nil)
        }
        try files.copyItem(at: source, to: destination)
        clearQuarantine(under: destination)
        if trashSource {
            try? files.trashItem(at: source, resultingItemURL: nil)
        }
    }

    private static func clearQuarantine(under root: URL) {
        let name = "com.apple.quarantine"
        removexattr(root.path, name, XATTR_NOFOLLOW)
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in walk {
            removexattr(url.path, name, XATTR_NOFOLLOW)
        }
    }

    /// Opens the moved app once this one has quit, then quits.
    private static func relaunch(at destination: URL) {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"",
                            "sh", String(ProcessInfo.processInfo.processIdentifier), destination.path]
        try? waiter.run()
        NSApp.terminate(nil)
    }
}
