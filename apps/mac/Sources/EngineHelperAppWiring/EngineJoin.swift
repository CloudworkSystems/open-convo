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
        /// Owner trial only: start the helper so it never answers.
        public static let stopAnswering = "EngineHelperStopAnswering"
    }

    /// The window's status line and the Runs screen's jobs.
    public let controls: EngineHelperDeskControls
    /// Concrete Contract v3 helper bridge for `FencedAgentLauncher` (Test only).
    public let fenceBridge: EngineHelperConnectionFenceBridge
    /// Startup crash-recovery & 24-hour 30-day APFS snapshot prune lifecycle (Test only).
    public let fenceMaintenance: EngineHelperFenceMaintenance
    private let connection: EngineHelperConnection
    private let currentSettings: @Sendable () -> EngineHelperSettings
    private let log: @Sendable (_ event: String, _ detail: String) -> Void

    init(connection: EngineHelperConnection,
         currentSettings: @escaping @Sendable () -> EngineHelperSettings = {
             EngineHelperSettings(nodePath: "", helperPath: "", logbookPath: "")
         },
         supervisorPath: String? = nil,
         workParent: URL? = nil,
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
        // Fire dead-PID crash recovery, 30-day prune loop, and screen-lock teardown whenever the
        // helper reaches `.running` — whether from launch `start()` OR a later owner `retry()`!
        controls.onRunning = { [weak self] in
            self?.startFenceMaintenanceIfConfigured()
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
        return EngineHelperSettings(nodePath: path(SettingsKey.node), helperPath: path(SettingsKey.helper),
                                    logbookPath: path(SettingsKey.logbook), memory: memory, fence: fence,
                                    stopAnswering: defaults.bool(forKey: SettingsKey.stopAnswering))
    }

    /// True Convo Test's engine join; nil for every other identity, the real
    /// app included. Nil too when the private folder the helper starts in
    /// cannot be made, under the Desk's own invented-data folder (`paths`).
    /// The supervisor is the one bundled beside `executable`. `defaults` is
    /// True Convo Test's settings domain.
    public static func make(for identity: AppIdentity, paths: DeskPaths, executable: URL?, defaults: UserDefaults,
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
        log("engine.wiring.on", "")
        return EngineJoin(connection: connection,
                          currentSettings: readSettings,
                          supervisorPath: supervisorPath,
                          workParent: parent,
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
        Task.detached {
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
        case .notFound: return "not-found"
        case .starting: return "starting"
        case .running: return "running"
        case .versionMismatch: return "version-mismatch"
        case .stopped: return "stopped"
        }
    }
}

/// `UserDefaults` is safe to read from any thread; this says so to the compiler.
private final class DefaultsBox: @unchecked Sendable {
    let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }
}
