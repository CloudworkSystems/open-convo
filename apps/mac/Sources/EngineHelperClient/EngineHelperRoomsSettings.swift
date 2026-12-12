import Darwin
import Foundation
import ParticipantSupervisorCore

/// Role of a configured helper store so companion files (`-wal`/`-shm` for SQLite databases,
/// `.journal.json` for the decisions JSON store) and on-disk file types (regular file vs. directory)
/// are validated regardless of filename extension.
public enum EngineHelperProtectedStoreRole: Equatable, Sendable {
    case sqliteDatabase
    case decisionsStore
    case directory
}

public struct EngineHelperProtectedStoreSpec: Equatable, Sendable {
    public let path: String
    public let role: EngineHelperProtectedStoreRole

    public init(path: String, role: EngineHelperProtectedStoreRole) {
        self.path = path
        self.role = role
    }
}

/// Why True Convo Test refused to start `engine-helper` in Contract v4 rooms mode
/// or refused a room folder, seat folder, or `readFirst` file path.
public enum EngineHelperRoomsSettingsRefusal: Error, Equatable, Sendable {
    /// `--rooms-dir` is unset (preserve existing v1/v2/v3 startup).
    case notSet
    /// `--rooms-dir` is set while multiple required v4 prerequisites are missing.
    case halfConfiguredV4
    /// `--rooms-dir` is set while the engine logbook (`--db`) path is missing or blank.
    case missingLogbookForV4
    /// `--rooms-dir` is set while the memory vault / memory database settings are missing or invalid.
    case missingMemoryForV4
    /// `--rooms-dir` is set while the safety-fence decisions / snapshots settings are missing or invalid.
    case missingFenceForV4
    /// A path is relative, has untrimmed whitespace/control chars, wrong on-disk type, or has a symlink loop.
    case invalidPath
    /// A configured path resolves inside or overlaps real `~/.tca/*` in Test mode.
    case refusedRealTcaPath
    /// A configured path resolves inside or overlaps real `~/.dpi/*` in Test mode.
    case refusedRealDpiPath
    /// `--rooms-dir` or a `readFirst` file is itself a symbolic link.
    case refusedSymlinkStore
    /// `--rooms-dir` or a room/seat folder sits inside a cloud-synced directory.
    case refusedCloudSyncedRooms
    /// `--rooms-dir` or a room/seat folder points at a broad root (`/`, `/Users`, `/Volumes/<drive>`, `/tmp`, `/private/tmp`, `/var`, home root, etc.).
    case refusedBroadRoomsRoot
    /// `--rooms-dir` or a room/seat folder overlaps a protected sensitive home directory (`~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config`, `~/Library/Keychains`, etc.).
    case refusedProtectedHomeDir
    /// `--rooms-dir` overlaps another protected app store (`trace.db`, `vault`, `memory.db`, `decisions`, `snapshots`, `toolHome`, or SQLite/journal sidecars).
    case overlappingStores
    /// A private seat folder overlaps the room folder or another seat's private folder (violating F1 pairwise disjointness).
    case overlappingRoomOrSeatFolders
    /// A `readFirst` path violates room containment, cross-seat isolation, protected secret filenames, or the 20-file limit.
    case refusedReadFirstPath
    /// Real key custody mode (`--keys keychain`) was requested in Test mode.
    case refusedRealKeyMode
    /// Rooms, memory, and safety-fence settings disagree on `--keys` custody mode.
    case conflictingKeysMode
    /// A Test-mode room key service name does not end with `.test`.
    case refusedInvalidTestKeyService

    public var plainWords: String {
        switch self {
        case .notSet:
            return "Rooms are not set up yet"
        case .halfConfiguredV4:
            return "Rooms cannot start until the logbook, memory, and safety-fence test settings are configured."
        case .missingLogbookForV4:
            return "Rooms cannot start until the engine logbook path is also configured."
        case .missingMemoryForV4:
            return "Rooms cannot start until the memory vault and memory database test settings are configured."
        case .missingFenceForV4:
            return "Rooms cannot start until the safety-fence decisions and snapshots test folders are configured."
        case .invalidPath:
            return "Meeting room settings are not valid — choose a dedicated test folder for rooms."
        case .refusedRealTcaPath:
            return "True Convo Test will not touch your real ~/.tca folder. Choose a separate test folder."
        case .refusedRealDpiPath:
            return "True Convo Test will not touch your real ~/.dpi folder. Choose a separate test folder."
        case .refusedSymlinkStore:
            return "Meeting room folders and read-first files cannot be symbolic links. Choose real paths."
        case .refusedCloudSyncedRooms:
            return "Meeting room files cannot be stored inside iCloud Drive or another cloud-synced folder."
        case .refusedBroadRoomsRoot:
            return "Meeting rooms cannot use the whole disk, mounted drive roots, system roots, or your home folder. Choose a dedicated subfolder."
        case .refusedProtectedHomeDir:
            return "Meeting rooms cannot use protected personal or credential folders inside your home directory."
        case .overlappingStores:
            return "The meeting rooms folder must not overlap the app's logbook, memory, approval, snapshot, or tool-settings folders."
        case .overlappingRoomOrSeatFolders:
            return "A seat's private project folder must be separate from the room folder and every other seat's private folder."
        case .refusedReadFirstPath:
            return "Read-first files must be regular non-secret files outside private seat folders (at most 20 files)."
        case .refusedRealKeyMode:
            return "True Convo Test cannot use the real Keychain key mode."
        case .conflictingKeysMode:
            return "Rooms, memory, and safety-fence settings must all use the same key storage mode."
        case .refusedInvalidTestKeyService:
            return "True Convo Test only allows test key services ending in .test."
        }
    }
}

/// Encrypted meeting rooms settings for Contract v4 (`--rooms-dir`, `--keys`, and Test-mode
/// `*.test` room key service allowlist).
///
/// Mirrors CONVO-CORE's `assertRoomsDirAllowed`, `assertRoomFolderAllowed`, and
/// `assertReadFirstFileAllowed` fail-closed guards in Swift so True Convo Test refuses
/// real `~/.tca/*`, real `~/.dpi/*`, symlinked stores, broad system roots, protected home dirs,
/// cloud-synced folders, cross-store overlaps, nested/overlapping seat folders, and non-`*.test`
/// key services before launching the helper or mutating a room.
public struct EngineHelperRoomsSettings: Equatable, Sendable {
    public static let defaultTestRoomsKeyService = "convo-core.rooms-key.test"

    public var roomsDir: String
    public var keysMode: EngineHelperKeysMode
    public var roomsKeyServiceName: String

    private static let broadSystemRoots: Set<String> = [
        "/",
        "/users",
        "/private",
        "/system",
        "/applications",
        "/library",
        "/tmp",
        "/private/tmp",
        "/var",
        "/private/var",
        "/volumes",
    ]

    private static let cloudSyncMarkers: [String] = [
        "/library/mobile documents",
        "/library/cloudstorage",
        "/dropbox",
        "/onedrive",
        "/google drive",
        "/box",
    ]

    private static let protectedHomeSubdirs: [String] = [
        ".ssh",
        ".gnupg",
        ".aws",
        ".azure",
        ".kube",
        ".docker",
        ".password-store",
        ".config",
        ".claude",
        ".claude.json",
        ".codex",
        ".gemini",
        ".grok",
        ".local/share/muse",
        "Library/Keychains",
        "Library/Cookies",
        "Library/Preferences",
        "Library/Application Support/Google/Chrome",
        "Library/Application Support/Claude",
    ]

    private static let protectedSecretFileNames: Set<String> = [
        ".env",
        ".envrc",
        ".npmrc",
        ".netrc",
        ".pypirc",
        ".pgpass",
        ".git-credentials",
        "id_rsa",
        "id_ed25519",
        "id_ecdsa",
        "id_dsa",
        "credentials",
        "credentials.json",
        "secrets.json",
        "secrets.yaml",
        "secrets.yml",
    ]

    private static let protectedSecretExtensions: Set<String> = [
        "pem",
        "key",
        "p12",
        "pfx",
        "keystore",
        "jks",
        "kdbx",
        "keychain",
        "keychain-db",
        "mobileprovision",
    ]

    public init(roomsDir: String,
                keysMode: EngineHelperKeysMode = .testKeychain,
                roomsKeyServiceName: String = EngineHelperRoomsSettings.defaultTestRoomsKeyService) {
        self.roomsDir = roomsDir
        self.keysMode = keysMode
        self.roomsKeyServiceName = roomsKeyServiceName
    }

    /// True when `path` sits inside a known cloud-synced folder (iCloud Drive, CloudStorage,
    /// Dropbox, OneDrive, Google Drive, or Box).
    public static func isCloudSyncedPath(_ path: String) -> Bool {
        let collapsed = path.replacingOccurrences(of: "/+", with: "/", options: .regularExpression)
        let normalized = collapsed.precomposedStringWithCanonicalMapping.lowercased()
        return cloudSyncMarkers.contains { marker in
            normalized.contains(marker + "/") || normalized.hasSuffix(marker)
        }
    }

    /// True when `path` overlaps real `<home>/.dpi` in either direction (including symlinked `~/.dpi`
    /// targets and macOS APFS case variants).
    public static func overlapsRealDpi(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        guard let canonicalCandidate = EngineHelperMemorySettings.resolveCanonical(path),
              let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home) else {
            return true
        }
        var roots: [String] = [
            home + "/.dpi",
            canonicalHome + "/.dpi",
        ]
        if let resolvedDpi = EngineHelperMemorySettings.resolveCanonical(canonicalHome + "/.dpi") {
            roots.append(resolvedDpi)
        }
        return roots.contains { root in
            EngineHelperFenceSettings.pathsOverlap(path, root)
                || EngineHelperFenceSettings.pathsOverlap(canonicalCandidate, root)
        }
    }

    /// True when `canonicalPath` is a broad system root (`/`, `/Users`, `/Volumes`, `/Volumes/<drive>`,
    /// `/tmp`, `/private/tmp`, `/var`, any mounted volume root) or equals/contains `canonicalHome`.
    /// Project subfolders on external drives (e.g. `/Volumes/ExternalDisk/my-project`) remain allowed.
    public static func isBroadRoot(_ canonicalPath: String, canonicalHome: String) -> Bool {
        var normalized = canonicalPath.precomposedStringWithCanonicalMapping
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        let lower = normalized.lowercased()
        if broadSystemRoots.contains(lower) {
            return true
        }
        if lower.hasPrefix("/volumes/") {
            let tail = lower.dropFirst("/volumes/".count)
            if !tail.isEmpty && !tail.contains("/") {
                return true
            }
        }
        if FileManager.default.fileExists(atPath: normalized),
           let values = try? URL(fileURLWithPath: normalized).resourceValues(forKeys: [.isVolumeKey]),
           values.isVolume == true {
            return true
        }
        return EngineHelperMemorySettings.isSameOrInside(canonicalHome, directory: normalized)
    }

    /// True when `candidate` overlaps a sensitive protected home folder (`~/.ssh`, `~/.gnupg`, `~/.aws`,
    /// `~/.config`, `~/Library/Keychains`, real provider sign-in dirs, etc.).
    public static func overlapsProtectedHomeDir(_ candidate: String, home: String = NSHomeDirectory()) -> Bool {
        guard let resolvedCand = EngineHelperMemorySettings.resolveCanonical(candidate) else { return true }
        let resolvedHome = EngineHelperMemorySettings.resolveCanonical(home)
            ?? URL(fileURLWithPath: home).standardizedFileURL.path
        let rawHome = URL(fileURLWithPath: home).standardizedFileURL.path
        let rawCand = URL(fileURLWithPath: candidate).standardizedFileURL.path
        var roots: Set<String> = []
        for h in [rawHome, resolvedHome] {
            for sub in protectedHomeSubdirs {
                let rawTarget = (h as NSString).appendingPathComponent(sub)
                roots.insert(URL(fileURLWithPath: rawTarget).standardizedFileURL.path)
                if let resolvedTarget = EngineHelperMemorySettings.resolveCanonical(rawTarget) {
                    roots.insert(resolvedTarget)
                }
            }
        }
        for root in roots {
            if EngineHelperFenceSettings.pathsOverlap(rawCand, root)
                || EngineHelperFenceSettings.pathsOverlap(resolvedCand, root) {
                return true
            }
        }
        return false
    }

    /// True when a file's basename matches `PROTECTED_NAMES` from the engine fence profile
    /// (`.env`, `.env.*`, `*.env`, `.envrc`, `*.pem`, `*.key`, `*.kdbx`, `id_rsa*`, `id_ed25519*`,
    /// `*.keychain`, `*.keychain-db`, `secrets.*`, `service-account*.json`, `*.mobileprovision`, etc.).
    public static func isProtectedSecretFileName(_ path: String) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
        if protectedSecretFileNames.contains(name)
            || name.hasPrefix(".env.")
            || name.hasSuffix(".env")
            || name.hasPrefix("id_rsa.")
            || name.hasPrefix("id_ed25519.")
            || (name.hasPrefix("service-account") && name.hasSuffix(".json")) {
            return true
        }
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        return protectedSecretExtensions.contains(ext)
    }

    /// Expands role-typed store paths with their exact on-disk companion files regardless of
    /// filename extension (`-wal`/`-shm` for SQLite databases, `.journal.json` for decisions stores).
    public static func expandedProtectedStoreGroups(_ specs: [EngineHelperProtectedStoreSpec]) -> [[String]]? {
        var groups: [[String]] = []
        for spec in specs {
            let trimmed = spec.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let canonical = EngineHelperMemorySettings.resolveCanonical(trimmed) else { return nil }
            switch spec.role {
            case .sqliteDatabase:
                groups.append([canonical, canonical + "-wal", canonical + "-shm"])
            case .decisionsStore:
                groups.append([canonical, canonical + ".journal.json"])
            case .directory:
                groups.append([canonical])
            }
        }
        return groups
    }

    /// Expands untyped `otherProtectedStorePaths` with SQLite `-wal`/`-shm` and `.journal.json` sidecars.
    public static func expandedOtherProtectedStorePaths(_ paths: [String]) -> [String]? {
        var expanded: [String] = []
        for raw in paths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let canonical = EngineHelperMemorySettings.resolveCanonical(trimmed) else { return nil }
            expanded.append(canonical)
            let lower = canonical.lowercased()
            if lower.hasSuffix(".db") || lower.hasSuffix(".sqlite") || lower.hasSuffix(".sqlite3") {
                expanded.append(canonical + "-wal")
                expanded.append(canonical + "-shm")
            } else if lower.hasSuffix(".json") {
                expanded.append(canonical + ".journal.json")
            }
        }
        return expanded
    }

    /// Returns all canonical protected store paths including `--rooms-dir` and role-derived companion
    /// files (`-wal`/`-shm` for `memoryDbPath` and `logbookPath`, `.journal.json` for `decisionsStorePath`)
    /// regardless of filename extension, so Seatbelt `protectedDirs` and overlap guards stay complete.
    /// Intentionally excludes `fenceSettings.toolHome`: a fenced worker's own isolated tool settings
    /// folder stays writable for that worker (and disjoint from stores via `validateCumulativeV4Startup`),
    /// never placed in the launcher's required deny list.
    public func requiredProtectedStorePaths(memorySettings: EngineHelperMemorySettings,
                                            fenceSettings: EngineHelperFenceSettings,
                                            logbookPath: String,
                                            otherProtectedStorePaths: [String] = []) -> [String]? {
        let trimmedRooms = roomsDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLogbook = logbookPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRooms.isEmpty, !trimmedLogbook.isEmpty else { return nil }
        let specs: [EngineHelperProtectedStoreSpec] = [
            EngineHelperProtectedStoreSpec(path: trimmedRooms, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.vaultDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.memoryDbPath, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: trimmedLogbook, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsStorePath, role: .decisionsStore),
            EngineHelperProtectedStoreSpec(path: fenceSettings.snapshotsDir, role: .directory),
        ]
        guard let groups = Self.expandedProtectedStoreGroups(specs),
              let expandedOthers = Self.expandedOtherProtectedStorePaths(otherProtectedStorePaths) else {
            return nil
        }
        return groups.flatMap { $0 } + expandedOthers
    }

    /// Returns all canonical protected store paths including `--rooms-dir` itself so Seatbelt
    /// `requiredProtectedStorePaths` and sibling settings guards keep `--rooms-dir` denied to workers.
    public func requiredProtectedStorePaths(otherProtectedStorePaths: [String] = []) -> [String]? {
        let trimmed = roomsDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let canonicalRooms = EngineHelperMemorySettings.resolveCanonical(trimmed),
              let expandedOthers = Self.expandedOtherProtectedStorePaths(otherProtectedStorePaths) else {
            return nil
        }
        return [canonicalRooms] + expandedOthers
    }

    /// Case-sensitive canonical path containment check for positive access grants (F3).
    /// On case-sensitive APFS volumes, `Project` and `project` are distinct directories;
    /// using actual resolved filesystem ancestry avoids false grants across sibling dirs.
    static func isStrictlyInsideExact(_ canonicalPath: String, directory canonicalDir: String) -> Bool {
        let p = canonicalPath.precomposedStringWithCanonicalMapping
        let d = canonicalDir.precomposedStringWithCanonicalMapping
        let prefix = d == "/" ? "/" : (d.hasSuffix("/") ? d : d + "/")
        return p.hasPrefix(prefix) && p.count > prefix.count
    }

    /// Resolves an existing path via Darwin `realpath` so on-disk canonical casing is exact.
    private static func exactRealpath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Validates a single configured store path against Test isolation, broad roots, symlinks,
    /// cloud sync, protected home directories, and existing on-disk file type (directory vs. regular file;
    /// missing paths remain valid for first-run creation).
    private static func validateConfiguredStorePath(_ spec: EngineHelperProtectedStoreSpec,
                                                    allowRealKeychain: Bool,
                                                    home: String,
                                                    canonicalHome: String) -> EngineHelperRoomsSettingsRefusal? {
        let raw = spec.path
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, raw == trimmed, EngineHelperCommandLineRule.isValidPath(raw) else {
            return .invalidPath
        }
        if EngineHelperFenceSettings.isLeafSymlink(trimmed) {
            return .refusedSymlinkStore
        }
        var existingStat = stat()
        if lstat(trimmed, &existingStat) == 0 {
            let mode = existingStat.st_mode & S_IFMT
            if mode == S_IFLNK {
                return .refusedSymlinkStore
            }
            switch spec.role {
            case .directory:
                if mode != S_IFDIR { return .invalidPath }
            case .sqliteDatabase, .decisionsStore:
                if mode != S_IFREG { return .invalidPath }
            }
        } else if errno != ENOENT {
            // ENOTDIR (ancestor is a regular file), ELOOP, ENAMETOOLONG, EACCES, etc.
            return .invalidPath
        }
        guard let canonical = EngineHelperMemorySettings.resolveCanonical(trimmed) else {
            return .invalidPath
        }
        if Self.isBroadRoot(canonical, canonicalHome: canonicalHome) {
            return .refusedBroadRoomsRoot
        }
        if !allowRealKeychain && EngineHelperFenceSettings.overlapsRealTca(trimmed, home: home) {
            return .refusedRealTcaPath
        }
        if !allowRealKeychain && Self.overlapsRealDpi(trimmed, home: home) {
            return .refusedRealDpiPath
        }
        if Self.isCloudSyncedPath(trimmed) || Self.isCloudSyncedPath(canonical) {
            return .refusedCloudSyncedRooms
        }
        if Self.overlapsProtectedHomeDir(trimmed, home: home)
            || Self.overlapsProtectedHomeDir(canonical, home: home) {
            return .refusedProtectedHomeDir
        }
        return nil
    }

    /// Returns `nil` when Contract v4 rooms settings are valid and safe; otherwise the refusal reason.
    /// Empty `roomsDir` returns `.notSet` ONLY after rejecting disallowed Test-mode key settings.
    public func refusal(allowRealKeychain: Bool = false,
                        home: String = NSHomeDirectory(),
                        otherProtectedStorePaths: [String] = []) -> EngineHelperRoomsSettingsRefusal? {
        if !allowRealKeychain && keysMode == .keychain {
            return .refusedRealKeyMode
        }
        if !allowRealKeychain && !EngineHelperFenceSettings.isValidTestKeyService(roomsKeyServiceName) {
            return .refusedInvalidTestKeyService
        }

        let trimmed = roomsDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .notSet
        }
        guard roomsDir == trimmed, EngineHelperCommandLineRule.isValidPath(roomsDir) else {
            return .invalidPath
        }
        if EngineHelperFenceSettings.isLeafSymlink(trimmed) {
            return .refusedSymlinkStore
        }
        var roomsStat = stat()
        if lstat(trimmed, &roomsStat) == 0 {
            let mode = roomsStat.st_mode & S_IFMT
            if mode == S_IFLNK { return .refusedSymlinkStore }
            if mode != S_IFDIR { return .invalidPath }
        } else if errno != ENOENT {
            return .invalidPath
        }
        guard let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home),
              let canonicalRooms = EngineHelperMemorySettings.resolveCanonical(trimmed) else {
            return .invalidPath
        }
        if Self.isBroadRoot(canonicalRooms, canonicalHome: canonicalHome) {
            return .refusedBroadRoomsRoot
        }
        if !allowRealKeychain && EngineHelperFenceSettings.overlapsRealTca(trimmed, home: home) {
            return .refusedRealTcaPath
        }
        if !allowRealKeychain && Self.overlapsRealDpi(trimmed, home: home) {
            return .refusedRealDpiPath
        }
        if Self.isCloudSyncedPath(trimmed) || Self.isCloudSyncedPath(canonicalRooms) {
            return .refusedCloudSyncedRooms
        }
        if Self.overlapsProtectedHomeDir(trimmed, home: home)
            || Self.overlapsProtectedHomeDir(canonicalRooms, home: home) {
            return .refusedProtectedHomeDir
        }
        guard let expandedOthers = Self.expandedOtherProtectedStorePaths(otherProtectedStorePaths) else {
            return .invalidPath
        }
        for other in expandedOthers where EngineHelperFenceSettings.pathsOverlap(canonicalRooms, other) {
            return .overlappingStores
        }
        return nil
    }

    /// Cumulative Contract v4 startup check (F7):
    /// - When `--rooms-dir` is empty (`.notSet`), returns `.notSet` so `EngineHelperConnection.startInOrder`
    ///   preserves its exact existing v1 / v2 / v3 startup mode.
    /// - When `--rooms-dir` IS configured, verifies that Contract v2 memory settings and Contract v3
    ///   fence settings are ALSO valid and mutually non-overlapping with `--rooms-dir`, failing closed
    ///   with `.halfConfiguredV4` instead of silently downgrading.
    public func validateCumulativeV4Startup(memorySettings: EngineHelperMemorySettings?,
                                            fenceSettings: EngineHelperFenceSettings?,
                                            logbookPath: String? = nil,
                                            allowRealKeychain: Bool = false,
                                            home: String = NSHomeDirectory()) -> EngineHelperRoomsSettingsRefusal? {
        let trimmed = roomsDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if !allowRealKeychain && keysMode == .keychain {
                return .refusedRealKeyMode
            }
            if !allowRealKeychain && !EngineHelperFenceSettings.isValidTestKeyService(roomsKeyServiceName) {
                return .refusedInvalidTestKeyService
            }
            return .notSet
        }
        let missingLogbook = (logbookPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let missingMemory = (memorySettings == nil)
        let missingFence = (fenceSettings == nil)
        let missingCount = (missingLogbook ? 1 : 0) + (missingMemory ? 1 : 0) + (missingFence ? 1 : 0)
        if missingCount > 1 {
            return .halfConfiguredV4
        }
        if missingLogbook {
            return .missingLogbookForV4
        }
        guard let memorySettings else {
            return .missingMemoryForV4
        }
        guard let fenceSettings else {
            return .missingFenceForV4
        }
        guard let logbookPath else {
            return .missingLogbookForV4
        }
        guard let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home) else {
            return .invalidPath
        }
        // Build role-typed store specs covering every configured v4 store so companion files
        // (`-wal`/`-shm` for SQLite DBs, `.journal.json` for decisions store) and existing
        // on-disk file types are validated regardless of filename extension.
        var storeSpecs: [EngineHelperProtectedStoreSpec] = [
            EngineHelperProtectedStoreSpec(path: roomsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.vaultDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.memoryDbPath, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: logbookPath, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsStorePath, role: .decisionsStore),
            EngineHelperProtectedStoreSpec(path: fenceSettings.snapshotsDir, role: .directory),
        ]
        if let toolHome = fenceSettings.toolHome, !toolHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            storeSpecs.append(EngineHelperProtectedStoreSpec(path: toolHome, role: .directory))
        }

        // First validate roomsDir own rules (keysMode, service name, etc.).
        if let roomsRefusal = refusal(allowRealKeychain: allowRealKeychain,
                                      home: home,
                                      otherProtectedStorePaths: []) {
            return roomsRefusal
        }
        // The helper takes a single `--keys` flag: all v4 stores must agree on one custody mode.
        if memorySettings.keysMode != keysMode || fenceSettings.keysMode != keysMode {
            return .conflictingKeysMode
        }
        // Memory & Fence settings must also satisfy their own guards.
        if memorySettings.refusal(
            allowRealKeychain: allowRealKeychain,
            realVaultDir: (home as NSString).appendingPathComponent(".tca/memory-vault"),
            realMemoryDbPath: (home as NSString).appendingPathComponent(".tca/memory.db")
        ) != nil {
            return .missingMemoryForV4
        }
        if let fenceRefusal = fenceSettings.refusal(allowRealKeychain: allowRealKeychain,
                                                    home: home,
                                                    otherProtectedStorePaths: []) {
            return (fenceRefusal == .overlappingStores || fenceRefusal == .overlappingDecisionStores)
                ? .overlappingStores
                : .missingFenceForV4
        }

        // F4 & F2: Apply full Test isolation, file-type, and safety checks (both ~/.tca and ~/.dpi,
        // broad roots, symlinks, cloud sync, protected home dirs, directory vs. file) to EVERY store.
        for spec in storeSpecs {
            if let storeRefusal = Self.validateConfiguredStorePath(spec,
                                                                   allowRealKeychain: allowRealKeychain,
                                                                   home: home,
                                                                   canonicalHome: canonicalHome) {
                return storeRefusal
            }
        }

        // F5 + F6: Check EVERY pair of configured stores (including role-derived companion files)
        // for overlaps — catching e.g. logbookPath == memoryDbPath or extensionless DB WAL overlap.
        guard let groups = Self.expandedProtectedStoreGroups(storeSpecs) else {
            return .invalidPath
        }
        for i in 0..<groups.count {
            for j in (i + 1)..<groups.count {
                for pathA in groups[i] {
                    for pathB in groups[j] where EngineHelperFenceSettings.pathsOverlap(pathA, pathB) {
                        return .overlappingStores
                    }
                }
            }
        }
        return nil
    }

    /// Validates a room folder or per-seat private folder against Test isolation, store overlaps,
    /// broad roots, cloud sync, protected home dirs, and F1 pairwise disjointness with other folders.
    public func validateRoomOrSeatFolder(_ folder: String,
                                         existingRoomFolder: String? = nil,
                                         existingSeatFolders: [String] = [],
                                         allowRealKeychain: Bool = false,
                                         home: String = NSHomeDirectory(),
                                         otherProtectedStorePaths: [String] = []) -> EngineHelperRoomsSettingsRefusal? {
        if let base = refusal(allowRealKeychain: allowRealKeychain,
                              home: home,
                              otherProtectedStorePaths: otherProtectedStorePaths) {
            return base
        }
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, folder == trimmed, EngineHelperCommandLineRule.isValidPath(folder) else {
            return .invalidPath
        }
        if EngineHelperFenceSettings.isLeafSymlink(trimmed) {
            return .refusedSymlinkStore
        }
        // F7: Room and seat attachments must exist on disk as real non-symlink directories.
        var folderStat = stat()
        guard lstat(trimmed, &folderStat) == 0 else {
            return .invalidPath
        }
        if (folderStat.st_mode & S_IFMT) == S_IFLNK {
            return .refusedSymlinkStore
        }
        guard (folderStat.st_mode & S_IFMT) == S_IFDIR else {
            return .invalidPath
        }
        guard let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home),
              let canonicalFolder = Self.exactRealpath(trimmed) ?? EngineHelperMemorySettings.resolveCanonical(trimmed),
              let protectedStores = requiredProtectedStorePaths(otherProtectedStorePaths: otherProtectedStorePaths) else {
            return .invalidPath
        }
        if Self.isBroadRoot(canonicalFolder, canonicalHome: canonicalHome) {
            return .refusedBroadRoomsRoot
        }
        if !allowRealKeychain && EngineHelperFenceSettings.overlapsRealTca(trimmed, home: home) {
            return .refusedRealTcaPath
        }
        if !allowRealKeychain && Self.overlapsRealDpi(trimmed, home: home) {
            return .refusedRealDpiPath
        }
        if Self.isCloudSyncedPath(trimmed) || Self.isCloudSyncedPath(canonicalFolder) {
            return .refusedCloudSyncedRooms
        }
        if Self.overlapsProtectedHomeDir(trimmed, home: home)
            || Self.overlapsProtectedHomeDir(canonicalFolder, home: home) {
            return .refusedProtectedHomeDir
        }
        for store in protectedStores where EngineHelperFenceSettings.pathsOverlap(canonicalFolder, store) {
            return .overlappingStores
        }
        if let roomFolder = existingRoomFolder {
            guard let canonicalRoom = EngineHelperMemorySettings.resolveCanonical(roomFolder) else {
                return .invalidPath
            }
            if EngineHelperFenceSettings.pathsOverlap(canonicalFolder, canonicalRoom) {
                return .overlappingRoomOrSeatFolders
            }
        }
        for seatFolder in existingSeatFolders {
            guard let canonicalSeat = EngineHelperMemorySettings.resolveCanonical(seatFolder) else {
                return .invalidPath
            }
            if EngineHelperFenceSettings.pathsOverlap(canonicalFolder, canonicalSeat) {
                return .overlappingRoomOrSeatFolders
            }
        }
        return nil
    }

    /// Validates a `rooms.readFirst.set` file list (max 20 files, non-symlink, non-secret filename,
    /// contained inside `roomFolder` when attached, never inside any private `seatFolders` or stores).
    public func validateReadFirstFiles(_ files: [String],
                                       roomFolder: String? = nil,
                                       seatFolders: [String] = [],
                                       allowRealKeychain: Bool = false,
                                       home: String = NSHomeDirectory(),
                                       otherProtectedStorePaths: [String] = []) -> EngineHelperRoomsSettingsRefusal? {
        if let base = refusal(allowRealKeychain: allowRealKeychain,
                              home: home,
                              otherProtectedStorePaths: otherProtectedStorePaths) {
            return base
        }
        guard files.count <= EngineHelperContractV4.maxReadFirstFiles else {
            return .refusedReadFirstPath
        }
        guard let protectedStores = requiredProtectedStorePaths(otherProtectedStorePaths: otherProtectedStorePaths) else {
            return .invalidPath
        }
        let canonicalRoomFolder: String?
        if let roomFolder {
            var roomStat = stat()
            guard lstat(roomFolder, &roomStat) == 0,
                  (roomStat.st_mode & S_IFMT) == S_IFDIR,
                  let resolved = Self.exactRealpath(roomFolder) else {
                return .invalidPath
            }
            canonicalRoomFolder = resolved
        } else {
            canonicalRoomFolder = nil
        }
        var canonicalSeatFolders: [String] = []
        for sf in seatFolders {
            guard let resolved = EngineHelperMemorySettings.resolveCanonical(sf) else { return .invalidPath }
            canonicalSeatFolders.append(resolved)
        }

        for raw in files {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, raw == trimmed, EngineHelperCommandLineRule.isValidPath(raw) else {
                return .refusedReadFirstPath
            }
            if EngineHelperFenceSettings.isLeafSymlink(trimmed) {
                return .refusedSymlinkStore
            }
            // F7: Every readFirst brief must exist on disk as a regular non-symlink file.
            var entryStat = stat()
            guard lstat(trimmed, &entryStat) == 0 else {
                return .refusedReadFirstPath
            }
            if (entryStat.st_mode & S_IFMT) == S_IFLNK {
                return .refusedSymlinkStore
            }
            guard (entryStat.st_mode & S_IFMT) == S_IFREG,
                  let canonical = Self.exactRealpath(trimmed) else {
                return .refusedReadFirstPath
            }
            if Self.isProtectedSecretFileName(trimmed) || Self.isProtectedSecretFileName(canonical) {
                return .refusedReadFirstPath
            }
            if !allowRealKeychain && EngineHelperFenceSettings.overlapsRealTca(trimmed, home: home) {
                return .refusedRealTcaPath
            }
            if !allowRealKeychain && Self.overlapsRealDpi(trimmed, home: home) {
                return .refusedRealDpiPath
            }
            if Self.overlapsProtectedHomeDir(trimmed, home: home)
                || Self.overlapsProtectedHomeDir(canonical, home: home) {
                return .refusedProtectedHomeDir
            }
            for store in protectedStores where EngineHelperFenceSettings.pathsOverlap(canonical, store) {
                return .overlappingStores
            }
            // F3: Positive containment grant uses case-sensitive actual filesystem ancestry
            // (so sibling `Project` vs `project` on case-sensitive APFS never cross-grant).
            if let canonicalRoomFolder,
               !Self.isStrictlyInsideExact(canonical, directory: canonicalRoomFolder) {
                return .refusedReadFirstPath
            }
            // Exclusions stay conservative (case-insensitive) to deny any overlap with private seat folders.
            for seatFolder in canonicalSeatFolders where EngineHelperMemorySettings.isSameOrInside(canonical, directory: seatFolder) {
                return .refusedReadFirstPath
            }
        }
        return nil
    }
}
