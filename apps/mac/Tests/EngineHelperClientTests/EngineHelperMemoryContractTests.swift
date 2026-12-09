import CryptoKit
import Darwin
import Foundation
@testable import EngineHelperClient
import ParticipantProcess
import ParticipantSupervisorCore
import Testing

// Contract v2 Swift types, codec, settings guards, and full 48-vector replay
// (docs/plans/engine-join-memory.md, docs/engine-helper-contract-v2.md,
// docs/engine-helper-v2.json). Invented data only; never touches real ~/.tca.

private enum CasesV2 {
    static let docsURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../../../docs/engine-helper-v2.json")
        .standardizedFileURL

    static var data: Data { try! Data(contentsOf: docsURL) }

    static var all: [[String: Any]] {
        let root = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        return root["cases"] as! [[String: Any]]
    }

    static func entry(_ name: String) -> [String: Any] {
        all.first { $0["name"] as? String == name }!
    }

    static func replyData(_ entry: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: entry["reply"]!)
    }

    static func requestId(_ entry: [String: Any]) -> String {
        ((entry["request"] as? [String: Any])?["requestId"] as? String) ?? ""
    }

    static func operation(_ entry: [String: Any]) -> String {
        ((entry["request"] as? [String: Any])?["operation"] as? String) ?? ""
    }
}

private final class VectorReplayTransport: EngineHelperV2Transport, @unchecked Sendable {
    private let queue: [[String: Any]]
    private var cursor = 0
    private(set) var sentRequests: [[String: Any]] = []

    init(cases: [[String: Any]]) {
        self.queue = cases
    }

    func exchange(_ requestLine: Data) async throws -> Data {
        guard cursor < queue.count else { throw EngineHelperError.stopped }
        let entry = queue[cursor]
        cursor += 1
        let trimmed = requestLine.last == 0x0A ? requestLine.dropLast() : requestLine[...]
        let req = try JSONSerialization.jsonObject(with: Data(trimmed)) as! [String: Any]
        sentRequests.append(req)
        var reply = entry["reply"] as! [String: Any]
        reply["requestId"] = req["requestId"]
        return try JSONSerialization.data(withJSONObject: reply)
    }
}

private struct RawLineTransport: EngineHelperV2Transport {
    let response: Data
    func exchange(_ requestLine: Data) async throws -> Data { response }
}

@Suite("Engine helper client v2: contract types, codec, and all 48 pinned vectors")
struct EngineHelperMemoryContractTests {
    @Test("docs/engine-helper-v2.json matches the pinned SHA-256 and has 48 cases")
    func pinnedSHA256AndCount() {
        let digest = SHA256.hash(data: CasesV2.data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        #expect(hex == EngineHelperContractV2.pinnedVectorsSHA256)
        #expect(CasesV2.all.count == 48)
    }

    @Test("Every one of the 48 shared v2 cases decodes cleanly and leaks no MUST-NOT-APPEAR sentinels")
    func allFortyEightCasesDecode() throws {
        var okCount = 0
        var refusedCount = 0
        var refusedReasons = Set<String>()

        for entry in CasesV2.all {
            let name = entry["name"] as! String
            let replyBytes = CasesV2.replyData(entry)
            let replyText = String(decoding: replyBytes, as: UTF8.self)
            #expect(!replyText.contains("MUST-NOT-APPEAR"), "\(name)")

            let replyObj = entry["reply"] as! [String: Any]
            let outcome = replyObj["outcome"] as! String

            if !(entry["request"] is [String: Any]) {
                // Case 42: malformed raw line (requestId and operation are null in reply).
                let head = try JSONDecoder().decode(EngineHelperReplyHead.self, from: replyBytes)
                #expect(head.v == 2 && head.requestId == nil && head.operation == nil && head.outcome == "refused")
                #expect(head.reason == "malformed-envelope")
                refusedCount += 1
                refusedReasons.insert("malformed-envelope")
                continue
            }

            let id = CasesV2.requestId(entry)
            let op = CasesV2.operation(entry)

            if outcome == "refused" {
                let expectedReason = replyObj["reason"] as! String
                let result = EngineHelperCodecV2.head(replyBytes, id: id, operation: op)
                #expect(result.failureValue == .refused(expectedReason), "\(name)")
                #expect(EngineHelperRefusalReason(rawValue: expectedReason) != nil, "known refusal \(expectedReason)")
                refusedCount += 1
                refusedReasons.insert(expectedReason)
                continue
            }

            okCount += 1
            switch op {
            case "hello":
                let hello = try EngineHelperCodecV2.decode(EngineHelperHelloV2.self, replyBytes, id: id, operation: op).get()
                #expect(hello.contractVersion == 2 && hello.operations == EngineHelperContractV2.operations, "\(name)")
                if hello.memoryVault == .ready { #expect(hello.vaultRevision == 15) } else { #expect(hello.vaultRevision == nil) }
            case "runs.list":
                let list = try EngineHelperCodecV2.decode(EngineHelperRunList.self, replyBytes, id: id, operation: op).get()
                #expect(list.runs.count == 1 && list.runs[0].runId == "invented-v2-run-1")
            case "runs.get":
                let detail = try EngineHelperCodecV2.decode(EngineHelperRunDetail.self, replyBytes, id: id, operation: op).get()
                #expect(detail.run.runId == "invented-v2-run-1" && detail.events.count == 3)
            case "bye":
                _ = try EngineHelperCodecV2.decode(EngineHelperByeReply.self, replyBytes, id: id, operation: op).get()
            case "memory.overview":
                let ov = try EngineHelperCodecV2.decode(EngineHelperMemoryOverview.self, replyBytes, id: id, operation: op).get()
                if ov.vaultStatus == .ready {
                    #expect(ov.spaces.count == 3 && ov.counts.memories == 2 && ov.counts.inbox == 3 && ov.counts.trash == 1)
                } else {
                    #expect(ov.vaultStatus == .missing && ov.spaces.isEmpty && ov.counts.memories == 0)
                }
            case "memory.list":
                let list = try EngineHelperCodecV2.decode(EngineHelperMemoryList.self, replyBytes, id: id, operation: op).get()
                if name.contains("limit 1") {
                    #expect(list.memories.count == 1 && list.truncated)
                } else if list.vaultStatus == .ready {
                    #expect(list.memories.count == 2 && list.memories[0].label.kind == "owner said")
                } else {
                    #expect(list.memories.isEmpty)
                }
            case "memory.get":
                let detail = try EngineHelperCodecV2.decode(EngineHelperMemoryDetail.self, replyBytes, id: id, operation: op).get()
                #expect(detail.memory.id == "m-0001" && detail.memory.history.count == 1)
                #expect(detail.memory.recentUndoableOps.map(\.opId) == ["op-0003", "op-0002"])
            case "memory.inbox":
                let inbox = try EngineHelperCodecV2.decode(EngineHelperMemoryInbox.self, replyBytes, id: id, operation: op).get()
                if inbox.vaultStatus == .ready {
                    #expect(inbox.proposals.count == 3)
                    let first = inbox.proposals[0]
                    #expect(first.source == "room" && first.sourceId == "invented-room-1" && first.line == 4)
                    #expect(first.sourceAt == "2026-01-04T09:15:00.000Z")
                } else {
                    #expect(inbox.proposals.isEmpty)
                }
            case "memory.trash":
                let trash = try EngineHelperCodecV2.decode(EngineHelperMemoryTrash.self, replyBytes, id: id, operation: op).get()
                if trash.vaultStatus == .ready {
                    #expect(trash.items.count == 1 && trash.items[0].daysRemaining == 25 && trash.items[0].forgetOpId == "op-0008")
                } else {
                    #expect(trash.items.isEmpty)
                }
            case "memory.search":
                let search = try EngineHelperCodecV2.decode(EngineHelperMemorySearch.self, replyBytes, id: id, operation: op).get()
                if name.contains("confirmed memory") {
                    #expect(!search.abstained && search.hits.count == 1 && search.hits[0].kind == .memory && search.hits[0].confirmed)
                } else if name.contains("unconfirmed record") {
                    #expect(!search.abstained && search.hits.count == 1 && search.hits[0].kind == .record && !search.hits[0].confirmed)
                } else {
                    #expect(search.abstained && search.hits.isEmpty)
                }
            case "memory.decide":
                let dec = try EngineHelperCodecV2.decode(EngineHelperMemoryDecideReply.self, replyBytes, id: id, operation: op).get()
                if name.contains("drop") {
                    #expect(dec.undoableOpIds.isEmpty && dec.memory == nil)
                } else if name.contains("edit") {
                    #expect(dec.undoableOpIds.count == 2 && dec.memory != nil)
                } else {
                    #expect(dec.undoableOpIds.count == 1 && dec.memory?.sensitive == true)
                }
            case "memory.correct", "memory.share", "memory.move", "memory.allowCloud", "memory.restore":
                let mut = try EngineHelperCodecV2.decode(EngineHelperMemoryMutationReply.self, replyBytes, id: id, operation: op).get()
                if op == "memory.restore" {
                    #expect(mut.undoableOpIds.isEmpty)
                } else {
                    #expect(mut.undoableOpIds.count == 1)
                }
            case "memory.forget":
                let f = try EngineHelperCodecV2.decode(EngineHelperMemoryForgetReply.self, replyBytes, id: id, operation: op).get()
                #expect(f.undoableOpIds.count == 1)
            case "memory.undo":
                let u = try EngineHelperCodecV2.decode(EngineHelperMemoryUndoReply.self, replyBytes, id: id, operation: op).get()
                #expect(u.undoneOpId == "op-0020")
            case "memory.pin":
                let p = try EngineHelperCodecV2.decode(EngineHelperMemoryPinReply.self, replyBytes, id: id, operation: op).get()
                #expect(p.memory.pinned)
            case "memory.spaceAdd":
                let s = try EngineHelperCodecV2.decode(EngineHelperMemorySpaceAddReply.self, replyBytes, id: id, operation: op).get()
                #expect(s.space.id == "family-hub" && s.space.kind == .family)
            case "memory.projectAssign":
                let p = try EngineHelperCodecV2.decode(EngineHelperMemoryProjectAssignReply.self, replyBytes, id: id, operation: op).get()
                #expect(p.projects["invented-home"] == "family-hub")
            default:
                Issue.record("Unhandled ok operation \(op) in case \(name)")
            }
        }

        #expect(okCount == 34)
        #expect(refusedCount == 14)
        #expect(refusedReasons.count == 13)
    }

    @Test("Codec v2 refuses actor injection, oversize requests/replies, UTF-16 > 128 id, wrong version, and invariant breaks")
    func codecGuardrails() {
        #expect(EngineHelperCodecV2.requestLine(id: "req-1", operation: "memory.forget", payload: ["actor": "person"]) == nil)
        #expect(EngineHelperCodecV2.requestLine(id: "", operation: "hello", payload: [:]) == nil)
        // 128 astral emoji graphemes = 256 UTF-16 code units (> JS requestId.length 128).
        #expect(EngineHelperCodecV2.requestLine(id: String(repeating: "😀", count: 128), operation: "hello", payload: [:]) == nil)
        #expect(EngineHelperCodecV2.requestLine(id: "req-big", operation: "memory.correct",
                                                payload: ["text": String(repeating: "x", count: 70_000)]) == nil)

        // Reply line over maxReplyBytes rejected as badReply
        let oversizeReply = Data(repeating: 0x20, count: EngineHelperContractV2.maxReplyBytes + 1)
        #expect(EngineHelperCodecV2.head(oversizeReply, id: "r1", operation: "hello").failureValue == .badReply)

        // v1 reply rejected by v2 codec
        let v1Line = Data(#"{"v":1,"requestId":"r1","operation":"hello","outcome":"ok"}"#.utf8)
        #expect(EngineHelperCodecV2.head(v1Line, id: "r1", operation: "hello").failureValue == .badReply)

        // Refused without reason rejected as badReply
        let noReason = Data(#"{"v":2,"requestId":"r1","operation":"hello","outcome":"refused"}"#.utf8)
        #expect(EngineHelperCodecV2.head(noReason, id: "r1", operation: "hello").failureValue == .badReply)

        // Missing vault with non-nil revision or non-empty list rejected as badReply
        let badMissing = Data(#"{"v":2,"requestId":"r1","operation":"memory.overview","outcome":"ok","vaultStatus":"missing","vaultRevision":3,"spaces":[],"projects":{},"counts":{"memories":0,"inbox":0,"trash":0,"records":0}}"#.utf8)
        #expect(EngineHelperCodecV2.decode(EngineHelperMemoryOverview.self, badMissing, id: "r1", operation: "memory.overview").failureValue == .badReply)

        let badMissingOverviewNonEmpty = Data(#"{"v":2,"requestId":"r1","operation":"memory.overview","outcome":"ok","vaultStatus":"missing","vaultRevision":null,"spaces":[{"id":"personal","name":"Personal","kind":"personal"}],"projects":{},"counts":{"memories":0,"inbox":0,"trash":0,"records":0}}"#.utf8)
        #expect(EngineHelperCodecV2.decode(EngineHelperMemoryOverview.self, badMissingOverviewNonEmpty, id: "r1", operation: "memory.overview").failureValue == .badReply)

        // Negative vaultRevision on write reply rejected as badReply
        let badNegRev = Data(#"{"v":2,"requestId":"r1","operation":"memory.undo","outcome":"ok","vaultRevision":-1,"undoneOpId":"op-1"}"#.utf8)
        #expect(EngineHelperCodecV2.decode(EngineHelperMemoryUndoReply.self, badNegRev, id: "r1", operation: "memory.undo").failureValue == .badReply)

        // Out-of-range daysRemaining rejected as badReply
        let badTrash = Data(#"{"v":2,"requestId":"r1","operation":"memory.trash","outcome":"ok","vaultStatus":"ready","vaultRevision":1,"items":[{"id":"m-1","text":"x","forgottenAt":"2026-01-01T00:00:00Z","daysRemaining":45,"forgetOpId":null}],"truncated":false}"#.utf8)
        #expect(EngineHelperCodecV2.decode(EngineHelperMemoryTrash.self, badTrash, id: "r1", operation: "memory.trash").failureValue == .badReply)

        // Every refusal reason has plain English words, and unknown reasons fall back cleanly.
        for reason in EngineHelperRefusalReason.allCases {
            #expect(!reason.plainWords.isEmpty)
            #expect(EngineHelperRefusalReason.plainWords(for: reason.rawValue) == reason.plainWords)
        }
        #expect(EngineHelperRefusalReason.plainWords(for: "future-reason") == "The engine refused that request.")
    }

    @Test("Typed EngineHelperMemoryClient drives all 21 operations end-to-end against vector replies")
    func clientFullLifecycleReplay() async throws {
        let sequenceNames = [
            "hello, sample logbook and ready vault",
            "runs.list under v2",
            "runs.get under v2 (no MUST-NOT-APPEAR payloads)",
            "memory.overview, ready sample vault",
            "memory.list, ready sample vault",
            "memory.get, ready memory with history and recentUndoableOps",
            "memory.inbox, ready sample vault",
            "memory.trash, ready sample vault with daysRemaining and forgetOpId",
            "memory.search, confirmed memory hit in space studio",
            "memory.decide, keep sensitive proposal with save: true",
            "memory.decide, edit proposal returns newest-first undoableOpIds",
            "memory.decide, drop proposal returns empty undoableOpIds",
            "memory.correct, updates memory text and history",
            "memory.pin, pins memory",
            "memory.share, shares one memory with workshop",
            "memory.move, moves memory to workshop/workflow",
            "memory.allowCloud, enables cloud on one memory",
            "memory.undo, reverses allowCloud op",
            "memory.forget, moves memory to Trash",
            "memory.restore, restores memory from Trash with empty undoableOpIds",
            "memory.spaceAdd, adds a family space",
            "memory.projectAssign, maps project to family-hub",
            "bye under v2",
        ]
        let transport = VectorReplayTransport(cases: sequenceNames.map(CasesV2.entry))
        let client = EngineHelperMemoryClient(transport: transport)

        let hello = try await client.hello()
        #expect(hello.contractVersion == 2 && hello.memoryVault == .ready && hello.vaultRevision == 15)
        let runs = try await client.listRuns(limit: 50)
        #expect(runs.runs.count == 1)
        let runDetail = try await client.run(id: "invented-v2-run-1")
        #expect(runDetail.run.runId == "invented-v2-run-1")
        let overview = try await client.overview()
        #expect(overview.counts.inbox == 3)
        let list = try await client.listMemories()
        #expect(list.memories.count == 2)
        let detail = try await client.getMemory(id: "m-0001")
        #expect(detail.memory.history.count == 1)
        let inbox = try await client.inbox()
        #expect(inbox.proposals[0].sourceAt == "2026-01-04T09:15:00.000Z")
        let trash = try await client.trash()
        #expect(trash.items[0].daysRemaining == 25)
        let search = try await client.search(query: "Tuesday", space: "studio", limit: 10)
        #expect(search.hits.count == 1 && search.hits[0].confirmed)
        let kept = try await client.decide(expectedRevision: 15, proposalId: "m-0004", action: .keep, save: true)
        #expect(kept.vaultRevision == 16)
        let edited = try await client.decide(expectedRevision: 16, proposalId: "m-0005", action: .edit, text: "Invented Studio uses warm slate headers.")
        #expect(edited.undoableOpIds.count == 2)
        let dropped = try await client.decide(expectedRevision: 17, proposalId: "m-0006", action: .drop)
        #expect(dropped.memory == nil && dropped.undoableOpIds.isEmpty)
        let corrected = try await client.correct(expectedRevision: 18, memoryId: "m-0002", text: "Invented Studio prefers short numbered checklists.")
        #expect(corrected.vaultRevision == 19)
        let pinned = try await client.pin(expectedRevision: 19, memoryId: "m-0002", pinned: true)
        #expect(pinned.memory.pinned)
        let shared = try await client.share(expectedRevision: 20, memoryId: "m-0002", spaceId: "workshop")
        #expect(shared.vaultRevision == 21)
        let moved = try await client.move(expectedRevision: 21, memoryId: "m-0002", spaceId: "workshop", subject: "workflow")
        #expect(moved.vaultRevision == 22)
        let cloud = try await client.allowCloud(expectedRevision: 22, memoryId: "m-0002")
        #expect(cloud.memory.cloud)
        let undone = try await client.undo(expectedRevision: 23, opId: "op-0020")
        #expect(undone.undoneOpId == "op-0020")
        let forgotten = try await client.forget(expectedRevision: 24, memoryId: "m-0002")
        #expect(forgotten.undoableOpIds.count == 1)
        let restored = try await client.restore(expectedRevision: 25, memoryId: "m-0003")
        #expect(restored.undoableOpIds.isEmpty)
        let added = try await client.addSpace(expectedRevision: 26, id: "family-hub", name: "Invented Family", kind: .family)
        #expect(added.space.id == "family-hub")
        let assigned = try await client.assignProject(expectedRevision: 27, project: "invented-home", spaceId: "family-hub")
        #expect(assigned.projects["invented-home"] == "family-hub")
        _ = try await client.bye()

        // Verify every request sent v: 2 and never included an `actor` key.
        #expect(transport.sentRequests.count == sequenceNames.count)
        for req in transport.sentRequests {
            #expect(req["v"] as? Int == 2)
            let payload = req["payload"] as! [String: Any]
            #expect(!payload.keys.contains("actor"))
        }
    }

    @Test("handshake preserves mismatched contractVersion and rejects missing operations")
    func helloRejectsContractMismatch() async throws {
        let wrongVer = Data(#"{"v":2,"requestId":"id-1","operation":"hello","outcome":"ok","name":"helper","helperVersion":"0.1.0","contractVersion":3,"operations":["hello","bye"],"logbook":"ready","memoryVault":"ready","vaultRevision":0}"#.utf8)
        let client1 = EngineHelperMemoryClient(transport: RawLineTransport(response: wrongVer), idGenerator: { "id-1" })
        #expect(try await client1.handshake() == .versionMismatch(seen: 3))
        await #expect(throws: EngineHelperError.badReply) {
            _ = try await client1.hello()
        }

        let shortOps = Data(#"{"v":2,"requestId":"id-2","operation":"hello","outcome":"ok","name":"helper","helperVersion":"0.1.0","contractVersion":2,"operations":["hello","bye"],"logbook":"ready","memoryVault":"ready","vaultRevision":0}"#.utf8)
        let client2 = EngineHelperMemoryClient(transport: RawLineTransport(response: shortOps), idGenerator: { "id-2" })
        await #expect(throws: EngineHelperError.badReply) {
            _ = try await client2.handshake()
        }
    }

    @Test("Concurrent client calls serialize strictly one exchange at a time and recover after transport errors")
    func concurrentCallsSerializeExchanges() async throws {
        final class SerialCheckingTransport: EngineHelperV2Transport, @unchecked Sendable {
            private let lock = NSLock()
            private var active = 0
            private(set) var maxConcurrent = 0
            private(set) var completedOperations: [String] = []
            private let failOperation: String?

            init(failOperation: String? = nil) {
                self.failOperation = failOperation
            }

            func exchange(_ requestLine: Data) async throws -> Data {
                let trimmed = requestLine.last == 0x0A ? requestLine.dropLast() : requestLine[...]
                let req = try JSONSerialization.jsonObject(with: Data(trimmed)) as! [String: Any]
                let op = req["operation"] as! String
                let id = req["requestId"] as! String

                lock.withLock {
                    active += 1
                    if active > maxConcurrent { maxConcurrent = active }
                }

                defer {
                    lock.withLock {
                        active -= 1
                    }
                }

                try? await Task.sleep(for: .milliseconds(25))

                if op == failOperation {
                    throw EngineHelperError.stopped
                }

                lock.withLock {
                    completedOperations.append(op)
                }

                let caseName: String
                switch op {
                case "memory.overview": caseName = "memory.overview, ready sample vault"
                case "memory.list": caseName = "memory.list, ready sample vault"
                case "memory.inbox": caseName = "memory.inbox, ready sample vault"
                case "memory.trash": caseName = "memory.trash, ready sample vault with daysRemaining and forgetOpId"
                default: caseName = "bye under v2"
                }
                var reply = CasesV2.entry(caseName)["reply"] as! [String: Any]
                reply["requestId"] = id
                return try JSONSerialization.data(withJSONObject: reply)
            }
        }

        let transport = SerialCheckingTransport()
        let client = EngineHelperMemoryClient(transport: transport)

        async let ov = client.overview()
        async let list = client.listMemories()
        async let inbox = client.inbox()
        async let trash = client.trash()
        let (r1, r2, r3, r4) = try await (ov, list, inbox, trash)
        #expect(r1.counts.inbox == 3)
        #expect(r2.memories.count == 2)
        #expect(r3.proposals.count == 3)
        #expect(r4.items.count == 1)
        #expect(transport.maxConcurrent == 1, "transport must never see overlapping exchanges")
        #expect(transport.completedOperations.count == 4)

        // Verify a failing exchange still releases the turn for the next queued caller.
        let failingTransport = SerialCheckingTransport(failOperation: "memory.overview")
        let client2 = EngineHelperMemoryClient(transport: failingTransport)
        let firstTask = Task { try await client2.overview() }
        let secondTask = Task { try await client2.inbox() }
        await #expect(throws: EngineHelperError.stopped) { _ = try await firstTask.value }
        let secondInbox = try await secondTask.value
        #expect(secondInbox.proposals.count == 3)
        #expect(failingTransport.maxConcurrent == 1)
    }
}

@Suite("Engine helper memory settings: real-vault prefix, symlink, and keychain refusals")
struct EngineHelperMemorySettingsTests {
    @Test("Unset paths return .notSet so Runs keeps working in v1")
    func unsetPaths() {
        let realVault = "/invented/real/memory-vault"
        let realDb = "/invented/real/memory.db"
        #expect(EngineHelperMemorySettings(vaultDir: "", memoryDbPath: "/invented/memory.db")
            .refusal(realVaultDir: realVault, realMemoryDbPath: realDb) == .notSet)
        #expect(EngineHelperMemorySettings(vaultDir: "   ", memoryDbPath: "/invented/memory.db")
            .refusal(realVaultDir: realVault, realMemoryDbPath: realDb) == .notSet)
        #expect(EngineHelperMemorySettings(vaultDir: "/invented/vault", memoryDbPath: "")
            .refusal(realVaultDir: realVault, realMemoryDbPath: realDb) == .notSet)
        #expect(EngineHelperMemorySettings(vaultDir: "", memoryDbPath: "")
            .refusal(realVaultDir: realVault, realMemoryDbPath: realDb) == .notSet)
    }

    @Test("Real vault (exact, nested non-existent subdir, symlink, .. traversal), real memory.db, and real keychain are refused")
    func realVaultAndKeychainRefusals() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("invented-mem-settings-\(UUID().uuidString.lowercased())")
        defer { try? FileManager.default.removeItem(at: root) }

        let realRoot = root.appendingPathComponent("real-tca")
        let realVault = realRoot.appendingPathComponent("memory-vault")
        let realDb = realRoot.appendingPathComponent("memory.db")
        try FileManager.default.createDirectory(at: realVault, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: realDb.path, contents: Data())

        let vaultLink = root.appendingPathComponent("link-to-real-vault")
        try FileManager.default.createSymbolicLink(at: vaultLink, withDestinationURL: realVault)
        let dbLink = root.appendingPathComponent("link-to-real-db")
        try FileManager.default.createSymbolicLink(at: dbLink, withDestinationURL: realDb)

        let testVault = root.appendingPathComponent("real-tca/memory-vault-test")
        let testDb = root.appendingPathComponent("test/memory.db")

        func check(_ vault: String, _ db: String, keys: EngineHelperKeysMode = .testKeychain) -> EngineHelperMemorySettingsRefusal? {
            EngineHelperMemorySettings(vaultDir: vault, memoryDbPath: db, keysMode: keys)
                .refusal(realVaultDir: realVault.path, realMemoryDbPath: realDb.path)
        }

        // Exact real vault, direct subdir, deep non-existent subdir, symlink, symlink+subdir, .. traversal
        #expect(check(realVault.path, testDb.path) == .refusedRealVault)
        #expect(check(realVault.path + "/", testDb.path) == .refusedRealVault)
        #expect(check(realVault.appendingPathComponent("child").path, testDb.path) == .refusedRealVault)
        #expect(check(realVault.appendingPathComponent("deep/nested/missing").path, testDb.path) == .refusedRealVault)
        #expect(check(vaultLink.path, testDb.path) == .refusedRealVault)
        #expect(check(vaultLink.appendingPathComponent("nested/missing").path, testDb.path) == .refusedRealVault)
        #expect(check(realRoot.path + "/../real-tca/memory-vault", testDb.path) == .refusedRealVault)
        #expect(check(testVault.path, realVault.appendingPathComponent("memory.db").path) == .refusedRealVault)

        // Exact real memory.db and symlink
        #expect(check(testVault.path, realDb.path) == .refusedRealMemoryDb)
        #expect(check(testVault.path, dbLink.path) == .refusedRealMemoryDb)

        // Real keychain refused in Test mode
        #expect(check(testVault.path, testDb.path, keys: .keychain) == .refusedRealKeychain)

        // Relative paths refused
        #expect(check("relative/vault", testDb.path) == .invalidPath)
        #expect(check(testVault.path, "relative/memory.db") == .invalidPath)

        // Sibling prefix (`memory-vault-test`) and isolated test DB with test-keychain are allowed!
        #expect(check(testVault.path, testDb.path, keys: .testKeychain) == nil)
        #expect(check(testVault.path, testDb.path, keys: .memory) == nil)

        // Untrimmed whitespace or newlines are refused so raw paths match LaunchRules verbatim.
        #expect(check(" " + testVault.path, testDb.path) == .invalidPath)
        #expect(check(testVault.path + "\n", testDb.path) == .invalidPath)
        #expect(check(testVault.path, testDb.path + " ") == .invalidPath)

        // Symlink + `..` traversal resolves symlink FIRST, catching traversal into realVault.
        let childDir = realVault.appendingPathComponent("existing-child")
        try FileManager.default.createDirectory(at: childDir, withIntermediateDirectories: true)
        let childLink = root.appendingPathComponent("link-to-child")
        try FileManager.default.createSymbolicLink(at: childLink, withDestinationURL: childDir)
        #expect(check(childLink.path + "/../missing-sibling", testDb.path) == .refusedRealVault)

        // Symlink loops fail closed as .invalidPath.
        let loopA = root.appendingPathComponent("loop-a")
        let loopB = root.appendingPathComponent("loop-b")
        try FileManager.default.createSymbolicLink(at: loopA, withDestinationURL: loopB)
        try FileManager.default.createSymbolicLink(at: loopB, withDestinationURL: loopA)
        #expect(check(loopA.path, testDb.path) == .invalidPath)
    }

    @Test("APFS case-insensitive variants and dangling symlinks to non-existent real vault/db are refused")
    func apfsCaseAndDanglingSymlinkRefusals() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("invented-mem-dangling-\(UUID().uuidString.lowercased())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // Non-existent real ~/.tca directory, vault, and memory.db
        let missingRealTca = root.appendingPathComponent("missing-tca")
        let missingRealVault = missingRealTca.appendingPathComponent("memory-vault")
        let missingRealDb = missingRealTca.appendingPathComponent("memory.db")
        let testVault = root.appendingPathComponent("isolated-vault")
        let testDb = root.appendingPathComponent("isolated.db")

        func check(_ vault: String, _ db: String) -> EngineHelperMemorySettingsRefusal? {
            EngineHelperMemorySettings(vaultDir: vault, memoryDbPath: db, keysMode: .testKeychain)
                .refusal(realVaultDir: missingRealVault.path, realMemoryDbPath: missingRealDb.path)
        }

        // Case-insensitive variants on non-existent targets (macOS APFS guard)
        #expect(check(missingRealTca.appendingPathComponent("MEMORY-VAULT").path, testDb.path) == .refusedRealVault)
        #expect(check(missingRealTca.appendingPathComponent("MEMORY-VAULT/sub").path, testDb.path) == .refusedRealVault)
        #expect(check(root.appendingPathComponent("MISSING-TCA/memory-vault").path, testDb.path) == .refusedRealVault)
        #expect(check(testVault.path, missingRealTca.appendingPathComponent("MEMORY.DB").path) == .refusedRealMemoryDb)

        // Dangling leaf symlink to non-existent real vault & real db
        let danglingVaultLink = root.appendingPathComponent("dangling-vault-link")
        try FileManager.default.createSymbolicLink(at: danglingVaultLink, withDestinationURL: missingRealVault)
        let danglingDbLink = root.appendingPathComponent("dangling-db-link")
        try FileManager.default.createSymbolicLink(at: danglingDbLink, withDestinationURL: missingRealDb)
        #expect(check(danglingVaultLink.path, testDb.path) == .refusedRealVault)
        #expect(check(danglingVaultLink.appendingPathComponent("sub").path, testDb.path) == .refusedRealVault)
        #expect(check(testVault.path, danglingDbLink.path) == .refusedRealMemoryDb)

        // Dangling intermediate symlink (`tca-link -> missing-tca`)
        let danglingTcaLink = root.appendingPathComponent("dangling-tca-link")
        try FileManager.default.createSymbolicLink(at: danglingTcaLink, withDestinationURL: missingRealTca)
        #expect(check(danglingTcaLink.appendingPathComponent("memory-vault").path, testDb.path) == .refusedRealVault)
        #expect(check(danglingTcaLink.appendingPathComponent("MEMORY-VAULT/deep").path, testDb.path) == .refusedRealVault)
        #expect(check(testVault.path, danglingTcaLink.appendingPathComponent("memory.db").path) == .refusedRealMemoryDb)

        // Invalid reference realVaultDir fails closed
        #expect(EngineHelperMemorySettings(vaultDir: testVault.path, memoryDbPath: testDb.path)
            .refusal(realVaultDir: "relative-invalid", realMemoryDbPath: missingRealDb.path) == .invalidPath)
    }

    @Test("Contract v1 helper replying unsupported-version on hello reports versionMismatch(seen: 1)")
    func v1UnsupportedVersionHandshakeReportsMismatch() async throws {
        final class V1ReplyTransport: EngineHelperV2Transport, @unchecked Sendable {
            func exchange(_ requestLine: Data) async throws -> Data {
                let req = try JSONSerialization.jsonObject(with: requestLine) as? [String: Any]
                let id = req?["requestId"] as? String ?? "req-unknown"
                let reply: [String: Any] = [
                    "v": 1,
                    "requestId": id,
                    "operation": "hello",
                    "outcome": "refused",
                    "reason": "unsupported-version",
                ]
                return try JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])
            }
        }
        let client = EngineHelperMemoryClient(transport: V1ReplyTransport(), idGenerator: { "req-v1-mismatch" })
        let result = try await client.handshake()
        #expect(result == .versionMismatch(seen: 1))
    }

    @Test("LaunchRules pins Contract v2 argv, preserves v1, and refuses --keys keychain")
    func contractV2LaunchRulePinsAllowedArgsAndRefusesRealKeychain() {
        let v1 = EngineHelperCommandLineRule.arguments(
            nodePath: "/usr/local/bin/node",
            helperPath: "/opt/invented/main.js",
            logbookPath: "/tmp/invented/trace.db"
        )
        #expect(EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: v1))

        let v2 = EngineHelperCommandLineRule.argumentsV2(
            nodePath: "/usr/local/bin/node",
            helperPath: "/opt/invented/main.js",
            logbookPath: "/tmp/invented/trace.db",
            vaultDir: "/tmp/invented/vault",
            memoryDbPath: "/tmp/invented/memory.db",
            keysMode: "test-keychain"
        )
        #expect(EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: v2))

        let v2Stop = EngineHelperCommandLineRule.argumentsV2(
            nodePath: "/usr/local/bin/node",
            helperPath: "/opt/invented/main.js",
            logbookPath: "/tmp/invented/trace.db",
            vaultDir: "/tmp/invented/vault",
            memoryDbPath: "/tmp/invented/memory.db",
            keysMode: "memory",
            stopAnswering: true
        )
        #expect(EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: v2Stop))

        let badKeychain = EngineHelperCommandLineRule.argumentsV2(
            nodePath: "/usr/local/bin/node",
            helperPath: "/opt/invented/main.js",
            logbookPath: "/tmp/invented/trace.db",
            vaultDir: "/tmp/invented/vault",
            memoryDbPath: "/tmp/invented/memory.db",
            keysMode: "keychain"
        )
        #expect(!EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: badKeychain))

        let badTraversal = EngineHelperCommandLineRule.argumentsV2(
            nodePath: "/usr/local/bin/node",
            helperPath: "/opt/invented/main.js",
            logbookPath: "/tmp/invented/trace.db",
            vaultDir: "/tmp/invented/../real-vault",
            memoryDbPath: "/tmp/invented/memory.db",
            keysMode: "test-keychain"
        )
        #expect(!EngineHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: badTraversal))
    }

    @Test("EngineHelperSettings allows v1 fallback when memory unset, and refuses starting against real vault/db")
    func engineHelperSettingsMemoryRefusalAndFallback() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("invented-settings-\(UUID().uuidString.lowercased())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let fakeNode = root.appendingPathComponent("node")
        try Data("#!/bin/sh\n".utf8).write(to: fakeNode)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeNode.path)
        let fakeHelper = root.appendingPathComponent("main.js")
        try Data("// invented\n".utf8).write(to: fakeHelper)

        let realLogbook = root.appendingPathComponent("real-trace.db").path
        let realVault = root.appendingPathComponent("real-vault").path
        let realMemDb = root.appendingPathComponent("real-memory.db").path
        let testLogbook = root.appendingPathComponent("test-trace.db").path
        let testVault = root.appendingPathComponent("test-vault").path
        let testMemDb = root.appendingPathComponent("test-memory.db").path

        // Unset memory -> helper allowed in v1 mode (validatedMemoryLaunch == nil).
        let unset = EngineHelperSettings(nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: testLogbook, memory: nil)
        #expect(unset.refusal(realLogbook: realLogbook, realVaultDir: realVault, realMemoryDbPath: realMemDb) == nil)
        #expect(unset.validatedMemoryLaunch(realVaultDir: realVault, realMemoryDbPath: realMemDb) == nil)

        // Half-set memory with valid isolated path -> helper still allowed in v1 mode (validatedMemoryLaunch == nil).
        let halfSet = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: testLogbook,
            memory: EngineHelperMemorySettings(vaultDir: testVault, memoryDbPath: "", keysMode: .testKeychain)
        )
        #expect(halfSet.refusal(realLogbook: realLogbook, realVaultDir: realVault, realMemoryDbPath: realMemDb) == nil)
        #expect(halfSet.validatedMemoryLaunch(realVaultDir: realVault, realMemoryDbPath: realMemDb) == nil)

        // Half-set memory pointing at real vault, real memory.db, relative path, or real Keychain -> refuses startup with exact reason!
        let halfRealVault = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: testLogbook,
            memory: EngineHelperMemorySettings(vaultDir: realVault + "/sub", memoryDbPath: "", keysMode: .testKeychain)
        )
        #expect(halfRealVault.memory?.refusal(realVaultDir: realVault, realMemoryDbPath: realMemDb) == .refusedRealVault)
        #expect(halfRealVault.refusal(realLogbook: realLogbook, realVaultDir: realVault, realMemoryDbPath: realMemDb) == .memoryRefused(.refusedRealVault))

        let halfRealDb = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: testLogbook,
            memory: EngineHelperMemorySettings(vaultDir: "", memoryDbPath: realMemDb, keysMode: .testKeychain)
        )
        #expect(halfRealDb.memory?.refusal(realVaultDir: realVault, realMemoryDbPath: realMemDb) == .refusedRealMemoryDb)
        #expect(halfRealDb.refusal(realLogbook: realLogbook, realVaultDir: realVault, realMemoryDbPath: realMemDb) == .memoryRefused(.refusedRealMemoryDb))

        let halfRelative = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: testLogbook,
            memory: EngineHelperMemorySettings(vaultDir: "relative/vault", memoryDbPath: "", keysMode: .testKeychain)
        )
        #expect(halfRelative.memory?.refusal(realVaultDir: realVault, realMemoryDbPath: realMemDb) == .invalidPath)
        #expect(halfRelative.refusal(realLogbook: realLogbook, realVaultDir: realVault, realMemoryDbPath: realMemDb) == .memoryRefused(.invalidPath))

        let emptyRealKeychain = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: testLogbook,
            memory: EngineHelperMemorySettings(vaultDir: "", memoryDbPath: "", keysMode: .keychain)
        )
        #expect(emptyRealKeychain.memory?.refusal(realVaultDir: realVault, realMemoryDbPath: realMemDb) == .refusedRealKeychain)
        #expect(emptyRealKeychain.refusal(realLogbook: realLogbook, realVaultDir: realVault, realMemoryDbPath: realMemDb) == .memoryRefused(.refusedRealKeychain))

        // Real vault -> refuses to start helper with exact refusal reason.
        let hitRealVault = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: testLogbook,
            memory: EngineHelperMemorySettings(vaultDir: realVault + "/sub", memoryDbPath: testMemDb, keysMode: .testKeychain)
        )
        #expect(hitRealVault.refusal(realLogbook: realLogbook, realVaultDir: realVault, realMemoryDbPath: realMemDb) == .memoryRefused(.refusedRealVault))
        #expect(hitRealVault.validatedMemoryLaunch(realVaultDir: realVault, realMemoryDbPath: realMemDb) == nil)
        #expect(EngineHelperStatus.memoryRefused(.refusedRealVault).line.contains(EngineHelperMemorySettingsRefusal.refusedRealVault.plainWords))

        // Valid isolated test paths -> allowed in Contract v2 with --keys test-keychain.
        let validV2 = EngineHelperSettings(
            nodePath: fakeNode.path, helperPath: fakeHelper.path, logbookPath: testLogbook,
            memory: EngineHelperMemorySettings(vaultDir: testVault, memoryDbPath: testMemDb, keysMode: .testKeychain)
        )
        #expect(validV2.refusal(realLogbook: realLogbook, realVaultDir: realVault, realMemoryDbPath: realMemDb) == nil)
        let launch = validV2.validatedMemoryLaunch(realVaultDir: realVault, realMemoryDbPath: realMemDb)
        #expect(launch == EngineHelperMemoryLaunch(vaultDir: testVault, memoryDbPath: testMemDb, keysMode: "test-keychain"))

        // EngineHelperStatus.line(expectedVersion:) formats version mismatch with expected version.
        #expect(EngineHelperStatus.versionMismatch(seen: 1).line(expectedVersion: 2)
            == "Engine: version 1 doesn't match this app's version 2")
        #expect(EngineHelperStatus.versionMismatch(seen: 2).line
            == "Engine: version 2 doesn't match this app's version 1")
    }
}

@Suite("Engine helper client v2: live Connection under the real supervisor", .enabled(if: Node.path != nil), .serialized)
struct EngineHelperV2LiveTests {
    private static let fakeV2HelperSource = #"""
    import { readFileSync } from "node:fs";
    import { createInterface } from "node:readline";
    const args = process.argv.slice(2);
    const flag = (name) => {
      const idx = args.indexOf(name);
      return idx >= 0 ? (args[idx + 1] ?? "") : "";
    };
    const db = flag("--db");
    const vault = flag("--vault");
    const memDb = flag("--memory-db");
    const keys = flag("--keys");
    const contract = flag("--contract");
    const doc = JSON.parse(readFileSync(new URL("./engine-helper-v2.json", import.meta.url), "utf8"));
    const findCase = (name) => doc.cases.find((c) => c.name === name);
    const send = (obj) => process.stdout.write(JSON.stringify(obj) + "\n");
    const rl = createInterface({ input: process.stdin });
    rl.on("line", (line) => {
      const req = JSON.parse(line);
      if (db.includes("v1-mismatch") && req.operation === "hello") {
        send({ v: 1, requestId: req.requestId, operation: "hello", outcome: "refused", reason: "unsupported-version" });
        return;
      }
      if (db.includes("v1-mode")) {
        if (req.operation === "hello") {
          send({ v: 1, requestId: req.requestId, operation: "hello", outcome: "ok", name: "fake-v1", helperVersion: "0.1.0", contractVersion: 1, operations: ["hello", "runs.list", "runs.get", "bye"], logbook: "ready" });
          return;
        }
        if (req.operation === "runs.list") {
          send({ v: 1, requestId: req.requestId, operation: "runs.list", outcome: "ok", logbook: "ready", runs: [], truncated: false });
          return;
        }
        if (req.operation === "bye") {
          send({ v: 1, requestId: req.requestId, operation: "bye", outcome: "ok" });
          process.exit(0);
        }
      }
      // Verify strict Contract v2 CLI flags on launch.
      if (contract !== "2" || !vault || !memDb || (keys !== "memory" && keys !== "test-keychain")) {
        send({ v: 2, requestId: req.requestId, operation: req.operation, outcome: "refused", reason: "invalid-payload" });
        return;
      }
      if (db.includes("bad-v2-reply") && req.operation === "memory.overview") {
        process.stdout.write("not-json\n");
        return;
      }
      if (req.operation === "hello") {
        const reply = { ...findCase("hello, sample logbook and ready vault").reply, requestId: req.requestId };
        send(reply);
        return;
      }
      if (req.operation === "runs.list") {
        const reply = { ...findCase("runs.list under v2").reply, requestId: req.requestId };
        send(reply);
        return;
      }
      if (req.operation === "memory.overview") {
        const reply = { ...findCase("memory.overview, ready sample vault").reply, requestId: req.requestId };
        send(reply);
        return;
      }
      if (req.operation === "memory.list") {
        // Strict key + limit clamp verification (matches memory.ts onlyKeys(["space", "limit"]) & max 200).
        const allowed = new Set(["space", "limit"]);
        for (const key of Object.keys(req.payload)) {
          if (!allowed.has(key)) {
            send({ v: 2, requestId: req.requestId, operation: req.operation, outcome: "refused", reason: "unknown-field" });
            return;
          }
        }
        if (req.payload.limit !== undefined && (req.payload.limit < 1 || req.payload.limit > 200)) {
          send({ v: 2, requestId: req.requestId, operation: req.operation, outcome: "refused", reason: "invalid-payload" });
          return;
        }
        const reply = { ...findCase("memory.list, ready sample vault").reply, requestId: req.requestId };
        send(reply);
        return;
      }
      if (req.operation === "memory.get") {
        // Strict key check: must send "memoryId", never "id".
        const keysSent = Object.keys(req.payload);
        if (keysSent.length !== 1 || keysSent[0] !== "memoryId") {
          send({ v: 2, requestId: req.requestId, operation: req.operation, outcome: "refused", reason: "unknown-field" });
          return;
        }
        const reply = { ...findCase("memory.get, ready memory with history and recentUndoableOps").reply, requestId: req.requestId };
        send(reply);
        return;
      }
      if (req.operation === "memory.search") {
        if (req.payload.limit !== undefined && (req.payload.limit < 1 || req.payload.limit > 50)) {
          send({ v: 2, requestId: req.requestId, operation: req.operation, outcome: "refused", reason: "invalid-payload" });
          return;
        }
        const reply = { ...findCase("memory.search, confirmed memory hit in space studio").reply, requestId: req.requestId };
        send(reply);
        return;
      }
      if (req.operation === "memory.spaceAdd") {
        const expected = ["expectedRevision", "id", "kind", "name"];
        const actual = Object.keys(req.payload).sort();
        if (JSON.stringify(actual) !== JSON.stringify(expected) || !["business", "family"].includes(req.payload.kind)) {
          send({ v: 2, requestId: req.requestId, operation: req.operation, outcome: "refused", reason: "invalid-payload" });
          return;
        }
        const reply = { ...findCase("memory.spaceAdd, adds a family space").reply, requestId: req.requestId };
        send(reply);
        return;
      }
      if (req.operation === "memory.correct") {
        send({ v: 2, requestId: req.requestId, operation: req.operation, outcome: "refused", reason: "revision-conflict" });
        return;
      }
      if (req.operation === "bye") {
        send({ v: 2, requestId: req.requestId, operation: "bye", outcome: "ok" });
        process.exit(0);
      }
      send({ v: 2, requestId: req.requestId, operation: req.operation, outcome: "refused", reason: "unknown-operation" });
    });
    rl.on("close", () => process.exit(0));
    """#

    private struct V2Setup {
        let root: URL
        let helper: String
        let work: URL
        let token: String

        func path(_ name: String) -> String { root.appendingPathComponent(name).path }

        func processes() -> [String] {
            let pipe = Pipe()
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            task.arguments = ["-f", token]
            task.standardOutput = pipe
            try? task.run()
            task.waitUntilExit()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return text.split(separator: "\n").map(String.init)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private static func makeSetup() throws -> V2Setup {
        let token = "invented-engine-v2-\(UUID().uuidString.lowercased())"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(token)
        let work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        _ = chmod(root.path, 0o700)
        _ = chmod(work.path, 0o700)
        let helper = root.appendingPathComponent("fake-v2-helper.mjs")
        try fakeV2HelperSource.write(to: helper, atomically: true, encoding: .utf8)
        try CasesV2.data.write(to: root.appendingPathComponent("engine-helper-v2.json"))
        return V2Setup(root: root, helper: helper.path, work: work, token: token)
    }

    @Test("Live Contract v2 launch verifies wire payloads (memoryId, spaceAdd id, limit clamps), refusals, and clean stop")
    func liveV2HappyPathAndWirePayloads() async throws {
        let setup = try Self.makeSetup()
        defer { setup.remove() }

        let settings = EngineHelperSettings(
            nodePath: Node.path!,
            helperPath: setup.helper,
            logbookPath: setup.path("invented-v2-trace.db"),
            memory: EngineHelperMemorySettings(
                vaultDir: setup.path("invented-vault"),
                memoryDbPath: setup.path("invented-memory.db"),
                keysMode: .memory
            )
        )
        let conn = EngineHelperConnection(
            settings: settings,
            supervisorPath: Built.supervisor,
            workParent: setup.work,
            realLogbook: "/invented/real/trace.db",
            realVaultDir: "/invented/real/memory-vault",
            realMemoryDbPath: "/invented/real/memory.db"
        )

        #expect(await conn.start() == .running(version: "0.1.0"))
        #expect(await conn.activeContractVersion == 2)
        #expect(await conn.expectedContractVersion == 2)

        let runs = try await conn.listRuns()
        #expect(runs.runs.count == 1)
        let ov = try await conn.memoryOverview()
        #expect(ov.counts.inbox == 3)
        // Clamps limit=999 -> 200 and omits disallowed keys.
        let list = try await conn.memoryList(space: "studio", limit: 999)
        #expect(list.memories.count == 2)
        // Sends "memoryId" on the wire, never "id".
        let detail = try await conn.memoryGet(id: "m-0001")
        #expect(detail.memory.id == "m-0001")
        // Clamps search limit=999 -> 50.
        let search = try await conn.memorySearch(query: "Tuesday", space: "studio", limit: 999)
        #expect(search.hits.count == 1)
        // Sends "id", "name", "kind" with EngineHelperAddableSpaceKind.
        let added = try await conn.memorySpaceAdd(expectedRevision: 26, id: "family-hub", name: "Invented Family", kind: .family)
        #expect(added.space.id == "family-hub")

        // Refusal keeps the live v2 helper running.
        await #expect(throws: EngineHelperError.refused("revision-conflict")) {
            _ = try await conn.memoryCorrect(expectedRevision: 1, memoryId: "m-0001", text: "Updated")
        }
        #expect(await conn.status == .running(version: "0.1.0"))

        await conn.stop()
        #expect(await conn.status == .stopped)
        #expect(await waitUntil(seconds: 10) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("Live Contract v2 start against a v1 unsupported-version helper reports versionMismatch(seen: 1) with expectedContractVersion == 2")
    func liveV2AgainstV1UnsupportedVersion() async throws {
        let setup = try Self.makeSetup()
        defer { setup.remove() }

        let settings = EngineHelperSettings(
            nodePath: Node.path!,
            helperPath: setup.helper,
            logbookPath: setup.path("invented-v1-mismatch.db"),
            memory: EngineHelperMemorySettings(
                vaultDir: setup.path("invented-vault"),
                memoryDbPath: setup.path("invented-memory.db"),
                keysMode: .memory
            )
        )
        let conn = EngineHelperConnection(
            settings: settings,
            supervisorPath: Built.supervisor,
            workParent: setup.work,
            realLogbook: "/invented/real/trace.db",
            realVaultDir: "/invented/real/memory-vault",
            realMemoryDbPath: "/invented/real/memory.db"
        )

        #expect(await conn.start() == .versionMismatch(seen: 1))
        #expect(await conn.expectedContractVersion == 2)
        #expect(await conn.status.line(expectedVersion: 2) == "Engine: version 1 doesn't match this app's version 2")
        #expect(await waitUntil(seconds: 10) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("Live Contract v1 connection refuses memory ops with memory-not-set while Runs continues")
    func liveV1RefusesMemoryNotSet() async throws {
        let setup = try Self.makeSetup()
        defer { setup.remove() }

        let settings = EngineHelperSettings(
            nodePath: Node.path!,
            helperPath: setup.helper,
            logbookPath: setup.path("invented-v1-mode.db"),
            memory: nil
        )
        let conn = EngineHelperConnection(
            settings: settings,
            supervisorPath: Built.supervisor,
            workParent: setup.work,
            realLogbook: "/invented/real/trace.db",
            realVaultDir: "/invented/real/memory-vault",
            realMemoryDbPath: "/invented/real/memory.db"
        )

        #expect(await conn.start() == .running(version: "0.1.0"))
        #expect(await conn.activeContractVersion == 1)
        await #expect(throws: EngineHelperError.refused("memory-not-set")) {
            _ = try await conn.memoryOverview()
        }
        #expect(await conn.status == .running(version: "0.1.0"))
        _ = try await conn.listRuns()
        await conn.stop()
        #expect(await waitUntil(seconds: 10) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("Live Contract v2 bad reply ends helper as stopped and leaves no process behind")
    func liveV2BadReplyEndsHelper() async throws {
        let setup = try Self.makeSetup()
        defer { setup.remove() }

        let settings = EngineHelperSettings(
            nodePath: Node.path!,
            helperPath: setup.helper,
            logbookPath: setup.path("invented-bad-v2-reply.db"),
            memory: EngineHelperMemorySettings(
                vaultDir: setup.path("invented-vault"),
                memoryDbPath: setup.path("invented-memory.db"),
                keysMode: .memory
            )
        )
        let conn = EngineHelperConnection(
            settings: settings,
            supervisorPath: Built.supervisor,
            workParent: setup.work,
            realLogbook: "/invented/real/trace.db",
            realVaultDir: "/invented/real/memory-vault",
            realMemoryDbPath: "/invented/real/memory.db"
        )

        #expect(await conn.start() == .running(version: "0.1.0"))
        await #expect(throws: EngineHelperError.badReply) {
            _ = try await conn.memoryOverview()
        }
        #expect(await conn.status == .stopped)
        #expect(await waitUntil(seconds: 10) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }
}
