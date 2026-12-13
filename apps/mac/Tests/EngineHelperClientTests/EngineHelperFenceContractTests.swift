import CryptoKit
import Darwin
import Foundation
@testable import EngineHelperClient
import ParticipantSupervisorCore
import Testing

// Contract v3 Swift types, codec, tiered 5s/60s deadlines, EngineHelperFenceSettings
// guards, and full 64-vector replay (docs/plans/engine-join-fence.md,
// docs/engine-helper-contract-v3.md, docs/engine-helper-v3.json).
// Invented data only; never touches real ~/.tca or real Keychain.

private enum CasesV3 {
    static let docsURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../../../docs/engine-helper-v3.json")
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

private final class RecordingV3Transport: EngineHelperV3Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [Data]
    private(set) var recordedRequests: [(request: [String: Any], timeout: Duration)] = []
    private let delay: Duration?
    private let failOnExceededTimeout: Bool

    init(replies: [Data], delay: Duration? = nil, failOnExceededTimeout: Bool = false) {
        self.replies = replies
        self.delay = delay
        self.failOnExceededTimeout = failOnExceededTimeout
    }

    func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data {
        let trimmed = requestLine.last == 0x0A ? Data(requestLine.dropLast()) : requestLine
        let reqObj = try JSONSerialization.jsonObject(with: trimmed) as! [String: Any]
        let reqId = reqObj["requestId"] as! String

        if let delay {
            if failOnExceededTimeout && delay > timeout {
                try await Task.sleep(for: timeout)
                throw EngineHelperError.stuck
            }
            try await Task.sleep(for: delay)
        }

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

private func makeTempDirectory(prefix: String = "eh-v3-test-") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Suite("Engine helper client v3: contract types, codec, 64 pinned vectors, tiered timeouts, and fence settings")
struct EngineHelperFenceContractTests {
    @Test("docs/engine-helper-v3.json matches pinned SHA-256 and contains all 64 shared cases")
    func pinnedSHA256AndCount() {
        let digest = SHA256.hash(data: CasesV3.data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        #expect(hex == EngineHelperContractV3.pinnedVectorsSHA256)
        #expect(CasesV3.all.count == 64)
        #expect(EngineHelperContractV3.operations.count == 37)
        #expect(EngineHelperContractV3.filesystemSnapshotOperations.count == 5)
        #expect(!EngineHelperContractV3.allowedUploadMethods.contains("CONNECT"))
        #expect(EngineHelperUploadMethod(rawValue: "CONNECT") == nil)
    }

    @Test("Every one of the 64 shared Contract v3 cases decodes cleanly with zero MUST-NOT-APPEAR leaks")
    func allSixtyFourCasesDecode() throws {
        var okCount = 0
        var refusedCount = 0
        var undoConflictCount = 0
        var sawConnectRefusal = false
        var sawWrongWorkDirClaimRefusal = false
        var sawInterruptedChangesToRevert = false
        var sawInboxNextCursor = false
        var sawSnapshotsNextCursor = false
        var sawInspectNextAfterPath = false

        for entry in CasesV3.all {
            let name = entry["name"] as! String
            let replyBytes = CasesV3.expectData(entry)
            let replyText = String(decoding: replyBytes, as: UTF8.self)
            for forbidden in CasesV3.mustNotAppear {
                #expect(!replyText.contains(forbidden), "leaked sentinel \(forbidden) in \(name)")
            }

            let expectObj = entry["expect"] as! [String: Any]
            let outcome = expectObj["outcome"] as! String

            guard let sendObj = CasesV3.sendObject(entry) else {
                // Malformed JSON raw line case (requestId and operation are null).
                let head = try JSONDecoder().decode(EngineHelperReplyHead.self, from: replyBytes)
                #expect(head.v == 3 && head.requestId == nil && head.operation == nil && head.outcome == "refused", "\(name)")
                #expect(head.reason == "malformed-envelope", "\(name)")
                refusedCount += 1
                continue
            }

            let id = sendObj["requestId"] as! String
            let op = sendObj["operation"] as! String

            if outcome == "refused" {
                let expectedReason = expectObj["reason"] as! String
                let result = EngineHelperCodecV3.head(replyBytes, id: id, operation: op)
                #expect(EngineHelperRefusalReasonV3(rawValue: expectedReason) != nil, "unknown refusal \(expectedReason) in \(name)")
                if expectedReason == "undo-conflict" {
                    guard case .failure(.undoConflict(let details)) = result else {
                        Issue.record("expected structured .undoConflict in \(name), got \(result)")
                        continue
                    }
                    #expect(!details.jobId.isEmpty && !details.conflictStateHash.isEmpty, "\(name)")
                    undoConflictCount += 1
                } else {
                    guard case .failure(.helper(.refused(let got))) = result else {
                        Issue.record("expected .refused(\(expectedReason)) in \(name), got \(result)")
                        continue
                    }
                    #expect(got == expectedReason, "\(name)")
                    if name.contains("CONNECT"), got == "invalid-payload" { sawConnectRefusal = true }
                    if name.contains("different workDir"), got == "rule-refused" { sawWrongWorkDirClaimRefusal = true }
                }
                refusedCount += 1
                continue
            }

            okCount += 1
            switch op {
            case "hello":
                let hello = try EngineHelperCodecV3.decode(EngineHelperHelloV3.self, replyBytes, id: id, operation: op).get()
                #expect(hello.contractVersion == 3 && hello.operations == EngineHelperContractV3.operations, "\(name)")
            case "runs.list":
                let list = try EngineHelperCodecV3.decode(EngineHelperRunList.self, replyBytes, id: id, operation: op).get()
                #expect(list.runs.count == 1 && list.runs[0].runId == "invented-v3-run-1", "\(name)")
            case "runs.get":
                let detail = try EngineHelperCodecV3.decode(EngineHelperRunDetail.self, replyBytes, id: id, operation: op).get()
                #expect(detail.run.runId == "invented-v3-run-1", "\(name)")
            case "memory.overview":
                let ov = try EngineHelperCodecV3.decode(EngineHelperMemoryOverview.self, replyBytes, id: id, operation: op).get()
                #expect(ov.vaultStatus == .ready && ov.counts.memories == 1, "\(name)")
            case "memory.list":
                let list = try EngineHelperCodecV3.decode(EngineHelperMemoryList.self, replyBytes, id: id, operation: op).get()
                #expect(list.vaultStatus == .ready && list.memories.count == 1, "\(name)")
            case "decisions.inbox":
                let inbox = try EngineHelperCodecV3.decode(EngineHelperDecisionsInbox.self, replyBytes, id: id, operation: op).get()
                if inbox.status == .missing {
                    #expect(inbox.pending.isEmpty && inbox.emptyMessage != nil, "\(name)")
                }
                if inbox.truncated && inbox.nextCursor != nil {
                    sawInboxNextCursor = true
                }
            case "decisions.history":
                let hist = try EngineHelperCodecV3.decode(EngineHelperDecisionsHistory.self, replyBytes, id: id, operation: op).get()
                if hist.status == .ready { #expect(!hist.entries.isEmpty, "\(name)") }
            case "decisions.status":
                let st = try EngineHelperCodecV3.decode(EngineHelperDecisionStatusReply.self, replyBytes, id: id, operation: op).get()
                #expect(!st.decision.decisionId.isEmpty, "\(name)")
            case "decisions.ask":
                let ask = try EngineHelperCodecV3.decode(EngineHelperDecisionAskReply.self, replyBytes, id: id, operation: op).get()
                #expect(ask.status == "pending" && !ask.actionTarget.isEmpty && !ask.digest.isEmpty, "\(name)")
                #expect(ask.digest != String(repeating: "1", count: 64) && ask.digest != String(repeating: "2", count: 64), "override vector must use real canonical digest, not placeholder")
            case "decisions.decide":
                let dec = try EngineHelperCodecV3.decode(EngineHelperDecisionDecideReply.self, replyBytes, id: id, operation: op).get()
                #expect(!dec.decisionId.isEmpty && !dec.state.isEmpty, "\(name)")
            case "decisions.claim":
                let claim = try EngineHelperCodecV3.decode(EngineHelperDecisionClaimReply.self, replyBytes, id: id, operation: op).get()
                #expect(claim.status == "claimed" && !claim.claimId.isEmpty, "\(name)")
            case "decisions.finish":
                let fin = try EngineHelperCodecV3.decode(EngineHelperDecisionFinishReply.self, replyBytes, id: id, operation: op).get()
                #expect(fin.status == "finished", "\(name)")
            case "fence.profile.plan":
                let planned = try EngineHelperCodecV3.decode(EngineHelperFenceProfileReply.self, replyBytes, id: id, operation: op).get()
                #expect(planned.profile.fenceVersion == 1 && planned.profile.protectedDirsCount == planned.profile.protectedDirs.count, "\(name)")
                #expect(planned.profile.protectedNamesCount == planned.profile.protectedNames.count, "\(name)")
            case "fence.snapshots.create":
                let created = try EngineHelperCodecV3.decode(EngineHelperSnapshotCreateReply.self, replyBytes, id: id, operation: op).get()
                #expect(created.snapshot.status == "active", "\(name)")
            case "fence.snapshots.finish":
                let fin = try EngineHelperCodecV3.decode(EngineHelperSnapshotFinishReply.self, replyBytes, id: id, operation: op).get()
                #expect(fin.status == "completed" || fin.status == "interrupted", "\(name)")
            case "fence.snapshots.list":
                let list = try EngineHelperCodecV3.decode(EngineHelperSnapshotListReply.self, replyBytes, id: id, operation: op).get()
                if list.status == .missing { #expect(list.snapshots.isEmpty, "\(name)") }
                if list.truncated && list.nextCursor != nil {
                    sawSnapshotsNextCursor = true
                }
            case "fence.snapshots.inspect":
                let insp = try EngineHelperCodecV3.decode(EngineHelperSnapshotInspectReply.self, replyBytes, id: id, operation: op).get()
                #expect(!insp.conflictStateHash.isEmpty, "\(name)")
                if insp.jobInterrupted && insp.changesToRevertCount > 0 && !insp.changesToRevert.isEmpty {
                    sawInterruptedChangesToRevert = true
                }
                if insp.truncated && insp.nextAfterPath != nil {
                    sawInspectNextAfterPath = true
                }
            case "fence.snapshots.undo":
                let undo = try EngineHelperCodecV3.decode(EngineHelperSnapshotUndoReply.self, replyBytes, id: id, operation: op).get()
                #expect(undo.verifiedByteForByte, "\(name)")
            case "fence.snapshots.prune":
                let pruned = try EngineHelperCodecV3.decode(EngineHelperSnapshotPruneReply.self, replyBytes, id: id, operation: op).get()
                #expect(pruned.removedCount >= 0, "\(name)")
            case "fence.keys.list":
                let keys = try EngineHelperCodecV3.decode(EngineHelperJobKeysListReply.self, replyBytes, id: id, operation: op).get()
                #expect(!keys.jobId.isEmpty, "\(name)")
            case "fence.keys.toggle":
                let tog = try EngineHelperCodecV3.decode(EngineHelperJobKeyToggleReply.self, replyBytes, id: id, operation: op).get()
                #expect(!tog.keyName.isEmpty, "\(name)")
            case "bye":
                _ = try EngineHelperCodecV3.decode(EngineHelperByeReply.self, replyBytes, id: id, operation: op).get()
            default:
                Issue.record("unhandled v3 operation \(op) in \(name)")
            }
        }

        #expect(okCount + refusedCount == 64)
        #expect(undoConflictCount == 3)
        #expect(sawConnectRefusal)
        #expect(sawWrongWorkDirClaimRefusal)
        #expect(sawInterruptedChangesToRevert)
        #expect(sawInboxNextCursor)
        #expect(sawSnapshotsNextCursor)
        #expect(sawInspectNextAfterPath)
    }

    @Test("Tiered deadlines: fast ops get 5s and fail if exceeded; all 5 snapshot scan ops get 60s and survive >fastTimeout scans")
    func tieredOperationDeadlinesAndSlowSnapshotScan() async throws {
        // Default timeout table matches docs/engine-helper-contract-v3.md for ALL 37 operations
        for op in EngineHelperContractV3.operations {
            let expected: Duration = EngineHelperContractV3.filesystemSnapshotOperations.contains(op) ? .seconds(60) : .seconds(5)
            #expect(EngineHelperContractV3.timeout(for: op) == expected, "wrong timeout for \(op)")
        }

        // Deterministic slow-scan proof: simulated 140ms scan exceeds 60ms fastTimeout
        // but completes cleanly under 500ms filesystemTimeout.
        let finishReply = try JSONSerialization.data(withJSONObject: [
            "v": 3,
            "requestId": "req",
            "operation": "fence.snapshots.finish",
            "outcome": "ok",
            "jobId": "job-large",
            "status": "completed",
            "completedAt": "2026-01-10T12:00:00.000Z",
            "changedDuringJob": 42,
        ])
        let inspectReply = try JSONSerialization.data(withJSONObject: [
            "v": 3,
            "requestId": "req",
            "operation": "fence.snapshots.inspect",
            "outcome": "ok",
            "jobId": "job-large",
            "status": "completed",
            "isActive": false,
            "jobInterrupted": false,
            "undoInterrupted": false,
            "hasConflicts": false,
            "conflictStateHash": String(repeating: "a", count: 64),
            "conflicts": [],
            "changesToRevert": [],
            "changesToRevertCount": 0,
            "warning": NSNull(),
            "truncated": false,
        ])
        let keysReply = try JSONSerialization.data(withJSONObject: [
            "v": 3,
            "requestId": "req",
            "operation": "fence.keys.list",
            "outcome": "ok",
            "jobId": "job-large",
            "keys": [],
        ])

        let transport = RecordingV3Transport(
            replies: [finishReply, inspectReply, keysReply],
            delay: .milliseconds(140),
            failOnExceededTimeout: true
        )
        let client = EngineHelperFenceClient(
            transport: transport,
            fastTimeout: .milliseconds(60),
            filesystemTimeout: .milliseconds(500)
        )

        let finished = try await client.finishSnapshot(jobId: "job-large", status: .completed)
        #expect(finished.changedDuringJob == 42)
        let inspected = try await client.inspectSnapshot(jobId: "job-large")
        #expect(inspected.jobId == "job-large")

        // A fast op taking 140ms under a 60ms fastTimeout MUST time out as .stuck.
        do {
            _ = try await client.listJobKeys(jobId: "job-large")
            Issue.record("expected fast op exceeding fastTimeout to throw .stuck")
        } catch let err as EngineHelperV3Error {
            #expect(err == .helper(.stuck))
        }

        #expect(transport.recordedRequests.count == 2)
        #expect(transport.recordedRequests[0].timeout == .milliseconds(500))
        #expect(transport.recordedRequests[1].timeout == .milliseconds(500))
    }

    @Test("EngineHelperFenceClient supports handshake version mismatch, keyset cursors, inspect paging, and install port")
    func clientHandshakeCursorsAndInstallPort() async throws {
        let v2Reply = try JSONSerialization.data(withJSONObject: [
            "v": 2,
            "requestId": "req",
            "operation": "hello",
            "outcome": "refused",
            "reason": "unsupported-version",
        ])
        let inboxPage1 = try JSONSerialization.data(withJSONObject: [
            "v": 3,
            "requestId": "req",
            "operation": "decisions.inbox",
            "outcome": "ok",
            "status": "ready",
            "emptyMessage": NSNull(),
            "pending": [],
            "truncated": true,
            "nextCursor": "eyJhc2tlZEF0IjoiMjAyNi0wMS0xMFQxMjowMDowMFoiLCJkZWNpc2lvbklkIjoiZGVjLTIwMCJ9",
        ])
        let snapsPage1 = try JSONSerialization.data(withJSONObject: [
            "v": 3,
            "requestId": "req",
            "operation": "fence.snapshots.list",
            "outcome": "ok",
            "status": "ready",
            "emptyMessage": NSNull(),
            "snapshots": [],
            "truncated": true,
            "nextCursor": "eyJjcmVhdGVkQXQiOiIyMDI2LTAxLTAxVDAwOjAwOjAxWiIsImpvYklkIjoiam9iLTAwMiJ9",
        ])
        let inspectPage1 = try JSONSerialization.data(withJSONObject: [
            "v": 3,
            "requestId": "req",
            "operation": "fence.snapshots.inspect",
            "outcome": "ok",
            "jobId": "job-115",
            "status": "completed",
            "isActive": false,
            "jobInterrupted": false,
            "undoInterrupted": false,
            "hasConflicts": true,
            "conflictStateHash": String(repeating: "b", count: 64),
            "conflicts": [["path": "f-100.txt", "change": "modified"]],
            "changesToRevert": [["path": "f-100.txt", "change": "modified"]],
            "changesToRevertCount": 115,
            "warning": "Undo paused",
            "truncated": true,
            "nextAfterPath": "f-100.txt",
        ])
        let inspectStale = try JSONSerialization.data(withJSONObject: [
            "v": 3,
            "requestId": "req",
            "operation": "fence.snapshots.inspect",
            "outcome": "refused",
            "reason": "undo-conflict",
            "jobId": "job-115",
            "conflictStateHash": String(repeating: "d", count: 64),
            "conflictStateChanged": true,
            "jobInterrupted": false,
            "undoInterrupted": false,
            "conflicts": [["path": "f-115.txt", "change": "modified"]],
            "warning": "",
            "truncated": false,
        ])
        let askInstallReply = try JSONSerialization.data(withJSONObject: [
            "v": 3,
            "requestId": "req",
            "operation": "decisions.ask",
            "outcome": "ok",
            "decisionId": "dec-inst-1",
            "actionId": "act-inst-1",
            "fenceKind": "install",
            "kind": "send",
            "actionTarget": "127.0.0.1:18080 (left-pad) [job:job-1]",
            "description": "[install] 127.0.0.1:18080 (left-pad) [job:job-1] — Install left-pad",
            "digest": String(repeating: "c", count: 64),
            "status": "pending",
        ])

        let transport = RecordingV3Transport(replies: [v2Reply, inboxPage1, snapsPage1, inspectPage1, inspectStale, askInstallReply])
        let client = EngineHelperFenceClient(transport: transport)

        let hs = try await client.handshake()
        #expect(hs == .versionMismatch(seen: 2))

        let d1 = try await client.decisionsInbox(limit: 200, afterCursor: "cursor-0")
        #expect(d1.truncated && d1.nextCursor != nil)
        let d1Payload = transport.recordedRequests[1].request["payload"] as! [String: Any]
        #expect(d1Payload["afterCursor"] as? String == "cursor-0")

        let s1 = try await client.listSnapshots(limit: 200, afterCursor: "snap-cursor-0")
        #expect(s1.truncated && s1.nextCursor != nil)
        let s1Payload = transport.recordedRequests[2].request["payload"] as! [String: Any]
        #expect(s1Payload["afterCursor"] as? String == "snap-cursor-0")

        let hashB = String(repeating: "b", count: 64)
        let insp1 = try await client.inspectSnapshot(jobId: "job-115", limit: 100)
        #expect(insp1.truncated && insp1.nextAfterPath == "f-100.txt" && insp1.changesToRevertCount == 115)

        // Stale conflictStateHash during paging throws structured .undoConflict, and empty warning falls back to plainWords.
        do {
            _ = try await client.inspectSnapshot(jobId: "job-115", afterPath: "f-100.txt", expectedConflictStateHash: hashB, limit: 100)
            Issue.record("expected stale inspectSnapshot to throw .undoConflict")
        } catch let err as EngineHelperV3Error {
            guard case .undoConflict(let details) = err else {
                Issue.record("expected .undoConflict, got \(err)")
                return
            }
            #expect(details.conflictStateChanged && details.conflictStateHash == String(repeating: "d", count: 64))
            #expect(err.plainWords == EngineHelperRefusalReasonV3.undoConflict.plainWords)
        }
        let inspPayload = transport.recordedRequests[4].request["payload"] as! [String: Any]
        #expect(inspPayload["afterPath"] as? String == "f-100.txt")
        #expect(inspPayload["expectedConflictStateHash"] as? String == hashB)

        let inst = try await client.askDecision(
            decisionId: "dec-inst-1",
            actionId: "act-inst-1",
            description: "Install left-pad",
            details: .install(host: "127.0.0.1", port: 18080, packageName: "left-pad", jobId: "job-1")
        )
        #expect(inst.actionTarget == "127.0.0.1:18080 (left-pad) [job:job-1]")
        let instDetails = (transport.recordedRequests[5].request["payload"] as! [String: Any])["details"] as! [String: Any]
        #expect(instDetails["port"] as? Int == 18080 && instDetails["packageName"] as? String == "left-pad")
        #expect(EngineHelperRefusalReasonV3.ruleRefused.plainWords == "The engine rules did not allow that request.")
    }

    @Test("EngineHelperFenceSettings refuses real ~/.tca, symlinks, overlaps, cloud-sync, real Keychain, and non-*.test key services")
    func fenceSettingsGuards() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let realTca = fakeHome.appendingPathComponent(".tca", isDirectory: true)
        let testRoot = root.appendingPathComponent("isolated-test", isDirectory: true)
        try FileManager.default.createDirectory(at: realTca, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: testRoot, withIntermediateDirectories: true)

        let validDecisionsDir = testRoot.appendingPathComponent("decisions").path
        let validDecisionsStore = testRoot.appendingPathComponent("decisions-state/head.json").path
        let validSnapshotsDir = testRoot.appendingPathComponent("snapshots").path
        let validToolHome = testRoot.appendingPathComponent("tool-home").path
        let validWorkDir = testRoot.appendingPathComponent("project").path
        let validTraceDb = testRoot.appendingPathComponent("trace.db").path
        let validVaultDir = testRoot.appendingPathComponent("vault").path
        let validMemDb = testRoot.appendingPathComponent("memory.db").path

        let valid = EngineHelperFenceSettings(
            decisionsDir: validDecisionsDir,
            decisionsStorePath: validDecisionsStore,
            snapshotsDir: validSnapshotsDir,
            keysMode: .testKeychain,
            toolHome: validToolHome
        )
        #expect(valid.refusal(home: fakeHome.path, otherProtectedStorePaths: [validTraceDb, validVaultDir, validMemDb]) == nil)
        #expect(valid.validateJobLaunch(
            workDir: validWorkDir,
            readOnly: [testRoot.appendingPathComponent("docs").path],
            allowedExecBinary: "/opt/homebrew/bin/codex",
            keyServices: ["convo-core.claude.test", "convo-core.google.test"],
            home: fakeHome.path,
            otherProtectedStorePaths: [validTraceDb, validVaultDir, validMemDb]
        ) == nil)

        // 1. Unset -> .notSet
        let empty = EngineHelperFenceSettings(decisionsDir: "", decisionsStorePath: "", snapshotsDir: "")
        #expect(empty.refusal(home: fakeHome.path) == .notSet)

        // 2. Real Keychain mode refused in Test mode even when paths are empty
        let realKey = EngineHelperFenceSettings(decisionsDir: "", decisionsStorePath: "", snapshotsDir: "", keysMode: .keychain)
        #expect(realKey.refusal(home: fakeHome.path) == .refusedRealKeyMode)

        // 3. Direct, half-configured, APFS case-variant, symlinked, dangling-symlink, and ancestor ~/.tca paths all refused
        let halfConfiguredReal = EngineHelperFenceSettings(decisionsDir: realTca.appendingPathComponent("decisions").path, decisionsStorePath: "", snapshotsDir: "")
        #expect(halfConfiguredReal.refusal(home: fakeHome.path) == .refusedRealTcaPath)

        var insideReal = valid
        insideReal.snapshotsDir = realTca.appendingPathComponent("snapshots").path
        #expect(insideReal.refusal(home: fakeHome.path) == .refusedRealTcaPath)

        var caseVariant = valid
        caseVariant.decisionsDir = fakeHome.appendingPathComponent(".TCA/decisions").path
        #expect(caseVariant.refusal(home: fakeHome.path) == .refusedRealTcaPath)

        let linkToTca = root.appendingPathComponent("sneaky-parent").path
        try FileManager.default.createSymbolicLink(atPath: linkToTca, withDestinationPath: realTca.path)
        var viaSymlinkParent = valid
        viaSymlinkParent.snapshotsDir = linkToTca + "/nested-snaps"
        #expect(viaSymlinkParent.refusal(home: fakeHome.path) == .refusedRealTcaPath)

        let danglingToTca = root.appendingPathComponent("dangling-tca").path
        try FileManager.default.createSymbolicLink(atPath: danglingToTca, withDestinationPath: realTca.appendingPathComponent("does-not-exist").path)
        var viaDangling = valid
        viaDangling.decisionsDir = danglingToTca + "/sub"
        #expect(viaDangling.refusal(home: fakeHome.path) == .refusedRealTcaPath)

        // Symlinked ~/.tca itself: real home's .tca points to an external target
        let symHome = root.appendingPathComponent("sym-home", isDirectory: true)
        let tcaTarget = root.appendingPathComponent("external-tca-target", isDirectory: true)
        try FileManager.default.createDirectory(at: symHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tcaTarget, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: symHome.appendingPathComponent(".tca").path, withDestinationPath: tcaTarget.path)
        var hittingSymTcaTarget = valid
        hittingSymTcaTarget.decisionsDir = tcaTarget.appendingPathComponent("decisions").path
        #expect(hittingSymTcaTarget.refusal(home: symHome.path) == .refusedRealTcaPath)

        // Ancestors of ~/.tca (home, root of home, "/") refused for decisionsDir, workDir, readOnly
        var homeDecisions = valid
        homeDecisions.decisionsDir = fakeHome.path
        #expect(homeDecisions.refusal(home: fakeHome.path) == .refusedRealTcaPath)
        #expect(valid.validateJobLaunch(workDir: fakeHome.path, home: fakeHome.path) == .refusedRealTcaPath)
        #expect(valid.validateJobLaunch(workDir: "/", home: fakeHome.path) == .refusedRealTcaPath)
        #expect(valid.validateJobLaunch(workDir: validWorkDir, readOnly: [fakeHome.path], home: fakeHome.path) == .refusedRealTcaPath)
        #expect(valid.validateJobLaunch(workDir: validWorkDir, readOnly: ["/"], home: fakeHome.path) == .refusedRealTcaPath)
        #expect(valid.validateJobLaunch(workDir: validWorkDir, readOnly: [realTca.appendingPathComponent("sub").path], home: fakeHome.path) == .refusedRealTcaPath)
        #expect(valid.validateJobLaunch(workDir: validWorkDir, allowedExecBinary: realTca.appendingPathComponent("bin/tool").path, home: fakeHome.path) == .refusedRealTcaPath)
        // Broad roots remain refused even when allowRealKeychain == true
        #expect(valid.validateJobLaunch(workDir: fakeHome.path, allowRealKeychain: true, home: fakeHome.path) == .invalidPath)
        #expect(valid.validateJobLaunch(workDir: validWorkDir, readOnly: ["/"], allowRealKeychain: true, home: fakeHome.path) == .invalidPath)

        // 4. Leaf symlink at a store path (including trailing `/` or `/.`) is refused
        let leafSym = testRoot.appendingPathComponent("sym-snaps").path
        try FileManager.default.createSymbolicLink(atPath: leafSym, withDestinationPath: validSnapshotsDir)
        var symStore = valid
        symStore.snapshotsDir = leafSym
        #expect(symStore.refusal(home: fakeHome.path) == .refusedSymlinkStore)
        symStore.snapshotsDir = leafSym + "/"
        #expect(symStore.refusal(home: fakeHome.path) == .refusedSymlinkStore)
        symStore.snapshotsDir = leafSym + "/."
        #expect(symStore.refusal(home: fakeHome.path) == .refusedSymlinkStore)

        // 4b. Whitespace-only toolHome is refused; toolHome/decisionsDir overlapping other stores are refused with .overlappingStores
        var wsToolHome = valid
        wsToolHome.toolHome = "   "
        #expect(wsToolHome.refusal(home: fakeHome.path) == .invalidPath)
        var overlapToolHome = valid
        overlapToolHome.toolHome = validSnapshotsDir + "/nested-tool"
        #expect(overlapToolHome.refusal(home: fakeHome.path) == .overlappingStores)
        var decisionsHitsVault = valid
        decisionsHitsVault.decisionsDir = validVaultDir
        #expect(decisionsHitsVault.refusal(home: fakeHome.path, otherProtectedStorePaths: [validVaultDir]) == .overlappingStores)

        // 4c. F1: toolHome overlapping ANY real provider sign-in or sensitive home folder is refused
        for badToolSubdir in [
            ".claude",
            ".claude/projects",
            ".CLAUDE",
            ".claude.json",
            ".codex",
            ".gemini",
            ".grok",
            ".config",
            ".config/muse",
            ".config/muse-cli",
            ".ssh",
            "Documents",
            "Documents/tool-home",
            "Library/Keychains",
        ] {
            var badTool = valid
            badTool.toolHome = fakeHome.appendingPathComponent(badToolSubdir).path
            #expect(badTool.refusal(home: fakeHome.path) == .refusedNonIsolatedToolHome, "expected .refusedNonIsolatedToolHome for \(badToolSubdir)")
        }
        // Symlinked parent leading into real ~/.claude is also refused
        let realClaudeDir = fakeHome.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: realClaudeDir, withIntermediateDirectories: true)
        let symToClaude = root.appendingPathComponent("sneaky-claude-link").path
        try FileManager.default.createSymbolicLink(atPath: symToClaude, withDestinationPath: realClaudeDir.path)
        var viaSymClaude = valid
        viaSymClaude.toolHome = symToClaude + "/nested"
        #expect(viaSymClaude.refusal(home: fakeHome.path) == .refusedNonIsolatedToolHome)

        // 5. Overlapping decisionsStorePath inside decisionsDir (and vice versa) refused
        var overlapStore = valid
        overlapStore.decisionsStorePath = validDecisionsDir + "/head.json"
        #expect(overlapStore.refusal(home: fakeHome.path) == .overlappingDecisionStores)

        // 6. Cloud-synced snapshot destinations (including duplicate slashes) refused
        #expect(EngineHelperFenceSettings.isCloudSyncedPath("/Users/invented/Library//Mobile Documents/com~apple~CloudDocs/snaps"))
        for cloudPath in [
            fakeHome.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/snaps").path,
            fakeHome.appendingPathComponent("Library/CloudStorage/GoogleDrive-test/snaps").path,
            fakeHome.appendingPathComponent("Dropbox/snaps").path,
            fakeHome.appendingPathComponent("OneDrive/snaps").path,
            fakeHome.appendingPathComponent("Google Drive/snaps").path,
        ] {
            var cloud = valid
            cloud.snapshotsDir = cloudPath
            #expect(cloud.refusal(home: fakeHome.path) == .refusedCloudSyncedSnapshots, "expected cloud refusal for \(cloudPath)")
        }

        // 7. Broad snapshots root (/, home, or ancestor of home) refused
        for broadSnap in ["/", fakeHome.path, root.path] {
            var broad = valid
            broad.snapshotsDir = broadSnap
            #expect(broad.refusal(home: fakeHome.path) == .refusedBroadSnapshotsRoot, "expected broad snapshot refusal for \(broadSnap)")
        }

        // 8. workDir AND readOnly overlapping ANY helper store (ledger, store, journal, snapshots, toolHome, vault, memory.db, WAL, trace.db) refused
        for badPath in [
            testRoot.path,
            validDecisionsDir,
            validDecisionsStore,
            validDecisionsStore + ".journal.json",
            validSnapshotsDir,
            validToolHome,
            validVaultDir,
            validMemDb,
            validMemDb + "-wal",
        ] {
            #expect(valid.validateJobLaunch(
                workDir: badPath,
                home: fakeHome.path,
                otherProtectedStorePaths: [validTraceDb, validVaultDir, validMemDb]
            ) == .overlappingWorkDirWithStore, "expected workDir overlap refusal for \(badPath)")
            #expect(valid.validateJobLaunch(
                workDir: validWorkDir,
                readOnly: [badPath],
                home: fakeHome.path,
                otherProtectedStorePaths: [validTraceDb, validVaultDir, validMemDb]
            ) == .overlappingWorkDirWithStore, "expected readOnly overlap refusal for \(badPath)")
        }

        // 9. Non-*.test Keychain service names refused in Test mode
        for badSvc in ["convo-core.claude", ".test", "", "convo-core.bad!.test", "real-keychain-service"] {
            #expect(!EngineHelperFenceSettings.isValidTestKeyService(badSvc), "expected \(badSvc) rejected")
            #expect(valid.validateJobLaunch(
                workDir: validWorkDir,
                keyServices: [badSvc],
                home: fakeHome.path
            ) == .refusedInvalidTestKeyService)
        }
        #expect(EngineHelperFenceSettings.isValidTestKeyService("convo-core.claude.test"))
    }

    @Test("EngineHelperCodecV3 enforces requestId length, actor/source injection, envelope strictness, undo-conflict schema, and structural invariants")
    func strictCodecRejections() throws {
        // Request id > 128 UTF-16 code units, actor/source injection, or > 64 KiB cap rejected
        #expect(EngineHelperCodecV3.requestLine(id: String(repeating: "a", count: 129), operation: "bye", payload: [:]) == nil)
        #expect(EngineHelperCodecV3.requestLine(id: "r1", operation: "decisions.decide", payload: ["actor": "owner"]) == nil)
        #expect(EngineHelperCodecV3.requestLine(id: "r1", operation: "decisions.decide", payload: ["source": "gui"]) == nil)
        let huge = String(repeating: "x", count: EngineHelperContractV3.maxRequestBytes + 10)
        #expect(EngineHelperCodecV3.requestLine(id: "r1", operation: "decisions.status", payload: ["decisionId": huge]) == nil)

        // Reply exceeding maxReplyBytes is rejected as badReply
        let hugeReply = Data(repeating: 0x20, count: EngineHelperContractV3.maxReplyBytes + 1)
        #expect(EngineHelperCodecV3.decode(EngineHelperByeReply.self, hugeReply, id: "r1", operation: "bye") == .failure(.helper(.badReply)))

        // Wrong v, wrong requestId, wrong operation, ok-with-reason, malformed outcome all fail as badReply
        let validReply = try JSONSerialization.data(withJSONObject: [
            "v": 3, "requestId": "r1", "operation": "bye", "outcome": "ok",
        ])
        #expect(EngineHelperCodecV3.decode(EngineHelperByeReply.self, validReply, id: "r2", operation: "bye") == .failure(.helper(.badReply)))
        #expect(EngineHelperCodecV3.decode(EngineHelperByeReply.self, validReply, id: "r1", operation: "hello") == .failure(.helper(.badReply)))

        let okWithReason = try JSONSerialization.data(withJSONObject: [
            "v": 3, "requestId": "r1", "operation": "bye", "outcome": "ok", "reason": "rule-refused",
        ])
        #expect(EngineHelperCodecV3.decode(EngineHelperByeReply.self, okWithReason, id: "r1", operation: "bye") == .failure(.helper(.badReply)))

        let bogusOutcomeV2 = try JSONSerialization.data(withJSONObject: [
            "v": 2, "requestId": "r1", "operation": "hello", "outcome": "bogus",
        ])
        #expect(EngineHelperCodecV3.envelopeVersion(bogusOutcomeV2, id: "r1", operation: "hello") == nil)

        let wrongV = try JSONSerialization.data(withJSONObject: [
            "v": 2, "requestId": "r1", "operation": "bye", "outcome": "ok",
        ])
        #expect(EngineHelperCodecV3.decode(EngineHelperByeReply.self, wrongV, id: "r1", operation: "bye") == .failure(.helper(.badReply)))

        // Malformed undo-conflict (missing details or bad conflictStateHash) fails as .badReply, never downgraded
        let badUndoConflict = try JSONSerialization.data(withJSONObject: [
            "v": 3, "requestId": "r1", "operation": "fence.snapshots.undo", "outcome": "refused", "reason": "undo-conflict",
            "jobId": "j1", "conflictStateHash": "not-64-hex", "conflictStateChanged": false,
            "jobInterrupted": false, "undoInterrupted": false, "conflicts": [], "truncated": false,
        ])
        #expect(EngineHelperCodecV3.decode(EngineHelperSnapshotUndoReply.self, badUndoConflict, id: "r1", operation: "fence.snapshots.undo") == .failure(.helper(.badReply)))

        // Structural invariants reject impossible "ok" replies
        let unreadableInbox = try JSONSerialization.data(withJSONObject: [
            "v": 3, "requestId": "r1", "operation": "decisions.inbox", "outcome": "ok",
            "status": "unreadable", "pending": [], "truncated": false,
        ])
        #expect(EngineHelperCodecV3.decode(EngineHelperDecisionsInbox.self, unreadableInbox, id: "r1", operation: "decisions.inbox") == .failure(.helper(.badReply)))

        let badMissingSnaps = try JSONSerialization.data(withJSONObject: [
            "v": 3, "requestId": "r1", "operation": "fence.snapshots.list", "outcome": "ok",
            "status": "missing", "snapshots": [], "truncated": true,
        ])
        #expect(EngineHelperCodecV3.decode(EngineHelperSnapshotListReply.self, badMissingSnaps, id: "r1", operation: "fence.snapshots.list") == .failure(.helper(.badReply)))

        let lockedMemoryOk = try JSONSerialization.data(withJSONObject: [
            "v": 3, "requestId": "r1", "operation": "memory.overview", "outcome": "ok",
            "vaultStatus": "locked", "vaultRevision": NSNull(),
            "counts": ["memories": 0, "inbox": 0, "trash": 0, "records": 0],
            "spaces": [], "projects": [:],
        ])
        #expect(EngineHelperCodecV3.decode(EngineHelperMemoryOverview.self, lockedMemoryOk, id: "r1", operation: "memory.overview") == .failure(.helper(.badReply)))
    }

    @Test("EngineHelperFenceClient propagates CancellationError cleanly and keeps turn gate healthy")
    func cancellationPropagatesWithoutFalseStopped() async throws {
        actor GatedSlowTransport: EngineHelperV3Transport {
            private var callCount = 0
            private var firstEntered = false
            private var enteredContinuation: CheckedContinuation<Void, Never>?

            func waitUntilFirstEntered() async {
                if firstEntered { return }
                await withCheckedContinuation { cont in
                    enteredContinuation = cont
                }
            }

            func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data {
                callCount += 1
                if callCount == 1 {
                    firstEntered = true
                    enteredContinuation?.resume()
                    enteredContinuation = nil
                    // Block until cancelled by the test (no wall-clock race under CI load).
                    try await Task.sleep(for: .seconds(30))
                }
                let trimmed = requestLine.last == 0x0A ? Data(requestLine.dropLast()) : requestLine
                let req = try JSONSerialization.jsonObject(with: trimmed) as! [String: Any]
                return try JSONSerialization.data(withJSONObject: [
                    "v": 3, "requestId": req["requestId"] as! String, "operation": "bye", "outcome": "ok",
                ])
            }
        }
        let transport = GatedSlowTransport()
        let client = EngineHelperFenceClient(transport: transport)
        let cancelledTask = Task { try await client.bye() }
        await transport.waitUntilFirstEntered()
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            // Expected — NOT EngineHelperV3Error.helper(.stopped)
        } catch {
            Issue.record("expected CancellationError, got \(error)")
        }
        // Subsequent request succeeds cleanly (turn gate was released).
        _ = try await client.bye()
    }

    @Test("EngineHelperFenceClient enforces one in-flight request at a time and recovers after errors")
    func concurrentCallsSerializeAndRecover() async throws {
        final class SerialCheckTransport: EngineHelperV3Transport, @unchecked Sendable {
            private let lock = NSLock()
            private var inFlight = 0
            private(set) var maxInFlight = 0
            private var callCount = 0

            func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data {
                let currentCall: Int = lock.withLock {
                    inFlight += 1
                    if inFlight > maxInFlight { maxInFlight = inFlight }
                    callCount += 1
                    return callCount
                }
                defer { lock.withLock { inFlight -= 1 } }
                try await Task.sleep(for: .milliseconds(30))
                if currentCall == 1 {
                    throw EngineHelperError.stuck
                }
                let trimmed = requestLine.last == 0x0A ? Data(requestLine.dropLast()) : requestLine
                let req = try JSONSerialization.jsonObject(with: trimmed) as! [String: Any]
                return try JSONSerialization.data(withJSONObject: [
                    "v": 3,
                    "requestId": req["requestId"] as! String,
                    "operation": "bye",
                    "outcome": "ok",
                ])
            }
        }

        let transport = SerialCheckTransport()
        let client = EngineHelperFenceClient(transport: transport)

        async let first: Result<EngineHelperByeReply, Error> = {
            do { return .success(try await client.bye()) } catch { return .failure(error) }
        }()
        async let second: Result<EngineHelperByeReply, Error> = {
            do { return .success(try await client.bye()) } catch { return .failure(error) }
        }()
        async let third: Result<EngineHelperByeReply, Error> = {
            do { return .success(try await client.bye()) } catch { return .failure(error) }
        }()

        let results = await [first, second, third]
        let successes = results.filter { if case .success = $0 { return true }; return false }.count
        let failures = results.filter { if case .failure = $0 { return true }; return false }.count
        #expect(transport.maxInFlight == 1)
        #expect(successes == 2 && failures == 1)
    }
}
