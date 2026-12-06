import Darwin
import Foundation

/// Puts a copy of the app at its new place without ever leaving that place
/// empty after a failure: the copy is made beside it first, and only a
/// finished copy takes over. An older copy goes to the Trash, and comes back
/// if the last step fails. A different app with the same name is never
/// replaced.
public enum AppReplacement {
    public struct DifferentAppThere: Error {}

    /// `trash` moves an item to the Trash and returns where it went.
    public static func place(
        copyOf source: URL, at destination: URL,
        trash: (URL) throws -> URL? = AppReplacement.moveToTrash
    ) throws {
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) {
            // Both must say who they are, and agree.
            guard let ours = identity(of: source), identity(of: destination)?.id == ours.id else { throw DifferentAppThere() }
        }
        let folder = destination.deletingLastPathComponent()
        // A person's own Applications folder may not exist yet.
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let incoming = folder.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString)", isDirectory: true)
        do {
            try files.copyItem(at: source, to: incoming)
            clearQuarantine(under: incoming)
            let older = files.fileExists(atPath: destination.path) ? try trash(destination) : nil
            do {
                try files.moveItem(at: incoming, to: destination)
            } catch {
                if let older { try? files.moveItem(at: older, to: destination) }
                throw error
            }
        } catch {
            try? files.removeItem(at: incoming)
            throw error
        }
    }

    /// The newest of these installed copies that is the same app as `source`
    /// and newer than it, or nil. An old download must never replace it.
    public static func newerInstalled(than source: URL, among installed: [URL]) -> URL? {
        guard let ours = identity(of: source) else { return nil }
        var best: (app: URL, build: String)?
        for app in installed {
            guard let theirs = identity(of: app), theirs.id == ours.id,
                  isNewer(theirs.build, than: best?.build ?? ours.build) else { continue }
            best = (app, theirs.build)
        }
        return best?.app
    }

    private static func isNewer(_ build: String, than other: String) -> Bool {
        build.compare(other, options: .numeric) == .orderedDescending
    }

    /// The bundle id and build number, read from the file each time (`Bundle`
    /// keeps what it read first).
    private static func identity(of app: URL) -> (id: String, build: String)? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, let build = info["CFBundleVersion"] as? String else { return nil }
        return (id, build)
    }

    public static func moveToTrash(_ item: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: item, resultingItemURL: &result)
        return result as URL?
    }

    /// Clears the download quarantine mark on the copy, so macOS doesn't run
    /// it from a read-only translocated copy again.
    private static func clearQuarantine(under root: URL) {
        let name = "com.apple.quarantine"
        removexattr(root.path, name, XATTR_NOFOLLOW)
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in walk {
            removexattr(url.path, name, XATTR_NOFOLLOW)
        }
    }
}
