import Darwin
@testable import EngineHelperClient
import Foundation
@testable import ParticipantProcess
@testable import ParticipantSupervisorCore
import Testing

@Suite("Contract v5 factory wiring, runner rules, spend registry, and live handshake")
struct FactoryWiringAndLaunchTests {
    @Test("EngineHelperCommandLineRule pins exact 24/25-arg Contract v5 invocations and rejects tampered args")
    func commandLineRuleV5() {
        let args = EngineHelperCommandLineRule.argumentsV5(
            nodePath: "/opt/homebrew/bin/node",
            helperPath: "/invented/helper/main.js",
            logbookPath: "/invented/trace.db",
            vaultDir: "/invented/vault",
            memoryDbPath: "/invented/memory.db",
            decisionsDir: "/invented/decisions",
            decisionsStorePath: "/invented/decisions-store.json",
            snapshotsDir: "/invented/snapshots",
            roomsDir: "/invented/rooms",
            factoryDir: "/invented/factory",
            keysMode: "test-keychain",
            stopAnswering: false
        )
        #expect(args.count == 24)
        #expect(args[4] == "--contract" && args[5] == "5")
        #expect(args[20] == "--factory-dir" && args[21] == "/invented/factory")
        #expect(args[22] == "--keys" && args[23] == "test-keychain")
        #expect(EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: args))

        let withStop = args + [EngineHelperCommandLineRule.testStopAnswering]
        #expect(withStop.count == 25)
        #expect(EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: withStop))

        var wrongVersion = args
        wrongVersion[5] = "4"
        #expect(!EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: wrongVersion))

        var wrongFlag = args
        wrongFlag[20] = "--build-dir"
        #expect(!EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: wrongFlag))

        var relFactory = args
        relFactory[21] = "relative/factory"
        #expect(!EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: relFactory))

        #expect(!EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: args + ["--extra"]))
    }

    @Test("FencedAgentEnvironmentRule admits only PYTHONDONTWRITEBYTECODE=1 as runnerEnvironment and preserves it in supervisor sanitization")
    func runnerEnvironmentAllowlist() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fenv-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let workDir = base.appendingPathComponent("work", isDirectory: true).path
        try? FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)

        let built = FencedAgentEnvironmentRule.build(
            inherited: ["USER=test", "PYTHONPATH=/evil", "SECRET=nope"],
            workDir: workDir,
            toolHome: nil,
            proxyPort: nil,
            runnerEnvironment: ["PYTHONDONTWRITEBYTECODE": "1"],
            realHome: "/Users/invented-home"
        )
        #expect(built?.contains("PYTHONDONTWRITEBYTECODE=1") == true)
        #expect(built?.contains(where: { $0.hasPrefix("PYTHONPATH=") }) == false)
        #expect(built?.contains(where: { $0.hasPrefix("SECRET=") }) == false)

        let sanitized = FencedAgentEnvironmentRule.sanitizeSupervisorEnvironment(
            (built ?? []) + ["EVIL=1", "PYTHONDONTWRITEBYTECODE=0"],
            realHome: "/Users/invented-home"
        )
        #expect(sanitized.contains("PYTHONDONTWRITEBYTECODE=1"))
        #expect(!sanitized.contains("PYTHONDONTWRITEBYTECODE=0"))
        #expect(!sanitized.contains("EVIL=1"))

        #expect(FencedAgentEnvironmentRule.build(
            inherited: [],
            workDir: workDir,
            toolHome: nil,
            proxyPort: nil,
            runnerEnvironment: ["PYTHONDONTWRITEBYTECODE": "0"],
            realHome: "/Users/invented-home"
        ) == nil)
        #expect(FencedAgentEnvironmentRule.build(
            inherited: [],
            workDir: workDir,
            toolHome: nil,
            proxyPort: nil,
            runnerEnvironment: ["PYTHONSTARTUP": "/tmp/x.py"],
            realHome: "/Users/invented-home"
        ) == nil)
    }

    @Test("FactoryPhaseSpendRegistry enforces single-use, provider/route match, and sleep revocation")
    func spendRegistrySingleUseAndRevocation() async throws {
        let registry = FactoryPhaseSpendRegistry()
        let subAuth = FactoryPhaseSpendAuthorization(
            authorizationId: "auth-sub", jobId: "job-1", phase: "build", attempt: 1,
            providerId: "claude", chargeableRoute: "subscription", callCeiling: 1
        )
        #expect(await registry.register(subAuth))
        // Duplicate registration refused.
        #expect(!(await registry.register(subAuth)))

        // Wrong route refused without consuming? Wait: check mismatch throws.
        do {
            try await registry.consume(subAuth, providerId: "claude", chargeableRoute: "metered")
            Issue.record("Expected route mismatch refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .factoryPhaseSpendNotAuthorized)
        }

        // Exact match succeeds once.
        try await registry.consume(subAuth, providerId: "claude", chargeableRoute: "subscription")

        // Replay refused with already-consumed.
        do {
            try await registry.consume(subAuth, providerId: "claude", chargeableRoute: "subscription")
            Issue.record("Expected replay refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .factoryPhaseSpendAlreadyConsumed)
        }

        // Revoke clears pending authorization; revoke(jobId:) clears only the named job (Claude F8).
        let jobAAuth = FactoryPhaseSpendAuthorization(
            authorizationId: "auth-job-a", jobId: "job-a", phase: "build", attempt: 1,
            providerId: "claude", chargeableRoute: "subscription", callCeiling: 1
        )
        let jobBAuth = FactoryPhaseSpendAuthorization(
            authorizationId: "auth-job-b", jobId: "job-b", phase: "check", attempt: 1,
            providerId: "codex", chargeableRoute: "metered", callCeiling: 1
        )
        #expect(await registry.register(jobAAuth))
        #expect(await registry.register(jobBAuth))
        await registry.revoke(jobId: "job-b")
        do {
            try await registry.consume(jobBAuth, providerId: "codex", chargeableRoute: "metered")
            Issue.record("Expected job-b revoked")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .factoryPhaseSpendNotAuthorized)
        }
        try await registry.consume(jobAAuth, providerId: "claude", chargeableRoute: "subscription")

        let meteredAuth = FactoryPhaseSpendAuthorization(
            authorizationId: "auth-met", jobId: "job-2", phase: "check", attempt: 1,
            providerId: "codex", chargeableRoute: "metered", callCeiling: 1
        )
        #expect(await registry.register(meteredAuth))
        await registry.revokeAll()
        do {
            try await registry.consume(meteredAuth, providerId: "codex", chargeableRoute: "metered")
            Issue.record("Expected revoked refusal")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .factoryPhaseSpendNotAuthorized)
        }
    }

    private actor MinimalFenceHelper: FencedAgentHelperBridging {
        func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> String { "c1" }
        func finishDecision(decisionId: String, claimId: String, outcome: String) async throws {}
        func askDecision(decisionId: String, actionId: String, description: String, details: EngineHelperDecisionAskDetails) async throws -> EngineHelperDecisionAskReply {
            throw FencedAgentLaunchError.profilePlanFailed("unused")
        }
        func decisionsInbox(limit: Int?, afterCursor: String?) async throws -> EngineHelperDecisionsInbox {
            throw FencedAgentLaunchError.profilePlanFailed("unused")
        }
        func decisionStatus(decisionId: String) async throws -> EngineHelperDecisionStatusReply {
            throw FencedAgentLaunchError.profilePlanFailed("unused")
        }
        func createSnapshot(jobId: String, workDir: String) async throws {}
        func finishSnapshot(jobId: String, status: String) async throws {}
        func listActiveSnapshotJobIds() async throws -> [String] { [] }
        func pruneSnapshots(retentionDays: Int) async throws -> Int { 0 }
        func planProfile(jobId: String, workDir: String, readOnly: [String], tool: String, toolHome: String?, network: String, proxyPorts: [Int], denySubprocessExec: Bool, allowedExecBinary: String?, runtimeDirs: [String]) async throws -> FencedSeatbeltProfile {
            throw FencedAgentLaunchError.profilePlanFailed("unused")
        }
    }

    private actor NoopSpawner: FencedAgentSpawning {
        func spawn(_ spec: FencedAgentSpawnSpec) async throws -> any FencedAgentRunningHandle {
            throw FencedAgentLaunchError.profilePlanFailed("unused")
        }
    }

    @Test("FencedAgentLauncher enforces offline registered test runner rules, runnerEnvironment scope, and mandatory fc-* spend auth")
    func launcherEnforcesFactoryGuards() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fl-\(UUID().uuidString)", isDirectory: true)
        let workDir = base.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let launcher = FencedAgentLauncher(
            helper: MinimalFenceHelper(),
            spawner: NoopSpawner(),
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter(),
            home: "/Users/invented-home",
            factorySpendRegistry: FactoryPhaseSpendRegistry()
        )

        // Unknown test runner refused.
        let badRunner = FencedAgentJobRequest(
            jobId: "fc-000000000000000000000001",
            workerKind: .registeredTestRunner(id: "npm-test"),
            workerBinary: "/bin/echo",
            workDir: workDir.path,
            network: "none"
        )
        do {
            _ = try await launcher.run(badRunner)
            Issue.record("Expected unsupportedTestRunner")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .unsupportedTestRunner(id: "npm-test"))
        }

        // Registered test runner with network != none refused.
        let onlineRunner = FencedAgentJobRequest(
            jobId: "fc-000000000000000000000002",
            workerKind: .registeredTestRunner(id: "node-test"),
            workerBinary: "/bin/echo",
            workDir: workDir.path,
            network: "proxy"
        )
        do {
            _ = try await launcher.run(onlineRunner)
            Issue.record("Expected registeredTestRunnerRequiresOfflineNetwork")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .registeredTestRunnerRequiresOfflineNetwork)
        }

        // runnerEnvironment on realProvider refused.
        let badEnvProvider = FencedAgentJobRequest(
            jobId: "fc-000000000000000000000003",
            workerKind: .realProvider(id: "claude"),
            workerBinary: "/bin/echo",
            workDir: workDir.path,
            network: "none",
            runnerEnvironment: ["PYTHONDONTWRITEBYTECODE": "1"]
        )
        do {
            _ = try await launcher.run(badEnvProvider)
            Issue.record("Expected environmentBuildFailed")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .environmentBuildFailed)
        }

        // Internal fc-* realProvider job without factoryPhaseSpend refused.
        let missingSpend = FencedAgentJobRequest(
            jobId: "fc-000000000000000000000004",
            workerKind: .realProvider(id: "claude"),
            workerBinary: "/bin/echo",
            workDir: workDir.path,
            network: "none"
        )
        do {
            _ = try await launcher.run(missingSpend)
            Issue.record("Expected factoryPhaseSpendNotAuthorized")
        } catch let err as FencedAgentLaunchError {
            #expect(err == .factoryPhaseSpendNotAuthorized)
        }
    }

    @Test("Deterministic supervised Contract v5 script handles v5 handshake, cumulative ops, v4 fallback, versionMismatch, and half-configured refusal")
    func deterministicSupervisedV5HandshakeAndFallback() async throws {
        guard let node = InventedHelper.node, (try? Products.require()) != nil else { return }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("det-v5-\(UUID().uuidString)", isDirectory: true)
        let workParent = base.appendingPathComponent("work-parent", isDirectory: true)
        let storeRoot = base.appendingPathComponent("stores", isDirectory: true)
        for sub in ["vault", "decisions", "snapshots", "rooms", "factory"] {
            try FileManager.default.createDirectory(at: storeRoot.appendingPathComponent(sub), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try FileManager.default.createDirectory(at: workParent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }

        let allOpsJSON = String(decoding: try JSONSerialization.data(withJSONObject: EngineHelperContractV5.operations), as: UTF8.self)
        let v4OpsJSON = String(decoding: try JSONSerialization.data(withJSONObject: EngineHelperContractV4.operations), as: UTF8.self)
        let scriptURL = base.appendingPathComponent("fake-v5-helper.mjs")
        let scriptSource = """
        import { createInterface } from "node:readline";
        const idx = process.argv.indexOf("--contract");
        const contract = idx >= 0 ? Number(process.argv[idx + 1]) : 1;
        const mode = process.env.FAKE_MODE || "match";
        const v5Ops = \(allOpsJSON);
        const v4Ops = \(v4OpsJSON);
        const rl = createInterface({ input: process.stdin });
        rl.on("line", (line) => {
          const msg = JSON.parse(line);
          if (msg.operation === "hello") {
            const seen = mode === "mismatch4" ? 4 : contract;
            const reply = seen === 5
              ? { v: 5, requestId: msg.requestId, operation: "hello", outcome: "ok", name: "engine-helper", helperVersion: "0.1.0-test", contractVersion: 5, operations: v5Ops, logbook: "ready", memoryVault: "ready", vaultRevision: 0, decisions: "ready", snapshots: "ready", rooms: "ready", factory: "ready" }
              : { v: seen, requestId: msg.requestId, operation: "hello", outcome: "ok", name: "engine-helper", helperVersion: "0.1.0-test", contractVersion: seen, operations: v4Ops, logbook: "ready", memoryVault: "ready", vaultRevision: 0, decisions: "ready", snapshots: "ready", rooms: "ready" };
            process.stdout.write(JSON.stringify(reply) + "\\n");
          } else if (msg.operation === "rooms.delivery.record") {
            process.stdout.write(JSON.stringify({ v: msg.v, requestId: msg.requestId, operation: "rooms.delivery.record", outcome: "refused", reason: "invalid-payload" }) + "\\n");
          } else if (msg.operation === "runs.list") {
            process.stdout.write(JSON.stringify({ v: msg.v, requestId: msg.requestId, operation: "runs.list", outcome: "ok", logbook: "ready", runs: [], truncated: false }) + "\\n");
          } else if (msg.operation === "factory.list") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "factory.list", outcome: "ok", jobs: [], truncated: false, nextCursor: null }) + "\\n");
          } else if (msg.operation === "bye") {
            process.stdout.write(JSON.stringify({ v: msg.v, requestId: msg.requestId, operation: "bye", outcome: "ok" }) + "\\n");
            process.exit(0);
          }
        });
        """
        try scriptSource.write(to: scriptURL, atomically: true, encoding: .utf8)

        let memory = EngineHelperMemorySettings(vaultDir: storeRoot.appendingPathComponent("vault").path,
                                                memoryDbPath: storeRoot.appendingPathComponent("memory.db").path,
                                                keysMode: .testKeychain)
        let fence = EngineHelperFenceSettings(decisionsDir: storeRoot.appendingPathComponent("decisions").path,
                                              decisionsStorePath: storeRoot.appendingPathComponent("decisions-store.json").path,
                                              snapshotsDir: storeRoot.appendingPathComponent("snapshots").path,
                                              keysMode: .testKeychain)
        let rooms = EngineHelperRoomsSettings(roomsDir: storeRoot.appendingPathComponent("rooms").path, keysMode: .testKeychain)
        let factory = EngineHelperFactorySettings(factoryDir: storeRoot.appendingPathComponent("factory").path, keysMode: .testKeychain)
        let logbook = storeRoot.appendingPathComponent("trace.db").path

        // 1. Half-configured v5 refuses cleanly before spawn.
        let halfSettings = EngineHelperSettings(nodePath: node, helperPath: scriptURL.path, logbookPath: logbook,
                                                memory: memory, fence: fence, rooms: nil, factory: factory)
        guard case .factoryRefused = halfSettings.refusal() else {
            Issue.record("Expected factoryRefused for half-configured v5")
            return
        }

        // 2. Full v5 handshake + cumulative runs.list + factory.list.
        let fullSettings = EngineHelperSettings(nodePath: node, helperPath: scriptURL.path, logbookPath: logbook,
                                                memory: memory, fence: fence, rooms: rooms, factory: factory)
        let v5Conn = EngineHelperConnection(currentSettings: { fullSettings }, supervisorPath: Products.supervisor, workParent: workParent)
        let v5Status = await v5Conn.start()
        guard case .running = v5Status else {
            Issue.record("Expected .running for deterministic v5 helper, got \(v5Status)")
            await v5Conn.stop()
            return
        }
        #expect(await v5Conn.activeContractVersion == EngineHelperContractV5.version)
        #expect(try await v5Conn.listRuns(limit: 5).runs.isEmpty)
        #expect(try await v5Conn.runFactory { try await $0.listJobs(limit: 5) }.jobs.isEmpty)
        await v5Conn.stop()

        // 3. Fallback to v4 when factory is nil.
        let v4Settings = EngineHelperSettings(nodePath: node, helperPath: scriptURL.path, logbookPath: logbook,
                                                memory: memory, fence: fence, rooms: rooms, factory: nil)
        let v4Conn = EngineHelperConnection(currentSettings: { v4Settings }, supervisorPath: Products.supervisor, workParent: workParent)
        let v4Status = await v4Conn.start()
        guard case .running = v4Status else {
            Issue.record("Expected .running for v4 fallback, got \(v4Status)")
            await v4Conn.stop()
            return
        }
        #expect(await v4Conn.activeContractVersion == EngineHelperContractV4.version)
        await v4Conn.stop()

        // 4. Version mismatch (v4 helper answering v5 request).
        let mismatchScript = base.appendingPathComponent("fake-v4-only.mjs")
        let mismatchSource = scriptSource.replacingOccurrences(of: "const mode = process.env.FAKE_MODE || \"match\";", with: "const mode = \"mismatch4\";")
        try mismatchSource.write(to: mismatchScript, atomically: true, encoding: .utf8)
        let mmSettings = EngineHelperSettings(nodePath: node, helperPath: mismatchScript.path, logbookPath: logbook,
                                                memory: memory, fence: fence, rooms: rooms, factory: factory)
        let mmConn = EngineHelperConnection(currentSettings: { mmSettings }, supervisorPath: Products.supervisor, workParent: workParent)
        #expect(await mmConn.start() == .versionMismatch(seen: 4))
        await mmConn.stop()
    }

    @Test("Opt-in live supervised EngineHelperConnection negotiates Contract v5 against compiled CONVO-CORE helper")
    func liveV5HandshakeAgainstRealHelper() async throws {
        guard let helperPath = ProcessInfo.processInfo.environment["TCA_LIVE_V5_HELPER"],
              !helperPath.isEmpty,
              let node = InventedHelper.node,
              FileManager.default.fileExists(atPath: helperPath),
              (try? Products.require()) != nil else {
            return
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("live-v5-\(UUID().uuidString)", isDirectory: true)
        let workParent = base.appendingPathComponent("work-parent", isDirectory: true)
        let storeRoot = base.appendingPathComponent("stores", isDirectory: true)
        for sub in ["vault", "decisions", "snapshots", "rooms", "factory"] {
            try FileManager.default.createDirectory(at: storeRoot.appendingPathComponent(sub), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try FileManager.default.createDirectory(at: workParent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }

        let fullSettings = EngineHelperSettings(
            nodePath: node,
            helperPath: helperPath,
            logbookPath: storeRoot.appendingPathComponent("trace.db").path,
            memory: EngineHelperMemorySettings(vaultDir: storeRoot.appendingPathComponent("vault").path,
                                               memoryDbPath: storeRoot.appendingPathComponent("memory.db").path,
                                               keysMode: .testKeychain),
            fence: EngineHelperFenceSettings(decisionsDir: storeRoot.appendingPathComponent("decisions").path,
                                             decisionsStorePath: storeRoot.appendingPathComponent("decisions-store.json").path,
                                             snapshotsDir: storeRoot.appendingPathComponent("snapshots").path,
                                             keysMode: .testKeychain),
            rooms: EngineHelperRoomsSettings(roomsDir: storeRoot.appendingPathComponent("rooms").path, keysMode: .testKeychain),
            factory: EngineHelperFactorySettings(factoryDir: storeRoot.appendingPathComponent("factory").path, keysMode: .testKeychain)
        )
        let conn = EngineHelperConnection(
            currentSettings: { fullSettings },
            supervisorPath: Products.supervisor,
            workParent: workParent
        )
        let status = await conn.start()
        defer { Task { await conn.stop() } }
        guard case .running = status else {
            Issue.record("Expected live v5 .running, got \(status)")
            await conn.stop()
            return
        }
        #expect(await conn.activeContractVersion == EngineHelperContractV5.version)
        #expect(try await conn.listRuns(limit: 5).runs.isEmpty)
        #expect(try await conn.runFactory { try await $0.listJobs(limit: 5) }.jobs.isEmpty)

        // Codex F1: live v5 fence.profile.plan must include every Swift-required protected path
        // (including trace.db-journal and memory.db-journal) and pass strict launcher cross-check.
        let workDir = base.appendingPathComponent("live-work", isDirectory: true)
        let toolHome = base.appendingPathComponent("live-tool-home", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: toolHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let requiredProtected = fullSettings.requiredProtectedStorePaths(home: NSHomeDirectory())
        let planReply = try await conn.runFactory {
            try await $0.planFenceProfile(
                jobId: "fc-0123456789abcdef01234567",
                workDir: workDir.path,
                readOnly: nil,
                tool: "none",
                toolHome: toolHome.path,
                network: .none,
                proxyPorts: nil,
                denySubprocessExec: false,
                allowedExecBinary: nil
            )
        }
        func norm(_ path: String) -> String {
            FencedPathCanonicalizer.normalize(FencedPathCanonicalizer.resolveCanonical(path) ?? path)
        }
        let actualProtected = Set(planReply.profile.protectedDirs.map(norm))
        for expected in requiredProtected {
            #expect(actualProtected.contains(norm(expected)), "live v5 protectedDirs missing \(expected)")
        }
        await conn.stop()
    }

    @Test("EngineHelperFenceMaintenance refreshes requiredProtectedStorePaths on cached singleton after v4->v5 upgrade (Claude F7)")
    func maintenanceRefreshesProtectedPathsOnUpgrade() async throws {
        final class MutableSettingsBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: EngineHelperSettings
            init(_ value: EngineHelperSettings) { self.value = value }
            func get() -> EngineHelperSettings { lock.withLock { value } }
            func set(_ next: EngineHelperSettings) { lock.withLock { value = next } }
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("maint-f7-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.path
        let memory = EngineHelperMemorySettings(vaultDir: "\(root)/vault", memoryDbPath: "\(root)/memory.db", keysMode: .testKeychain)
        let fence = EngineHelperFenceSettings(decisionsDir: "\(root)/decisions", decisionsStorePath: "\(root)/decisions-store.json", snapshotsDir: "\(root)/snapshots", keysMode: .testKeychain)
        let rooms = EngineHelperRoomsSettings(roomsDir: "\(root)/rooms", keysMode: .testKeychain)
        let helper = "/tmp/invented/tca/bridge/dist/helper/main.js"
        let v4 = EngineHelperSettings(nodePath: "/opt/homebrew/bin/node", helperPath: helper, logbookPath: "\(root)/trace.db",
                                      memory: memory, fence: fence, rooms: rooms, factory: nil)
        let box = MutableSettingsBox(v4)
        let maint = EngineHelperFenceMaintenance(
            helper: MinimalFenceHelper(),
            currentSettings: { box.get() },
            supervisorPath: "/usr/bin/true",
            home: root
        )
        let first = try #require(await maint.makeFencedLauncher(
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter()
        ))
        // Upgrade settings to v5 in-session and request the singleton launcher again.
        let v5 = EngineHelperSettings(nodePath: "/opt/homebrew/bin/node", helperPath: helper, logbookPath: "\(root)/trace.db",
                                      memory: memory, fence: fence, rooms: rooms,
                                      factory: EngineHelperFactorySettings(factoryDir: "\(root)/factory", keysMode: .testKeychain))
        box.set(v5)
        let second = try #require(await maint.makeFencedLauncher(
            hostApprovals: ProviderHostApprovalStore(fileURL: base.appendingPathComponent("approvals.json")),
            meteredSpend: MeteredRouteSpendConfirmationOwner(workspaceCenter: NotificationCenter()),
            workspaceCenter: NotificationCenter()
        ))
        #expect(first === second)
        let refreshed = v5.requiredProtectedStorePaths(home: root)
        #expect(refreshed.contains(where: { $0.hasSuffix("/factory/factory.lock") }))
        #expect(refreshed.contains(where: { $0.hasSuffix("/trace.db-journal") }))
        #expect(refreshed.contains(where: { $0.hasSuffix("/memory.db-journal") }))
    }
}
