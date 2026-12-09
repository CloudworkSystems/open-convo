import Darwin
import Foundation
import ParticipantSupervisorCore

/// Why True Convo Test refused to start `engine-helper` in Contract v2 memory mode.
public enum EngineHelperMemorySettingsRefusal: Equatable, Sendable {
    /// One or both memory paths are unset (Runs can continue in Contract v1 while Memory reads "Not set up yet").
    case notSet
    /// One of the memory paths is relative, has untrimmed whitespace/control chars, or has a symlink loop.
    case invalidPath
    /// A configured path resolves to the real `~/.tca/memory-vault` directory or any path inside it.
    case refusedRealVault
    /// A configured path resolves to the real `~/.tca/memory.db` file.
    case refusedRealMemoryDb
    /// `--keys keychain` was requested where only test-isolated keys are allowed.
    case refusedRealKeychain

    public var plainWords: String {
        switch self {
        case .notSet:
            return "Not set up yet"
        case .invalidPath:
            return "Engine memory is not connected — set valid test vault and memory database paths."
        case .refusedRealVault:
            return "True Convo Test will not open your real memory vault. Set a separate test vault folder."
        case .refusedRealMemoryDb:
            return "True Convo Test will not open your real memory database. Set a separate test memory database path."
        case .refusedRealKeychain:
            return "True Convo Test cannot use the real Keychain key mode."
        }
    }
}

/// Memory vault settings for Contract v2 (`--vault`, `--memory-db`, `--keys`).
/// True Convo Test always uses `.testKeychain` and refuses the real vault
/// (exact path or any subdirectory prefix) and real `memory.db`, resolving
/// symlinks component-by-component (including dangling symlinks and `..`
/// after symlink expansion) and comparing case-insensitively for macOS APFS.
public struct EngineHelperMemorySettings: Equatable, Sendable {
    public var vaultDir: String
    public var memoryDbPath: String
    public var keysMode: EngineHelperKeysMode

    private static let maxSymlinkHops = 40

    public init(vaultDir: String, memoryDbPath: String, keysMode: EngineHelperKeysMode = .testKeychain) {
        self.vaultDir = vaultDir
        self.memoryDbPath = memoryDbPath
        self.keysMode = keysMode
    }

    public static var realVaultDir: String { NSHomeDirectory() + "/.tca/memory-vault" }
    public static var realMemoryDbPath: String { NSHomeDirectory() + "/.tca/memory.db" }

    /// Resolves `path` canonically component-by-component from `/`, following
    /// existing symlinks (including dangling leaf and intermediate symlinks)
    /// before expanding `..`, and returning `nil` on relative paths, NUL bytes,
    /// unreadable components, or symlink loops (> 40 hops).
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
                    if target.hasPrefix("/") {
                        resolved = []
                    }
                    pending.insert(contentsOf: targetParts, at: 0)
                } else {
                    resolved.append(component)
                }
            } else {
                let err = errno
                if err == ENOENT || err == ENOTDIR {
                    // Non-existent trailing path component: keep lexically on top of
                    // the already symlink-resolved ancestor.
                    resolved.append(component)
                } else {
                    // Fail closed on ELOOP, EACCES, ENAMETOOLONG, etc.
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

    /// True when `candidate` is `directory` itself or any path strictly inside `directory`.
    /// Compares case-insensitively to prevent macOS APFS case-variant bypasses on
    /// non-existent targets (and strictly safer on case-sensitive volumes too).
    public static func isSameOrInside(_ candidate: String, directory: String) -> Bool {
        let normalizedDir = normalizeForComparison(directory)
        let normalizedCandidate = normalizeForComparison(candidate)
        if normalizedDir == "/" { return normalizedCandidate.hasPrefix("/") }
        return normalizedCandidate == normalizedDir || normalizedCandidate.hasPrefix(normalizedDir + "/")
    }

    private static func normalizeForComparison(_ path: String) -> String {
        let trimmed = path == "/" ? "/" : path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        return trimmed.lowercased()
    }

    /// Returns `nil` when Contract v2 memory mode is safe to start; otherwise the refusal reason.
    /// Any configured non-empty path or real-keychain mode is validated before returning `.notSet`
    /// so a half-configured real vault, real `memory.db`, or real Keychain is refused outright
    /// rather than silently falling back to Contract v1.
    public func refusal(allowRealKeychain: Bool = false,
                        realVaultDir: String = EngineHelperMemorySettings.realVaultDir,
                        realMemoryDbPath: String = EngineHelperMemorySettings.realMemoryDbPath) -> EngineHelperMemorySettingsRefusal? {
        if !allowRealKeychain && keysMode == .keychain {
            return .refusedRealKeychain
        }
        let trimmedVault = vaultDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDb = memoryDbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedVault.isEmpty && trimmedDb.isEmpty {
            return .notSet
        }
        // Fail closed if real reference paths cannot be canonicalized.
        guard let resolvedRealVault = Self.resolveCanonical(realVaultDir),
              let resolvedRealDb = Self.resolveCanonical(realMemoryDbPath) else {
            return .invalidPath
        }
        let realDbNorm = Self.normalizeForComparison(resolvedRealDb)

        func checkConfiguredPath(raw: String, trimmed: String) -> EngineHelperMemorySettingsRefusal? {
            guard let resolved = Self.resolveCanonical(trimmed) else {
                return .invalidPath
            }
            if Self.isSameOrInside(resolved, directory: resolvedRealVault) {
                return .refusedRealVault
            }
            if Self.normalizeForComparison(resolved) == realDbNorm {
                return .refusedRealMemoryDb
            }
            // Validate raw (untrimmed) strings against the supervisor launch rule so any
            // path accepted here is guaranteed to pass EngineHelperCommandLineRule verbatim.
            guard raw == trimmed, EngineHelperCommandLineRule.isValidPath(raw) else {
                return .invalidPath
            }
            return nil
        }

        if !trimmedVault.isEmpty, let refusal = checkConfiguredPath(raw: vaultDir, trimmed: trimmedVault) {
            return refusal
        }
        if !trimmedDb.isEmpty, let refusal = checkConfiguredPath(raw: memoryDbPath, trimmed: trimmedDb) {
            return refusal
        }
        if trimmedVault.isEmpty || trimmedDb.isEmpty {
            return .notSet
        }
        return nil
    }
}
