import Foundation

/// What the app shows when an update check or install ends without an
/// update (docs/plans/app-self-update.md, "When It Goes Wrong").
///
/// - A refused update (its seal or signer doesn't match, or the download is
///   damaged) always gets the plain refusal, with "Copy details".
/// - No connection is always quiet. Any other failed check (a bad website
///   certificate, a missing page) is quiet unless the person chose Check for
///   Updates themselves; then a short plain note says so.
/// - A failed final install step shows nothing (the next check offers the
///   update again).
public enum UpdateNotice: Equatable, Sendable {
    case none
    case refused
    case upToDate
    case couldNotCheck

    /// Sparkle's error domain (`SUSparkleErrorDomain`).
    public static let sparkleDomain = "SUSparkleErrorDomain"

    /// Classifies an error and every error under it (Sparkle wraps a failed
    /// signature check in an installation error, and a lost connection in a
    /// download or appcast error). A refusal anywhere in the chain wins; a
    /// lost connection anywhere in the chain is always quiet, even when the
    /// person asked (finish-line check 7: offline, the app shows nothing).
    public static func classify(_ error: NSError, userInitiated: Bool) -> UpdateNotice {
        let chain = errorChain(error)
        if chain.contains(where: { refusalCodes.contains($0.code) && $0.domain == sparkleDomain }) { return .refused }
        if chain.contains(where: { isLostConnection(domain: $0.domain, code: $0.code) }) {
            return .none
        }
        return classify(domain: error.domain, code: error.code, userInitiated: userInitiated)
    }

    /// Unarchiving, signature and validation errors, a bundle that is not a
    /// valid update, and too little signing to trust it.
    static let refusalCodes: Set<Int> = [3000, 3001, 3002, 4009, 2]

    /// The network errors that mean no connection. The rest of that domain (a
    /// bad certificate, a malformed answer) is a problem to report, and so is
    /// Sparkle's own download error (2001) with none of these under it, which
    /// is how it reports a page that is missing.
    static let lostConnectionCodes: Set<Int> = [
        NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
        NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
        NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive, NSURLErrorDataNotAllowed,
    ]

    static func isLostConnection(domain: String, code: Int) -> Bool {
        domain == NSURLErrorDomain && lostConnectionCodes.contains(code)
    }

    static func errorChain(_ error: NSError) -> [NSError] {
        var chain: [NSError] = []
        var current: NSError? = error
        while let item = current, chain.count < 8 {
            chain.append(item)
            current = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return chain
    }

    public static func classify(domain: String, code: Int, userInitiated: Bool) -> UpdateNotice {
        if domain == sparkleDomain {
            if refusalCodes.contains(code) { return .refused }
            switch code {
            case 1001:
                return userInitiated ? .upToDate : .none
            // The install steps: no notice, the old app stays (plan: install
            // fails at the last step).
            case 4000...4012:
                return .none
            default:
                return userInitiated ? .couldNotCheck : .none
            }
        }
        if isLostConnection(domain: domain, code: code) { return .none }
        return userInitiated ? .couldNotCheck : .none
    }

    public var title: String? {
        switch self {
        case .none: return nil
        case .refused: return "This update couldn't be checked, so it wasn't installed."
        case .upToDate: return "True Convo is up to date."
        case .couldNotCheck: return "True Convo couldn't check for updates right now."
        }
    }

    public var message: String? {
        switch self {
        case .none: return nil
        case .refused: return "True Convo keeps running the version you have."
        case .upToDate: return "You have the newest version."
        case .couldNotCheck: return "It will try again later."
        }
    }

    /// Only the refusal offers "Copy details".
    public var offersDetails: Bool { self == .refused }
}

/// The text "Copy details" puts on the clipboard: the error's domain and
/// code and its scrubbed description, for each error in its chain. It never
/// holds a file path, key material or a seal: paths and long encoded tokens
/// are replaced before anything is copied or logged.
public enum UpdateDetails {
    public static func text(for error: NSError) -> String {
        var lines: [String] = []
        var current: NSError? = error
        var depth = 0
        while let item = current, depth < 4 {
            lines.append("\(depth == 0 ? "Error" : "Caused by"): \(item.domain) \(item.code)")
            lines.append(scrub(item.localizedDescription))
            current = item.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return lines.joined(separator: "\n")
    }

    private static let rules: [(NSRegularExpression, String)] = [
        // file:// addresses and anything that looks like a path.
        (try! NSRegularExpression(pattern: #"file://\S+"#), "<path>"),
        (try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9:])~?/[^\s"'”“,;)]*"#), "<path>"),
        // Long encoded runs: keys, signatures, seals, hashes.
        (try! NSRegularExpression(pattern: #"[A-Za-z0-9+/=_-]{24,}"#), "<removed>"),
    ]

    public static func scrub(_ text: String) -> String {
        var result = text
        for (pattern, replacement) in rules {
            result = pattern.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: replacement)
        }
        return result
    }
}
