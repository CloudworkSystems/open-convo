import Foundation

/// Where the running app is, for the offer to move it to Applications
/// (docs/plans/app-self-update.md, "Carried To The Build" 4).
///
/// A Mac won't let an app replace itself while it runs from a read-only
/// translocated copy, a disk image or a folder like Downloads, so the
/// updater starts only when the app runs from an Applications folder: the
/// Mac's `/Applications` or the person's own `~/Applications` (where
/// `package_app.sh --install` puts it).
public enum AppLocation: String, Equatable, Sendable {
    case applications
    case translocated
    case diskImage = "disk-image"
    case elsewhere

    public static func classify(bundlePath: String, home: String) -> AppLocation {
        let path = (bundlePath as NSString).standardizingPath
        if path.contains("/AppTranslocation/") { return .translocated }
        if path.hasPrefix("/Volumes/") { return .diskImage }
        let homeApplications = ((home as NSString).standardizingPath as NSString).appendingPathComponent("Applications")
        for folder in ["/Applications", homeApplications] where path.hasPrefix(folder + "/") {
            return .applications
        }
        return .elsewhere
    }

    /// Where a copy of the app may already be installed: the Mac's Applications
    /// folder and the person's own.
    public static func installedPlaces(bundleName: String, home: String) -> [URL] {
        [true, false].map { destination(bundleName: bundleName, home: home, canWriteToSystemFolder: $0) }
    }

    /// Where the offer moves the app, under the bundle's own name: the Mac's
    /// Applications folder, or the person's own `~/Applications` when their
    /// account can't write to the Mac's (a standard, non-admin account).
    public static func destination(bundleName: String, home: String, canWriteToSystemFolder: Bool) -> URL {
        let folder = canWriteToSystemFolder
            ? URL(fileURLWithPath: "/Applications", isDirectory: true)
            : URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Applications", isDirectory: true)
        return folder.appendingPathComponent(bundleName, isDirectory: true)
    }
}
