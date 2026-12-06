import Foundation

/// Whether the app's updater may start, read from the packaged Info.plist
/// (docs/plans/app-self-update.md, Part 2).
///
/// The updater starts only in the real app, packaged as an `.app`, with an
/// `https://` feed address (`SUFeedURL`), a public update key
/// (`SUPublicEDKey`), automatic install switched off (`SUAllowsAutomaticUpdates`
/// and `SUAutomaticallyUpdate` both present and false) and Sparkle's system
/// profile off (`SUEnableSystemProfiling` absent or false). Anything else
/// leaves the updater off, so a build that got one of these wrong never
/// checks, downloads or installs anything.
public enum UpdatePolicy {
    public enum State: Equatable, Sendable {
        case on(feed: URL)
        case off(OffReason)
    }

    /// Why the updater stays off. The raw value goes in the run log.
    public enum OffReason: String, Equatable, Sendable {
        case testCopy = "test-copy"
        case notAnAppBundle = "not-an-app-bundle"
        case noFeed = "no-feed"
        case insecureFeed = "feed-not-https"
        case noPublicKey = "no-public-key"
        case automaticInstallAllowed = "automatic-install-allowed"
        case systemProfileOn = "system-profile-on"
    }

    public static func state(info: [String: Any], isTestCopy: Bool, isAppBundle: Bool) -> State {
        if isTestCopy { return .off(.testCopy) }
        if !isAppBundle { return .off(.notAnAppBundle) }
        guard let feedText = info["SUFeedURL"] as? String, !feedText.isEmpty else { return .off(.noFeed) }
        guard let feed = allowedFeed(feedText) else { return .off(.insecureFeed) }
        guard let key = info["SUPublicEDKey"] as? String, !key.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .off(.noPublicKey)
        }
        for name in ["SUAllowsAutomaticUpdates", "SUAutomaticallyUpdate"] {
            guard let value = info[name] as? Bool, value == false else { return .off(.automaticInstallAllowed) }
        }
        if let profiling = info["SUEnableSystemProfiling"] {
            guard let value = profiling as? Bool, value == false else { return .off(.systemProfileOn) }
        }
        return .on(feed: feed)
    }

    /// The feed address, if it is one the updater may use: `https://`, with a
    /// host, and no user name or password in it.
    public static func allowedFeed(_ text: String) -> URL? {
        guard let components = URLComponents(string: text),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url else { return nil }
        return url
    }
}
