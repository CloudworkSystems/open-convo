import Darwin
import Foundation
import ParticipantSupervisorCore

// Fenced agent launch orchestration, installed tool runtime resolver,
// persisted per-provider host approvals, separate in-memory per-launch
// metered-route spend confirmation, concrete ParticipantSupervisor fenced
// spawner, and automatic 30-day snapshot pruning
// (docs/plans/engine-join-fence.md, PR 2b & Build Requirements #5, #6, #10, #12, #15).
//
// Leaves Claude Code's existing `PaidUsageConfirmationOwner` (section 17, "paid
// usage is off") completely separate and untouched, and leaves the real app
// completely untouched.

/// Isolated Contract v3 fence arguments passed to `engine-helper` in True Convo Test.
/// Nil keeps `engine-helper` on Contract v1 (Runs) or Contract v2 (Runs + Memory).
public struct EngineHelperFenceLaunch: Equatable, Sendable {
    public var decisionsDir: String
    public var decisionsStorePath: String
    public var snapshotsDir: String
    public var keysMode: String

    public init(decisionsDir: String,
                decisionsStorePath: String,
                snapshotsDir: String,
                keysMode: String = "test-keychain") {
        self.decisionsDir = decisionsDir
        self.decisionsStorePath = decisionsStorePath
        self.snapshotsDir = snapshotsDir
        self.keysMode = keysMode
    }
}

// MARK: - Requirement #10: Installed Tool Runtime Resolution

/// Resolves and validates the narrow runtime directories needed by an installed
/// CLI binary (for example, a Homebrew Node CLI's own Cellar/libexec folder)
/// without reopening all of `/opt/homebrew` or `/usr/local`, and refusing any
/// path inside real `~/.tca` or broad system/home roots.
public enum FencedToolRuntimeResolver {
    public enum ResolutionError: Error, Equatable, Sendable {
        case invalidBinaryPath
        case binaryNotExecutable
        case refusedRealTcaPath
        case broadRootRefused
    }

    public static func resolveRuntimeDirectories(forBinary binaryPath: String,
                                                 home: String = NSHomeDirectory(),
                                                 fileManager: FileManager = .default) throws -> [String] {
        guard EngineHelperCommandLineRule.isValidPath(binaryPath) else {
            throw ResolutionError.invalidBinaryPath
        }
        guard fileManager.isExecutableFile(atPath: binaryPath) else {
            throw ResolutionError.binaryNotExecutable
        }

        let canonicalHome = FencedPathCanonicalizer.resolveCanonical(home) ?? home
        let resolvedBinary = FencedPathCanonicalizer.resolveCanonical(binaryPath) ?? binaryPath

        if FencedPathCanonicalizer.overlapsRealTca(binaryPath, home: canonicalHome) ||
            FencedPathCanonicalizer.overlapsRealTca(resolvedBinary, home: canonicalHome) {
            throw ResolutionError.refusedRealTcaPath
        }

        let binURL = URL(fileURLWithPath: resolvedBinary)
        let binDir = binURL.deletingLastPathComponent().path
        var candidates: [String] = []

        // Allow ONLY the narrow package root (e.g. `/opt/homebrew/Cellar/<pkg>/<ver>`),
        // never the broad `/opt/homebrew`, `/opt/homebrew/Cellar`, or `/usr/local` root.
        let parentDir = binURL.deletingLastPathComponent().deletingLastPathComponent().path
        if isNarrowPackageRoot(parentDir, home: canonicalHome) {
            candidates.append(parentDir)
        } else if !FencedPathCanonicalizer.isBroadRoot(binDir, home: canonicalHome) {
            candidates.append(binDir)
        }

        if resolvedBinary.contains("/Cellar/") {
            let parts = resolvedBinary.split(separator: "/").map(String.init)
            if let cellarIdx = parts.firstIndex(of: "Cellar"), parts.count > cellarIdx + 2 {
                let pkgRoot = "/" + parts[0...(cellarIdx + 2)].joined(separator: "/")
                if !candidates.contains(pkgRoot) {
                    candidates.append(pkgRoot)
                }
            }
        }

        var validated: [String] = []
        for dir in candidates {
            guard let resolved = FencedPathCanonicalizer.resolveCanonical(dir),
                  EngineHelperCommandLineRule.isValidPath(resolved) else { continue }
            if FencedPathCanonicalizer.overlapsRealTca(resolved, home: canonicalHome) {
                throw ResolutionError.refusedRealTcaPath
            }
            if FencedPathCanonicalizer.isBroadRoot(resolved, home: canonicalHome) {
                throw ResolutionError.broadRootRefused
            }
            if !validated.contains(resolved) {
                validated.append(resolved)
            }
        }
        return validated
    }

    public struct InterpreterResolution: Equatable, Sendable {
        public var runtimeDirs: [String]
        public var pathDirs: [String]

        public init(runtimeDirs: [String] = [], pathDirs: [String] = []) {
            self.runtimeDirs = runtimeDirs
            self.pathDirs = pathDirs
        }
    }

    private static let systemBinDirs: Set<String> = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    /// Inspects a script binary's `#!` shebang (for example `#!/usr/bin/env node` on Homebrew/npm CLIs)
    /// and resolves the narrow interpreter runtime directory (e.g. `/opt/homebrew/Cellar/node/22.x`)
    /// plus its narrow `bin` directory so `env` can find the interpreter inside the sandbox without
    /// reopening broad `/opt/homebrew` or `/usr/local` roots.
    public static func resolveShebangInterpreter(forBinary binaryPath: String,
                                                 inheritedEnvironment: [String] = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" },
                                                 home: String = NSHomeDirectory(),
                                                 fileManager: FileManager = .default) throws -> InterpreterResolution {
        guard EngineHelperCommandLineRule.isValidPath(binaryPath),
              fileManager.isExecutableFile(atPath: binaryPath) else {
            return InterpreterResolution()
        }
        let canonicalHome = FencedPathCanonicalizer.resolveCanonical(home) ?? home
        let resolvedBinary = FencedPathCanonicalizer.resolveCanonical(binaryPath) ?? binaryPath
        guard let handle = FileHandle(forReadingAtPath: resolvedBinary) else {
            return InterpreterResolution()
        }
        defer { try? handle.close() }
        let prefixData = (try? handle.read(upToCount: 256)) ?? Data()
        guard prefixData.count >= 3,
              prefixData[0] == 0x23, // '#'
              prefixData[1] == 0x21 else { // '!'
            return InterpreterResolution()
        }
        let lineBytes: Data
        if let nl = prefixData.firstIndex(of: 0x0A) {
            lineBytes = prefixData[prefixData.startIndex..<nl]
        } else {
            lineBytes = prefixData
        }
        guard let rawLine = String(data: lineBytes, encoding: .utf8) else {
            return InterpreterResolution()
        }
        let shebangBody = rawLine.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = shebangBody.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = tokens.first, !first.isEmpty else {
            return InterpreterResolution()
        }

        let locatedInterpreter: String?
        let needsEnvPathDir: Bool
        if first == "/usr/bin/env" || first == "/bin/env" {
            needsEnvPathDir = true
            var argIdx = 1
            while argIdx < tokens.count, tokens[argIdx].hasPrefix("-") {
                argIdx += 1
            }
            guard argIdx < tokens.count else { return InterpreterResolution() }
            let interpName = tokens[argIdx]
            // Accept only a plain executable basename (no path separators or control chars).
            guard !interpName.isEmpty,
                  !interpName.contains("/"),
                  !interpName.contains("\u{0}"),
                  interpName != ".", interpName != ".." else {
                return InterpreterResolution()
            }
            var searchDirs: [String] = []
            for entry in inheritedEnvironment {
                if entry.hasPrefix("PATH=") {
                    searchDirs.append(contentsOf: entry.dropFirst(5).split(separator: ":").map(String.init))
                    break
                }
            }
            for fallback in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] where !searchDirs.contains(fallback) {
                searchDirs.append(fallback)
            }
            var found: String? = nil
            for dir in searchDirs where dir.hasPrefix("/") {
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent(interpName).path
                if fileManager.isExecutableFile(atPath: candidate) {
                    found = candidate
                    break
                }
            }
            locatedInterpreter = found
        } else if first.hasPrefix("/") {
            needsEnvPathDir = false
            locatedInterpreter = fileManager.isExecutableFile(atPath: first) ? first : nil
        } else {
            return InterpreterResolution()
        }

        guard let interpreterPath = locatedInterpreter,
              let resolvedInterp = FencedPathCanonicalizer.resolveCanonical(interpreterPath) else {
            return InterpreterResolution()
        }
        let interpBinDir = URL(fileURLWithPath: resolvedInterp).deletingLastPathComponent().path
        let normBinDir = FencedPathCanonicalizer.normalize(interpBinDir)
        if systemBinDirs.contains(normBinDir) {
            return InterpreterResolution()
        }

        let runtimeDirs = try resolveRuntimeDirectories(forBinary: resolvedInterp, home: canonicalHome, fileManager: fileManager)
        var pathDirs: [String] = []
        if needsEnvPathDir, FencedAgentEnvironmentRule.isSafeExtraPathDir(interpBinDir, realHome: canonicalHome) {
            pathDirs.append(interpBinDir)
        }
        return InterpreterResolution(runtimeDirs: runtimeDirs, pathDirs: pathDirs)
    }

    private static func isNarrowPackageRoot(_ path: String, home: String) -> Bool {
        let norm = FencedPathCanonicalizer.normalize(path)
        guard !FencedPathCanonicalizer.isBroadRoot(path, home: home) else { return false }
        return norm.contains("/cellar/") || norm.contains("/node_modules/") || norm.contains("/libexec/")
    }
}

// MARK: - Persisted Per-Provider Host Approvals (Distinct From Spend Consent)

public struct ProviderHostApprovalRecord: Codable, Equatable, Sendable {
    public var providerId: String
    public var host: String
    public var approvedAt: Date

    public init(providerId: String, host: String, approvedAt: Date) {
        self.providerId = providerId
        self.host = host
        self.approvedAt = approvedAt
    }
}

/// Persisted one-time per-provider host approvals (survives relaunches in an
/// isolated 0600 store file). Fail-closed against symlinked stores and corrupt
/// JSON (never silently overwrites a damaged file, zero 0644 temp-file window,
/// and never mutates in-memory state if persistence fails).
public final class ProviderHostApprovalStore: @unchecked Sendable {
    public enum StoreError: Error, Equatable, Sendable {
        case invalidInput
        case symlinkStoreRefused
        case corruptStoreRefused
        case writeFailed(Int32)
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var records: [String: ProviderHostApprovalRecord] = [:]
    private var unreadableCorruptFile = false

    public init(fileURL: URL) {
        self.fileURL = fileURL
        let loaded = Self.load(from: fileURL)
        self.records = loaded.records
        self.unreadableCorruptFile = loaded.unreadable
    }

    public var isUnreadable: Bool {
        lock.lock(); defer { lock.unlock() }
        return unreadableCorruptFile
    }

    public func isApproved(providerId: String, host: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !unreadableCorruptFile else { return false }
        return records[Self.key(providerId: providerId, host: host)] != nil
    }

    public func approval(providerId: String, host: String) -> ProviderHostApprovalRecord? {
        lock.lock(); defer { lock.unlock() }
        guard !unreadableCorruptFile else { return nil }
        return records[Self.key(providerId: providerId, host: host)]
    }

    public func approvedHosts(for providerId: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard !unreadableCorruptFile else { return [] }
        let norm = providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return records.values
            .filter { $0.providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == norm }
            .map(\.host)
            .sorted()
    }

    @discardableResult
    public func approve(providerId: String, host: String, at date: Date = Date()) throws -> ProviderHostApprovalRecord {
        let cleanProvider = providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanProvider.isEmpty, !cleanHost.isEmpty else {
            throw StoreError.invalidInput
        }
        let record = ProviderHostApprovalRecord(providerId: cleanProvider, host: cleanHost, approvedAt: date)
        lock.lock()
        defer { lock.unlock() }
        guard !unreadableCorruptFile else { throw StoreError.corruptStoreRefused }
        var candidate = records
        candidate[Self.key(providerId: cleanProvider, host: cleanHost)] = record
        try persistLocked(candidate)
        records = candidate
        return record
    }

    public func withdraw(providerId: String, host: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !unreadableCorruptFile else { throw StoreError.corruptStoreRefused }
        var candidate = records
        candidate.removeValue(forKey: Self.key(providerId: providerId, host: host))
        try persistLocked(candidate)
        records = candidate
    }

    private static func key(providerId: String, host: String) -> String {
        let p = providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(p)::\(h)"
    }

    private static func isLeafSymlink(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFLNK
    }

    private static func load(from url: URL) -> (records: [String: ProviderHostApprovalRecord], unreadable: Bool) {
        if isLeafSymlink(url.path) {
            return ([:], true)
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return ([:], false) }
            return ([:], true)
        }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return ([:], true)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = handle.readDataToEndOfFile()
        guard let decoded = try? JSONDecoder().decode([ProviderHostApprovalRecord].self, from: data) else {
            return ([:], true)
        }
        var map: [String: ProviderHostApprovalRecord] = [:]
        for rec in decoded {
            map[Self.key(providerId: rec.providerId, host: rec.host)] = rec
        }
        return (map, false)
    }

    private func persistLocked(_ nextRecords: [String: ProviderHostApprovalRecord]) throws {
        if Self.isLeafSymlink(fileURL.path) {
            throw StoreError.symlinkStoreRefused
        }
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let sorted = nextRecords.values.sorted {
            ($0.providerId, $0.host) < ($1.providerId, $1.host)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sorted)

        let tempURL = parent.appendingPathComponent(".tmp-\(UUID().uuidString).json")
        let fd = open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError.writeFailed(errno) }

        var writeErr: Int32 = 0
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < rawBuf.count {
                let n = write(fd, base + written, rawBuf.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    writeErr = errno
                    break
                }
            }
        }
        if writeErr == 0 {
            _ = fsync(fd)
        }
        _ = close(fd)

        if writeErr != 0 {
            _ = unlink(tempURL.path)
            throw StoreError.writeFailed(writeErr)
        }
        if Self.isLeafSymlink(fileURL.path) {
            _ = unlink(tempURL.path)
            throw StoreError.symlinkStoreRefused
        }
        if rename(tempURL.path, fileURL.path) != 0 {
            let err = errno
            _ = unlink(tempURL.path)
            throw StoreError.writeFailed(err)
        }
    }
}

// MARK: - Requirement #15: Separate In-Memory Per-Launch Metered-Route Spend Confirmation

public struct MeteredRouteIdentifier: Hashable, Equatable, Sendable {
    public var providerId: String
    public var chargeableRoute: String

    public init(providerId: String, chargeableRoute: String) {
        self.providerId = providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.chargeableRoute = chargeableRoute.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public struct MeteredRouteSpendConfirmation: Equatable, Sendable {
    public let route: MeteredRouteIdentifier
    public let confirmedAt: Date
    public let automaticFallbackAllowed: Bool

    fileprivate init(route: MeteredRouteIdentifier, confirmedAt: Date) {
        self.route = route
        self.confirmedAt = confirmedAt
        self.automaticFallbackAllowed = false
    }
}

/// Strictly **in-memory per-launch** spend consent for metered/chargeable cloud routes
/// (e.g. metered Gemini or Muse keys).
///
/// - Completely separate from Claude's section 17 `PaidUsageConfirmationOwner` ("paid usage
///   is off" verification): an active Claude confirmation NEVER satisfies a metered route.
/// - Never persisted to disk, UserDefaults, or Keychain (cleared automatically on relaunch).
/// - Revoked immediately on macOS lock, sleep, screens-sleep, session-resign, and logout/power-off
///   via the same `PaidUsageEndSignals` notification names.
/// - Never fires or succeeds on an automatic fallback (`isAutomaticFallback == true` is always refused).
public final class MeteredRouteSpendConfirmationOwner: @unchecked Sendable {
    private let lock = NSLock()
    private var activeConfirmations: [MeteredRouteIdentifier: MeteredRouteSpendConfirmation] = [:]
    private let distributedCenter: NotificationCenter
    private let workspaceCenter: NotificationCenter
    private var tokens: [NSObjectProtocol] = []
    private var relay: Relay?
    private var observing = false

    /// `workspaceCenter` is required (pass `NSWorkspace.shared.notificationCenter` in the app)
    /// so an isolated default center can never silently swallow lock/sleep/logout signals.
    public init(distributedCenter: NotificationCenter = DistributedNotificationCenter.default(),
                workspaceCenter: NotificationCenter) {
        self.distributedCenter = distributedCenter
        self.workspaceCenter = workspaceCenter
    }

    deinit {
        stopEndSignals()
    }

    public func startEndSignals() {
        lock.lock(); defer { lock.unlock() }
        guard !observing else { return }
        observing = true
        let relay = Relay { [weak self] in self?.revokeAll(reason: .lock) }
        if let distributed = distributedCenter as? DistributedNotificationCenter {
            distributed.addObserver(relay, selector: #selector(Relay.fire(_:)),
                                    name: PaidUsageEndSignals.screenLocked, object: nil,
                                    suspensionBehavior: .deliverImmediately)
        } else {
            distributedCenter.addObserver(relay, selector: #selector(Relay.fire(_:)),
                                          name: PaidUsageEndSignals.screenLocked, object: nil)
        }
        self.relay = relay
        for (name, end) in PaidUsageEndSignals.workspaceEnds {
            tokens.append(workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.revokeAll(reason: end)
            })
        }
    }

    public func stopEndSignals() {
        lock.lock()
        let relay = self.relay
        let tokens = self.tokens
        self.relay = nil
        self.tokens = []
        observing = false
        lock.unlock()
        for token in tokens { workspaceCenter.removeObserver(token) }
        if let relay { distributedCenter.removeObserver(relay) }
    }

    @discardableResult
    public func confirmExplicitly(providerId: String,
                                  chargeableRoute: String,
                                  isAutomaticFallback: Bool = false,
                                  at date: Date = Date()) -> MeteredRouteSpendConfirmation? {
        guard !isAutomaticFallback else { return nil }
        let route = MeteredRouteIdentifier(providerId: providerId, chargeableRoute: chargeableRoute)
        guard !route.providerId.isEmpty, !route.chargeableRoute.isEmpty else { return nil }
        let record = MeteredRouteSpendConfirmation(route: route, confirmedAt: date)
        lock.lock(); defer { lock.unlock() }
        activeConfirmations[route] = record
        return record
    }

    public func isConfirmed(providerId: String,
                            chargeableRoute: String,
                            isAutomaticFallback: Bool = false) -> Bool {
        guard !isAutomaticFallback else { return false }
        let route = MeteredRouteIdentifier(providerId: providerId, chargeableRoute: chargeableRoute)
        guard !route.providerId.isEmpty, !route.chargeableRoute.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        return activeConfirmations[route] != nil
    }

    public func revoke(providerId: String, chargeableRoute: String) {
        let route = MeteredRouteIdentifier(providerId: providerId, chargeableRoute: chargeableRoute)
        lock.lock(); defer { lock.unlock() }
        activeConfirmations.removeValue(forKey: route)
    }

    public func revokeAll(reason: ParticipantConfirmationEnd) {
        _ = reason
        lock.lock(); defer { lock.unlock() }
        activeConfirmations.removeAll()
    }

    private final class Relay: NSObject {
        let action: @Sendable () -> Void
        init(_ action: @escaping @Sendable () -> Void) { self.action = action }
        @objc func fire(_ notification: Notification) { action() }
    }
}

// MARK: - Fenced Agent Process Launch & Lifecycle Orchestrator

public enum FencedAgentWorkerKind: Equatable, Sendable {
    /// Any real provider CLI worker (e.g. "claude", "codex", "gemini", "muse").
    /// Unfenced override is ALWAYS refused before spawn in True Convo Test.
    case realProvider(id: String)
    /// Isolated simulated/fake worker for Test-mode unfenced override proof only.
    case simulatedTestWorker

    var providerIdForGates: String {
        switch self {
        case .realProvider(let id): return id
        case .simulatedTestWorker: return "simulated-test"
        }
    }
}

public struct FencedAgentUnfencedOverrideApproval: Equatable, Sendable {
    public var decisionId: String
    public var actionId: String
    public var digest: String

    public init(decisionId: String, actionId: String, digest: String) {
        self.decisionId = decisionId
        self.actionId = actionId
        self.digest = digest
    }
}

public struct FencedAgentJobRequest: Equatable, Sendable {
    public var jobId: String
    public var workerKind: FencedAgentWorkerKind
    public var workerBinary: String
    public var workerArguments: [String]
    public var workDir: String
    public var readOnly: [String]
    public var toolHome: String?
    public var providerHost: String?
    public var meteredChargeableRoute: String?
    public var isAutomaticFallback: Bool
    public var network: String
    public var proxyPorts: [Int]
    public var denySubprocessExec: Bool
    public var allowedExecBinary: String?
    public var unfencedOverride: FencedAgentUnfencedOverrideApproval?
    public var writable: Bool
    /// Bytes written to the worker's stdin before closing it cleanly (EOF).
    public var stdinData: Data

    public init(jobId: String,
                workerKind: FencedAgentWorkerKind,
                workerBinary: String,
                workerArguments: [String] = [],
                workDir: String,
                readOnly: [String] = [],
                toolHome: String? = nil,
                providerHost: String? = nil,
                meteredChargeableRoute: String? = nil,
                isAutomaticFallback: Bool = false,
                network: String = "proxy",
                proxyPorts: [Int] = [],
                denySubprocessExec: Bool = false,
                allowedExecBinary: String? = nil,
                unfencedOverride: FencedAgentUnfencedOverrideApproval? = nil,
                writable: Bool = true,
                stdinData: Data = Data()) {
        self.jobId = jobId
        self.workerKind = workerKind
        self.workerBinary = workerBinary
        self.workerArguments = workerArguments
        self.workDir = workDir
        self.readOnly = readOnly
        self.toolHome = toolHome
        self.providerHost = providerHost
        self.meteredChargeableRoute = meteredChargeableRoute
        self.isAutomaticFallback = isAutomaticFallback
        self.network = network
        self.proxyPorts = proxyPorts
        self.denySubprocessExec = denySubprocessExec
        self.allowedExecBinary = allowedExecBinary
        self.unfencedOverride = unfencedOverride
        self.writable = writable
        self.stdinData = stdinData
    }
}

public enum FencedAgentLaunchError: Error, Equatable, Sendable {
    /// Requirement #5: Real provider workers are refused unfenced override before spawn.
    case realProviderUnfencedOverrideRefused(providerId: String)
    case invalidRequestPath(String)
    case toolRuntimeResolutionFailed(String)
    case providerHostNotApproved(providerId: String, host: String)
    case meteredSpendNotConfirmed(providerId: String, route: String)
    case automaticFallbackSpendRefused(providerId: String, route: String)
    case unfencedClaimFailed(String)
    case workspaceBusy(String)
    case snapshotCreateFailed(String)
    case profilePlanFailed(String)
    case profileMismatch(String)
    case sbplValidationFailed(FencedSeatbeltError)
    case commandLinePinFailed
    case environmentBuildFailed
    case spawnFailed(String)
    /// Requirement #6: Worker process group did not clear before lock release.
    case processGroupUncleared(jobId: String)
    /// F5: Production `SupervisedFencedAgentSpawner` never runs unfenced jobs; refuse BEFORE claiming approval.
    case unfencedSpawnerUnsupported
    /// F3: A read-only job (`writable: false`) must place its project in `readOnly` outside scratch `workDir`.
    case readOnlyJobRequiresDisjointReadOnlyFolder
}

public struct FencedAgentSpawnSpec: Equatable, Sendable {
    public var jobId: String
    public var fenced: Bool
    public var binary: String
    public var arguments: [String]
    public var workDir: String
    public var environment: [String]
    public var compiledSBPL: String?
    /// Written to worker stdin and then closed (EOF) so stdin-reading CLIs never hang.
    public var stdinData: Data

    public init(jobId: String,
                fenced: Bool,
                binary: String,
                arguments: [String],
                workDir: String,
                environment: [String],
                compiledSBPL: String?,
                stdinData: Data = Data()) {
        self.jobId = jobId
        self.fenced = fenced
        self.binary = binary
        self.arguments = arguments
        self.workDir = workDir
        self.environment = environment
        self.compiledSBPL = compiledSBPL
        self.stdinData = stdinData
    }
}

public struct FencedAgentRunExit: Equatable, Sendable {
    public var cleanExit: Bool
    /// True ONLY when `ParticipantSupervisor` confirmed the entire worker process group
    /// (not merely the leader PID) is empty and reaped.
    public var groupCleared: Bool

    public init(cleanExit: Bool, groupCleared: Bool) {
        self.cleanExit = cleanExit
        self.groupCleared = groupCleared
    }
}

public protocol FencedAgentRunningHandle: AnyObject, Sendable {
    /// Supervisor PID overseeing the worker's process group when backed by `ParticipantSupervisor`.
    var supervisorPid: pid_t? { get }
    func waitForExit() async -> FencedAgentRunExit
    func terminateGroup() async -> Bool
}

public extension FencedAgentRunningHandle {
    var supervisorPid: pid_t? { nil }
}

public protocol FencedAgentSpawning: Sendable {
    /// True ONLY for simulated trial/test spawners capable of executing a simulated-only unfenced job.
    /// Production `SupervisedFencedAgentSpawner` returns `false` so unfenced runs are rejected
    /// BEFORE consuming any single-use approval claim.
    var supportsSimulatedUnfencedOverride: Bool { get }
    func spawn(_ spec: FencedAgentSpawnSpec) async throws -> any FencedAgentRunningHandle
}

public extension FencedAgentSpawning {
    var supportsSimulatedUnfencedOverride: Bool { false }
}

/// Concrete production `FencedAgentSpawning` backed by `ParticipantProcessSpawner`
/// and `ParticipantSupervisor`, bridging `.control(.exit)` + `.control(.cleared)`
/// directly to `FencedAgentRunExit(cleanExit:groupCleared:)`.
public final class SupervisedFencedAgentSpawner: FencedAgentSpawning, @unchecked Sendable {
    private let spawner: ParticipantProcessSpawner
    private let supervisorPath: String
    private let home: String

    public init(supervisorPath: String,
                limits: ParticipantProcessLimits = ParticipantProcessLimits(),
                home: String = NSHomeDirectory()) {
        self.spawner = ParticipantProcessSpawner(limits: limits)
        self.supervisorPath = supervisorPath
        self.home = home
    }

    public func spawn(_ spec: FencedAgentSpawnSpec) async throws -> any FencedAgentRunningHandle {
        let spawned = try spawner.spawn(spec, supervisorPath: supervisorPath, home: home)
        return SupervisedFencedAgentHandle(spawned: spawned)
    }
}

private final class SupervisedFencedAgentHandle: FencedAgentRunningHandle, @unchecked Sendable {
    private let spawned: SpawnedParticipant
    private let exitTask: Task<FencedAgentRunExit, Never>

    init(spawned: SpawnedParticipant) {
        self.spawned = spawned
        self.exitTask = Task {
            var exitStatus: Int32?
            var sawCleared = false
            for await event in spawned.events {
                switch event {
                case .control(.exit(let status)):
                    exitStatus = status
                case .control(.cleared):
                    sawCleared = true
                default:
                    break
                }
            }
            let clean = (exitStatus == 0)
            return FencedAgentRunExit(cleanExit: clean, groupCleared: sawCleared)
        }
    }

    var supervisorPid: pid_t? {
        spawned.supervisorProcessID
    }

    func waitForExit() async -> FencedAgentRunExit {
        await exitTask.value
    }

    func terminateGroup() async -> Bool {
        spawned.sendStop()
        let result = await exitTask.value
        return result.groupCleared
    }
}

public protocol FencedAgentHelperBridging: Sendable {
    func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> String
    func finishDecision(decisionId: String, claimId: String, outcome: String) async throws
    func createSnapshot(jobId: String, workDir: String) async throws
    func finishSnapshot(jobId: String, status: String) async throws
    func listActiveSnapshotJobIds() async throws -> [String]
    func pruneSnapshots(retentionDays: Int) async throws -> Int
    func planProfile(jobId: String,
                     workDir: String,
                     readOnly: [String],
                     tool: String,
                     toolHome: String?,
                     network: String,
                     proxyPorts: [Int],
                     denySubprocessExec: Bool,
                     allowedExecBinary: String?,
                     runtimeDirs: [String]) async throws -> FencedSeatbeltProfile
}

public struct FencedAgentRunOutcome: Equatable, Sendable {
    public var jobId: String
    public var fenced: Bool
    public var snapshotStatus: String
    public var interruptedBySleep: Bool
    public var groupCleared: Bool

    public init(jobId: String, fenced: Bool, snapshotStatus: String, interruptedBySleep: Bool, groupCleared: Bool) {
        self.jobId = jobId
        self.fenced = fenced
        self.snapshotStatus = snapshotStatus
        self.interruptedBySleep = interruptedBySleep
        self.groupCleared = groupCleared
    }
}

/// Orchestrates fenced worker runs with mandatory pre-launch APFS snapshot creation,
/// exclusive writable-workspace locking, real-worker unfenced-override refusal,
/// strict `fence.profile.plan` cross-checking + Swift-side SBPL compilation/verification,
/// `NSWorkspace.willSleepNotification` race-free worker teardown (`sleepEpoch`),
/// `groupCleared`-gated finish, and crash recovery of interrupted active jobs.
/// Private `0700` per-job PID/PGID registry so startup crash recovery can verify that a
/// prior fenced worker's supervisor and process group are actually dead before marking an
/// `"active"` Undo snapshot `"interrupted"` and releasing the workspace lock (Requirement #6).
public final class FencedWorkerProcessRegistry: Sendable {
    private struct Record: Codable {
        var jobId: String
        var supervisorPid: Int32
        var workerPgid: Int32?
    }

    private let directoryURL: URL
    private let isPidAlive: @Sendable (pid_t) -> Bool
    private let groupMembers: @Sendable (pid_t) -> [pid_t]?

    public init(directoryURL: URL,
                isPidAlive: @escaping @Sendable (pid_t) -> Bool = { pid in
                    guard pid > 0 else { return false }
                    if kill(pid, 0) == 0 { return true }
                    return errno == EPERM
                },
                groupMembers: @escaping @Sendable (pid_t) -> [pid_t]? = { pgid in
                    ProcessGroupProbe.members(of: pgid)
                }) {
        self.directoryURL = directoryURL
        self.isPidAlive = isPidAlive
        self.groupMembers = groupMembers
    }

    private func ensurePrivateDirectory() -> Bool {
        var info = stat()
        if lstat(directoryURL.path, &info) == 0 {
            return (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
        }
        return mkdir(directoryURL.path, 0o700) == 0
    }

    private func recordURL(forJobId jobId: String) -> URL? {
        guard FencedSeatbeltCompiler.isValidJobId(jobId) else { return nil }
        return directoryURL.appendingPathComponent("\(jobId).pid")
    }

    public func record(jobId: String, supervisorPid: pid_t, workerPgid: pid_t? = nil) {
        guard supervisorPid > 0, ensurePrivateDirectory(), let target = recordURL(forJobId: jobId) else { return }
        let rec = Record(jobId: jobId, supervisorPid: supervisorPid, workerPgid: workerPgid)
        guard let data = try? JSONEncoder().encode(rec) else { return }
        let tmp = directoryURL.appendingPathComponent(".\(jobId).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        let wrote = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let n = write(fd, base.advanced(by: offset), raw.count - offset)
                if n > 0 { offset += n } else if n < 0, errno == EINTR { continue } else { return false }
            }
            return true
        }
        _ = close(fd)
        guard wrote, rename(tmp.path, target.path) == 0 else {
            _ = unlink(tmp.path)
            return
        }
    }

    public func clear(jobId: String) {
        guard let target = recordURL(forJobId: jobId) else { return }
        _ = unlink(target.path)
    }

    /// Returns `true` if the recorded supervisor PID or worker process group is still alive
    /// (or if the marker file is a symlink/unreadable/corrupt — fail closed so crash recovery
    /// never releases a workspace while a worker may still be writing).
    public func isJobStillAlive(_ jobId: String) -> Bool {
        guard let target = recordURL(forJobId: jobId) else { return true }
        var info = stat()
        if lstat(target.path, &info) != 0 {
            return errno != ENOENT
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else {
            return true
        }
        let fd = open(target.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return true }
        defer { _ = close(fd) }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &buf, buf.count)
        guard n > 0, n < buf.count else { return true }
        guard let rec = try? JSONDecoder().decode(Record.self, from: Data(buf[0..<n])),
              rec.jobId == jobId, rec.supervisorPid > 0 else {
            return true
        }
        if isPidAlive(rec.supervisorPid) {
            return true
        }
        if let pgid = rec.workerPgid, pgid > 0 {
            guard let members = groupMembers(pgid) else {
                // Probe failure -> fail closed.
                return true
            }
            if !members.isEmpty {
                return true
            }
        }
        return false
    }
}

public actor FencedAgentLauncher {
    private let helper: any FencedAgentHelperBridging
    private let spawner: any FencedAgentSpawning
    private let hostApprovals: ProviderHostApprovalStore
    private let meteredSpend: MeteredRouteSpendConfirmationOwner
    private let workspaceCenter: NotificationCenter
    private let allowUnfilteredNetwork: Bool
    private let home: String
    private let expectedFenceCode: String?
    private let requiredProtectedStorePaths: [String]
    private let processRegistry: FencedWorkerProcessRegistry?
    private let runtimeDirResolver: @Sendable (String, String) throws -> [String]

    /// Canonical writable folders currently locked by an active or uncleared worker.
    private var lockedWorkDirs: [String: String] = [:] // jobId -> canonicalWorkDir
    private var activeHandles: [String: any FencedAgentRunningHandle] = [:]
    private var sleepInterruptedJobs: Set<String> = []
    private var sleepEpoch: UInt64 = 0
    private var sleepObserver: NSObjectProtocol?

    /// `workspaceCenter` is required (pass `NSWorkspace.shared.notificationCenter` in the app).
    public init(helper: any FencedAgentHelperBridging,
                spawner: any FencedAgentSpawning,
                hostApprovals: ProviderHostApprovalStore,
                meteredSpend: MeteredRouteSpendConfirmationOwner,
                workspaceCenter: NotificationCenter,
                allowUnfilteredNetwork: Bool = false,
                home: String = NSHomeDirectory(),
                expectedFenceCode: String? = nil,
                requiredProtectedStorePaths: [String] = [],
                processRegistry: FencedWorkerProcessRegistry? = nil,
                runtimeDirResolver: @escaping @Sendable (String, String) throws -> [String] = { bin, h in
                    try FencedToolRuntimeResolver.resolveRuntimeDirectories(forBinary: bin, home: h)
                }) {
        self.helper = helper
        self.spawner = spawner
        self.hostApprovals = hostApprovals
        self.meteredSpend = meteredSpend
        self.workspaceCenter = workspaceCenter
        self.allowUnfilteredNetwork = allowUnfilteredNetwork
        self.home = home
        self.expectedFenceCode = expectedFenceCode
        self.requiredProtectedStorePaths = requiredProtectedStorePaths
        self.processRegistry = processRegistry
        self.runtimeDirResolver = runtimeDirResolver
    }

    public func startSleepObserver() {
        guard sleepObserver == nil else { return }
        sleepObserver = workspaceCenter.addObserver(
            forName: PaidUsageEndSignals.willSleep,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.handleSystemSleep() }
        }
    }

    public func stopSleepObserver() {
        if let token = sleepObserver {
            workspaceCenter.removeObserver(token)
            sleepObserver = nil
        }
    }

    /// Terminates all active workers on macOS sleep and bumps `sleepEpoch` so any
    /// worker mid-spawn is also terminated immediately upon returning from `spawn`.
    public func handleSystemSleep() async {
        sleepEpoch &+= 1
        let running = activeHandles
        for (jobId, handle) in running {
            sleepInterruptedJobs.insert(jobId)
            _ = await handle.terminateGroup()
        }
    }

    /// Startup crash recovery: marks dead `"active"` snapshots as `"interrupted"` so
    /// post-crash edits are protected until the owner confirms Undo.
    @discardableResult
    public func recoverInterruptedActiveSnapshots(isJobStillAlive: @Sendable (String) -> Bool = { _ in false }) async throws -> [String] {
        let activeIds = try await helper.listActiveSnapshotJobIds()
        var recovered: [String] = []
        for jobId in activeIds where !isJobStillAlive(jobId) {
            try await helper.finishSnapshot(jobId: jobId, status: "interrupted")
            recovered.append(jobId)
        }
        return recovered
    }

    public func isWorkspaceLocked(forJobId jobId: String) -> Bool {
        lockedWorkDirs[jobId] != nil
    }

    /// Launches and supervises one fenced (or simulated-only unfenced) job end-to-end.
    public func run(_ request: FencedAgentJobRequest,
                    inheritedEnvironment: [String] = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }) async throws -> FencedAgentRunOutcome {
        let startSleepEpoch = sleepEpoch

        // 1. Requirement #5 & F5: Real provider workers are ALWAYS refused unfenced override BEFORE spawn,
        //    and unsupported spawners are refused BEFORE consuming any single-use decision claim.
        if request.unfencedOverride != nil {
            if case .realProvider(let providerId) = request.workerKind {
                throw FencedAgentLaunchError.realProviderUnfencedOverrideRefused(providerId: providerId)
            }
            guard spawner.supportsSimulatedUnfencedOverride else {
                throw FencedAgentLaunchError.unfencedSpawnerUnsupported
            }
        }

        // 2. Validate request paths BEFORE snapshot creation, host/spend checks, or simulated spawn.
        try validateRequestPaths(request)

        // 3. Provider host approval & separate in-memory metered-route spend consent (Requirement #15).
        if case .realProvider(let providerId) = request.workerKind, request.network != "none" {
            let trimmedHost = (request.providerHost ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty, hostApprovals.isApproved(providerId: providerId, host: trimmedHost) else {
                throw FencedAgentLaunchError.providerHostNotApproved(providerId: providerId, host: trimmedHost)
            }
        }
        if let rawRoute = request.meteredChargeableRoute {
            let providerId = request.workerKind.providerIdForGates
            let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines)
            if request.isAutomaticFallback {
                throw FencedAgentLaunchError.automaticFallbackSpendRefused(providerId: providerId, route: route)
            }
            guard !route.isEmpty,
                  meteredSpend.isConfirmed(providerId: providerId, chargeableRoute: route, isAutomaticFallback: false) else {
                throw FencedAgentLaunchError.meteredSpendNotConfirmed(providerId: providerId, route: route)
            }
        }

        // 4. Requirement #10: Resolve and validate installed tool runtime directories (plus any
        //    non-system `#!` shebang interpreter such as Homebrew `node`) for fenced runs.
        var resolvedToolRuntimeDirs: [String] = []
        var resolvedInterpreterPathDirs: [String] = []
        if request.unfencedOverride == nil {
            do {
                resolvedToolRuntimeDirs = try runtimeDirResolver(request.workerBinary, home)
                let interp = try FencedToolRuntimeResolver.resolveShebangInterpreter(
                    forBinary: request.workerBinary,
                    inheritedEnvironment: inheritedEnvironment,
                    home: home
                )
                for dir in interp.runtimeDirs where !resolvedToolRuntimeDirs.contains(dir) {
                    resolvedToolRuntimeDirs.append(dir)
                }
                resolvedInterpreterPathDirs = interp.pathDirs
            } catch {
                throw FencedAgentLaunchError.toolRuntimeResolutionFailed(String(describing: error))
            }
        }

        // 5. Exclusive writable-folder isolation (blocks concurrent writers AND uncleared-group locks).
        //    Because canonical Seatbelt SBPL always grants `file-write*` to `workDir`, EVERY launch
        //    locks AND snapshots `workDir`. For `writable == false`, the target project must sit in
        //    `readOnly` strictly disjoint from scratch `workDir` (F3).
        guard let canonicalWork = FencedPathCanonicalizer.resolveCanonical(request.workDir) else {
            throw FencedAgentLaunchError.invalidRequestPath(request.workDir)
        }
        if !request.writable {
            guard !request.readOnly.isEmpty else {
                throw FencedAgentLaunchError.readOnlyJobRequiresDisjointReadOnlyFolder
            }
            for ro in request.readOnly {
                guard let canonicalRO = FencedPathCanonicalizer.resolveCanonical(ro),
                      !FencedPathCanonicalizer.pathsOverlap(canonicalWork, canonicalRO) else {
                    throw FencedAgentLaunchError.readOnlyJobRequiresDisjointReadOnlyFolder
                }
            }
        }
        for (_, existingWork) in lockedWorkDirs where FencedPathCanonicalizer.pathsOverlap(canonicalWork, existingWork) {
            throw FencedAgentLaunchError.workspaceBusy(request.workDir)
        }
        lockedWorkDirs[request.jobId] = canonicalWork

        var releaseLockOnExit = true
        defer {
            if releaseLockOnExit {
                lockedWorkDirs.removeValue(forKey: request.jobId)
            }
            activeHandles.removeValue(forKey: request.jobId)
            sleepInterruptedJobs.remove(request.jobId)
        }

        // 6. Consume single-use unfenced override claim (simulated test worker ONLY).
        var claimedOverride: (decisionId: String, claimId: String)?
        if let overrideApproval = request.unfencedOverride {
            do {
                let claimId = try await helper.claimDecision(
                    decisionId: overrideApproval.decisionId,
                    actionId: overrideApproval.actionId,
                    digest: overrideApproval.digest
                )
                claimedOverride = (overrideApproval.decisionId, claimId)
            } catch {
                throw FencedAgentLaunchError.unfencedClaimFailed(String(describing: error))
            }
        }

        // 7. Mandatory pre-launch APFS snapshot creation before EVERY launch whose `workDir` is writable in Seatbelt (F3).
        do {
            try await helper.createSnapshot(jobId: request.jobId, workDir: request.workDir)
        } catch {
            if let claimed = claimedOverride {
                try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "failed")
            }
            throw FencedAgentLaunchError.snapshotCreateFailed(String(describing: error))
        }

        // 8. Plan, cross-check against request, and compile/verify canonical Seatbelt SBPL.
        let spec: FencedAgentSpawnSpec
        if request.unfencedOverride == nil {
            let toolName: String
            switch request.workerKind {
            case .realProvider(let id): toolName = id
            case .simulatedTestWorker: toolName = "none"
            }
            let plannedProfile: FencedSeatbeltProfile
            do {
                plannedProfile = try await helper.planProfile(
                    jobId: request.jobId,
                    workDir: request.workDir,
                    readOnly: request.readOnly,
                    tool: toolName,
                    toolHome: request.toolHome,
                    network: request.network,
                    proxyPorts: request.proxyPorts,
                    denySubprocessExec: request.denySubprocessExec,
                    allowedExecBinary: request.allowedExecBinary,
                    runtimeDirs: resolvedToolRuntimeDirs
                )
            } catch {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.profilePlanFailed(String(describing: error))
            }

            // Cross-check every security-critical field of the helper's reply against `request`,
            // `expectedFenceCode`, `requiredProtectedStorePaths`, and `resolvedToolRuntimeDirs` (F1 + F2),
            // and ensure trusted resolved runtime roots reach the compiled SBPL.
            let compiledProfile: FencedSeatbeltProfile
            do {
                compiledProfile = try verifyAndFinalizePlannedProfile(
                    plannedProfile,
                    matches: request,
                    resolvedRuntimeDirs: resolvedToolRuntimeDirs
                )
            } catch let mismatch as FencedAgentLaunchError {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw mismatch
            }

            let sbpl: String
            do {
                sbpl = try FencedSeatbeltCompiler.compile(compiledProfile, allowUnfilteredNetwork: allowUnfilteredNetwork)
            } catch let sbplErr as FencedSeatbeltError {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.sbplValidationFailed(sbplErr)
            } catch {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.profilePlanFailed(String(describing: error))
            }

            guard let env = FencedAgentEnvironmentRule.build(
                inherited: inheritedEnvironment,
                workDir: request.workDir,
                toolHome: request.toolHome,
                proxyPort: request.proxyPorts.first,
                extraPathDirs: resolvedInterpreterPathDirs,
                realHome: home
            ) else {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.environmentBuildFailed
            }

            let args = FencedAgentCommandLineRule.arguments(
                sbpl: sbpl,
                workerBinary: request.workerBinary,
                workerArguments: request.workerArguments
            )
            guard FencedAgentCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: args, realHome: home) else {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                throw FencedAgentLaunchError.commandLinePinFailed
            }

            spec = FencedAgentSpawnSpec(
                jobId: request.jobId,
                fenced: true,
                binary: NetworkBlockRule.toolPath,
                arguments: args,
                workDir: request.workDir,
                environment: env,
                compiledSBPL: sbpl,
                stdinData: request.stdinData
            )
        } else {
            // Simulated unfenced override (exclusively `.simulatedTestWorker`).
            guard let env = FencedAgentEnvironmentRule.build(
                inherited: inheritedEnvironment,
                workDir: request.workDir,
                toolHome: request.toolHome,
                proxyPort: request.proxyPorts.first,
                extraPathDirs: resolvedInterpreterPathDirs,
                realHome: home
            ) else {
                try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
                if let claimed = claimedOverride {
                    try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "failed")
                }
                throw FencedAgentLaunchError.environmentBuildFailed
            }
            spec = FencedAgentSpawnSpec(
                jobId: request.jobId,
                fenced: false,
                binary: request.workerBinary,
                arguments: request.workerArguments,
                workDir: request.workDir,
                environment: env,
                compiledSBPL: nil,
                stdinData: request.stdinData
            )
        }

        // 9. Spawn supervised worker (with sleepEpoch race check).
        if sleepEpoch != startSleepEpoch {
            try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
            if let claimed = claimedOverride {
                try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "failed")
            }
            return FencedAgentRunOutcome(
                jobId: request.jobId,
                fenced: spec.fenced,
                snapshotStatus: "interrupted",
                interruptedBySleep: true,
                groupCleared: true
            )
        }

        let handle: any FencedAgentRunningHandle
        do {
            handle = try await spawner.spawn(spec)
        } catch {
            try? await helper.finishSnapshot(jobId: request.jobId, status: "interrupted")
            if let claimed = claimedOverride {
                try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "failed")
            }
            throw FencedAgentLaunchError.spawnFailed(String(describing: error))
        }
        activeHandles[request.jobId] = handle
        if let supPid = handle.supervisorPid {
            processRegistry?.record(jobId: request.jobId, supervisorPid: supPid)
        }

        // Close actor-reentrancy gap: if macOS sleep arrived while `spawner.spawn` was suspended,
        // terminate the freshly spawned group immediately and mark it sleep-interrupted.
        if sleepEpoch != startSleepEpoch {
            sleepInterruptedJobs.insert(request.jobId)
            _ = await handle.terminateGroup()
        }

        // 10. Wait for exit & REQUIRE `groupCleared == true` before calling finish or releasing workspace lock (Req #6).
        let exit = await handle.waitForExit()
        let interruptedBySleep = sleepInterruptedJobs.contains(request.jobId)

        guard exit.groupCleared else {
            releaseLockOnExit = false
            if let claimed = claimedOverride {
                try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: "unknown")
            }
            throw FencedAgentLaunchError.processGroupUncleared(jobId: request.jobId)
        }
        processRegistry?.clear(jobId: request.jobId)

        let finalSnapshotStatus = (exit.cleanExit && !interruptedBySleep) ? "completed" : "interrupted"
        let decisionOutcome = (exit.cleanExit && !interruptedBySleep) ? "done" : "failed"

        var snapshotFinishError: Error?
        do {
            try await helper.finishSnapshot(jobId: request.jobId, status: finalSnapshotStatus)
        } catch {
            snapshotFinishError = error
        }
        if let claimed = claimedOverride {
            try? await helper.finishDecision(decisionId: claimed.decisionId, claimId: claimed.claimId, outcome: decisionOutcome)
        }
        if let snapshotFinishError {
            throw snapshotFinishError
        }

        return FencedAgentRunOutcome(
            jobId: request.jobId,
            fenced: spec.fenced,
            snapshotStatus: finalSnapshotStatus,
            interruptedBySleep: interruptedBySleep,
            groupCleared: true
        )
    }

    private func validateRequestPaths(_ request: FencedAgentJobRequest) throws {
        func requireSafeNarrowPath(_ path: String) throws {
            guard EngineHelperCommandLineRule.isValidPath(path),
                  !FencedPathCanonicalizer.isBroadRoot(path, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(path, home: home) else {
                throw FencedAgentLaunchError.invalidRequestPath(path)
            }
        }
        try requireSafeNarrowPath(request.workDir)
        for ro in request.readOnly { try requireSafeNarrowPath(ro) }
        if let th = request.toolHome { try requireSafeNarrowPath(th) }
        guard EngineHelperCommandLineRule.isValidPath(request.workerBinary),
              !FencedPathCanonicalizer.overlapsRealTca(request.workerBinary, home: home) else {
            throw FencedAgentLaunchError.invalidRequestPath(request.workerBinary)
        }
        if let execBin = request.allowedExecBinary {
            guard EngineHelperCommandLineRule.isValidPath(execBin),
                  !FencedPathCanonicalizer.overlapsRealTca(execBin, home: home) else {
                throw FencedAgentLaunchError.invalidRequestPath(execBin)
            }
        }
    }

    private func verifyAndFinalizePlannedProfile(_ planned: FencedSeatbeltProfile,
                                                 matches request: FencedAgentJobRequest,
                                                 resolvedRuntimeDirs: [String]) throws -> FencedSeatbeltProfile {
        func norm(_ path: String) -> String {
            FencedPathCanonicalizer.normalize(FencedPathCanonicalizer.resolveCanonical(path) ?? path)
        }
        guard planned.jobId == request.jobId else {
            throw FencedAgentLaunchError.profileMismatch("jobId")
        }
        guard norm(planned.workDir) == norm(request.workDir) else {
            throw FencedAgentLaunchError.profileMismatch("workDir")
        }
        guard Set(planned.readOnly.map(norm)) == Set(request.readOnly.map(norm)) else {
            throw FencedAgentLaunchError.profileMismatch("readOnly")
        }
        guard planned.toolHome.map(norm) == request.toolHome.map(norm) else {
            throw FencedAgentLaunchError.profileMismatch("toolHome")
        }
        guard planned.network == request.network else {
            throw FencedAgentLaunchError.profileMismatch("network")
        }
        guard planned.proxyPorts == request.proxyPorts else {
            throw FencedAgentLaunchError.profileMismatch("proxyPorts")
        }
        guard planned.denySubprocessExec == request.denySubprocessExec else {
            throw FencedAgentLaunchError.profileMismatch("denySubprocessExec")
        }
        guard planned.allowedExecBinary.map(norm) == request.allowedExecBinary.map(norm) else {
            throw FencedAgentLaunchError.profileMismatch("allowedExecBinary")
        }
        // Every writable toolDir MUST sit strictly inside request.toolHome (or be empty when toolHome is nil).
        if let reqToolHome = request.toolHome {
            guard let canonicalToolHome = FencedPathCanonicalizer.resolveCanonical(reqToolHome) else {
                throw FencedAgentLaunchError.profileMismatch("toolHome")
            }
            for dir in planned.toolDirs {
                guard let canonicalDir = FencedPathCanonicalizer.resolveCanonical(dir),
                      FencedPathCanonicalizer.isSameOrInside(canonicalDir, directory: canonicalToolHome),
                      !FencedPathCanonicalizer.overlapsRealTca(canonicalDir, home: home) else {
                    throw FencedAgentLaunchError.profileMismatch("toolDirs")
                }
            }
        } else {
            guard planned.toolDirs.isEmpty else {
                throw FencedAgentLaunchError.profileMismatch("toolDirs")
            }
        }

        // F1: Verify `fenceCode` matches the pinned helper's own `tools/fence` when configured, and never overlaps ~/.tca.
        if FencedPathCanonicalizer.overlapsRealTca(planned.fenceCode, home: home) {
            throw FencedAgentLaunchError.profileMismatch("fenceCode")
        }
        if let expectedFenceCode, norm(planned.fenceCode) != norm(expectedFenceCode) {
            throw FencedAgentLaunchError.profileMismatch("fenceCode")
        }

        // F1: Verify EVERY required app/helper store path is covered by `planned.protectedDirs`
        //     (decisions dir/store/journal, trace.db + WAL/SHM, memory.db + WAL/SHM, vault, snapshotsDir).
        let canonicalProtectedDirs = planned.protectedDirs.compactMap { FencedPathCanonicalizer.resolveCanonical($0) }
        for reqStore in requiredProtectedStorePaths {
            guard let canonicalReq = FencedPathCanonicalizer.resolveCanonical(reqStore) else {
                throw FencedAgentLaunchError.profileMismatch("protectedDirs")
            }
            let covered = canonicalProtectedDirs.contains { FencedPathCanonicalizer.isSameOrInside(canonicalReq, directory: $0) }
            guard covered else {
                throw FencedAgentLaunchError.profileMismatch("protectedDirs")
            }
        }

        // F1 + F2: Validate resolved tool runtime dirs and refuse ANY helper-invented untrusted runtimeDir
        //          or any runtimeDir overlapping workDir, protectedDirs, broad roots, or ~/.tca.
        //          Trusted helper runtime dirs are strictly limited to resolved tool runtime roots
        //          plus the canonical `RUNTIME_HOME_DIRS` under `home` (never e.g. `~/Documents`).
        let canonicalWorkDir = FencedPathCanonicalizer.resolveCanonical(planned.workDir) ?? planned.workDir
        var trustedRuntimeNorms = Set<String>()
        for rel in FencedSeatbeltCompiler.canonicalRuntimeHomeDirs {
            let candidate = "\(home)/\(rel)"
            if let canonicalCandidate = FencedPathCanonicalizer.resolveCanonical(candidate),
               !FencedPathCanonicalizer.isBroadRoot(canonicalCandidate, home: home),
               !FencedPathCanonicalizer.overlapsRealTca(canonicalCandidate, home: home),
               !FencedPathCanonicalizer.pathsOverlap(canonicalCandidate, canonicalWorkDir),
               !canonicalProtectedDirs.contains(where: { FencedPathCanonicalizer.pathsOverlap(canonicalCandidate, $0) }) {
                trustedRuntimeNorms.insert(FencedPathCanonicalizer.normalize(canonicalCandidate))
            }
        }
        var mergedRuntimeDirs: [String] = []
        var seenMergedNorms = Set<String>()
        for dir in resolvedRuntimeDirs {
            guard let canonicalDir = FencedPathCanonicalizer.resolveCanonical(dir),
                  !FencedPathCanonicalizer.isBroadRoot(dir, home: home),
                  !FencedPathCanonicalizer.isBroadRoot(canonicalDir, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(dir, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(canonicalDir, home: home),
                  !FencedPathCanonicalizer.pathsOverlap(canonicalDir, canonicalWorkDir),
                  !canonicalProtectedDirs.contains(where: { FencedPathCanonicalizer.pathsOverlap(canonicalDir, $0) }) else {
                throw FencedAgentLaunchError.toolRuntimeResolutionFailed(dir)
            }
            let n = FencedPathCanonicalizer.normalize(canonicalDir)
            trustedRuntimeNorms.insert(n)
            if seenMergedNorms.insert(n).inserted {
                mergedRuntimeDirs.append(canonicalDir)
            }
        }
        for dir in planned.runtimeDirs {
            guard let canonicalDir = FencedPathCanonicalizer.resolveCanonical(dir),
                  !FencedPathCanonicalizer.isBroadRoot(dir, home: home),
                  !FencedPathCanonicalizer.isBroadRoot(canonicalDir, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(dir, home: home),
                  !FencedPathCanonicalizer.overlapsRealTca(canonicalDir, home: home),
                  !FencedPathCanonicalizer.pathsOverlap(canonicalDir, canonicalWorkDir),
                  !canonicalProtectedDirs.contains(where: { FencedPathCanonicalizer.pathsOverlap(canonicalDir, $0) }) else {
                throw FencedAgentLaunchError.profileMismatch("runtimeDirs")
            }
            let n = FencedPathCanonicalizer.normalize(canonicalDir)
            // Every helper-returned runtimeDir must belong to the trusted allowlist (resolved tool
            // runtime dirs or canonical RUNTIME_HOME_DIRS) so a buggy/tampered helper reply can NEVER
            // widen read access to e.g. ~/Documents!
            guard trustedRuntimeNorms.contains(n) else {
                throw FencedAgentLaunchError.profileMismatch("runtimeDirs")
            }
            if seenMergedNorms.insert(n).inserted {
                mergedRuntimeDirs.append(canonicalDir)
            }
        }

        var finalized = planned
        finalized.runtimeDirs = mergedRuntimeDirs
        return finalized
    }
}

// MARK: - Automatic Startup + 24-Hour 30-Day Snapshot Prune Scheduler

public actor FencedSnapshotPruneScheduler {
    public static let defaultRetentionDays = 30
    public static let defaultInterval: Duration = .seconds(24 * 60 * 60)

    private let helper: any FencedAgentHelperBridging
    private let retentionDays: Int
    private let interval: Duration
    private var loopTask: Task<Void, Never>?
    public private(set) var pruneRuns = 0
    public private(set) var totalRemoved = 0

    public init(helper: any FencedAgentHelperBridging,
                retentionDays: Int = defaultRetentionDays,
                interval: Duration = defaultInterval) {
        self.helper = helper
        self.retentionDays = retentionDays
        self.interval = interval
    }

    /// Runs one immediate startup prune and schedules periodic 24-hour prunes while active.
    public func start() async {
        guard loopTask == nil else { return }
        await runPruneOnce()
        let sleepInterval = interval
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: sleepInterval)
                guard !Task.isCancelled, let self else { return }
                await self.runPruneOnce()
            }
        }
    }

    public func stop() {
        loopTask?.cancel()
        loopTask = nil
    }

    @discardableResult
    public func runPruneOnce() async -> Int {
        do {
            let removed = try await helper.pruneSnapshots(retentionDays: retentionDays)
            pruneRuns += 1
            totalRemoved += removed
            return removed
        } catch {
            return 0
        }
    }
}
