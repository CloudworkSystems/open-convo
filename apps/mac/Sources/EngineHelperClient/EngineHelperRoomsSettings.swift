import Foundation
import ParticipantSupervisorCore

/// Why True Convo Test refused to start `engine-helper` in Contract v4 rooms mode
/// or refused a room folder, seat folder, or `readFirst` file path.
public enum EngineHelperRoomsSettingsRefusal: Error, Equatable, Sendable {
    /// `--rooms-dir` is unset (preserve existing v1/v2/v3 startup).
    case notSet
    /// `--rooms-dir` is set while required v4 memory or fence prerequisites are missing or invalid.
    case halfConfiguredV4
    /// A path is relative, has untrimmed whitespace/control chars, or has a symlink loop.
    case invalidPath
    /// A configured path resolves inside or overlaps real `~/.tca/*` in Test mode.
    case refusedRealTcaPath
    /// A configured path resolves inside or overlaps real `~/.dpi/*` in Test mode.
    case refusedRealDpiPath
    /// `--rooms-dir` or a `readFirst` file is itself a symbolic link.
    case refusedSymlinkStore
    /// `--rooms-dir` or a room/seat folder sits inside a cloud-synced directory.
    case refusedCloudSyncedRooms
    /// `--rooms-dir` or a room/seat folder points at a broad root (`/`, `/Users`, `/tmp`, `/private/tmp`, `/var`, home root, etc.).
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
    /// A Test-mode room key service name does not end with `.test`.
    case refusedInvalidTestKeyService

    public var plainWords: String {
        switch self {
        case .notSet:
            return "Rooms are not set up yet"
        case .halfConfiguredV4:
            return "Rooms cannot start until memory and safety-fence test folders are also configured."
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
            return "Meeting rooms cannot use the whole disk, system roots, or your home folder. Choose a dedicated subfolder."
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

    /// True when `canonicalPath` is a broad system root (`/`, `/Users`, `/tmp`, `/private/tmp`, `/var`, etc.)
    /// or equals/contains `canonicalHome`.
    public static func isBroadRoot(_ canonicalPath: String, canonicalHome: String) -> Bool {
        var normalized = canonicalPath.precomposedStringWithCanonicalMapping
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        let lower = normalized.lowercased()
        if broadSystemRoots.contains(lower) {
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

    /// Expands `otherProtectedStorePaths` with SQLite `-wal`/`-shm` and `.journal.json` sidecars.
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
        guard let memorySettings, let fenceSettings else {
            return .halfConfiguredV4
        }
        var otherStores: [String] = [
            memorySettings.vaultDir,
            memorySettings.memoryDbPath,
            fenceSettings.decisionsDir,
            fenceSettings.decisionsStorePath,
            fenceSettings.decisionsStorePath + ".journal.json",
            fenceSettings.snapshotsDir,
        ]
        if let toolHome = fenceSettings.toolHome, !toolHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            otherStores.append(toolHome)
        }
        if let logbookPath, !logbookPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            otherStores.append(logbookPath)
        }
        if let roomsRefusal = refusal(allowRealKeychain: allowRealKeychain,
                                      home: home,
                                      otherProtectedStorePaths: otherStores) {
            return roomsRefusal
        }
        // Memory & Fence settings must also be valid and non-overlapping with `--rooms-dir`.
        if memorySettings.refusal(
            allowRealKeychain: allowRealKeychain,
            realVaultDir: (home as NSString).appendingPathComponent(".tca/memory-vault"),
            realMemoryDbPath: (home as NSString).appendingPathComponent(".tca/memory.db")
        ) != nil {
            return .halfConfiguredV4
        }
        var fenceOthers: [String] = [roomsDir, memorySettings.vaultDir, memorySettings.memoryDbPath]
        if let logbookPath, !logbookPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fenceOthers.append(logbookPath)
        }
        if let fenceRefusal = fenceSettings.refusal(allowRealKeychain: allowRealKeychain,
                                                    home: home,
                                                    otherProtectedStorePaths: fenceOthers) {
            return fenceRefusal == .overlappingStores ? .overlappingStores : .halfConfiguredV4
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
        guard let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home),
              let canonicalFolder = EngineHelperMemorySettings.resolveCanonical(trimmed),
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
            guard let resolved = EngineHelperMemorySettings.resolveCanonical(roomFolder) else {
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
            guard let canonical = EngineHelperMemorySettings.resolveCanonical(trimmed) else {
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
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: canonical, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return .refusedReadFirstPath
            }
            if let canonicalRoomFolder {
                if canonical.precomposedStringWithCanonicalMapping.lowercased()
                    == canonicalRoomFolder.precomposedStringWithCanonicalMapping.lowercased()
                    || !EngineHelperMemorySettings.isSameOrInside(canonical, directory: canonicalRoomFolder) {
                    return .refusedReadFirstPath
                }
            }
            for seatFolder in canonicalSeatFolders where EngineHelperMemorySettings.isSameOrInside(canonical, directory: seatFolder) {
                return .refusedReadFirstPath
            }
        }
        return nil
    }
}
