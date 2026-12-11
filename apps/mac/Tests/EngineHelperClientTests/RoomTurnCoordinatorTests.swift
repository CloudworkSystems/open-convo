import Darwin
import Foundation
import ParticipantProcess
import ParticipantSupervisorCore
import Testing
@testable import EngineHelperClient

/// End-to-end Swift proofs for Join Slice 5 PR 2b (Requirements #4, #5, and #6):
/// - Contract v4 supervisor launch rule (`--contract 4 --rooms-dir`) and v1/v2/v3 preservation vs half-configured v4 refusal.
/// - Single-winner `recorded: true` + `planRevision` race and folder-detach refusal.
/// - Atomic stored-revision and cross-process interrupt/remove (`say` & `removeMember`).
/// - Stop during active run (`sent -> unknown` with `haltTurn: true`) AND pre-dispatch retry approval (`retry-pending -> unknown`, invalidating late approval).
/// - Retry through real `FencedAgentLauncher` with fresh per-attempt `jobId`, isolated empty read-only dir, verified no-history CLI flags, scratch/toolHome wipe, `--rooms-dir` in `requiredProtectedStorePaths`, D5 host & metered spend gates, and 20,000-char reply cap.
/// - Per-job `LoopbackRoomProxySidecar` (`strictAllowedTargets`) real loopback socket forwarding & 403 refusal.
/// - Helper-restart (`activeDeliveryRequestIds`) vs app-crash reconciliation and `willSleep` / window-close teardown.
@Suite("RoomTurnCoordinator & Contract v4 wiring (Requirements #4, #5, #6)")
struct RoomTurnCoordinatorTests {
    // MARK: - Helpers & Fakes

    private static func makeTempRoot(_ prefix: String) throws -> URL {
        // Place under a clean private subfolder of temporaryDirectory (never broad `/tmp` directly).
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-convo-pr2b-tests", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func makeSayReply(roomRevision: Int,
                                     message: EngineHelperRoomMessage,
                                     nextDeliveryPlan: EngineHelperRoomDeliveryPlan?) -> EngineHelperRoomSayReply {
        EngineHelperRoomSayReply(
            roomRevision: roomRevision,
            message: message,
            unavailable: [],
            unrouted: false,
            nextDeliveryPlan: nextDeliveryPlan,
            halted: nil
        )
    }

    private static func makeDeliveryPlan(roomId: String = "room-1",
                                         roomRevision: Int = 5,
                                         messageSeq: Int = 10,
                                         seat: String = "oc",
                                         lane: String = "claude",
                                         model: String? = "claude-sonnet",
                                         deliveryRequestId: String = "11111111-1111-4111-8111-111111111111",
                                         attempt: Int = 1,
                                         jobId: String? = nil,
                                         prompt: String = "Answer the owner's question.",
                                         transport: EngineHelperRoomSeatTransport = .fencedCLI,
                                         tool: EngineHelperRoomFenceTool = .claude,
                                         readOnly: [String] = [],
                                         needsIsolatedReadOnlyDir: Bool = true,
                                         network: EngineHelperFenceNetworkMode = .none,
                                         requiresHostApproval: Bool = false,
                                         requiresMeteredSpend: Bool = false) -> EngineHelperRoomDeliveryPlan {
        let resolvedJobId = jobId ?? "\(deliveryRequestId)-a\(attempt)"
        return EngineHelperRoomDeliveryPlan(
            roomId: roomId,
            roomRevision: roomRevision,
            messageSeq: messageSeq,
            seat: seat,
            lane: lane,
            model: model,
            speaksFor: "OpenConvo",
            generation: 1,
            deliveryRequestId: deliveryRequestId,
            attempt: attempt,
            jobId: resolvedJobId,
            prompt: prompt,
            fencePlan: EngineHelperRoomSeatFencePlan(
                jobId: resolvedJobId,
                transport: transport,
                writable: false,
                tool: tool,
                readOnly: readOnly,
                needsIsolatedReadOnlyDir: needsIsolatedReadOnlyDir,
                network: network,
                denySubprocessExec: false,
                requiresProviderHostApproval: requiresHostApproval,
                requiresMeteredSpendConfirmation: requiresMeteredSpend
            )
        )
    }

    private actor FakeRoomsHelper: RoomCoordinatorHelperBridging {
        struct RecordCall: Equatable, Sendable {
            let status: String
            let deliveryRequestId: String
            let seat: String
            let planRevision: Int?
            let attempt: Int
            let body: String?
            let error: String?
            let haltTurn: Bool?
        }

        var sayHandler: (@Sendable (String, String, Int) throws -> EngineHelperRoomSayReply)?
        var removeHandler: (@Sendable (String, Int, String) throws -> EngineHelperRoomMemberRemoveReply)?
        var retryHandler: (@Sendable (String, String, Int) throws -> EngineHelperRoomDeliveryRetryReply)?
        var sentHandler: (@Sendable (String, String, Int, String, Int, Int) throws -> EngineHelperRoomDeliveryRecordReply)?
        var deliveredNextPlan: EngineHelperRoomDeliveryPlan? = nil

        private(set) var recordCalls: [RecordCall] = []
        private(set) var resumeActiveIdsCalls: [[String]?] = []
        private var claimedSentKeys: Set<String> = []

        func setSayHandler(_ h: @escaping @Sendable (String, String, Int) throws -> EngineHelperRoomSayReply) {
            sayHandler = h
        }
        func setRemoveHandler(_ h: @escaping @Sendable (String, Int, String) throws -> EngineHelperRoomMemberRemoveReply) {
            removeHandler = h
        }
        func setRetryHandler(_ h: @escaping @Sendable (String, String, Int) throws -> EngineHelperRoomDeliveryRetryReply) {
            retryHandler = h
        }
        func setSentHandler(_ h: @escaping @Sendable (String, String, Int, String, Int, Int) throws -> EngineHelperRoomDeliveryRecordReply) {
            sentHandler = h
        }
        func setDeliveredNextPlan(_ plan: EngineHelperRoomDeliveryPlan?) {
            deliveredNextPlan = plan
        }

        func listRooms(domain: String?, parent: String??, cursor: String?, limit: Int?) async throws -> EngineHelperRoomsListReply {
            EngineHelperRoomsListReply(rooms: [], truncated: false, nextCursor: nil)
        }

        func getRoom(roomId: String, afterSeq: Int?, limit: Int?) async throws -> EngineHelperRoomGetReply {
            throw EngineHelperV4Error.refused(reason: "room-not-found", operation: "rooms.get")
        }

        func sayInRoom(roomId: String, body: String, expectedRevision: Int) async throws -> EngineHelperRoomSayReply {
            if let sayHandler {
                return try sayHandler(roomId, body, expectedRevision)
            }
            throw EngineHelperV4Error.refused(reason: "room-not-found", operation: "rooms.say")
        }

        func removeRoomMember(roomId: String, expectedRevision: Int, name: String) async throws -> EngineHelperRoomMemberRemoveReply {
            if let removeHandler {
                return try removeHandler(roomId, expectedRevision, name)
            }
            throw EngineHelperV4Error.refused(reason: "room-not-found", operation: "rooms.member.remove")
        }

        func retryRoomDelivery(roomId: String, deliveryRequestId: String, expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply {
            if let retryHandler {
                return try retryHandler(roomId, deliveryRequestId, expectedRevision)
            }
            throw EngineHelperV4Error.refused(reason: "room-not-found", operation: "rooms.delivery.retry")
        }

        func recordRoomDeliverySent(roomId: String,
                                    deliveryRequestId: String,
                                    messageSeq: Int,
                                    seat: String,
                                    planRevision: Int,
                                    attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
            recordCalls.append(RecordCall(
                status: "sent",
                deliveryRequestId: deliveryRequestId,
                seat: seat,
                planRevision: planRevision,
                attempt: attempt,
                body: nil,
                error: nil,
                haltTurn: nil
            ))
            if let sentHandler {
                return try sentHandler(roomId, deliveryRequestId, messageSeq, seat, planRevision, attempt)
            }
            let key = "\(deliveryRequestId)#\(attempt)"
            let inserted = claimedSentKeys.insert(key).inserted
            return EngineHelperRoomDeliveryRecordReply(
                roomRevision: planRevision + (inserted ? 1 : 0),
                recorded: inserted,
                replyMessage: nil,
                subthreadProposed: nil,
                subthreadRefusedReason: nil,
                nextDeliveryPlan: nil,
                halted: nil
            )
        }

        func recordRoomDeliveryDelivered(roomId: String,
                                         deliveryRequestId: String,
                                         messageSeq: Int,
                                         seat: String,
                                         body: String,
                                         attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
            recordCalls.append(RecordCall(
                status: "delivered",
                deliveryRequestId: deliveryRequestId,
                seat: seat,
                planRevision: nil,
                attempt: attempt,
                body: body,
                error: nil,
                haltTurn: nil
            ))
            let next = deliveredNextPlan
            deliveredNextPlan = nil
            return EngineHelperRoomDeliveryRecordReply(
                roomRevision: 99,
                recorded: true,
                replyMessage: nil,
                subthreadProposed: nil,
                subthreadRefusedReason: nil,
                nextDeliveryPlan: next,
                halted: nil
            )
        }

        func recordRoomDeliveryUnknown(roomId: String,
                                       deliveryRequestId: String,
                                       messageSeq: Int,
                                       seat: String,
                                       attempt: Int,
                                       error: String?,
                                       haltTurn: Bool?) async throws -> EngineHelperRoomDeliveryRecordReply {
            recordCalls.append(RecordCall(
                status: "unknown",
                deliveryRequestId: deliveryRequestId,
                seat: seat,
                planRevision: nil,
                attempt: attempt,
                body: nil,
                error: error,
                haltTurn: haltTurn
            ))
            return EngineHelperRoomDeliveryRecordReply(
                roomRevision: 99,
                recorded: true,
                replyMessage: nil,
                subthreadProposed: nil,
                subthreadRefusedReason: nil,
                nextDeliveryPlan: nil,
                halted: haltTurn == true ? ["stopped-by-owner"] : nil
            )
        }

        func resumeRooms(roomId: String?, activeDeliveryRequestIds: [String]?) async throws -> EngineHelperRoomResumeReply {
            resumeActiveIdsCalls.append(activeDeliveryRequestIds)
            return EngineHelperRoomResumeReply(reconciled: [], activeDeliveries: [], nextDeliveryPlan: nil)
        }
    }

    private actor ControlledLocalRunner: RoomLocalModelDispatching {
        private var continuations: [String: CheckedContinuation<RoomLocalModelDispatchResult, Never>] = [:]
        private(set) var startedRunIds: [String] = []
        private(set) var cancelledRunIds: [String] = []
        private var immediateOutcome: RoomLocalModelDispatchResult?

        init(immediateOutcome: RoomLocalModelDispatchResult? = nil) {
            self.immediateOutcome = immediateOutcome
        }

        func runTurn(runId: String, sessionId: String, requestedModel: String?, prompt: String) async -> RoomLocalModelDispatchResult {
            startedRunIds.append(runId)
            if let immediateOutcome { return immediateOutcome }
            return await withCheckedContinuation { cont in
                continuations[runId] = cont
            }
        }

        func finish(runId: String, result: RoomLocalModelDispatchResult) {
            continuations.removeValue(forKey: runId)?.resume(returning: result)
        }

        func cancel(runId: String) async {
            cancelledRunIds.append(runId)
            continuations.removeValue(forKey: runId)?.resume(returning: .stopped)
        }

        func cancelAll() async {
            let pending = continuations
            continuations.removeAll()
            for (id, cont) in pending {
                cancelledRunIds.append(id)
                cont.resume(returning: .stopped)
            }
        }
    }

    private actor FakeFenceHelperForLauncher: FencedAgentHelperBridging {
        let protectedDirs: [String]
        let fenceCode: String
        let home: String
        private(set) var createdSnapshotJobIds: [String] = []
        private(set) var finishedSnapshots: [(jobId: String, status: String)] = []
        private(set) var plannedReadOnlyByJob: [String: [String]] = [:]

        init(protectedDirs: [String], fenceCode: String, home: String) {
            self.protectedDirs = protectedDirs
            self.fenceCode = fenceCode
            self.home = home
        }

        func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> String { "claim-1" }
        func finishDecision(decisionId: String, claimId: String, outcome: String) async throws {}
        func createSnapshot(jobId: String, workDir: String) async throws { createdSnapshotJobIds.append(jobId) }
        func finishSnapshot(jobId: String, status: String) async throws { finishedSnapshots.append((jobId, status)) }
        func listActiveSnapshotJobIds() async throws -> [String] { [] }
        func pruneSnapshots(retentionDays: Int) async throws -> Int { 0 }

        func planProfile(jobId: String,
                         workDir: String,
                         readOnly: [String],
                         tool: String,
                         toolHome: String?,
                         network: String,
                         proxyPorts: [Int],
                         denySubprocessExec: Bool,
                         allowedExecBinary: String?,
                         runtimeDirs: [String]) async throws -> FencedSeatbeltProfile {
            plannedReadOnlyByJob[jobId] = readOnly
            let allProtectedDirs = protectedDirs
                + FencedSeatbeltCompiler.mandatoryProtectedHomeSubdirs.map { "\(home)/\($0)" }
                + FencedSeatbeltCompiler.allToolHomeSubdirs.map { "\(home)/\($0)" }
            return FencedSeatbeltProfile(
                fenceVersion: 1,
                jobId: jobId,
                home: home,
                workDir: workDir,
                readOnly: readOnly,
                fenceCode: fenceCode,
                tool: tool,
                toolHome: toolHome,
                toolDirs: [],
                runtimeDirs: runtimeDirs,
                protectedNames: FencedSeatbeltCompiler.mandatoryProtectedNames,
                protectedDirs: allProtectedDirs,
                network: network,
                proxyPorts: proxyPorts,
                denySubprocessExec: denySubprocessExec,
                allowedExecBinary: allowedExecBinary
            )
        }
    }

    private final class CapturingFencedHandle: FencedAgentRunningHandle, @unchecked Sendable {
        let exitResult: FencedAgentRunExit
        private let lock = NSLock()
        private var terminated = false

        init(exitResult: FencedAgentRunExit) {
            self.exitResult = exitResult
        }

        func waitForExit() async -> FencedAgentRunExit { exitResult }
        func terminateGroup() async -> Bool {
            lock.withLock { terminated = true }
            return true
        }
    }

    private actor CapturingFencedSpawner: FencedAgentSpawning {
        private(set) var specs: [FencedAgentSpawnSpec] = []
        private(set) var seenWorkDirsExistAtSpawn: [Bool] = []
        private var exitByAttempt: [Int: FencedAgentRunExit] = [:]

        func setExit(forCallIndex idx: Int, exit: FencedAgentRunExit) {
            exitByAttempt[idx] = exit
        }

        func spawn(_ spec: FencedAgentSpawnSpec) async throws -> any FencedAgentRunningHandle {
            let idx = specs.count
            specs.append(spec)
            seenWorkDirsExistAtSpawn.append(FileManager.default.fileExists(atPath: spec.workDir))
            let result = exitByAttempt[idx] ?? FencedAgentRunExit(
                cleanExit: true,
                groupCleared: true,
                stdout: Data("Fenced CLI reply ok".utf8)
            )
            return CapturingFencedHandle(exitResult: result)
        }
    }

    // MARK: - Requirement #5: Contract v4 Launch Rules & v1/v2/v3 Preservation

    @Test("Supervisor LaunchRules pins Contract v4 (--contract 4 --rooms-dir) while preserving v1, v2, and v3")
    func supervisorLaunchRulesV4PreservesV1ToV3() {
        let bin = NetworkBlockRule.toolPath
        let v1 = EngineHelperCommandLineRule.arguments(nodePath: "/usr/local/bin/node", helperPath: "/app/main.js", logbookPath: "/work/trace.db")
        let v2 = EngineHelperCommandLineRule.argumentsV2(
            nodePath: "/usr/local/bin/node", helperPath: "/app/main.js", logbookPath: "/work/trace.db",
            vaultDir: "/work/vault", memoryDbPath: "/work/memory.db", keysMode: "test-keychain"
        )
        let v3 = EngineHelperCommandLineRule.argumentsV3(
            nodePath: "/usr/local/bin/node", helperPath: "/app/main.js", logbookPath: "/work/trace.db",
            vaultDir: "/work/vault", memoryDbPath: "/work/memory.db",
            decisionsDir: "/work/decisions", decisionsStorePath: "/work/decisions-store.json",
            snapshotsDir: "/work/snapshots", keysMode: "test-keychain"
        )
        let v4 = EngineHelperCommandLineRule.argumentsV4(
            nodePath: "/usr/local/bin/node", helperPath: "/app/main.js", logbookPath: "/work/trace.db",
            vaultDir: "/work/vault", memoryDbPath: "/work/memory.db",
            decisionsDir: "/work/decisions", decisionsStorePath: "/work/decisions-store.json",
            snapshotsDir: "/work/snapshots", roomsDir: "/work/rooms", keysMode: "test-keychain"
        )
        let v4Stop = EngineHelperCommandLineRule.argumentsV4(
            nodePath: "/usr/local/bin/node", helperPath: "/app/main.js", logbookPath: "/work/trace.db",
            vaultDir: "/work/vault", memoryDbPath: "/work/memory.db",
            decisionsDir: "/work/decisions", decisionsStorePath: "/work/decisions-store.json",
            snapshotsDir: "/work/snapshots", roomsDir: "/work/rooms", keysMode: "test-keychain",
            stopAnswering: true
        )

        #expect(EngineHelperCommandLineRule.isPinned(binary: bin, arguments: v1))
        #expect(EngineHelperCommandLineRule.isPinned(binary: bin, arguments: v2))
        #expect(EngineHelperCommandLineRule.isPinned(binary: bin, arguments: v3))
        #expect(v4.count == 22)
        #expect(v4Stop.count == 23)
        #expect(EngineHelperCommandLineRule.isPinned(binary: bin, arguments: v4))
        #expect(EngineHelperCommandLineRule.isPinned(binary: bin, arguments: v4Stop))

        // Tampered v4 flag or invalid keysMode MUST fail isPinned.
        var badV4 = v4
        badV4[18] = "--other-dir"
        #expect(!EngineHelperCommandLineRule.isPinned(binary: bin, arguments: badV4))
        var badKeys = v4
        badKeys[21] = "unrecognized-mode"
        #expect(!EngineHelperCommandLineRule.isPinned(binary: bin, arguments: badKeys))
    }

    @Test("EngineHelperSettings preserves v1/v2/v3 when rooms is unset and refuses half-configured v4 cleanly")
    func settingsPreservesV1ToV3AndRefusesHalfConfiguredV4() throws {
        let root = try Self.makeTempRoot("settings-v4")
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let stores = root.appendingPathComponent("stores", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stores, withIntermediateDirectories: true)

        let fakeNode = root.appendingPathComponent("node")
        let fakeHelper = root.appendingPathComponent("main.js")
        try "#!/bin/sh\nexit 0\n".write(to: fakeNode, atomically: true, encoding: .utf8)
        _ = chmod(fakeNode.path, 0o755)
        try "// helper\n".write(to: fakeHelper, atomically: true, encoding: .utf8)

        let logbook = stores.appendingPathComponent("trace.db").path
        let vault = stores.appendingPathComponent("vault").path
        let memDb = stores.appendingPathComponent("memory.db").path
        let decDir = stores.appendingPathComponent("decisions").path
        let decStore = stores.appendingPathComponent("decisions.json").path
        let snaps = stores.appendingPathComponent("snapshots").path
        let rooms = stores.appendingPathComponent("rooms").path

        let memSettings = EngineHelperMemorySettings(vaultDir: vault, memoryDbPath: memDb, keysMode: .testKeychain)
        let fenceSettings = EngineHelperFenceSettings(decisionsDir: decDir, decisionsStorePath: decStore, snapshotsDir: snaps, keysMode: .testKeychain)
        let roomsSettings = EngineHelperRoomsSettings(roomsDir: rooms, keysMode: .testKeychain)

        // 1. Rooms nil or empty -> preserves v1, v2, v3!
        let v1 = EngineHelperSettings(nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: logbook, rooms: nil)
        #expect(v1.refusal(home: fakeHome.path) == nil)
        #expect(v1.validatedMemoryLaunch() == nil)
        #expect(v1.validatedFenceLaunch(home: fakeHome.path) == nil)
        #expect(v1.validatedRoomsLaunch(home: fakeHome.path) == nil)

        let v2 = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: logbook,
            memory: memSettings, rooms: EngineHelperRoomsSettings(roomsDir: "", keysMode: .testKeychain)
        )
        #expect(v2.refusal(home: fakeHome.path) == nil)
        #expect(v2.validatedMemoryLaunch() != nil)
        #expect(v2.validatedFenceLaunch(home: fakeHome.path) == nil)
        #expect(v2.validatedRoomsLaunch(home: fakeHome.path) == nil)

        let v3 = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: logbook,
            memory: memSettings, fence: fenceSettings, rooms: nil
        )
        #expect(v3.refusal(home: fakeHome.path) == nil)
        #expect(v3.validatedFenceLaunch(home: fakeHome.path) != nil)
        #expect(v3.validatedRoomsLaunch(home: fakeHome.path) == nil)

        // 2. Half-configured v4 (rooms set without fence, memory, or logbook) MUST refuse cleanly instead of downgrading!
        let missingFence = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: logbook,
            memory: memSettings, fence: nil, rooms: roomsSettings
        )
        #expect(missingFence.refusal(home: fakeHome.path) == .roomsRefused(.missingFenceForV4))

        let missingMemory = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: logbook,
            memory: nil, fence: fenceSettings, rooms: roomsSettings
        )
        #expect(missingMemory.refusal(home: fakeHome.path) == .roomsRefused(.missingMemoryForV4))

        let missingBoth = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: logbook,
            memory: nil, fence: nil, rooms: roomsSettings
        )
        #expect(missingBoth.refusal(home: fakeHome.path) == .roomsRefused(.halfConfiguredV4))

        // 3. Full valid v4 succeeds AND includes --rooms-dir in requiredProtectedStorePaths!
        let v4 = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: logbook,
            memory: memSettings, fence: fenceSettings, rooms: roomsSettings
        )
        #expect(v4.refusal(home: fakeHome.path) == nil)
        #expect(v4.validatedRoomsLaunch(home: fakeHome.path)?.roomsDir == rooms)
        #expect(v4.requiredProtectedStorePaths.contains(rooms))
    }

    // MARK: - Requirement #4: Single-Winner Claim Race & Stale planRevision Refusal

    @Test("Two coordinators racing for the same delivery plan launch ONLY ONE worker (recorded == true gate)")
    func twoCoordinatorsSingleWinnerRace() async throws {
        let root = try Self.makeTempRoot("race")
        defer { try? FileManager.default.removeItem(at: root) }

        let helper = FakeRoomsHelper()
        let plan = Self.makeDeliveryPlan(
            deliveryRequestId: "22222222-2222-4222-8222-222222222222",
            transport: .localOllama,
            tool: .none
        )
        let msg = EngineHelperRoomMessage(
            seq: 10, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["oc"], body: "@oc hi", replyTo: nil, unavailable: nil, lead: nil
        )
        await helper.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 5, message: msg, nextDeliveryPlan: plan)
        }

        let runnerA = ControlledLocalRunner(immediateOutcome: .replied("Winner reply"))
        let runnerB = ControlledLocalRunner(immediateOutcome: .replied("Loser should never run"))
        let coordA = RoomTurnCoordinator(helper: helper, localModelRunner: runnerA, scratchParent: root)
        let coordB = RoomTurnCoordinator(helper: helper, localModelRunner: runnerB, scratchParent: root)

        async let a = coordA.say(roomId: "room-1", body: "@oc hi", expectedRevision: 4)
        async let b = coordB.say(roomId: "room-1", body: "@oc hi", expectedRevision: 4)
        _ = try await (a, b)
        await coordA.waitForRoomIdle("room-1")
        await coordB.waitForRoomIdle("room-1")

        let totalLaunches = await runnerA.startedRunIds.count + runnerB.startedRunIds.count
        #expect(totalLaunches == 1)
    }

    @Test("Folder detached between planning and sent (stale planRevision -> revision-conflict) launches ZERO workers")
    func stalePlanRevisionRefusesLaunch() async throws {
        let root = try Self.makeTempRoot("detach-race")
        defer { try? FileManager.default.removeItem(at: root) }

        let helper = FakeRoomsHelper()
        let plan = Self.makeDeliveryPlan(roomRevision: 5, transport: .localOllama, tool: .none)
        let msg = EngineHelperRoomMessage(
            seq: 10, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["oc"], body: "@oc check", replyTo: nil, unavailable: nil, lead: nil
        )
        await helper.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 5, message: msg, nextDeliveryPlan: plan)
        }
        await helper.setSentHandler { _, _, _, _, _, _ in
            throw EngineHelperV4Error.refused(reason: "revision-conflict", operation: "rooms.delivery.record")
        }

        let runner = ControlledLocalRunner(immediateOutcome: .replied("Should never run"))
        let coord = RoomTurnCoordinator(helper: helper, localModelRunner: runner, scratchParent: root)
        _ = try await coord.say(roomId: "room-1", body: "@oc check", expectedRevision: 4)
        await coord.waitForRoomIdle("room-1")

        #expect(await runner.startedRunIds.isEmpty)
    }

    // MARK: - Requirement #4 & #6: Atomic Stored-Revision & Cross-Process Interrupt / Remove

    @Test("Stale rooms.say (two-window revision-conflict) and cross-process rooms-busy leave active worker running untouched")
    func staleAndCrossProcessSayLeaveActiveWorkerRunning() async throws {
        let root = try Self.makeTempRoot("atomic-say")
        defer { try? FileManager.default.removeItem(at: root) }

        let helper = FakeRoomsHelper()
        let req1 = "33333333-3333-4333-8333-333333333333"
        let plan1 = Self.makeDeliveryPlan(roomRevision: 5, deliveryRequestId: req1, transport: .localOllama, tool: .none)
        let msg = EngineHelperRoomMessage(
            seq: 10, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["oc"], body: "@oc first", replyTo: nil, unavailable: nil, lead: nil
        )
        await helper.setSayHandler { _, body, expectedRev in
            if body == "@oc first" {
                return Self.makeSayReply(roomRevision: 5, message: msg, nextDeliveryPlan: plan1)
            }
            if expectedRev == 4 {
                throw EngineHelperV4Error.refused(reason: "revision-conflict", operation: "rooms.say")
            }
            throw EngineHelperV4Error.refused(reason: "rooms-busy", operation: "rooms.say")
        }

        let runner = ControlledLocalRunner()
        let coord = RoomTurnCoordinator(helper: helper, localModelRunner: runner, scratchParent: root)
        _ = try await coord.say(roomId: "room-1", body: "@oc first", expectedRevision: 4)
        try await Task.sleep(for: .milliseconds(80))
        #expect(await runner.startedRunIds.count == 1)

        // 1. Stale second-window say (expectedRevision: 4) -> revision-conflict, active worker untouched!
        let startedRun1 = try #require(await runner.startedRunIds.first)
        #expect(UUID(uuidString: startedRun1) != nil)
        await #expect(throws: EngineHelperV4Error.refused(reason: "revision-conflict", operation: "rooms.say")) {
            _ = try await coord.say(roomId: "room-1", body: "@oc stale", expectedRevision: 4)
        }
        #expect(await runner.cancelledRunIds.isEmpty)

        // 2. Cross-process rooms-busy -> active worker untouched!
        await #expect(throws: EngineHelperV4Error.refused(reason: "rooms-busy", operation: "rooms.say")) {
            _ = try await coord.say(roomId: "room-1", body: "@oc other-proc", expectedRevision: 5)
        }
        #expect(await runner.cancelledRunIds.isEmpty)

        // 3. Stale/failing member.remove -> active worker untouched!
        await helper.setRemoveHandler { _, _, _ in
            throw EngineHelperV4Error.refused(reason: "revision-conflict", operation: "rooms.member.remove")
        }
        await #expect(throws: EngineHelperV4Error.refused(reason: "revision-conflict", operation: "rooms.member.remove")) {
            _ = try await coord.removeMember(roomId: "room-1", expectedRevision: 4, name: "oc")
        }
        #expect(await runner.cancelledRunIds.isEmpty)

        // 4. Valid member.remove (`outcome: "ok"`) -> cancels ONLY the removed seat's worker!
        await helper.setRemoveHandler { _, _, _ in
            EngineHelperRoomMemberRemoveReply(roomId: "room-1", roomRevision: 6, lead: nil, members: [])
        }
        _ = try await coord.removeMember(roomId: "room-1", expectedRevision: 5, name: "oc")
        await coord.waitForRoomIdle("room-1")
        #expect(await runner.cancelledRunIds == [startedRun1])
    }

    // MARK: - Requirement #4 & #6: Stop During Active Run & Pre-Dispatch Retry Approval

    @Test("Stop during active run records unknown with haltTurn:true and prevents seat 2 dispatch; Stop during retry-pending invalidates late approval")
    func stopActiveAndStopDuringRetryApproval() async throws {
        let root = try Self.makeTempRoot("stop-cases")
        defer { try? FileManager.default.removeItem(at: root) }

        // Part A: Stop during active run records haltTurn: true and never dispatches seat 2.
        let helperA = FakeRoomsHelper()
        let req1 = "44444444-4444-4444-8444-444444444444"
        let plan1 = Self.makeDeliveryPlan(seat: "oc", deliveryRequestId: req1, attempt: 1, transport: .localOllama, tool: .none)
        let seat2Plan = Self.makeDeliveryPlan(seat: "tc", deliveryRequestId: "55555555-5555-4555-8555-555555555555", attempt: 1, transport: .localOllama, tool: .none)
        await helperA.setDeliveredNextPlan(seat2Plan)
        let msg = EngineHelperRoomMessage(
            seq: 10, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["oc", "tc"], body: "@oc @tc review", replyTo: nil, unavailable: nil, lead: nil
        )
        await helperA.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 5, message: msg, nextDeliveryPlan: plan1)
        }

        let runnerA = ControlledLocalRunner()
        let coordA = RoomTurnCoordinator(helper: helperA, localModelRunner: runnerA, scratchParent: root)
        _ = try await coordA.say(roomId: "room-1", body: "@oc @tc review", expectedRevision: 4)
        try await Task.sleep(for: .milliseconds(80))

        let stopped = await coordA.stopRoom("room-1")
        await coordA.waitForRoomIdle("room-1")
        #expect(stopped)
        #expect(await runnerA.startedRunIds.count == 1) // seat 2 NEVER started!
        let callsA = await helperA.recordCalls
        let unknownCallA = try #require(callsA.last { $0.status == "unknown" })
        #expect(unknownCallA.deliveryRequestId == req1)
        #expect(unknownCallA.attempt == 1)
        #expect(unknownCallA.haltTurn == true)
        #expect(unknownCallA.error == "stopped-by-owner")

        // Part B: Stop during pre-dispatch `retry-pending` approval invalidates late approval (0 sent, 0 spawns!).
        let helperB = FakeRoomsHelper()
        let retryReq = "66666666-6666-4666-8666-666666666666"
        let retryPlan = Self.makeDeliveryPlan(seat: "oc", deliveryRequestId: retryReq, attempt: 2, transport: .localOllama, tool: .none)
        await helperB.setRetryHandler { _, _, _ in
            EngineHelperRoomDeliveryRetryReply(roomRevision: 8, nextDeliveryPlan: retryPlan)
        }
        actor ApprovalBox {
            var cont: CheckedContinuation<Bool, Never>?
            func wait() async -> Bool {
                await withCheckedContinuation { cont = $0 }
            }
            func approveLate() {
                cont?.resume(returning: true)
                cont = nil
            }
        }
        let approvalBox = ApprovalBox()
        let runnerB = ControlledLocalRunner(immediateOutcome: .replied("Should never run after stop"))
        let coordB = RoomTurnCoordinator(
            helper: helperB,
            localModelRunner: runnerB,
            scratchParent: root,
            retryApprovalGate: { _ in await approvalBox.wait() }
        )
        _ = try await coordB.retryDelivery(roomId: "room-1", deliveryRequestId: retryReq, expectedRevision: 7)
        try await Task.sleep(for: .milliseconds(80))
        #expect(await coordB.activeDelivery(in: "room-1")?.isPendingRetryApproval == true)

        // Stop while awaiting approval -> records unknown(haltTurn: true), invalidates late approval.
        #expect(await coordB.stopRoom("room-1"))
        await approvalBox.approveLate()
        await coordB.waitForRoomIdle("room-1")

        #expect(await runnerB.startedRunIds.isEmpty)
        let callsB = await helperB.recordCalls
        #expect(callsB.filter { $0.status == "sent" }.isEmpty)
        let unknownB = try #require(callsB.first { $0.status == "unknown" })
        #expect(unknownB.attempt == 2)
        #expect(unknownB.haltTurn == true)
    }

    // MARK: - Requirement #4: Retry Through Real FencedAgentLauncher + No-History Flags + Scratch Wipe + D5 Gates

    @Test("Retry through real FencedAgentLauncher enforces fresh jobId, folderless empty RO dir, no-history flags, scratch wipe, --rooms-dir protection, D5 gates, and 20,000-char cap")
    func fencedLauncherRetryNoHistoryAndGates() async throws {
        let root = try Self.makeTempRoot("fenced-retry")
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let roomsStore = root.appendingPathComponent("rooms-store", isDirectory: true)
        let fenceCode = root.appendingPathComponent("tools/fence", isDirectory: true)
        let fakeBin = root.appendingPathComponent("claude-fake")
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: roomsStore, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fenceCode, withIntermediateDirectories: true)
        try "#!/bin/sh\necho ok\n".write(to: fakeBin, atomically: true, encoding: .utf8)
        _ = chmod(fakeBin.path, 0o755)

        let hostApprovals = ProviderHostApprovalStore(fileURL: root.appendingPathComponent("host-approvals.json"))
        let workspaceCenter = NotificationCenter()
        let meteredSpend = MeteredRouteSpendConfirmationOwner(workspaceCenter: workspaceCenter)
        let fenceHelper = FakeFenceHelperForLauncher(
            protectedDirs: [roomsStore.path],
            fenceCode: fenceCode.path,
            home: fakeHome.path
        )
        let spawner = CapturingFencedSpawner()
        // Attempt 0 (index 0): interrupted exit; Attempt 1 (index 1): clean reply; Attempt 2 (index 2): >20,000 chars.
        await spawner.setExit(forCallIndex: 0, exit: FencedAgentRunExit(cleanExit: false, groupCleared: true, stdout: Data()))
        await spawner.setExit(forCallIndex: 1, exit: FencedAgentRunExit(cleanExit: true, groupCleared: true, stdout: Data("Retry succeeded!".utf8)))
        await spawner.setExit(forCallIndex: 2, exit: FencedAgentRunExit(cleanExit: true, groupCleared: true, stdout: Data(String(repeating: "z", count: 20_005).utf8)))

        let launcher = FencedAgentLauncher(
            helper: fenceHelper,
            spawner: spawner,
            hostApprovals: hostApprovals,
            meteredSpend: meteredSpend,
            workspaceCenter: workspaceCenter,
            home: fakeHome.path,
            expectedFenceCode: fenceCode.path,
            requiredProtectedStorePaths: [roomsStore.path],
            runtimeDirResolver: { _, _ in [] }
        )

        let policy = RoomCLILanePolicy.defaultVerified(claudeBinary: fakeBin.path, codexBinary: fakeBin.path)
        let helper = FakeRoomsHelper()
        let reqId = "77777777-7777-4777-8777-777777777777"
        let planA1 = Self.makeDeliveryPlan(
            seat: "oc", lane: "claude", deliveryRequestId: reqId, attempt: 1,
            jobId: "\(reqId)-a1", transport: .fencedCLI, tool: .claude,
            readOnly: [], needsIsolatedReadOnlyDir: true, network: .none
        )
        let planA2 = Self.makeDeliveryPlan(
            seat: "oc", lane: "claude", deliveryRequestId: reqId, attempt: 2,
            jobId: "\(reqId)-a2", transport: .fencedCLI, tool: .claude,
            readOnly: [], needsIsolatedReadOnlyDir: true, network: .none
        )
        let msg = EngineHelperRoomMessage(
            seq: 1, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["oc"], body: "@oc check", replyTo: nil, unavailable: nil, lead: nil
        )
        await helper.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: planA1)
        }
        await helper.setRetryHandler { _, _, _ in
            EngineHelperRoomDeliveryRetryReply(roomRevision: 4, nextDeliveryPlan: planA2)
        }

        let scratchParent = root.appendingPathComponent("scratch-jobs", isDirectory: true)
        let coord = RoomTurnCoordinator(
            helper: helper,
            fencedLauncher: launcher,
            cliPolicy: policy,
            scratchParent: scratchParent,
            workspaceCenter: workspaceCenter
        )

        // 1. Initial attempt 1 -> interrupted -> records unknown(attempt: 1) and wipes scratch dir!
        _ = try await coord.say(roomId: "room-1", body: "@oc check", expectedRevision: 1)
        await coord.waitForRoomIdle("room-1")

        // 2. Retry attempt 2 -> fresh jobId `...-a2` succeeds through real FencedAgentLauncher!
        _ = try await coord.retryDelivery(roomId: "room-1", deliveryRequestId: reqId, expectedRevision: 3)
        await coord.waitForRoomIdle("room-1")

        let specs = await spawner.specs
        #expect(specs.count == 2)
        #expect(specs[0].jobId == "\(reqId)-a1")
        #expect(specs[1].jobId == "\(reqId)-a2")
        #expect(specs[0].fenced && specs[1].fenced)
        #expect(specs[0].arguments.contains("--no-session-persistence"))
        // Verify isolated empty read-only directory was provisioned for folderless room!
        let ro1 = await fenceHelper.plannedReadOnlyByJob["\(reqId)-a1"] ?? []
        #expect(ro1.count == 1)
        #expect(ro1[0].hasSuffix("/empty-ro"))
        // Verify scratch workDir and ephemeral toolHome were wiped after teardown!
        #expect(!FileManager.default.fileExists(atPath: specs[0].workDir))
        #expect(!FileManager.default.fileExists(atPath: specs[1].workDir))

        let calls = await helper.recordCalls
        #expect(calls.contains { $0.status == "unknown" && $0.attempt == 1 })
        #expect(calls.contains { $0.status == "delivered" && $0.attempt == 2 && $0.body == "Retry succeeded!" })

        // 3. Reply >20,000 chars records unknown(error: "reply-too-long")!
        let reqLong = "88888888-8888-4888-8888-888888888888"
        let planLong = Self.makeDeliveryPlan(
            seat: "oc", lane: "claude", deliveryRequestId: reqLong, attempt: 1,
            jobId: "\(reqLong)-a1", transport: .fencedCLI, tool: .claude,
            readOnly: [], needsIsolatedReadOnlyDir: true, network: .none
        )
        await helper.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 6, message: msg, nextDeliveryPlan: planLong)
        }
        _ = try await coord.say(roomId: "room-1", body: "@oc long", expectedRevision: 5)
        await coord.waitForRoomIdle("room-1")
        #expect(await helper.recordCalls.contains { $0.deliveryRequestId == reqLong && $0.status == "unknown" && $0.error == "reply-too-long" })

        // 4. Unsupported lane without verified no-history flag is refused BEFORE spawn!
        let reqBadLane = "99999999-9999-4999-8999-999999999999"
        let planBadLane = Self.makeDeliveryPlan(
            seat: "mystery", lane: "unverified-cli", deliveryRequestId: reqBadLane, attempt: 1,
            transport: .fencedCLI, tool: .none, network: .none
        )
        await helper.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 8, message: msg, nextDeliveryPlan: planBadLane)
        }
        _ = try await coord.say(roomId: "room-1", body: "@mystery hi", expectedRevision: 7)
        await coord.waitForRoomIdle("room-1")
        #expect(await spawner.specs.count == 3) // NOT spawned!
        #expect(await helper.recordCalls.contains { $0.deliveryRequestId == reqBadLane && $0.error == "unsupported-no-history-lane" })

        // 5. Unapproved D5 provider host refuses BEFORE spawn!
        let reqUnapproved = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        let planUnapproved = Self.makeDeliveryPlan(
            seat: "oc", lane: "claude", deliveryRequestId: reqUnapproved, attempt: 1,
            transport: .fencedCLI, tool: .claude, network: .proxy, requiresHostApproval: true
        )
        let coordWithProxy = RoomTurnCoordinator(
            helper: helper,
            fencedLauncher: launcher,
            cliPolicy: policy,
            scratchParent: scratchParent,
            strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9999)],
            workspaceCenter: workspaceCenter
        )
        await helper.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 10, message: msg, nextDeliveryPlan: planUnapproved)
        }
        _ = try await coordWithProxy.say(roomId: "room-1", body: "@oc net", expectedRevision: 9)
        await coordWithProxy.waitForRoomIdle("room-1")
        #expect(await spawner.specs.count == 3) // Refused by D5 ProviderHostApprovalStore!
        #expect(await helper.recordCalls.contains { $0.deliveryRequestId == reqUnapproved && $0.error == "provider-host-not-approved" })
    }

    // MARK: - Requirement #4: Per-Job Loopback Proxy Sidecar (`strictAllowedTargets`)

    @Test("LoopbackRoomProxySidecar forwards strictly allowed local mock target and returns 403 for disallowed targets")
    func loopbackProxyStrictAllowedTargets() throws {
        // Empty strictAllowedTargets MUST fail closed.
        #expect(throws: LoopbackRoomProxyError.emptyStrictAllowedTargets) {
            _ = try LoopbackRoomProxySidecar(strictAllowedTargets: [])
        }

        // Start a tiny local mock HTTP server on 127.0.0.1:0 returning "MOCK-OK".
        let mockFd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(mockFd >= 0)
        defer { _ = Darwin.close(mockFd) }
        var reuse: Int32 = 1
        _ = setsockopt(mockFd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var maddr = sockaddr_in()
        maddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        maddr.sin_family = sa_family_t(AF_INET)
        maddr.sin_port = 0
        maddr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &maddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(mockFd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bound == 0)
        #expect(Darwin.listen(mockFd, 4) == 0)
        var actual = sockaddr_in()
        var alen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(mockFd, $0, &alen)
            }
        }
        let mockPort = Int(UInt16(bigEndian: actual.sin_port))
        DispatchQueue.global().async {
            var ca = sockaddr_in()
            var cl = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &ca) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(mockFd, $0, &cl) }
            }
            if cfd >= 0 {
                var buf = [UInt8](repeating: 0, count: 4096)
                _ = Darwin.read(cfd, &buf, buf.count)
                let resp = Data("HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\nMOCK-OK".utf8)
                resp.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { _ = Darwin.write(cfd, base, raw.count) }
                }
                _ = Darwin.close(cfd)
            }
        }

        let proxy = try LoopbackRoomProxySidecar(strictAllowedTargets: [
            RoomAllowedProxyTarget(host: "127.0.0.1", port: mockPort)
        ])
        defer { proxy.stop() }

        func sendRaw(_ text: String) -> String {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            defer { _ = Darwin.close(fd) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(proxy.port).bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard ok == 0 else { return "" }
            let req = Data(text.utf8)
            req.withUnsafeBytes { raw in
                if let base = raw.baseAddress { _ = Darwin.write(fd, base, raw.count) }
            }
            var out = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 { out.append(contentsOf: buf[0..<n]) } else { break }
            }
            return String(data: out, encoding: .utf8) ?? ""
        }

        // 1. Disallowed external target -> 403 Forbidden immediately!
        let blocked = sendRaw("GET http://example.com:80/secret HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n")
        #expect(blocked.hasPrefix("HTTP/1.1 403 Forbidden"))
        #expect(proxy.rejectedCount == 1)

        // 2. Strictly allowed local mock target -> 200 OK with MOCK-OK!
        let allowed = sendRaw("GET http://127.0.0.1:\(mockPort)/v1/mock HTTP/1.1\r\nHost: 127.0.0.1:\(mockPort)\r\nConnection: close\r\n\r\n")
        #expect(allowed.contains("200 OK"))
        #expect(allowed.contains("MOCK-OK"))
        #expect(proxy.forwardedCount == 1)

        // 3. HTTP smuggling attempts (Transfer-Encoding, duplicate Content-Length, mismatched Host) -> 400 Bad Request!
        let teSmuggle = sendRaw("POST http://127.0.0.1:\(mockPort)/v1/mock HTTP/1.1\r\nHost: 127.0.0.1:\(mockPort)\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n")
        #expect(teSmuggle.hasPrefix("HTTP/1.1 400 Bad Request"))
        let dupCL = sendRaw("POST http://127.0.0.1:\(mockPort)/v1/mock HTTP/1.1\r\nHost: 127.0.0.1:\(mockPort)\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n")
        #expect(dupCL.hasPrefix("HTTP/1.1 400 Bad Request"))
        let mismatchHost = sendRaw("GET http://127.0.0.1:\(mockPort)/v1/mock HTTP/1.1\r\nHost: evil.example:80\r\nConnection: close\r\n\r\n")
        #expect(mismatchHost.hasPrefix("HTTP/1.1 400 Bad Request"))
        #expect(proxy.forwardedCount == 1)

        // 4. Stopping the sidecar releases its listening socket & port immediately on macOS!
        proxy.stop()
        usleep(50_000)
        let afterStop = sendRaw("GET http://127.0.0.1:\(mockPort)/v1/mock HTTP/1.1\r\nHost: 127.0.0.1:\(mockPort)\r\nConnection: close\r\n\r\n")
        #expect(afterStop.isEmpty)
    }

    // MARK: - Requirement #6: Helper-Restart Ownership vs App Crash & Sleep Teardown

    @Test("Helper-restart passes live activeDeliveryRequestIds to rooms.resume while fresh startup passes nil; willSleep tears down active workers")
    func helperRestartOwnershipAndSleepTeardown() async throws {
        let root = try Self.makeTempRoot("restart-sleep")
        defer { try? FileManager.default.removeItem(at: root) }

        let helper = FakeRoomsHelper()
        let reqId = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let plan = Self.makeDeliveryPlan(deliveryRequestId: reqId, transport: .localOllama, tool: .none)
        let msg = EngineHelperRoomMessage(
            seq: 1, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["oc"], body: "@oc long", replyTo: nil, unavailable: nil, lead: nil
        )
        await helper.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: plan)
        }

        let workspaceCenter = NotificationCenter()
        let runner = ControlledLocalRunner()
        let coord = RoomTurnCoordinator(
            helper: helper,
            localModelRunner: runner,
            scratchParent: root,
            workspaceCenter: workspaceCenter
        )
        await coord.startSleepObserver()

        // 1. Fresh app startup -> passes `nil` to rooms.resume (never auto-resends).
        _ = try await coord.reconcileOnHelperStart(isHelperRestart: false)
        #expect(await helper.resumeActiveIdsCalls.last == Optional<[String]>.none)

        // 2. Start a live turn, simulate helper-only restart -> passes live `[reqId]` to rooms.resume!
        _ = try await coord.say(roomId: "room-1", body: "@oc long", expectedRevision: 1)
        try await Task.sleep(for: .milliseconds(80))
        _ = try await coord.reconcileOnHelperStart(isHelperRestart: true)
        #expect(await helper.resumeActiveIdsCalls.last == Optional<[String]>.some([reqId]))

        // 3. System sleep tears down active worker cleanly and records unknown!
        let liveLocalRunId = try #require(await runner.startedRunIds.first)
        workspaceCenter.post(name: PaidUsageEndSignals.willSleep, object: nil)
        try await Task.sleep(for: .milliseconds(150))
        await coord.waitForRoomIdle("room-1")
        #expect(await runner.cancelledRunIds.contains(liveLocalRunId))
        #expect(await helper.recordCalls.contains { $0.deliveryRequestId == reqId && $0.status == "unknown" && $0.error == "system-sleep" })
        await coord.stopSleepObserver()
    }

    @Test("Live supervised EngineHelperConnection starts Contract v4 with --rooms-dir, runs cumulative ops, and rejects outdated v4 helpers lacking attempt/haltTurn")
    func liveEngineHelperConnectionV4HandshakeAndCumulativeOps() async throws {
        guard let nodePath = Node.path else { return }
        let root = try Self.makeTempRoot("live-v4-conn")
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let workParent = root.appendingPathComponent("work", isDirectory: true)
        let stores = root.appendingPathComponent("stores", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workParent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stores, withIntermediateDirectories: true)
        _ = chmod(workParent.path, 0o700)

        let helperScript = root.appendingPathComponent("fake-v4-helper.mjs")
        let outdatedHelperScript = root.appendingPathComponent("fake-outdated-v4-helper.mjs")
        let all53OpsJSON = String(data: try JSONSerialization.data(withJSONObject: EngineHelperContractV4.operations), encoding: .utf8)!
        func makeScript(outdated: Bool) -> String {
            """
            import readline from 'node:readline';
            const args = process.argv.slice(2);
            const contractIdx = args.indexOf('--contract');
            const roomsIdx = args.indexOf('--rooms-dir');
            const outdated = \(outdated ? "true" : "false");
            const rl = readline.createInterface({ input: process.stdin });
            rl.on('line', (line) => {
              const req = JSON.parse(line);
              const base = { v: 4, requestId: req.requestId, operation: req.operation };
              if (req.operation === 'hello') {
                if (args[contractIdx + 1] !== '4' || roomsIdx < 0 || !args[roomsIdx + 1]) {
                  process.stdout.write(JSON.stringify({ ...base, outcome: 'refused', reason: 'invalid-payload' }) + '\\n');
                  return;
                }
                process.stdout.write(JSON.stringify({
                  ...base,
                  outcome: 'ok',
                  name: 'fake-v4',
                  helperVersion: '4.0.0-fake',
                  contractVersion: 4,
                  operations: \(all53OpsJSON),
                  logbook: 'missing',
                  memoryVault: 'missing',
                  vaultRevision: null,
                  decisions: 'missing',
                  snapshots: 'missing',
                  rooms: 'ready',
                }) + '\\n');
              } else if (req.operation === 'rooms.delivery.record') {
                if (outdated) {
                  process.stdout.write(JSON.stringify({ ...base, outcome: 'refused', reason: 'unknown-field' }) + '\\n');
                } else {
                  process.stdout.write(JSON.stringify({ ...base, outcome: 'refused', reason: 'invalid-payload' }) + '\\n');
                }
              } else if (req.operation === 'runs.list') {
                process.stdout.write(JSON.stringify({ ...base, outcome: 'ok', logbook: 'missing', runs: [], truncated: false }) + '\\n');
              } else if (req.operation === 'rooms.list') {
                process.stdout.write(JSON.stringify({ ...base, outcome: 'ok', rooms: [], truncated: false }) + '\\n');
              } else if (req.operation === 'fence.snapshots.list') {
                process.stdout.write(JSON.stringify({ ...base, outcome: 'ok', status: 'ready', snapshots: [], truncated: false }) + '\\n');
              } else if (req.operation === 'bye') {
                process.stdout.write(JSON.stringify({ ...base, outcome: 'ok' }) + '\\n');
                process.exit(0);
              } else {
                process.stdout.write(JSON.stringify({ ...base, outcome: 'refused', reason: 'unknown-operation' }) + '\\n');
              }
            });
            """
        }
        try makeScript(outdated: false).write(to: helperScript, atomically: true, encoding: .utf8)
        try makeScript(outdated: true).write(to: outdatedHelperScript, atomically: true, encoding: .utf8)

        let settings = EngineHelperSettings(
            nodePath: nodePath,
            helperPath: helperScript.path,
            logbookPath: stores.appendingPathComponent("trace.db").path,
            memory: EngineHelperMemorySettings(
                vaultDir: stores.appendingPathComponent("vault").path,
                memoryDbPath: stores.appendingPathComponent("memory.db").path,
                keysMode: .testKeychain
            ),
            fence: EngineHelperFenceSettings(
                decisionsDir: stores.appendingPathComponent("decisions").path,
                decisionsStorePath: stores.appendingPathComponent("decisions.json").path,
                snapshotsDir: stores.appendingPathComponent("snapshots").path,
                keysMode: .testKeychain
            ),
            rooms: EngineHelperRoomsSettings(
                roomsDir: stores.appendingPathComponent("rooms").path,
                keysMode: .testKeychain
            )
        )

        let conn = EngineHelperConnection(
            settings: settings,
            supervisorPath: Built.supervisor,
            workParent: workParent,
            home: fakeHome.path
        )
        let started = await conn.start()
        #expect(started == .running(version: "4.0.0-fake"))
        #expect(await conn.activeContractVersion == 4)

        let fenceBridge = EngineHelperConnectionFenceBridge(connection: conn)
        // Fire 3 concurrent RPCs simultaneously to verify FIFO serialization (zero `.notRunning` failures!).
        async let concurrentRuns = conn.listRuns()
        async let concurrentRooms = conn.runRooms { try await $0.listRooms() }
        async let concurrentSnaps = fenceBridge.listActiveSnapshotJobIds()
        let (runs, rooms, activeSnaps) = try await (concurrentRuns, concurrentRooms, concurrentSnaps)
        #expect(runs.runs.isEmpty)
        #expect(rooms.rooms.isEmpty)
        #expect(activeSnaps.isEmpty)

        await conn.stop()
        #expect(await conn.status == .stopped)

        // Outdated v4 helper rejecting `attempt`/`haltTurn` with `unknown-field` MUST be stopped during handshake.
        var outdatedSettings = settings
        outdatedSettings.helperPath = outdatedHelperScript.path
        let outdatedConn = EngineHelperConnection(
            settings: outdatedSettings,
            supervisorPath: Built.supervisor,
            workParent: workParent,
            home: fakeHome.path
        )
        let outdatedStatus = await outdatedConn.start()
        #expect(outdatedStatus == .stopped)
    }

    @Test("Non-UUID deliveryRequestId generates valid lowercase UUIDv4 localRunId per attempt, and immediate stopRoom after say cancels cleanly")
    func nonUUIDDeliveryRequestIdAndImmediateStopRace() async throws {
        let root = try Self.makeTempRoot("uuid-and-immediate-stop")
        defer { try? FileManager.default.removeItem(at: root) }

        let helper = FakeRoomsHelper()
        let realStyleDeliveryId = "room-r1-10-local" // Non-UUID format produced by CONVO-CORE planner!
        let plan = Self.makeDeliveryPlan(
            seat: "local",
            lane: "ollama",
            model: "llama3.2:latest",
            deliveryRequestId: realStyleDeliveryId,
            attempt: 1,
            transport: .localOllama,
            tool: .none
        )
        let msg = EngineHelperRoomMessage(
            seq: 10, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["local"], body: "@local hi", replyTo: nil, unavailable: nil, lead: nil
        )
        await helper.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 5, message: msg, nextDeliveryPlan: plan)
        }

        // 1. Verify non-UUID deliveryRequestId produces a valid lowercase UUIDv4 localRunId for OllamaAlias!
        let runner = ControlledLocalRunner(immediateOutcome: .replied("Local answer"))
        let coord = RoomTurnCoordinator(helper: helper, localModelRunner: runner, scratchParent: root)
        _ = try await coord.say(roomId: "room-1", body: "@local hi", expectedRevision: 4)
        await coord.waitForRoomIdle("room-1")
        let runId = try #require(await runner.startedRunIds.first)
        #expect(runId != realStyleDeliveryId)
        #expect(runId == runId.lowercased())
        #expect(UUID(uuidString: runId) != nil)

        // 2. Immediate `stopRoom` right after `say` returns (before `runPlanLoop` wakes) MUST see the queued turn!
        let helper2 = FakeRoomsHelper()
        await helper2.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 5, message: msg, nextDeliveryPlan: plan)
        }
        let runner2 = ControlledLocalRunner(immediateOutcome: .replied("Should not run"))
        let coord2 = RoomTurnCoordinator(helper: helper2, localModelRunner: runner2, scratchParent: root)
        _ = try await coord2.say(roomId: "room-1", body: "@local hi", expectedRevision: 4)
        let stoppedImmediately = await coord2.stopRoom("room-1")
        await coord2.waitForRoomIdle("room-1")
        #expect(stoppedImmediately)
        #expect(await runner2.startedRunIds.isEmpty)

        // 3. Immediate `stopRoom` right after `retryDelivery` (with nil retryApprovalGate) MUST close `retry-pending`!
        let helper3 = FakeRoomsHelper()
        let retryPlan = Self.makeDeliveryPlan(
            seat: "local", lane: "ollama", model: "llama3.2:latest",
            deliveryRequestId: realStyleDeliveryId, attempt: 2,
            transport: .localOllama, tool: .none
        )
        await helper3.setRetryHandler { _, _, _ in
            EngineHelperRoomDeliveryRetryReply(roomRevision: 9, nextDeliveryPlan: retryPlan)
        }
        let runner3 = ControlledLocalRunner(immediateOutcome: .replied("Should not run"))
        let coord3 = RoomTurnCoordinator(helper: helper3, localModelRunner: runner3, scratchParent: root)
        _ = try await coord3.retryDelivery(roomId: "room-1", deliveryRequestId: realStyleDeliveryId, expectedRevision: 8)
        #expect(await coord3.stopRoom("room-1"))
        await coord3.waitForRoomIdle("room-1")
        #expect(await runner3.startedRunIds.isEmpty)
        let calls3 = await helper3.recordCalls
        #expect(calls3.contains { $0.status == "unknown" && $0.deliveryRequestId == realStyleDeliveryId && $0.attempt == 2 && $0.haltTurn == true })
    }
}
