import AppKit
import DeskHost
import DeskWindowKit
import EngineHelperClient
import EngineHelperDeskControls
import Foundation
import TrueConvoIdentity

/// The engine join as the app wires it (docs/plans/engine-join-runs.md, pull
/// request 6): True Convo Test's engine helper, its status line and its Runs
/// screen. The real app gets none of this (`make` answers nil), so its Desk
/// window is unchanged and no helper is ever started.
///
/// Made once per launch. The helper is started once, at launch, and after
/// that only by the owner's Retry. On quit it is told goodbye; if the app is
/// killed instead, the supervisor ends it.
@MainActor
public final class EngineJoin {
    /// Where the owner sets the helper, in True Convo Test's own settings
    /// (its defaults domain). Nothing is searched for: unset means off.
    public enum SettingsKey {
        /// Node's absolute path.
        public static let node = "EngineHelperNode"
        /// The helper's entry file, absolute (the engine's `dist/helper/main.js`).
        public static let helper = "EngineHelperScript"
        /// A logbook of invented jobs, absolute; never the engine's real one.
        public static let logbook = "EngineHelperLogbook"
        /// An isolated invented test memory vault folder, absolute; never `~/.tca/memory-vault`.
        public static let vault = "EngineHelperVault"
        /// An isolated invented test memory database, absolute; never `~/.tca/memory.db`.
        public static let memoryDb = "EngineHelperMemoryDb"
        /// An isolated invented test approval ledger folder, absolute; never `~/.tca/*`.
        public static let decisionsDir = "EngineHelperDecisionsDir"
        /// An isolated invented test approval store path, absolute; never inside `decisionsDir` or `~/.tca/*`.
        public static let decisionsStore = "EngineHelperDecisionsStore"
        /// An isolated invented test 30-day Undo snapshots folder, absolute; never cloud-synced or `~/.tca/*`.
        public static let snapshotsDir = "EngineHelperSnapshotsDir"
        /// Optional isolated invented provider settings home for fenced workers in True Convo Test.
        public static let toolHome = "EngineHelperToolHome"
        /// An isolated invented test meeting rooms folder (`--rooms-dir`), absolute; never `~/.tca/*` or `~/.dpi/*`.
        public static let roomsDir = "EngineHelperRoomsDir"
        /// An isolated invented test build safe folder (`--factory-dir`), absolute; never `~/.tca/*` or `~/.dpi/*`.
        public static let factoryDir = "EngineHelperFactoryDir"
        /// Optional verified Claude CLI path for fenced room seats in True Convo Test.
        public static let claudeBinary = "EngineHelperClaudeBinary"
        /// Optional verified Codex CLI path for fenced room seats in True Convo Test.
        public static let codexBinary = "EngineHelperCodexBinary"
        /// Optional strict local mock proxy target host (e.g. `127.0.0.1`) for True Convo Test cloud seats.
        public static let testProxyTargetHost = "EngineHelperTestProxyTargetHost"
        /// Optional strict local mock proxy target port for True Convo Test cloud seats.
        public static let testProxyTargetPort = "EngineHelperTestProxyTargetPort"
        /// Owner trial only: start the helper so it never answers.
        public static let stopAnswering = "EngineHelperStopAnswering"
    }

    /// The window's status line and the Runs screen's jobs.
    public let controls: EngineHelperDeskControls
    /// Concrete Contract v3/v4 helper bridge for `FencedAgentLauncher` (Test only).
    public let fenceBridge: EngineHelperConnectionFenceBridge
    /// Startup crash-recovery & 24-hour 30-day APFS snapshot prune lifecycle (Test only).
    public let fenceMaintenance: EngineHelperFenceMaintenance
    /// Test-only D5 provider host approvals & in-memory per-launch metered spend consent gates.
    public let roomGates: EngineHelperTestRoomGates
    /// Single-use Decision Inbox upload gatekeeper enforced by per-job loopback proxy sidecars (F2).
    public let roomUploadGatekeeper: EngineHelperRoomUploadGatekeeper
    /// Per-room multi-seat turn coordinator (Test only).
    public let roomCoordinator: RoomTurnCoordinator
    /// Native AppKit Meeting Rooms Manager provider (Test only; nil in real app).
    public let roomsManager: any DeskEngineRoomsProviding
    /// Gated WebView lane admitting ONLY the 6 non-authority room operations (Test only; nil in real app).
    public let roomsWebViewLane: any DeskRoomsWebViewLane
    /// Single-active-job build coordinator for Contract v5 (Test only).
    public let factoryCoordinator: FactoryJobCoordinator
    /// Gated WebView lane admitting ONLY the 4 non-authority build-safe operations (Test only; nil in real app).
    public let factoryWebViewLane: any DeskFactoryWebViewLane
    /// Invoked on the main actor when the Desk WebView sends zero-arg `rooms.manageOpen`
    /// so True Convo Test focuses `DeskRoomManageWindowController` (wired in PR 3 / PR 4).
    public var onOpenRoomManager: (@MainActor () -> Void)? {
        didSet { openManagerBox.set(onOpenRoomManager) }
    }
    /// Invoked on the main actor when the Desk WebView sends `factory.workOrderOpen`.
    public var onOpenWorkOrder: (@MainActor ([String: String]) -> Void)? {
        didSet { openWorkOrderBox.set(onOpenWorkOrder) }
    }
    private let connection: EngineHelperConnection
    private let currentSettings: @Sendable () -> EngineHelperSettings
    private let log: @Sendable (_ event: String, _ detail: String) -> Void
    private var hasCompletedRoomsStartup = false

    init(connection: EngineHelperConnection,
         currentSettings: @escaping @Sendable () -> EngineHelperSettings = {
             EngineHelperSettings(nodePath: "", helperPath: "", logbookPath: "")
         },
         supervisorPath: String? = nil,
         workParent: URL? = nil,
         localModelRunner: (any RoomLocalModelDispatching)? = nil,
         cliPolicy: RoomCLILanePolicy = RoomCLILanePolicy(),
         factoryCLIPolicy: FactoryBuilderCLILanePolicy = FactoryBuilderCLILanePolicy(),
         strictProxyTargets: [RoomAllowedProxyTarget] = [],
         log: @escaping @Sendable (_ event: String, _ detail: String) -> Void) {
        self.connection = connection
        self.currentSettings = currentSettings
        self.log = log
        controls = EngineHelperDeskControls(connection: connection)
        let registryDir = workParent?.appendingPathComponent("fenced-pids", isDirectory: true)
        let maintenance = EngineHelperFenceMaintenance(
            connection: connection,
            currentSettings: currentSettings,
            supervisorPath: supervisorPath,
            processRegistryDirectory: registryDir
        )
        fenceMaintenance = maintenance
        fenceBridge = maintenance.helperBridge ?? EngineHelperConnectionFenceBridge(connection: connection)
        let baseWork = workParent ?? FileManager.default.temporaryDirectory
        let gates = EngineHelperTestRoomGates(
            hostApprovalsFileURL: baseWork.appendingPathComponent("provider-host-approvals.json"),
            workspaceCenter: NSWorkspace.shared.notificationCenter
        )
        self.roomGates = gates
        let uploadGatekeeper = EngineHelperRoomUploadGatekeeper(bridge: fenceBridge)
        self.roomUploadGatekeeper = uploadGatekeeper
        let nativeGateBroker = NativeRoomGateDecisionBroker(bridge: fenceBridge, gates: gates)
        let scratchRoot = baseWork.appendingPathComponent("room-jobs", isDirectory: true)
        let coordinator = RoomTurnCoordinator(
            helper: EngineHelperConnectionRoomsBridge(connection: connection),
            fencedLauncherProvider: {
                await maintenance.makeRoomFencedLauncher(
                    gates: gates,
                    workspaceCenter: NSWorkspace.shared.notificationCenter
                )
            },
            localModelRunner: localModelRunner,
            cliPolicy: cliPolicy,
            scratchParent: scratchRoot,
            strictProxyTargets: strictProxyTargets,
            uploadGatekeeper: uploadGatekeeper,
            nativeGateApprovalHandler: { request in
                await nativeGateBroker.requestApproval(request)
            },
            workspaceCenter: NSWorkspace.shared.notificationCenter,
            log: log
        )
        // F3: Connect native AppKit Decision Inbox approvals directly to `roomGates` so approving a
        // provider-host or metered-spend card in the native Decision Inbox unblocks waiting room turns!
        controls.onDecisionApproved = { decisionId in
            await nativeGateBroker.handleNativeApproval(decisionId: decisionId)
        }
        self.roomCoordinator = coordinator
        let roomsManager = EngineJoinRoomsManager(
            connection: connection,
            coordinator: coordinator,
            controls: controls,
            currentSettings: currentSettings
        )
        self.roomsManager = roomsManager
        let openManagerBox = OpenManagerBox()
        self.openManagerBox = openManagerBox
        self.roomsWebViewLane = EngineJoinRoomsWebViewLane(
            connection: connection,
            coordinator: coordinator,
            openManagerBox: openManagerBox,
            currentSettings: currentSettings,
            onRetryConnection: { [weak roomsManager] in
                await roomsManager?.retryConnection()
            }
        )
        let factoryStaging = baseWork.appendingPathComponent("factory-staging", isDirectory: true).path
        let factoryScratch = baseWork.appendingPathComponent("factory-jobs", isDirectory: true)
        let factoryCoordinator = FactoryJobCoordinator(
            helper: EngineHelperConnectionFactoryBridge(connection: connection),
            spendRegistry: maintenance.factorySpendRegistry,
            fencedLauncherProvider: {
                await maintenance.makeRoomFencedLauncher(
                    gates: gates,
                    workspaceCenter: NSWorkspace.shared.notificationCenter
                )
            },
            cliPolicy: factoryCLIPolicy,
            strictProxyTargets: strictProxyTargets,
            uploadGatekeeper: uploadGatekeeper,
            stagingRoot: factoryStaging,
            scratchParent: factoryScratch,
            workspaceCenter: NSWorkspace.shared.notificationCenter
        )
        self.factoryCoordinator = factoryCoordinator
        let openWorkOrderBox = OpenWorkOrderBox()
        self.openWorkOrderBox = openWorkOrderBox
        self.factoryWebViewLane = EngineJoinFactoryWebViewLane(
            connection: connection,
            coordinator: factoryCoordinator,
            openWorkOrderBox: openWorkOrderBox,
            currentSettings: currentSettings,
            onRetryConnection: { [weak roomsManager] in
                await roomsManager?.retryConnection()
            }
        )
        // Fire dead-PID crash recovery, 30-day prune loop, screen-lock teardown, rooms reconciliation,
        // and factory reconciliation whenever the helper reaches `.running` — whether from launch
        // `start()` OR a later owner `retry()`.
        controls.onRunning = { [weak self] in
            self?.startFenceMaintenanceIfConfigured()
            self?.reconcileRoomsIfConfigured()
            self?.reconcileFactoryIfConfigured()
        }
    }

    private let openManagerBox: OpenManagerBox
    private let openWorkOrderBox: OpenWorkOrderBox

    /// Registers the native Room Manager opener called by zero-arg `rooms.manageOpen`.
    public func setRoomManagerOpener(_ opener: (@MainActor () -> Void)?) {
        onOpenRoomManager = opener
    }

    /// Registers the native Work Order sheet opener called by `factory.workOrderOpen`.
    public func setWorkOrderOpener(_ opener: (@MainActor ([String: String]) -> Void)?) {
        onOpenWorkOrder = opener
    }

    /// Configures verified no-history CLI lanes for fenced room seats in True Convo Test (PR 4 / trial).
    public func configureRoomsCLI(policy: RoomCLILanePolicy) async {
        await roomCoordinator.configureCLI(policy: policy)
    }

    /// Configures strict allowed loopback proxy targets for proxied room seats in True Convo Test (PR 4 / trial).
    public func configureRoomsProxyTargets(_ targets: [RoomAllowedProxyTarget]) async {
        await roomCoordinator.configureStrictProxyTargets(targets)
    }

    /// Configures verified writable builder / read-only checker CLI lanes for Contract v5 builds.
    public func configureFactoryCLI(policy: FactoryBuilderCLILanePolicy) async {
        await factoryCoordinator.configureCLI(policy: policy)
    }

    /// Configures strict allowed loopback proxy targets for proxied build phases.
    public func configureFactoryProxyTargets(_ targets: [RoomAllowedProxyTarget]) async {
        await factoryCoordinator.configureStrictProxyTargets(targets)
    }

    private func reconcileFactoryIfConfigured() {
        guard currentSettings().factory != nil else { return }
        let coordinator = self.factoryCoordinator
        let log = self.log
        Task {
            if let result = try? await coordinator.reconcileOnHelperStart(),
               !result.reconciled.isEmpty {
                log("engine.factory.reconciled", "count=\(result.reconciled.count)")
            }
        }
    }

    private func reconcileRoomsIfConfigured() {
        guard currentSettings().rooms != nil else { return }
        let isRestart = hasCompletedRoomsStartup
        hasCompletedRoomsStartup = true
        let coordinator = self.roomCoordinator
        let log = self.log
        Task {
            await coordinator.startSleepObserver()
            if let result = try? await coordinator.reconcileOnHelperStart(isHelperRestart: isRestart),
               !result.reconciled.isEmpty {
                log("engine.rooms.reconciled", "count=\(result.reconciled.count) restart=\(isRestart)")
            }
        }
    }

    private func startFenceMaintenanceIfConfigured() {
        guard currentSettings().fence != nil else { return }
        let maintenance = self.fenceMaintenance
        let log = self.log
        Task {
            let recovered = await maintenance.startMaintenance()
            if recovered > 0 {
                log("engine.fence.recovered", "count=\(recovered)")
            }
        }
    }

    /// Returns all configured app/helper store paths (including SQLite WAL/SHM and approval journal)
    /// that MUST appear in `protectedDirs` before compiling any fenced worker's SBPL (Requirement #7 / F1).
    public nonisolated static func requiredProtectedStorePaths(for settings: EngineHelperSettings) -> [String] {
        settings.requiredProtectedStorePaths
    }

    /// Derives the pinned engine repo's `tools/fence` folder from `EngineHelperScript`
    /// (`<repo>/tca/bridge/dist/helper/main.js` or `<repo>/tca/bridge/src/helper/main.ts`).
    public nonisolated static func expectedFenceCode(for helperPath: String) -> String? {
        EngineHelperSettings.expectedFenceCode(for: helperPath)
    }

    /// Whether the join is on for `identity`: the test copy only.
    nonisolated static func turnsOn(for identity: AppIdentity) -> Bool {
        identity.kind == .test && identity.bundleIdentifier == AppIdentity.testBundleIdentifier
    }

    /// The settings as they are now. Read at every start, so a corrected
    /// setting is used by the next Retry.
    nonisolated static func settings(from defaults: UserDefaults) -> EngineHelperSettings {
        func path(_ key: String) -> String {
            (defaults.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let vault = path(SettingsKey.vault)
        let memoryDb = path(SettingsKey.memoryDb)
        let memory: EngineHelperMemorySettings? = (vault.isEmpty && memoryDb.isEmpty)
            ? nil
            : EngineHelperMemorySettings(vaultDir: vault, memoryDbPath: memoryDb, keysMode: .testKeychain)
        let decisionsDir = path(SettingsKey.decisionsDir)
        let decisionsStore = path(SettingsKey.decisionsStore)
        let snapshotsDir = path(SettingsKey.snapshotsDir)
        let rawToolHome = path(SettingsKey.toolHome)
        let fence: EngineHelperFenceSettings? = (decisionsDir.isEmpty && decisionsStore.isEmpty && snapshotsDir.isEmpty && rawToolHome.isEmpty)
            ? nil
            : EngineHelperFenceSettings(
                decisionsDir: decisionsDir,
                decisionsStorePath: decisionsStore,
                snapshotsDir: snapshotsDir,
                keysMode: .testKeychain,
                toolHome: rawToolHome.isEmpty ? nil : rawToolHome
            )
        let rawRoomsDir = path(SettingsKey.roomsDir)
        let rooms: EngineHelperRoomsSettings? = rawRoomsDir.isEmpty
            ? nil
            : EngineHelperRoomsSettings(roomsDir: rawRoomsDir, keysMode: .testKeychain)
        let rawFactoryDir = path(SettingsKey.factoryDir)
        let factory: EngineHelperFactorySettings? = rawFactoryDir.isEmpty
            ? nil
            : EngineHelperFactorySettings(factoryDir: rawFactoryDir, keysMode: .testKeychain)
        return EngineHelperSettings(nodePath: path(SettingsKey.node), helperPath: path(SettingsKey.helper),
                                    logbookPath: path(SettingsKey.logbook), memory: memory, fence: fence,
                                    rooms: rooms, factory: factory,
                                    stopAnswering: defaults.bool(forKey: SettingsKey.stopAnswering))
    }

    /// True Convo Test's engine join; nil for every other identity, the real
    /// app included. Nil too when the private folder the helper starts in
    /// cannot be made, under the Desk's own invented-data folder (`paths`).
    /// The supervisor is the one bundled beside `executable`. `defaults` is
    /// True Convo Test's settings domain.
    public static func make(for identity: AppIdentity, paths: DeskPaths, executable: URL?, defaults: UserDefaults,
                            localModelRunner: (any RoomLocalModelDispatching)? = nil,
                            log: @escaping @Sendable (_ event: String, _ detail: String) -> Void) -> EngineJoin? {
        guard turnsOn(for: identity) else { return nil }
        guard let executable else {
            log("engine.wiring.off", "reason=no-executable")
            return nil
        }
        guard let base = try? paths.prepareBase(), let parent = EngineHelperPlaces.prepareWorkParent(in: base) else {
            log("engine.wiring.off", "reason=work-folder")
            return nil
        }
        let box = DefaultsBox(defaults)
        let readSettings: @Sendable () -> EngineHelperSettings = { EngineJoin.settings(from: box.defaults) }
        let supervisorPath = EngineHelperPlaces.supervisorPath(besides: executable)
        let connection = EngineHelperConnection(currentSettings: readSettings,
                                                supervisorPath: supervisorPath,
                                                workParent: parent)
        let claudeBin = (defaults.string(forKey: SettingsKey.claudeBinary) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let codexBin = (defaults.string(forKey: SettingsKey.codexBinary) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let proxyHost = (defaults.string(forKey: SettingsKey.testProxyTargetHost) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let proxyPort = defaults.integer(forKey: SettingsKey.testProxyTargetPort)
        let isValidLoopbackProxy = LoopbackRoomProxySidecar.isNumericLoopbackHost(proxyHost) && (1...65535).contains(proxyPort)
        let proxyTargets: [RoomAllowedProxyTarget] = isValidLoopbackProxy
            ? [RoomAllowedProxyTarget(host: proxyHost, port: proxyPort)]
            : []
        let cliPolicy = RoomCLILanePolicy.defaultVerified(
            claudeBinary: claudeBin.isEmpty ? nil : claudeBin,
            codexBinary: codexBin.isEmpty ? nil : codexBin,
            providerHostOverride: isValidLoopbackProxy ? proxyHost : nil
        )
        let factoryCLIPolicy = FactoryBuilderCLILanePolicy.defaultVerified(
            claudeBinary: claudeBin.isEmpty ? nil : claudeBin,
            codexBinary: codexBin.isEmpty ? nil : codexBin,
            providerHostOverride: isValidLoopbackProxy ? proxyHost : nil
        )
        log("engine.wiring.on", "")
        return EngineJoin(connection: connection,
                          currentSettings: readSettings,
                          supervisorPath: supervisorPath,
                          workParent: parent,
                          localModelRunner: localModelRunner,
                          cliPolicy: cliPolicy,
                          factoryCLIPolicy: factoryCLIPolicy,
                          strictProxyTargets: proxyTargets,
                          log: log)
    }

    /// The one start made without the owner asking, at launch. Returns at
    /// once; the status line follows the result. When Contract v3 fence mode is
    /// running (either here or after a later `controls.retry()`), `controls.onRunning`
    /// automatically runs dead-PID crash recovery and starts the 30-day prune scheduler.
    public func start() {
        let controls = self.controls
        let log = self.log
        Task {
            await controls.start()
            log("engine.start", "state=\(Self.logName(controls.state))")
        }
    }

    /// The app's quit: stops the snapshot prune scheduler, says goodbye to the
    /// helper and waits, at most `seconds`, for it to be gone. If it isn't by
    /// then, or the app is killed instead of quitting, the supervisor ends it
    /// within seconds of the app's exit (the kill proof).
    public nonisolated func sayGoodbyeAtQuit(waitingUpTo seconds: Double = 3) {
        let done = DispatchSemaphore(value: 0)
        let connection = self.connection
        let maintenance = self.fenceMaintenance
        let coordinator = self.roomCoordinator
        let factoryCoordinator = self.factoryCoordinator
        let gates = self.roomGates
        Task.detached {
            gates.stopEndSignals()
            await factoryCoordinator.stopSleepObserver()
            await factoryCoordinator.tearDownActiveBuild(reason: "app-quit")
            await coordinator.stopSleepObserver()
            await coordinator.tearDownAllWorkers(reason: "app-quit")
            await maintenance.stopMaintenance()
            await connection.stop()
            done.signal()
        }
        _ = done.wait(timeout: .now() + seconds)
    }

    /// A fixed word per state for the log: never a path or a version string.
    nonisolated static func logName(_ state: DeskEngineState) -> String {
        switch state {
        case .notStarted: return "not-started"
        case .notSet: return "not-set"
        case .memorySettingsRefused: return "memory-settings-refused"
        case .fenceSettingsRefused: return "fence-settings-refused"
        case .roomsSettingsRefused: return "rooms-settings-refused"
        case .factorySettingsRefused: return "factory-settings-refused"
        case .notFound: return "not-found"
        case .starting: return "starting"
        case .running: return "running"
        case .versionMismatch: return "version-mismatch"
        case .stopped: return "stopped"
        }
    }
}

/// Thread-safe holder for the native Room Manager opener closure.
final class OpenManagerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var opener: (@MainActor () -> Void)?

    func set(_ next: (@MainActor () -> Void)?) {
        lock.withLock { opener = next }
    }

    func get() -> (@MainActor () -> Void)? {
        lock.withLock { opener }
    }
}

/// Thread-safe holder for the native Work Order sheet opener closure.
final class OpenWorkOrderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var opener: (@MainActor ([String: String]) -> Void)?

    func set(_ next: (@MainActor ([String: String]) -> Void)?) {
        lock.withLock { opener = next }
    }

    func get() -> (@MainActor ([String: String]) -> Void)? {
        lock.withLock { opener }
    }
}

private enum RoomGetWireReply: Sendable {
    case v4(EngineHelperRoomGetReply)
    case v5(EngineHelperRoomGetReplyV5)
}

/// Gated WebView lane for True Convo Test meeting rooms.
/// Admits ONLY the 6 non-authority operations (`rooms.list`, `rooms.get`, `rooms.say`,
/// `rooms.stop`, `rooms.delivery.retry`, zero-arg `rooms.manageOpen`).
/// Strips raw host paths (`folder`, `readFirst`, `members[].folder`, `events[].folder`,
/// `events[].files`, `events[].member.folder`) from `rooms.get` responses before reaching WebView.
final class EngineJoinRoomsWebViewLane: DeskRoomsWebViewLane, @unchecked Sendable {
    private let connection: EngineHelperConnection
    private let coordinator: RoomTurnCoordinator
    private let openManagerBox: OpenManagerBox
    private let currentSettings: @Sendable () -> EngineHelperSettings
    private let onRetryConnection: @Sendable () async -> Void

    init(connection: EngineHelperConnection,
         coordinator: RoomTurnCoordinator,
         openManagerBox: OpenManagerBox,
         currentSettings: @escaping @Sendable () -> EngineHelperSettings,
         onRetryConnection: @escaping @Sendable () async -> Void) {
        self.connection = connection
        self.coordinator = coordinator
        self.openManagerBox = openManagerBox
        self.currentSettings = currentSettings
        self.onRetryConnection = onRetryConnection
    }

    func handleWindowClosed() async {
        await coordinator.tearDownAllWorkers(reason: "window-closed")
    }

    private func roomsSetupRefusal(echo: HostEcho) -> HostResponse? {
        let settings = currentSettings()
        if let factory = settings.factory {
            if let v5Refusal = factory.validateCumulativeV5Startup(
                logbookPath: settings.logbookPath,
                memorySettings: settings.memory,
                fenceSettings: settings.fence,
                roomsSettings: settings.rooms,
                allowRealKeychain: false
            ), v5Refusal != .notSet {
                return HostResponse(echo: echo, outcome: .refused, fields: [
                    "reason": .string("half-configured"),
                    "detail": .string(v5Refusal.plainWords),
                ])
            }
        }
        guard let rooms = settings.rooms else {
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("not-set"),
            ])
        }
        guard let refusal = rooms.validateCumulativeV4Startup(
            memorySettings: settings.memory,
            fenceSettings: settings.fence,
            logbookPath: settings.logbookPath,
            allowRealKeychain: false
        ) else {
            return nil
        }
        if refusal == .notSet {
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("not-set"),
            ])
        }
        return HostResponse(echo: echo, outcome: .refused, fields: [
            "reason": .string("half-configured"),
            "detail": .string(refusal.plainWords),
        ])
    }

    func handle(_ request: DeskRoomsWebViewRequest) async -> HostResponse {
        do {
            switch request.operation {
            case .list:
                let allowedKeys: Set<String> = ["domain", "parent", "cursor", "limit", "retryConnection"]
                guard Set(request.payload.keys).isSubset(of: allowedKeys) else {
                    return .refused(.unknownField, echo: request.echo)
                }
                var shouldRetryConnection = false
                if let raw = request.payload["retryConnection"] {
                    guard case .bool(let flag) = raw else { return .refused(.malformedEnvelope, echo: request.echo) }
                    shouldRetryConnection = flag
                }
                if let setupRefusal = roomsSetupRefusal(echo: request.echo) {
                    return setupRefusal
                }
                if shouldRetryConnection {
                    await onRetryConnection()
                }
                var domain: String? = nil
                if let raw = request.payload["domain"] {
                    guard let s = raw.stringValue else { return .refused(.malformedEnvelope, echo: request.echo) }
                    domain = s
                }
                var parentFilter: String?? = nil
                if let raw = request.payload["parent"] {
                    switch raw {
                    case .null: parentFilter = .some(nil)
                    case .string(let s): parentFilter = .some(s)
                    default: return .refused(.malformedEnvelope, echo: request.echo)
                    }
                }
                var cursor: String? = nil
                if let raw = request.payload["cursor"] {
                    guard let s = raw.stringValue else { return .refused(.malformedEnvelope, echo: request.echo) }
                    cursor = s
                }
                var limit: Int? = nil
                if let raw = request.payload["limit"] {
                    guard let n = raw.safeIntegerValue else { return .refused(.malformedEnvelope, echo: request.echo) }
                    limit = n
                }
                let reply = try await connection.runRoomsCumulative(
                    v4: { try await $0.listRooms(domain: domain, parent: parentFilter, cursor: cursor, limit: limit) },
                    v5: { try await $0.listRooms(domain: domain, parent: parentFilter, cursor: cursor, limit: limit) }
                )
                let roomsJSON: [JSONValue] = reply.rooms.map { room in
                    var obj: [String: JSONValue] = [
                        "roomId": .string(room.roomId),
                        "roomRevision": .number(Double(room.roomRevision)),
                        "title": .string(room.title),
                        "memberCount": .number(Double(room.memberCount)),
                        "domains": .array(room.domains.map(JSONValue.string)),
                        "hasFolder": .bool(room.hasFolder),
                        "pendingSubthread": .bool(room.pendingSubthread),
                    ]
                    if let lead = room.lead { obj["lead"] = .string(lead) }
                    if let parent = room.parent { obj["parent"] = .string(parent) }
                    return .object(obj)
                }
                var fields: [String: JSONValue] = [
                    "rooms": .array(roomsJSON),
                    "truncated": .bool(reply.truncated),
                ]
                if let nextCursor = reply.nextCursor {
                    fields["nextCursor"] = .string(nextCursor)
                }
                return .ok(request.echo, fields)

            case .get:
                let allowedKeys: Set<String> = ["roomId", "afterSeq", "limit"]
                guard Set(request.payload.keys).isSubset(of: allowedKeys) else {
                    return .refused(.unknownField, echo: request.echo)
                }
                guard let roomId = request.payload["roomId"]?.stringValue, !roomId.isEmpty else {
                    return .refused(.malformedEnvelope, echo: request.echo)
                }
                if let setupRefusal = roomsSetupRefusal(echo: request.echo) {
                    return setupRefusal
                }
                var afterSeq: Int? = nil
                if let raw = request.payload["afterSeq"] {
                    guard let n = raw.safeIntegerValue else { return .refused(.malformedEnvelope, echo: request.echo) }
                    afterSeq = n
                }
                var limit: Int? = nil
                if let raw = request.payload["limit"] {
                    guard let n = raw.safeIntegerValue else { return .refused(.malformedEnvelope, echo: request.echo) }
                    limit = n
                }
                let wireReply = try await connection.runRoomsCumulative(
                    v4: { RoomGetWireReply.v4(try await $0.getRoom(roomId: roomId, afterSeq: afterSeq, limit: limit)) },
                    v5: { RoomGetWireReply.v5(try await $0.getRoomV5(roomId: roomId, afterSeq: afterSeq, limit: limit, surface: .webview)) }
                )
                switch wireReply {
                case .v4(let reply):
                    return .ok(request.echo, Self.encodeRoomGet(reply))
                case .v5(let replyV5):
                    return .ok(request.echo, Self.encodeRoomGet(replyV5.asV4Reply, buildProposals: replyV5.buildProposals))
                }

            case .say:
                let allowedKeys: Set<String> = ["roomId", "body", "expectedRevision"]
                guard Set(request.payload.keys).isSubset(of: allowedKeys) else {
                    return .refused(.unknownField, echo: request.echo)
                }
                guard let roomId = request.payload["roomId"]?.stringValue, !roomId.isEmpty,
                      let body = request.payload["body"]?.stringValue,
                      let expectedRevision = request.payload["expectedRevision"]?.safeIntegerValue else {
                    return .refused(.malformedEnvelope, echo: request.echo)
                }
                if let setupRefusal = roomsSetupRefusal(echo: request.echo) {
                    return setupRefusal
                }
                let reply = try await coordinator.say(roomId: roomId, body: body, expectedRevision: expectedRevision)
                var fields: [String: JSONValue] = [
                    "roomRevision": .number(Double(reply.roomRevision)),
                    "message": Self.encodeRoomMessage(reply.message),
                    "unavailable": .array(reply.unavailable.map(JSONValue.string)),
                    "unrouted": .bool(reply.unrouted),
                ]
                if let halted = reply.halted {
                    fields["halted"] = .array(halted.map(JSONValue.string))
                }
                if let nextSeat = reply.nextDeliveryPlan?.seat {
                    fields["nextSeat"] = .string(nextSeat)
                }
                return .ok(request.echo, fields)

            case .stop:
                let allowedKeys: Set<String> = ["roomId"]
                guard Set(request.payload.keys).isSubset(of: allowedKeys) else {
                    return .refused(.unknownField, echo: request.echo)
                }
                guard let roomId = request.payload["roomId"]?.stringValue, !roomId.isEmpty else {
                    return .refused(.malformedEnvelope, echo: request.echo)
                }
                let stopResult = await coordinator.stopRoomWithStatus(roomId)
                if stopResult.hadActiveTurn && !stopResult.saved {
                    return HostResponse(echo: request.echo, outcome: .refused, fields: [
                        "reason": .string("rooms-stop-not-saved"),
                        "detail": .string("Stopped the active participant locally, but could not save the stop yet. Press Stop again to save it."),
                    ])
                }
                return .ok(request.echo, ["stopped": .bool(stopResult.hadActiveTurn && stopResult.saved)])

            case .deliveryRetry:
                let allowedKeys: Set<String> = ["roomId", "deliveryRequestId", "expectedRevision"]
                guard Set(request.payload.keys).isSubset(of: allowedKeys) else {
                    return .refused(.unknownField, echo: request.echo)
                }
                guard let roomId = request.payload["roomId"]?.stringValue, !roomId.isEmpty,
                      let deliveryRequestId = request.payload["deliveryRequestId"]?.stringValue, !deliveryRequestId.isEmpty,
                      let expectedRevision = request.payload["expectedRevision"]?.safeIntegerValue else {
                    return .refused(.malformedEnvelope, echo: request.echo)
                }
                if let setupRefusal = roomsSetupRefusal(echo: request.echo) {
                    return setupRefusal
                }
                let reply = try await coordinator.retryDelivery(
                    roomId: roomId,
                    deliveryRequestId: deliveryRequestId,
                    expectedRevision: expectedRevision
                )
                return .ok(request.echo, [
                    "roomRevision": .number(Double(reply.roomRevision)),
                    "deliveryRequestId": .string(reply.nextDeliveryPlan.deliveryRequestId),
                    "attempt": .number(Double(reply.nextDeliveryPlan.attempt)),
                ])

            case .manageOpen:
                guard request.payload.isEmpty else {
                    return .refused(.unknownField, echo: request.echo)
                }
                let opener = openManagerBox.get()
                await MainActor.run { opener?() }
                return .ok(request.echo, ["opened": .bool(opener != nil)])
            }
        } catch let coordErr as RoomTurnCoordinatorError {
            if case .roomTurnBusy = coordErr {
                return HostResponse(echo: request.echo, outcome: .refused, fields: [
                    "reason": .string("rooms-busy"),
                    "detail": .string("A participant is already answering in this room. Wait for it to finish or press Stop first."),
                ])
            }
            let status = await connection.status
            return Self.mapStatusFallback(status, echo: request.echo)
        } catch let v4Err as EngineHelperV4Error {
            let status = await connection.status
            switch v4Err {
            case .refused(let reason, _):
                return mapRefusalReason(reason, echo: request.echo, status: status)
            case .helper(let helperErr):
                return mapHelperError(helperErr, echo: request.echo, status: status)
            case .undoConflict:
                return HostResponse(echo: request.echo, outcome: .refused, fields: [
                    "reason": .string("undo-conflict"),
                ])
            }
        } catch let helperErr as EngineHelperError {
            let status = await connection.status
            return mapHelperError(helperErr, echo: request.echo, status: status)
        } catch {
            let status = await connection.status
            return Self.mapStatusFallback(status, echo: request.echo)
        }
    }

    private func mapRefusalReason(_ reason: String, echo: HostEcho, status: EngineHelperStatus) -> HostResponse {
        if reason == "rooms-not-set" {
            if let setupRefusal = roomsSetupRefusal(echo: echo) {
                return setupRefusal
            }
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("disconnected"),
            ])
        }
        if reason == "unsupported-version" {
            let seen: Int
            if case .versionMismatch(let s) = status { seen = s } else { seen = 3 }
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("version-mismatch"),
                "seenVersion": .number(Double(seen)),
            ])
        }
        return HostResponse(echo: echo, outcome: .refused, fields: [
            "reason": .string(reason),
            "detail": .string(EngineHelperRefusalReasonV4.plainWords(for: reason, operation: echo.operation)),
        ])
    }

    private func mapHelperError(_ err: EngineHelperError, echo: HostEcho, status: EngineHelperStatus) -> HostResponse {
        switch err {
        case .refused(let reason):
            return mapRefusalReason(reason, echo: echo, status: status)
        case .stuck:
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("timeout"),
            ])
        case .stopped:
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("stopped"),
            ])
        case .notRunning:
            return Self.mapStatusFallback(status, echo: echo)
        case .badReply:
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("disconnected"),
            ])
        }
    }

    private static func mapStatusFallback(_ status: EngineHelperStatus, echo: HostEcho) -> HostResponse {
        switch status {
        case .stopped:
            return HostResponse(echo: echo, outcome: .refused, fields: ["reason": .string("stopped")])
        case .versionMismatch(let seen):
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("version-mismatch"),
                "seenVersion": .number(Double(seen)),
            ])
        case .roomsRefused(let refusal):
            if refusal == .notSet {
                return HostResponse(echo: echo, outcome: .refused, fields: ["reason": .string("not-set")])
            }
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("half-configured"),
                "detail": .string(refusal.plainWords),
            ])
        case .factoryRefused(let refusal):
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("half-configured"),
                "detail": .string(refusal.plainWords),
            ])
        case .fenceRefused(let refusal):
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("half-configured"),
                "detail": .string(refusal.plainWords),
            ])
        case .memoryRefused(let refusal):
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("half-configured"),
                "detail": .string(refusal.plainWords),
            ])
        case .notSet:
            return HostResponse(echo: echo, outcome: .refused, fields: ["reason": .string("not-set")])
        case .notStarted, .notFound, .starting, .running:
            return HostResponse(echo: echo, outcome: .refused, fields: ["reason": .string("disconnected")])
        }
    }

    private static func encodeRoomMessage(_ msg: EngineHelperRoomMessage) -> JSONValue {
        var fromObj: [String: JSONValue] = [
            "name": .string(msg.from.name),
            "kind": .string(msg.from.kind.rawValue),
        ]
        if let lane = msg.from.lane { fromObj["lane"] = .string(lane) }
        var obj: [String: JSONValue] = [
            "seq": .number(Double(msg.seq)),
            "id": .string(msg.id),
            "at": .string(msg.at),
            "type": .string(msg.type),
            "from": .object(fromObj),
            "to": .array(msg.to.map(JSONValue.string)),
            "body": .string(msg.body),
        ]
        if let replyTo = msg.replyTo { obj["replyTo"] = .number(Double(replyTo)) }
        if let unavailable = msg.unavailable { obj["unavailable"] = .array(unavailable.map(JSONValue.string)) }
        if let lead = msg.lead { obj["lead"] = .string(lead) }
        return .object(obj)
    }

    private static func encodeRoomMember(_ m: EngineHelperRoomMember) -> JSONValue {
        var obj: [String: JSONValue] = [
            "name": .string(m.name),
            "kind": .string(m.kind.rawValue),
            "hasFolder": .bool(m.folder != nil),
        ]
        if let lane = m.lane { obj["lane"] = .string(lane) }
        if let model = m.model { obj["model"] = .string(model) }
        if let speaksFor = m.speaksFor { obj["speaksFor"] = .string(speaksFor) }
        if let generation = m.generation { obj["generation"] = .number(Double(generation)) }
        if let joinedSeq = m.joinedSeq { obj["joinedSeq"] = .number(Double(joinedSeq)) }
        return .object(obj)
    }

    static func encodeRoomGet(_ reply: EngineHelperRoomGetReply,
                              buildProposals: [EngineHelperWorkOrderProposalEntryV5]? = nil) -> [String: JSONValue] {
        let membersJSON: [JSONValue] = reply.members.map(Self.encodeRoomMember)
        let pendingJSON: [JSONValue] = reply.pendingDeliveries.map { p in
            .object([
                "messageSeq": .number(Double(p.messageSeq)),
                "seat": .string(p.seat),
                "deliveryRequestId": .string(p.deliveryRequestId),
                "status": .string(p.status.rawValue),
            ])
        }
        let unknownJSON: [JSONValue] = reply.unknownDeliveries.map { u in
            var obj: [String: JSONValue] = [
                "messageSeq": .number(Double(u.messageSeq)),
                "seat": .string(u.seat),
                "deliveryRequestId": .string(u.deliveryRequestId),
            ]
            if let error = u.error { obj["error"] = .string(error) }
            return .object(obj)
        }
        let pendingSubthreadsJSON: [JSONValue] = reply.pendingSubthreads.map { s in
            .object([
                "roomId": .string(s.roomId),
                "title": .string(s.title),
                "by": .string(s.by),
            ])
        }
        let eventsJSON: [JSONValue] = reply.events.map { ev in
            var obj: [String: JSONValue] = [
                "seq": .number(Double(ev.seq)),
                "id": .string(ev.id),
                "at": .string(ev.at),
                "type": .string(ev.type),
            ]
            if let title = ev.title { obj["title"] = .string(title) }
            if let agentsMayAddress = ev.agentsMayAddress { obj["agentsMayAddress"] = .bool(agentsMayAddress) }
            if let turnBudget = ev.turnBudget { obj["turnBudget"] = .number(Double(turnBudget)) }
            if let member = ev.member { obj["member"] = Self.encodeRoomMember(member) }
            if let name = ev.name { obj["name"] = .string(name) }
            if let domains = ev.domains { obj["domains"] = .array(domains.map(JSONValue.string)) }
            if let parent = ev.parent { obj["parent"] = .string(parent) }
            if let from = ev.from {
                var f: [String: JSONValue] = ["name": .string(from.name), "kind": .string(from.kind.rawValue)]
                if let lane = from.lane { f["lane"] = .string(lane) }
                obj["from"] = .object(f)
            }
            if let to = ev.to { obj["to"] = .array(to.map(JSONValue.string)) }
            if let body = ev.body { obj["body"] = .string(body) }
            if let replyTo = ev.replyTo { obj["replyTo"] = .number(Double(replyTo)) }
            if let unavailable = ev.unavailable { obj["unavailable"] = .array(unavailable.map(JSONValue.string)) }
            if let lead = ev.lead { obj["lead"] = .string(lead) }
            if let message = ev.message { obj["message"] = .number(Double(message)) }
            if let status = ev.status { obj["status"] = .string(status) }
            if let requestId = ev.requestId { obj["requestId"] = .string(requestId) }
            if let error = ev.error { obj["error"] = .string(error) }
            if let reason = ev.reason { obj["reason"] = .string(reason) }
            if let pending = ev.pending { obj["pending"] = .array(pending.map(JSONValue.string)) }
            if let child = ev.child { obj["child"] = .string(child) }
            if let by = ev.by { obj["by"] = .string(by) }
            if let verdict = ev.verdict { obj["verdict"] = .string(verdict.rawValue) }
            if let note = ev.note { obj["note"] = .string(note) }
            return .object(obj)
        }
        var fields: [String: JSONValue] = [
            "roomId": .string(reply.roomId),
            "roomRevision": .number(Double(reply.roomRevision)),
            "title": .string(reply.title),
            "agentsMayAddress": .bool(reply.agentsMayAddress),
            "turnBudget": .number(Double(reply.turnBudget)),
            "turnsUsed": .number(Double(reply.turnsUsed)),
            "hasFolder": .bool(reply.folder != nil),
            "members": .array(membersJSON),
            "domains": .array(reply.domains.map(JSONValue.string)),
            "pendingDeliveries": .array(pendingJSON),
            "unknownDeliveries": .array(unknownJSON),
            "pendingSubthreads": .array(pendingSubthreadsJSON),
            "events": .array(eventsJSON),
            "truncated": .bool(reply.truncated),
        ]
        if let lead = reply.lead { fields["lead"] = .string(lead) }
        if let parent = reply.parent { fields["parent"] = .string(parent) }
        if let origin = reply.origin {
            fields["origin"] = .object([
                "parent": .string(origin.parent),
                "message": .number(Double(origin.message)),
                "by": .string(origin.by),
            ])
        }
        if let intent = reply.intent {
            var intentObj: [String: JSONValue] = ["verdict": .string(intent.verdict.rawValue)]
            if let note = intent.note { intentObj["note"] = .string(note) }
            fields["intent"] = .object(intentObj)
        }
        if let halted = reply.halted { fields["halted"] = .array(halted.map(JSONValue.string)) }
        if let nextAfterSeq = reply.nextAfterSeq { fields["nextAfterSeq"] = .number(Double(nextAfterSeq)) }
        if let buildProposals {
            fields["buildProposals"] = .array(buildProposals.map { prop in
                var p: [String: JSONValue] = [
                    "proposalId": .string(prop.proposalId),
                    "roomId": .string(prop.roomId),
                    "roomRevision": .number(Double(prop.roomRevision)),
                    "ownerMessageSeq": .number(Double(prop.ownerMessageSeq)),
                    "deliveryAttempt": .number(Double(prop.deliveryAttempt)),
                    "status": .string(prop.status.rawValue),
                    "hasTask": .bool(prop.hasTask),
                    "proofCount": .number(Double(prop.proofCount)),
                ]
                if let leadSeat = prop.leadSeat { p["leadSeat"] = .string(leadSeat) }
                if let drafter = prop.drafter { p["drafter"] = .string(drafter) }
                return .object(p)
            })
        }
        return fields
    }
}

/// Gated WebView lane for True Convo Test build-safe (factory) operations.
/// Admits ONLY the 4 non-authority operations (`factory.list`, `factory.get`,
/// `factory.stop`, `factory.workOrderOpen`) and emits metadata summaries only.
private final class EngineJoinFactoryWebViewLane: DeskFactoryWebViewLane, @unchecked Sendable {
    private let connection: EngineHelperConnection
    private let coordinator: FactoryJobCoordinator
    private let openWorkOrderBox: OpenWorkOrderBox
    private let currentSettings: @Sendable () -> EngineHelperSettings
    private let onRetryConnection: @Sendable () async -> Void

    init(connection: EngineHelperConnection,
         coordinator: FactoryJobCoordinator,
         openWorkOrderBox: OpenWorkOrderBox,
         currentSettings: @escaping @Sendable () -> EngineHelperSettings,
         onRetryConnection: @escaping @Sendable () async -> Void) {
        self.connection = connection
        self.coordinator = coordinator
        self.openWorkOrderBox = openWorkOrderBox
        self.currentSettings = currentSettings
        self.onRetryConnection = onRetryConnection
    }

    func handleWindowClosed() async {
        await coordinator.tearDownActiveBuild(reason: "window-closed")
    }

    private func factorySetupRefusal(echo: HostEcho) -> HostResponse? {
        let settings = currentSettings()
        guard let factory = settings.factory else {
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("not-set"),
            ])
        }
        guard let refusal = factory.validateCumulativeV5Startup(
            logbookPath: settings.logbookPath,
            memorySettings: settings.memory,
            fenceSettings: settings.fence,
            roomsSettings: settings.rooms,
            allowRealKeychain: false
        ) else {
            return nil
        }
        if refusal == .notSet {
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("not-set"),
            ])
        }
        return HostResponse(echo: echo, outcome: .refused, fields: [
            "reason": .string("half-configured"),
            "detail": .string(refusal.plainWords),
        ])
    }

    func handle(_ request: DeskFactoryWebViewRequest) async -> HostResponse {
        await handle(request, isStillActive: { true })
    }

    func handle(_ request: DeskFactoryWebViewRequest,
                isStillActive: @escaping @MainActor @Sendable () -> Bool) async -> HostResponse {
        do {
            switch request.operation {
            case .list:
                let allowedKeys: Set<String> = ["roomId", "cursor", "limit", "retryConnection"]
                guard Set(request.payload.keys).isSubset(of: allowedKeys) else {
                    return .refused(.unknownField, echo: request.echo)
                }
                var shouldRetryConnection = false
                if let raw = request.payload["retryConnection"] {
                    guard case .bool(let flag) = raw else { return .refused(.malformedEnvelope, echo: request.echo) }
                    shouldRetryConnection = flag
                }
                if let setupRefusal = factorySetupRefusal(echo: request.echo) {
                    return setupRefusal
                }
                if shouldRetryConnection {
                    await onRetryConnection()
                }
                var roomId: String? = nil
                if let raw = request.payload["roomId"] {
                    guard let s = raw.stringValue else { return .refused(.malformedEnvelope, echo: request.echo) }
                    roomId = s
                }
                var cursor: String? = nil
                if let raw = request.payload["cursor"] {
                    guard let s = raw.stringValue else { return .refused(.malformedEnvelope, echo: request.echo) }
                    cursor = s
                }
                var limit: Int? = nil
                if let raw = request.payload["limit"] {
                    guard let n = raw.safeIntegerValue else { return .refused(.malformedEnvelope, echo: request.echo) }
                    limit = n
                }
                let reply = try await connection.runFactory {
                    try await $0.listJobs(roomId: roomId, cursor: cursor, limit: limit)
                }
                var fields: [String: JSONValue] = [
                    "jobs": .array(reply.jobs.map(Self.encodeJobSummary)),
                    "truncated": .bool(reply.truncated),
                ]
                if let nextCursor = reply.nextCursor {
                    fields["nextCursor"] = .string(nextCursor)
                }
                return .ok(request.echo, fields)

            case .get:
                let allowedKeys: Set<String> = ["jobId"]
                guard Set(request.payload.keys).isSubset(of: allowedKeys) else {
                    return .refused(.unknownField, echo: request.echo)
                }
                guard let jobId = request.payload["jobId"]?.stringValue, !jobId.isEmpty else {
                    return .refused(.malformedEnvelope, echo: request.echo)
                }
                if let setupRefusal = factorySetupRefusal(echo: request.echo) {
                    return setupRefusal
                }
                let reply = try await connection.runFactory {
                    try await $0.getJobWebView(jobId: jobId)
                }
                return .ok(request.echo, [
                    "surface": .string(reply.surface.rawValue),
                    "job": Self.encodeJobSummary(reply.job),
                ])

            case .stop:
                let allowedKeys: Set<String> = ["jobId", "expectedRevision"]
                guard Set(request.payload.keys).isSubset(of: allowedKeys) else {
                    return .refused(.unknownField, echo: request.echo)
                }
                guard let jobId = request.payload["jobId"]?.stringValue, !jobId.isEmpty,
                      let expectedRevision = request.payload["expectedRevision"]?.safeIntegerValue else {
                    return .refused(.malformedEnvelope, echo: request.echo)
                }
                if let setupRefusal = factorySetupRefusal(echo: request.echo) {
                    return setupRefusal
                }
                let transition = try await coordinator.stopBuild(jobId: jobId, expectedRevision: expectedRevision)
                var fields: [String: JSONValue] = [
                    "jobId": .string(transition.jobId),
                    "status": .string(transition.status.rawValue),
                    "jobRevision": .number(Double(transition.jobRevision)),
                    "recorded": .bool(transition.recorded),
                    "reservationReleased": .bool(transition.reservationReleased),
                    "cleanupPending": .bool(transition.cleanupPending),
                    "coordinationPending": .bool(transition.coordinationPending),
                ]
                if let failure = transition.failure { fields["failure"] = .string(failure.rawValue) }
                if let runsUpdated = transition.runsUpdated { fields["runsUpdated"] = .bool(runsUpdated) }
                if let ledgerPending = transition.ledgerPending { fields["ledgerPending"] = .bool(ledgerPending) }
                return .ok(request.echo, fields)

            case .workOrderOpen:
                guard Set(request.payload.keys).isSubset(of: DeskFactoryWebViewRequestDecoder.workOrderOpenPayloadKeys) else {
                    return .refused(.unknownField, echo: request.echo)
                }
                var params: [String: String] = [:]
                for (key, value) in request.payload {
                    guard let text = value.stringValue else {
                        return .refused(.malformedEnvelope, echo: request.echo)
                    }
                    params[key] = text
                }
                let immutableParams = params
                let opener = openWorkOrderBox.get()
                let opened = await MainActor.run { () -> Bool in
                    guard isStillActive() else { return false }
                    opener?(immutableParams)
                    return true
                }
                guard opened else {
                    return .refused(.locked, echo: request.echo)
                }
                return .ok(request.echo, ["opened": .bool(opener != nil)])
            }
        } catch let v5Err as EngineHelperV5Error {
            let status = await connection.status
            switch v5Err {
            case .refused(let reason, _, let details):
                return mapRefusalReason(reason, details: details, echo: request.echo, status: status)
            case .helper(let helperErr):
                return mapHelperError(helperErr, echo: request.echo, status: status)
            case .undoConflict:
                return HostResponse(echo: request.echo, outcome: .refused, fields: [
                    "reason": .string("undo-conflict"),
                ])
            }
        } catch let helperErr as EngineHelperError {
            let status = await connection.status
            return mapHelperError(helperErr, echo: request.echo, status: status)
        } catch let coordErr as FactoryCoordinatorError {
            return Self.mapCoordinatorError(coordErr, echo: request.echo)
        } catch {
            let status = await connection.status
            return Self.mapStatusFallback(status, echo: request.echo)
        }
    }

    private static func alreadyEndedDetail(for status: EngineHelperFactoryJobStatus) -> String {
        switch status {
        case .unknown:
            return "This build was already interrupted and is no longer running. Refresh to see recovery options."
        case .waitingApproval:
            return "This build already finished and is waiting for your approval. Refresh to see it."
        case .exported:
            return "This build has already been exported. Refresh to see the release."
        case .failed:
            return "This build already stopped with a failure. Refresh to see what went wrong."
        case .disputed:
            return "This build is already waiting on a disagreement. Refresh to review it."
        case .declined:
            return "This build was already declined. Refresh to see recovery options."
        case .discarded:
            return "This build was already discarded. Refresh to update the list."
        default:
            return "This build is no longer running. Refresh to see its current status."
        }
    }

    private static func mapCoordinatorError(_ err: FactoryCoordinatorError, echo: HostEcho) -> HostResponse {
        switch err {
        case .jobAlreadyEnded(let jobStatus, let jobRevision):
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("invalid-transition"),
                "detail": .string(alreadyEndedDetail(for: jobStatus)),
                "status": .string(jobStatus.rawValue),
                "jobRevision": .number(Double(jobRevision)),
            ])
        case .jobAlreadyActive:
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("busy"),
                "detail": .string("Another build is already running on this Mac."),
            ])
        case .cancelledBeforeLaunch:
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("stopped"),
                "detail": .string("The build was stopped before starting."),
            ])
        default:
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("invalid-transition"),
                "detail": .string(EngineHelperRefusalReasonV5.plainWords(for: "invalid-transition", operation: echo.operation)),
            ])
        }
    }

    private func mapRefusalReason(_ reason: String,
                                  details: EngineHelperFactoryRefusalDetails?,
                                  echo: HostEcho,
                                  status: EngineHelperStatus) -> HostResponse {
        if reason == "build-deferred-slice-6" {
            if let setupRefusal = factorySetupRefusal(echo: echo) {
                return setupRefusal
            }
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("disconnected"),
            ])
        }
        if reason == "unsupported-version" {
            let seen: Int
            if case .versionMismatch(let s) = status { seen = s } else { seen = 4 }
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("version-mismatch"),
                "seenVersion": .number(Double(seen)),
            ])
        }
        let message = (details?.message.flatMap { $0.isEmpty ? nil : $0 })
            ?? EngineHelperRefusalReasonV5.plainWords(for: reason, operation: echo.operation)
        var fields: [String: JSONValue] = [
            "reason": .string(reason),
            "detail": .string(message),
        ]
        if let job = details?.job {
            fields["status"] = .string(job.status.rawValue)
            fields["jobRevision"] = .number(Double(job.jobRevision))
        }
        return HostResponse(echo: echo, outcome: .refused, fields: fields)
    }

    private func mapHelperError(_ err: EngineHelperError, echo: HostEcho, status: EngineHelperStatus) -> HostResponse {
        switch err {
        case .refused(let reason):
            return mapRefusalReason(reason, details: nil, echo: echo, status: status)
        case .stuck:
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("timeout"),
            ])
        case .stopped:
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("stopped"),
            ])
        case .notRunning:
            return Self.mapStatusFallback(status, echo: echo)
        case .badReply:
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("disconnected"),
            ])
        }
    }

    private static func mapStatusFallback(_ status: EngineHelperStatus, echo: HostEcho) -> HostResponse {
        switch status {
        case .stopped:
            return HostResponse(echo: echo, outcome: .refused, fields: ["reason": .string("stopped")])
        case .versionMismatch(let seen):
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("version-mismatch"),
                "seenVersion": .number(Double(seen)),
            ])
        case .factoryRefused(let refusal):
            if refusal == .notSet {
                return HostResponse(echo: echo, outcome: .refused, fields: ["reason": .string("not-set")])
            }
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("half-configured"),
                "detail": .string(refusal.plainWords),
            ])
        case .roomsRefused(let refusal):
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("half-configured"),
                "detail": .string(refusal.plainWords),
            ])
        case .fenceRefused(let refusal):
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("half-configured"),
                "detail": .string(refusal.plainWords),
            ])
        case .memoryRefused(let refusal):
            return HostResponse(echo: echo, outcome: .refused, fields: [
                "reason": .string("half-configured"),
                "detail": .string(refusal.plainWords),
            ])
        case .notSet:
            return HostResponse(echo: echo, outcome: .refused, fields: ["reason": .string("not-set")])
        case .notStarted, .notFound, .starting, .running:
            return HostResponse(echo: echo, outcome: .refused, fields: ["reason": .string("disconnected")])
        }
    }

    private static func encodeJobSummary(_ job: EngineHelperFactoryJobSummary) -> JSONValue {
        var obj: [String: JSONValue] = [
            "jobId": .string(job.jobId),
            "title": .string(job.title),
            "roomId": .string(job.roomId),
            "kind": .string(job.kind.rawValue),
            "status": .string(job.status.rawValue),
            "jobRevision": .number(Double(job.jobRevision)),
            "round": .number(Double(job.round)),
            "steps": .object([
                "total": .number(Double(job.steps.total)),
                "passed": .number(Double(job.steps.passed)),
                "failed": .number(Double(job.steps.failed)),
            ]),
            "changedFileCount": .number(Double(job.changedFileCount)),
            "canOpenBuild": .bool(job.canOpenBuild),
            "createdAt": .string(job.createdAt),
            "updatedAt": .string(job.updatedAt),
        ]
        if let phase = job.phase { obj["phase"] = .string(phase) }
        if let testsRun = job.testsRun { obj["testsRun"] = .number(Double(testsRun)) }
        if let testsPassed = job.testsPassed { obj["testsPassed"] = .number(Double(testsPassed)) }
        if let failure = job.failure { obj["failure"] = .string(failure.rawValue) }
        return .object(obj)
    }
}

/// Plain local-model room turn outcome bridged from `ParticipantRoomBridge` into `EngineJoin`
/// without requiring `VoiceCursorMac` to import `EngineHelperClient` directly.
public enum EngineJoinLocalRoomOutcome: Equatable, Sendable {
    case replied(String)
    case replyTooLong
    case stopped
    case refused(String)
    case failed(String)
}

/// Closure adapter passed from `VoiceCursorMac` in True Convo Test only (`nil` in the real app).
public struct EngineJoinLocalRoomBridge: Sendable {
    public let run: @Sendable (String, String, String?, String) async -> EngineJoinLocalRoomOutcome
    public let cancel: @Sendable (String) async -> Void
    public let cancelAll: @Sendable () async -> Void

    public init(run: @escaping @Sendable (String, String, String?, String) async -> EngineJoinLocalRoomOutcome,
                cancel: @escaping @Sendable (String) async -> Void,
                cancelAll: @escaping @Sendable () async -> Void) {
        self.run = run
        self.cancel = cancel
        self.cancelAll = cancelAll
    }

    func toDispatcher() -> ClosureRoomLocalModelDispatcher {
        let run = self.run
        return ClosureRoomLocalModelDispatcher(
            run: { runId, sessionId, model, prompt in
                switch await run(runId, sessionId, model, prompt) {
                case .replied(let body): return .replied(body)
                case .replyTooLong: return .replyTooLong
                case .stopped: return .stopped
                case .refused(let reason): return .refused(reason)
                case .failed(let reason): return .failed(reason)
                }
            },
            cancel: cancel,
            cancelAll: cancelAll
        )
    }
}

/// True Convo Test's engine join; nil for every other identity, the real
/// app included.
extension EngineJoin {
    public static func make(for identity: AppIdentity,
                            paths: DeskPaths,
                            executable: URL?,
                            defaults: UserDefaults,
                            localRoomBridge: EngineJoinLocalRoomBridge?,
                            log: @escaping @Sendable (_ event: String, _ detail: String) -> Void) -> EngineJoin? {
        make(
            for: identity,
            paths: paths,
            executable: executable,
            defaults: defaults,
            localModelRunner: localRoomBridge?.toDispatcher(),
            log: log
        )
    }
}

/// Bridges `RoomTurnCoordinator` provider-host & metered-spend gates directly into the native
/// AppKit Decision Inbox (`decisions.ask(fenceKind: .keyBrokerFirstUse)` -> owner clicks Approve in
/// `EngineHelperDeskControls.decide(...)` -> persists/confirms in `EngineHelperTestRoomGates` -> claims & finishes) (F3).
actor NativeRoomGateDecisionBroker {
    private let bridge: any RoomUploadDecisionBridging
    private let gates: EngineHelperTestRoomGates
    private var pendingByDecisionId: [String: RoomNativeGateRequest] = [:]

    init(bridge: any RoomUploadDecisionBridging, gates: EngineHelperTestRoomGates) {
        self.bridge = bridge
        self.gates = gates
    }

    /// Sanitizes an arbitrary host/route into a valid `ENV_KEY_NAME_RE` (`^[A-Za-z_][A-Za-z0-9_]{0,127}$`)
    /// accepted by CONVO-CORE `decisions.ts` for `key-broker-first-use`, while keeping the readable
    /// host/route in `description` (Proof Check Round 4 P1 #1).
    nonisolated static func sanitizeEnvKeyName(prefix: String, raw: String) -> String {
        let cleanPrefix = prefix.uppercased().map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_")) ? ch : "_"
        }
        let mappedRaw = raw.uppercased().map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_")) ? ch : "_"
        }
        var combined = String(cleanPrefix) + "_" + String(mappedRaw)
        if combined.isEmpty || !(combined.first!.isASCII && (combined.first!.isLetter || combined.first! == "_")) {
            combined = "_" + combined
        }
        if combined.count > 128 {
            combined = String(combined.prefix(128))
        }
        return combined
    }

    func handleNativeApproval(decisionId: String) async {
        guard let req = pendingByDecisionId[decisionId] else { return }
        applyApproval(req)
    }

    func requestApproval(_ request: RoomNativeGateRequest) async -> Bool {
        let decisionId = "roomgate-\(UUID().uuidString.lowercased())"
        let actionId = "act-\(UUID().uuidString.lowercased())"
        let (service, keyName, description, jobId): (String, String, String, String)
        switch request {
        case .providerHost(let providerId, let host, let jid):
            service = providerId
            keyName = Self.sanitizeEnvKeyName(prefix: "PROVIDER_HOST", raw: host)
            description = "Approve provider host \(host) for \(providerId) room seat"
            jobId = jid
        case .meteredSpend(let providerId, let route, let jid):
            service = providerId
            keyName = Self.sanitizeEnvKeyName(prefix: "METERED_ROUTE", raw: route)
            description = "Confirm metered route \(route) spend for \(providerId) room seat"
            jobId = jid
        }
        guard let asked = try? await bridge.askDecision(
            decisionId: decisionId,
            actionId: actionId,
            description: description,
            details: .keyBrokerFirstUse(service: service, keyName: keyName, jobId: jobId)
        ) else {
            return false
        }
        pendingByDecisionId[asked.decisionId] = request
        defer { pendingByDecisionId.removeValue(forKey: asked.decisionId) }

        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if let status = try? await bridge.decisionStatus(decisionId: asked.decisionId) {
                let card = status.decision
                if card.state == "approved" {
                    guard !Task.isCancelled,
                          let digest = card.digest, !digest.isEmpty,
                          let claimId = try? await bridge.claimDecision(
                              decisionId: card.decisionId,
                              actionId: card.actionId,
                              digest: digest
                          ) else {
                        return false
                    }
                    let applied = applyApproval(request)
                    _ = try? await bridge.finishDecision(
                        decisionId: card.decisionId,
                        claimId: claimId,
                        outcome: applied ? "done" : "failed"
                    )
                    return applied
                }
                if card.state != "pending" {
                    return false
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @discardableResult
    private func applyApproval(_ request: RoomNativeGateRequest) -> Bool {
        switch request {
        case .providerHost(let providerId, let host, _):
            return (try? gates.approveProviderHost(providerId: providerId, host: host)) != nil
        case .meteredSpend(let providerId, let route, _):
            gates.confirmMeteredSpend(providerId: providerId, chargeableRoute: route)
            return true
        }
    }
}

/// `UserDefaults` is safe to read from any thread; this says so to the compiler.
private final class DefaultsBox: @unchecked Sendable {
    let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }
}
