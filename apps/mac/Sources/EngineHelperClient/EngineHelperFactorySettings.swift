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
    /// `decisions`, `snapshots`, `rooms`, `toolHome`, or SQLite/journal sidecars).
    case overlappingStores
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

    /// Returns all canonical protected store paths including `--factory-dir` and companion
    /// SQLite/journal sidecars for all earlier stores so Seatbelt `protectedDirs` and overlap
    /// guards stay complete. Intentionally excludes `fenceSettings.toolHome`.
    public func requiredProtectedStorePaths(memorySettings: EngineHelperMemorySettings,
                                            fenceSettings: EngineHelperFenceSettings,
                                            roomsSettings: EngineHelperRoomsSettings,
                                            logbookPath: String,
                                            otherProtectedStorePaths: [String] = []) -> [String]? {
        let trimmedFactory = factoryDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLogbook = logbookPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFactory.isEmpty, !trimmedLogbook.isEmpty else { return nil }
        let specs: [EngineHelperProtectedStoreSpec] = [
            EngineHelperProtectedStoreSpec(path: trimmedFactory, role: .directory),
            EngineHelperProtectedStoreSpec(path: roomsSettings.roomsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.vaultDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.memoryDbPath, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: trimmedLogbook, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsStorePath, role: .decisionsStore),
            EngineHelperProtectedStoreSpec(path: fenceSettings.snapshotsDir, role: .directory),
        ]
        guard let groups = EngineHelperRoomsSettings.expandedProtectedStoreGroups(specs),
              let expandedOthers = EngineHelperRoomsSettings.expandedOtherProtectedStorePaths(otherProtectedStorePaths) else {
            return nil
        }
        return groups.flatMap { $0 } + expandedOthers
    }

    /// Validates `--factory-dir` and `--keys` independently against Test isolation, symlinks,
    /// broad roots, cloud sync, protected home directories, and optional other protected paths.
    public func refusal(allowRealKeychain: Bool = false,
                        home: String = NSHomeDirectory(),
                        otherProtectedStorePaths: [String] = []) -> EngineHelperFactorySettingsRefusal? {
        if !allowRealKeychain && keysMode == .keychain {
            return .refusedRealKeyMode
        }
        if !allowRealKeychain && !EngineHelperFenceSettings.isValidTestKeyService(factoryKeyServiceName) {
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
        if !allowRealKeychain && EngineHelperFenceSettings.overlapsRealTca(trimmed, home: home) {
            return .refusedRealTcaPath
        }
        if !allowRealKeychain && EngineHelperRoomsSettings.overlapsRealDpi(trimmed, home: home) {
            return .refusedRealDpiPath
        }
        if EngineHelperRoomsSettings.isCloudSyncedPath(trimmed) || EngineHelperRoomsSettings.isCloudSyncedPath(canonicalFactory) {
            return .refusedCloudSyncedFactory
        }
        if EngineHelperRoomsSettings.overlapsProtectedHomeDir(trimmed, home: home)
            || EngineHelperRoomsSettings.overlapsProtectedHomeDir(canonicalFactory, home: home) {
            return .refusedProtectedHomeDir
        }
        guard let expandedOthers = EngineHelperRoomsSettings.expandedOtherProtectedStorePaths(otherProtectedStorePaths) else {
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
    ///   with matching `--keys` mode and pairwise non-overlap across every store, sidecar, and `toolHome`.
    public func validateCumulativeV5Startup(logbookPath: String?,
                                            memorySettings: EngineHelperMemorySettings?,
                                            fenceSettings: EngineHelperFenceSettings?,
                                            roomsSettings: EngineHelperRoomsSettings?,
                                            allowRealKeychain: Bool = false,
                                            home: String = NSHomeDirectory(),
                                            otherProtectedStorePaths: [String] = []) -> EngineHelperFactorySettingsRefusal? {
        if let baseRefusal = refusal(allowRealKeychain: allowRealKeychain, home: home, otherProtectedStorePaths: otherProtectedStorePaths) {
            return baseRefusal
        }

        let trimmedLogbook = logbookPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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
        // broad-root, cloud-sync, protected-home, and pairwise overlap checks to v4.
        if let v4Refusal = roomsSettings.validateCumulativeV4Startup(
            memorySettings: memorySettings,
            fenceSettings: fenceSettings,
            logbookPath: trimmedLogbook,
            allowRealKeychain: allowRealKeychain,
            home: home
        ) {
            return Self.mapV4Refusal(v4Refusal)
        }

        guard let canonicalFactory = EngineHelperMemorySettings.resolveCanonical(factoryDir) else {
            return .invalidPath
        }
        var toolHomePaths: [String] = []
        if let rawToolHome = fenceSettings.toolHome?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawToolHome.isEmpty {
            guard let canonicalToolHome = EngineHelperMemorySettings.resolveCanonical(rawToolHome) else {
                return .invalidPath
            }
            toolHomePaths.append(canonicalToolHome)
        }
        let specs: [EngineHelperProtectedStoreSpec] = [
            EngineHelperProtectedStoreSpec(path: trimmedLogbook, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: memorySettings.vaultDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: memorySettings.memoryDbPath, role: .sqliteDatabase),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: fenceSettings.decisionsStorePath, role: .decisionsStore),
            EngineHelperProtectedStoreSpec(path: fenceSettings.snapshotsDir, role: .directory),
            EngineHelperProtectedStoreSpec(path: roomsSettings.roomsDir, role: .directory),
        ]
        guard let groups = EngineHelperRoomsSettings.expandedProtectedStoreGroups(specs) else {
            return .invalidPath
        }
        let protectedTargets = groups.flatMap { $0 } + toolHomePaths
        for target in protectedTargets where EngineHelperFenceSettings.pathsOverlap(canonicalFactory, target) {
            return .overlappingStores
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
        case .invalidPath, .overlappingRoomOrSeatFolders, .refusedReadFirstPath: return .invalidPath
        case .refusedRealTcaPath: return .refusedRealTcaPath
        case .refusedRealDpiPath: return .refusedRealDpiPath
        case .refusedSymlinkStore: return .refusedSymlinkStore
        case .refusedCloudSyncedRooms: return .refusedCloudSyncedFactory
        case .refusedBroadRoomsRoot: return .refusedBroadFactoryRoot
        case .refusedProtectedHomeDir: return .refusedProtectedHomeDir
        case .overlappingStores: return .overlappingStores
        case .refusedRealKeyMode: return .refusedRealKeyMode
        case .conflictingKeysMode: return .conflictingKeysMode
        case .refusedInvalidTestKeyService: return .refusedInvalidTestKeyService
        }
    }
}
