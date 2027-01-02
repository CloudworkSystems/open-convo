import Darwin
import Foundation
import ParticipantProcess
import ParticipantSupervisorCore

/// Where True Convo Test finds the helper, as the owner set it.
public struct EngineHelperSettings: Equatable, Sendable {
    public var nodePath: String
    public var helperPath: String
    /// A separate logbook of invented jobs, never the engine's real one.
    public var logbookPath: String
    /// Optional Contract v2 test memory vault and read-only memory database settings.
    /// Nil (or either path empty) keeps the helper on Contract v1 (Runs only).
    public var memory: EngineHelperMemorySettings?
    /// Optional Contract v3 test safety-fence settings (decisions dir/store, snapshots dir, toolHome).
    /// Nil (or required paths unset) keeps the helper on Contract v1 or v2 while Decision Inbox reads "Not set up yet".
    public var fence: EngineHelperFenceSettings?
    /// Optional Contract v4 test meeting rooms settings (`--rooms-dir`, `--keys`, `*.test` service).
    /// Nil (or empty `roomsDir`) preserves exact v1 / v2 / v3 startup; setting `roomsDir` without
    /// valid logbook + memory + fence prerequisites refuses startup cleanly instead of downgrading.
    public var rooms: EngineHelperRoomsSettings?
    /// Optional Contract v5 test build safe settings (`--factory-dir`, `--keys`, `*.test` service).
    /// Nil (or empty `factoryDir`) preserves exact v1 / v2 / v3 / v4 startup; setting `factoryDir`
    /// without valid logbook + memory + fence + rooms prerequisites refuses startup cleanly.
    public var factory: EngineHelperFactorySettings?
    /// Owner trial only: start the helper so it never answers.
    public var stopAnswering: Bool

    public init(nodePath: String, helperPath: String, logbookPath: String,
                memory: EngineHelperMemorySettings? = nil,
                fence: EngineHelperFenceSettings? = nil,
                rooms: EngineHelperRoomsSettings? = nil,
                factory: EngineHelperFactorySettings? = nil,
                stopAnswering: Bool = false) {
        self.nodePath = nodePath
        self.helperPath = helperPath
        self.logbookPath = logbookPath
        self.memory = memory
        self.fence = fence
        self.rooms = rooms
        self.factory = factory
        self.stopAnswering = stopAnswering
    }

    /// The engine's real logbook, which Test never reads.
    public static var realLogbookPath: String { NSHomeDirectory() + "/.tca/trace.db" }

    /// `path` with links resolved: the file itself if it exists, else its
    /// folder with the name added. Nil for a path that isn't absolute.
    static func resolved(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        func real(_ p: String) -> String? {
            guard let pointer = realpath(p, nil) else { return nil }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        if let full = real(path) { return full }
        let url = URL(fileURLWithPath: path)
        guard let folder = real(url.deletingLastPathComponent().path) else { return url.standardizedFileURL.path }
        return folder + "/" + url.lastPathComponent
    }

    /// Nil when the helper may be started; otherwise the status to show.
    /// When `memory` is set to a disallowed path (real vault, real `memory.db`, real Keychain,
    /// or invalid path), refuses to start the helper at all so real data is never touched.
    /// When `memory` is nil or has an empty path (`.notSet`), Runs continues in Contract v1.
    public func refusal(realLogbook: String = EngineHelperSettings.realLogbookPath,
                        realVaultDir: String = EngineHelperMemorySettings.realVaultDir,
                        realMemoryDbPath: String = EngineHelperMemorySettings.realMemoryDbPath,
                        home: String = NSHomeDirectory(),
                        fileManager: FileManager = .default) -> EngineHelperStatus? {
        let logbook = logbookPath.trimmingCharacters(in: .whitespaces)
        // Contract v5 cumulative check: when `--factory-dir` is configured (or factory key settings are
        // disallowed in Test mode), refuse half-configured or unsafe v5 settings cleanly instead of
        // silently downgrading to v1/v2/v3/v4. When `factory` is nil or `.notSet`, preserve v1-v4 rules.
        if let factory {
            let v5Check = factory.validateCumulativeV5Startup(
                logbookPath: logbookPath,
                memorySettings: memory,
                fenceSettings: fence,
                roomsSettings: rooms,
                allowRealKeychain: false,
                home: home
            )
            if let v5Check, v5Check != .notSet {
                return .factoryRefused(v5Check)
            }
        }
        // Contract v4 cumulative check: when `--rooms-dir` is configured (or rooms key settings are
        // disallowed in Test mode), refuse half-configured or unsafe v4 settings cleanly instead of
        // silently downgrading to v1/v2/v3. When `rooms` is nil or `.notSet`, preserve exact v1/v2/v3 rules.
        if let rooms {
            let v4Check = rooms.validateCumulativeV4Startup(
                memorySettings: memory,
                fenceSettings: fence,
                logbookPath: logbook,
                allowRealKeychain: false,
                home: home
            )
            if let v4Check, v4Check != .notSet {
                return .roomsRefused(v4Check)
            }
        }
        guard !logbook.isEmpty, let mine = Self.resolved(logbook),
              EngineHelperCommandLineRule.isValidPath(logbook) else { return .notSet }
        if let real = Self.resolved(realLogbook), real == mine { return .notSet }
        if let memory, let memoryRefusal = memory.refusal(allowRealKeychain: false,
                                                          realVaultDir: realVaultDir,
                                                          realMemoryDbPath: realMemoryDbPath),
           memoryRefusal != .notSet {
            return .memoryRefused(memoryRefusal)
        }
        var otherStores = [logbook]
        if let memory {
            if !memory.vaultDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                otherStores.append(memory.vaultDir)
            }
            if !memory.memoryDbPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                otherStores.append(memory.memoryDbPath)
            }
        }
        if let rooms, !rooms.roomsDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            otherStores.append(rooms.roomsDir)
        }
        if let factory, !factory.factoryDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            otherStores.append(factory.factoryDir)
        }
        if let fence, let fenceRefusal = fence.refusal(allowRealKeychain: false,
                                                       home: home,
                                                       otherProtectedStorePaths: otherStores),
           fenceRefusal != .notSet {
            return .fenceRefused(fenceRefusal)
        }
        guard EngineHelperCommandLineRule.isValidPath(nodePath), fileManager.isExecutableFile(atPath: nodePath) else {
            return .notFound(path: nodePath)
        }
        guard EngineHelperCommandLineRule.isValidPath(helperPath),
              helperPath.hasSuffix(".js") || helperPath.hasSuffix(".mjs"),
              fileManager.fileExists(atPath: helperPath) else { return .notFound(path: helperPath) }
        return nil
    }

    /// Validated Contract v2 memory launch configuration, or nil when memory paths are unset
    /// or refused (never returns a disallowed path or real Keychain mode).
    public func validatedMemoryLaunch(realVaultDir: String = EngineHelperMemorySettings.realVaultDir,
                                      realMemoryDbPath: String = EngineHelperMemorySettings.realMemoryDbPath) -> EngineHelperMemoryLaunch? {
        guard let memory,
              memory.refusal(allowRealKeychain: false,
                             realVaultDir: realVaultDir,
                             realMemoryDbPath: realMemoryDbPath) == nil else {
            return nil
        }
        return EngineHelperMemoryLaunch(vaultDir: memory.vaultDir,
                                        memoryDbPath: memory.memoryDbPath,
                                        keysMode: memory.keysMode.rawValue)
    }

    /// Validated Contract v3 fence launch configuration, or nil when fence paths are unset or refused.
    public func validatedFenceLaunch(home: String = NSHomeDirectory()) -> EngineHelperFenceLaunch? {
        var otherStores = [logbookPath]
        if let memory {
            if !memory.vaultDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                otherStores.append(memory.vaultDir)
            }
            if !memory.memoryDbPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                otherStores.append(memory.memoryDbPath)
            }
        }
        if let rooms, !rooms.roomsDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            otherStores.append(rooms.roomsDir)
        }
        if let factory, !factory.factoryDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            otherStores.append(factory.factoryDir)
        }
        guard let fence,
              fence.refusal(allowRealKeychain: false,
                            home: home,
                            otherProtectedStorePaths: otherStores) == nil else {
            return nil
        }
        return EngineHelperFenceLaunch(decisionsDir: fence.decisionsDir,
                                       decisionsStorePath: fence.decisionsStorePath,
                                       snapshotsDir: fence.snapshotsDir,
                                       keysMode: fence.keysMode.rawValue)
    }

    /// Validated Contract v4 rooms launch configuration, or nil when rooms are unset or refused.
    public func validatedRoomsLaunch(home: String = NSHomeDirectory()) -> EngineHelperRoomsLaunch? {
        let logbook = logbookPath.trimmingCharacters(in: .whitespaces)
        guard let rooms,
              rooms.validateCumulativeV4Startup(
                  memorySettings: memory,
                  fenceSettings: fence,
                  logbookPath: logbook,
                  allowRealKeychain: false,
                  home: home
              ) == nil else {
            return nil
        }
        return EngineHelperRoomsLaunch(roomsDir: rooms.roomsDir, keysMode: rooms.keysMode.rawValue)
    }

    /// Validated Contract v5 factory launch configuration, or nil when factory is unset or refused.
    public func validatedFactoryLaunch(home: String = NSHomeDirectory()) -> EngineHelperFactoryLaunch? {
        guard let factory,
              factory.validateCumulativeV5Startup(
                  logbookPath: logbookPath,
                  memorySettings: memory,
                  fenceSettings: fence,
                  roomsSettings: rooms,
                  allowRealKeychain: false,
                  home: home
              ) == nil else {
            return nil
        }
        return EngineHelperFactoryLaunch(factoryDir: factory.factoryDir, keysMode: factory.keysMode.rawValue)
    }
}

/// Where the helper's process pieces live on disk, so the app's wiring needs
/// nothing of the participant modules.
public enum EngineHelperPlaces {
    /// The supervisor bundled beside the app's `executable`.
    public static func supervisorPath(besides executable: URL) -> String {
        ParticipantSupervisorLocation.besides(executable: executable)
    }

    /// A private folder named `engine-helper` inside `base`, made if absent:
    /// a real directory (not a link), owned by this user, mode 0700. Each
    /// helper start gets its own new, empty folder under it. Nil when it
    /// can't be made or isn't private.
    public static func prepareWorkParent(in base: URL) -> URL? {
        let url = base.appendingPathComponent("engine-helper", isDirectory: true)
        if mkdir(url.path, 0o700) != 0, errno != EEXIST { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return nil }
        if (info.st_mode & 0o7777) != 0o700 {
            guard chmod(url.path, 0o700) == 0, lstat(url.path, &info) == 0, (info.st_mode & 0o7777) == 0o700 else { return nil }
        }
        return url
    }
}

/// The status line's states (docs/plans/engine-join-runs.md, "When It Goes Wrong").
public enum EngineHelperStatus: Equatable, Sendable {
    case notStarted
    /// The logbook setting is empty or names the real logbook.
    case notSet
    /// Memory settings point at the real vault, real `memory.db`, real Keychain, or an invalid path.
    case memoryRefused(EngineHelperMemorySettingsRefusal)
    /// Safety fence settings point at real `~/.tca/*`, a symlinked or overlapping store, cloud-synced snapshots, or real Keychain.
    case fenceRefused(EngineHelperFenceSettingsRefusal)
    /// Meeting room settings are half-configured for Contract v4 or point at a disallowed path or key mode.
    case roomsRefused(EngineHelperRoomsSettingsRefusal)
    /// Build safe settings are half-configured for Contract v5 or point at a disallowed path or key mode.
    case factoryRefused(EngineHelperFactorySettingsRefusal)
    /// Node or the helper isn't at the path set.
    case notFound(path: String)
    case starting
    case running(version: String)
    /// The helper speaks another contract version; nothing is asked.
    case versionMismatch(seen: Int)
    /// Crashed, killed, stuck or sent a bad reply.
    case stopped

    public var line: String {
        line(expectedVersion: EngineHelperContract.version)
    }

    public func line(expectedVersion: Int) -> String {
        switch self {
        case .notStarted: return "Engine: not started"
        case .notSet: return "Engine: not started, set a test logbook"
        case .memoryRefused(let reason): return "Engine: \(reason.plainWords)"
        case .fenceRefused(let reason): return "Engine: \(reason.plainWords)"
        case .roomsRefused(let reason): return "Engine: \(reason.plainWords)"
        case .factoryRefused(let reason): return "Engine: \(reason.plainWords)"
        case .notFound(let path): return "Engine: not found (tried \(path))"
        case .starting: return "Engine: starting"
        case .running(let version): return "Engine: running (\(version))"
        case .versionMismatch(let seen):
            return "Engine: version \(seen) doesn't match this app's version \(expectedVersion)"
        case .stopped: return "Engine: stopped"
        }
    }
}

/// One helper process: started, asked one request at a time, stopped. Every
/// failure ends the process and reads as `stopped`; nothing restarts by itself.
public actor EngineHelperConnection {
    public private(set) var status: EngineHelperStatus = .notStarted {
        didSet { if status != oldValue { statusContinuation.yield(status) } }
    }
    /// Contract version negotiated on the current live helper (1, 2, 3, 4, or 5).
    public private(set) var activeContractVersion: Int = EngineHelperContract.version
    /// Contract version requested on the latest start attempt (5 for factory, 4 for rooms, 3 for fence, 2 for memory, else 1).
    public private(set) var expectedContractVersion: Int = EngineHelperContract.version
    private var _v2Client: EngineHelperMemoryClient?
    private var _v3Client: EngineHelperFenceClient?
    private var _v4Client: EngineHelperRoomsClient?
    private var _v5Client: EngineHelperFactoryClient?

    /// Every change of `status`, in order, for the one reader that shows it
    /// (the Desk window's status line). Only the newest few are kept.
    public nonisolated let statusChanges: AsyncStream<EngineHelperStatus>
    private nonisolated let statusContinuation: AsyncStream<EngineHelperStatus>.Continuation

    /// Read afresh at every start, so a setting the owner corrects is used
    /// by the next Retry.
    private let currentSettings: @Sendable () -> EngineHelperSettings
    private let supervisorPath: String
    private let workParent: URL
    private let timeout: Duration
    private let realLogbook: String
    private let realVaultDir: String
    private let realMemoryDbPath: String
    private let home: String

    private var process: SpawnedParticipant?
    private var folder: ParticipantWorkingFolder?
    private var generation = 0
    private var pending: (id: String, continuation: CheckedContinuation<Data, any Error>)?
    /// Serializes concurrent callers (`onRunning` fence maintenance + rooms resume, WebView reads,
    /// and coordinator writes) over the single request-at-a-time stdio pipe in FIFO order.
    private var exchangeBusy = false
    private var exchangeWaiters: [CheckedContinuation<Void, any Error>] = []
    private var groupCleared = false
    // Lifecycle rules, so start and stop can't interleave whatever the callers do:
    // 1. Starts and stops run one at a time, in order (`lifecycleTail`).
    // 2. Starts asked for while one is waiting or running share its result.
    // 3. No start is taken while any Stop is in progress.
    // 4. A Stop cancels the start it found waiting or running (`stopEpoch`),
    //    then runs after it and ends whatever is left.
    /// The last start or stop queued; the next one waits for it.
    private var lifecycleTail: Task<Void, Never>?
    /// The start now waiting or running, shared by every caller meanwhile.
    private var startTask: Task<EngineHelperStatus, Never>?
    /// Stops between their first line and their return.
    private var stopsInProgress = 0
    /// Counts Stops, so a start that was waiting when one arrived gives up.
    private var stopEpoch = 0
    /// True while any Stop is in progress: no request is taken, and the
    /// helper's last lines and its end are expected.
    private var stopping: Bool { stopsInProgress > 0 }
    private var clearedWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// A participant run's stdout allowance counts every byte over the
    /// process's life; a helper lives for many replies, so here it counts the
    /// output since the last request was written: room for one reply (the
    /// limit plus its newline) per request. Anything more, one endless line
    /// or endless short ones, is cut off in the spawner's reader before it is
    /// queued in memory, and reported as the limit reached, which ends the
    /// helper as a bad reply.
    static var limits: ParticipantProcessLimits {
        var limits = ParticipantProcessLimits()
        limits.stdoutBytes = EngineHelperContract.maxReplyBytes + 1
        limits.stdoutBytesPerInput = true
        return limits
    }

    /// `timeout` is how long one reply may take (five seconds in the app).
    public init(settings: EngineHelperSettings, supervisorPath: String, workParent: URL,
                timeout: Duration = .seconds(5),
                realLogbook: String = EngineHelperSettings.realLogbookPath,
                realVaultDir: String = EngineHelperMemorySettings.realVaultDir,
                realMemoryDbPath: String = EngineHelperMemorySettings.realMemoryDbPath,
                home: String = NSHomeDirectory()) {
        self.init(currentSettings: { settings }, supervisorPath: supervisorPath, workParent: workParent,
                  timeout: timeout, realLogbook: realLogbook, realVaultDir: realVaultDir,
                  realMemoryDbPath: realMemoryDbPath, home: home)
    }

    /// `currentSettings` is asked at every start (the app reads True Convo
    /// Test's settings there); `timeout` is how long one reply may take.
    public init(currentSettings: @escaping @Sendable () -> EngineHelperSettings, supervisorPath: String, workParent: URL,
                timeout: Duration = .seconds(5),
                realLogbook: String = EngineHelperSettings.realLogbookPath,
                realVaultDir: String = EngineHelperMemorySettings.realVaultDir,
                realMemoryDbPath: String = EngineHelperMemorySettings.realMemoryDbPath,
                home: String = NSHomeDirectory()) {
        self.currentSettings = currentSettings
        self.supervisorPath = supervisorPath
        self.workParent = workParent
        self.timeout = timeout
        self.realLogbook = realLogbook
        self.realVaultDir = realVaultDir
        self.realMemoryDbPath = realMemoryDbPath
        self.home = home
        (statusChanges, statusContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16))
    }

    /// Starts the helper and says hello. Returns the status it ends in.
    @discardableResult
    public func start() async -> EngineHelperStatus {
        // Rule 3: nothing starts while a Stop is in progress.
        if stopping { return status }
        // Rule 2: join the start already waiting or running.
        if let startTask { return await startTask.value }
        if case .running = status { return status }
        let epoch = stopEpoch
        let previous = lifecycleTail
        let task = Task { [weak self] () -> EngineHelperStatus in
            await previous?.value
            guard let self else { return .stopped }
            return await self.startInOrder(epoch: epoch)
        }
        startTask = task
        lifecycleTail = Task { _ = await task.value }
        let result = await task.value
        if startTask == task { startTask = nil }
        return result
    }

    /// One start, run in its turn. `epoch` is the Stop count when it was asked for.
    private func startInOrder(epoch: Int) async -> EngineHelperStatus {
        // Rule 4: a Stop arrived while this start waited its turn.
        guard epoch == stopEpoch else { return status }
        if case .running = status { return status }
        status = .starting
        await endProcess()
        guard epoch == stopEpoch else {
            status = .stopped
            return status
        }
        let settings = currentSettings()
        if let refusal = settings.refusal(realLogbook: realLogbook,
                                          realVaultDir: realVaultDir,
                                          realMemoryDbPath: realMemoryDbPath,
                                          home: home) {
            status = refusal
            return status
        }
        let memoryLaunch = settings.validatedMemoryLaunch(realVaultDir: realVaultDir,
                                                          realMemoryDbPath: realMemoryDbPath)
        let fenceLaunch = (memoryLaunch != nil) ? settings.validatedFenceLaunch(home: home) : nil
        let roomsLaunch = (memoryLaunch != nil && fenceLaunch != nil) ? settings.validatedRoomsLaunch(home: home) : nil
        let factoryLaunch = (memoryLaunch != nil && fenceLaunch != nil && roomsLaunch != nil) ? settings.validatedFactoryLaunch(home: home) : nil
        let targetContractVersion: Int
        if memoryLaunch != nil && fenceLaunch != nil && roomsLaunch != nil && factoryLaunch != nil {
            targetContractVersion = EngineHelperContractV5.version
        } else if memoryLaunch != nil && fenceLaunch != nil && roomsLaunch != nil {
            targetContractVersion = EngineHelperContractV4.version
        } else if memoryLaunch != nil && fenceLaunch != nil {
            targetContractVersion = EngineHelperContractV3.version
        } else if memoryLaunch != nil {
            targetContractVersion = EngineHelperContractV2.version
        } else {
            targetContractVersion = EngineHelperContract.version
        }
        expectedContractVersion = targetContractVersion
        activeContractVersion = targetContractVersion
        status = .starting
        let spawned: SpawnedParticipant
        do {
            let made = try ParticipantWorkingFolder.create(under: workParent)
            folder = made
            spawned = try ParticipantProcessSpawner(limits: Self.limits).spawn(EngineHelperProcessLaunch(
                supervisorPath: supervisorPath, nodePath: settings.nodePath, helperPath: settings.helperPath,
                logbookPath: settings.logbookPath, memory: memoryLaunch, fence: fenceLaunch, rooms: roomsLaunch,
                factory: factoryLaunch,
                stopAnswering: settings.stopAnswering,
                environment: ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" },
                workingFolder: made))
        } catch {
            _ = folder?.remove()
            folder = nil
            status = .stopped
            return status
        }
        generation += 1
        process = spawned
        groupCleared = false
        let mine = generation
        Task.detached { [weak self] in
            var buffer = Data()
            // After the first line that breaks the contract, nothing more of
            // this helper's output is parsed: the rest is read and dropped, so
            // a flood of lines costs one failure, not one per line.
            var reading = true
            for await event in spawned.events {
                switch event {
                case .stdout(let data):
                    guard reading else { continue }
                    buffer.append(data)
                    while reading, let newline = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer[buffer.startIndex..<newline])
                        buffer.removeSubrange(buffer.startIndex...newline)
                        if line.count > EngineHelperContract.maxReplyBytes {
                            reading = false
                            await self?.failed(.badReply, generation: mine)
                        } else if await self?.received(line, generation: mine) != true {
                            reading = false
                        }
                    }
                    if reading, buffer.count > EngineHelperContract.maxReplyBytes {
                        reading = false
                        await self?.failed(.badReply, generation: mine)
                    }
                    if !reading { buffer = Data() }
                case .stdoutLimitReached:
                    reading = false
                    buffer = Data()
                    await self?.failed(.badReply, generation: mine)
                case .control(.exit), .control(.spawnFailed), .stdoutClosed, .stdoutReadFailed:
                    await self?.failed(.stopped, generation: mine)
                case .control(.cleared):
                    await self?.cleared(generation: mine)
                default:
                    break
                }
            }
            await self?.failed(.stopped, generation: mine)
            await self?.cleared(generation: mine)
        }

        do {
            let helperVersion: String
            if targetContractVersion == EngineHelperContractV5.version {
                let handshakeClient = EngineHelperFactoryClient(
                    transport: HandshakeV5Transport(self),
                    fastTimeout: timeout,
                    filesystemTimeout: max(timeout, EngineHelperContractV5.filesystemTimeout)
                )
                switch try await handshakeClient.handshake(verifyDeliveryCapabilities: true) {
                case .ready(let helloV5):
                    helperVersion = helloV5.helperVersion
                case .versionMismatch(let seenVersion):
                    status = .versionMismatch(seen: seenVersion)
                    await endProcess()
                    status = .versionMismatch(seen: seenVersion)
                    return status
                case .incompatibleHelper:
                    await endProcess()
                    status = .stopped
                    return status
                }
            } else if targetContractVersion == EngineHelperContractV4.version {
                let handshakeClient = EngineHelperRoomsClient(
                    transport: HandshakeV4Transport(self),
                    fastTimeout: timeout,
                    filesystemTimeout: max(timeout, EngineHelperContractV4.filesystemTimeout)
                )
                switch try await handshakeClient.handshake(verifyDeliveryCapabilities: true) {
                case .ready(let helloV4):
                    helperVersion = helloV4.helperVersion
                case .versionMismatch(let seenVersion):
                    status = .versionMismatch(seen: seenVersion)
                    await endProcess()
                    status = .versionMismatch(seen: seenVersion)
                    return status
                case .incompatibleHelper:
                    await endProcess()
                    status = .stopped
                    return status
                }
            } else if targetContractVersion == EngineHelperContractV3.version {
                let id = UUID().uuidString.lowercased()
                guard let reqLine = EngineHelperCodecV3.requestLine(id: id, operation: "hello", payload: [:]) else {
                    throw EngineHelperError.badReply
                }
                let replyLine = try await exchangeLine(id: id, line: reqLine)
                if let seenVersion = EngineHelperCodecV3.envelopeVersion(replyLine, id: id, operation: "hello"),
                   seenVersion != EngineHelperContractV3.version {
                    status = .versionMismatch(seen: seenVersion)
                    await endProcess()
                    status = .versionMismatch(seen: seenVersion)
                    return status
                }
                let helloV3: EngineHelperHelloV3
                switch EngineHelperCodecV3.decode(EngineHelperHelloV3.self, replyLine, id: id, operation: "hello") {
                case .success(let value): helloV3 = value
                case .failure(.helper(let error)): throw error
                case .failure(.undoConflict): throw EngineHelperError.badReply
                }
                guard helloV3.contractVersion == EngineHelperContractV3.version else {
                    status = .versionMismatch(seen: helloV3.contractVersion)
                    await endProcess()
                    status = .versionMismatch(seen: helloV3.contractVersion)
                    return status
                }
                guard Set(EngineHelperContractV3.operations).isSubset(of: Set(helloV3.operations)) else {
                    throw EngineHelperError.badReply
                }
                helperVersion = helloV3.helperVersion
            } else if targetContractVersion == EngineHelperContractV2.version {
                let id = UUID().uuidString.lowercased()
                guard let reqLine = EngineHelperCodecV2.requestLine(id: id, operation: "hello", payload: [:]) else {
                    throw EngineHelperError.badReply
                }
                let replyLine = try await exchangeLine(id: id, line: reqLine)
                if let seenVersion = EngineHelperCodecV2.envelopeVersion(replyLine, id: id, operation: "hello"),
                   seenVersion != EngineHelperContractV2.version {
                    status = .versionMismatch(seen: seenVersion)
                    await endProcess()
                    status = .versionMismatch(seen: seenVersion)
                    return status
                }
                let helloV2: EngineHelperHelloV2
                switch EngineHelperCodecV2.decode(EngineHelperHelloV2.self, replyLine, id: id, operation: "hello") {
                case .success(let value): helloV2 = value
                case .failure(let error): throw error
                }
                guard helloV2.contractVersion == EngineHelperContractV2.version else {
                    status = .versionMismatch(seen: helloV2.contractVersion)
                    await endProcess()
                    status = .versionMismatch(seen: helloV2.contractVersion)
                    return status
                }
                guard Set(EngineHelperContractV2.operations).isSubset(of: Set(helloV2.operations)) else {
                    throw EngineHelperError.badReply
                }
                helperVersion = helloV2.helperVersion
            } else {
                let hello = try await ask(EngineHelperHello.self, "hello", [:])
                guard hello.contractVersion == EngineHelperContract.version else {
                    status = .versionMismatch(seen: hello.contractVersion)
                    await endProcess()
                    status = .versionMismatch(seen: hello.contractVersion)
                    return status
                }
                // Version 1 means all four operations; a helper that says
                // otherwise can't be asked what the app needs.
                guard Set(EngineHelperContract.operations).isSubset(of: Set(hello.operations)) else {
                    throw EngineHelperError.badReply
                }
                helperVersion = hello.helperVersion
            }
            guard epoch == stopEpoch else {
                await endProcess()
                status = .stopped
                return status
            }
            // The helper may have died right after its hello: its end can be
            // handled before this line runs, and a dead helper is never running.
            guard process === spawned, case .starting = status else {
                await endProcess(onlyGeneration: mine)
                status = .stopped
                return status
            }
            status = .running(version: helperVersion)
        } catch {
            // Whatever ended the handshake (a refusal included), the helper
            // doesn't stay behind.
            await endProcess()
            status = .stopped
        }
        return status
    }

    /// The newest runs, at most `limit` (1 to 200). Works in Contract v1, v2, v3, v4, and v5.
    public func listRuns(limit: Int = 50) async throws -> EngineHelperRunList {
        guard case .running = status else { throw EngineHelperError.notRunning }
        let clamped = max(1, min(200, limit))
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.listRuns(limit: clamped) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.listRuns(limit: clamped) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.listRuns(limit: clamped) }
        }
        if activeContractVersion == EngineHelperContractV2.version {
            return try await runV2 { try await $0.listRuns(limit: clamped) }
        }
        return try await ask(EngineHelperRunList.self, "runs.list", ["limit": clamped])
    }

    /// One run with its steps and checks. Works in Contract v1, v2, v3, v4, and v5.
    public func run(id runId: String) async throws -> EngineHelperRunDetail {
        guard case .running = status else { throw EngineHelperError.notRunning }
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.run(id: runId) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.run(id: runId) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.run(id: runId) }
        }
        if activeContractVersion == EngineHelperContractV2.version {
            return try await runV2 { try await $0.run(id: runId) }
        }
        return try await ask(EngineHelperRunDetail.self, "runs.get", ["runId": runId])
    }

    // MARK: Contract v2/v3/v4/v5 Memory Operations

    public func memoryOverview() async throws -> EngineHelperMemoryOverview {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.memoryOverview() }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.memoryOverview() }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.memoryOverview() }
        }
        return try await runMemoryV2 { try await $0.overview() }
    }

    public func memoryList(space: String? = nil, limit: Int? = nil) async throws -> EngineHelperMemoryList {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.listMemories(space: space, limit: limit) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.listMemories(space: space, limit: limit) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.listMemories(space: space, limit: limit) }
        }
        return try await runMemoryV2 { try await $0.listMemories(space: space, limit: limit) }
    }

    public func memoryGet(id memoryId: String) async throws -> EngineHelperMemoryDetail {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.getMemory(id: memoryId) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.getMemory(id: memoryId) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.getMemory(id: memoryId) }
        }
        return try await runMemoryV2 { try await $0.getMemory(id: memoryId) }
    }

    public func memoryInbox(limit: Int? = nil) async throws -> EngineHelperMemoryInbox {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.memoryInbox(limit: limit) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.memoryInbox(limit: limit) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.memoryInbox(limit: limit) }
        }
        return try await runMemoryV2 { try await $0.inbox(limit: limit) }
    }

    public func memoryTrash(limit: Int? = nil) async throws -> EngineHelperMemoryTrash {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.memoryTrash(limit: limit) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.memoryTrash(limit: limit) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.memoryTrash(limit: limit) }
        }
        return try await runMemoryV2 { try await $0.trash(limit: limit) }
    }

    public func memorySearch(query: String, space: String? = nil, limit: Int? = nil) async throws -> EngineHelperMemorySearch {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.searchMemories(query: query, space: space, limit: limit) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.searchMemories(query: query, space: space, limit: limit) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.searchMemories(query: query, space: space, limit: limit) }
        }
        return try await runMemoryV2 { try await $0.search(query: query, space: space, limit: limit) }
    }

    public func memoryDecide(expectedRevision: Int,
                             proposalId: String,
                             action: EngineHelperDecideAction,
                             text: String? = nil,
                             space: String? = nil,
                             subject: String? = nil,
                             save: Bool = false) async throws -> EngineHelperMemoryDecideReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped {
                try await $0.decideMemory(expectedRevision: expectedRevision, proposalId: proposalId,
                                          action: action, text: text, space: space, subject: subject,
                                          save: save ? true : nil)
            }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped {
                try await $0.decideMemory(expectedRevision: expectedRevision, proposalId: proposalId,
                                          action: action, text: text, space: space, subject: subject,
                                          save: save ? true : nil)
            }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped {
                try await $0.decideMemory(expectedRevision: expectedRevision, proposalId: proposalId,
                                          action: action, text: text, space: space, subject: subject,
                                          save: save ? true : nil)
            }
        }
        return try await runMemoryV2 {
            try await $0.decide(expectedRevision: expectedRevision, proposalId: proposalId,
                                action: action, text: text, space: space, subject: subject,
                                save: save ? true : nil)
        }
    }

    public func memoryCorrect(expectedRevision: Int, memoryId: String, text: String) async throws -> EngineHelperMemoryMutationReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.correctMemory(expectedRevision: expectedRevision, memoryId: memoryId, text: text) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.correctMemory(expectedRevision: expectedRevision, memoryId: memoryId, text: text) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.correctMemory(expectedRevision: expectedRevision, memoryId: memoryId, text: text) }
        }
        return try await runMemoryV2 { try await $0.correct(expectedRevision: expectedRevision, memoryId: memoryId, text: text) }
    }

    public func memoryForget(expectedRevision: Int, memoryId: String) async throws -> EngineHelperMemoryForgetReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.forgetMemory(expectedRevision: expectedRevision, memoryId: memoryId) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.forgetMemory(expectedRevision: expectedRevision, memoryId: memoryId) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.forgetMemory(expectedRevision: expectedRevision, memoryId: memoryId) }
        }
        return try await runMemoryV2 { try await $0.forget(expectedRevision: expectedRevision, memoryId: memoryId) }
    }

    public func memoryRestore(expectedRevision: Int, memoryId: String) async throws -> EngineHelperMemoryMutationReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.restoreMemory(expectedRevision: expectedRevision, memoryId: memoryId) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.restoreMemory(expectedRevision: expectedRevision, memoryId: memoryId) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.restoreMemory(expectedRevision: expectedRevision, memoryId: memoryId) }
        }
        return try await runMemoryV2 { try await $0.restore(expectedRevision: expectedRevision, memoryId: memoryId) }
    }

    public func memoryUndo(expectedRevision: Int, opId: String) async throws -> EngineHelperMemoryUndoReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.undoMemory(expectedRevision: expectedRevision, opId: opId) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.undoMemory(expectedRevision: expectedRevision, opId: opId) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.undoMemory(expectedRevision: expectedRevision, opId: opId) }
        }
        return try await runMemoryV2 { try await $0.undo(expectedRevision: expectedRevision, opId: opId) }
    }

    public func memoryAllowCloud(expectedRevision: Int, memoryId: String) async throws -> EngineHelperMemoryMutationReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.allowMemoryCloud(expectedRevision: expectedRevision, memoryId: memoryId) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.allowMemoryCloud(expectedRevision: expectedRevision, memoryId: memoryId) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.allowMemoryCloud(expectedRevision: expectedRevision, memoryId: memoryId) }
        }
        return try await runMemoryV2 { try await $0.allowCloud(expectedRevision: expectedRevision, memoryId: memoryId) }
    }

    public func memoryShare(expectedRevision: Int, memoryId: String, spaceId: String) async throws -> EngineHelperMemoryMutationReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.shareMemory(expectedRevision: expectedRevision, memoryId: memoryId, spaceId: spaceId) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.shareMemory(expectedRevision: expectedRevision, memoryId: memoryId, spaceId: spaceId) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.shareMemory(expectedRevision: expectedRevision, memoryId: memoryId, spaceId: spaceId) }
        }
        return try await runMemoryV2 { try await $0.share(expectedRevision: expectedRevision, memoryId: memoryId, spaceId: spaceId) }
    }

    public func memoryMove(expectedRevision: Int, memoryId: String, spaceId: String, subject: String? = nil) async throws -> EngineHelperMemoryMutationReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.moveMemory(expectedRevision: expectedRevision, memoryId: memoryId, spaceId: spaceId, subject: subject) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.moveMemory(expectedRevision: expectedRevision, memoryId: memoryId, spaceId: spaceId, subject: subject) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.moveMemory(expectedRevision: expectedRevision, memoryId: memoryId, spaceId: spaceId, subject: subject) }
        }
        return try await runMemoryV2 { try await $0.move(expectedRevision: expectedRevision, memoryId: memoryId, spaceId: spaceId, subject: subject) }
    }

    public func memoryPin(expectedRevision: Int, memoryId: String, pinned: Bool) async throws -> EngineHelperMemoryPinReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.pinMemory(expectedRevision: expectedRevision, memoryId: memoryId, pinned: pinned) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.pinMemory(expectedRevision: expectedRevision, memoryId: memoryId, pinned: pinned) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.pinMemory(expectedRevision: expectedRevision, memoryId: memoryId, pinned: pinned) }
        }
        return try await runMemoryV2 { try await $0.pin(expectedRevision: expectedRevision, memoryId: memoryId, pinned: pinned) }
    }

    public func memorySpaceAdd(expectedRevision: Int, id: String, name: String, kind: EngineHelperAddableSpaceKind) async throws -> EngineHelperMemorySpaceAddReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.addMemorySpace(expectedRevision: expectedRevision, id: id, name: name, kind: kind) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.addMemorySpace(expectedRevision: expectedRevision, id: id, name: name, kind: kind) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.addMemorySpace(expectedRevision: expectedRevision, id: id, name: name, kind: kind) }
        }
        return try await runMemoryV2 { try await $0.addSpace(expectedRevision: expectedRevision, id: id, name: name, kind: kind) }
    }

    public func memoryProjectAssign(expectedRevision: Int, project: String, spaceId: String?) async throws -> EngineHelperMemoryProjectAssignReply {
        if activeContractVersion == EngineHelperContractV5.version {
            return try await runV5Mapped { try await $0.assignMemoryProject(expectedRevision: expectedRevision, project: project, spaceId: spaceId) }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            return try await runV4Mapped { try await $0.assignMemoryProject(expectedRevision: expectedRevision, project: project, spaceId: spaceId) }
        }
        if activeContractVersion == EngineHelperContractV3.version {
            return try await runV3Mapped { try await $0.assignMemoryProject(expectedRevision: expectedRevision, project: project, spaceId: spaceId) }
        }
        return try await runMemoryV2 { try await $0.assignProject(expectedRevision: expectedRevision, project: project, spaceId: spaceId) }
    }

    /// Runs one scoped Contract v3 fence/decisions call with tiered 5s/60s deadlines,
    /// preserving structured `.undoConflict` errors while terminating the helper cleanly
    /// if a `.badReply` breaks the wire contract.
    public func runFence<T: Sendable>(_ work: (EngineHelperFenceClient) async throws -> T) async throws -> T {
        guard case .running = status else { throw EngineHelperV3Error.helper(.notRunning) }
        guard activeContractVersion == EngineHelperContractV3.version else {
            throw EngineHelperV3Error.helper(.refused("fence-not-set"))
        }
        let startGeneration = generation
        do {
            return try await work(v3Client())
        } catch let error as EngineHelperV3Error {
            if case .helper(.badReply) = error, generation == startGeneration {
                fail(.badReply)
                await endProcess(onlyGeneration: startGeneration)
            }
            throw error
        }
    }

    /// Runs one scoped Contract v4 rooms/fence/decisions/memory/runs call with tiered 5s/60s deadlines,
    /// preserving structured `EngineHelperV4Error` while terminating the helper cleanly on `.badReply`.
    public func runRooms<T: Sendable>(_ work: (EngineHelperRoomsClient) async throws -> T) async throws -> T {
        guard case .running = status else { throw EngineHelperV4Error.helper(.notRunning) }
        guard activeContractVersion == EngineHelperContractV4.version else {
            throw EngineHelperV4Error.refused(reason: "rooms-not-set", operation: "rooms")
        }
        let startGeneration = generation
        do {
            return try await work(v4Client())
        } catch let error as EngineHelperV4Error {
            if case .helper(.badReply) = error, generation == startGeneration {
                fail(.badReply)
                await endProcess(onlyGeneration: startGeneration)
            }
            throw error
        }
    }

    /// Runs one scoped Contract v5 factory/rooms/fence/decisions/memory/runs call with tiered 5s/60s deadlines,
    /// preserving structured `EngineHelperV5Error` while terminating the helper cleanly on `.badReply`.
    public func runFactory<T: Sendable>(_ work: (EngineHelperFactoryClient) async throws -> T) async throws -> T {
        guard case .running = status else { throw EngineHelperV5Error.helper(.notRunning) }
        guard activeContractVersion == EngineHelperContractV5.version else {
            throw EngineHelperV5Error.refused(reason: "build-deferred-slice-6", operation: "factory", details: nil)
        }
        let startGeneration = generation
        do {
            return try await work(v5Client())
        } catch let error as EngineHelperV5Error {
            if case .helper(.badReply) = error, generation == startGeneration {
                fail(.badReply)
                await endProcess(onlyGeneration: startGeneration)
            }
            throw error
        }
    }

    /// Runs one rooms call transparently on whichever cumulative contract is active (v4 or v5),
    /// mapping v5 errors to `EngineHelperV4Error` so `RoomTurnCoordinator` works on both.
    public func runRoomsCumulative<T: Sendable>(
        v4: (EngineHelperRoomsClient) async throws -> T,
        v5: (EngineHelperFactoryClient) async throws -> T
    ) async throws -> T {
        guard case .running = status else { throw EngineHelperV4Error.helper(.notRunning) }
        if activeContractVersion == EngineHelperContractV5.version {
            do {
                return try await runFactory(v5)
            } catch let error as EngineHelperV5Error {
                switch error {
                case .helper(let helperErr):
                    throw EngineHelperV4Error.helper(helperErr)
                case .refused(let reason, let op, _):
                    throw EngineHelperV4Error.refused(reason: reason, operation: op)
                case .undoConflict(let details):
                    throw EngineHelperV4Error.undoConflict(details)
                }
            }
        }
        return try await runRooms(v4)
    }

    /// Runs one fence/decisions call transparently on whichever cumulative contract is active (v3, v4, or v5),
    /// mapping v4/v5 errors to `EngineHelperV3Error` so Decision Inbox & `FencedAgentLauncher` work seamlessly.
    public func runFenceCumulative<T: Sendable>(
        v3: (EngineHelperFenceClient) async throws -> T,
        v4: (EngineHelperRoomsClient) async throws -> T,
        v5: (EngineHelperFactoryClient) async throws -> T
    ) async throws -> T {
        guard case .running = status else { throw EngineHelperV3Error.helper(.notRunning) }
        if activeContractVersion == EngineHelperContractV5.version {
            do {
                return try await runFactory(v5)
            } catch let error as EngineHelperV5Error {
                switch error {
                case .helper(let helperErr):
                    throw EngineHelperV3Error.helper(helperErr)
                case .refused(let reason, _, _):
                    throw EngineHelperV3Error.helper(.refused(reason))
                case .undoConflict(let details):
                    throw EngineHelperV3Error.undoConflict(details)
                }
            }
        }
        if activeContractVersion == EngineHelperContractV4.version {
            do {
                return try await runRooms(v4)
            } catch let error as EngineHelperV4Error {
                switch error {
                case .helper(let helperErr):
                    throw EngineHelperV3Error.helper(helperErr)
                case .refused(let reason, _):
                    throw EngineHelperV3Error.helper(.refused(reason))
                case .undoConflict(let details):
                    throw EngineHelperV3Error.undoConflict(details)
                }
            }
        }
        return try await runFence(v3)
    }

    /// Says goodbye and makes sure no process is left: `bye`, then closing
    /// its input, then the supervisor's stop. Returns once the group is
    /// cleared or the supervisor is gone.
    public func stop() async {
        // From here no new request or start is taken, a waiting request
        // fails, and a start in its turn gives up.
        stopsInProgress += 1
        stopEpoch += 1
        fail(.stopped)
        let previous = lifecycleTail
        let task = Task { [weak self] in
            await previous?.value
            await self?.stopInOrder()
        }
        lifecycleTail = task
        await task.value
        stopsInProgress -= 1
    }

    /// One stop, run in its turn, after any start that was ahead of it.
    private func stopInOrder() async {
        let byeId = UUID().uuidString.lowercased()
        let byeLine: Data?
        if activeContractVersion == EngineHelperContractV5.version {
            byeLine = try? EngineHelperCodecV5.encodeRequestLine(id: byeId, operation: "bye", payload: [:]).get()
        } else if activeContractVersion == EngineHelperContractV4.version {
            byeLine = EngineHelperCodecV4.requestLine(id: byeId, operation: "bye", payload: [:])
        } else if activeContractVersion == EngineHelperContractV3.version {
            byeLine = EngineHelperCodecV3.requestLine(id: byeId, operation: "bye", payload: [:])
        } else if activeContractVersion == EngineHelperContractV2.version {
            byeLine = EngineHelperCodecV2.requestLine(id: byeId, operation: "bye", payload: [:])
        } else {
            byeLine = EngineHelperCodec.requestLine(id: byeId, operation: "bye", payload: [:])
        }
        if let process, let line = byeLine {
            // The bye reply is not waited for: the helper exits after it, and
            // the group clearing is what counts.
            if process.writeInput(line) { _ = await waitCleared(for: .seconds(2)) }
        }
        await endProcess()
        if status != .notSet, !isNotFound, !isMemoryRefused, !isFenceRefused, !isRoomsRefused, !isFactoryRefused { status = .stopped }
    }

    private var isNotFound: Bool {
        if case .notFound = status { return true }
        return false
    }

    private var isMemoryRefused: Bool {
        if case .memoryRefused = status { return true }
        return false
    }

    private var isFenceRefused: Bool {
        if case .fenceRefused = status { return true }
        return false
    }

    private var isRoomsRefused: Bool {
        if case .roomsRefused = status { return true }
        return false
    }

    private var isFactoryRefused: Bool {
        if case .factoryRefused = status { return true }
        return false
    }

    // MARK: Requests

    private func acquireExchangeSlot() async throws {
        if !exchangeBusy {
            exchangeBusy = true
            return
        }
        try await withCheckedThrowingContinuation { continuation in
            exchangeWaiters.append(continuation)
        }
    }

    private func releaseExchangeSlot() {
        if exchangeWaiters.isEmpty {
            exchangeBusy = false
        } else {
            let next = exchangeWaiters.removeFirst()
            next.resume()
        }
    }

    private func failQueuedWaiters(_ error: EngineHelperError) {
        let queued = exchangeWaiters
        exchangeWaiters = []
        for waiter in queued {
            waiter.resume(throwing: error)
        }
    }

    private func exchangeLine(id: String, line: Data, timeoutOverride: Duration? = nil) async throws -> Data {
        guard !stopping, process != nil else { throw EngineHelperError.notRunning }
        try await acquireExchangeSlot()
        defer { releaseExchangeSlot() }
        guard pending == nil, !stopping, let process else { throw EngineHelperError.notRunning }
        let mine = generation
        let limit = timeoutOverride ?? timeout
        return try await withCheckedThrowingContinuation { continuation in
            pending = (id, continuation)
            guard process.writeInput(line) else {
                fail(.stopped)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                await self?.timedOut(id: id, generation: mine)
            }
        }
    }

    private func ask<T: Decodable>(_ type: T.Type, _ operation: String, _ payload: [String: Any]) async throws -> T {
        let id = UUID().uuidString.lowercased()
        guard let line = EngineHelperCodec.requestLine(id: id, operation: operation, payload: payload) else {
            throw EngineHelperError.badReply
        }
        let reply = try await exchangeLine(id: id, line: line)
        switch EngineHelperCodec.decode(type, reply, id: id, operation: operation) {
        case .success(let value): return value
        case .failure(.refused(let reason)): throw EngineHelperError.refused(reason)
        case .failure(let error):
            fail(error)
            await endProcess()
            throw error
        }
    }

    private struct RequestIdEnvelope: Decodable {
        let requestId: String
    }

    private final class ConnectionV2Transport: EngineHelperV2Transport, @unchecked Sendable {
        private weak var connection: EngineHelperConnection?
        init(_ connection: EngineHelperConnection) { self.connection = connection }
        func exchange(_ requestLine: Data) async throws -> Data {
            guard let connection else { throw EngineHelperError.notRunning }
            return try await connection.exchangeV2Line(requestLine)
        }
    }

    private func v2Client() -> EngineHelperMemoryClient {
        if let existing = _v2Client { return existing }
        let created = EngineHelperMemoryClient(transport: ConnectionV2Transport(self))
        _v2Client = created
        return created
    }

    fileprivate func exchangeV2Line(_ line: Data) async throws -> Data {
        guard case .running = status else { throw EngineHelperError.notRunning }
        guard activeContractVersion == EngineHelperContractV2.version else {
            throw EngineHelperError.refused("memory-not-set")
        }
        let trimmed = line.last == 0x0A ? Data(line.dropLast()) : line
        guard let envelope = try? JSONDecoder().decode(RequestIdEnvelope.self, from: trimmed),
              !envelope.requestId.isEmpty else {
            throw EngineHelperError.badReply
        }
        return try await exchangeLine(id: envelope.requestId, line: line)
    }

    private func runMemoryV2<T: Sendable>(_ work: (EngineHelperMemoryClient) async throws -> T) async throws -> T {
        guard case .running = status else { throw EngineHelperError.notRunning }
        guard activeContractVersion == EngineHelperContractV2.version else {
            throw EngineHelperError.refused("memory-not-set")
        }
        return try await runV2(work)
    }

    private final class ConnectionV3Transport: EngineHelperV3Transport, @unchecked Sendable {
        private weak var connection: EngineHelperConnection?
        init(_ connection: EngineHelperConnection) { self.connection = connection }
        func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data {
            guard let connection else { throw EngineHelperError.notRunning }
            return try await connection.exchangeV3Line(requestLine, timeout: timeout)
        }
    }

    private func v3Client() -> EngineHelperFenceClient {
        if let existing = _v3Client { return existing }
        let created = EngineHelperFenceClient(
            transport: ConnectionV3Transport(self),
            fastTimeout: timeout,
            filesystemTimeout: max(timeout, EngineHelperContractV3.filesystemTimeout)
        )
        _v3Client = created
        return created
    }

    fileprivate func exchangeV3Line(_ line: Data, timeout: Duration) async throws -> Data {
        guard case .running = status else { throw EngineHelperError.notRunning }
        guard activeContractVersion == EngineHelperContractV3.version else {
            throw EngineHelperError.refused("fence-not-set")
        }
        let trimmed = line.last == 0x0A ? Data(line.dropLast()) : line
        guard let envelope = try? JSONDecoder().decode(RequestIdEnvelope.self, from: trimmed),
              !envelope.requestId.isEmpty else {
            throw EngineHelperError.badReply
        }
        return try await exchangeLine(id: envelope.requestId, line: line, timeoutOverride: timeout)
    }

    private final class ConnectionV4Transport: EngineHelperV3Transport, @unchecked Sendable {
        private weak var connection: EngineHelperConnection?
        init(_ connection: EngineHelperConnection) { self.connection = connection }
        func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data {
            guard let connection else { throw EngineHelperError.notRunning }
            return try await connection.exchangeV4Line(requestLine, timeout: timeout, allowStarting: false)
        }
    }

    private final class HandshakeV4Transport: EngineHelperV3Transport, @unchecked Sendable {
        private weak var connection: EngineHelperConnection?
        init(_ connection: EngineHelperConnection) { self.connection = connection }
        func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data {
            guard let connection else { throw EngineHelperError.notRunning }
            return try await connection.exchangeV4Line(requestLine, timeout: timeout, allowStarting: true)
        }
    }

    private func v4Client() -> EngineHelperRoomsClient {
        if let existing = _v4Client { return existing }
        let created = EngineHelperRoomsClient(
            transport: ConnectionV4Transport(self),
            fastTimeout: timeout,
            filesystemTimeout: max(timeout, EngineHelperContractV4.filesystemTimeout)
        )
        _v4Client = created
        return created
    }

    fileprivate func exchangeV4Line(_ line: Data, timeout: Duration, allowStarting: Bool) async throws -> Data {
        switch status {
        case .running:
            break
        case .starting where allowStarting:
            break
        default:
            throw EngineHelperError.notRunning
        }
        guard activeContractVersion == EngineHelperContractV4.version else {
            throw EngineHelperError.refused("rooms-not-set")
        }
        let trimmed = line.last == 0x0A ? Data(line.dropLast()) : line
        guard let envelope = try? JSONDecoder().decode(RequestIdEnvelope.self, from: trimmed),
              !envelope.requestId.isEmpty else {
            throw EngineHelperError.badReply
        }
        return try await exchangeLine(id: envelope.requestId, line: line, timeoutOverride: timeout)
    }

    private final class ConnectionV5Transport: EngineHelperV3Transport, @unchecked Sendable {
        private weak var connection: EngineHelperConnection?
        init(_ connection: EngineHelperConnection) { self.connection = connection }
        func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data {
            guard let connection else { throw EngineHelperError.notRunning }
            return try await connection.exchangeV5Line(requestLine, timeout: timeout, allowStarting: false)
        }
    }

    private final class HandshakeV5Transport: EngineHelperV3Transport, @unchecked Sendable {
        private weak var connection: EngineHelperConnection?
        init(_ connection: EngineHelperConnection) { self.connection = connection }
        func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data {
            guard let connection else { throw EngineHelperError.notRunning }
            return try await connection.exchangeV5Line(requestLine, timeout: timeout, allowStarting: true)
        }
    }

    private func v5Client() -> EngineHelperFactoryClient {
        if let existing = _v5Client { return existing }
        let created = EngineHelperFactoryClient(
            transport: ConnectionV5Transport(self),
            fastTimeout: timeout,
            filesystemTimeout: max(timeout, EngineHelperContractV5.filesystemTimeout)
        )
        _v5Client = created
        return created
    }

    fileprivate func exchangeV5Line(_ line: Data, timeout: Duration, allowStarting: Bool) async throws -> Data {
        switch status {
        case .running:
            break
        case .starting where allowStarting:
            break
        default:
            throw EngineHelperError.notRunning
        }
        guard activeContractVersion == EngineHelperContractV5.version else {
            throw EngineHelperError.refused("build-deferred-slice-6")
        }
        let trimmed = line.last == 0x0A ? Data(line.dropLast()) : line
        guard let envelope = try? JSONDecoder().decode(RequestIdEnvelope.self, from: trimmed),
              !envelope.requestId.isEmpty else {
            throw EngineHelperError.badReply
        }
        return try await exchangeLine(id: envelope.requestId, line: line, timeoutOverride: timeout)
    }

    private func runV5Mapped<T: Sendable>(_ work: (EngineHelperFactoryClient) async throws -> T) async throws -> T {
        let startGeneration = generation
        do {
            return try await work(v5Client())
        } catch let error as EngineHelperV5Error {
            switch error {
            case .helper(let helperErr):
                if helperErr == .badReply, generation == startGeneration {
                    fail(.badReply)
                    await endProcess(onlyGeneration: startGeneration)
                }
                throw helperErr
            case .refused(let reason, _, _):
                throw EngineHelperError.refused(reason)
            case .undoConflict:
                throw EngineHelperError.refused("undo-conflict")
            }
        }
    }

    private func runV4Mapped<T: Sendable>(_ work: (EngineHelperRoomsClient) async throws -> T) async throws -> T {
        let startGeneration = generation
        do {
            return try await work(v4Client())
        } catch let error as EngineHelperV4Error {
            switch error {
            case .helper(let helperErr):
                if helperErr == .badReply, generation == startGeneration {
                    fail(.badReply)
                    await endProcess(onlyGeneration: startGeneration)
                }
                throw helperErr
            case .refused(let reason, _):
                throw EngineHelperError.refused(reason)
            case .undoConflict:
                throw EngineHelperError.refused("undo-conflict")
            }
        }
    }

    private func runV3Mapped<T: Sendable>(_ work: (EngineHelperFenceClient) async throws -> T) async throws -> T {
        let startGeneration = generation
        do {
            return try await work(v3Client())
        } catch let error as EngineHelperV3Error {
            switch error {
            case .helper(let helperErr):
                if helperErr == .badReply, generation == startGeneration {
                    fail(.badReply)
                    await endProcess(onlyGeneration: startGeneration)
                }
                throw helperErr
            case .undoConflict:
                throw EngineHelperError.refused("undo-conflict")
            }
        }
    }

    private func runV2<T: Sendable>(_ work: (EngineHelperMemoryClient) async throws -> T) async throws -> T {
        let startGeneration = generation
        do {
            return try await work(v2Client())
        } catch let error as EngineHelperError {
            if error == .badReply, generation == startGeneration {
                fail(.badReply)
                await endProcess(onlyGeneration: startGeneration)
            }
            throw error
        }
    }

    /// Hands a reply line to the request waiting for it. False when the
    /// reader should stop parsing this helper's output: the line answered
    /// nothing (which ends the helper), or the helper is already replaced or
    /// being stopped.
    private func received(_ line: Data, generation: Int) -> Bool {
        guard generation == self.generation, !stopping else { return false }
        guard let (_, continuation) = pending else {
            // A line nobody asked for is not the contract.
            fail(.badReply)
            Task { await self.endProcess(onlyGeneration: generation) }
            return false
        }
        pending = nil
        continuation.resume(returning: line)
        return true
    }

    private func timedOut(id: String, generation: Int) async {
        guard generation == self.generation, pending?.id == id else { return }
        fail(.stuck)
        await endProcess(onlyGeneration: generation)
    }

    private func failed(_ error: EngineHelperError, generation: Int) async {
        guard generation == self.generation, !stopping else { return }
        let wasLive = process != nil
        fail(error)
        // Not awaited here: this runs on the output reader's task, which is
        // the one that delivers the clearing endProcess waits for.
        if wasLive { Task { await self.endProcess(onlyGeneration: generation) } }
    }

    /// Fails the waiting request and any queued callers, and marks the helper stopped.
    private func fail(_ error: EngineHelperError) {
        if let (_, continuation) = pending {
            pending = nil
            continuation.resume(throwing: error)
        }
        failQueuedWaiters(error)
        switch status {
        case .running, .starting: status = .stopped
        default: break
        }
    }

    private func cleared(generation: Int) {
        guard generation == self.generation else { return }
        groupCleared = true
        let waiters = clearedWaiters.values
        clearedWaiters = [:]
        waiters.forEach { $0.resume() }
    }

    /// Waits up to `limit` for the group to clear; true when it did.
    private func waitCleared(for limit: Duration) async -> Bool {
        if groupCleared { return true }
        let key = UUID()
        await withCheckedContinuation { continuation in
            clearedWaiters[key] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                await self?.giveUpWaiting(key)
            }
        }
        return groupCleared
    }

    private func giveUpWaiting(_ key: UUID) {
        clearedWaiters.removeValue(forKey: key)?.resume()
    }

    /// Ends the current process for good: input closed, then the
    /// supervisor's stop, then a wait for the group to clear (bounded by the
    /// supervisor's own stop sequence, about 12 seconds).
    private func endProcess(onlyGeneration: Int? = nil) async {
        // A late cleanup for a process already replaced does nothing.
        if let onlyGeneration, onlyGeneration != generation { return }
        // A request still waiting (and any queued behind it) can't be answered any more.
        if let (_, continuation) = pending {
            pending = nil
            continuation.resume(throwing: EngineHelperError.stopped)
        }
        failQueuedWaiters(.stopped)
        guard let process else { return }
        process.closeInput()
        process.sendStop()
        if !groupCleared {
            await withCheckedContinuation { continuation in
                if groupCleared { continuation.resume() } else { clearedWaiters[UUID()] = continuation }
            }
        }
        if self.process === process {
            self.process = nil
            _ = folder?.remove()
            folder = nil
        }
    }
}

public extension EngineHelperFenceProfile {
    /// Converts a validated `fence.profile.plan` wire reply directly into
    /// `FencedSeatbeltProfile` for Swift-side SBPL compilation and verification.
    func toSeatbeltProfile() -> FencedSeatbeltProfile {
        FencedSeatbeltProfile(
            fenceVersion: fenceVersion,
            jobId: jobId,
            home: home,
            workDir: workDir,
            readOnly: readOnly,
            fenceCode: fenceCode,
            tool: tool,
            toolHome: toolHome,
            toolDirs: toolDirs,
            runtimeDirs: runtimeDirs,
            protectedNames: protectedNames,
            protectedDirs: protectedDirs,
            network: network.rawValue,
            proxyPorts: proxyPorts,
            denySubprocessExec: denySubprocessExec,
            allowedExecBinary: allowedExecBinary
        )
    }
}

/// Concrete production `FencedAgentHelperBridging` adapter backed by `EngineHelperConnection`
/// (`--contract 3`), bridging `FencedAgentLauncher` and `FencedSnapshotPruneScheduler`
/// directly to the live `engine-helper` process over private stdio.
public final class EngineHelperConnectionFenceBridge: FencedAgentHelperBridging, Sendable {
    private let connection: EngineHelperConnection

    public init(connection: EngineHelperConnection) {
        self.connection = connection
    }

    public func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> String {
        let reply = try await connection.runFenceCumulative(
            v3: { try await $0.claimDecision(decisionId: decisionId, actionId: actionId, digest: digest) },
            v4: { try await $0.claimDecision(decisionId: decisionId, actionId: actionId, digest: digest) },
            v5: { try await $0.claimDecision(decisionId: decisionId, actionId: actionId, digest: digest) }
        )
        return reply.claimId
    }

    public func finishDecision(decisionId: String, claimId: String, outcome: String) async throws {
        let mapped = EngineHelperDecisionCompletionOutcome(rawValue: outcome) ?? .unknown
        _ = try await connection.runFenceCumulative(
            v3: { try await $0.finishDecision(decisionId: decisionId, claimId: claimId, outcome: mapped) },
            v4: { try await $0.finishDecision(decisionId: decisionId, claimId: claimId, outcome: mapped) },
            v5: { try await $0.finishDecision(decisionId: decisionId, claimId: claimId, outcome: mapped) }
        )
    }

    public func askDecision(decisionId: String,
                            actionId: String,
                            description: String,
                            details: EngineHelperDecisionAskDetails) async throws -> EngineHelperDecisionAskReply {
        try await connection.runFenceCumulative(
            v3: { try await $0.askDecision(decisionId: decisionId, actionId: actionId, description: description, details: details) },
            v4: { try await $0.askDecision(decisionId: decisionId, actionId: actionId, description: description, details: details) },
            v5: { try await $0.askDecision(decisionId: decisionId, actionId: actionId, description: description, details: details) }
        )
    }

    public func decisionsInbox(limit: Int = 200,
                               afterCursor: String? = nil) async throws -> EngineHelperDecisionsInbox {
        try await connection.runFenceCumulative(
            v3: { try await $0.decisionsInbox(limit: limit, afterCursor: afterCursor) },
            v4: { try await $0.decisionsInbox(limit: limit, afterCursor: afterCursor) },
            v5: { try await $0.decisionsInbox(limit: limit, afterCursor: afterCursor) }
        )
    }

    public func decisionStatus(decisionId: String) async throws -> EngineHelperDecisionStatusReply {
        try await connection.runFenceCumulative(
            v3: { try await $0.decisionStatus(decisionId: decisionId) },
            v4: { try await $0.decisionStatus(decisionId: decisionId) },
            v5: { try await $0.decisionStatus(decisionId: decisionId) }
        )
    }

    public func createSnapshot(jobId: String, workDir: String) async throws {
        _ = try await connection.runFenceCumulative(
            v3: { try await $0.createSnapshot(jobId: jobId, workDir: workDir) },
            v4: { try await $0.createSnapshot(jobId: jobId, workDir: workDir) },
            v5: { try await $0.createSnapshot(jobId: jobId, workDir: workDir) }
        )
    }

    public func finishSnapshot(jobId: String, status: String) async throws {
        let mapped: EngineHelperSnapshotCompletionStatus = (status == "completed") ? .completed : .interrupted
        _ = try await connection.runFenceCumulative(
            v3: { try await $0.finishSnapshot(jobId: jobId, status: mapped) },
            v4: { try await $0.finishSnapshot(jobId: jobId, status: mapped) },
            v5: { try await $0.finishSnapshot(jobId: jobId, status: mapped) }
        )
    }

    public func listActiveSnapshotJobIds() async throws -> [String] {
        var activeIds: [String] = []
        var cursor: String? = nil
        var pages = 0
        repeat {
            let page = try await connection.runFenceCumulative(
                v3: { [cursor] client in try await client.listSnapshots(limit: 200, afterCursor: cursor) },
                v4: { [cursor] client in try await client.listSnapshots(limit: 200, afterCursor: cursor) },
                v5: { [cursor] client in try await client.listSnapshots(limit: 200, afterCursor: cursor) }
            )
            for snap in page.snapshots where snap.status == "active" {
                activeIds.append(snap.jobId)
            }
            cursor = page.truncated ? page.nextCursor : nil
            pages += 1
        } while cursor != nil && pages < 50
        return activeIds
    }

    public func pruneSnapshots(retentionDays: Int) async throws -> Int {
        let reply = try await connection.runFenceCumulative(
            v3: { try await $0.pruneSnapshots(retentionDays: retentionDays) },
            v4: { try await $0.pruneSnapshots(retentionDays: retentionDays) },
            v5: { try await $0.pruneSnapshots(retentionDays: retentionDays) }
        )
        return reply.removedCount
    }

    public func planProfile(jobId: String,
                            workDir: String,
                            readOnly: [String],
                            tool: String,
                            toolHome: String?,
                            network: String,
                            proxyPorts: [Int],
                            denySubprocessExec: Bool,
                            allowedExecBinary: String?,
                            runtimeDirs: [String]) async throws -> FencedSeatbeltProfile {
        let netMode = EngineHelperFenceNetworkMode(rawValue: network) ?? .none
        let reply = try await connection.runFenceCumulative(
            v3: { client in
                try await client.planFenceProfile(
                    jobId: jobId,
                    workDir: workDir,
                    readOnly: readOnly.isEmpty ? nil : readOnly,
                    tool: tool,
                    toolHome: toolHome,
                    network: netMode,
                    proxyPorts: proxyPorts.isEmpty ? nil : proxyPorts,
                    denySubprocessExec: denySubprocessExec,
                    allowedExecBinary: allowedExecBinary
                )
            },
            v4: { client in
                try await client.planFenceProfile(
                    jobId: jobId,
                    workDir: workDir,
                    readOnly: readOnly.isEmpty ? nil : readOnly,
                    tool: tool,
                    toolHome: toolHome,
                    network: netMode,
                    proxyPorts: proxyPorts.isEmpty ? nil : proxyPorts,
                    denySubprocessExec: denySubprocessExec,
                    allowedExecBinary: allowedExecBinary
                )
            },
            v5: { client in
                try await client.planFenceProfile(
                    jobId: jobId,
                    workDir: workDir,
                    readOnly: readOnly.isEmpty ? nil : readOnly,
                    tool: tool,
                    toolHome: toolHome,
                    network: netMode,
                    proxyPorts: proxyPorts.isEmpty ? nil : proxyPorts,
                    denySubprocessExec: denySubprocessExec,
                    allowedExecBinary: allowedExecBinary
                )
            }
        )
        return reply.profile.toSeatbeltProfile()
    }
}

public extension EngineHelperSettings {
    /// Returns all configured app/helper store paths (including SQLite WAL/SHM/journal, approval journal,
    /// factory lock/reservations, and shared coordination dir when v5 is configured) that MUST appear in
    /// `protectedDirs` before compiling any fenced worker's SBPL (Requirement #7 / F1).
    var requiredProtectedStorePaths: [String] {
        requiredProtectedStorePaths(home: NSHomeDirectory())
    }

    func requiredProtectedStorePaths(home: String) -> [String] {
        if let factory, let memory, let fence, let rooms,
           let v5Paths = factory.requiredProtectedStorePaths(
               memorySettings: memory,
               fenceSettings: fence,
               roomsSettings: rooms,
               logbookPath: logbookPath,
               allowRealKeychain: false,
               home: home
           ) {
            return v5Paths
        }
        var paths: [String] = []
        let logbook = logbookPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !logbook.isEmpty {
            paths.append(contentsOf: [logbook, "\(logbook)-wal", "\(logbook)-shm"])
        }
        if let memory {
            let vault = memory.vaultDir.trimmingCharacters(in: .whitespacesAndNewlines)
            if !vault.isEmpty { paths.append(vault) }
            let memDb = memory.memoryDbPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !memDb.isEmpty {
                paths.append(contentsOf: [memDb, "\(memDb)-wal", "\(memDb)-shm"])
            }
        }
        if let fence {
            let decDir = fence.decisionsDir.trimmingCharacters(in: .whitespacesAndNewlines)
            if !decDir.isEmpty { paths.append(decDir) }
            let decStore = fence.decisionsStorePath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !decStore.isEmpty {
                paths.append(contentsOf: [decStore, "\(decStore).journal.json"])
            }
            let snapsDir = fence.snapshotsDir.trimmingCharacters(in: .whitespacesAndNewlines)
            if !snapsDir.isEmpty { paths.append(snapsDir) }
        }
        if let rooms {
            let roomsPath = rooms.roomsDir.trimmingCharacters(in: .whitespacesAndNewlines)
            if !roomsPath.isEmpty { paths.append(roomsPath) }
        }
        if let factory {
            let factoryPath = factory.factoryDir.trimmingCharacters(in: .whitespacesAndNewlines)
            if !factoryPath.isEmpty { paths.append(factoryPath) }
        }
        return paths
    }

    /// Derives the pinned engine repo's `tools/fence` folder from `helperPath`
    /// (`<repo>/tca/bridge/dist/helper/main.js` or `<repo>/tca/bridge/src/helper/main.ts`).
    var expectedFenceCode: String? {
        Self.expectedFenceCode(for: helperPath)
    }

    static func expectedFenceCode(for helperPath: String) -> String? {
        let trimmed = helperPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: trimmed).standardizedFileURL
        // .../<repo>/tca/bridge/{dist|src}/helper/main.{js|ts} -> 5 parent hops to <repo>
        let repoRoot = url
            .deletingLastPathComponent() // helper
            .deletingLastPathComponent() // dist or src
            .deletingLastPathComponent() // bridge
            .deletingLastPathComponent() // tca
            .deletingLastPathComponent() // <repo>
        guard repoRoot.path != "/" else { return nil }
        return repoRoot.appendingPathComponent("tools/fence").standardizedFileURL.path
    }
}

/// Lifecycle maintenance wrapper in `EngineHelperClient` so `EngineHelperAppWiring` can run
/// dead-PID-verified startup crash recovery, 24-hour 30-day snapshot pruning, singleton production
/// `FencedAgentLauncher` creation (auto-deriving `expectedFenceCode` and `requiredProtectedStorePaths`),
/// and screen-lock / quit teardown without linking `ParticipantProcess` directly.
public actor EngineHelperFenceMaintenance {
    private let helper: any FencedAgentHelperBridging
    private let connectionBridge: EngineHelperConnectionFenceBridge?
    private let scheduler: FencedSnapshotPruneScheduler
    private let currentSettings: @Sendable () -> EngineHelperSettings
    private let supervisorPath: String?
    private let processRegistry: FencedWorkerProcessRegistry?
    private let home: String
    private let deferredRecoveryPollInterval: Duration
    private let deferredRecoveryMaxAttempts: Int
    private var activeLauncher: FencedAgentLauncher?
    private var lockObserver: NSObjectProtocol?
    private var deferredRecoveryTask: Task<Void, Never>?
    private var deferredRecoveryToken: UUID?

    public init(connection: EngineHelperConnection,
                currentSettings: @escaping @Sendable () -> EngineHelperSettings = {
                    EngineHelperSettings(nodePath: "", helperPath: "", logbookPath: "")
                },
                supervisorPath: String? = nil,
                processRegistryDirectory: URL? = nil,
                retentionDays: Int = FencedSnapshotPruneScheduler.defaultRetentionDays,
                interval: Duration = FencedSnapshotPruneScheduler.defaultInterval,
                deferredRecoveryPollInterval: Duration = .seconds(1),
                deferredRecoveryMaxAttempts: Int = 15,
                home: String = NSHomeDirectory()) {
        let bridge = EngineHelperConnectionFenceBridge(connection: connection)
        self.helper = bridge
        self.connectionBridge = bridge
        self.scheduler = FencedSnapshotPruneScheduler(helper: bridge, retentionDays: retentionDays, interval: interval)
        self.currentSettings = currentSettings
        self.supervisorPath = supervisorPath
        self.processRegistry = processRegistryDirectory.map { FencedWorkerProcessRegistry(directoryURL: $0) }
        self.deferredRecoveryPollInterval = deferredRecoveryPollInterval
        self.deferredRecoveryMaxAttempts = deferredRecoveryMaxAttempts
        self.home = home
    }

    /// Test seam accepting any `FencedAgentHelperBridging` so crash-recovery PID checks,
    /// deferred follow-up recovery, prune lifecycle, and factory auto-derivation are proven in unit tests.
    public init(helper: any FencedAgentHelperBridging,
                currentSettings: @escaping @Sendable () -> EngineHelperSettings,
                supervisorPath: String? = nil,
                processRegistry: FencedWorkerProcessRegistry? = nil,
                retentionDays: Int = FencedSnapshotPruneScheduler.defaultRetentionDays,
                interval: Duration = FencedSnapshotPruneScheduler.defaultInterval,
                deferredRecoveryPollInterval: Duration = .seconds(1),
                deferredRecoveryMaxAttempts: Int = 15,
                home: String = NSHomeDirectory()) {
        self.helper = helper
        self.connectionBridge = helper as? EngineHelperConnectionFenceBridge
        self.scheduler = FencedSnapshotPruneScheduler(helper: helper, retentionDays: retentionDays, interval: interval)
        self.currentSettings = currentSettings
        self.supervisorPath = supervisorPath
        self.processRegistry = processRegistry
        self.deferredRecoveryPollInterval = deferredRecoveryPollInterval
        self.deferredRecoveryMaxAttempts = deferredRecoveryMaxAttempts
        self.home = home
    }

    public nonisolated var helperBridge: EngineHelperConnectionFenceBridge? { connectionBridge }
    /// Session-scoped single-attempt spend authorization registry for Contract v5 factory phases.
    public nonisolated let factorySpendRegistry = FactoryPhaseSpendRegistry()

    /// Returns the session's singleton `FencedAgentLauncher` (preserving existing folder locks,
    /// active workers, and teardown ownership on subsequent calls) and automatically derives
    /// `expectedFenceCode` and `requiredProtectedStorePaths` from `currentSettings()`.
    /// Fails closed (returns `nil`) if fence settings, supervisor path, or expected fence code are missing.
    public func makeFencedLauncher(hostApprovals: ProviderHostApprovalStore,
                                   meteredSpend: MeteredRouteSpendConfirmationOwner,
                                   workspaceCenter: NotificationCenter,
                                   allowUnfilteredNetwork: Bool = false) async -> FencedAgentLauncher? {
        let settings = currentSettings()
        let requiredStores = settings.requiredProtectedStorePaths(home: home)
        if let existing = activeLauncher {
            if !requiredStores.isEmpty {
                await existing.updateRequiredProtectedStorePaths(requiredStores)
            }
            await existing.startSleepObserver()
            return existing
        }
        guard let supervisorPath else { return nil }
        guard settings.validatedFenceLaunch(home: home) != nil,
              let expectedFenceCode = settings.expectedFenceCode else {
            return nil
        }
        guard !requiredStores.isEmpty else { return nil }

        let spawner = SupervisedFencedAgentSpawner(supervisorPath: supervisorPath, home: home)
        let launcher = FencedAgentLauncher(
            helper: helper,
            spawner: spawner,
            hostApprovals: hostApprovals,
            meteredSpend: meteredSpend,
            workspaceCenter: workspaceCenter,
            allowUnfilteredNetwork: allowUnfilteredNetwork,
            home: home,
            expectedFenceCode: expectedFenceCode,
            requiredProtectedStorePaths: requiredStores,
            processRegistry: processRegistry,
            factorySpendRegistry: factorySpendRegistry
        )
        // Publish singleton BEFORE suspending so concurrent callers share the exact same launcher.
        activeLauncher = launcher
        await launcher.startSleepObserver()
        return launcher
    }

    /// Tears down any active fenced launch and revokes pending factory spend authorizations on macOS sleep/lock.
    public func handleSystemSleep() async {
        await factorySpendRegistry.revokeAll()
        await activeLauncher?.handleSystemSleep()
    }

    /// Verifies each `"active"` snapshot's worker process & process group are actually dead
    /// before marking it `"interrupted"`, schedules a bounded follow-up recovery pass if any
    /// prior-session supervisor/group is still finishing teardown, starts the startup + 24h
    /// prune loop (idempotently), and observes macOS screen lock to tear down active workers.
    @discardableResult
    public func startMaintenance() async -> Int {
        if lockObserver == nil {
            lockObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                Task { await self.handleSystemSleep() }
            }
        }
        let pass = await recoverDeadActiveSnapshotsDetailed()
        if !pass.pendingExternalJobIds.isEmpty {
            scheduleDeferredRecovery()
        }
        await scheduler.start()
        return pass.recoveredCount
    }

    /// Marks an `"active"` snapshot `"interrupted"` ONLY when both the in-process launcher and
    /// the on-disk `FencedWorkerProcessRegistry` confirm the worker PID / process group is dead.
    @discardableResult
    public func recoverDeadActiveSnapshots() async -> Int {
        await recoverDeadActiveSnapshotsDetailed().recoveredCount
    }

    private func recoverDeadActiveSnapshotsDetailed() async -> (recoveredCount: Int, pendingExternalJobIds: [String]) {
        var recovered = 0
        var pendingExternal: [String] = []
        guard let activeIds = try? await helper.listActiveSnapshotJobIds() else {
            return (0, [])
        }
        for jobId in activeIds {
            if let launcher = activeLauncher, await launcher.isWorkspaceLocked(forJobId: jobId) {
                continue
            }
            if let registry = processRegistry, registry.isJobStillAlive(jobId) {
                pendingExternal.append(jobId)
                continue
            }
            if (try? await helper.finishSnapshot(jobId: jobId, status: "interrupted")) != nil {
                processRegistry?.clear(jobId: jobId)
                recovered += 1
            }
        }
        return (recovered, pendingExternal)
    }

    /// Bounded follow-up recovery loop so a prior-session supervisor finishing its 3–6s lifeline
    /// teardown after a quick relaunch is automatically re-checked and recovered once dead.
    private func scheduleDeferredRecovery() {
        guard deferredRecoveryTask == nil, deferredRecoveryMaxAttempts > 0 else { return }
        let pollInterval = deferredRecoveryPollInterval
        let maxAttempts = deferredRecoveryMaxAttempts
        let token = UUID()
        deferredRecoveryToken = token
        deferredRecoveryTask = Task { [weak self] in
            defer {
                Task { [weak self] in await self?.clearDeferredRecoveryTask(token: token) }
            }
            for _ in 0..<maxAttempts {
                try? await Task.sleep(for: pollInterval)
                guard !Task.isCancelled, let self else { return }
                let pass = await self.recoverDeadActiveSnapshotsDetailed()
                if pass.pendingExternalJobIds.isEmpty {
                    return
                }
            }
        }
    }

    private func clearDeferredRecoveryTask(token: UUID) {
        guard deferredRecoveryToken == token else { return }
        deferredRecoveryTask = nil
        deferredRecoveryToken = nil
    }

    public func stopMaintenance() async {
        deferredRecoveryTask?.cancel()
        deferredRecoveryTask = nil
        deferredRecoveryToken = nil
        if let observer = lockObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            lockObserver = nil
        }
        await factorySpendRegistry.revokeAll()
        await activeLauncher?.stopSleepObserver()
        await activeLauncher?.handleSystemSleep()
        await scheduler.stop()
    }

    /// Convenience factory wiring `makeFencedLauncher` with a `EngineHelperTestRoomGates` bundle
    /// so `EngineHelperAppWiring` can launch fenced room seats without importing `ParticipantProcess`.
    public func makeRoomFencedLauncher(gates: EngineHelperTestRoomGates,
                                       workspaceCenter: NotificationCenter) async -> FencedAgentLauncher? {
        await makeFencedLauncher(
            hostApprovals: gates.hostApprovals,
            meteredSpend: gates.meteredSpend,
            workspaceCenter: workspaceCenter,
            allowUnfilteredNetwork: false
        )
    }
}

/// Test-only bundle owning the persisted `ProviderHostApprovalStore` (0600 file under `workParent`)
/// and separate in-memory per-launch `MeteredRouteSpendConfirmationOwner` (revoked on lock/sleep/logout)
/// so `EngineHelperAppWiring` can configure fenced room seats without linking `ParticipantProcess` directly.
public final class EngineHelperTestRoomGates: @unchecked Sendable {
    let hostApprovals: ProviderHostApprovalStore
    let meteredSpend: MeteredRouteSpendConfirmationOwner

    public init(hostApprovalsFileURL: URL, workspaceCenter: NotificationCenter) {
        self.hostApprovals = ProviderHostApprovalStore(fileURL: hostApprovalsFileURL)
        self.meteredSpend = MeteredRouteSpendConfirmationOwner(workspaceCenter: workspaceCenter)
        self.meteredSpend.startEndSignals()
    }

    public func stopEndSignals() {
        meteredSpend.stopEndSignals()
    }

    public func approveProviderHost(providerId: String, host: String) throws {
        _ = try hostApprovals.approve(providerId: providerId, host: host)
    }

    public func isProviderHostApproved(providerId: String, host: String) -> Bool {
        hostApprovals.isApproved(providerId: providerId, host: host)
    }

    @discardableResult
    public func confirmMeteredSpend(providerId: String, chargeableRoute: String) -> Bool {
        meteredSpend.confirmExplicitly(providerId: providerId, chargeableRoute: chargeableRoute, isAutomaticFallback: false) != nil
    }

    public func isMeteredSpendConfirmed(providerId: String, chargeableRoute: String) -> Bool {
        meteredSpend.isConfirmed(providerId: providerId, chargeableRoute: chargeableRoute, isAutomaticFallback: false)
    }
}
