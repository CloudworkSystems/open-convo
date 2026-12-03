import Darwin
import Foundation

/// Puts a copy of the app at its new place without ever leaving that place
/// empty after a failure: the copy is made beside it first, and only a
/// finished copy takes over. An older copy goes to the Trash, and comes back
/// if the last step fails.
public enum AppReplacement {
    /// `trash` moves an item to the Trash and returns where it went.
    public static func place(
        copyOf source: URL, at destination: URL,
        trash: (URL) throws -> URL? = AppReplacement.moveToTrash
    ) throws {
        let files = FileManager.default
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
