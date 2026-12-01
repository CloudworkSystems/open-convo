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

    /// Where the offer moves the app: the Mac's Applications folder, under
    /// the bundle's own name.
    public static func destination(bundleName: String) -> URL {
        URL(fileURLWithPath: "/Applications", isDirectory: true).appendingPathComponent(bundleName, isDirectory: true)
    }
}
