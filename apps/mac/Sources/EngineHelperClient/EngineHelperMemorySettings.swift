import Darwin
import Foundation
import ParticipantSupervisorCore

/// Why True Convo Test refused to start `engine-helper` in Contract v2 memory mode.
public enum EngineHelperMemorySettingsRefusal: Equatable, Sendable {
    /// One or both memory paths are unset (Runs can continue in Contract v1 while Memory reads "Not set up yet").
    case notSet
    /// One of the memory paths is relative or contains disallowed characters.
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
/// symlinks and `..` segments across all existing ancestor directories.
public struct EngineHelperMemorySettings: Equatable, Sendable {
    public var vaultDir: String
    public var memoryDbPath: String
    public var keysMode: EngineHelperKeysMode

    public init(vaultDir: String, memoryDbPath: String, keysMode: EngineHelperKeysMode = .testKeychain) {
        self.vaultDir = vaultDir
        self.memoryDbPath = memoryDbPath
        self.keysMode = keysMode
    }

    public static var realVaultDir: String { NSHomeDirectory() + "/.tca/memory-vault" }
    public static var realMemoryDbPath: String { NSHomeDirectory() + "/.tca/memory.db" }

    /// Resolves `path` canonically by calling `realpath` on the deepest existing
    /// ancestor and re-appending any non-existent trailing path components.
    /// Returns `nil` for non-absolute paths or paths containing NUL bytes.
    public static func resolveCanonical(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.contains("\u{0}") else { return nil }
        func real(_ p: String) -> String? {
            guard let pointer = realpath(p, nil) else { return nil }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        if let direct = real(path) { return direct }

        // Standardize lexically first so `..` components collapse even across
        // non-existent leaves, then walk upward until an existing ancestor resolves.
        var current = URL(fileURLWithPath: path).standardizedFileURL
        var trailing: [String] = []
        while current.path != "/" {
            if let base = real(current.path) {
                return append(trailing.reversed(), to: base)
            }
            trailing.append(current.lastPathComponent)
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        if let rootBase = real("/") {
            return append(trailing.reversed(), to: rootBase)
        }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func append(_ components: [String], to base: String) -> String {
        var result = base
        for component in components where !component.isEmpty && component != "/" {
            if result == "/" {
                result += component
            } else {
                result += "/" + component
            }
        }
        return result
    }

    /// True when `candidate` is `directory` itself or any path strictly inside `directory`.
    public static func isSameOrInside(_ candidate: String, directory: String) -> Bool {
        let normalizedDir = directory == "/" ? "/" : directory.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        let normalizedCandidate = candidate == "/" ? "/" : candidate.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        if normalizedDir == "/" { return normalizedCandidate.hasPrefix("/") }
        return normalizedCandidate == normalizedDir || normalizedCandidate.hasPrefix(normalizedDir + "/")
    }

    /// Returns `nil` when Contract v2 memory mode is safe to start; otherwise the refusal reason.
    public func refusal(allowRealKeychain: Bool = false,
                        realVaultDir: String = EngineHelperMemorySettings.realVaultDir,
                        realMemoryDbPath: String = EngineHelperMemorySettings.realMemoryDbPath) -> EngineHelperMemorySettingsRefusal? {
        let trimmedVault = vaultDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDb = memoryDbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedVault.isEmpty || trimmedDb.isEmpty {
            return .notSet
        }
        if !allowRealKeychain && keysMode == .keychain {
            return .refusedRealKeychain
        }
        guard let resolvedVault = Self.resolveCanonical(trimmedVault),
              let resolvedDb = Self.resolveCanonical(trimmedDb) else {
            return .invalidPath
        }
        if let resolvedRealVault = Self.resolveCanonical(realVaultDir) {
            if Self.isSameOrInside(resolvedVault, directory: resolvedRealVault)
                || Self.isSameOrInside(resolvedDb, directory: resolvedRealVault) {
                return .refusedRealVault
            }
        }
        if let resolvedRealDb = Self.resolveCanonical(realMemoryDbPath) {
            if resolvedDb == resolvedRealDb || resolvedVault == resolvedRealDb {
                return .refusedRealMemoryDb
            }
        }
        guard EngineHelperCommandLineRule.isValidPath(trimmedVault),
              EngineHelperCommandLineRule.isValidPath(trimmedDb) else {
            return .invalidPath
        }
        return nil
    }
}
