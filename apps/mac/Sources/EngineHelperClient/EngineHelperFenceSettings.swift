import Darwin
import Foundation
import ParticipantSupervisorCore

/// Why True Convo Test refused to start `engine-helper` in Contract v3 fence mode
/// or refused a fenced job's workspace/key-service parameters.
public enum EngineHelperFenceSettingsRefusal: Error, Equatable, Sendable {
    /// One or more required fence paths (`--decisions-dir`, `--decisions-store`, `--snapshots-dir`) are unset.
    case notSet
    /// A path is relative, has untrimmed whitespace/control chars, or has a symlink loop.
    case invalidPath
    /// A configured path resolves inside real `~/.tca/*` (including symlinked `~/.tca` or APFS case variants).
    case refusedRealTcaPath
    /// One of the configured store paths (`decisionsDir`, `decisionsStorePath`, `snapshotsDir`) is itself a symlink.
    case refusedSymlinkStore
    /// `decisionsStorePath` sits inside `decisionsDir` or vice versa.
    case overlappingDecisionStores
    /// `snapshotsDir` sits inside a cloud-synced folder (iCloud Drive, CloudStorage, Dropbox, OneDrive, Google Drive).
    case refusedCloudSyncedSnapshots
    /// `snapshotsDir` points at the whole disk `/` or the user's home folder.
    case refusedBroadSnapshotsRoot
    /// Two configured app store folders (`decisionsDir`, `decisionsStorePath`, `snapshotsDir`, `toolHome`, vault, memory.db, trace.db) overlap.
    case overlappingStores
    /// A job's writable `workDir` or `readOnly` folder overlaps a configured helper store.
    case overlappingWorkDirWithStore
    /// `toolHome` overlaps a real provider settings folder (`~/.claude`, `~/.codex`, `~/.gemini`, `~/.grok`, `~/.config/muse*`) or personal/sensitive home folder.
    case refusedNonIsolatedToolHome
    /// Real key custody mode (`--keys keychain`) was requested in Test mode.
    case refusedRealKeyMode
    /// A key service name does not end with `.test` in Test mode.
    case refusedInvalidTestKeyService

    public var plainWords: String {
        switch self {
        case .notSet:
            return "Not set up yet"
        case .invalidPath:
            return "Safety fence settings are not valid — choose separate test folders for approvals and Undo snapshots."
        case .refusedRealTcaPath:
            return "True Convo Test will not touch your real ~/.tca folder. Choose separate test folders."
        case .refusedSymlinkStore:
            return "Approval and Undo snapshot folders cannot be symbolic links. Choose real folders."
        case .overlappingDecisionStores:
            return "The approval store file must sit outside the approval ledger folder."
        case .refusedCloudSyncedSnapshots:
            return "Undo snapshots cannot be stored inside iCloud Drive or another cloud-synced folder."
        case .refusedBroadSnapshotsRoot:
            return "Undo snapshots cannot use the whole disk or your home folder. Choose a dedicated subfolder."
        case .overlappingStores:
            return "The app's approval, memory, logbook, snapshot, and tool-settings folders must not overlap each other."
        case .overlappingWorkDirWithStore:
            return "A job's project folder cannot overlap the app's approval, memory, logbook, or snapshot folders."
        case .refusedNonIsolatedToolHome:
            return "True Convo Test needs a dedicated test folder for tool settings — it will not use your real provider sign-in or sensitive home folders."
        case .refusedRealKeyMode:
            return "True Convo Test cannot use the real Keychain key mode."
        case .refusedInvalidTestKeyService:
            return "True Convo Test only allows test key services ending in .test."
        }
    }
}

/// Fence & Decision Inbox settings for Contract v3 (`--decisions-dir`, `--decisions-store`,
/// `--snapshots-dir`, optional isolated `toolHome`, and `--keys`).
///
/// Mirrors CONVO-CORE's `assertNotInsideRealTca`, `assertSnapshotsDirAllowed`, and
/// `assertDecisionsPathsAllowed` fail-closed guards in Swift so True Convo Test refuses
/// real `~/.tca/*`, symlinked stores, overlapping stores/workDirs, cloud-synced snapshot
/// folders, and non-`*.test` key services before launching the helper or any worker.
public struct EngineHelperFenceSettings: Equatable, Sendable {
    public var decisionsDir: String
    public var decisionsStorePath: String
    public var snapshotsDir: String
    public var keysMode: EngineHelperKeysMode
    /// Optional isolated provider settings home (`toolHome`) for True Convo Test workers.
    public var toolHome: String?

    private static let cloudSyncMarkers: [String] = [
        "/library/mobile documents",
        "/library/cloudstorage",
        "/dropbox",
        "/onedrive",
        "/google drive",
    ]

    /// Real provider sign-in folders and sensitive/personal home subdirs that an isolated `toolHome`
    /// must NEVER overlap (resolved through symlinks and matched case-insensitively on macOS).
    public static let protectedHomeSubdirsForToolHome: [String] = [
        ".claude",
        ".claude.json",
        ".codex",
        ".gemini",
        ".grok",
        ".config/muse",
        ".config/muse-cli",
        ".config",
        ".ssh",
        ".gnupg",
        ".aws",
        ".azure",
        ".kube",
        ".docker",
        ".password-store",
        "Library/Keychains",
        "Library/Preferences",
        "Desktop",
        "Documents",
        "Downloads",
        "Pictures",
        "Movies",
        "Music",
    ]

    /// True when `candidate` overlaps any real provider sign-in or sensitive home subdir under `home`.
    public static func overlapsProtectedHomeForToolHome(_ candidate: String, home: String = NSHomeDirectory()) -> Bool {
        guard let resolvedCand = EngineHelperMemorySettings.resolveCanonical(candidate) else { return true }
        let resolvedHome = EngineHelperMemorySettings.resolveCanonical(home) ?? URL(fileURLWithPath: home).standardizedFileURL.path
        let rawHome = URL(fileURLWithPath: home).standardizedFileURL.path
        let rawCand = URL(fileURLWithPath: candidate).standardizedFileURL.path
        var roots: Set<String> = []
        for h in [rawHome, resolvedHome] {
            for sub in protectedHomeSubdirsForToolHome {
                let rawTarget = (h as NSString).appendingPathComponent(sub)
                roots.insert(URL(fileURLWithPath: rawTarget).standardizedFileURL.path)
                if let resolvedTarget = EngineHelperMemorySettings.resolveCanonical(rawTarget) {
                    roots.insert(resolvedTarget)
                }
            }
        }
        for root in roots {
            if pathsOverlap(rawCand, root) || pathsOverlap(resolvedCand, root) {
                return true
            }
        }
        return false
    }

    public init(decisionsDir: String,
                decisionsStorePath: String,
                snapshotsDir: String,
                keysMode: EngineHelperKeysMode = .testKeychain,
                toolHome: String? = nil) {
        self.decisionsDir = decisionsDir
        self.decisionsStorePath = decisionsStorePath
        self.snapshotsDir = snapshotsDir
        self.keysMode = keysMode
        self.toolHome = toolHome
    }

    /// True when `path` itself (without following leaf symlinks, even with trailing `/` or `/.` segments)
    /// is a symbolic link.
    public static func isLeafSymlink(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        while let last = parts.last, last == "." {
            parts.removeLast()
        }
        guard !parts.isEmpty else { return false }
        let stripped = "/" + parts.joined(separator: "/")
        var info = stat()
        guard lstat(stripped, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFLNK
    }

    /// True when `path` sits inside a known cloud-synced directory (iCloud Drive, CloudStorage,
    /// Dropbox, OneDrive, or Google Drive), collapsing duplicate slashes and comparing
    /// case-insensitively with NFC normalization.
    public static func isCloudSyncedPath(_ path: String) -> Bool {
        let collapsed = path.replacingOccurrences(of: "/+", with: "/", options: .regularExpression)
        let normalized = collapsed.precomposedStringWithCanonicalMapping.lowercased()
        return cloudSyncMarkers.contains { marker in
            normalized.contains(marker + "/") || normalized.hasSuffix(marker)
        }
    }

    /// True when `path` (raw or component-resolved through symlinks, including dangling symlinks
    /// and symlinked `~/.tca`) sits at or inside real `<home>/.tca`.
    public static func isInsideRealTca(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        guard let canonicalCandidate = EngineHelperMemorySettings.resolveCanonical(path),
              let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home) else {
            return true // fail closed if paths cannot be canonicalized
        }
        let tcaRoots = realTcaRoots(home: home, canonicalHome: canonicalHome)
        return tcaRoots.contains { root in
            EngineHelperMemorySettings.isSameOrInside(path, directory: root) ||
                EngineHelperMemorySettings.isSameOrInside(canonicalCandidate, directory: root)
        }
    }

    /// True when `path` overlaps real `<home>/.tca` in either direction — either sitting inside
    /// `~/.tca` OR being an ancestor of `~/.tca` (such as `$HOME`, `/Users`, or `/`).
    public static func overlapsRealTca(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        guard let canonicalCandidate = EngineHelperMemorySettings.resolveCanonical(path),
              let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home) else {
            return true // fail closed if paths cannot be canonicalized
        }
        let tcaRoots = realTcaRoots(home: home, canonicalHome: canonicalHome)
        return tcaRoots.contains { root in
            Self.pathsOverlap(path, root) || Self.pathsOverlap(canonicalCandidate, root)
        }
    }

    private static func realTcaRoots(home: String, canonicalHome: String) -> [String] {
        var roots: [String] = [
            home + "/.tca",
            canonicalHome + "/.tca",
        ]
        if let resolvedTca = EngineHelperMemorySettings.resolveCanonical(canonicalHome + "/.tca") {
            roots.append(resolvedTca)
        }
        return roots
    }

    private static func isBroadRoot(_ canonicalPath: String, canonicalHome: String) -> Bool {
        canonicalPath == "/" || EngineHelperMemorySettings.isSameOrInside(canonicalHome, directory: canonicalPath)
    }

    /// Expands store paths with their on-disk companion files (decision journal, SQLite WAL/SHM)
    /// so neither `workDir` nor `readOnly` can target a store's sidecar files directly.
    private static func expandedProtectedStorePaths(canonicalDecisionsDir: String,
                                                    canonicalDecisionsStore: String,
                                                    canonicalSnapshotsDir: String,
                                                    canonicalToolHome: String?,
                                                    canonicalOthers: [String]) -> [String] {
        var expanded: [String] = [
            canonicalDecisionsDir,
            canonicalDecisionsStore,
            canonicalDecisionsStore + ".journal.json",
            canonicalSnapshotsDir,
        ]
        if let canonicalToolHome {
            expanded.append(canonicalToolHome)
        }
        for other in canonicalOthers {
            expanded.append(other)
            let lower = other.lowercased()
            if lower.hasSuffix(".db") || lower.hasSuffix(".sqlite") || lower.hasSuffix(".sqlite3") {
                expanded.append(other + "-wal")
                expanded.append(other + "-shm")
            }
        }
        return expanded
    }

    /// True when `service` is a valid Test-mode key service name ending strictly in `.test`
    /// (e.g. `convo-core.claude.test`). Refuses real service names, bare `.test`, or bad chars.
    public static func isValidTestKeyService(_ service: String) -> Bool {
        guard service.count > 5, service.count <= 128, service.hasSuffix(".test") else { return false }
        guard let first = service.first, first.isASCII, (first.isLetter || first.isNumber) else { return false }
        return service.allSatisfy { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-")
        }
    }

    /// True when two canonical paths overlap (either sits at or inside the other).
    public static func pathsOverlap(_ a: String, _ b: String) -> Bool {
        EngineHelperMemorySettings.isSameOrInside(a, directory: b) ||
            EngineHelperMemorySettings.isSameOrInside(b, directory: a)
    }

    /// Returns `nil` when Contract v3 fence mode is safe to start; otherwise the refusal reason.
    /// Any configured non-empty path or disallowed key mode is checked before `.notSet` so
    /// half-configured real `~/.tca` paths or real Keychain mode are refused outright.
    public func refusal(allowRealKeychain: Bool = false,
                        home: String = NSHomeDirectory(),
                        otherProtectedStorePaths: [String] = []) -> EngineHelperFenceSettingsRefusal? {
        if !allowRealKeychain && keysMode == .keychain {
            return .refusedRealKeyMode
        }

        let trimmedDecisionsDir = decisionsDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDecisionsStore = decisionsStorePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSnapshotsDir = snapshotsDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToolHome = toolHome?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if trimmedDecisionsDir.isEmpty && trimmedDecisionsStore.isEmpty && trimmedSnapshotsDir.isEmpty && trimmedToolHome.isEmpty {
            return .notSet
        }

        guard let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home) else {
            return .invalidPath
        }

        func validateStorePath(raw: String,
                               trimmed: String,
                               forbidSymlinkLeaf: Bool,
                               broadRootRefusal: EngineHelperFenceSettingsRefusal = .invalidPath) -> Result<String, EngineHelperFenceSettingsRefusal> {
            guard raw == trimmed, EngineHelperCommandLineRule.isValidPath(raw) else {
                return .failure(.invalidPath)
            }
            if forbidSymlinkLeaf && Self.isLeafSymlink(trimmed) {
                return .failure(.refusedSymlinkStore)
            }
            guard let canonical = EngineHelperMemorySettings.resolveCanonical(trimmed) else {
                return .failure(.invalidPath)
            }
            if broadRootRefusal == .refusedBroadSnapshotsRoot && Self.isBroadRoot(canonical, canonicalHome: canonicalHome) {
                return .failure(.refusedBroadSnapshotsRoot)
            }
            if !allowRealKeychain && Self.overlapsRealTca(trimmed, home: home) {
                return .failure(.refusedRealTcaPath)
            }
            if Self.isBroadRoot(canonical, canonicalHome: canonicalHome) {
                return .failure(broadRootRefusal)
            }
            return .success(canonical)
        }

        var canonicalDecisionsDir: String?
        if !trimmedDecisionsDir.isEmpty {
            switch validateStorePath(raw: decisionsDir, trimmed: trimmedDecisionsDir, forbidSymlinkLeaf: true) {
            case .failure(let r): return r
            case .success(let p): canonicalDecisionsDir = p
            }
        }

        var canonicalDecisionsStore: String?
        if !trimmedDecisionsStore.isEmpty {
            switch validateStorePath(raw: decisionsStorePath, trimmed: trimmedDecisionsStore, forbidSymlinkLeaf: true) {
            case .failure(let r): return r
            case .success(let p): canonicalDecisionsStore = p
            }
        }

        var canonicalSnapshotsDir: String?
        if !trimmedSnapshotsDir.isEmpty {
            switch validateStorePath(raw: snapshotsDir,
                                     trimmed: trimmedSnapshotsDir,
                                     forbidSymlinkLeaf: true,
                                     broadRootRefusal: .refusedBroadSnapshotsRoot) {
            case .failure(let r): return r
            case .success(let p):
                if Self.isCloudSyncedPath(trimmedSnapshotsDir) || Self.isCloudSyncedPath(p) {
                    return .refusedCloudSyncedSnapshots
                }
                canonicalSnapshotsDir = p
            }
        }

        var canonicalToolHome: String?
        if let rawToolHome = toolHome, !rawToolHome.isEmpty {
            guard !trimmedToolHome.isEmpty else { return .invalidPath }
            switch validateStorePath(raw: rawToolHome, trimmed: trimmedToolHome, forbidSymlinkLeaf: true) {
            case .failure(let r): return r
            case .success(let p):
                if Self.overlapsProtectedHomeForToolHome(trimmedToolHome, home: home)
                    || Self.overlapsProtectedHomeForToolHome(p, home: home) {
                    return .refusedNonIsolatedToolHome
                }
                canonicalToolHome = p
            }
        }

        if let dDir = canonicalDecisionsDir, let dStore = canonicalDecisionsStore,
           Self.pathsOverlap(dDir, dStore) || Self.pathsOverlap(dDir, dStore + ".journal.json") {
            return .overlappingDecisionStores
        }

        if trimmedDecisionsDir.isEmpty || trimmedDecisionsStore.isEmpty || trimmedSnapshotsDir.isEmpty {
            return .notSet
        }

        // Reject any overlap among configured stores and other protected helper stores.
        var canonicalOthers: [String] = []
        for other in otherProtectedStorePaths {
            let t = other.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            guard let c = EngineHelperMemorySettings.resolveCanonical(t) else { return .invalidPath }
            canonicalOthers.append(c)
        }
        if let dDir = canonicalDecisionsDir {
            for other in canonicalOthers where Self.pathsOverlap(dDir, other) {
                return .overlappingStores
            }
        }
        if let dStore = canonicalDecisionsStore {
            for other in canonicalOthers where Self.pathsOverlap(dStore, other) || Self.pathsOverlap(dStore + ".journal.json", other) {
                return .overlappingStores
            }
        }
        if let sDir = canonicalSnapshotsDir {
            var storesToSeparate: [String] = []
            if let dDir = canonicalDecisionsDir { storesToSeparate.append(dDir) }
            if let dStore = canonicalDecisionsStore {
                storesToSeparate.append(dStore)
                storesToSeparate.append(dStore + ".journal.json")
            }
            if let tHome = canonicalToolHome { storesToSeparate.append(tHome) }
            storesToSeparate.append(contentsOf: canonicalOthers)
            for store in storesToSeparate where Self.pathsOverlap(sDir, store) {
                return .overlappingStores
            }
        }
        if let tHome = canonicalToolHome {
            var storesToSeparate: [String] = []
            if let dDir = canonicalDecisionsDir { storesToSeparate.append(dDir) }
            if let dStore = canonicalDecisionsStore {
                storesToSeparate.append(dStore)
                storesToSeparate.append(dStore + ".journal.json")
            }
            storesToSeparate.append(contentsOf: canonicalOthers)
            for store in storesToSeparate where Self.pathsOverlap(tHome, store) {
                return .overlappingStores
            }
        }

        return nil
    }

    /// Validates a fenced job's `workDir`, optional `readOnly` folders, optional `allowedExecBinary`,
    /// and optional key service names against Test isolation and store-overlap rules.
    public func validateJobLaunch(workDir: String,
                                  readOnly: [String] = [],
                                  allowedExecBinary: String? = nil,
                                  keyServices: [String] = [],
                                  allowRealKeychain: Bool = false,
                                  home: String = NSHomeDirectory(),
                                  otherProtectedStorePaths: [String] = []) -> EngineHelperFenceSettingsRefusal? {
        if let baseRefusal = refusal(allowRealKeychain: allowRealKeychain,
                                     home: home,
                                     otherProtectedStorePaths: otherProtectedStorePaths) {
            return baseRefusal
        }
        guard let canonicalHome = EngineHelperMemorySettings.resolveCanonical(home),
              let canonicalDecisionsDir = EngineHelperMemorySettings.resolveCanonical(decisionsDir),
              let canonicalDecisionsStore = EngineHelperMemorySettings.resolveCanonical(decisionsStorePath),
              let canonicalSnapshotsDir = EngineHelperMemorySettings.resolveCanonical(snapshotsDir) else {
            return .invalidPath
        }
        var canonicalToolHome: String?
        if let tHome = toolHome, !tHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let resolved = EngineHelperMemorySettings.resolveCanonical(tHome) else { return .invalidPath }
            canonicalToolHome = resolved
        }
        var canonicalOthers: [String] = []
        for other in otherProtectedStorePaths {
            let t = other.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            guard let c = EngineHelperMemorySettings.resolveCanonical(t) else { return .invalidPath }
            canonicalOthers.append(c)
        }
        let protectedStores = Self.expandedProtectedStorePaths(
            canonicalDecisionsDir: canonicalDecisionsDir,
            canonicalDecisionsStore: canonicalDecisionsStore,
            canonicalSnapshotsDir: canonicalSnapshotsDir,
            canonicalToolHome: canonicalToolHome,
            canonicalOthers: canonicalOthers
        )

        func validateJobPath(_ raw: String, rejectBroadRoot: Bool) -> EngineHelperFenceSettingsRefusal? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard raw == trimmed,
                  EngineHelperCommandLineRule.isValidPath(raw),
                  let canonical = EngineHelperMemorySettings.resolveCanonical(trimmed) else {
                return .invalidPath
            }
            if !allowRealKeychain && Self.overlapsRealTca(trimmed, home: home) {
                return .refusedRealTcaPath
            }
            if rejectBroadRoot && Self.isBroadRoot(canonical, canonicalHome: canonicalHome) {
                return .invalidPath
            }
            for store in protectedStores where Self.pathsOverlap(canonical, store) {
                return .overlappingWorkDirWithStore
            }
            return nil
        }

        if let workRefusal = validateJobPath(workDir, rejectBroadRoot: true) {
            return workRefusal
        }
        for ro in readOnly {
            if let roRefusal = validateJobPath(ro, rejectBroadRoot: true) {
                return roRefusal
            }
        }
        if let execBin = allowedExecBinary {
            if let execRefusal = validateJobPath(execBin, rejectBroadRoot: false) {
                return execRefusal
            }
        }
        if !allowRealKeychain {
            for svc in keyServices where !Self.isValidTestKeyService(svc) {
                return .refusedInvalidTestKeyService
            }
        }
        return nil
    }
}
