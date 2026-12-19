import Darwin
import Foundation
import ParticipantSupervisorCore

/// Why True Convo Test refused to start `engine-helper` in Contract v5 factory mode.
public enum EngineHelperFactorySettingsRefusal: Error, Equatable, Sendable {
    /// `--factory-dir` is unset (preserve existing v1/v2/v3/v4 startup).
    case notSet
    /// `--factory-dir` is set while multiple required v5 prerequisites are missing.
    case halfConfiguredV5
    /// `--factory-dir` is set while the engine logbook (`--db`) path is missing or blank.
    case missingLogbookForV5
    /// `--factory-dir` is set while memory settings are missing or invalid.
    case missingMemoryForV5
    /// `--factory-dir` is set while safety-fence decisions / snapshots settings are missing or invalid.
    case missingFenceForV5
    /// `--factory-dir` is set while meeting-rooms settings are missing or invalid.
    case missingRoomsForV5
    /// A path is relative, has untrimmed whitespace/control chars, wrong on-disk type, or has a symlink loop.
    case invalidPath
    /// A configured path resolves inside or overlaps real `~/.tca/*` in Test mode.
    case refusedRealTcaPath
    /// A configured path resolves inside or overlaps real `~/.dpi/*` in Test mode.
    case refusedRealDpiPath
    /// `--factory-dir` is itself a symbolic link.
    case refusedSymlinkStore
    /// `--factory-dir` sits inside a cloud-synced directory.
    case refusedCloudSyncedFactory
    /// `--factory-dir` points at a broad system or mounted volume root, or contains home.
    case refusedBroadFactoryRoot
    /// `--factory-dir` overlaps a sensitive protected home directory.
    case refusedProtectedHomeDir
    /// `--factory-dir` overlaps another protected app store (`trace.db`, `vault`, `memory.db`,
    /// `decisions`, `snapshots`, `rooms`, `toolHome`, coordination folder, or SQLite/journal sidecars).
    case overlappingStores
    /// An earlier store (`logbook`, `memory`, `safety-fence`, or `rooms`) failed its own check.
    case earlierStoreInvalid(EngineHelperRoomsSettingsRefusal)
    /// Real key custody mode (`--keys keychain`) was requested in Test mode.
    case refusedRealKeyMode
    /// Factory, rooms, memory, and safety-fence settings disagree on `--keys` custody mode.
    case conflictingKeysMode
    /// A Test-mode factory key service name does not end with `.test`.
    case refusedInvalidTestKeyService

    public var plainWords: String {
        switch self {
        case .notSet:
            return "Building from a room isn't turned on here. Nothing was started."
        case .halfConfiguredV5:
            return "Builds cannot start until the logbook, memory, safety-fence, and rooms test settings are configured."
        case .missingLogbookForV5:
            return "Builds cannot start until the engine logbook path is also configured."
        case .missingMemoryForV5:
            return "Builds cannot start until the memory vault and memory database test settings are configured."
        case .missingFenceForV5:
            return "Builds cannot start until the safety-fence decisions and snapshots test folders are configured."
        case .missingRoomsForV5:
            return "Builds cannot start until the meeting rooms test folder is configured."
        case .invalidPath:
            return "Build safe settings are not valid. Choose a dedicated test folder for builds."
        case .refusedRealTcaPath:
            return "True Convo Test will not touch your real ~/.tca folder. Choose a separate test folder."
        case .refusedRealDpiPath:
            return "True Convo Test will not touch your real ~/.dpi folder. Choose a separate test folder."
        case .refusedSymlinkStore:
            return "The build safe folder cannot be a symbolic link. Choose a real folder."
        case .refusedCloudSyncedFactory:
            return "Build safe files cannot be stored inside iCloud Drive or another cloud-synced folder."
        case .refusedBroadFactoryRoot:
            return "The build safe cannot use the whole disk, mounted drive roots, system roots, or your home folder. Choose a dedicated subfolder."
        case .refusedProtectedHomeDir:
            return "The build safe cannot use protected personal or credential folders inside your home directory."
        case .overlappingStores:
            return "The build safe folder must not overlap the app's logbook, memory, approval, snapshot, rooms, or tool-settings folders."
        case .earlierStoreInvalid(let refusal):
            return refusal.plainWords
        case .refusedRealKeyMode:
            return "True Convo Test cannot use the real Keychain key mode."
        case .conflictingKeysMode:
            return "Build, rooms, memory, and safety-fence settings must all use the same key storage mode."
        case .refusedInvalidTestKeyService:
            return "True Convo Test only allows test key services ending in .test."
        }
    }
}

/// Encrypted build-store settings for Contract v5 (`--factory-dir`, `--keys`, and Test-mode
/// `*.test` factory key service allowlist), reusing `EngineHelperRoomsSettings`,
/// `EngineHelperFenceSettings`, and `EngineHelperMemorySettings` path/key guards.
public struct EngineHelperFactorySettings: Equatable, Sendable {
    public static let defaultFactoryKeyService = "convo-core.factory-key"
    public static let defaultTestFactoryKeyService = "convo-core.factory-key.test"

    public var factoryDir: String
    public var keysMode: EngineHelperKeysMode
    public var factoryKeyServiceName: String

    public init(factoryDir: String,
                keysMode: EngineHelperKeysMode = .testKeychain,
                factoryKeyServiceName: String = EngineHelperFactorySettings.defaultTestFactoryKeyService) {
        self.factoryDir = factoryDir
        self.keysMode = keysMode
        self.factoryKeyServiceName = factoryKeyServiceName
    }

    private func isEnforcingTestMode(allowRealKeychain: Bool) -> Bool {
        !allowRealKeychain || keysMode == .testKeychain
    }

    /// Returns the shared cross-store build coordination folder named by `CONVO-CORE`.
    public static func sharedCoordinationDir(home: String = NSHomeDirectory(),
                                             testMode: Bool = true) -> String? {
        guard let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home) else {
            return nil
        }
        let name = testMode ? ".convo-core-factory-coord-test" : ".convo-core-factory-coord"
        return (canonicalHome as NSString).appendingPathComponent(name)
    }

    private static func coordinationDirsForOverlapCheck(home: String) -> [String] {
        var dirs: [String] = []
        var seen = Set<String>()
        let names = [".convo-core-factory-coord", ".convo-core-factory-coord-test"]
        for base in [home, EngineHelperMemorySettings.resolveCanonical(home)] {
            guard let base else { continue }
            for name in names {
                let candidate = (base as NSString).appendingPathComponent(name)
                if seen.insert(candidate).inserted {
                    dirs.append(candidate)
                }
                if let resolved = EngineHelperMemorySettings.resolveCanonical(candidate),
                   seen.insert(resolved).inserted {
                    dirs.append(resolved)
                }
            }
        }
        return dirs
    }

    /// Strict Contract v5 expansion: returns `nil` if ANY required store path is empty,
    /// untrimmed, or unresolvable, and includes SQLite `-journal` alongside `-wal`/`-shm`.
    private static func expandedRequiredV5StoreGroups(_ specs: [EngineHelperProtectedStoreSpec]) -> [[String]]? {
        var groups: [[String]] = []
        for spec in specs {
            let trimmed = spec.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, spec.path == trimmed,
                  let canonical = EngineHelperMemorySettings.resolveCanonical(trimmed) else {
                return nil
            }
            switch spec.role {
            case .sqliteDatabase:
                groups.append([canonical, canonical + "-wal", canonical + "-shm", canonical + "-journal"])
            case .decisionsStore:
                groups.append([canonical, canonical + ".journal.json"])
            case .directory:
                groups.append([canonical])
            }
        }
        return groups
    }

    private static func expandedOtherProtectedStorePathsV5(_ paths: [String]) -> [String]? {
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
                expanded.append(canonical + "-journal")
            } else if lower.hasSuffix(".json") {
                expanded.append(canonical + ".journal.json")
            }
        }
        return expanded
    }

    /// Returns all canonical protected store paths including `--factory-dir`, its lock and
    /// reservation metadata, the shared coordination folder and files, and companion
    /// SQLite/journal sidecars (`-wal`, `-shm`, `-journal`, `.journal.json`) for all earlier
    /// stores so Seatbelt `protectedDirs` and overlap guards stay complete. Intentionally
    /// excludes `fenceSettings.toolHome`.
    public func requiredProtectedStorePaths(memorySettings: EngineHelperMemorySettings,
                                            fenceSettings: EngineHelperFenceSettings,
                                            roomsSettings: EngineHelperRoomsSettings,
                                            logbookPath: String,
                                            allowRealKeychain: Bool = false,
                                            home: String = NSHomeDirectory(),
                                            otherProtectedStorePaths: [String] = []) -> [String]? {
        let enforceTestMode = isEnforcingTestMode(allowRealKeychain: allowRealKeychain)
        let specs: [EngineHelperProtectedStoreSpec] = [
            EngineHelperProtectedStoreSpec(path: factoryDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: roomsSettings.roomsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.vaultDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.memoryDbPath, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: logbookPath, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsStorePath, role: .decisionsStore),
            EngineHelperProtectedStoreSpec(path: fenceSettings.snapshotsDir, role: .directory),
        ]
        guard let groups = Self.expandedRequiredV5StoreGroups(specs),
              let canonicalFactory = groups.first?.first,
              let sharedDir = Self.sharedCoordinationDir(home: home, testMode: enforceTestMode),
              let expandedOthers = Self.expandedOtherProtectedStorePathsV5(otherProtectedStorePaths) else {
            return nil
        }
        let factoryFiles = [
            (canonicalFactory as NSString).appendingPathComponent("factory.lock"),
            (canonicalFactory as NSString).appendingPathComponent("_reservations.sealed"),
        ]
        let coordFiles = [
            sharedDir,
            (sharedDir as NSString).appendingPathComponent("active-job.lock"),
            (sharedDir as NSString).appendingPathComponent("coordination.lock"),
            (sharedDir as NSString).appendingPathComponent("reservations.json"),
            (sharedDir as NSString).appendingPathComponent("external-holds.json"),
        ]
        var result: [String] = []
        var seen = Set<String>()
        for path in groups.flatMap({ $0 }) + factoryFiles + coordFiles + expandedOthers {
            if seen.insert(path).inserted {
                result.append(path)
            }
        }
        return result
    }

    /// Validates `--factory-dir` and `--keys` independently against Test isolation, symlinks,
    /// broad roots, cloud sync, protected home directories, shared coordination folders,
    /// and optional other protected paths.
    public func refusal(allowRealKeychain: Bool = false,
                        home: String = NSHomeDirectory(),
                        otherProtectedStorePaths: [String] = []) -> EngineHelperFactorySettingsRefusal? {
        let enforceTestMode = isEnforcingTestMode(allowRealKeychain: allowRealKeychain)
        if enforceTestMode && keysMode == .keychain {
            return .refusedRealKeyMode
        }
        if enforceTestMode && !EngineHelperFenceSettings.isValidTestKeyService(factoryKeyServiceName) {
            return .refusedInvalidTestKeyService
        }

        let trimmed = factoryDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .notSet
        }
        guard factoryDir == trimmed, EngineHelperCommandLineRule.isValidPath(factoryDir) else {
            return .invalidPath
        }
        if EngineHelperFenceSettings.isLeafSymlink(trimmed) {
            return .refusedSymlinkStore
        }
        var st = stat()
        if lstat(trimmed, &st) == 0 {
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK { return .refusedSymlinkStore }
            if mode != S_IFDIR { return .invalidPath }
        } else if errno != ENOENT {
            return .invalidPath
        }
        guard let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home),
              let canonicalFactory = EngineHelperMemorySettings.resolveCanonical(trimmed) else {
            return .invalidPath
        }
        if EngineHelperRoomsSettings.isBroadRoot(canonicalFactory, canonicalHome: canonicalHome) {
            return .refusedBroadFactoryRoot
        }
        if enforceTestMode && EngineHelperFenceSettings.overlapsRealTca(trimmed, home: home) {
            return .refusedRealTcaPath
        }
        if enforceTestMode && EngineHelperRoomsSettings.overlapsRealDpi(trimmed, home: home) {
            return .refusedRealDpiPath
        }
        if EngineHelperRoomsSettings.isCloudSyncedPath(trimmed) || EngineHelperRoomsSettings.isCloudSyncedPath(canonicalFactory) {
            return .refusedCloudSyncedFactory
        }
        if EngineHelperRoomsSettings.overlapsProtectedHomeDir(trimmed, home: home)
            || EngineHelperRoomsSettings.overlapsProtectedHomeDir(canonicalFactory, home: home) {
            return .refusedProtectedHomeDir
        }
        for coordDir in Self.coordinationDirsForOverlapCheck(home: home) {
            if EngineHelperFenceSettings.pathsOverlap(trimmed, coordDir)
                || EngineHelperFenceSettings.pathsOverlap(canonicalFactory, coordDir) {
                return .overlappingStores
            }
        }
        guard let expandedOthers = Self.expandedOtherProtectedStorePathsV5(otherProtectedStorePaths) else {
            return .invalidPath
        }
        for other in expandedOthers where EngineHelperFenceSettings.pathsOverlap(canonicalFactory, other) {
            return .overlappingStores
        }
        return nil
    }

    /// Cumulative Contract v5 startup validation:
    /// - When `--factory-dir` is empty (`.notSet`), returns `.notSet` so callers preserve v1 to v4 startup.
    /// - When `--factory-dir` is set, requires valid logbook, memory, safety-fence, and rooms settings
    ///   with matching `--keys` mode and pairwise non-overlap across every store, sidecar (`-wal`, `-shm`,
    ///   `-journal`, `.journal.json`), shared coordination folder, and `toolHome`.
    public func validateCumulativeV5Startup(logbookPath: String?,
                                            memorySettings: EngineHelperMemorySettings?,
                                            fenceSettings: EngineHelperFenceSettings?,
                                            roomsSettings: EngineHelperRoomsSettings?,
                                            allowRealKeychain: Bool = false,
                                            home: String = NSHomeDirectory(),
                                            otherProtectedStorePaths: [String] = []) -> EngineHelperFactorySettingsRefusal? {
        let enforceTestMode = isEnforcingTestMode(allowRealKeychain: allowRealKeychain)
        if let baseRefusal = refusal(allowRealKeychain: allowRealKeychain, home: home, otherProtectedStorePaths: otherProtectedStorePaths) {
            return baseRefusal
        }

        let rawLogbook = logbookPath ?? ""
        let trimmedLogbook = rawLogbook.trimmingCharacters(in: .whitespacesAndNewlines)
        let missingLogbook = trimmedLogbook.isEmpty
        let missingMemory = memorySettings == nil
        let missingFence = fenceSettings == nil
        let missingRooms = roomsSettings == nil

        let missingCount = [missingLogbook, missingMemory, missingFence, missingRooms].filter { $0 }.count
        if missingCount > 1 { return .halfConfiguredV5 }
        if missingLogbook { return .missingLogbookForV5 }
        if missingMemory { return .missingMemoryForV5 }
        if missingFence { return .missingFenceForV5 }
        if missingRooms { return .missingRoomsForV5 }

        guard let memorySettings, let fenceSettings, let roomsSettings else {
            return .halfConfiguredV5
        }
        if memorySettings.keysMode != keysMode
            || fenceSettings.keysMode != keysMode
            || roomsSettings.keysMode != keysMode {
            return .conflictingKeysMode
        }

        // Delegate cumulative v1 to v4 store, sidecar, file-type, real-~/.tca, real-~/.dpi,
        // broad-root, cloud-sync, protected-home, and pairwise overlap checks to v4, passing the
        // untrimmed logbook path and preserving Test-mode enforcement for `.testKeychain`.
        if let v4Refusal = roomsSettings.validateCumulativeV4Startup(
            memorySettings: memorySettings,
            fenceSettings: fenceSettings,
            logbookPath: rawLogbook,
            allowRealKeychain: !enforceTestMode,
            home: home
        ) {
            return Self.mapV4Refusal(v4Refusal)
        }

        var specs: [EngineHelperProtectedStoreSpec] = [
            EngineHelperProtectedStoreSpec(path: factoryDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: rawLogbook, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: memorySettings.vaultDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.memoryDbPath, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsStorePath, role: .decisionsStore),
            EngineHelperProtectedStoreSpec(path: fenceSettings.snapshotsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: roomsSettings.roomsDir, role: .directory),
        ]
        if let rawToolHome = fenceSettings.toolHome,
           !rawToolHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            specs.append(EngineHelperProtectedStoreSpec(path: rawToolHome, role: .directory))
        }
        guard let groups = Self.expandedRequiredV5StoreGroups(specs) else {
            return .invalidPath
        }
        let coordDirs = Self.coordinationDirsForOverlapCheck(home: home)
        let candidatePaths = specs.map(\.path) + groups.flatMap { $0 }
        for candidate in candidatePaths {
            for coordDir in coordDirs where EngineHelperFenceSettings.pathsOverlap(candidate, coordDir) {
                return .overlappingStores
            }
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

    private static func mapV4Refusal(_ refusal: EngineHelperRoomsSettingsRefusal) -> EngineHelperFactorySettingsRefusal {
        switch refusal {
        case .notSet: return .missingRoomsForV5
        case .halfConfiguredV4: return .halfConfiguredV5
        case .missingLogbookForV4: return .missingLogbookForV5
        case .missingMemoryForV4: return .missingMemoryForV5
        case .missingFenceForV4: return .missingFenceForV5
        case .invalidPath,
             .refusedSymlinkStore,
             .refusedCloudSyncedRooms,
             .refusedBroadRoomsRoot,
             .refusedProtectedHomeDir,
             .overlappingRoomOrSeatFolders,
             .refusedReadFirstPath:
            return .earlierStoreInvalid(refusal)
        case .refusedRealTcaPath: return .refusedRealTcaPath
        case .refusedRealDpiPath: return .refusedRealDpiPath
        case .overlappingStores: return .overlappingStores
        case .refusedRealKeyMode: return .refusedRealKeyMode
        case .conflictingKeysMode: return .conflictingKeysMode
        case .refusedInvalidTestKeyService: return .refusedInvalidTestKeyService
        }
    }
}
