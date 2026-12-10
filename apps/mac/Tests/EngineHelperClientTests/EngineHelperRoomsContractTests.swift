import CryptoKit
import Foundation
@testable import EngineHelperClient
import ParticipantSupervisorCore
import Testing

// Contract v4 Swift types, codec, 50 pinned shared vectors, EngineHelperRoomsClient
// actor round-trips, and EngineHelperRoomsSettings fail-closed guards
// (docs/plans/engine-join-rooms.md, docs/engine-helper-contract-v4.md,
// docs/engine-helper-v4.json). Invented data only; never touches real ~/.tca,
// real ~/.dpi, or real Keychain.

private enum CasesV4 {
    static let docsURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../../../docs/engine-helper-v4.json")
        .standardizedFileURL

    static var data: Data { try! Data(contentsOf: docsURL) }

    static var root: [String: Any] {
        try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    static var all: [[String: Any]] {
        root["cases"] as! [[String: Any]]
    }

    static var mustNotAppear: [String] {
        root["mustNotAppear"] as! [String]
    }

    static func expectData(_ entry: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: entry["expect"]!)
    }

    static func sendObject(_ entry: [String: Any]) -> [String: Any]? {
        guard let sendStr = entry["send"] as? String,
              let raw = sendStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            return nil
        }
        return obj
    }
}

private final class RecordingV4Transport: EngineHelperV3Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [Data]
    private(set) var recordedRequests: [(request: [String: Any], timeout: Duration)] = []

    init(replies: [Data]) {
        self.replies = replies
    }

    func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data {
        let trimmed = requestLine.last == 0x0A ? Data(requestLine.dropLast()) : requestLine
        let reqObj = try JSONSerialization.jsonObject(with: trimmed) as! [String: Any]
        let reqId = reqObj["requestId"] as! String

        let rawReply: Data = lock.withLock {
            recordedRequests.append((reqObj, timeout))
            return replies.removeFirst()
        }
        if var replyObj = try? JSONSerialization.jsonObject(with: rawReply) as? [String: Any] {
            if replyObj["requestId"] != nil {
                replyObj["requestId"] = reqId
            }
            return try JSONSerialization.data(withJSONObject: replyObj)
        }
        return rawReply
    }
}

private func makeRoomsTestDir(prefix: String = "eh-v4-test-") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite("Engine helper client v4: contract types, codec, 50 pinned vectors, and rooms settings guards")
struct EngineHelperRoomsContractTests {
    @Test("docs/engine-helper-v4.json matches pinned SHA-256, has 50 cases, and operation sets partition cleanly")
    func pinnedSHA256AndOperationCounts() {
        let digest = SHA256.hash(data: CasesV4.data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        #expect(hex == EngineHelperContractV4.pinnedVectorsSHA256)
        #expect(CasesV4.all.count == 50)
        #expect(EngineHelperContractV4.operations.count == 53)
        #expect(EngineHelperContractV4.roomsOperations.count == 16)
        #expect(EngineHelperContractV4.webViewAllowedRoomsOperations.isDisjoint(with: EngineHelperContractV4.nativeOnlyRoomsOperations))
        let union = EngineHelperContractV4.webViewAllowedRoomsOperations.union(EngineHelperContractV4.nativeOnlyRoomsOperations)
        #expect(union == Set(EngineHelperContractV4.roomsOperations))
        #expect(EngineHelperRefusalReasonV4.allCases.count == 35)
        for reason in EngineHelperRefusalReasonV4.allCases {
            #expect(!reason.plainWords.isEmpty, "missing plainWords for \(reason.rawValue)")
        }
    }

    @Test("All 50 shared Contract v4 cases decode cleanly with zero MUST-NOT-APPEAR leaks")
    func allFiftyCasesDecode() throws {
        var okCount = 0
        var refusedCount = 0
        var sawBuildDeferredRefusal = false
        var sawUnconfirmedSubthreadRefusal = false
        var sawReplyTooLongRefusal = false
        var sawImportLegacyTestRefusal = false
        var sawListNextCursor = false
        var sawGetNextAfterSeq = false
        var sawSubthreadProposalBrief = false
        var sawLocalOllamaTransport = false
        var firstLocJobId: String?
        var retryLocJobId: String?
        var firstLocReqId: String?
        var retryLocReqId: String?

        for entry in CasesV4.all {
            let name = entry["name"] as! String
            let replyBytes = CasesV4.expectData(entry)
            let replyText = String(decoding: replyBytes, as: UTF8.self)
            for forbidden in CasesV4.mustNotAppear {
                #expect(!replyText.contains(forbidden), "leaked sentinel \(forbidden) in \(name)")
            }

            let expectObj = entry["expect"] as! [String: Any]
            let outcome = expectObj["outcome"] as! String

            guard let sendObj = CasesV4.sendObject(entry) else {
                let head = try JSONDecoder().decode(EngineHelperReplyHead.self, from: replyBytes)
                #expect(head.v == 4 && head.requestId == nil && head.operation == nil && head.outcome == "refused", "\(name)")
                #expect(head.reason == "malformed-envelope", "\(name)")
                refusedCount += 1
                continue
            }

            let id = sendObj["requestId"] as! String
            let op = sendObj["operation"] as! String

            if outcome == "refused" {
                let expectedReason = expectObj["reason"] as! String
                let result = EngineHelperCodecV4.head(replyBytes, id: id, operation: op)
                #expect(EngineHelperRefusalReasonV4(rawValue: expectedReason) != nil, "unknown refusal \(expectedReason) in \(name)")
                guard case .failure(.helper(.refused(let got))) = result else {
                    Issue.record("expected .refused(\(expectedReason)) in \(name), got \(result)")
                    continue
                }
                #expect(got == expectedReason, "\(name)")
                if got == "build-deferred-slice-6" { sawBuildDeferredRefusal = true }
                if got == "reply-too-long" { sawReplyTooLongRefusal = true }
                if op == "rooms.say", got == "rule-refused" { sawUnconfirmedSubthreadRefusal = true }
                if op == "rooms.importLegacy", got == "rule-refused" { sawImportLegacyTestRefusal = true }
                refusedCount += 1
                continue
            }

            okCount += 1
            switch op {
            case "hello":
                let hello = try EngineHelperCodecV4.decode(EngineHelperHelloV4.self, replyBytes, id: id, operation: op).get()
                #expect(hello.contractVersion == 4 && hello.operations == EngineHelperContractV4.operations, "\(name)")
            case "runs.list":
                let list = try EngineHelperCodecV4.decode(EngineHelperRunList.self, replyBytes, id: id, operation: op).get()
                #expect(list.runs.count == 1 && list.runs[0].runId == "invented-v4-run-1", "\(name)")
            case "bye":
                _ = try EngineHelperCodecV4.decode(EngineHelperByeReply.self, replyBytes, id: id, operation: op).get()
            case "rooms.list":
                let list = try EngineHelperCodecV4.decode(EngineHelperRoomsListReply.self, replyBytes, id: id, operation: op).get()
                if list.truncated && list.nextCursor != nil { sawListNextCursor = true }
            case "rooms.get":
                let room = try EngineHelperCodecV4.decode(EngineHelperRoomGetReply.self, replyBytes, id: id, operation: op).get()
                #expect(!room.events.isEmpty, "\(name)")
                if room.truncated && room.nextAfterSeq != nil { sawGetNextAfterSeq = true }
            case "rooms.say":
                let say = try EngineHelperCodecV4.decode(EngineHelperRoomSayReply.self, replyBytes, id: id, operation: op).get()
                if let plan = say.nextDeliveryPlan, plan.seat == "loc" {
                    #expect(plan.attempt == 1 && plan.fencePlan.transport == .localOllama && plan.fencePlan.needsIsolatedReadOnlyDir, "\(name)")
                    sawLocalOllamaTransport = true
                    firstLocJobId = plan.jobId
                    firstLocReqId = plan.deliveryRequestId
                }
            case "rooms.delivery.record":
                let rec = try EngineHelperCodecV4.decode(EngineHelperRoomDeliveryRecordReply.self, replyBytes, id: id, operation: op).get()
                #expect(rec.recorded, "\(name)")
            case "rooms.delivery.retry":
                let retry = try EngineHelperCodecV4.decode(EngineHelperRoomDeliveryRetryReply.self, replyBytes, id: id, operation: op).get()
                #expect(retry.nextDeliveryPlan.attempt == 2, "\(name)")
                retryLocJobId = retry.nextDeliveryPlan.jobId
                retryLocReqId = retry.nextDeliveryPlan.deliveryRequestId
            case "rooms.resume":
                let resumed = try EngineHelperCodecV4.decode(EngineHelperRoomResumeReply.self, replyBytes, id: id, operation: op).get()
                #expect(resumed.nextDeliveryPlan == nil, "rooms.resume must never auto-resend dangling deliveries")
            case "rooms.create":
                let created = try EngineHelperCodecV4.decode(EngineHelperRoomCreateReply.self, replyBytes, id: id, operation: op).get()
                #expect(created.roomRevision == 1, "\(name)")
            case "rooms.member.add":
                let added = try EngineHelperCodecV4.decode(EngineHelperRoomMemberAddReply.self, replyBytes, id: id, operation: op).get()
                #expect(added.members.count >= 2, "\(name)")
            case "rooms.member.remove":
                let removed = try EngineHelperCodecV4.decode(EngineHelperRoomMemberRemoveReply.self, replyBytes, id: id, operation: op).get()
                #expect(removed.roomRevision >= 2, "\(name)")
            case "rooms.attach":
                _ = try EngineHelperCodecV4.decode(EngineHelperRoomAttachReply.self, replyBytes, id: id, operation: op).get()
            case "rooms.readFirst.set":
                let rf = try EngineHelperCodecV4.decode(EngineHelperRoomReadFirstReply.self, replyBytes, id: id, operation: op).get()
                #expect(!rf.readFirst.isEmpty, "\(name)")
            case "rooms.label.set":
                let lbl = try EngineHelperCodecV4.decode(EngineHelperRoomLabelReply.self, replyBytes, id: id, operation: op).get()
                #expect(!lbl.domains.isEmpty, "\(name)")
            case "rooms.nest.set":
                let nest = try EngineHelperCodecV4.decode(EngineHelperRoomNestReply.self, replyBytes, id: id, operation: op).get()
                #expect(nest.parent == "fit", "\(name)")
            case "rooms.lead.set":
                let lead = try EngineHelperCodecV4.decode(EngineHelperRoomLeadReply.self, replyBytes, id: id, operation: op).get()
                #expect(lead.lead == "oc", "\(name)")
            case "rooms.subthread.decide":
                let dec = try EngineHelperCodecV4.decode(EngineHelperRoomSubthreadDecideReply.self, replyBytes, id: id, operation: op).get()
                if let plan = dec.nextDeliveryPlan, plan.prompt.contains("Verify notarization flow.") {
                    sawSubthreadProposalBrief = true
                }
            default:
                Issue.record("Unhandled ok operation \(op) in case \(name)")
            }
        }

        #expect(okCount + refusedCount == 50)
        #expect(okCount == 37 && refusedCount == 13)
        #expect(sawBuildDeferredRefusal)
        #expect(sawUnconfirmedSubthreadRefusal)
        #expect(sawReplyTooLongRefusal)
        #expect(sawImportLegacyTestRefusal)
        #expect(sawListNextCursor)
        #expect(sawGetNextAfterSeq)
        #expect(sawSubthreadProposalBrief)
        #expect(sawLocalOllamaTransport)
        // F2: retry keeps deliveryRequestId stable while getting a fresh per-attempt jobId
        #expect(firstLocReqId != nil && firstLocReqId == retryLocReqId)
        #expect(firstLocJobId != nil && retryLocJobId != nil && firstLocJobId != retryLocJobId)
    }

    @Test("EngineHelperRoomsClient encodes v4 payloads, tiered timeouts, and optional F3/F4/F6 fields accurately")
    func clientRoundTripAndEncodings() async throws {
        let helloReady = CasesV4.all.first { ($0["name"] as? String) == "hello reports rooms ready after first room created" }!
        let sayCase = CasesV4.all.first { ($0["name"] as? String) == "rooms.say on ops plans folderless local turn" }!
        let sentCase = CasesV4.all.first { ($0["name"] as? String) == "rooms.delivery.record marks @oc sent" }!
        let resumeCase = CasesV4.all.first { ($0["name"] as? String) == "rooms.resume on missing store returns empty with zero writes" }!
        let attachNullCase = CasesV4.all.first { ($0["name"] as? String) == "rooms.attach clears room folder on ops" }!

        let transport = RecordingV4Transport(replies: [
            CasesV4.expectData(helloReady),
            CasesV4.expectData(sayCase),
            CasesV4.expectData(sentCase),
            CasesV4.expectData(sentCase),
            CasesV4.expectData(resumeCase),
            CasesV4.expectData(attachNullCase),
        ])
        let client = EngineHelperRoomsClient(transport: transport)

        let hs = try await client.handshake()
        guard case .ready(let hello) = hs else {
            Issue.record("expected .ready handshake, got \(hs)")
            return
        }
        #expect(hello.rooms == .ready && hello.contractVersion == 4)

        let said = try await client.sayInRoom(roomId: "ops", body: "@loc summarize status", expectedRevision: 5)
        let plan = try #require(said.nextDeliveryPlan)
        #expect(plan.fencePlan.transport == .localOllama)

        _ = try await client.recordRoomDeliverySent(
            roomId: "ops",
            deliveryRequestId: plan.deliveryRequestId,
            messageSeq: plan.messageSeq,
            seat: "loc",
            planRevision: plan.roomRevision,
            attempt: 1
        )
        _ = try await client.recordRoomDeliveryUnknown(
            roomId: "ops",
            deliveryRequestId: plan.deliveryRequestId,
            messageSeq: plan.messageSeq,
            seat: "loc",
            error: "stopped-by-owner",
            attempt: 1,
            haltTurn: true
        )
        _ = try await client.resumeRooms(roomId: "ops", activeDeliveryRequestIds: [plan.deliveryRequestId])
        _ = try await client.attachRoomFolder(roomId: "ops", expectedRevision: 2, folder: nil)

        #expect(transport.recordedRequests.count == 6)
        // All rooms.* operations use the 5s fast timeout; snapshot ops still get 60s.
        for rec in transport.recordedRequests {
            #expect(rec.request["v"] as? Int == 4)
            #expect(rec.timeout == EngineHelperContractV4.defaultTimeout)
        }
        #expect(EngineHelperContractV4.timeout(for: "fence.snapshots.undo") == EngineHelperContractV4.filesystemTimeout)
        #expect(EngineHelperContractV4.timeout(for: "rooms.say") == EngineHelperContractV4.defaultTimeout)

        let sentPayload = transport.recordedRequests[2].request["payload"] as! [String: Any]
        #expect(sentPayload["planRevision"] as? Int == plan.roomRevision)
        #expect(sentPayload["attempt"] as? Int == 1)

        let unknownPayload = transport.recordedRequests[3].request["payload"] as! [String: Any]
        #expect(unknownPayload["status"] as? String == "unknown")
        #expect(unknownPayload["haltTurn"] as? Bool == true)
        #expect(unknownPayload["attempt"] as? Int == 1)

        let resumePayload = transport.recordedRequests[4].request["payload"] as! [String: Any]
        #expect((resumePayload["activeDeliveryRequestIds"] as? [String]) == [plan.deliveryRequestId])

        let attachPayload = transport.recordedRequests[5].request["payload"] as! [String: Any]
        #expect(attachPayload["folder"] is NSNull)
    }

    @Test("EngineHelperRoomsClient detects contract version mismatch and rejects writable fence plans")
    func versionMismatchAndCodecInvariants() async throws {
        let v3Reply: [String: Any] = [
            "v": 3,
            "requestId": "req-1",
            "operation": "hello",
            "outcome": "refused",
            "reason": "unsupported-version",
        ]
        let transport = RecordingV4Transport(replies: [try JSONSerialization.data(withJSONObject: v3Reply)])
        let client = EngineHelperRoomsClient(transport: transport)
        let hs = try await client.handshake()
        #expect(hs == .versionMismatch(seen: 3))

        // Codec MUST reject any delivery plan claiming writable: true (Slice 5 is strictly read-only).
        let sayCase = CasesV4.all.first { ($0["name"] as? String) == "rooms.say on ops plans folderless local turn" }!
        var tampered = sayCase["expect"] as! [String: Any]
        var plan = tampered["nextDeliveryPlan"] as! [String: Any]
        var fence = plan["fencePlan"] as! [String: Any]
        fence["writable"] = true
        plan["fencePlan"] = fence
        tampered["nextDeliveryPlan"] = plan
        let badBytes = try JSONSerialization.data(withJSONObject: tampered)
        let decoded = EngineHelperCodecV4.decode(
            EngineHelperRoomSayReply.self,
            badBytes,
            id: tampered["requestId"] as! String,
            operation: "rooms.say"
        )
        guard case .failure(.helper(.badReply)) = decoded else {
            Issue.record("expected .badReply for writable: true delivery plan, got \(decoded)")
            return
        }

        // Codec MUST reject fencePlan.network == "on" (Slice 5 permits only "none" or "proxy").
        var tamperedNet = sayCase["expect"] as! [String: Any]
        var planNet = tamperedNet["nextDeliveryPlan"] as! [String: Any]
        var fenceNet = planNet["fencePlan"] as! [String: Any]
        fenceNet["network"] = "on"
        planNet["fencePlan"] = fenceNet
        tamperedNet["nextDeliveryPlan"] = planNet
        let badNetBytes = try JSONSerialization.data(withJSONObject: tamperedNet)
        let decodedNet = EngineHelperCodecV4.decode(
            EngineHelperRoomSayReply.self,
            badNetBytes,
            id: tamperedNet["requestId"] as! String,
            operation: "rooms.say"
        )
        guard case .failure(.helper(.badReply)) = decodedNet else {
            Issue.record("expected .badReply for network: on delivery plan, got \(decodedNet)")
            return
        }

        // Codec MUST enforce cumulative v2 memory invariants (vaultStatus: missing requires empty collections).
        let badOverview: [String: Any] = [
            "v": 4,
            "requestId": "req-mem",
            "operation": "memory.overview",
            "outcome": "ok",
            "vaultStatus": "missing",
            "spaces": [["id": "p", "name": "Personal", "kind": "personal"]],
            "projects": [],
            "counts": ["memories": 0, "inbox": 0, "trash": 0, "records": 0],
        ]
        let badOverviewBytes = try JSONSerialization.data(withJSONObject: badOverview)
        guard case .failure(.helper(.badReply)) = EngineHelperCodecV4.decode(
            EngineHelperMemoryOverview.self,
            badOverviewBytes,
            id: "req-mem",
            operation: "memory.overview"
        ) else {
            Issue.record("expected .badReply for missing vault with non-empty spaces")
            return
        }

        // Hex64 accepts uppercase A-F (matching CodecV3) and requestId enforces UTF-16 length <= 128.
        #expect(EngineHelperCodecV4.isValidHex64(String(repeating: "A", count: 64)))
        #expect(EngineHelperCodecV4.requestLine(id: String(repeating: "😀", count: 65), operation: "hello", payload: [:]) == nil)
        #expect(EngineHelperCodecV4.requestLine(id: String(repeating: "😀", count: 64), operation: "hello", payload: [:]) != nil)
    }

    @Test("EngineHelperRoomEvent decodes polymorphic to ([String] on message, String on delivery and delivery-retry)")
    func polymorphicRoomEventDecoding() throws {
        let reply: [String: Any] = [
            "v": 4,
            "requestId": "req-events",
            "operation": "rooms.get",
            "outcome": "ok",
            "roomId": "ops",
            "roomRevision": 4,
            "title": "Ops",
            "agentsMayAddress": false,
            "turnBudget": 3,
            "turnsUsed": 1,
            "lead": "oc",
            "domains": [],
            "readFirst": [],
            "members": [
                ["name": "owner", "kind": "owner"],
                ["name": "oc", "kind": "lane", "lane": "claude"],
            ],
            "pendingDeliveries": [],
            "unknownDeliveries": [],
            "pendingSubthreads": [],
            "events": [
                [
                    "seq": 1,
                    "id": "e1",
                    "at": "2026-12-10T00:00:00.000Z",
                    "type": "message",
                    "from": ["name": "owner", "kind": "owner"],
                    "to": ["oc", "loc"],
                    "body": "@oc @loc status",
                ],
                [
                    "seq": 2,
                    "id": "e2",
                    "at": "2026-12-10T00:00:01.000Z",
                    "type": "delivery",
                    "message": 1,
                    "to": "oc",
                    "status": "sent",
                    "requestId": "dr-1",
                ],
                [
                    "seq": 3,
                    "id": "e3",
                    "at": "2026-12-10T00:00:02.000Z",
                    "type": "delivery-retry",
                    "message": 1,
                    "to": "oc",
                    "requestId": "dr-1",
                ],
            ],
            "truncated": false,
        ]
        let bytes = try JSONSerialization.data(withJSONObject: reply)
        let decoded = EngineHelperCodecV4.decode(EngineHelperRoomGetReply.self, bytes, id: "req-events", operation: "rooms.get")
        guard case .success(let room) = decoded else {
            Issue.record("expected rooms.get with delivery + delivery-retry events to decode, got \(decoded)")
            return
        }
        #expect(room.events.count == 3)
        #expect(room.events[0].to == ["oc", "loc"])
        #expect(room.events[1].type == "delivery" && room.events[1].to == ["oc"] && room.events[1].requestId == "dr-1")
        #expect(room.events[2].type == "delivery-retry" && room.events[2].to == ["oc"] && room.events[2].message == 1)

        // Malformed numeric `to` must still fail closed.
        var badReply = reply
        badReply["events"] = [
            [
                "seq": 2,
                "id": "e2",
                "at": "2026-12-10T00:00:01.000Z",
                "type": "delivery",
                "message": 1,
                "to": 42,
                "status": "sent",
                "requestId": "dr-1",
            ],
        ]
        let badBytes = try JSONSerialization.data(withJSONObject: badReply)
        guard case .failure(.helper(.badReply)) = EngineHelperCodecV4.decode(
            EngineHelperRoomGetReply.self,
            badBytes,
            id: "req-events",
            operation: "rooms.get"
        ) else {
            Issue.record("expected malformed numeric `to` to fail decoding")
            return
        }
    }

    @Test("EngineHelperV4Error.plainWords maps all 9 new v4 refusals and EngineHelperRoomsClient covers cumulative v3 ops")
    func v4ErrorsAndCumulativeOps() async throws {
        let newV4Reasons: [EngineHelperRefusalReasonV4] = [
            .roomsMissing, .roomsLocked, .roomsUnreadable, .roomsBusy,
            .roomNotFound, .roomExists, .buildDeferredSlice6, .replyTooLong, .invalidTransition,
        ]
        for reason in newV4Reasons {
            let err = EngineHelperV4Error.helper(.refused(reason.rawValue))
            #expect(err.plainWords == reason.plainWords)
            #expect(err.plainWords != "The engine refused that request.")
        }

        // Verify cumulative v3 ops on EngineHelperRoomsClient send v: 4 with proper timeouts and throw EngineHelperV4Error.
        let pruneReply: [String: Any] = [
            "v": 4, "requestId": "req-1", "operation": "fence.snapshots.prune", "outcome": "ok",
            "removed": [], "removedCount": 0, "kept": 0, "truncated": false,
        ]
        let keysReply: [String: Any] = [
            "v": 4, "requestId": "req-2", "operation": "fence.keys.list", "outcome": "ok",
            "jobId": "job-1", "keys": [],
        ]
        let refusedReply: [String: Any] = [
            "v": 4, "requestId": "req-3", "operation": "rooms.say", "outcome": "refused",
            "reason": "build-deferred-slice-6",
        ]
        let transport = RecordingV4Transport(replies: [
            try JSONSerialization.data(withJSONObject: pruneReply),
            try JSONSerialization.data(withJSONObject: keysReply),
            try JSONSerialization.data(withJSONObject: refusedReply),
        ])
        let client = EngineHelperRoomsClient(transport: transport)

        let pruned = try await client.pruneSnapshots(retentionDays: 14)
        #expect(pruned.removed.isEmpty && pruned.kept == 0)
        let keys = try await client.listJobKeys(jobId: "job-1")
        #expect(keys.jobId == "job-1" && keys.keys.isEmpty)

        do {
            _ = try await client.sayInRoom(roomId: "ops", body: "build this", expectedRevision: 1)
            Issue.record("expected EngineHelperV4Error refusal for build-deferred-slice-6")
        } catch let error as EngineHelperV4Error {
            #expect(error == .helper(.refused("build-deferred-slice-6")))
            #expect(error.plainWords == EngineHelperRefusalReasonV4.buildDeferredSlice6.plainWords)
        }

        #expect(transport.recordedRequests.count == 3)
        #expect(transport.recordedRequests[0].request["v"] as? Int == 4)
        #expect(transport.recordedRequests[0].timeout == EngineHelperContractV4.filesystemTimeout)
        #expect(transport.recordedRequests[1].timeout == EngineHelperContractV4.defaultTimeout)
    }

    @Test("EngineHelperRoomsSettings enforces Test isolation, cumulative v4 startup, disjoint folders, and readFirst rules")
    func roomsSettingsGuards() throws {
        let root = try makeRoomsTestDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("fake-home", isDirectory: true)
        let realTca = fakeHome.appendingPathComponent(".tca", isDirectory: true)
        let realDpi = fakeHome.appendingPathComponent(".dpi", isDirectory: true)
        let sshDir = fakeHome.appendingPathComponent(".ssh", isDirectory: true)
        let roomsDir = root.appendingPathComponent("test-rooms", isDirectory: true)
        let vaultDir = root.appendingPathComponent("test-vault", isDirectory: true)
        let memDb = root.appendingPathComponent("test-memory.db").path
        let decDir = root.appendingPathComponent("test-decisions", isDirectory: true)
        let decStore = root.appendingPathComponent("test-decisions-store.json").path
        let snapDir = root.appendingPathComponent("test-snaps", isDirectory: true)
        let logbook = root.appendingPathComponent("test-trace.db").path
        let projA = root.appendingPathComponent("proj-a", isDirectory: true)
        let projB = root.appendingPathComponent("proj-b", isDirectory: true)
        let nestedInA = projA.appendingPathComponent("nested-private", isDirectory: true)

        for d in [fakeHome, realTca, realDpi, sshDir, roomsDir, vaultDir, decDir, snapDir, projA, projB, nestedInA] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }

        // Unset roomsDir returns .notSet so existing v1/v2/v3 startup is preserved (F7),
        // while still rejecting invalid Test-mode key settings even when roomsDir is empty.
        let unset = EngineHelperRoomsSettings(roomsDir: "")
        #expect(unset.refusal(home: fakeHome.path) == .notSet)
        #expect(unset.validateCumulativeV4Startup(memorySettings: nil, fenceSettings: nil, home: fakeHome.path) == .notSet)
        #expect(EngineHelperRoomsSettings(roomsDir: "", roomsKeyServiceName: "convo-core.rooms-key")
            .validateCumulativeV4Startup(memorySettings: nil, fenceSettings: nil, home: fakeHome.path) == .refusedInvalidTestKeyService)

        // Half-configured v4 (roomsDir set without memory/fence settings) fails closed instead of silently downgrading.
        let valid = EngineHelperRoomsSettings(roomsDir: roomsDir.path)
        #expect(valid.validateCumulativeV4Startup(memorySettings: nil, fenceSettings: nil, home: fakeHome.path) == .halfConfiguredV4)

        let memSettings = EngineHelperMemorySettings(vaultDir: vaultDir.path, memoryDbPath: memDb, keysMode: .testKeychain)
        let fenceSettings = EngineHelperFenceSettings(
            decisionsDir: decDir.path,
            decisionsStorePath: decStore,
            snapshotsDir: snapDir.path,
            keysMode: .testKeychain
        )
        #expect(valid.validateCumulativeV4Startup(
            memorySettings: memSettings,
            fenceSettings: fenceSettings,
            logbookPath: logbook,
            home: fakeHome.path
        ) == nil)

        // requiredProtectedStorePaths includes --rooms-dir AND SQLite/journal sidecars.
        let protected = try #require(valid.requiredProtectedStorePaths(otherProtectedStorePaths: [logbook, memDb, decStore]))
        #expect(protected.contains { $0.hasSuffix("/test-rooms") })
        #expect(protected.contains { $0.hasSuffix("/test-memory.db-wal") })
        #expect(protected.contains { $0.hasSuffix("/test-decisions-store.json.journal.json") })

        // Real Keychain mode & non-.test service refused in Test mode.
        #expect(EngineHelperRoomsSettings(roomsDir: roomsDir.path, keysMode: .keychain).refusal(home: fakeHome.path) == .refusedRealKeyMode)
        #expect(EngineHelperRoomsSettings(roomsDir: roomsDir.path, roomsKeyServiceName: "convo-core.rooms-key").refusal(home: fakeHome.path) == .refusedInvalidTestKeyService)

        // Real ~/.tca and ~/.dpi refused in Test mode (including symlinked ~/.dpi target).
        #expect(EngineHelperRoomsSettings(roomsDir: realTca.appendingPathComponent("rooms").path).refusal(home: fakeHome.path) == .refusedRealTcaPath)
        #expect(EngineHelperRoomsSettings(roomsDir: realDpi.appendingPathComponent("tca-rooms").path).refusal(home: fakeHome.path) == .refusedRealDpiPath)

        // Leaf symlink refused.
        let symRooms = root.appendingPathComponent("sym-rooms").path
        try FileManager.default.createSymbolicLink(atPath: symRooms, withDestinationPath: roomsDir.path)
        #expect(EngineHelperRoomsSettings(roomsDir: symRooms).refusal(home: fakeHome.path) == .refusedSymlinkStore)

        // Broad roots (including trailing slash), cloud-synced folders, protected home dirs, and sibling store overlap refused.
        #expect(EngineHelperRoomsSettings.isBroadRoot("/private/tmp/", canonicalHome: fakeHome.path))
        #expect(EngineHelperRoomsSettings(roomsDir: "/").refusal(home: fakeHome.path) == .refusedBroadRoomsRoot)
        #expect(EngineHelperRoomsSettings(roomsDir: "/private/tmp").refusal(home: fakeHome.path) == .refusedBroadRoomsRoot)
        #expect(EngineHelperRoomsSettings(roomsDir: fakeHome.path).refusal(home: fakeHome.path) == .refusedBroadRoomsRoot)
        #expect(EngineHelperRoomsSettings(roomsDir: fakeHome.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/rooms").path).refusal(home: fakeHome.path) == .refusedCloudSyncedRooms)
        #expect(EngineHelperRoomsSettings(roomsDir: fakeHome.appendingPathComponent("Dropbox/rooms").path).refusal(home: fakeHome.path) == .refusedCloudSyncedRooms)
        #expect(EngineHelperRoomsSettings(roomsDir: sshDir.appendingPathComponent("rooms").path).refusal(home: fakeHome.path) == .refusedProtectedHomeDir)
        #expect(EngineHelperRoomsSettings.overlapsProtectedHomeDir(fakeHome.appendingPathComponent(".claude.json").path, home: fakeHome.path))
        #expect(EngineHelperRoomsSettings.overlapsProtectedHomeDir(fakeHome.appendingPathComponent(".local/share/muse/sessions").path, home: fakeHome.path))
        #expect(EngineHelperRoomsSettings.overlapsProtectedHomeDir(fakeHome.appendingPathComponent("Library/Cookies/data").path, home: fakeHome.path))
        #expect(EngineHelperRoomsSettings.overlapsProtectedHomeDir(fakeHome.appendingPathComponent("Library/Application Support/Google/Chrome/Default").path, home: fakeHome.path))
        #expect(EngineHelperRoomsSettings.overlapsProtectedHomeDir(fakeHome.appendingPathComponent("Library/Application Support/Claude/config").path, home: fakeHome.path))
        #expect(EngineHelperRoomsSettings(roomsDir: vaultDir.appendingPathComponent("nested-rooms").path).refusal(home: fakeHome.path, otherProtectedStorePaths: [vaultDir.path]) == .overlappingStores)

        // Non-.json decisionsStorePath journal sidecar is still protected in cumulative v4 startup.
        let extlessDecStore = root.appendingPathComponent("decisions-store").path
        let extlessFence = EngineHelperFenceSettings(
            decisionsDir: decDir.path,
            decisionsStorePath: extlessDecStore,
            snapshotsDir: snapDir.path,
            keysMode: .testKeychain
        )
        #expect(EngineHelperRoomsSettings(roomsDir: extlessDecStore + ".journal.json")
            .validateCumulativeV4Startup(memorySettings: memSettings, fenceSettings: extlessFence, home: fakeHome.path) == .overlappingStores)

        // F1: Pairwise disjointness between room folder and private seat folders, failing closed on bad existingRoomFolder.
        #expect(valid.validateRoomOrSeatFolder(projB.path, existingRoomFolder: projA.path, home: fakeHome.path) == nil)
        #expect(valid.validateRoomOrSeatFolder(nestedInA.path, existingRoomFolder: projA.path, home: fakeHome.path) == .overlappingRoomOrSeatFolders)
        #expect(valid.validateRoomOrSeatFolder(projA.path, existingSeatFolders: [nestedInA.path], home: fakeHome.path) == .overlappingRoomOrSeatFolders)
        #expect(valid.validateRoomOrSeatFolder(projB.path, existingRoomFolder: "relative/not-canonical", home: fakeHome.path) == .invalidPath)
        #expect(valid.validateRoomOrSeatFolder(roomsDir.path, home: fakeHome.path) == .overlappingStores)

        // Secret filename parity with tools/fence/profile.mjs PROTECTED_NAMES.
        for secretName in ["prod.env", ".envrc", "vault.kdbx", "id_rsa.pub", "id_ed25519.pub",
                           "login.keychain", "login.keychain-db", ".pgpass", ".git-credentials",
                           "secrets.json", "secrets.yaml", "secrets.yml", "service-account-prod.json",
                           "app.mobileprovision"] {
            #expect(EngineHelperRoomsSettings.isProtectedSecretFileName(projA.appendingPathComponent(secretName).path))
        }

        // readFirst validation: regular brief inside roomFolder passes; roomFolder itself, directories, .env, symlink, private seat file, outside file, and >20 files fail.
        let brief = projA.appendingPathComponent("BRIEF.md").path
        let secretEnv = projA.appendingPathComponent(".env").path
        let seatFile = projB.appendingPathComponent("SEAT-B.md").path
        let symBrief = projA.appendingPathComponent("SYM-BRIEF.md").path
        FileManager.default.createFile(atPath: brief, contents: Data("# Brief".utf8))
        FileManager.default.createFile(atPath: secretEnv, contents: Data("SECRET=1".utf8))
        FileManager.default.createFile(atPath: seatFile, contents: Data("private".utf8))
        try FileManager.default.createSymbolicLink(atPath: symBrief, withDestinationPath: brief)

        #expect(valid.validateReadFirstFiles([brief], roomFolder: projA.path, seatFolders: [projB.path], home: fakeHome.path) == nil)
        #expect(valid.validateReadFirstFiles([projA.path], roomFolder: projA.path, seatFolders: [projB.path], home: fakeHome.path) == .refusedReadFirstPath)
        #expect(valid.validateReadFirstFiles([nestedInA.path], roomFolder: projA.path, seatFolders: [projB.path], home: fakeHome.path) == .refusedReadFirstPath)
        #expect(valid.validateReadFirstFiles([secretEnv], roomFolder: projA.path, seatFolders: [projB.path], home: fakeHome.path) == .refusedReadFirstPath)
        #expect(valid.validateReadFirstFiles([symBrief], roomFolder: projA.path, seatFolders: [projB.path], home: fakeHome.path) == .refusedSymlinkStore)
        #expect(valid.validateReadFirstFiles([seatFile], roomFolder: nil, seatFolders: [projB.path], home: fakeHome.path) == .refusedReadFirstPath)
        #expect(valid.validateReadFirstFiles([seatFile], roomFolder: projA.path, seatFolders: [], home: fakeHome.path) == .refusedReadFirstPath)
        #expect(valid.validateReadFirstFiles(Array(repeating: brief, count: 21), roomFolder: projA.path, home: fakeHome.path) == .refusedReadFirstPath)
    }
}
