import DeskHost
@testable import DeskWindowKit
@testable import EngineHelperAppWiring
import EngineHelperClient
@testable import EngineHelperDeskControls
import Foundation
import Testing
import TrueConvoIdentity

@Suite("EngineJoin Factory wiring, WebView rooms path stripping, and fc-* snapshot filtering")
struct EngineJoinFactoryTests {
    @Test("Real shipping app gets nil from EngineJoin.make even when EngineHelperFactoryDir is set")
    @MainActor
    func realAppNeverEnablesFactoryWiring() throws {
        let suite = "com.trueconvo.test.enginejoin-factory-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/tmp/invented-factory", forKey: EngineJoin.SettingsKey.factoryDir)

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ejf-real-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let paths = DeskPaths(applicationSupport: base)
        let joined = EngineJoin.make(
            for: .release,
            paths: paths,
            executable: URL(fileURLWithPath: "/usr/bin/true"),
            defaults: defaults,
            localRoomBridge: nil,
            log: { _, _ in }
        )
        #expect(joined == nil)
    }

    @Test("EngineJoin.settings parses EngineHelperFactoryDir and protects v5 store, lock, reservations, coordination dir, and SQLite journals")
    func parsesFactoryDirAndProtectsV5Stores() throws {
        let suite = "com.trueconvo.test.enginejoin-factory-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ejf-set-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.path
        defaults.set("/opt/homebrew/bin/node", forKey: EngineJoin.SettingsKey.node)
        defaults.set("/Users/invented/engine/main.js", forKey: EngineJoin.SettingsKey.helper)
        defaults.set("\(root)/trace.db", forKey: EngineJoin.SettingsKey.logbook)
        defaults.set("\(root)/vault", forKey: EngineJoin.SettingsKey.vault)
        defaults.set("\(root)/memory.db", forKey: EngineJoin.SettingsKey.memoryDb)
        defaults.set("\(root)/decisions", forKey: EngineJoin.SettingsKey.decisionsDir)
        defaults.set("\(root)/decisions-store.json", forKey: EngineJoin.SettingsKey.decisionsStore)
        defaults.set("\(root)/snapshots", forKey: EngineJoin.SettingsKey.snapshotsDir)
        defaults.set("\(root)/rooms", forKey: EngineJoin.SettingsKey.roomsDir)
        defaults.set("\(root)/factory", forKey: EngineJoin.SettingsKey.factoryDir)

        let parsed = EngineJoin.settings(from: defaults)
        #expect(parsed.factory?.factoryDir == "\(root)/factory")
        #expect(parsed.factory?.keysMode == .testKeychain)
        let protected = EngineJoin.requiredProtectedStorePaths(for: parsed)
        let canonicalRoot = realpath(root, nil).map { ptr -> String in
            defer { free(ptr) }
            return String(cString: ptr)
        } ?? root
        #expect(protected.contains("\(canonicalRoot)/factory") || protected.contains("\(root)/factory"))
        #expect(protected.contains("\(canonicalRoot)/factory/factory.lock"))
        #expect(protected.contains("\(canonicalRoot)/factory/_reservations.sealed"))
        #expect(protected.contains("\(canonicalRoot)/trace.db-journal"))
        #expect(protected.contains("\(canonicalRoot)/memory.db-journal"))
        #expect(protected.contains(where: { $0.contains("convo-core-factory-coord") }))
        #expect(EngineJoin.logName(.factorySettingsRefused("bad")) == "factory-settings-refused")
        #expect(DeskEngineStatusWording.offersRetry(.factorySettingsRefused("bad")))
    }

    @Test("EngineJoinRoomsWebViewLane.encodeRoomGet strips raw host paths and emits metadata-only buildProposals")
    func webViewRoomGetStripsRawHostPaths() throws {
        let json = """
        {
          "roomId": "build-room",
          "roomRevision": 3,
          "title": "Build Room",
          "agentsMayAddress": false,
          "turnBudget": 6,
          "turnsUsed": 1,
          "lead": "claude",
          "folder": "/Users/owner/secret-project",
          "domains": ["mac"],
          "parent": null,
          "readFirst": ["README.md", "/Users/owner/secret-project/notes.md"],
          "origin": null,
          "intent": null,
          "members": [
            { "name": "claude", "kind": "lane", "lane": "claude", "model": "sonnet", "folder": "/Users/owner/secret-member" }
          ],
          "halted": null,
          "pendingDeliveries": [],
          "unknownDeliveries": [],
          "pendingSubthreads": [],
          "events": [
            {
              "seq": 1,
              "id": "e1",
              "at": "2026-12-19T00:00:00.000Z",
              "type": "attached",
              "folder": "/Users/owner/event-folder",
              "files": ["secrets/a.md"],
              "member": { "name": "claude", "kind": "lane", "lane": "claude", "folder": "/Users/owner/event-member-folder" }
            }
          ],
          "buildProposals": [
            {
              "proposalId": "prop-1",
              "roomId": "build-room",
              "roomRevision": 3,
              "ownerMessageSeq": 1,
              "leadSeat": "claude",
              "deliveryAttempt": 1,
              "status": "ready",
              "drafter": "claude",
              "hasTask": true,
              "proofCount": 2,
              "lead": { "seatName": "claude", "lane": "claude", "model": "sonnet" },
              "notice": "internal notice",
              "task": "secret task body",
              "proof": ["proof 1", "proof 2"]
            }
          ],
          "truncated": false,
          "nextAfterSeq": null
        }
        """
        let v5 = try JSONDecoder().decode(EngineHelperRoomGetReplyV5.self, from: Data(json.utf8))
        let encoded = EngineJoinRoomsWebViewLane.encodeRoomGet(v5.asV4Reply, buildProposals: v5.buildProposals)
        let encodedText = String(decoding: JSONValue.object(encoded).canonicalData(), as: UTF8.self)

        #expect(encoded["folder"] == nil)
        #expect(encoded["readFirst"] == nil)
        #expect(encoded["hasFolder"] == .bool(true))
        #expect(!encodedText.contains("/Users/owner/secret-project"))
        #expect(!encodedText.contains("/Users/owner/secret-member"))
        #expect(!encodedText.contains("/Users/owner/event-folder"))
        #expect(!encodedText.contains("/Users/owner/event-member-folder"))
        #expect(!encodedText.contains("secrets/a.md"))
        #expect(!encodedText.contains("secret task body"))
        #expect(!encodedText.contains("internal notice"))
        #expect(!encodedText.contains("proof 1"))

        guard case .array(let props)? = encoded["buildProposals"],
              case .object(let prop0)? = props.first else {
            Issue.record("Expected metadata-only buildProposals")
            return
        }
        #expect(prop0["proposalId"] == .string("prop-1"))
        #expect(prop0["hasTask"] == .bool(true))
        #expect(prop0["proofCount"] == .number(2))
        #expect(prop0["task"] == nil)
        #expect(prop0["proof"] == nil)
        #expect(prop0["lead"] == nil)
        #expect(prop0["notice"] == nil)
    }

    @Test("DeskSession.lock transitions synchronously before slow factoryLane teardown completes")
    @MainActor
    func deskSessionLocksBeforeWaitingForFactoryLane() async throws {
        actor SlowFactoryLane: DeskFactoryWebViewLane {
            var stateObservedOnClose: DeskSession.State?
            private var entered = false
            private var enteredCont: CheckedContinuation<Void, Never>?
            private var releaseCont: CheckedContinuation<Void, Never>?
            private let readState: @MainActor () -> DeskSession.State

            init(readState: @escaping @MainActor () -> DeskSession.State) {
                self.readState = readState
            }

            func handle(_ request: DeskFactoryWebViewRequest) async -> HostResponse { .ok(request.echo, [:]) }

            func waitUntilEntered() async {
                if entered { return }
                await withCheckedContinuation { enteredCont = $0 }
            }

            func releaseClose() {
                releaseCont?.resume()
                releaseCont = nil
            }

            func handleWindowClosed() async {
                if entered { return }
                stateObservedOnClose = await readState()
                entered = true
                enteredCont?.resume()
                enteredCont = nil
                await withCheckedContinuation { releaseCont = $0 }
            }
        }

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("desk-lock-fac-\(UUID().uuidString)", isDirectory: true)
        let fakeBundleDir = base.appendingPathComponent("desk-bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBundleDir, withIntermediateDirectories: true)
        try "<!doctype html><html><body>desk</body></html>".write(
            to: fakeBundleDir.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: base) }
        let paths = DeskPaths(applicationSupport: base)
        var sessionRef: DeskSession?
        let slowLane = SlowFactoryLane { sessionRef?.state ?? .closed }
        let session = DeskSession(
            paths: paths,
            bundle: DeskBundleLocation(directory: fakeBundleDir, manifestURL: nil, source: .developmentFolder),
            info: HostInfo(appVersion: "1.0.0-test", hostBuild: "test"),
            factoryLane: slowLane
        )
        sessionRef = session
        await session.unlock(verifier: StubUnlockVerifier(.verified))
        #expect(session.state == .open)

        let lockTask = Task { @MainActor in await session.lock(reason: .lockButton) }
        await slowLane.waitUntilEntered()
        #expect(session.state == .locked)
        #expect(await slowLane.stateObservedOnClose == .locked)
        await slowLane.releaseClose()
        await lockTask.value
        await session.close()
    }

    @Test("EngineHelperContractV5.isInternalFactorySnapshotId identifies fc-* staging snapshots and EngineHelperDeskControls.listSnapshots hides them")
    @MainActor
    func internalFactorySnapshotFiltering() async throws {
        #expect(EngineHelperContractV5.isInternalFactorySnapshotId("fc-0123456789abcdef01234567"))
        #expect(EngineHelperContractV5.isInternalFactorySnapshotId("FC-ABCDEF"))
        #expect(!EngineHelperContractV5.isInternalFactorySnapshotId("job-room-123"))
        #expect(!EngineHelperContractV5.isInternalFactorySnapshotId("owner-undo-1"))

        let node = try #require(Node.path, "node executable is required for supervised EngineJoin tests")
        let supervisorURL = Built.directory.appendingPathComponent("ParticipantSupervisor")
        try #require(FileManager.default.isExecutableFile(atPath: supervisorURL.path), "ParticipantSupervisor binary missing at \(supervisorURL.path)")
        let supervisor = supervisorURL.path

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("snap-filter-\(UUID().uuidString)", isDirectory: true)
        let workParent = base.appendingPathComponent("work-parent", isDirectory: true)
        let stores = base.appendingPathComponent("stores", isDirectory: true)
        for sub in ["vault", "decisions", "snapshots", "rooms", "factory"] {
            try FileManager.default.createDirectory(at: stores.appendingPathComponent(sub), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try FileManager.default.createDirectory(at: workParent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }

        let allOpsJSON = String(decoding: try JSONSerialization.data(withJSONObject: EngineHelperContractV5.operations), as: UTF8.self)
        let scriptURL = base.appendingPathComponent("snap-helper.mjs")
        let script = """
        import { createInterface } from "node:readline";
        const v5Ops = \(allOpsJSON);
        const rl = createInterface({ input: process.stdin });
        rl.on("line", (line) => {
          const msg = JSON.parse(line);
          if (msg.operation === "hello") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "hello", outcome: "ok", name: "engine-helper", helperVersion: "0.1.0-test", contractVersion: 5, operations: v5Ops, logbook: "ready", memoryVault: "ready", vaultRevision: 0, decisions: "ready", snapshots: "ready", rooms: "ready", factory: "ready" }) + "\\n");
          } else if (msg.operation === "rooms.delivery.record") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "rooms.delivery.record", outcome: "refused", reason: "invalid-payload" }) + "\\n");
          } else if (msg.operation === "fence.snapshots.list") {
            const snaps = [
              { jobId: "fc-0123456789abcdef01234567", workDir: "/tmp/stage", createdAt: "2026-12-19T00:00:00.000Z", expiresAt: "2027-01-18T00:00:00.000Z", status: "completed", cloneMethod: "clonefile", backupExcluded: true, fileCount: 1, gitMarker: null, completedAt: "2026-12-19T00:01:00.000Z", undoneAt: null },
              { jobId: "owner-undo-1", workDir: "/tmp/proj", createdAt: "2026-12-19T00:00:00.000Z", expiresAt: "2027-01-18T00:00:00.000Z", status: "completed", cloneMethod: "clonefile", backupExcluded: true, fileCount: 2, gitMarker: null, completedAt: "2026-12-19T00:01:00.000Z", undoneAt: null }
            ];
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "fence.snapshots.list", outcome: "ok", status: "ready", emptyMessage: null, snapshots: snaps, truncated: false, nextCursor: null }) + "\\n");
          } else if (msg.operation === "bye") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "bye", outcome: "ok" }) + "\\n");
            process.exit(0);
          }
        });
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let settings = EngineHelperSettings(
            nodePath: node,
            helperPath: scriptURL.path,
            logbookPath: stores.appendingPathComponent("trace.db").path,
            memory: EngineHelperMemorySettings(vaultDir: stores.appendingPathComponent("vault").path,
                                               memoryDbPath: stores.appendingPathComponent("memory.db").path,
                                               keysMode: .testKeychain),
            fence: EngineHelperFenceSettings(decisionsDir: stores.appendingPathComponent("decisions").path,
                                             decisionsStorePath: stores.appendingPathComponent("decisions-store.json").path,
                                             snapshotsDir: stores.appendingPathComponent("snapshots").path,
                                             keysMode: .testKeychain),
            rooms: EngineHelperRoomsSettings(roomsDir: stores.appendingPathComponent("rooms").path, keysMode: .testKeychain),
            factory: EngineHelperFactorySettings(factoryDir: stores.appendingPathComponent("factory").path, keysMode: .testKeychain)
        )
        let connection = EngineHelperConnection(currentSettings: { settings }, supervisorPath: supervisor, workParent: workParent)
        let controls = EngineHelperDeskControls(connection: connection)
        await controls.start()
        defer { Task { await controls.shutDown() } }
        let page = try await controls.listSnapshots(afterCursor: nil).get()
        #expect(page.snapshots.map(\.jobId) == ["owner-undo-1"])
        await controls.shutDown()
    }

    @Test("Desk WebView factory.stop on an already-ended unknown job returns invalid-transition, never disconnected (Codex R5-F2; Claude F1)")
    @MainActor
    func webViewStopOnEndedJobReturnsInvalidTransition() async throws {
        let node = try #require(Node.path, "node executable is required for supervised EngineJoin tests")
        let supervisorURL = Built.directory.appendingPathComponent("ParticipantSupervisor")
        try #require(FileManager.default.isExecutableFile(atPath: supervisorURL.path), "ParticipantSupervisor binary missing at \(supervisorURL.path)")
        let supervisor = supervisorURL.path

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("wv-stop-ended-\(UUID().uuidString)", isDirectory: true)
        let workParent = base.appendingPathComponent("work-parent", isDirectory: true)
        let stores = base.appendingPathComponent("stores", isDirectory: true)
        for sub in ["vault", "decisions", "snapshots", "rooms", "factory"] {
            try FileManager.default.createDirectory(at: stores.appendingPathComponent(sub), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try FileManager.default.createDirectory(at: workParent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }

        let allOpsJSON = String(decoding: try JSONSerialization.data(withJSONObject: EngineHelperContractV5.operations), as: UTF8.self)
        let scriptURL = base.appendingPathComponent("stop-ended-helper.mjs")
        let script = """
        import { createInterface } from "node:readline";
        const v5Ops = \(allOpsJSON);
        const rl = createInterface({ input: process.stdin });
        rl.on("line", (line) => {
          const msg = JSON.parse(line);
          if (msg.operation === "hello") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "hello", outcome: "ok", name: "engine-helper", helperVersion: "0.1.0-test", contractVersion: 5, operations: v5Ops, logbook: "ready", memoryVault: "ready", vaultRevision: 0, decisions: "ready", snapshots: "ready", rooms: "ready", factory: "ready" }) + "\\n");
          } else if (msg.operation === "rooms.delivery.record") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "rooms.delivery.record", outcome: "refused", reason: "invalid-payload" }) + "\\n");
          } else if (msg.operation === "factory.phase.record") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "factory.phase.record", outcome: "ok", jobId: msg.payload.jobId, status: "unknown", jobRevision: 3, failure: null, recorded: true, runsUpdated: true, reservationReleased: true, cleanupPending: false, coordinationPending: false, ledgerPending: false, approval: null }) + "\\n");
          } else if (msg.operation === "factory.stop") {
            if (msg.payload?.expectedRevision !== 3) {
              process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "factory.stop", outcome: "refused", reason: "revision-conflict", job: { jobId: msg.payload.jobId, status: "unknown", jobRevision: 3 } }) + "\\n");
            } else {
              process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "factory.stop", outcome: "refused", reason: "invalid-transition" }) + "\\n");
            }
          } else if (msg.operation === "bye") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "bye", outcome: "ok" }) + "\\n");
            process.exit(0);
          } else {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: msg.operation, outcome: "refused", reason: "invalid-payload" }) + "\\n");
          }
        });
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let settings = EngineHelperSettings(
            nodePath: node,
            helperPath: scriptURL.path,
            logbookPath: stores.appendingPathComponent("trace.db").path,
            memory: EngineHelperMemorySettings(vaultDir: stores.appendingPathComponent("vault").path,
                                               memoryDbPath: stores.appendingPathComponent("memory.db").path,
                                               keysMode: .testKeychain),
            fence: EngineHelperFenceSettings(decisionsDir: stores.appendingPathComponent("decisions").path,
                                             decisionsStorePath: stores.appendingPathComponent("decisions-store.json").path,
                                             snapshotsDir: stores.appendingPathComponent("snapshots").path,
                                             keysMode: .testKeychain),
            rooms: EngineHelperRoomsSettings(roomsDir: stores.appendingPathComponent("rooms").path, keysMode: .testKeychain),
            factory: EngineHelperFactorySettings(factoryDir: stores.appendingPathComponent("factory").path, keysMode: .testKeychain)
        )
        let connection = EngineHelperConnection(currentSettings: { settings }, supervisorPath: supervisor, workParent: workParent)
        let join = EngineJoin(connection: connection, currentSettings: { settings }, supervisorPath: supervisor, workParent: workParent, log: { _, _ in })
        await join.controls.start()
        defer { Task { await join.controls.shutDown() } }
        #expect(await connection.status == .running(version: "0.1.0-test"))

        _ = try await join.factoryCoordinator.recordPhase(
            jobId: "job-ended", expectedRevision: 2, phase: "build", attempt: 1, status: .unknown
        )
        let request = DeskFactoryWebViewRequest(
            requestId: UUID(),
            connectionId: "conn-1",
            generation: 1,
            operation: .stop,
            payload: ["jobId": .string("job-ended"), "expectedRevision": .number(1)]
        )
        let response = await join.factoryWebViewLane.handle(request)
        #expect(response.outcome == .refused)
        #expect(response.fields["reason"] == .string("invalid-transition"))
        #expect(response.fields["status"] == .string("unknown"))
        #expect(response.fields["jobRevision"] == .number(3))
        if case .string(let detail) = response.fields["detail"] {
            #expect(!detail.isEmpty)
        } else {
            Issue.record("Expected non-empty detail string")
        }
        #expect(await connection.status == .running(version: "0.1.0-test"))
        await join.controls.shutDown()
    }

    @Test("Startup reconcile records recovered terminal state, honors post-discard live status, ignores draft recovery, and forwards refusal job position (Codex R6-F1, R6-F2, R7-F1, R8-F1; Claude R7-P3-1)")
    @MainActor
    func webViewStopAfterStartupReconcileReturnsUnknownState() async throws {
        let node = try #require(Node.path, "node executable is required for supervised EngineJoin tests")
        let supervisorURL = Built.directory.appendingPathComponent("ParticipantSupervisor")
        try #require(FileManager.default.isExecutableFile(atPath: supervisorURL.path), "ParticipantSupervisor binary missing at \(supervisorURL.path)")
        let supervisor = supervisorURL.path

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("wv-stop-rec-\(UUID().uuidString)", isDirectory: true)
        let workParent = base.appendingPathComponent("work-parent", isDirectory: true)
        let stores = base.appendingPathComponent("stores", isDirectory: true)
        for sub in ["vault", "decisions", "snapshots", "rooms", "factory"] {
            try FileManager.default.createDirectory(at: stores.appendingPathComponent(sub), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try FileManager.default.createDirectory(at: workParent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }

        let allOpsJSON = String(decoding: try JSONSerialization.data(withJSONObject: EngineHelperContractV5.operations), as: UTF8.self)
        let scriptURL = base.appendingPathComponent("reconcile-stop-helper.mjs")
        let script = """
        import { createInterface } from "node:readline";
        const v5Ops = \(allOpsJSON);
        const jobs = {
          "job-rec": { status: "unknown", jobRevision: 3 },
          "job-draft": { status: "draft", jobRevision: 2 },
          "job-unseen": { status: "unknown", jobRevision: 5 },
          "job-ctrl": { status: "discarded", jobRevision: 4 },
        };
        const rl = createInterface({ input: process.stdin });
        rl.on("line", (line) => {
          const msg = JSON.parse(line);
          if (msg.operation === "hello") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "hello", outcome: "ok", name: "engine-helper", helperVersion: "0.1.0-test", contractVersion: 5, operations: v5Ops, logbook: "ready", memoryVault: "ready", vaultRevision: 0, decisions: "ready", snapshots: "ready", rooms: "ready", factory: "ready" }) + "\\n");
          } else if (msg.operation === "rooms.delivery.record") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "rooms.delivery.record", outcome: "refused", reason: "invalid-payload" }) + "\\n");
          } else if (msg.operation === "factory.reconcile") {
            process.stdout.write(JSON.stringify({
              v: 5,
              requestId: msg.requestId,
              operation: "factory.reconcile",
              outcome: "ok",
              factory: "ready",
              reconciled: [
                { jobId: "job-rec", from: "running", to: "unknown", jobRevision: 3, failure: "interrupted" },
                { jobId: "job-draft", from: "draft", to: "draft", jobRevision: 2, failure: null }
              ],
              activeJobs: [],
              problems: [],
              ledgerPending: [],
              isLedgerReadable: true,
              truncated: false
            }) + "\\n");
          } else if (msg.operation === "factory.get") {
            const jobId = msg.payload?.jobId;
            const job = jobs[jobId];
            if (!job) {
              process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "factory.get", outcome: "refused", reason: "not-found" }) + "\\n");
            } else {
              process.stdout.write(JSON.stringify({
                v: 5,
                requestId: msg.requestId,
                operation: "factory.get",
                outcome: "ok",
                surface: "webview",
                job: {
                  jobId,
                  title: "Build " + jobId,
                  roomId: "room-1",
                  kind: "build-review",
                  status: job.status,
                  jobRevision: job.jobRevision,
                  phase: null,
                  round: 1,
                  steps: { total: 1, passed: 0, failed: 0 },
                  changedFileCount: 0,
                  testsRun: null,
                  testsPassed: null,
                  failure: null,
                  canOpenBuild: false,
                  createdAt: "2026-12-20T00:00:00.000Z",
                  updatedAt: "2026-12-20T00:00:00.000Z"
                }
              }) + "\\n");
            }
          } else if (msg.operation === "factory.discard") {
            const jobId = msg.payload?.jobId;
            const job = jobs[jobId];
            if (!job || job.jobRevision !== msg.payload?.expectedRevision) {
              process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "factory.discard", outcome: "refused", reason: "revision-conflict", job: job ? { jobId, status: job.status, jobRevision: job.jobRevision } : undefined }) + "\\n");
            } else {
              job.status = "discarded";
              job.jobRevision += 1;
              process.stdout.write(JSON.stringify({
                v: 5,
                requestId: msg.requestId,
                operation: "factory.discard",
                outcome: "ok",
                jobId,
                status: job.status,
                jobRevision: job.jobRevision,
                failure: null,
                recorded: true,
                runsUpdated: true,
                reservationReleased: true,
                cleanupPending: false,
                coordinationPending: false,
                ledgerPending: false
              }) + "\\n");
            }
          } else if (msg.operation === "factory.stop") {
            const jobId = msg.payload?.jobId;
            const job = jobs[jobId];
            if (jobId === "job-unseen") {
              process.stdout.write(JSON.stringify({
                v: 5,
                requestId: msg.requestId,
                operation: "factory.stop",
                outcome: "refused",
                reason: "invalid-transition",
                job: { jobId: "job-unseen", status: job.status, jobRevision: job.jobRevision }
              }) + "\\n");
            } else if (job && msg.payload?.expectedRevision !== job.jobRevision) {
              process.stdout.write(JSON.stringify({
                v: 5,
                requestId: msg.requestId,
                operation: "factory.stop",
                outcome: "refused",
                reason: "revision-conflict",
                job: { jobId, status: job.status, jobRevision: job.jobRevision }
              }) + "\\n");
            } else if (jobId === "job-draft") {
              process.stdout.write(JSON.stringify({
                v: 5,
                requestId: msg.requestId,
                operation: "factory.stop",
                outcome: "refused",
                reason: "invalid-transition",
                message: "This build has not started yet."
              }) + "\\n");
            } else {
              process.stdout.write(JSON.stringify({
                v: 5,
                requestId: msg.requestId,
                operation: "factory.stop",
                outcome: "refused",
                reason: "invalid-transition"
              }) + "\\n");
            }
          } else if (msg.operation === "bye") {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: "bye", outcome: "ok" }) + "\\n");
            process.exit(0);
          } else {
            process.stdout.write(JSON.stringify({ v: 5, requestId: msg.requestId, operation: msg.operation, outcome: "refused", reason: "invalid-payload" }) + "\\n");
          }
        });
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let settings = EngineHelperSettings(
            nodePath: node,
            helperPath: scriptURL.path,
            logbookPath: stores.appendingPathComponent("trace.db").path,
            memory: EngineHelperMemorySettings(vaultDir: stores.appendingPathComponent("vault").path,
                                               memoryDbPath: stores.appendingPathComponent("memory.db").path,
                                               keysMode: .testKeychain),
            fence: EngineHelperFenceSettings(decisionsDir: stores.appendingPathComponent("decisions").path,
                                             decisionsStorePath: stores.appendingPathComponent("decisions-store.json").path,
                                             snapshotsDir: stores.appendingPathComponent("snapshots").path,
                                             keysMode: .testKeychain),
            rooms: EngineHelperRoomsSettings(roomsDir: stores.appendingPathComponent("rooms").path, keysMode: .testKeychain),
            factory: EngineHelperFactorySettings(factoryDir: stores.appendingPathComponent("factory").path, keysMode: .testKeychain)
        )
        let connection = EngineHelperConnection(currentSettings: { settings }, supervisorPath: supervisor, workParent: workParent)
        let join = EngineJoin(connection: connection, currentSettings: { settings }, supervisorPath: supervisor, workParent: workParent, log: { _, _ in })
        await join.controls.start()
        defer { Task { await join.controls.shutDown() } }
        #expect(await connection.status == .running(version: "0.1.0-test"))

        let reconciled = try await join.factoryCoordinator.reconcileOnHelperStart()
        #expect(reconciled.reconciled.count == 2)

        // Recovered job stopped at current revision (3) and stale revision (1).
        for rev in [3.0, 1.0] {
            let req = DeskFactoryWebViewRequest(
                requestId: UUID(),
                connectionId: "conn-1",
                generation: 1,
                operation: .stop,
                payload: ["jobId": .string("job-rec"), "expectedRevision": .number(rev)]
            )
            let resp = await join.factoryWebViewLane.handle(req)
            #expect(resp.outcome == .refused)
            #expect(resp.fields["reason"] == .string("invalid-transition"))
            #expect(resp.fields["status"] == .string("unknown"))
            #expect(resp.fields["jobRevision"] == .number(3))
            if case .string(let detail) = resp.fields["detail"] {
                #expect(!detail.isEmpty)
            } else {
                Issue.record("Expected non-empty detail string for rev \(rev)")
            }
        }

        // Unseen job refused directly by helper with `job` position metadata.
        let unseenReq = DeskFactoryWebViewRequest(
            requestId: UUID(),
            connectionId: "conn-1",
            generation: 1,
            operation: .stop,
            payload: ["jobId": .string("job-unseen"), "expectedRevision": .number(2)]
        )
        let unseenResp = await join.factoryWebViewLane.handle(unseenReq)
        #expect(unseenResp.outcome == .refused)
        #expect(unseenResp.fields["reason"] == .string("invalid-transition"))
        #expect(unseenResp.fields["status"] == .string("unknown"))
        #expect(unseenResp.fields["jobRevision"] == .number(5))
        if case .string(let detail) = unseenResp.fields["detail"] {
            #expect(!detail.isEmpty)
        } else {
            Issue.record("Expected non-empty detail string for job-unseen")
        }

        // Claude R7-P3-1: recovered draft is NOT cached as ended; helper's own message is preserved.
        let draftReq = DeskFactoryWebViewRequest(
            requestId: UUID(),
            connectionId: "conn-1",
            generation: 1,
            operation: .stop,
            payload: ["jobId": .string("job-draft"), "expectedRevision": .number(2)]
        )
        let draftResp = await join.factoryWebViewLane.handle(draftReq)
        #expect(draftResp.outcome == .refused)
        #expect(draftResp.fields["reason"] == .string("invalid-transition"))
        #expect(draftResp.fields["detail"] == .string("This build has not started yet."))
        #expect(draftResp.fields["status"] == nil)

        // Codex R7-F1 / R8-F1: native discard advances job-rec to discarded rev 4; current-revision FIRST, repeat current, and stale Stop MUST report discarded rev 4.
        let discarded = try await connection.runFactory { try await $0.discardJob(jobId: "job-rec", expectedRevision: 3) }
        #expect(discarded.status == .discarded)
        #expect(discarded.jobRevision == 4)
        for rev in [4.0, 4.0, 1.0, 3.0] {
            let afterDiscardReq = DeskFactoryWebViewRequest(
                requestId: UUID(),
                connectionId: "conn-1",
                generation: 1,
                operation: .stop,
                payload: ["jobId": .string("job-rec"), "expectedRevision": .number(rev)]
            )
            let afterDiscardResp = await join.factoryWebViewLane.handle(afterDiscardReq)
            #expect(afterDiscardResp.outcome == .refused)
            #expect(afterDiscardResp.fields["reason"] == .string("invalid-transition"))
            #expect(afterDiscardResp.fields["status"] == .string("discarded"))
            #expect(afterDiscardResp.fields["jobRevision"] == .number(4))
            if case .string(let detail) = afterDiscardResp.fields["detail"] {
                #expect(detail.lowercased().contains("discarded"))
            } else {
                Issue.record("Expected discarded detail string for rev \(rev)")
            }
        }

        // Codex R8-F1: unreconciled control job already discarded at rev 4 receiving current-revision Stop FIRST MUST report discarded rev 4.
        let ctrlReq = DeskFactoryWebViewRequest(
            requestId: UUID(),
            connectionId: "conn-1",
            generation: 1,
            operation: .stop,
            payload: ["jobId": .string("job-ctrl"), "expectedRevision": .number(4)]
        )
        let ctrlResp = await join.factoryWebViewLane.handle(ctrlReq)
        #expect(ctrlResp.outcome == .refused)
        #expect(ctrlResp.fields["reason"] == .string("invalid-transition"))
        #expect(ctrlResp.fields["status"] == .string("discarded"))
        #expect(ctrlResp.fields["jobRevision"] == .number(4))
        if case .string(let detail) = ctrlResp.fields["detail"] {
            #expect(detail.lowercased().contains("discarded"))
        } else {
            Issue.record("Expected discarded detail string for job-ctrl")
        }

        #expect(await connection.status == .running(version: "0.1.0-test"))
        await join.controls.shutDown()
    }
}
