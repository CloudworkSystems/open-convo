import Darwin
import Foundation

// Fenced agent launch rules & canonical macOS Seatbelt SBPL compiler/verifier
// (docs/plans/engine-join-fence.md, PR 2b; docs/seatbelt-sbpl-v3.json).
//
// Compiles structured canonical profile inputs directly into byte-identical
// Seatbelt SBPL (never accepting an opaque SBPL string over the wire), parses
// and round-trip verifies SBPL inside `ParticipantSupervisor` (blocking trailing
// `(allow ...)` overrides and comment tricks), and enforces fail-closed
// command-line, working-folder, and environment rules for fenced worker
// processes without altering existing Claude Code or engine-helper paths.

public enum FencedPathCanonicalizer {
    private static let maxSymlinkHops = 40

    /// Resolves `path` component-by-component from `/`, following existing symlinks
    /// (including dangling leaf and intermediate symlinks) before expanding `..`.
    /// Returns `nil` on relative paths, NUL bytes, unreadable components, or loops (> 40 hops).
    public static func resolveCanonical(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.contains("\u{0}") else { return nil }
        var resolved: [String] = []
        var pending: [String] = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var hops = 0

        while !pending.isEmpty {
            let component = pending.removeFirst()
            if component.isEmpty || component == "." { continue }
            if component == ".." {
                if !resolved.isEmpty { resolved.removeLast() }
                continue
            }

            let candidate = "/" + (resolved + [component]).joined(separator: "/")
            var info = stat()
            if lstat(candidate, &info) == 0 {
                if (info.st_mode & S_IFMT) == S_IFLNK {
                    hops += 1
                    guard hops <= maxSymlinkHops else { return nil }
                    guard let target = readSymlink(candidate), !target.isEmpty, !target.contains("\u{0}") else {
                        return nil
                    }
                    let targetParts = target.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                    if target.hasPrefix("/") { resolved = [] }
                    pending.insert(contentsOf: targetParts, at: 0)
                } else {
                    resolved.append(component)
                }
            } else {
                let err = errno
                if err == ENOENT || err == ENOTDIR {
                    resolved.append(component)
                } else {
                    return nil
                }
            }
        }
        return resolved.isEmpty ? "/" : "/" + resolved.joined(separator: "/")
    }

    private static func readSymlink(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlink(path, &buffer, Int(PATH_MAX))
        guard length > 0, length < Int(PATH_MAX) else { return nil }
        buffer[length] = 0
        return String(cString: buffer)
    }

    public static func normalize(_ path: String) -> String {
        let stripped = path == "/" ? "/" : path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        return stripped.precomposedStringWithCanonicalMapping.lowercased()
    }

    public static func isSameOrInside(_ candidate: String, directory: String) -> Bool {
        let d = normalize(directory)
        let c = normalize(candidate)
        if d == "/" { return c.hasPrefix("/") }
        return c == d || c.hasPrefix(d + "/")
    }

    public static func pathsOverlap(_ a: String, _ b: String) -> Bool {
        isSameOrInside(a, directory: b) || isSameOrInside(b, directory: a)
    }

    /// True when `path` overlaps real `<home>/.tca` in either direction (including symlinked or dangling `~/.tca`).
    public static func overlapsRealTca(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        guard let canonicalPath = resolveCanonical(path),
              let canonicalHome = resolveCanonical(home) else {
            return true // fail closed
        }
        var roots = [home + "/.tca", canonicalHome + "/.tca"]
        if let resolvedTca = resolveCanonical(canonicalHome + "/.tca") {
            roots.append(resolvedTca)
        }
        return roots.contains { root in
            pathsOverlap(path, root) || pathsOverlap(canonicalPath, root)
        }
    }

    /// Broad system/shared/root folders that must NEVER be granted as a job's
    /// `workDir`, `readOnly`, `fenceCode`, `toolHome`, `toolDirs`, or `runtimeDirs`.
    public static let broadDisallowedRoots: Set<String> = [
        "/",
        "/users",
        "/users/shared",
        "/volumes",
        "/opt",
        "/opt/homebrew",
        "/opt/homebrew/bin",
        "/opt/homebrew/lib",
        "/opt/homebrew/cellar",
        "/usr",
        "/usr/local",
        "/usr/local/bin",
        "/usr/local/lib",
        "/bin",
        "/sbin",
        "/system",
        "/library",
        "/private",
        "/private/var",
        "/private/tmp",
        "/tmp",
        "/etc",
        "/private/etc",
        "/dev",
    ]

    public static func isBroadRoot(_ path: String, home: String) -> Bool {
        guard let canonicalPath = resolveCanonical(path),
              let canonicalHome = resolveCanonical(home) else {
            return true
        }
        let normRaw = normalize(path)
        let normCanonical = normalize(canonicalPath)
        if broadDisallowedRoots.contains(normRaw) || broadDisallowedRoots.contains(normCanonical) {
            return true
        }
        if isSameOrInside(canonicalHome, directory: canonicalPath) {
            return true
        }
        return false
    }
}

public enum FencedSeatbeltError: Error, Equatable, Sendable {
    case unsupportedFenceVersion(Int)
    case invalidJobId
    case invalidPath(String)
    case invalidHome(String)
    case broadRootRefused(String)
    case missingProtectedEntries
    case protectedDirOverlap(String)
    case invalidNetworkMode(String)
    case unfilteredNetworkRefused
    case proxyRequiresPorts
    case invalidProxyPort(Int)
    case duplicateProxyPort(Int)
    case proxyPortsNotAllowedForNetwork(String)
    case inconsistentSubprocessExecRule
}

/// Canonical structured inputs for a macOS Seatbelt worker fence profile.
/// Matches `docs/seatbelt-sbpl-v3.json` and `fence.profile.plan` wire replies.
public struct FencedSeatbeltProfile: Equatable, Sendable {
    public var fenceVersion: Int
    public var jobId: String
    public var home: String
    public var workDir: String
    public var readOnly: [String]
    public var fenceCode: String
    public var tool: String
    public var toolHome: String?
    public var toolDirs: [String]
    public var runtimeDirs: [String]
    public var protectedNames: [String]
    public var protectedDirs: [String]
    public var network: String
    public var proxyPorts: [Int]
    public var denySubprocessExec: Bool
    public var allowedExecBinary: String?

    public init(fenceVersion: Int,
                jobId: String,
                home: String,
                workDir: String,
                readOnly: [String],
                fenceCode: String,
                tool: String,
                toolHome: String? = nil,
                toolDirs: [String] = [],
                runtimeDirs: [String] = [],
                protectedNames: [String],
                protectedDirs: [String],
                network: String,
                proxyPorts: [Int] = [],
                denySubprocessExec: Bool = false,
                allowedExecBinary: String? = nil) {
        self.fenceVersion = fenceVersion
        self.jobId = jobId
        self.home = home
        self.workDir = workDir
        self.readOnly = readOnly
        self.fenceCode = fenceCode
        self.tool = tool
        self.toolHome = toolHome
        self.toolDirs = toolDirs
        self.runtimeDirs = runtimeDirs
        self.protectedNames = protectedNames
        self.protectedDirs = protectedDirs
        self.network = network
        self.proxyPorts = proxyPorts
        self.denySubprocessExec = denySubprocessExec
        self.allowedExecBinary = allowedExecBinary
    }
}

/// Canonical Swift Seatbelt SBPL compiler, parser, and verifier.
/// Produces byte-for-byte identical output to CONVO-CORE `tools/fence/seatbelt.mjs`
/// across all 4 pinned vectors in `docs/seatbelt-sbpl-v3.json`.
public enum FencedSeatbeltCompiler {
    /// Pinned SHA-256 of `docs/seatbelt-sbpl-v3.json` (4 shared SBPL parity cases).
    public static let pinnedVectorsSHA256 = "97fb7f376290cd6e48245f0b7ea06f2a4a0ed56faeec7615834dd10a5a1b49f1"

    /// Minimal macOS system runtime roots required to execute binaries and dynamic libraries.
    public static let systemReadRoots: [String] = [
        "/System",
        "/usr/lib",
        "/usr/libexec",
        "/usr/share",
        "/usr/bin",
        "/bin",
        "/sbin",
        "/Library/Frameworks",
        "/Library/Preferences",
        "/Library/Apple",
        "/private/etc/ssl",
        "/private/etc/localtime",
        "/private/etc/resolv.conf",
        "/private/etc/hosts",
        "/private/var/db/timezone",
        "/private/var/db/dyld",
        "/dev",
    ]

    /// Directory literals required for path traversal without exposing sibling directories.
    public static let systemTraverseLiterals: [String] = ["/", "/private", "/private/var"]

    /// macOS XPC Mach services that can bypass direct socket denials to reach the network.
    public static let xpcNetworkMachServices: [String] = [
        "com.apple.nsurlsessiond",
        "com.apple.coreservices.launchservicesd",
        "com.apple.dnssd.service",
    ]

    /// macOS Mach services backing Keychain access. Denied in every fenced worker profile.
    public static let keychainMachServices: [String] = [
        "com.apple.SecurityServer",
        "com.apple.securityd.xpc",
        "com.apple.security.agent",
        "com.apple.secd",
        "com.apple.ctkd.token-client",
        "com.apple.security.authhost",
    ]

    /// macOS Mach services backing Apple Events (app-to-app automation) and the clipboard
    /// (pasteboard). Always denied alongside `(deny appleevent-send)` in every worker profile.
    public static let automationAndClipboardMachServices: [String] = [
        "com.apple.coreservices.appleevents",
        "com.apple.pasteboard.1",
        "com.apple.pboard",
    ]

    /// Built-in secret filename patterns that MUST appear in every validated `protectedNames`.
    public static let mandatoryProtectedNames: [String] = [
        ".env", ".env.*", "*.env", ".envrc",
        "*.pem", "*.key", "*.p12", "*.pfx", "*.jks", "*.keystore", "*.kdbx",
        "id_rsa", "id_rsa.*", "id_dsa", "id_ecdsa", "id_ed25519", "id_ed25519.*",
        "*.keychain", "*.keychain-db",
        ".netrc", ".npmrc", ".pypirc", ".pgpass", ".git-credentials",
        "credentials", "credentials.json", "secrets.json", "secrets.yaml", "secrets.yml",
        "service-account*.json", "*.mobileprovision",
    ]

    /// Built-in sensitive home subdirs that MUST appear under `<home>` in every validated `protectedDirs`.
    public static let mandatoryProtectedHomeSubdirs: [String] = [
        ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".password-store",
        ".config/gcloud", ".config/gh", ".config/op", "Library/Keychains",
        "Library/Cookies", "Library/Application Support/Google/Chrome",
        "Library/Application Support/Claude",
    ]

    /// Provider login subdirs under real `<home>`. All of them MUST remain in `protectedDirs`
    /// whenever `toolHome` is isolated or `tool == "none"`.
    public static let toolHomeSubdirsByTool: [String: [String]] = [
        "claude": [".claude", ".claude.json"],
        "gemini": [".gemini"],
        "codex": [".codex"],
        "grok": [".grok"],
        "muse": [".config/muse", ".config/muse-fence", ".local/share/muse"],
    ]

    public static let allToolHomeSubdirs: [String] = [
        ".claude", ".claude.json", ".gemini", ".codex", ".grok",
        ".config/muse", ".config/muse-fence", ".local/share/muse",
    ]

    /// Canonical read-only runtime folders under `<home>` that `tools/fence/profile.mjs`
    /// may include in `runtime_dirs` when present on disk. Any helper-supplied `runtimeDirs`
    /// entry outside this allowlist AND outside Swift's resolved tool runtime roots is refused.
    public static let canonicalRuntimeHomeDirs: [String] = [
        ".nvm", ".volta", ".bun", ".asdf", ".local/bin", ".local/share/claude",
        ".npm-global", "Library/pnpm", ".deno",
    ]

    /// Escapes a path as a Seatbelt string literal.
    public static func sbString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Escapes a regex source as a Seatbelt regex literal.
    public static func sbRegex(_ source: String) -> String {
        let escaped = source.replacingOccurrences(of: "\"", with: "\\\"")
        return "#\"\(escaped)\""
    }

    /// Converts a shell-style filename glob (`*.pem`, `.env.*`) into a Seatbelt regex source
    /// matching a whole path ending in that name (exact match with `tools/fence/profile.mjs`).
    public static func nameToRegexSource(_ name: String) -> String {
        let metaChars: Set<Character> = [".", "+", "^", "$", "{", "}", "(", ")", "|", "[", "]", "\\", "?"]
        var body = ""
        body.reserveCapacity(name.count * 2)
        for ch in name {
            if ch == "*" {
                body += "[^/]*"
            } else if metaChars.contains(ch) {
                body.append("\\")
                body.append(ch)
            } else {
                body.append(ch)
            }
        }
        return "/\(body)$"
    }

    /// Inverts `nameToRegexSource` strictly for round-trip SBPL parsing.
    static func regexSourceToGlobName(_ source: String) -> String? {
        guard source.hasPrefix("/"), source.hasSuffix("$"), source.count > 2 else { return nil }
        let inner = String(source.dropFirst().dropLast())
        var out = ""
        var i = inner.startIndex
        let metaChars: Set<Character> = [".", "+", "^", "$", "{", "}", "(", ")", "|", "[", "]", "\\", "?"]
        while i < inner.endIndex {
            if inner[i...].hasPrefix("[^/]*") {
                out.append("*")
                i = inner.index(i, offsetBy: 5)
            } else if inner[i] == "\\" {
                let next = inner.index(after: i)
                guard next < inner.endIndex, metaChars.contains(inner[next]) else { return nil }
                out.append(inner[next])
                i = inner.index(after: next)
            } else if metaChars.contains(inner[i]) || inner[i] == "*" {
                return nil
            } else {
                out.append(inner[i])
                i = inner.index(after: i)
            }
        }
        guard nameToRegexSource(out) == source else { return nil }
        return out
    }

    /// Canonical job ID rule shared across profile validation and PID registry files:
    /// 1..80 ASCII letters/digits/dot/dash/underscore, starting with an ASCII letter or digit,
    /// never `.staging-` and never a prototype-pollution key.
    public static func isValidJobId(_ jobId: String) -> Bool {
        guard !jobId.isEmpty, jobId.utf8.count <= 80,
              !jobId.hasPrefix(".staging-"),
              jobId != "__proto__", jobId != "constructor", jobId != "prototype",
              let firstScalar = jobId.unicodeScalars.first,
              ((firstScalar.value >= 0x30 && firstScalar.value <= 0x39)
                  || (firstScalar.value >= 0x41 && firstScalar.value <= 0x5A)
                  || (firstScalar.value >= 0x61 && firstScalar.value <= 0x7A)) else {
            return false
        }
        return jobId.unicodeScalars.allSatisfy { s in
            let v = s.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2D || v == 0x5F || v == 0x2E
        }
    }

    /// Validates all profile fields before compilation.
    /// `allowUnfilteredNetwork` defaults to `false` so True Convo Test rejects `network: "on"`.
    public static func validate(_ profile: FencedSeatbeltProfile,
                                allowUnfilteredNetwork: Bool = false) throws {
        guard profile.fenceVersion == 1 else {
            throw FencedSeatbeltError.unsupportedFenceVersion(profile.fenceVersion)
        }
        guard isValidJobId(profile.jobId) else {
            throw FencedSeatbeltError.invalidJobId
        }

        func requireValidPath(_ path: String) throws -> String {
            guard EngineHelperCommandLineRule.isValidPath(path),
                  let canonical = FencedPathCanonicalizer.resolveCanonical(path) else {
                throw FencedSeatbeltError.invalidPath(path)
            }
            return canonical
        }

        // Validate `home`: must be a real user-level folder, never `/` or a broad system root.
        let canonicalHome = try requireValidPath(profile.home)
        let normHome = FencedPathCanonicalizer.normalize(canonicalHome)
        if FencedPathCanonicalizer.broadDisallowedRoots.contains(normHome) ||
            canonicalHome.split(separator: "/", omittingEmptySubsequences: true).count < 2 {
            throw FencedSeatbeltError.invalidHome(profile.home)
        }

        func requireNarrowPath(_ path: String) throws -> String {
            let canonical = try requireValidPath(path)
            if FencedPathCanonicalizer.isBroadRoot(path, home: profile.home) ||
                FencedPathCanonicalizer.isBroadRoot(canonical, home: canonicalHome) ||
                FencedPathCanonicalizer.overlapsRealTca(path, home: profile.home) ||
                FencedPathCanonicalizer.overlapsRealTca(canonical, home: canonicalHome) {
                throw FencedSeatbeltError.broadRootRefused(path)
            }
            return canonical
        }

        let canonicalWorkDir = try requireNarrowPath(profile.workDir)
        let canonicalFenceCode = try requireNarrowPath(profile.fenceCode)
        let canonicalReadOnly = try profile.readOnly.map(requireNarrowPath)
        let canonicalToolHome = try profile.toolHome.map(requireNarrowPath)
        let canonicalToolDirs = try profile.toolDirs.map(requireNarrowPath)
        let canonicalRuntimeDirs = try profile.runtimeDirs.map(requireNarrowPath)
        let canonicalProtectedDirs = try profile.protectedDirs.map(requireValidPath)

        // Subprocess exec consistency
        if profile.denySubprocessExec {
            guard let bin = profile.allowedExecBinary else {
                throw FencedSeatbeltError.inconsistentSubprocessExecRule
            }
            _ = try requireNarrowPath(bin)
        } else if profile.allowedExecBinary != nil {
            throw FencedSeatbeltError.inconsistentSubprocessExecRule
        }

        // Validate mandatory protectedNames superset and safe characters
        for name in profile.protectedNames {
            guard !name.isEmpty, !name.contains("/"),
                  !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value) }) else {
                throw FencedSeatbeltError.missingProtectedEntries
            }
        }
        let providedNames = Set(profile.protectedNames)
        for reqName in mandatoryProtectedNames where !providedNames.contains(reqName) {
            throw FencedSeatbeltError.missingProtectedEntries
        }

        // Validate mandatory protectedDirs superset (including real tool home dirs when toolHome is isolated)
        let normalizedProtectedSet = Set(
            profile.protectedDirs.map(FencedPathCanonicalizer.normalize)
                + canonicalProtectedDirs.map(FencedPathCanonicalizer.normalize)
        )
        let cleanHome = profile.home.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        for subdir in mandatoryProtectedHomeSubdirs {
            let expectedRaw = FencedPathCanonicalizer.normalize("\(cleanHome)/\(subdir)")
            let expectedCan = FencedPathCanonicalizer.normalize("\(canonicalHome)/\(subdir)")
            if !normalizedProtectedSet.contains(expectedRaw) && !normalizedProtectedSet.contains(expectedCan) {
                throw FencedSeatbeltError.missingProtectedEntries
            }
        }
        let exemptedToolSubdirs: Set<String>
        if profile.toolHome == nil && profile.tool != "none" && !profile.toolDirs.isEmpty {
            exemptedToolSubdirs = Set(toolHomeSubdirsByTool[profile.tool] ?? [])
        } else {
            exemptedToolSubdirs = []
        }
        for subdir in allToolHomeSubdirs where !exemptedToolSubdirs.contains(subdir) {
            let expectedRaw = FencedPathCanonicalizer.normalize("\(cleanHome)/\(subdir)")
            let expectedCan = FencedPathCanonicalizer.normalize("\(canonicalHome)/\(subdir)")
            if !normalizedProtectedSet.contains(expectedRaw) && !normalizedProtectedSet.contains(expectedCan) {
                throw FencedSeatbeltError.missingProtectedEntries
            }
        }

        // Reject overlap between runtimeDirs and workDir (Contract v3: runtimeDirs must sit outside workDir and protectedDirs)
        for rDir in canonicalRuntimeDirs where FencedPathCanonicalizer.pathsOverlap(rDir, canonicalWorkDir) {
            throw FencedSeatbeltError.protectedDirOverlap(rDir)
        }

        // Reject overlap between ANY granted path and ANY protectedDir (canonicalized)
        var grantedPaths = [canonicalWorkDir, canonicalFenceCode] + canonicalReadOnly + canonicalToolDirs + canonicalRuntimeDirs
        if let th = canonicalToolHome { grantedPaths.append(th) }
        if let bin = profile.allowedExecBinary, let cBin = FencedPathCanonicalizer.resolveCanonical(bin) {
            grantedPaths.append(cBin)
        }
        for protected in canonicalProtectedDirs {
            for granted in grantedPaths where FencedPathCanonicalizer.pathsOverlap(granted, protected) {
                throw FencedSeatbeltError.protectedDirOverlap(protected)
            }
        }

        switch profile.network {
        case "none":
            guard profile.proxyPorts.isEmpty else {
                throw FencedSeatbeltError.proxyPortsNotAllowedForNetwork(profile.network)
            }
        case "proxy":
            guard !profile.proxyPorts.isEmpty else {
                throw FencedSeatbeltError.proxyRequiresPorts
            }
            var seenPorts = Set<Int>()
            for port in profile.proxyPorts {
                guard (1...65535).contains(port) else {
                    throw FencedSeatbeltError.invalidProxyPort(port)
                }
                guard seenPorts.insert(port).inserted else {
                    throw FencedSeatbeltError.duplicateProxyPort(port)
                }
            }
        case "on":
            guard allowUnfilteredNetwork else {
                throw FencedSeatbeltError.unfilteredNetworkRefused
            }
            guard profile.proxyPorts.isEmpty else {
                throw FencedSeatbeltError.proxyPortsNotAllowedForNetwork(profile.network)
            }
        default:
            throw FencedSeatbeltError.invalidNetworkMode(profile.network)
        }
    }

    /// Validates `profile` and compiles canonical Seatbelt SBPL matching `seatbelt.mjs` byte-for-byte.
    public static func compile(_ profile: FencedSeatbeltProfile,
                               allowUnfilteredNetwork: Bool = false) throws -> String {
        try validate(profile, allowUnfilteredNetwork: allowUnfilteredNetwork)

        func sub(_ p: String) -> String { "(subpath \(sbString(p)))" }
        func lit(_ p: String) -> String { "(literal \(sbString(p)))" }

        let readable = systemReadRoots + [profile.workDir] + profile.readOnly + [profile.fenceCode] + profile.runtimeDirs
        let writable = [profile.workDir] + profile.toolDirs
        let homeFilesNeeded = ["\(profile.home)/Library/Preferences/.GlobalPreferences.plist"]
        let readOps = "file-read* file-read-data"

        var lines: [String] = [
            "(version 1)",
            "; Fence profile for job \(profile.jobId) (fence_version \(profile.fenceVersion))",
            "(allow default)",
            "",
            "; Reading: deny all unlisted file data reads everywhere on disk...",
            "(deny file-read-data)",
            "; ...except minimal macOS runtime roots, the job's folders, the fence's own code, and declared tool runtimes.",
            "(allow \(readOps) \(systemTraverseLiterals.map(lit).joined(separator: " ")) \(readable.map(sub).joined(separator: " ")))",
        ]
        if !profile.toolDirs.isEmpty {
            lines.append("(allow \(readOps) \(profile.toolDirs.map(sub).joined(separator: " ")))")
        }
        lines.append(contentsOf: [
            "(allow \(readOps) \(homeFilesNeeded.map(lit).joined(separator: " ")))",
            "",
            "; Writing: nowhere...",
            "(deny file-write*)",
            "; ...except the work folder (also its temporary files) and the tool's own state.",
            "(allow file-write* \(writable.map(sub).joined(separator: " ")) (literal \"/dev/null\") (literal \"/dev/zero\") (regex #\"^/dev/tty\") (regex #\"^/dev/fd/\"))",
            "",
            "; Protected places: never opened, whatever the rules above say.",
            "(deny \(readOps) file-write* \(profile.protectedDirs.map(sub).joined(separator: " ")))",
            "(deny \(readOps) file-write* \(profile.protectedNames.map { "(regex \(sbRegex(nameToRegexSource($0))))" }.joined(separator: " ")))",
            "; One exception, read-only: the Mac's public list of trusted web certificates",
            "; (named *.pem, but holds no secret). Without it HTTPS programs cannot connect.",
            "(allow \(readOps) (literal \"/private/etc/ssl/cert.pem\"))",
            "",
            "; Keychain Mach services: always denied inside workers so keys stay on the broker side.",
            "(deny mach-lookup \(keychainMachServices.map { "(global-name \(sbString($0)))" }.joined(separator: " ")))",
            "",
            "; Apple Events and clipboard: always denied so workers cannot drive other Mac apps or read the pasteboard.",
            "(deny appleevent-send)",
            "(deny mach-lookup \(automationAndClipboardMachServices.map { "(global-name \(sbString($0)))" }.joined(separator: " ")))",
        ])

        let xpcDeny = "(deny mach-lookup \(xpcNetworkMachServices.map { "(global-name \(sbString($0)))" }.joined(separator: " ")))"
        if profile.network == "none" {
            lines.append(contentsOf: [
                "",
                "; Internet: off. Local Unix sockets and XPC network egress are denied too.",
                "(deny network*)",
                xpcDeny,
            ])
        } else if profile.network == "proxy" {
            lines.append(contentsOf: [
                "",
                "; Internet: loopback proxy only (pinned per-job ports; local Unix sockets and XPC egress denied).",
                "(deny network*)",
            ])
            for port in profile.proxyPorts {
                lines.append("(allow network-outbound (remote tcp \"localhost:\(port)\"))")
            }
            lines.append(xpcDeny)
        }

        if profile.denySubprocessExec {
            lines.append(contentsOf: [
                "",
                "; Subprocess execution: denied (only the pinned tool binary may run).",
                "(deny process-exec)",
            ])
            if let allowedBin = profile.allowedExecBinary {
                lines.append("(allow process-exec (literal \(sbString(allowedBin))))")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    /// True iff `sbpl` matches the freshly validated canonical Seatbelt profile byte-for-byte.
    public static func verify(_ sbpl: String,
                              against profile: FencedSeatbeltProfile,
                              allowUnfilteredNetwork: Bool = false) -> Bool {
        guard let expected = try? compile(profile, allowUnfilteredNetwork: allowUnfilteredNetwork) else {
            return false
        }
        return sbpl == expected
    }

    /// Strictly parses a canonical Seatbelt SBPL string back into a validated
    /// `FencedSeatbeltProfile` and verifies byte-for-byte round-trip equality with
    /// `compile(..., allowUnfilteredNetwork: false)`.
    ///
    /// Rejects ANY trailing rules, comment tricks, unfiltered network, local Unix
    /// sockets, broad roots, or dropped protected/Keychain/XPC denials.
    public static func parseAndVerifyCanonicalSBPL(_ sbpl: String) -> FencedSeatbeltProfile? {
        guard sbpl.hasSuffix("\n") else { return nil }
        let lines = sbpl.dropLast().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var idx = 0

        func nextLine() -> String? {
            guard idx < lines.count else { return nil }
            defer { idx += 1 }
            return lines[idx]
        }

        guard nextLine() == "(version 1)" else { return nil }
        guard let header = nextLine(),
              header.hasPrefix("; Fence profile for job "),
              header.hasSuffix(" (fence_version 1)") else { return nil }
        let jobId = String(header.dropFirst("; Fence profile for job ".count).dropLast(" (fence_version 1)".count))

        guard nextLine() == "(allow default)",
              nextLine() == "",
              nextLine() == "; Reading: deny all unlisted file data reads everywhere on disk...",
              nextLine() == "(deny file-read-data)",
              nextLine() == "; ...except minimal macOS runtime roots, the job's folders, the fence's own code, and declared tool runtimes." else {
            return nil
        }

        let staticReadPrefix = "(allow file-read* file-read-data "
            + systemTraverseLiterals.map { "(literal \(sbString($0)))" }.joined(separator: " ") + " "
            + systemReadRoots.map { "(subpath \(sbString($0)))" }.joined(separator: " ") + " "
        guard let readLine = nextLine(), readLine.hasPrefix(staticReadPrefix), readLine.hasSuffix(")") else { return nil }
        let readTail = String(readLine.dropFirst(staticReadPrefix.count).dropLast())
        guard let readableTailPaths = parseClauseList(readTail, keyword: "subpath"), readableTailPaths.count >= 2 else { return nil }

        // Optional toolDirs read line followed by GlobalPreferences literal line
        guard let afterRead = nextLine() else { return nil }
        let toolDirs: [String]
        let prefsLine: String
        let readRulePrefix = "(allow file-read* file-read-data "
        if afterRead.hasPrefix("\(readRulePrefix)(subpath ") && afterRead.hasSuffix(")") {
            let body = String(afterRead.dropFirst(readRulePrefix.count).dropLast())
            guard let parsedToolDirs = parseClauseList(body, keyword: "subpath"), !parsedToolDirs.isEmpty else { return nil }
            toolDirs = parsedToolDirs
            guard let next = nextLine() else { return nil }
            prefsLine = next
        } else {
            toolDirs = []
            prefsLine = afterRead
        }

        let prefsPrefix = "(allow file-read* file-read-data (literal "
        let prefsSuffix = "))"
        guard prefsLine.hasPrefix(prefsPrefix), prefsLine.hasSuffix(prefsSuffix),
              let prefsPath = unescapeSBString(String(prefsLine.dropFirst(prefsPrefix.count).dropLast(prefsSuffix.count))),
              prefsPath.hasSuffix("/Library/Preferences/.GlobalPreferences.plist") else {
            return nil
        }
        let home = String(prefsPath.dropLast("/Library/Preferences/.GlobalPreferences.plist".count))

        // Writing section
        guard nextLine() == "",
              nextLine() == "; Writing: nowhere...",
              nextLine() == "(deny file-write*)",
              nextLine() == "; ...except the work folder (also its temporary files) and the tool's own state." else {
            return nil
        }
        let writePrefix = "(allow file-write* "
        let writeSuffix = " (literal \"/dev/null\") (literal \"/dev/zero\") (regex #\"^/dev/tty\") (regex #\"^/dev/fd/\"))"
        guard let writeLine = nextLine(), writeLine.hasPrefix(writePrefix), writeLine.hasSuffix(writeSuffix) else { return nil }
        let writeBody = String(writeLine.dropFirst(writePrefix.count).dropLast(writeSuffix.count))
        guard let writablePaths = parseClauseList(writeBody, keyword: "subpath"),
              writablePaths.count == 1 + toolDirs.count,
              Array(writablePaths.dropFirst()) == toolDirs else { return nil }
        let workDir = writablePaths[0]
        guard readableTailPaths[0] == workDir else { return nil }

        let extraReadable = Array(readableTailPaths.dropFirst())
        guard let fenceCode = extraReadable.last else { return nil }
        let readOnly = Array(extraReadable.dropLast())

        // Protected section
        guard nextLine() == "",
              nextLine() == "; Protected places: never opened, whatever the rules above say." else { return nil }
        let denyPrefix = "(deny file-read* file-read-data file-write* "
        guard let protDirsLine = nextLine(), protDirsLine.hasPrefix(denyPrefix), protDirsLine.hasSuffix(")"),
              let protectedDirs = parseClauseList(String(protDirsLine.dropFirst(denyPrefix.count).dropLast()), keyword: "subpath") else {
            return nil
        }
        guard let protNamesLine = nextLine(), protNamesLine.hasPrefix(denyPrefix), protNamesLine.hasSuffix(")"),
              let protectedRegexes = parseRegexClauseList(String(protNamesLine.dropFirst(denyPrefix.count).dropLast())) else {
            return nil
        }
        var protectedNames: [String] = []
        for src in protectedRegexes {
            guard let glob = regexSourceToGlobName(src) else { return nil }
            protectedNames.append(glob)
        }

        guard nextLine() == "; One exception, read-only: the Mac's public list of trusted web certificates",
              nextLine() == "; (named *.pem, but holds no secret). Without it HTTPS programs cannot connect.",
              nextLine() == "(allow file-read* file-read-data (literal \"/private/etc/ssl/cert.pem\"))",
              nextLine() == "",
              nextLine() == "; Keychain Mach services: always denied inside workers so keys stay on the broker side.",
              nextLine() == "(deny mach-lookup \(keychainMachServices.map { "(global-name \(sbString($0)))" }.joined(separator: " ")))",
              nextLine() == "",
              nextLine() == "; Apple Events and clipboard: always denied so workers cannot drive other Mac apps or read the pasteboard.",
              nextLine() == "(deny appleevent-send)",
              nextLine() == "(deny mach-lookup \(automationAndClipboardMachServices.map { "(global-name \(sbString($0)))" }.joined(separator: " ")))" else {
            return nil
        }

        // Network section (STRICTLY "none" or "proxy"; "on" is NEVER accepted by supervisor!)
        let expectedXpcLine = "(deny mach-lookup \(xpcNetworkMachServices.map { "(global-name \(sbString($0)))" }.joined(separator: " ")))"
        guard nextLine() == "" else { return nil }
        guard let netComment = nextLine() else { return nil }
        let network: String
        var proxyPorts: [Int] = []
        if netComment == "; Internet: off. Local Unix sockets and XPC network egress are denied too." {
            guard nextLine() == "(deny network*)", nextLine() == expectedXpcLine else { return nil }
            network = "none"
        } else if netComment == "; Internet: loopback proxy only (pinned per-job ports; local Unix sockets and XPC egress denied)." {
            guard nextLine() == "(deny network*)" else { return nil }
            network = "proxy"
            while let line = nextLine() {
                if line == expectedXpcLine { break }
                let portPrefix = "(allow network-outbound (remote tcp \"localhost:"
                let portSuffix = "\"))"
                guard line.hasPrefix(portPrefix), line.hasSuffix(portSuffix),
                      let port = Int(line.dropFirst(portPrefix.count).dropLast(portSuffix.count)),
                      (1...65535).contains(port) else {
                    return nil
                }
                proxyPorts.append(port)
            }
            guard !proxyPorts.isEmpty else { return nil }
        } else {
            return nil
        }

        // Optional subprocess-exec denial section
        var denySubprocessExec = false
        var allowedExecBinary: String?
        if idx < lines.count {
            guard nextLine() == "",
                  nextLine() == "; Subprocess execution: denied (only the pinned tool binary may run).",
                  nextLine() == "(deny process-exec)" else {
                return nil
            }
            denySubprocessExec = true
            let execPrefix = "(allow process-exec (literal "
            let execSuffix = "))"
            guard let execLine = nextLine(), execLine.hasPrefix(execPrefix), execLine.hasSuffix(execSuffix),
                  let bin = unescapeSBString(String(execLine.dropFirst(execPrefix.count).dropLast(execSuffix.count))) else {
                return nil
            }
            allowedExecBinary = bin
        }

        // ZERO trailing lines allowed!
        guard idx == lines.count else { return nil }

        let inferredToolHome: String? = toolDirs.first.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        let profile = FencedSeatbeltProfile(
            fenceVersion: 1,
            jobId: jobId,
            home: home,
            workDir: workDir,
            readOnly: readOnly,
            fenceCode: fenceCode,
            tool: toolDirs.isEmpty ? "none" : "tool",
            toolHome: inferredToolHome,
            toolDirs: toolDirs,
            runtimeDirs: [],
            protectedNames: protectedNames,
            protectedDirs: protectedDirs,
            network: network,
            proxyPorts: proxyPorts,
            denySubprocessExec: denySubprocessExec,
            allowedExecBinary: allowedExecBinary
        )
        guard verify(sbpl, against: profile, allowUnfilteredNetwork: false) else {
            return nil
        }
        return profile
    }

    private static func unescapeSBString(_ literal: String) -> String? {
        guard literal.count >= 2, literal.first == "\"", literal.last == "\"" else { return nil }
        let inner = literal.dropFirst().dropLast()
        var out = ""
        var i = inner.startIndex
        while i < inner.endIndex {
            let ch = inner[i]
            if ch == "\\" {
                let next = inner.index(after: i)
                guard next < inner.endIndex else { return nil }
                let esc = inner[next]
                guard esc == "\\" || esc == "\"" else { return nil }
                out.append(esc)
                i = inner.index(after: next)
            } else if ch == "\"" {
                return nil
            } else {
                out.append(ch)
                i = inner.index(after: i)
            }
        }
        return out
    }

    private static func parseClauseList(_ text: String, keyword: String) -> [String]? {
        let prefix = "(\(keyword) \""
        var results: [String] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard text[i...].hasPrefix(prefix) else { return nil }
            let strStart = text.index(i, offsetBy: prefix.count - 1) // points at opening `"`
            var cur = text.index(after: strStart)
            var foundEnd = false
            while cur < text.endIndex {
                if text[cur] == "\\" {
                    cur = text.index(after: cur)
                    guard cur < text.endIndex else { return nil }
                    cur = text.index(after: cur)
                } else if text[cur] == "\"" {
                    foundEnd = true
                    break
                } else {
                    cur = text.index(after: cur)
                }
            }
            guard foundEnd else { return nil }
            let literal = String(text[strStart...cur])
            guard let decoded = unescapeSBString(literal) else { return nil }
            let afterQuote = text.index(after: cur)
            guard afterQuote < text.endIndex, text[afterQuote] == ")" else { return nil }
            results.append(decoded)
            i = text.index(after: afterQuote)
            if i < text.endIndex {
                guard text[i] == " " else { return nil }
                i = text.index(after: i)
            }
        }
        return results.isEmpty ? nil : results
    }

    private static func parseRegexClauseList(_ text: String) -> [String]? {
        let prefix = "(regex #\""
        var results: [String] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard text[i...].hasPrefix(prefix) else { return nil }
            let start = text.index(i, offsetBy: prefix.count)
            var cur = start
            var decoded = ""
            var foundEnd = false
            while cur < text.endIndex {
                if text[cur] == "\\" {
                    let next = text.index(after: cur)
                    guard next < text.endIndex else { return nil }
                    if text[next] == "\"" {
                        decoded.append("\"")
                    } else {
                        decoded.append("\\")
                        decoded.append(text[next])
                    }
                    cur = text.index(after: next)
                } else if text[cur] == "\"" {
                    foundEnd = true
                    break
                } else {
                    decoded.append(text[cur])
                    cur = text.index(after: cur)
                }
            }
            guard foundEnd else { return nil }
            let afterQuote = text.index(after: cur)
            guard afterQuote < text.endIndex, text[afterQuote] == ")" else { return nil }
            results.append(decoded)
            i = text.index(after: afterQuote)
            if i < text.endIndex {
                guard text[i] == " " else { return nil }
                i = text.index(after: i)
            }
        }
        return results.isEmpty ? nil : results
    }
}

// MARK: - Supervisor Fenced Agent Launch Rules

/// Command-line rule for a fenced worker run under `ParticipantSupervisor`:
/// `/usr/bin/sandbox-exec -p <verified-canonical-sbpl> <workerBinary> [workerArgs...]`.
public enum FencedAgentCommandLineRule {
    public static let maxSBPLBytes = 256 * 1024

    public static func arguments(sbpl: String, workerBinary: String, workerArguments: [String] = []) -> [String] {
        ["-p", sbpl, workerBinary] + workerArguments
    }

    /// Strict canonical SBPL + command-line gate checked inside `ParticipantSupervisor`.
    /// Parses `sbpl` strictly line-by-line and asserts exact byte-for-byte equality with
    /// freshly compiled canonical SBPL (`allowUnfilteredNetwork: false`), closing all
    /// trailing-rule, comment-spoofing, broad-root, and local-Unix-socket bypasses.
    public static func isPinned(binary: String,
                                arguments: [String],
                                realHome: String = NSHomeDirectory()) -> Bool {
        guard binary == NetworkBlockRule.toolPath, arguments.count >= 3 else { return false }
        guard arguments[0] == "-p" else { return false }
        let sbpl = arguments[1]
        guard !sbpl.isEmpty, sbpl.utf8.count <= maxSBPLBytes, !sbpl.utf8.contains(0) else { return false }
        guard let parsedProfile = FencedSeatbeltCompiler.parseAndVerifyCanonicalSBPL(sbpl) else {
            return false
        }

        let workerBinary = arguments[2]
        guard EngineHelperCommandLineRule.isValidPath(workerBinary),
              workerBinary != NetworkBlockRule.toolPath else { return false }
        if parsedProfile.denySubprocessExec, let allowedBin = parsedProfile.allowedExecBinary {
            guard FencedPathCanonicalizer.normalize(workerBinary) == FencedPathCanonicalizer.normalize(allowedBin) else {
                return false
            }
        }

        // Refuse ANY granted path or worker binary overlapping real `<realHome>/.tca`.
        var grantedToCheck = [parsedProfile.workDir, parsedProfile.fenceCode, workerBinary]
            + parsedProfile.readOnly + parsedProfile.toolDirs + parsedProfile.runtimeDirs
        if let th = parsedProfile.toolHome { grantedToCheck.append(th) }
        if let ab = parsedProfile.allowedExecBinary { grantedToCheck.append(ab) }
        for path in grantedToCheck where FencedPathCanonicalizer.overlapsRealTca(path, home: realHome) {
            return false
        }

        for arg in arguments.dropFirst(3) {
            if arg.utf8.contains(0) { return false }
        }
        return true
    }
}

/// Working-folder rule for fenced workers under `ParticipantSupervisor`:
/// checked on an open `O_NOFOLLOW | O_DIRECTORY` descriptor owned by this user,
/// refusing broad roots, real `$HOME`, and any overlap with real `~/.tca`
/// (including symlinked or dangling `~/.tca`).
public enum FencedWorkingFolderRule {
    public static func isOwnedProjectDirectory(_ descriptor: Int32, home: String = NSHomeDirectory()) -> Bool {
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid() else { return false }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &pathBuffer) == 0 else { return false }
        let canonicalPath = String(cString: pathBuffer)
        guard canonicalPath.hasPrefix("/"),
              !FencedPathCanonicalizer.isBroadRoot(canonicalPath, home: home),
              !FencedPathCanonicalizer.overlapsRealTca(canonicalPath, home: home) else {
            return false
        }
        return true
    }

    public static func currentDirectoryIsOwnedProjectFolder(home: String = NSHomeDirectory()) -> Bool {
        let descriptor = open(".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { _ = close(descriptor) }
        return isOwnedProjectDirectory(descriptor, home: home)
    }
}

/// Environment rule for fenced worker processes.
/// Strips all inherited secrets and real `$HOME`; permits ONLY safe locale/user
/// variables, isolated `HOME` (`toolHome` never overlapping real home or `~/.tca`),
/// `TMPDIR`, loopback `http://127.0.0.1:<port>` proxy/base URLs, and
/// `tca-placeholder-*` values on explicit `*_KEY` provider variables.
public enum FencedAgentEnvironmentRule {
    public static let path = "/usr/bin:/bin:/usr/sbin:/sbin"
    public static let placeholderPrefix = "tca-placeholder-"
    public static let inheritedSafeNames: [String] = ["USER", "LANG", "LC_ALL"]
    public static let loopbackProxyNames: Set<String> = ["HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy"]

    private static let forbiddenEnvNames: Set<String> = [
        "PATH", "HOME", "TMPDIR", "USER", "LANG", "LC_ALL", "NO_PROXY", "no_proxy",
        "HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy",
        "NODE_OPTIONS", "NODE_EXTRA_CA_CERTS", "BASH_ENV", "ENV", "ZDOTDIR",
        "IFS", "GIT_SSH_COMMAND", "GIT_EXEC_PATH", "SSL_CERT_FILE", "SSL_CERT_DIR",
        "CURL_CA_BUNDLE", "PYTHONSTARTUP", "PYTHONPATH", "RUBYOPT", "PERL5OPT",
    ]

    public static func isAllowedPlaceholderKeyName(_ name: String) -> Bool {
        guard isValidEnvName(name), !forbiddenEnvNames.contains(name) else { return false }
        let upper = name.uppercased()
        guard !upper.hasPrefix("DYLD_"), !upper.hasPrefix("LD_") else { return false }
        return upper.hasSuffix("_KEY")
    }

    public static func isAllowedBaseURLName(_ name: String) -> Bool {
        guard isValidEnvName(name), !forbiddenEnvNames.contains(name) else { return false }
        let upper = name.uppercased()
        guard !upper.hasPrefix("DYLD_"), !upper.hasPrefix("LD_") else { return false }
        return upper.hasSuffix("_BASE_URL")
    }

    public static func isIsolatedHome(_ homeCandidate: String, realHome: String = NSHomeDirectory()) -> Bool {
        guard EngineHelperCommandLineRule.isValidPath(homeCandidate),
              let canonicalCandidate = FencedPathCanonicalizer.resolveCanonical(homeCandidate),
              let canonicalRealHome = FencedPathCanonicalizer.resolveCanonical(realHome) else {
            return false
        }
        guard !FencedPathCanonicalizer.isBroadRoot(canonicalCandidate, home: canonicalRealHome) else { return false }
        guard !FencedPathCanonicalizer.overlapsRealTca(canonicalCandidate, home: canonicalRealHome) else { return false }
        // Refuse real `$HOME` itself (isolated toolHome may sit in a dedicated subfolder or `/tmp`, never real `$HOME`).
        return FencedPathCanonicalizer.normalize(canonicalCandidate) != FencedPathCanonicalizer.normalize(canonicalRealHome)
    }

    private static let defaultPathSegments: [String] = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    private static let broadSharedBinDirs: Set<String> = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/sbin"]

    /// Validates that `dir` is a narrow, non-system executable directory safe to prepend
    /// to a fenced worker's `PATH` (for example `/opt/homebrew/Cellar/node/22.14.0/bin`).
    /// Refuses broad shared roots (`/opt/homebrew/bin`, `/usr/local/bin`, `/`, `~`), `~/.tca`,
    /// `workDir`/`TMPDIR` overlap, colons, whitespace, and non-absolute paths.
    public static func isSafeExtraPathDir(_ dir: String,
                                          realHome: String = NSHomeDirectory(),
                                          disallowedOverlap: String? = nil) -> Bool {
        guard !dir.isEmpty,
              !dir.contains(":"),
              !dir.utf8.contains(0),
              dir.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }),
              EngineHelperCommandLineRule.isValidPath(dir),
              let canonical = FencedPathCanonicalizer.resolveCanonical(dir) else {
            return false
        }
        let norm = FencedPathCanonicalizer.normalize(canonical)
        if defaultPathSegments.contains(norm) || broadSharedBinDirs.contains(norm) {
            return false
        }
        guard !FencedPathCanonicalizer.isBroadRoot(dir, home: realHome),
              !FencedPathCanonicalizer.isBroadRoot(canonical, home: realHome),
              !FencedPathCanonicalizer.overlapsRealTca(dir, home: realHome),
              !FencedPathCanonicalizer.overlapsRealTca(canonical, home: realHome) else {
            return false
        }
        if let disallowedOverlap,
           let canonicalDisallowed = FencedPathCanonicalizer.resolveCanonical(disallowedOverlap),
           FencedPathCanonicalizer.pathsOverlap(canonical, canonicalDisallowed) {
            return false
        }
        return true
    }

    /// Builds a sanitized fenced-worker environment from caller-supplied values.
    /// Rejects real `$HOME`, broad roots, non-loopback proxy/base URLs, dangerous env names,
    /// invalid extra PATH dirs, or non-placeholder key values.
    public static func build(inherited: [String],
                             workDir: String,
                             toolHome: String?,
                             proxyPort: Int?,
                             extraPathDirs: [String] = [],
                             baseURLOverrides: [String: String] = [:],
                             placeholderBindings: [String: String] = [:],
                             runnerEnvironment: [String: String] = [:],
                             realHome: String = NSHomeDirectory()) -> [String]? {
        guard EngineHelperCommandLineRule.isValidPath(workDir),
              !FencedPathCanonicalizer.isBroadRoot(workDir, home: realHome),
              !FencedPathCanonicalizer.overlapsRealTca(workDir, home: realHome) else { return nil }
        if let toolHome, !isIsolatedHome(toolHome, realHome: realHome) { return nil }
        if let proxyPort, !(1...65535).contains(proxyPort) { return nil }

        var validatedExtraPaths: [String] = []
        var seenExtraNorms = Set<String>()
        for rawDir in extraPathDirs {
            guard isSafeExtraPathDir(rawDir, realHome: realHome, disallowedOverlap: workDir),
                  let canonical = FencedPathCanonicalizer.resolveCanonical(rawDir) else {
                return nil
            }
            let norm = FencedPathCanonicalizer.normalize(canonical)
            if seenExtraNorms.insert(norm).inserted {
                validatedExtraPaths.append(canonical)
            }
        }

        var inheritedMap: [String: String] = [:]
        for entry in inherited {
            guard let eq = entry.firstIndex(of: "=") else { continue }
            let name = String(entry[..<eq])
            let value = String(entry[entry.index(after: eq)...])
            if inheritedMap[name] == nil { inheritedMap[name] = value }
        }

        var result: [String] = []
        if let toolHome {
            result.append("HOME=\(toolHome)")
        }
        result.append("TMPDIR=\(workDir)")
        for name in inheritedSafeNames {
            guard let value = inheritedMap[name], !value.isEmpty, !value.utf8.contains(0) else { continue }
            result.append("\(name)=\(value)")
        }
        let fullPath = validatedExtraPaths.isEmpty ? path : (validatedExtraPaths + [path]).joined(separator: ":")
        result.append("PATH=\(fullPath)")
        result.append("NO_PROXY=localhost,127.0.0.1")
        result.append("no_proxy=localhost,127.0.0.1")

        if let proxyPort {
            let proxyURL = "http://127.0.0.1:\(proxyPort)"
            result.append("HTTP_PROXY=\(proxyURL)")
            result.append("HTTPS_PROXY=\(proxyURL)")
            result.append("http_proxy=\(proxyURL)")
            result.append("https_proxy=\(proxyURL)")
        }

        for key in baseURLOverrides.keys.sorted() {
            guard isAllowedBaseURLName(key),
                  let url = baseURLOverrides[key],
                  isPinnedLoopbackURL(url, allowPath: true) else {
                return nil
            }
            result.append("\(key)=\(url)")
        }

        for key in placeholderBindings.keys.sorted() {
            guard isAllowedPlaceholderKeyName(key),
                  let value = placeholderBindings[key],
                  value.hasPrefix(placeholderPrefix), value.count > placeholderPrefix.count,
                  !value.utf8.contains(0) else {
                return nil
            }
            result.append("\(key)=\(value)")
        }

        for key in runnerEnvironment.keys.sorted() {
            guard key == "PYTHONDONTWRITEBYTECODE", runnerEnvironment[key] == "1" else {
                return nil
            }
            result.append("PYTHONDONTWRITEBYTECODE=1")
        }

        return result
    }

    /// Re-applies the strict allowlist inside `ParticipantSupervisor` before `posix_spawn`
    /// so CoreFoundation-added, real `$HOME`, or host loader/secret variables can never leak.
    public static func sanitizeSupervisorEnvironment(_ entries: [String],
                                                     realHome: String = NSHomeDirectory()) -> [String] {
        var values: [String: String] = [:]
        var orderedNames: [String] = []
        for entry in entries {
            guard let eq = entry.firstIndex(of: "=") else { continue }
            let name = String(entry[..<eq])
            let value = String(entry[entry.index(after: eq)...])
            guard !value.isEmpty, !value.utf8.contains(0) else { continue }
            if values[name] == nil {
                values[name] = value
                orderedNames.append(name)
            }
        }

        var out: [String] = []
        if let homeVal = values["HOME"], isIsolatedHome(homeVal, realHome: realHome) {
            out.append("HOME=\(homeVal)")
        }
        if let tmpVal = values["TMPDIR"],
           EngineHelperCommandLineRule.isValidPath(tmpVal),
           !FencedPathCanonicalizer.isBroadRoot(tmpVal, home: realHome),
           !FencedPathCanonicalizer.overlapsRealTca(tmpVal, home: realHome) {
            out.append("TMPDIR=\(tmpVal)")
        }
        for name in inheritedSafeNames {
            if let value = values[name] {
                out.append("\(name)=\(value)")
            }
        }
        var safeExtraPaths: [String] = []
        var seenExtraNorms = Set<String>()
        if let rawPath = values["PATH"] {
            for segment in rawPath.split(separator: ":").map(String.init) {
                guard isSafeExtraPathDir(segment, realHome: realHome, disallowedOverlap: values["TMPDIR"]),
                      let canonical = FencedPathCanonicalizer.resolveCanonical(segment) else {
                    continue
                }
                let norm = FencedPathCanonicalizer.normalize(canonical)
                if seenExtraNorms.insert(norm).inserted {
                    safeExtraPaths.append(canonical)
                }
            }
        }
        let sanitizedPath = safeExtraPaths.isEmpty ? path : (safeExtraPaths + [path]).joined(separator: ":")
        out.append("PATH=\(sanitizedPath)")
        out.append("NO_PROXY=localhost,127.0.0.1")
        out.append("no_proxy=localhost,127.0.0.1")

        let handledFixed: Set<String> = ["HOME", "TMPDIR", "USER", "LANG", "LC_ALL", "PATH", "NO_PROXY", "no_proxy"]
        for name in orderedNames where !handledFixed.contains(name) {
            guard let value = values[name] else { continue }
            if loopbackProxyNames.contains(name), isPinnedLoopbackURL(value, allowPath: false) {
                out.append("\(name)=\(value)")
            } else if isAllowedBaseURLName(name), isPinnedLoopbackURL(value, allowPath: true) {
                out.append("\(name)=\(value)")
            } else if isAllowedPlaceholderKeyName(name), value.hasPrefix(placeholderPrefix), value.count > placeholderPrefix.count {
                out.append("\(name)=\(value)")
            } else if name == "PYTHONDONTWRITEBYTECODE", value == "1" {
                out.append("\(name)=\(value)")
            }
        }
        return out
    }

    public static func isPinnedLoopbackURL(_ raw: String, allowPath: Bool = true) -> Bool {
        guard !raw.isEmpty,
              !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value) }),
              let comps = URLComponents(string: raw),
              comps.scheme == "http",
              comps.host == "127.0.0.1",
              let port = comps.port, (1...65535).contains(port),
              comps.user == nil, comps.password == nil,
              comps.query == nil, comps.fragment == nil else {
            return false
        }
        if !allowPath && !comps.path.isEmpty && comps.path != "/" {
            return false
        }
        return true
    }

    private static func isValidEnvName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128, let first = name.first,
              first.isASCII, (first.isLetter || first == "_") else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }
}
