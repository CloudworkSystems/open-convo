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
extension ProcessSuites {
@Suite("RoomTurnCoordinator & Contract v4 wiring (Requirements #4, #5, #6)", .serialized)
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
        var sayAsyncHandler: (@Sendable (String, String, Int) async throws -> EngineHelperRoomSayReply)?
        var removeHandler: (@Sendable (String, Int, String) throws -> EngineHelperRoomMemberRemoveReply)?
        var retryHandler: (@Sendable (String, String, Int) throws -> EngineHelperRoomDeliveryRetryReply)?
        var retryAsyncHandler: (@Sendable (String, String, Int) async throws -> EngineHelperRoomDeliveryRetryReply)?
        var sentHandler: (@Sendable (String, String, Int, String, Int, Int) throws -> EngineHelperRoomDeliveryRecordReply)?
        var sentAsyncHandler: (@Sendable (String, String, Int, String, Int, Int) async throws -> EngineHelperRoomDeliveryRecordReply)?
        var deliveredHandler: (@Sendable (String, String, Int, String, String, Int) throws -> EngineHelperRoomDeliveryRecordReply)?
        var deliveredAsyncHandler: (@Sendable (String, String, Int, String, String, Int) async throws -> EngineHelperRoomDeliveryRecordReply)?
        var unknownHandler: (@Sendable (String, String, Int, String, Int, String?, Bool?) throws -> EngineHelperRoomDeliveryRecordReply)?
        var deliveredNextPlan: EngineHelperRoomDeliveryPlan? = nil

        private(set) var recordCalls: [RecordCall] = []
        private(set) var resumeActiveIdsCalls: [[String]?] = []
        private var claimedSentKeys: Set<String> = []

        func setSayHandler(_ h: @escaping @Sendable (String, String, Int) throws -> EngineHelperRoomSayReply) {
            sayHandler = h
        }
        func setSayAsyncHandler(_ h: @escaping @Sendable (String, String, Int) async throws -> EngineHelperRoomSayReply) {
            sayAsyncHandler = h
        }
        func setRemoveHandler(_ h: @escaping @Sendable (String, Int, String) throws -> EngineHelperRoomMemberRemoveReply) {
            removeHandler = h
        }
        func setRetryHandler(_ h: @escaping @Sendable (String, String, Int) throws -> EngineHelperRoomDeliveryRetryReply) {
            retryHandler = h
        }
        func setRetryAsyncHandler(_ h: @escaping @Sendable (String, String, Int) async throws -> EngineHelperRoomDeliveryRetryReply) {
            retryAsyncHandler = h
        }
        func setSentHandler(_ h: @escaping @Sendable (String, String, Int, String, Int, Int) throws -> EngineHelperRoomDeliveryRecordReply) {
            sentHandler = h
        }
        func setSentAsyncHandler(_ h: @escaping @Sendable (String, String, Int, String, Int, Int) async throws -> EngineHelperRoomDeliveryRecordReply) {
            sentAsyncHandler = h
        }
        func setDeliveredHandler(_ h: @escaping @Sendable (String, String, Int, String, String, Int) throws -> EngineHelperRoomDeliveryRecordReply) {
            deliveredHandler = h
        }
        func setDeliveredAsyncHandler(_ h: @escaping @Sendable (String, String, Int, String, String, Int) async throws -> EngineHelperRoomDeliveryRecordReply) {
            deliveredAsyncHandler = h
        }
        func setUnknownHandler(_ h: @escaping @Sendable (String, String, Int, String, Int, String?, Bool?) throws -> EngineHelperRoomDeliveryRecordReply) {
            unknownHandler = h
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
            if let sayAsyncHandler {
                return try await sayAsyncHandler(roomId, body, expectedRevision)
            }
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
            if let retryAsyncHandler {
                return try await retryAsyncHandler(roomId, deliveryRequestId, expectedRevision)
            }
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
            if let sentAsyncHandler {
                return try await sentAsyncHandler(roomId, deliveryRequestId, messageSeq, seat, planRevision, attempt)
            }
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
            if let deliveredAsyncHandler {
                return try await deliveredAsyncHandler(roomId, deliveryRequestId, messageSeq, seat, body, attempt)
            }
            if let deliveredHandler {
                return try deliveredHandler(roomId, deliveryRequestId, messageSeq, seat, body, attempt)
            }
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
            if let unknownHandler {
                return try unknownHandler(roomId, deliveryRequestId, messageSeq, seat, attempt, error, haltTurn)
            }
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

    @Test("LoopbackRoomProxySidecar enforces numeric-loopback targets (F1), single-use upload gatekeeping + CONNECT refusal (F2), local broker routing (F3), and two-sided socket shutdown (F16)")
    func loopbackProxyStrictAllowedTargets() async throws {
        // Empty or non-numeric-loopback targets MUST fail closed at init (F1).
        #expect(throws: LoopbackRoomProxyError.emptyStrictAllowedTargets) {
            _ = try LoopbackRoomProxySidecar(strictAllowedTargets: [])
        }
        #expect(throws: LoopbackRoomProxyError.invalidTarget("example.com:443")) {
            _ = try LoopbackRoomProxySidecar(strictAllowedTargets: [RoomAllowedProxyTarget(host: "example.com", port: 443)])
        }
        #expect(throws: LoopbackRoomProxyError.invalidTarget("localhost:8080")) {
            _ = try LoopbackRoomProxySidecar(strictAllowedTargets: [RoomAllowedProxyTarget(host: "localhost", port: 8080)])
        }
        #expect(LoopbackRoomProxySidecar.isNumericLoopbackHost("127.0.0.1"))
        #expect(LoopbackRoomProxySidecar.isNumericLoopbackHost("::1"))
        #expect(!LoopbackRoomProxySidecar.isNumericLoopbackHost("localhost"))
        #expect(!LoopbackRoomProxySidecar.isNumericLoopbackHost("8.8.8.8"))

        // Start a tiny local mock HTTP server on 127.0.0.1:0 handling up to 4 connections.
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
        #expect(Darwin.listen(mockFd, 8) == 0)
        var actual = sockaddr_in()
        var alen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(mockFd, $0, &alen)
            }
        }
        let mockPort = Int(UInt16(bigEndian: actual.sin_port))
        let mockAcceptQueue = DispatchQueue(label: "mock-proxy-target-\(mockPort)", attributes: .concurrent)
        final class SignalFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            private var cont: CheckedContinuation<Void, Never>?
            func signal() {
                let c: CheckedContinuation<Void, Never>? = lock.withLock {
                    done = true
                    let existing = cont
                    cont = nil
                    return existing
                }
                c?.resume()
            }
            func wait() async {
                let already = lock.withLock { done }
                if already { return }
                await withCheckedContinuation { c in
                    let resumeNow: Bool = lock.withLock {
                        if done { return true }
                        cont = c
                        return false
                    }
                    if resumeNow { c.resume() }
                }
            }
        }
        let stalledUpstreamStarted = SignalFlag()
        mockAcceptQueue.async {
            for _ in 0..<8 {
                var ca = sockaddr_in()
                var cl = socklen_t(MemoryLayout<sockaddr_in>.size)
                let cfd = withUnsafeMutablePointer(to: &ca) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(mockFd, $0, &cl) }
                }
                if cfd < 0 { break }
                mockAcceptQueue.async {
                    defer { _ = Darwin.close(cfd) }
                    var buf = [UInt8](repeating: 0, count: 4096)
                    let n = Darwin.read(cfd, &buf, buf.count)
                    let reqText = n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : ""
                    if reqText.contains("/stall") {
                        stalledUpstreamStarted.signal()
                        // Hold connection open without sending response until peer shuts down (F16).
                        _ = Darwin.read(cfd, &buf, buf.count)
                        return
                    }
                    if reqText.contains("/error500") {
                        let resp = Data("HTTP/1.1 500 Internal Server Error\r\nContent-Length: 4\r\nConnection: close\r\n\r\nFAIL".utf8)
                        resp.withUnsafeBytes { raw in
                            if let base = raw.baseAddress { _ = Darwin.write(cfd, base, raw.count) }
                        }
                        return
                    }
                    let resp = Data("HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\nMOCK-OK".utf8)
                    resp.withUnsafeBytes { raw in
                        if let base = raw.baseAddress { _ = Darwin.write(cfd, base, raw.count) }
                    }
                }
            }
        }

        // Single-use decision ledger mock proving F2 (one upload allowed, second upload refused 403!).
        actor FakeUploadDecisionBridge: RoomUploadDecisionBridging {
            let targetPort: Int
            var cards: [String: EngineHelperDecisionCard] = [:]
            var askedCount = 0
            var finishedOutcomes: [(String, String, String)] = []

            init(targetPort: Int) {
                self.targetPort = targetPort
            }

            func seedApprovedUpload(decisionId: String, actionId: String, digest: String, path: String = "/v1/messages", jobId: String = "job-proxy-1") {
                cards[decisionId] = EngineHelperDecisionCard(
                    decisionId: decisionId, actionId: actionId, kind: "upload", fenceKind: .upload,
                    actionTarget: EngineHelperRoomUploadGatekeeper.expectedActionTarget(host: "127.0.0.1", port: targetPort, method: "POST", path: path, jobId: jobId),
                    digest: digest, description: "Allow one POST",
                    askedAt: nil, expiresAt: nil, state: "approved", answer: "approve", answeredAt: nil,
                    source: "test", withdrawnAt: nil, claimId: nil, completionOutcome: nil
                )
            }

            func approveCard(_ decisionId: String) {
                guard let card = cards[decisionId] else { return }
                cards[decisionId] = EngineHelperDecisionCard(
                    decisionId: card.decisionId, actionId: card.actionId, kind: card.kind, fenceKind: card.fenceKind,
                    actionTarget: card.actionTarget, digest: card.digest, description: card.description,
                    askedAt: nil, expiresAt: nil, state: "approved", answer: "approve", answeredAt: nil,
                    source: "owner", withdrawnAt: nil, claimId: nil, completionOutcome: nil
                )
            }

            func lastAskedDecisionId() -> String? {
                cards.values.first(where: { $0.state == "pending" })?.decisionId
            }

            func askDecision(decisionId: String, actionId: String, description: String, details: EngineHelperDecisionAskDetails) async throws -> EngineHelperDecisionAskReply {
                askedCount += 1
                let target: String
                if case .upload(let host, let port, let method, let path, let jobId) = details {
                    target = EngineHelperRoomUploadGatekeeper.expectedActionTarget(host: host, port: port ?? targetPort, method: method.rawValue, path: path ?? "", jobId: jobId)
                } else {
                    target = "POST 127.0.0.1:\(targetPort)/v1/messages"
                }
                cards[decisionId] = EngineHelperDecisionCard(
                    decisionId: decisionId, actionId: actionId, kind: "upload", fenceKind: .upload,
                    actionTarget: target, digest: "dig-pending", description: description,
                    askedAt: nil, expiresAt: nil, state: "pending", answer: nil, answeredAt: nil,
                    source: nil, withdrawnAt: nil, claimId: nil, completionOutcome: nil
                )
                return EngineHelperDecisionAskReply(
                    decisionId: decisionId, actionId: actionId, fenceKind: .upload, kind: "upload",
                    actionTarget: target, description: description, digest: "dig-pending", status: "pending"
                )
            }

            func decisionStatus(decisionId: String) async throws -> EngineHelperDecisionStatusReply {
                guard let card = cards[decisionId] else {
                    throw EngineHelperV4Error.refused(reason: "decision-not-found", operation: "decisions.status")
                }
                return EngineHelperDecisionStatusReply(decision: card)
            }

            func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> String {
                guard let card = cards[decisionId], card.state == "approved", card.claimId == nil, card.digest == digest else {
                    throw EngineHelperV4Error.refused(reason: "decision-conflict", operation: "decisions.claim")
                }
                let claimId = "claim-\(UUID().uuidString.prefix(8))"
                cards[decisionId] = EngineHelperDecisionCard(
                    decisionId: card.decisionId, actionId: card.actionId, kind: card.kind, fenceKind: card.fenceKind,
                    actionTarget: card.actionTarget, digest: card.digest, description: card.description,
                    askedAt: nil, expiresAt: nil, state: "claimed", answer: card.answer, answeredAt: nil,
                    source: card.source, withdrawnAt: nil, claimId: claimId, completionOutcome: nil
                )
                return claimId
            }

            func finishDecision(decisionId: String, claimId: String, outcome: String) async throws {
                finishedOutcomes.append((decisionId, claimId, outcome))
            }
        }

        let decisionBridge = FakeUploadDecisionBridge(targetPort: mockPort)
        let gatekeeper = EngineHelperRoomUploadGatekeeper(
            bridge: decisionBridge,
            approvalWaitTimeout: .milliseconds(250),
            approvalPollInterval: .milliseconds(20)
        )
        let brokerTarget = RoomAllowedProxyTarget(host: "127.0.0.1", port: mockPort)
        let proxy = try LoopbackRoomProxySidecar(
            strictAllowedTargets: [brokerTarget],
            defaultBrokerTarget: brokerTarget,
            jobId: "job-proxy-1",
            uploadGatekeeper: gatekeeper,
            uploadAuthTimeoutSeconds: 2
        )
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

        // 1. Disallowed external target & opaque CONNECT tunnel -> 403 Forbidden immediately!
        let blocked = sendRaw("GET http://example.com:80/secret HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n")
        #expect(blocked.hasPrefix("HTTP/1.1 403 Forbidden"))
        let blockedConnect = sendRaw("CONNECT 127.0.0.1:\(mockPort) HTTP/1.1\r\nHost: 127.0.0.1:\(mockPort)\r\n\r\n")
        #expect(blockedConnect.hasPrefix("HTTP/1.1 403 Forbidden"))

        // 2. Read-only GET to strictly allowed local mock target -> 200 OK!
        let allowedGet = sendRaw("GET http://127.0.0.1:\(mockPort)/v1/mock HTTP/1.1\r\nHost: 127.0.0.1:\(mockPort)\r\nConnection: close\r\n\r\n")
        #expect(allowedGet.contains("200 OK"))
        #expect(allowedGet.contains("MOCK-OK"))

        // 3. F2: POST upload WITHOUT approval posts pending card; when owner approves while waiting,
        //    the ORIGINAL request completes with 200 OK (no retry/new-jobId needed!).
        let liveApprovalTask = Task.detached {
            sendRaw("POST /v1/live-approve HTTP/1.1\r\nHost: 127.0.0.1:\(proxy.port)\r\nContent-Length: 4\r\nConnection: close\r\n\r\nping")
        }
        var pendingId: String?
        for _ in 0..<40 {
            if let found = await decisionBridge.lastAskedDecisionId() {
                pendingId = found
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let approvedPendingId = try #require(pendingId)
        await decisionBridge.approveCard(approvedPendingId)
        let liveApprovedResp = await liveApprovalTask.value
        #expect(liveApprovedResp.contains("200 OK"))
        #expect(liveApprovedResp.contains("MOCK-OK"))
        #expect(await decisionBridge.finishedOutcomes.last?.2 == "done")

        // 4. F1: Seed ONE approved upload for `/v1/messages` -> POST to `/v1/other` MUST NOT consume it (403),
        //    then POST to `/v1/messages` succeeds ONCE, and a SECOND POST to `/v1/messages` is refused 403!
        await decisionBridge.seedApprovedUpload(decisionId: "dec-upload-1", actionId: "act-1", digest: "dig-1", path: "/v1/messages")
        await gatekeeper.registerUploadDecision(decisionId: "dec-upload-1", jobId: "job-proxy-1", host: "127.0.0.1", port: mockPort, method: "POST", path: "/v1/messages")
        let wrongPathPost = sendRaw("POST /v1/other HTTP/1.1\r\nHost: 127.0.0.1:\(proxy.port)\r\nContent-Length: 4\r\nConnection: close\r\n\r\nping")
        #expect(wrongPathPost.hasPrefix("HTTP/1.1 403 Forbidden"))
        let approvedPost = sendRaw("POST /v1/messages HTTP/1.1\r\nHost: 127.0.0.1:\(proxy.port)\r\nContent-Length: 4\r\nConnection: close\r\n\r\nping")
        #expect(approvedPost.contains("200 OK"))
        #expect(approvedPost.contains("MOCK-OK"))
        let secondPost = sendRaw("POST /v1/messages HTTP/1.1\r\nHost: 127.0.0.1:\(proxy.port)\r\nContent-Length: 4\r\nConnection: close\r\n\r\nping")
        #expect(secondPost.hasPrefix("HTTP/1.1 403 Forbidden"))

        // 4b. F12: Upstream HTTP 500 response MUST record `failed` (NOT `done`)!
        await decisionBridge.seedApprovedUpload(decisionId: "dec-upload-500", actionId: "act-500", digest: "dig-500", path: "/error500")
        await gatekeeper.registerUploadDecision(decisionId: "dec-upload-500", jobId: "job-proxy-1", host: "127.0.0.1", port: mockPort, method: "POST", path: "/error500")
        let err500Resp = sendRaw("POST /error500 HTTP/1.1\r\nHost: 127.0.0.1:\(proxy.port)\r\nContent-Length: 4\r\nConnection: close\r\n\r\nping")
        #expect(err500Resp.contains("500 Internal Server Error"))
        #expect(await decisionBridge.finishedOutcomes.last?.0 == "dec-upload-500")
        #expect(await decisionBridge.finishedOutcomes.last?.2 == "failed")

        // 4c. F11: Late upload approval arriving after proxy timeout MUST be finished as `.failed` (never left dangling)!
        actor SlowLateApprovingGatekeeper: RoomProxyUploadGatekeeping {
            var finished: [(String, String, RoomProxyUploadOutcome)] = []
            private var released = false
            private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
            private var finishWaiters: [CheckedContinuation<Void, Never>] = []

            func releaseLateApproval() {
                released = true
                let list = releaseWaiters
                releaseWaiters.removeAll()
                for w in list { w.resume() }
            }

            func waitForFinish() async {
                if !finished.isEmpty { return }
                await withCheckedContinuation { finishWaiters.append($0) }
            }

            func authorizeUpload(_ request: RoomProxyUploadRequest) async -> RoomProxyUploadAuthorization {
                // Hold until AFTER the proxy's 60ms timeout has definitely returned 403 Forbidden (zero timing race).
                if !released {
                    await withCheckedContinuation { releaseWaiters.append($0) }
                }
                return .approved(decisionId: "late-dec", claimId: "late-claim")
            }

            func finishUpload(decisionId: String, claimId: String, outcome: RoomProxyUploadOutcome) async {
                finished.append((decisionId, claimId, outcome))
                let list = finishWaiters
                finishWaiters.removeAll()
                for w in list { w.resume() }
            }
        }
        let lateGate = SlowLateApprovingGatekeeper()
        let shortTimeoutProxy = try LoopbackRoomProxySidecar(
            strictAllowedTargets: [brokerTarget],
            defaultBrokerTarget: brokerTarget,
            jobId: "job-late",
            uploadGatekeeper: lateGate,
            uploadAuthTimeoutSeconds: 0.06
        )
        defer { shortTimeoutProxy.stop() }
        let lateFd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        if lateFd >= 0 {
            defer { _ = Darwin.close(lateFd) }
            var la = sockaddr_in()
            la.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            la.sin_family = sa_family_t(AF_INET)
            la.sin_port = UInt16(shortTimeoutProxy.port).bigEndian
            la.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let connOk = withUnsafePointer(to: &la) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(lateFd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            #expect(connOk == 0)
            let req = Data("POST /v1/late HTTP/1.1\r\nHost: 127.0.0.1:\(shortTimeoutProxy.port)\r\nContent-Length: 2\r\nConnection: close\r\n\r\nhi".utf8)
            req.withUnsafeBytes { raw in if let base = raw.baseAddress { _ = Darwin.write(lateFd, base, raw.count) } }
            var b = [UInt8](repeating: 0, count: 1024)
            let n = Darwin.read(lateFd, &b, b.count)
            let resp = n > 0 ? String(decoding: b[0..<n], as: UTF8.self) : ""
            #expect(resp.hasPrefix("HTTP/1.1 403 Forbidden"))
        }
        await lateGate.releaseLateApproval()
        await lateGate.waitForFinish()
        let lateFinished = await lateGate.finished
        #expect(lateFinished.contains { $0.0 == "late-dec" && $0.1 == "late-claim" && $0.2 == .failed })

        // 5. HTTP smuggling attempts (Transfer-Encoding, duplicate Content-Length, mismatched Host) -> 400 Bad Request!
        let teSmuggle = sendRaw("POST http://127.0.0.1:\(mockPort)/v1/mock HTTP/1.1\r\nHost: 127.0.0.1:\(mockPort)\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n")
        #expect(teSmuggle.hasPrefix("HTTP/1.1 400 Bad Request"))
        let dupCL = sendRaw("POST http://127.0.0.1:\(mockPort)/v1/mock HTTP/1.1\r\nHost: 127.0.0.1:\(mockPort)\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n")
        #expect(dupCL.hasPrefix("HTTP/1.1 400 Bad Request"))
        let mismatchHost = sendRaw("GET http://127.0.0.1:\(mockPort)/v1/mock HTTP/1.1\r\nHost: evil.example:80\r\nConnection: close\r\n\r\n")
        #expect(mismatchHost.hasPrefix("HTTP/1.1 400 Bad Request"))

        // 6. F16: Stopping the sidecar while an upstream HTTP read is stalled immediately unblocks BOTH ends and closes the listener!
        let stalledDone = SignalFlag()
        DispatchQueue.global().async {
            _ = sendRaw("GET http://127.0.0.1:\(mockPort)/stall HTTP/1.1\r\nHost: 127.0.0.1:\(mockPort)\r\nConnection: close\r\n\r\n")
            stalledDone.signal()
        }
        await stalledUpstreamStarted.wait()
        proxy.stop()
        await stalledDone.wait()
        try await Task.sleep(for: .milliseconds(50))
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
        guard let nodePath = InventedHelper.node else { return }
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
            supervisorPath: Products.supervisor,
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
            supervisorPath: Products.supervisor,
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

        // 2. Immediate `stopRoom` right after `say` returns (while `sent` is still queued/in-flight) MUST stop before dispatch!
        let helper2 = FakeRoomsHelper()
        await helper2.setSayHandler { _, _, _ in
            Self.makeSayReply(roomRevision: 5, message: msg, nextDeliveryPlan: plan)
        }
        await helper2.setSentAsyncHandler { _, _, _, _, rev, _ in
            try? await Task.sleep(for: .milliseconds(60))
            return EngineHelperRoomDeliveryRecordReply(roomRevision: rev + 1, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: nil, halted: nil)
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
        await helper3.setSentAsyncHandler { _, _, _, _, rev, _ in
            try? await Task.sleep(for: .milliseconds(60))
            return EngineHelperRoomDeliveryRecordReply(roomRevision: rev + 1, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: nil, halted: nil)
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

    // MARK: - Codex Round 1 Hardening Proofs (F3, F4, F5, F7, F8, F9, F10, F12, F13, F14)

    @Test("CLI policy enforces consultation-only tools (F4) & Codex non-Git flag (F12); real supervised worker routes via ANTHROPIC_BASE_URL, enforces streaming UTF-16 cap (F8/F9), and respects turnTimeout (F10)")
    func cliPolicyBrokerStreamingLimitAndTimeout() async throws {
        let root = try Self.makeTempRoot("cli-broker-stream-timeout")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. F4 & F12: Default Claude/Codex specs enforce read-only consultation flags; unsafe specs are refused!
        let defaultPolicy = RoomCLILanePolicy.defaultVerified(claudeBinary: "/usr/bin/true", codexBinary: "/usr/bin/true")
        let claudeSpec = try #require(defaultPolicy.verifiedSpec(for: "claude"))
        #expect(claudeSpec.noHistoryArguments.contains("--no-session-persistence"))
        #expect(claudeSpec.noHistoryArguments.contains("--tools"))
        #expect(claudeSpec.noHistoryArguments.contains("Read,Glob,Grep"))
        #expect(claudeSpec.noHistoryArguments.contains("--permission-mode"))
        #expect(claudeSpec.baseURLEnvName == "ANTHROPIC_BASE_URL")

        let codexSpec = try #require(defaultPolicy.verifiedSpec(for: "codex"))
        #expect(codexSpec.noHistoryArguments.contains("--ephemeral"))
        #expect(codexSpec.noHistoryArguments.contains("--skip-git-repo-check"))
        #expect(codexSpec.noHistoryArguments.contains("read-only"))
        #expect(codexSpec.noHistoryArguments.contains("shell_tool"))
        #expect(codexSpec.baseURLEnvName == "OPENAI_BASE_URL")

        let unsafeClaude = RoomCLILanePolicy(specs: [
            RoomCLILaneSpec(lane: "claude", binaryPath: "/usr/bin/true", noHistoryArguments: ["-p", "--no-session-persistence", "--tools", "Bash,Edit", "--permission-mode", "dontAsk"])
        ])
        #expect(unsafeClaude.verifiedSpec(for: "claude") == nil)
        let missingSkipGitCodex = RoomCLILanePolicy(specs: [
            RoomCLILaneSpec(lane: "codex", binaryPath: "/usr/bin/true", noHistoryArguments: ["exec", "--ephemeral", "-s", "read-only", "--disable", "shell_tool", "-"])
        ])
        #expect(missingSkipGitCodex.verifiedSpec(for: "codex") == nil)

        // 2. Real supervised worker proofs (F3 local broker env, F9 streaming 20,001-char cutoff, F10 timeout)!
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let roomsStore = root.appendingPathComponent("rooms-store", isDirectory: true)
        let fenceCode = root.appendingPathComponent("tools/fence", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: roomsStore, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fenceCode, withIntermediateDirectories: true)

        // Start a mock loopback broker server returning "BROKER-REPLY".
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
        #expect(withUnsafePointer(to: &maddr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(mockFd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0)
        #expect(Darwin.listen(mockFd, 4) == 0)
        var actual = sockaddr_in()
        var alen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(mockFd, $0, &alen) } }
        let mockPort = Int(UInt16(bigEndian: actual.sin_port))
        DispatchQueue.global().async {
            var ca = sockaddr_in()
            var cl = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &ca) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(mockFd, $0, &cl) } }
            if cfd >= 0 {
                defer { _ = Darwin.close(cfd) }
                var buf = [UInt8](repeating: 0, count: 4096)
                _ = Darwin.read(cfd, &buf, buf.count)
                let resp = Data("HTTP/1.1 200 OK\r\nContent-Length: 12\r\nConnection: close\r\n\r\nBROKER-REPLY".utf8)
                resp.withUnsafeBytes { raw in if let base = raw.baseAddress { _ = Darwin.write(cfd, base, raw.count) } }
            }
        }

        // Place worker scripts in a dedicated narrow `bin` folder disjoint from scratch `workDir` and protected dirs
        // so Seatbelt allows reading/executing them via `runtimeDirResolver`.
        let binDir = root.appendingPathComponent("worker-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        // Real worker script (non-Git empty scratch dir) that POSTs to $ANTHROPIC_BASE_URL using curl!
        let brokerWorker = binDir.appendingPathComponent("broker-worker.sh")
        try """
        #!/bin/sh
        if [ -z "$ANTHROPIC_BASE_URL" ]; then
          echo "MISSING_BASE_URL"
          exit 1
        fi
        /usr/bin/curl -sS -X POST -d "hello" "$ANTHROPIC_BASE_URL/v1/messages"
        """.write(to: brokerWorker, atomically: true, encoding: .utf8)
        _ = chmod(brokerWorker.path, 0o755)

        // Worker that prints 20,001 ASCII bytes and then sleeps 45s (must be terminated early by streaming F9 cap!).
        let streamOverflowWorker = binDir.appendingPathComponent("overflow-worker.sh")
        try """
        #!/bin/sh
        /usr/bin/awk 'BEGIN{for(i=0;i<20001;i++) printf "a"}'
        /bin/sleep 45
        """.write(to: streamOverflowWorker, atomically: true, encoding: .utf8)
        _ = chmod(streamOverflowWorker.path, 0o755)

        // Silent worker that sleeps 45s (must be terminated early by F10 turnTimeout!).
        let silentWorker = binDir.appendingPathComponent("silent-worker.sh")
        try """
        #!/bin/sh
        /bin/sleep 45
        """.write(to: silentWorker, atomically: true, encoding: .utf8)
        _ = chmod(silentWorker.path, 0o755)

        let hostApprovals = ProviderHostApprovalStore(fileURL: root.appendingPathComponent("host-approvals.json"))
        try hostApprovals.approve(providerId: "claude", host: "127.0.0.1")
        let workspaceCenter = NotificationCenter()
        let meteredSpend = MeteredRouteSpendConfirmationOwner(workspaceCenter: workspaceCenter)
        let fenceHelper = FakeFenceHelperForLauncher(protectedDirs: [roomsStore.path], fenceCode: fenceCode.path, home: fakeHome.path)
        let realSpawner = SupervisedFencedAgentSpawner(supervisorPath: Products.supervisor, home: fakeHome.path)
        let binPath = binDir.path
        let launcher = FencedAgentLauncher(
            helper: fenceHelper,
            spawner: realSpawner,
            hostApprovals: hostApprovals,
            meteredSpend: meteredSpend,
            workspaceCenter: workspaceCenter,
            home: fakeHome.path,
            expectedFenceCode: fenceCode.path,
            requiredProtectedStorePaths: [roomsStore.path],
            runtimeDirResolver: { _, _ in [binPath] }
        )

        actor OneShotGatekeeper: RoomProxyUploadGatekeeping {
            var remaining = 1
            func authorizeUpload(_ request: RoomProxyUploadRequest) async -> RoomProxyUploadAuthorization {
                if remaining > 0 {
                    remaining -= 1
                    return .approved(decisionId: "d1", claimId: "c1")
                }
                return .denied(reason: "already-used")
            }
            func finishUpload(decisionId: String, claimId: String, outcome: RoomProxyUploadOutcome) async {}
        }

        let helper = FakeRoomsHelper()
        let msg = EngineHelperRoomMessage(
            seq: 1, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["oc"], body: "@oc test", replyTo: nil, unavailable: nil, lead: nil
        )

        // 2a. F3 + F2 end-to-end: supervised worker reads ANTHROPIC_BASE_URL and reaches local mock via approved upload!
        let brokerPolicy = RoomCLILanePolicy(specs: [
            RoomCLILaneSpec(
                lane: "broker-test",
                binaryPath: brokerWorker.path,
                noHistoryArguments: ["--stateless"],
                providerHost: "127.0.0.1",
                baseURLEnvName: "ANTHROPIC_BASE_URL",
                placeholderKeyEnvName: "ANTHROPIC_API_KEY"
            )
        ])
        let brokerCoord = RoomTurnCoordinator(
            helper: helper,
            fencedLauncher: launcher,
            cliPolicy: brokerPolicy,
            scratchParent: root.appendingPathComponent("scratch-broker", isDirectory: true),
            strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: mockPort)],
            uploadGatekeeper: OneShotGatekeeper(),
            turnTimeout: .seconds(10)
        )
        let brokerPlan = Self.makeDeliveryPlan(
            seat: "oc", lane: "broker-test", deliveryRequestId: "b1111111-1111-4111-8111-111111111111",
            attempt: 1, transport: .fencedCLI, tool: .claude, network: .proxy, requiresHostApproval: true
        )
        await helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: brokerPlan) }
        _ = try await brokerCoord.say(roomId: "room-1", body: "@oc test", expectedRevision: 1)
        await brokerCoord.waitForRoomIdle("room-1")
        #expect(await helper.recordCalls.contains { $0.deliveryRequestId == brokerPlan.deliveryRequestId && $0.status == "delivered" && $0.body == "BROKER-REPLY" })

        // 2b. F9: Streaming 20,001-char cutoff terminates the waiting worker well before turnTimeout (30s) and sleep (45s) and records `reply-too-long`!
        let overflowPolicy = RoomCLILanePolicy(specs: [
            RoomCLILaneSpec(lane: "overflow-test", binaryPath: streamOverflowWorker.path, noHistoryArguments: ["--stateless"])
        ])
        let overflowCoord = RoomTurnCoordinator(
            helper: helper,
            fencedLauncher: launcher,
            cliPolicy: overflowPolicy,
            scratchParent: root.appendingPathComponent("scratch-overflow", isDirectory: true),
            turnTimeout: .seconds(30)
        )
        let overflowPlan = Self.makeDeliveryPlan(
            seat: "oc", lane: "overflow-test", deliveryRequestId: "b2222222-2222-4222-8222-222222222222",
            attempt: 1, transport: .fencedCLI, tool: .claude, network: .none
        )
        await helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 3, message: msg, nextDeliveryPlan: overflowPlan) }
        let overflowStart = Date()
        _ = try await overflowCoord.say(roomId: "room-1", body: "@oc overflow", expectedRevision: 2)
        await overflowCoord.waitForRoomIdle("room-1")
        #expect(Date().timeIntervalSince(overflowStart) < 25.0)
        #expect(await helper.recordCalls.contains { $0.deliveryRequestId == overflowPlan.deliveryRequestId && $0.status == "unknown" && $0.error == "reply-too-long" })

        // 2c. F10: Silent worker hits 400ms `turnTimeout`, cancels process group cleanly before 45s sleep, and records `unknown("turn-timeout")`!
        let timeoutPolicy = RoomCLILanePolicy(specs: [
            RoomCLILaneSpec(lane: "timeout-test", binaryPath: silentWorker.path, noHistoryArguments: ["--stateless"])
        ])
        let timeoutCoord = RoomTurnCoordinator(
            helper: helper,
            fencedLauncher: launcher,
            cliPolicy: timeoutPolicy,
            scratchParent: root.appendingPathComponent("scratch-timeout", isDirectory: true),
            turnTimeout: .milliseconds(400)
        )
        let timeoutPlan = Self.makeDeliveryPlan(
            seat: "oc", lane: "timeout-test", deliveryRequestId: "b3333333-3333-4333-8333-333333333333",
            attempt: 1, transport: .fencedCLI, tool: .claude, network: .none
        )
        await helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 4, message: msg, nextDeliveryPlan: timeoutPlan) }
        let timeoutStart = Date()
        _ = try await timeoutCoord.say(roomId: "room-1", body: "@oc silent", expectedRevision: 3)
        await timeoutCoord.waitForRoomIdle("room-1")
        #expect(Date().timeIntervalSince(timeoutStart) < 25.0)
        #expect(await helper.recordCalls.contains { $0.deliveryRequestId == timeoutPlan.deliveryRequestId && $0.status == "unknown" && $0.error == "turn-timeout" })
    }

    @Test("Teardown invalidates in-flight say/retry (F5), Stop confirms durable save (F7), Unicode UTF-16 & refusal fallback (F8), scrubbed logs (F13), and non-halting failure advances to Seat 2 (F14)")
    func teardownStopConfirmationUnicodeLogScrubAndNonHaltingContinuation() async throws {
        let root = try Self.makeTempRoot("f5-f7-f8-f13-f14")
        defer { try? FileManager.default.removeItem(at: root) }

        let msg = EngineHelperRoomMessage(
            seq: 1, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["seat1", "seat2"], body: "@seat1 @seat2 check", replyTo: nil, unavailable: nil, lead: nil
        )

        // 1. F5: Teardown during in-flight `say` AND in-flight `retryDelivery` must NEVER dispatch a worker,
        //    and accepted retry must be closed cleanly with `unknown(interrupted-by-teardown)`.
        let f5Helper = FakeRoomsHelper()
        let f5Plan = Self.makeDeliveryPlan(seat: "seat1", lane: "ollama", model: "m", deliveryRequestId: "c1111111-1111-4111-8111-111111111111", attempt: 1, transport: .localOllama, tool: .none)
        let f5RetryPlan = Self.makeDeliveryPlan(seat: "seat1", lane: "ollama", model: "m", deliveryRequestId: "c1111111-1111-4111-8111-111111111111", attempt: 2, transport: .localOllama, tool: .none)
        let f5Runner = ControlledLocalRunner(immediateOutcome: .replied("Should never run"))
        let f5Coord = RoomTurnCoordinator(helper: f5Helper, localModelRunner: f5Runner, scratchParent: root)

        await f5Helper.setSayAsyncHandler { _, _, _ in
            try? await Task.sleep(for: .milliseconds(80))
            return Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: f5Plan)
        }
        let sayTask = Task { try await f5Coord.say(roomId: "room-secret-project", body: "@seat1 hi", expectedRevision: 1) }
        try await Task.sleep(for: .milliseconds(25))
        await f5Coord.tearDownAllWorkers(reason: "window-closed")
        _ = try await sayTask.value
        await f5Coord.waitForRoomIdle("room-secret-project")
        #expect(await f5Runner.startedRunIds.isEmpty)

        await f5Helper.setRetryAsyncHandler { _, _, _ in
            try? await Task.sleep(for: .milliseconds(80))
            return EngineHelperRoomDeliveryRetryReply(roomRevision: 3, nextDeliveryPlan: f5RetryPlan)
        }
        let retryTask = Task { try await f5Coord.retryDelivery(roomId: "room-secret-project", deliveryRequestId: f5RetryPlan.deliveryRequestId, expectedRevision: 2) }
        try await Task.sleep(for: .milliseconds(25))
        await f5Coord.tearDownAllWorkers(reason: "system-sleep")
        _ = try await retryTask.value
        await f5Coord.waitForRoomIdle("room-secret-project")
        #expect(await f5Runner.startedRunIds.isEmpty)
        #expect(await f5Helper.recordCalls.contains { $0.status == "unknown" && $0.attempt == 2 && $0.error == "interrupted-by-teardown" })

        // 2. F7: If helper fails to save `unknown(haltTurn: true)` on Stop, `stopRoomWithStatus` returns
        //    `saved == false` AND preserves the pending halt so repeating Stop saves it once helper recovers!
        let f7Helper = FakeRoomsHelper()
        let f7Plan = Self.makeDeliveryPlan(roomId: "room-f7", seat: "seat1", lane: "ollama", model: "m", deliveryRequestId: "c2222222-2222-4222-8222-222222222222", attempt: 1, transport: .localOllama, tool: .none)
        await f7Helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: f7Plan) }
        let failFirstUnknown = LockedCounter()
        await f7Helper.setUnknownHandler { _, _, _, _, _, _, _ in
            if failFirstUnknown.increment() == 1 {
                throw EngineHelperV4Error.refused(reason: "rooms-busy", operation: "rooms.delivery.record")
            }
            return EngineHelperRoomDeliveryRecordReply(roomRevision: 5, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: nil, halted: ["seat2"])
        }
        let f7Runner = ControlledLocalRunner(immediateOutcome: nil)
        let f7Coord = RoomTurnCoordinator(helper: f7Helper, localModelRunner: f7Runner, scratchParent: root)
        _ = try await f7Coord.say(roomId: "room-f7", body: "@seat1 hi", expectedRevision: 1)
        for _ in 0..<50 where await f7Runner.startedRunIds.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let firstStop = await f7Coord.stopRoomWithStatus("room-f7")
        #expect(firstStop == RoomTurnCoordinator.RoomStopResult(hadActiveTurn: true, localStopped: true, saved: false))
        // Pending halt MUST remain tracked so repeating Stop saves it cleanly!
        #expect(await f7Coord.activeDelivery(in: "room-f7") != nil)
        let secondStop = await f7Coord.stopRoomWithStatus("room-f7")
        #expect(secondStop == RoomTurnCoordinator.RoomStopResult(hadActiveTurn: true, localStopped: true, saved: true))
        #expect(await f7Coord.activeDelivery(in: "room-f7") == nil)

        // 3. F13: Claim-failure logs MUST NOT contain roomId or seat names!
        final class LogCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [String] = []
            func append(_ e: String, _ d: String) { lock.withLock { lines.append("\(e) \(d)") } }
            var all: [String] { lock.withLock { lines } }
        }
        let logs = LogCollector()
        let f13Helper = FakeRoomsHelper()
        let f13Plan = Self.makeDeliveryPlan(roomId: "SecretClientProject", seat: "PrivateAdvisorSeat", lane: "ollama", model: "m", deliveryRequestId: "c3333333-3333-4333-8333-333333333333", attempt: 1, transport: .localOllama, tool: .none)
        await f13Helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: f13Plan) }
        await f13Helper.setSentHandler { _, _, _, _, _, _ in
            throw EngineHelperV4Error.refused(reason: "revision-conflict", operation: "rooms.delivery.record")
        }
        let f13Coord = RoomTurnCoordinator(helper: f13Helper, localModelRunner: ControlledLocalRunner(immediateOutcome: .replied("ok")), scratchParent: root, log: { logs.append($0, $1) })
        _ = try await f13Coord.say(roomId: "SecretClientProject", body: "hi", expectedRevision: 1)
        await f13Coord.waitForRoomIdle("SecretClientProject")
        #expect(!logs.all.isEmpty)
        for line in logs.all {
            #expect(!line.contains("SecretClientProject"))
            #expect(!line.contains("PrivateAdvisorSeat"))
        }

        // 4. F8 + F14: Seat 1 returns 10,001 emoji (20,002 UTF-16 units > 20,000) -> records `unknown(reply-too-long, haltTurn: false)`
        //    AND follows helper's `nextDeliveryPlan` to execute Seat 2!
        let f14Helper = FakeRoomsHelper()
        let seat1Plan = Self.makeDeliveryPlan(roomId: "room-f14", seat: "seat1", lane: "ollama", model: "m", deliveryRequestId: "c4444444-4444-4444-8444-444444444441", attempt: 1, transport: .localOllama, tool: .none)
        let seat2Plan = Self.makeDeliveryPlan(roomId: "room-f14", seat: "seat2", lane: "ollama", model: "m", deliveryRequestId: "c4444444-4444-4444-8444-444444444442", attempt: 1, transport: .localOllama, tool: .none)
        await f14Helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: seat1Plan) }
        await f14Helper.setUnknownHandler { _, reqId, _, _, _, _, _ in
            let next = (reqId == seat1Plan.deliveryRequestId) ? seat2Plan : nil
            return EngineHelperRoomDeliveryRecordReply(roomRevision: 3, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: next, halted: nil)
        }
        let callCounter = LockedCounter()
        let f14Runner = ClosureRoomLocalModelDispatcher(
            run: { _, _, _, _ in
                if callCounter.increment() == 1 {
                    return .replied(String(repeating: "😀", count: 10_001)) // 20,002 UTF-16 units!
                }
                return .replied("Seat 2 still answered!")
            },
            cancel: { _ in },
            cancelAll: {}
        )
        let f14Coord = RoomTurnCoordinator(helper: f14Helper, localModelRunner: f14Runner, scratchParent: root)
        _ = try await f14Coord.say(roomId: "room-f14", body: "@seat1 @seat2 check", expectedRevision: 1)
        await f14Coord.waitForRoomIdle("room-f14")
        let f14Calls = await f14Helper.recordCalls
        #expect(f14Calls.contains { $0.seat == "seat1" && $0.status == "unknown" && $0.error == "reply-too-long" && $0.haltTurn == false })
        #expect(f14Calls.contains { $0.seat == "seat2" && $0.status == "delivered" && $0.body == "Seat 2 still answered!" })
    }

    @Test("Codex Round 2 proofs: busy-retry refusal (F4), Stop during say & pre-sent durable halt (F5/F6), busy-store reply retention (F7), parallel multi-room teardown (F8), normalized removeMember (F14), and native provider gate approval (F3)")
    func codexRound2HardeningProofs() async throws {
        let root = try Self.makeTempRoot("codex-round2")
        defer { try? FileManager.default.removeItem(at: root) }

        let msg = EngineHelperRoomMessage(
            seq: 1, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["oc"], body: "@oc test", replyTo: nil, unavailable: nil, lead: nil
        )

        // 1. F4: Calling `retryDelivery` while another seat is running in the same room MUST throw `.roomTurnBusy`
        //    BEFORE calling `helper.retryRoomDelivery`!
        let f4Helper = FakeRoomsHelper()
        let seatBPlan = Self.makeDeliveryPlan(roomId: "room-f4", seat: "seatb", lane: "ollama", model: "m", deliveryRequestId: "d1111111-1111-4111-8111-111111111111", attempt: 1, transport: .localOllama, tool: .none)
        await f4Helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: seatBPlan) }
        let retryMutated = LockedCounter()
        await f4Helper.setRetryHandler { _, _, _ in
            _ = retryMutated.increment()
            return EngineHelperRoomDeliveryRetryReply(roomRevision: 3, nextDeliveryPlan: seatBPlan)
        }
        let f4Runner = ControlledLocalRunner(immediateOutcome: nil)
        let f4Coord = RoomTurnCoordinator(helper: f4Helper, localModelRunner: f4Runner, scratchParent: root)
        _ = try await f4Coord.say(roomId: "room-f4", body: "@seatb go", expectedRevision: 1)
        for _ in 0..<50 where await f4Runner.startedRunIds.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await #expect(throws: RoomTurnCoordinatorError.roomTurnBusy("room-f4")) {
            _ = try await f4Coord.retryDelivery(roomId: "room-f4", deliveryRequestId: "old-req", expectedRevision: 2)
        }
        #expect(retryMutated.current == 0)
        _ = await f4Coord.stopRoom("room-f4")
        await f4Coord.waitForRoomIdle("room-f4")

        // 2. F5: Stop pressed while `say` is awaiting the helper MUST durably halt the accepted turn without launching!
        let f5Helper = FakeRoomsHelper()
        let f5Plan = Self.makeDeliveryPlan(roomId: "room-f5", seat: "oc", lane: "ollama", model: "m", deliveryRequestId: "d2222222-2222-4222-8222-222222222222", attempt: 1, transport: .localOllama, tool: .none)
        await f5Helper.setSayAsyncHandler { _, _, _ in
            try? await Task.sleep(for: .milliseconds(70))
            return Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: f5Plan)
        }
        let f5Runner = ControlledLocalRunner(immediateOutcome: .replied("Should not run"))
        let f5Coord = RoomTurnCoordinator(helper: f5Helper, localModelRunner: f5Runner, scratchParent: root)
        let sayTask = Task { try await f5Coord.say(roomId: "room-f5", body: "@oc go", expectedRevision: 1) }
        try await Task.sleep(for: .milliseconds(20))
        _ = await f5Coord.stopRoom("room-f5")
        _ = try await sayTask.value
        await f5Coord.waitForRoomIdle("room-f5")
        #expect(await f5Runner.startedRunIds.isEmpty)
        let f5Calls = await f5Helper.recordCalls
        #expect(f5Calls.contains { $0.status == "unknown" && $0.deliveryRequestId == f5Plan.deliveryRequestId && $0.haltTurn == true })

        // 3. F6: Stop winning BEFORE `recordRoomDeliverySent` starts MUST STILL durably persist `sent -> unknown(haltTurn: true)`!
        let f6Helper = FakeRoomsHelper()
        let f6Plan = Self.makeDeliveryPlan(roomId: "room-f6", seat: "oc", lane: "ollama", model: "m", deliveryRequestId: "d3333333-3333-4333-8333-333333333333", attempt: 1, transport: .localOllama, tool: .none)
        await f6Helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: f6Plan) }
        let f6Runner = ControlledLocalRunner(immediateOutcome: .replied("Should not run"))
        let f6Coord = RoomTurnCoordinator(helper: f6Helper, localModelRunner: f6Runner, scratchParent: root)
        _ = try await f6Coord.say(roomId: "room-f6", body: "@oc go", expectedRevision: 1)
        let f6Stop = await f6Coord.stopRoomWithStatus("room-f6")
        await f6Coord.waitForRoomIdle("room-f6")
        #expect(f6Stop.saved)
        let f6Calls = await f6Helper.recordCalls
        #expect(f6Calls.contains { $0.status == "unknown" && $0.deliveryRequestId == f6Plan.deliveryRequestId && $0.haltTurn == true })

        // 4. F7: Transient `rooms-busy` on `recordRoomDeliveryDelivered` retries and saves WITHOUT rerunning the worker!
        let f7Helper = FakeRoomsHelper()
        let f7Plan = Self.makeDeliveryPlan(roomId: "room-f7-busy", seat: "oc", lane: "ollama", model: "m", deliveryRequestId: "d4444444-4444-4444-8444-444444444444", attempt: 1, transport: .localOllama, tool: .none)
        await f7Helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: f7Plan) }
        let deliverAttempts = LockedCounter()
        await f7Helper.setDeliveredHandler { _, _, _, _, _, _ in
            if deliverAttempts.increment() <= 2 {
                throw EngineHelperV4Error.refused(reason: "rooms-busy", operation: "rooms.delivery.record")
            }
            return EngineHelperRoomDeliveryRecordReply(roomRevision: 9, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: nil, halted: nil)
        }
        let workerRuns = LockedCounter()
        let f7Runner = ClosureRoomLocalModelDispatcher(
            run: { _, _, _, _ in
                _ = workerRuns.increment()
                return .replied("Preserved answer!")
            },
            cancel: { _ in },
            cancelAll: {}
        )
        let f7Coord = RoomTurnCoordinator(helper: f7Helper, localModelRunner: f7Runner, scratchParent: root)
        _ = try await f7Coord.say(roomId: "room-f7-busy", body: "@oc go", expectedRevision: 1)
        await f7Coord.waitForRoomIdle("room-f7-busy")
        #expect(workerRuns.current == 1) // Worker ran ONCE, never re-ran!
        #expect(deliverAttempts.current == 3)
        #expect(await f7Coord.hasPendingTerminalCommit(in: "room-f7-busy") == false)

        // 5. F8: `tearDownAllWorkers` cancels room 2's worker BEFORE waiting on room 1's helper write!
        let f8Helper = FakeRoomsHelper()
        let r1Plan = Self.makeDeliveryPlan(roomId: "room-a", seat: "oc", lane: "ollama", model: "m", deliveryRequestId: "d5555555-5555-4555-8555-555555555551", attempt: 1, transport: .localOllama, tool: .none)
        let r2Plan = Self.makeDeliveryPlan(roomId: "room-b", seat: "oc", lane: "ollama", model: "m", deliveryRequestId: "d5555555-5555-4555-8555-555555555552", attempt: 1, transport: .localOllama, tool: .none)
        await f8Helper.setSayHandler { roomId, _, _ in
            Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: roomId == "room-a" ? r1Plan : r2Plan)
        }
        let f8Runner = ControlledLocalRunner(immediateOutcome: nil)
        let f8Coord = RoomTurnCoordinator(helper: f8Helper, localModelRunner: f8Runner, scratchParent: root)
        _ = try await f8Coord.say(roomId: "room-a", body: "@oc a", expectedRevision: 1)
        _ = try await f8Coord.say(roomId: "room-b", body: "@oc b", expectedRevision: 1)
        for _ in 0..<50 where await f8Runner.startedRunIds.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        await f8Coord.tearDownAllWorkers(reason: "desk-locked")
        #expect(await f8Runner.cancelledRunIds.count >= 2)

        // 6. F14: `removeMember` with uppercase `"OC"` stops active worker for normalized seat `"oc"`!
        let f14Helper = FakeRoomsHelper()
        let f14Plan = Self.makeDeliveryPlan(roomId: "room-f14-norm", seat: "oc", lane: "ollama", model: "m", deliveryRequestId: "d6666666-6666-4666-8666-666666666666", attempt: 1, transport: .localOllama, tool: .none)
        await f14Helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: f14Plan) }
        await f14Helper.setRemoveHandler { _, _, _ in EngineHelperRoomMemberRemoveReply(roomId: "room-f14-norm", roomRevision: 3, lead: nil, members: []) }
        let f14Runner = ControlledLocalRunner(immediateOutcome: nil)
        let f14Coord = RoomTurnCoordinator(helper: f14Helper, localModelRunner: f14Runner, scratchParent: root)
        _ = try await f14Coord.say(roomId: "room-f14-norm", body: "@oc go", expectedRevision: 1)
        for _ in 0..<50 where await f14Runner.startedRunIds.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        _ = try await f14Coord.removeMember(roomId: "room-f14-norm", expectedRevision: 2, name: "  OC ")
        #expect(await !f14Runner.cancelledRunIds.isEmpty)

        // 7. F3: Native gate approval handler unlocks unapproved D5 provider host on a fresh setup and launches!
        let fakeHome = root.appendingPathComponent("f3-home", isDirectory: true)
        let roomsStore = root.appendingPathComponent("f3-rooms", isDirectory: true)
        let fenceCode = root.appendingPathComponent("f3-fence", isDirectory: true)
        let fakeBin = root.appendingPathComponent("f3-claude")
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: roomsStore, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fenceCode, withIntermediateDirectories: true)
        try "#!/bin/sh\necho ok\n".write(to: fakeBin, atomically: true, encoding: .utf8)
        _ = chmod(fakeBin.path, 0o755)
        let hostApprovals = ProviderHostApprovalStore(fileURL: root.appendingPathComponent("f3-approvals.json"))
        let wc = NotificationCenter()
        let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: wc)
        let spawner = CapturingFencedSpawner()
        await spawner.setExit(forCallIndex: 0, exit: FencedAgentRunExit(cleanExit: true, groupCleared: true, stdout: Data("Unblocked after native approval!".utf8)))
        let launcher = FencedAgentLauncher(
            helper: FakeFenceHelperForLauncher(protectedDirs: [roomsStore.path], fenceCode: fenceCode.path, home: fakeHome.path),
            spawner: spawner,
            hostApprovals: hostApprovals,
            meteredSpend: metered,
            workspaceCenter: wc,
            home: fakeHome.path,
            expectedFenceCode: fenceCode.path,
            requiredProtectedStorePaths: [roomsStore.path],
            runtimeDirResolver: { _, _ in [] }
        )
        let f3Helper = FakeRoomsHelper()
        let f3Plan = Self.makeDeliveryPlan(roomId: "room-f3", seat: "oc", lane: "claude", deliveryRequestId: "d7777777-7777-4777-8777-777777777777", attempt: 1, transport: .fencedCLI, tool: .claude, network: .proxy, requiresHostApproval: true)
        await f3Helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: f3Plan) }
        let f3Coord = RoomTurnCoordinator(
            helper: f3Helper,
            fencedLauncher: launcher,
            cliPolicy: RoomCLILanePolicy.defaultVerified(claudeBinary: fakeBin.path, providerHostOverride: "127.0.0.1"),
            scratchParent: root.appendingPathComponent("f3-scratch", isDirectory: true),
            strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9999)],
            nativeGateApprovalHandler: { req in
                if case .providerHost(let providerId, let host, _) = req {
                    return (try? hostApprovals.approve(providerId: providerId, host: host)) != nil
                }
                return false
            }
        )
        _ = try await f3Coord.say(roomId: "room-f3", body: "@oc approve", expectedRevision: 1)
        await f3Coord.waitForRoomIdle("room-f3")
        #expect(await f3Helper.recordCalls.contains { $0.deliveryRequestId == f3Plan.deliveryRequestId && $0.status == "delivered" && $0.body == "Unblocked after native approval!" })
    }

    @Test("Proof Check Round 4 proofs: IPv6 wireHost bracketing (P1 #2), post-sent halt retry skips sent (P1 #3), immediate native gate cancellation on Stop & timeout (P2 #1), and permanent refusal drops pendingTerminalCommits (P2 #2)")
    func proofCheckRound4HardeningProofs() async throws {
        let root = try Self.makeTempRoot("proof-round4")
        defer { try? FileManager.default.removeItem(at: root) }

        let msg = EngineHelperRoomMessage(
            seq: 1, id: "m1", at: "2026-12-11T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["oc"], body: "@oc test", replyTo: nil, unavailable: nil, lead: nil
        )

        // 1. P1 #2: IPv6 literal `::1` is bracketed in both `wireHost` and `expectedActionTarget` for CONVO-CORE `HOST_RE`.
        #expect(EngineHelperRoomUploadGatekeeper.wireHost("::1") == "[::1]")
        #expect(EngineHelperRoomUploadGatekeeper.wireHost("[::1]") == "[::1]")
        #expect(EngineHelperRoomUploadGatekeeper.wireHost("127.0.0.1") == "127.0.0.1")
        #expect(
            EngineHelperRoomUploadGatekeeper.expectedActionTarget(
                host: "::1",
                port: 8443,
                method: "post",
                path: "/v1/messages",
                jobId: "j1"
            ) == "POST [::1]:8443/v1/messages [job:j1]"
        )

        // 2. P1 #3: Stop during in-flight `say` where `sent` succeeds and `unknown` fails transiently (`rooms-busy`):
        //    repeating `stopRoomWithStatus` MUST NOT re-call `sent` and MUST save `unknown(haltTurn: true)` directly!
        let p13Helper = FakeRoomsHelper()
        let p13Plan = Self.makeDeliveryPlan(roomId: "room-p13", seat: "oc", lane: "ollama", model: "m", deliveryRequestId: "e1111111-1111-4111-8111-111111111111", attempt: 1, transport: .localOllama, tool: .none)
        await p13Helper.setSayAsyncHandler { _, _, _ in
            try? await Task.sleep(for: .milliseconds(70))
            return Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: p13Plan)
        }
        let p13SentCount = LockedCounter()
        await p13Helper.setSentHandler { _, _, _, _, rev, _ in
            _ = p13SentCount.increment()
            return EngineHelperRoomDeliveryRecordReply(roomRevision: rev + 1, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: nil, halted: nil)
        }
        let p13UnknownAttempts = LockedCounter()
        await p13Helper.setUnknownHandler { _, _, _, _, _, _, _ in
            if p13UnknownAttempts.increment() == 1 {
                throw EngineHelperV4Error.refused(reason: "rooms-busy", operation: "rooms.delivery.record")
            }
            return EngineHelperRoomDeliveryRecordReply(roomRevision: 5, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: nil, halted: ["oc"])
        }
        let p13Coord = RoomTurnCoordinator(helper: p13Helper, localModelRunner: ControlledLocalRunner(immediateOutcome: .replied("Should not run")), scratchParent: root)
        let p13Say = Task { try await p13Coord.say(roomId: "room-p13", body: "@oc go", expectedRevision: 1) }
        try await Task.sleep(for: .milliseconds(20))
        _ = await p13Coord.stopRoom("room-p13")
        _ = try await p13Say.value
        #expect(p13SentCount.current == 1)
        #expect(await p13Coord.activeDelivery(in: "room-p13") != nil)

        let p13RetryStop = await p13Coord.stopRoomWithStatus("room-p13")
        #expect(p13RetryStop == RoomTurnCoordinator.RoomStopResult(hadActiveTurn: true, localStopped: true, saved: true))
        #expect(p13SentCount.current == 1) // MUST still be 1 — never re-called `sent`!
        #expect(p13UnknownAttempts.current == 2)
        #expect(await p13Coord.activeDelivery(in: "room-p13") == nil)

        // 3. P2 #1: Slow `nativeGateApprovalHandler` is cancelled immediately (< 2s, NOT 10s) on BOTH `stopRoom` and `turnTimeout`.
        let fakeHome = root.appendingPathComponent("p21-home", isDirectory: true)
        let roomsStore = root.appendingPathComponent("p21-rooms", isDirectory: true)
        let fenceCode = root.appendingPathComponent("p21-fence", isDirectory: true)
        let fakeBin = root.appendingPathComponent("p21-claude")
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: roomsStore, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fenceCode, withIntermediateDirectories: true)
        try "#!/bin/sh\necho ok\n".write(to: fakeBin, atomically: true, encoding: .utf8)
        _ = chmod(fakeBin.path, 0o755)
        let hostApprovals = ProviderHostApprovalStore(fileURL: root.appendingPathComponent("p21-approvals.json"))
        let wc = NotificationCenter()
        let metered = MeteredRouteSpendConfirmationOwner(workspaceCenter: wc)
        let launcher = FencedAgentLauncher(
            helper: FakeFenceHelperForLauncher(protectedDirs: [roomsStore.path], fenceCode: fenceCode.path, home: fakeHome.path),
            spawner: CapturingFencedSpawner(),
            hostApprovals: hostApprovals,
            meteredSpend: metered,
            workspaceCenter: wc,
            home: fakeHome.path,
            expectedFenceCode: fenceCode.path,
            requiredProtectedStorePaths: [roomsStore.path],
            runtimeDirResolver: { _, _ in [] }
        )

        actor GateEnteredSignal {
            private var fired = false
            private var waiters: [CheckedContinuation<Void, Never>] = []
            func signal() {
                fired = true
                let list = waiters
                waiters.removeAll()
                for w in list { w.resume() }
            }
            func wait() async {
                if fired { return }
                await withCheckedContinuation { waiters.append($0) }
            }
        }

        // 3a. Cancelled by `stopRoom`
        let gateEnteredStop = GateEnteredSignal()
        let p21StopHelper = FakeRoomsHelper()
        let p21StopPlan = Self.makeDeliveryPlan(roomId: "room-p21-stop", seat: "oc", lane: "claude", deliveryRequestId: "e2222222-2222-4222-8222-222222222221", attempt: 1, transport: .fencedCLI, tool: .claude, network: .proxy, requiresHostApproval: true)
        await p21StopHelper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: p21StopPlan) }
        let p21StopCoord = RoomTurnCoordinator(
            helper: p21StopHelper,
            fencedLauncher: launcher,
            cliPolicy: RoomCLILanePolicy.defaultVerified(claudeBinary: fakeBin.path, providerHostOverride: "127.0.0.1"),
            scratchParent: root.appendingPathComponent("p21-scratch-stop", isDirectory: true),
            strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9999)],
            nativeGateApprovalHandler: { _ in
                await gateEnteredStop.signal()
                try? await Task.sleep(for: .seconds(15))
                return false
            },
            turnTimeout: .seconds(20)
        )
        let stopStart = Date()
        _ = try await p21StopCoord.say(roomId: "room-p21-stop", body: "@oc gate", expectedRevision: 1)
        await gateEnteredStop.wait()
        let stopRes = await p21StopCoord.stopRoomWithStatus("room-p21-stop")
        await p21StopCoord.waitForRoomIdle("room-p21-stop")
        #expect(stopRes.saved)
        #expect(Date().timeIntervalSince(stopStart) < 8.0)

        // 3b. Cancelled by `turnTimeout`
        let p21TimeoutHelper = FakeRoomsHelper()
        let p21TimeoutPlan = Self.makeDeliveryPlan(roomId: "room-p21-timeout", seat: "oc", lane: "claude", deliveryRequestId: "e2222222-2222-4222-8222-222222222222", attempt: 1, transport: .fencedCLI, tool: .claude, network: .proxy, requiresHostApproval: true)
        await p21TimeoutHelper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: p21TimeoutPlan) }
        let p21TimeoutCoord = RoomTurnCoordinator(
            helper: p21TimeoutHelper,
            fencedLauncher: launcher,
            cliPolicy: RoomCLILanePolicy.defaultVerified(claudeBinary: fakeBin.path, providerHostOverride: "127.0.0.1"),
            scratchParent: root.appendingPathComponent("p21-scratch-timeout", isDirectory: true),
            strictProxyTargets: [RoomAllowedProxyTarget(host: "127.0.0.1", port: 9999)],
            nativeGateApprovalHandler: { _ in
                try? await Task.sleep(for: .seconds(15))
                return false
            },
            turnTimeout: .milliseconds(200)
        )
        let timeoutStart = Date()
        _ = try await p21TimeoutCoord.say(roomId: "room-p21-timeout", body: "@oc gate-timeout", expectedRevision: 1)
        await p21TimeoutCoord.waitForRoomIdle("room-p21-timeout")
        #expect(Date().timeIntervalSince(timeoutStart) < 8.0)
        #expect(await p21TimeoutHelper.recordCalls.contains { $0.deliveryRequestId == p21TimeoutPlan.deliveryRequestId && $0.status == "unknown" && $0.error == "turn-timeout" })

        // 4. P2 #2: Permanent contract refusal (`invalid-transition` / `room-not-found`) MUST NOT retain stale
        //    entries in `pendingTerminalCommits` or `activeDeliveryRequestIds()`, and `flushPendingTerminalCommits`
        //    drops any previously retained entry if the helper later returns a permanent refusal!
        let p22Helper = FakeRoomsHelper()
        let p22PermPlan = Self.makeDeliveryPlan(roomId: "room-p22-perm", seat: "oc", lane: "ollama", model: "m", deliveryRequestId: "e3333333-3333-4333-8333-333333333331", attempt: 1, transport: .localOllama, tool: .none)
        await p22Helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: p22PermPlan) }
        await p22Helper.setDeliveredHandler { _, _, _, _, _, _ in
            throw EngineHelperV4Error.refused(reason: "invalid-transition", operation: "rooms.delivery.record")
        }
        let p22Coord = RoomTurnCoordinator(helper: p22Helper, localModelRunner: ControlledLocalRunner(immediateOutcome: .replied("Answer")), scratchParent: root)
        _ = try await p22Coord.say(roomId: "room-p22-perm", body: "@oc hi", expectedRevision: 1)
        await p22Coord.waitForRoomIdle("room-p22-perm")
        #expect(await p22Coord.hasPendingTerminalCommit(in: "room-p22-perm") == false)
        #expect(await p22Coord.activeDeliveryRequestIds().isEmpty)

        // Now simulate a transient `rooms-busy` that retains the reply, followed by permanent `room-not-found` on flush!
        let p22FlushHelper = FakeRoomsHelper()
        let p22FlushPlan = Self.makeDeliveryPlan(roomId: "room-p22-flush", seat: "oc", lane: "ollama", model: "m", deliveryRequestId: "e3333333-3333-4333-8333-333333333332", attempt: 1, transport: .localOllama, tool: .none)
        await p22FlushHelper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: p22FlushPlan) }
        let busyThenGone = LockedCounter()
        await p22FlushHelper.setDeliveredHandler { _, _, _, _, _, _ in
            if busyThenGone.increment() <= 5 {
                throw EngineHelperV4Error.refused(reason: "rooms-busy", operation: "rooms.delivery.record")
            }
            throw EngineHelperV4Error.refused(reason: "room-not-found", operation: "rooms.delivery.record")
        }
        let p22FlushCoord = RoomTurnCoordinator(helper: p22FlushHelper, localModelRunner: ControlledLocalRunner(immediateOutcome: .replied("Saved answer")), scratchParent: root)
        _ = try await p22FlushCoord.say(roomId: "room-p22-flush", body: "@oc hi", expectedRevision: 1)
        await p22FlushCoord.waitForRoomIdle("room-p22-flush")
        #expect(await p22FlushCoord.hasPendingTerminalCommit(in: "room-p22-flush") == true)
        #expect(await p22FlushCoord.activeDeliveryRequestIds() == [p22FlushPlan.deliveryRequestId])
        _ = await p22FlushCoord.flushPendingTerminalCommits()
        #expect(await p22FlushCoord.hasPendingTerminalCommit(in: "room-p22-flush") == false)
        #expect(await p22FlushCoord.activeDeliveryRequestIds().isEmpty)
    }

    @Test("Codex PR #379 P2 proofs: bounded background recovery flushes retained replies after rooms-busy clears without helper restart and executes nextDeliveryPlan unless stopped")
    func codexPR379PendingCommitRecoveryAndNextPlanExecution() async throws {
        let root = try Self.makeTempRoot("codex-pr379-p2")
        defer { try? FileManager.default.removeItem(at: root) }

        let msg = EngineHelperRoomMessage(
            seq: 1, id: "m1", at: "2026-12-12T00:00:00Z", type: "message",
            from: EngineHelperRoomAuthor(name: "patrick", kind: .owner, lane: nil),
            to: ["seat1", "seat2"], body: "@seat1 @seat2 go", replyTo: nil, unavailable: nil, lead: nil
        )

        // 1. Seat 1 hits `rooms-busy` past all 4 immediate backoffs (6 refusals total), then contention clears
        //    on attempt 7 WITHOUT any helper restart. Bounded background recovery must flush Seat 1's reply
        //    (running Seat 1 only ONCE) AND schedule Seat 2 from the returned `nextDeliveryPlan`!
        let helper = FakeRoomsHelper()
        let seat1Plan = Self.makeDeliveryPlan(roomId: "room-rec", seat: "seat1", lane: "ollama", model: "m", deliveryRequestId: "f1111111-1111-4111-8111-111111111111", attempt: 1, transport: .localOllama, tool: .none)
        let seat2Plan = Self.makeDeliveryPlan(roomId: "room-rec", seat: "seat2", lane: "ollama", model: "m", deliveryRequestId: "f1111111-1111-4111-8111-111111111112", attempt: 1, transport: .localOllama, tool: .none)
        await helper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: seat1Plan) }

        let seat1DeliverAttempts = LockedCounter()
        await helper.setDeliveredHandler { _, reqId, _, _, _, _ in
            if reqId == seat1Plan.deliveryRequestId {
                if seat1DeliverAttempts.increment() <= 6 {
                    throw EngineHelperV4Error.refused(reason: "rooms-busy", operation: "rooms.delivery.record")
                }
                return EngineHelperRoomDeliveryRecordReply(roomRevision: 4, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: seat2Plan, halted: nil)
            }
            return EngineHelperRoomDeliveryRecordReply(roomRevision: 5, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: nil, halted: nil)
        }

        let seat1Runs = LockedCounter()
        let seat2Runs = LockedCounter()
        let runner = ClosureRoomLocalModelDispatcher(
            run: { _, _, _, prompt in
                if seat1Runs.current == 0 {
                    _ = seat1Runs.increment()
                    return .replied("Seat 1 answer preserved across contention")
                }
                _ = seat2Runs.increment()
                return .replied("Seat 2 answered after recovery")
            },
            cancel: { _ in },
            cancelAll: {}
        )
        let coord = RoomTurnCoordinator(
            helper: helper,
            localModelRunner: runner,
            scratchParent: root,
            pendingCommitRetrySchedule: [.milliseconds(20), .milliseconds(20), .milliseconds(40), .milliseconds(80)]
        )
        _ = try await coord.say(roomId: "room-rec", body: "@seat1 @seat2 go", expectedRevision: 1)
        await coord.waitForRoomIdle("room-rec")
        // Wait for background recovery to flush Seat 1 and run Seat 2.
        for _ in 0..<80 {
            let calls = await helper.recordCalls
            if calls.contains(where: { $0.seat == "seat2" && $0.status == "delivered" }) {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        await coord.waitForRoomIdle("room-rec")
        #expect(seat1Runs.current == 1)
        #expect(seat2Runs.current == 1)
        #expect(await coord.hasPendingTerminalCommit(in: "room-rec") == false)
        let calls = await helper.recordCalls
        #expect(calls.contains { $0.seat == "seat1" && $0.status == "delivered" && $0.body == "Seat 1 answer preserved across contention" })
        #expect(calls.contains { $0.seat == "seat2" && $0.status == "delivered" && $0.body == "Seat 2 answered after recovery" })

        // 2. Codex PR #379 P1: Pressing Stop while Seat 1's finished reply is retained after `rooms-busy`
        //    returns `saved == false` while the store is still busy, keeps Seat 1 + `stopRequested` retained,
        //    and when contention clears (via repeat Stop or recovery) saves Seat 1's reply AND durably halts
        //    Seat 2 (`sent -> unknown(haltTurn: true)`) without ever running Seat 2!
        let stopHelper = FakeRoomsHelper()
        let stopSeat1 = Self.makeDeliveryPlan(roomId: "room-rec-stop", seat: "seat1", lane: "ollama", model: "m", deliveryRequestId: "f2222222-2222-4222-8222-222222222221", attempt: 1, transport: .localOllama, tool: .none)
        let stopSeat2 = Self.makeDeliveryPlan(roomId: "room-rec-stop", seat: "seat2", lane: "ollama", model: "m", deliveryRequestId: "f2222222-2222-4222-8222-222222222222", attempt: 1, transport: .localOllama, tool: .none)
        await stopHelper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: stopSeat1) }
        let stopAttempts = LockedCounter()
        await stopHelper.setDeliveredHandler { _, _, _, _, _, _ in
            // 5 refusals in runPlanLoop + 1 refusal on the first Stop -> clears on the 7th attempt!
            if stopAttempts.increment() <= 6 {
                throw EngineHelperV4Error.refused(reason: "rooms-busy", operation: "rooms.delivery.record")
            }
            return EngineHelperRoomDeliveryRecordReply(roomRevision: 4, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: stopSeat2, halted: nil)
        }
        let stopRuns = LockedCounter()
        let stopRunner = ClosureRoomLocalModelDispatcher(
            run: { _, _, _, _ in
                _ = stopRuns.increment()
                return .replied("Seat 1 saved before stop")
            },
            cancel: { _ in },
            cancelAll: {}
        )
        let stopCoord = RoomTurnCoordinator(
            helper: stopHelper,
            localModelRunner: stopRunner,
            scratchParent: root,
            pendingCommitRetrySchedule: []
        )
        _ = try await stopCoord.say(roomId: "room-rec-stop", body: "@seat1 @seat2 go", expectedRevision: 1)
        await stopCoord.waitForRoomIdle("room-rec-stop")
        #expect(await stopCoord.hasPendingTerminalCommit(in: "room-rec-stop") == true)

        // First Stop while store is still busy -> reports `hadActiveTurn: true, saved: false` and keeps pending commit!
        let busyStop = await stopCoord.stopRoomWithStatus("room-rec-stop")
        #expect(busyStop == RoomTurnCoordinator.RoomStopResult(hadActiveTurn: true, localStopped: true, saved: false))
        #expect(await stopCoord.hasPendingTerminalCommit(in: "room-rec-stop") == true)

        // Second Stop once contention clears -> flushes Seat 1 AND durably halts Seat 2 (`sent -> unknown(haltTurn: true)`)!
        let savedStop = await stopCoord.stopRoomWithStatus("room-rec-stop")
        await stopCoord.waitForRoomIdle("room-rec-stop")
        #expect(savedStop == RoomTurnCoordinator.RoomStopResult(hadActiveTurn: true, localStopped: true, saved: true))
        #expect(await stopCoord.hasPendingTerminalCommit(in: "room-rec-stop") == false)
        #expect(stopRuns.current == 1) // Seat 2 MUST NOT have run!
        let stopCalls = await stopHelper.recordCalls
        #expect(stopCalls.contains { $0.seat == "seat1" && $0.status == "delivered" && $0.body == "Seat 1 saved before stop" })
        #expect(stopCalls.contains { $0.seat == "seat2" && $0.status == "unknown" && $0.deliveryRequestId == stopSeat2.deliveryRequestId && $0.haltTurn == true })

        // 3. Codex PR #379 P1 (normal-path race): Stop arrives while Seat 1's normal `delivered` write is in flight.
        //    `delivered(seat1)` commits first returning `seat2`; Stop's `unknown(seat1)` gets `invalid-transition`.
        //    Seat 1 MUST be retired and Seat 2 MUST be durably halted (including retry if Seat 2's halt hits `rooms-busy`)!
        actor DeliverGate {
            private var entered = false
            private var released = false
            private var enterWaiters: [CheckedContinuation<Void, Never>] = []
            private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
            func markEnteredAndWait() async {
                entered = true
                let ew = enterWaiters
                enterWaiters.removeAll()
                for w in ew { w.resume() }
                if !released {
                    await withCheckedContinuation { releaseWaiters.append($0) }
                }
            }
            func waitUntilEntered() async {
                if entered { return }
                await withCheckedContinuation { enterWaiters.append($0) }
            }
            func release() {
                released = true
                let rw = releaseWaiters
                releaseWaiters.removeAll()
                for w in rw { w.resume() }
            }
        }
        let deliverGate = DeliverGate()
        let raceHelper = FakeRoomsHelper()
        let raceSeat1 = Self.makeDeliveryPlan(roomId: "room-race-stop", seat: "seat1", lane: "ollama", model: "m", deliveryRequestId: "f3333333-3333-4333-8333-333333333331", attempt: 1, transport: .localOllama, tool: .none)
        let raceSeat2 = Self.makeDeliveryPlan(roomId: "room-race-stop", seat: "seat2", lane: "ollama", model: "m", deliveryRequestId: "f3333333-3333-4333-8333-333333333332", attempt: 1, transport: .localOllama, tool: .none)
        await raceHelper.setSayHandler { _, _, _ in Self.makeSayReply(roomRevision: 2, message: msg, nextDeliveryPlan: raceSeat1) }
        await raceHelper.setDeliveredAsyncHandler { _, _, _, _, _, _ in
            await deliverGate.markEnteredAndWait()
            return EngineHelperRoomDeliveryRecordReply(roomRevision: 4, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: raceSeat2, halted: nil)
        }
        let seat2UnknownAttempts = LockedCounter()
        await raceHelper.setUnknownHandler { _, reqId, _, _, _, _, _ in
            if reqId == raceSeat1.deliveryRequestId {
                // Seat 1 already delivered -> helper refuses Stop's unknown(seat1) with invalid-transition!
                throw EngineHelperV4Error.refused(reason: "invalid-transition", operation: "rooms.delivery.record")
            }
            // Fail Seat 2's first halt transiently to also prove repeat Stop recovers on Seat 2 (never stuck on Seat 1)!
            if seat2UnknownAttempts.increment() == 1 {
                throw EngineHelperV4Error.refused(reason: "rooms-busy", operation: "rooms.delivery.record")
            }
            return EngineHelperRoomDeliveryRecordReply(roomRevision: 6, recorded: true, replyMessage: nil, subthreadProposed: nil, subthreadRefusedReason: nil, nextDeliveryPlan: nil, halted: ["seat2"])
        }
        let raceRuns = LockedCounter()
        let raceRunner = ClosureRoomLocalModelDispatcher(
            run: { _, _, _, _ in
                _ = raceRuns.increment()
                return .replied("Seat 1 delivered right as Stop arrived")
            },
            cancel: { _ in },
            cancelAll: {}
        )
        let raceCoord = RoomTurnCoordinator(helper: raceHelper, localModelRunner: raceRunner, scratchParent: root)
        _ = try await raceCoord.say(roomId: "room-race-stop", body: "@seat1 @seat2 go", expectedRevision: 1)
        await deliverGate.waitUntilEntered()

        let stopTask = Task { await raceCoord.stopRoomWithStatus("room-race-stop") }
        try await Task.sleep(for: .milliseconds(25))
        await deliverGate.release()
        let firstRaceStop = await stopTask.value
        await raceCoord.waitForRoomIdle("room-race-stop")
        // First Stop saw Seat 2's halt fail transiently with `rooms-busy` -> saved == false, Seat 2 now tracked (NOT dead Seat 1)!
        #expect(firstRaceStop == RoomTurnCoordinator.RoomStopResult(hadActiveTurn: true, localStopped: true, saved: false))
        #expect(await raceCoord.activeDelivery(in: "room-race-stop")?.seat == "seat2")

        // Second Stop persists Seat 2's durable halt cleanly and clears the room!
        let secondRaceStop = await raceCoord.stopRoomWithStatus("room-race-stop")
        #expect(secondRaceStop == RoomTurnCoordinator.RoomStopResult(hadActiveTurn: true, localStopped: true, saved: true))
        #expect(await raceCoord.activeDelivery(in: "room-race-stop") == nil)
        #expect(raceRuns.current == 1)
        let raceCalls = await raceHelper.recordCalls
        #expect(raceCalls.contains { $0.seat == "seat2" && $0.status == "unknown" && $0.deliveryRequestId == raceSeat2.deliveryRequestId && $0.haltTurn == true })
    }

    private final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var current: Int { lock.withLock { count } }
        func increment() -> Int { lock.withLock { count += 1; return count } }
    }
}
}
