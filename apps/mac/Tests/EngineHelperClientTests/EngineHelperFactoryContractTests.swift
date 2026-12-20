import CryptoKit
import Darwin
import Foundation
@testable import EngineHelperClient
import ParticipantSupervisorCore
import Testing

// Contract v5 Swift types, codec, 120 pinned shared vectors, EngineHelperFactoryClient
// FIFO actor round-trips, requirement-ID helpers, and EngineHelperFactorySettings
// fail-closed guards (docs/plans/engine-join-factory.md,
// docs/engine-helper-contract-v5.md, docs/engine-helper-v5.json).
// Invented data only; never touches real ~/.tca, real ~/.dpi, or real Keychain.

private enum CasesV5 {
    static let docsURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("../../../../docs/engine-helper-v5.json")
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

    static var nativeOnly: [String] {
        root["nativeOnly"] as! [String]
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

private final class RecordingV5Transport: EngineHelperV3Transport, @unchecked Sendable {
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

private func makeFactoryTestDir(prefix: String = "eh-v5-test-") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeIsolatedV5Stores(root: URL) -> (
    logbook: String,
    memory: EngineHelperMemorySettings,
    fence: EngineHelperFenceSettings,
    rooms: EngineHelperRoomsSettings,
    factory: EngineHelperFactorySettings
) {
    let logbook = root.appendingPathComponent("trace.db").path
    let memory = EngineHelperMemorySettings(
        vaultDir: root.appendingPathComponent("vault").path,
        memoryDbPath: root.appendingPathComponent("memory.db").path,
        keysMode: .testKeychain
    )
    let fence = EngineHelperFenceSettings(
        decisionsDir: root.appendingPathComponent("decisions").path,
        decisionsStorePath: root.appendingPathComponent("decisions.json").path,
        snapshotsDir: root.appendingPathComponent("snapshots").path,
        keysMode: .testKeychain,
        toolHome: root.appendingPathComponent("tool-home").path
    )
    let rooms = EngineHelperRoomsSettings(
        roomsDir: root.appendingPathComponent("rooms").path,
        keysMode: .testKeychain
    )
    let factory = EngineHelperFactorySettings(
        factoryDir: root.appendingPathComponent("factory").path,
        keysMode: .testKeychain
    )
    return (logbook, memory, fence, rooms, factory)
}

private struct EngineHelperV5BlankReply: Decodable {}

private func decodeStrict<T: Decodable>(_ type: T.Type,
                                        _ replyBytes: Data,
                                        id: String,
                                        operation: String,
                                        caseNum: Int,
                                        name: String) -> T? {
    switch EngineHelperCodecV5.decode(type, replyBytes, id: id, operation: operation) {
    case .success(let decoded):
        return decoded
    case .failure(let error):
        var detail = "\(error)"
        if case .helper(.badReply) = error {
            do {
                _ = try JSONDecoder().decode(type, from: replyBytes)
                detail += " (plain JSONDecoder succeeded, envelope check rejected)"
            } catch let decodeError {
                detail += " (JSONDecoder: \(decodeError))"
            }
        }
        Issue.record("case \(caseNum) (\(name)) \(operation) codec failure: \(detail)")
        return nil
    }
}

private func isJSONBool(_ value: Any) -> Bool {
    if let number = value as? NSNumber {
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }
    return false
}

private func assertJSONEqual(_ actual: Any,
                             _ expected: Any,
                             path: String,
                             optionalNullKeysByPath: [String: Set<String>] = [:]) {
    if expected is NSNull {
        #expect(actual is NSNull, "\(path): expected null, got \(actual)")
        return
    }
    if isJSONBool(expected) {
        #expect(isJSONBool(actual) && (actual as? Bool) == (expected as? Bool),
                "\(path): expected bool \(expected), got \(actual)")
        return
    }
    if let expectedNum = expected as? NSNumber {
        #expect(!isJSONBool(actual), "\(path): expected number \(expectedNum), got bool \(actual)")
        if let actualNum = actual as? NSNumber {
            #expect(actualNum == expectedNum, "\(path): expected \(expectedNum), got \(actualNum)")
        } else {
            Issue.record("\(path): expected number \(expectedNum), got \(actual)")
        }
        return
    }
    if let expectedStr = expected as? String {
        #expect((actual as? String) == expectedStr, "\(path): expected \(expectedStr), got \(actual)")
        return
    }
    if let expectedArr = expected as? [Any] {
        guard let actualArr = actual as? [Any] else {
            Issue.record("\(path): expected array, got \(actual)")
            return
        }
        #expect(actualArr.count == expectedArr.count, "\(path): array count \(actualArr.count) != \(expectedArr.count)")
        for idx in 0..<min(actualArr.count, expectedArr.count) {
            assertJSONEqual(actualArr[idx], expectedArr[idx], path: "\(path)[\(idx)]", optionalNullKeysByPath: optionalNullKeysByPath)
        }
        return
    }
    if let expectedDict = expected as? [String: Any] {
        guard let actualDict = actual as? [String: Any] else {
            Issue.record("\(path): expected object, got \(actual)")
            return
        }
        let allowedExtraNulls = optionalNullKeysByPath[path] ?? []
        for (key, expectedValue) in expectedDict {
            guard let actualValue = actualDict[key] else {
                Issue.record("\(path).\(key): missing key")
                continue
            }
            assertJSONEqual(actualValue, expectedValue, path: "\(path).\(key)", optionalNullKeysByPath: optionalNullKeysByPath)
        }
        for (key, actualValue) in actualDict where expectedDict[key] == nil {
            if allowedExtraNulls.contains(key) && actualValue is NSNull {
                continue
            }
            Issue.record("\(path).\(key): unexpected extra key with value \(actualValue)")
        }
        return
    }
    Issue.record("\(path): unsupported expected JSON value \(expected)")
}

@Suite("Engine helper client v5: contract types, codec, 120 pinned vectors, and factory settings guards")
struct EngineHelperFactoryContractTests {
    @Test("docs/engine-helper-v5.json matches pinned SHA-256 and all contract inventories match")
    func pinnedSHA256AndInventories() {
        let digest = SHA256.hash(data: CasesV5.data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        #expect(hex == EngineHelperContractV5.pinnedVectorsSHA256)
        #expect(CasesV5.all.count == 120)
        #expect(EngineHelperContractV5.operations.count == 67)
        #expect(EngineHelperContractV5.factoryOperations.count == 14)
        #expect(EngineHelperContractV5.webViewAllowedFactoryOperations.count == 3)
        #expect(EngineHelperContractV5.nativeOnlyFactoryOperations.count == 11)
        #expect(EngineHelperContractV5.webViewAllowedFactoryOperations.isDisjoint(with: EngineHelperContractV5.nativeOnlyFactoryOperations))
        let union = EngineHelperContractV5.webViewAllowedFactoryOperations.union(EngineHelperContractV5.nativeOnlyFactoryOperations)
        #expect(union == Set(EngineHelperContractV5.factoryOperations))

        #expect(EngineHelperRefusalReasonV5.allCases.count == 48)
        #expect(EngineHelperFactoryJobStatus.allCases.count == 12)
        #expect(EngineHelperFactoryRunsStatus.allCases.count == 10)
        #expect(EngineHelperFactoryFailureCode.allCases.count == 17)
        #expect(EngineHelperWorkOrderProposalStatus.allCases.count == 6)
        #expect(EngineHelperFenceDecisionKind.allCases.contains(.factoryStart))
        #expect(EngineHelperFenceDecisionKind.allCases.contains(.factoryExport))

        for reason in EngineHelperRefusalReasonV5.allCases {
            #expect(!reason.plainWords.isEmpty, "missing plainWords for \(reason.rawValue)")
            let lower = reason.plainWords.lowercased()
            #expect(!lower.contains("billing"), "billing wording leaked in \(reason.rawValue)")
            #expect(!lower.contains("subscription"), "subscription wording leaked in \(reason.rawValue)")
            #expect(!lower.contains("plan or credits"), "plan/credits wording leaked in \(reason.rawValue)")
        }
    }

    @Test("All 120 shared Contract v5 cases decode cleanly with zero leaks")
    func allOneHundredTwentyCasesDecode() throws {
        var okCount = 0
        var refusedCount = 0
        var sawFactoryStartCard = false
        var sawFactoryExportCard = false
        var sawExportBegin = false
        var sawExportFilesPage = false
        var sawZeroTestsFailedOk = false
        var sawTestsModifiedFailedOk = false
        var sawUnsafeExportPathRefusal = false
        var sawWebViewFactoryGet = false
        var sawNativeFactoryGet = false
        var sawReconcileReady = false

        for (index, entry) in CasesV5.all.enumerated() {
            let caseNum = index + 1
            let name = entry["name"] as! String
            let replyBytes = CasesV5.expectData(entry)
            let replyString = String(decoding: replyBytes, as: UTF8.self)
            for forbidden in CasesV5.mustNotAppear {
                #expect(!replyString.contains(forbidden), "case \(caseNum) (\(name)) leaked \(forbidden)")
            }

            let expect = entry["expect"] as! [String: Any]
            let outcome = expect["outcome"] as! String
            if caseNum == 1 && (expect["requestId"] is NSNull) && (expect["operation"] is NSNull) {
                refusedCount += 1
                #expect(EngineHelperCodecV5.decodeMalformedRefusalReason(replyBytes) == .malformedEnvelope)
                if case .failure(.helper(.badReply)) = EngineHelperCodecV5.decodeHead(replyBytes, id: "v5-001", operation: "hello") {
                    // expected
                } else {
                    Issue.record("case 1 malformed envelope should fail decodeHead as badReply")
                }
                continue
            }
            let reqId = expect["requestId"] as! String
            let op = expect["operation"] as? String ?? ""
            let sendObj = CasesV5.sendObject(entry)
            let sendOp = sendObj?["operation"] as? String ?? op

            if op == "factory.list" || op == "factory.stop" || (op == "factory.get" && (expect["surface"] as? String) == "webview") {
                for marker in CasesV5.nativeOnly {
                    #expect(!replyString.contains(marker), "case \(caseNum) (\(name)) leaked native-only marker")
                }
            }
            if op == "rooms.get", ((sendObj?["payload"] as? [String: Any])?["surface"] as? String) != "native" {
                let proposals = expect["buildProposals"] as? [[String: Any]] ?? []
                for p in proposals {
                    #expect(p["task"] == nil && p["proof"] == nil && p["lead"] == nil && p["notice"] == nil,
                            "case \(caseNum) non-native rooms.get leaked proposal text")
                }
            }

            if outcome == "refused" {
                refusedCount += 1
                let result = EngineHelperCodecV5.decodeHead(replyBytes, id: reqId, operation: op)
                guard case .failure(.refused(let reason, _, let details)) = result else {
                    Issue.record("case \(caseNum) (\(name)) did not decode as refusal: \(result)")
                    continue
                }
                #expect(EngineHelperRefusalReasonV5(rawValue: reason) != nil, "case \(caseNum) unknown reason \(reason)")
                if caseNum == 115 {
                    #expect(reason == "export-unsafe-file")
                    #expect(details?.path == "src/out")
                    sawUnsafeExportPathRefusal = true
                }
                if caseNum == 33 {
                    #expect(reason == "revision-conflict")
                    #expect(details?.job?.status == .draft)
                    #expect(details?.ledgerPending == false)
                }
                if caseNum == 73 {
                    #expect(reason == "export-destination-exists")
                    #expect(details?.job?.status == .waitingApproval)
                }
                if caseNum == 85 {
                    #expect(reason == "invalid-transition")
                    #expect(details?.job?.status == .exported)
                }
                if caseNum == 91 {
                    #expect(reason == "job-active")
                }
                if sendOp == "decisions.decide" || sendOp == "decisions.claim" || sendOp == "decisions.finish" || sendOp == "decisions.ask" {
                    #expect(reason == "rule-refused")
                }
                continue
            }

            okCount += 1
            switch op {
            case "hello":
                guard let decoded = decodeStrict(EngineHelperHelloV5.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                #expect(decoded.contractVersion == 5)
                #expect(decoded.operations == EngineHelperContractV5.operations)
            case "rooms.say":
                guard let decoded = decodeStrict(EngineHelperRoomsSayReplyV5.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                if caseNum == 18 {
                    #expect(decoded.proposal != nil)
                }
            case "rooms.delivery.record":
                guard let decoded = decodeStrict(EngineHelperRoomDeliveryRecordReplyV5.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                if caseNum == 20 {
                    #expect(decoded.proposal?.status == .ready)
                    #expect(decoded.proposal?.provenance.deliveryAttempt == 1)
                }
            case "rooms.get":
                guard let decoded = decodeStrict(EngineHelperRoomGetReplyV5.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                if caseNum == 21 {
                    #expect(decoded.buildProposals?.first?.task == nil)
                    #expect(decoded.buildProposals?.first?.hasTask == true)
                } else if caseNum == 22 {
                    #expect(decoded.buildProposals?.first?.task == "Add a dark theme.")
                }
            case "decisions.status":
                guard let decoded = decodeStrict(EngineHelperDecisionStatusReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                if caseNum == 35 {
                    #expect(decoded.decision.fenceKind == .factoryStart)
                    sawFactoryStartCard = true
                }
            case "decisions.inbox":
                guard let decoded = decodeStrict(EngineHelperDecisionsInbox.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                if caseNum == 56 {
                    #expect(decoded.pending.first?.fenceKind == .factoryExport)
                    sawFactoryExportCard = true
                }
            case "factory.list":
                guard decodeStrict(EngineHelperFactoryListReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) != nil else { continue }
            case "factory.get":
                if (expect["surface"] as? String) == "webview" {
                    guard let decoded = decodeStrict(EngineHelperFactoryGetWebViewReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                    #expect(decoded.surface == .webview)
                    sawWebViewFactoryGet = true
                } else if (expect["include"] as? String) == "export-files" {
                    guard let decoded = decodeStrict(EngineHelperFactoryExportFilesReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                    #expect(decoded.include == "export-files")
                    sawExportFilesPage = true
                } else {
                    guard let decoded = decodeStrict(EngineHelperFactoryGetNativeReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                    #expect(decoded.surface == .native)
                    #expect(decoded.job.hasValidRequirementIds)
                    sawNativeFactoryGet = true
                }
            case "factory.prepare":
                guard let decoded = decodeStrict(EngineHelperFactoryDraftResult.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                #expect(decoded.status == .draft)
                #expect(decoded.hasValidRequirementIds)
            case "factory.start":
                guard let decoded = decodeStrict(EngineHelperFactoryStartReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                #expect(decoded.status == .running)
            case "factory.next":
                guard decodeStrict(EngineHelperFactoryNextReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) != nil else { continue }
            case "factory.phase.claim":
                guard let decoded = decodeStrict(EngineHelperFactoryPhaseClaimReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                if caseNum == 95 {
                    #expect(decoded.plan?.test?.runnerId == .nodeTest)
                    #expect(decoded.plan?.seat == nil)
                    #expect(decoded.plan?.prompt == nil)
                    #expect(decoded.plan?.spend == nil)
                }
            case "factory.phase.record":
                guard let decoded = decodeStrict(EngineHelperFactoryPhaseRecordReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                if caseNum == 96 {
                    #expect(decoded.status == .failed && decoded.failure == .zeroTestsRan)
                    sawZeroTestsFailedOk = true
                }
                if caseNum == 100 {
                    #expect(decoded.status == .failed && decoded.failure == .testsModified)
                    sawTestsModifiedFailedOk = true
                }
            case "factory.stop":
                guard let decoded = decodeStrict(EngineHelperFactoryTransition.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                #expect(decoded.status == .stopped)
            case "factory.reconcile":
                guard let decoded = decodeStrict(EngineHelperFactoryReconcileReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                if caseNum == 119 {
                    #expect(decoded.factory == .ready)
                    #expect(decoded.ledgerPending.isEmpty)
                    sawReconcileReady = true
                }
            case "factory.export.decide":
                guard decodeStrict(EngineHelperFactoryTransition.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) != nil else { continue }
            case "factory.export.begin":
                guard let decoded = decodeStrict(EngineHelperFactoryExportBeginReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                #expect(decoded.status == .exporting)
                #expect(!decoded.tempPath.isEmpty)
                sawExportBegin = true
            case "factory.export.finish":
                guard let decoded = decodeStrict(EngineHelperFactoryExportFinishReply.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                #expect(decoded.status == .exported)
                #expect(decoded.ledgerOutcome == .done)
            case "factory.discard":
                guard let decoded = decodeStrict(EngineHelperFactoryTransition.self, replyBytes, id: reqId, operation: op, caseNum: caseNum, name: name) else { continue }
                #expect(decoded.status == .discarded)
            default:
                _ = try EngineHelperCodecV5.decodeHead(replyBytes, id: reqId, operation: op).get()
            }
        }

        #expect(okCount + refusedCount == 120)
        #expect(sawFactoryStartCard)
        #expect(sawFactoryExportCard)
        #expect(sawExportBegin)
        #expect(sawExportFilesPage)
        #expect(sawZeroTestsFailedOk)
        #expect(sawTestsModifiedFailedOk)
        #expect(sawUnsafeExportPathRefusal)
        #expect(sawWebViewFactoryGet)
        #expect(sawNativeFactoryGet)
        #expect(sawReconcileReady)
    }

    @Test("Requirement validator enforces 5-digit range and omits reqId on edited lines")
    func requirementValidatorBehavior() {
        #expect(EngineHelperFactoryRequirementValidator.isValidReqId("req-1"))
        #expect(EngineHelperFactoryRequirementValidator.isValidReqId("req-99999"))
        #expect(!EngineHelperFactoryRequirementValidator.isValidReqId(""))
        #expect(!EngineHelperFactoryRequirementValidator.isValidReqId("req-0"))
        #expect(!EngineHelperFactoryRequirementValidator.isValidReqId("req-100000"))
        #expect(!EngineHelperFactoryRequirementValidator.isValidReqId("req-1\n"))
        #expect(!EngineHelperFactoryRequirementValidator.isValidReqId("req-1\r\n"))
        #expect(!EngineHelperFactoryRequirementValidator.isValidReqId("req-1\r"))
        let validJobId = "job-" + String(repeating: "a", count: 24)
        let validDigest = String(repeating: "b", count: 64)
        #expect(EngineHelperContractV5.jobIdRegex.firstMatch(in: validJobId + "\n", options: [], range: NSRange(location: 0, length: (validJobId + "\n").utf16.count)) == nil)
        #expect(EngineHelperContractV5.digestRegex.firstMatch(in: validDigest + "\n", options: [], range: NSRange(location: 0, length: (validDigest + "\n").utf16.count)) == nil)

        let nfcCafe = "caf\u{00E9}"
        let nfdCafe = "cafe\u{0301}"
        let previous = [
            EngineHelperFactoryRequirement(reqId: "req-1", text: "unchanged line"),
            EngineHelperFactoryRequirement(reqId: "req-2", text: "original text"),
            EngineHelperFactoryRequirement(reqId: "req-3", text: nfcCafe),
            EngineHelperFactoryRequirement(reqId: "req-100000", text: "overflowed line"),
        ]
        #expect(!EngineHelperFactoryRequirementValidator.hasValidRequirementIds(previous))
        #expect(EngineHelperFactoryRequirementValidator.invalidRequirements(in: previous).map(\.reqId) == ["req-100000"])

        let submitted = EngineHelperFactoryRequirementValidator.submissionItems(
            texts: ["unchanged line", "edited text", nfdCafe, nfcCafe, "overflowed line", "brand new line"],
            previous: previous
        )
        #expect(submitted[0].reqId == "req-1")
        #expect(submitted[1].reqId == nil)
        #expect(submitted[2].reqId == nil)
        #expect(submitted[3].reqId == "req-3")
        #expect(submitted[4].reqId == nil)
        #expect(submitted[5].reqId == nil)
    }

    @Test("DiffEntry decodes rename previousPath and codec enforces requestId bounds and malformed reason")
    func diffRenameAndCodecEnvelopeGuards() throws {
        let renameJSON = Data(#"{"path":"new.txt","previousPath":"old.txt","change":"renamed","kind":"file","before":null,"after":null}"#.utf8)
        let renamed = try JSONDecoder().decode(EngineHelperFactoryDiffEntry.self, from: renameJSON)
        #expect(renamed.previousPath == "old.txt")
        let addJSON = Data(#"{"path":"added.txt","change":"added","kind":"file","before":null,"after":null}"#.utf8)
        let added = try JSONDecoder().decode(EngineHelperFactoryDiffEntry.self, from: addJSON)
        #expect(added.previousPath == nil)

        if case .failure(.refused(let reason, _, _)) = EngineHelperCodecV5.encodeRequestLine(id: "", operation: "hello", payload: [:]) {
            #expect(reason == EngineHelperRefusalReasonV5.malformedEnvelope.rawValue)
        } else {
            Issue.record("expected empty requestId to fail")
        }
        let maxId = String(repeating: "a", count: EngineHelperContractV5.maxRequestIdLength)
        let overId = String(repeating: "a", count: EngineHelperContractV5.maxRequestIdLength + 1)
        #expect((try? EngineHelperCodecV5.encodeRequestLine(id: maxId, operation: "hello", payload: [:]).get()) != nil)
        if case .failure(.refused(let reason, _, _)) = EngineHelperCodecV5.encodeRequestLine(id: overId, operation: "hello", payload: [:]) {
            #expect(reason == EngineHelperRefusalReasonV5.malformedEnvelope.rawValue)
        } else {
            Issue.record("expected 129-char requestId to fail")
        }

        let wrongNullReason = Data(#"{"v":5,"requestId":null,"operation":null,"outcome":"refused","reason":"job-active"}"#.utf8)
        #expect(EngineHelperCodecV5.decodeMalformedRefusalReason(wrongNullReason) == nil)
        let validNullReason = Data(#"{"v":5,"requestId":null,"operation":null,"outcome":"refused","reason":"malformed-envelope"}"#.utf8)
        #expect(EngineHelperCodecV5.decodeMalformedRefusalReason(validNullReason) == .malformedEnvelope)
    }

    @Test("Emitted Swift request payloads match pinned docs/engine-helper-v5.json send objects")
    func clientRequestPayloadsMatchPinnedV5Cases() async throws {
        let targetCases = [18, 20, 22, 23, 29, 31, 34, 41, 45, 49, 72, 76, 77, 84, 88, 97, 103, 105, 119, 120]
        let replies = targetCases.map { CasesV5.expectData(CasesV5.all[$0 - 1]) }
        let transport = RecordingV5Transport(replies: replies)
        let client = EngineHelperFactoryClient(transport: transport)

        let oc = EngineHelperFactorySeat(seatName: "oc", providerId: "claude", modelId: "model-a")
        let tc = EngineHelperFactorySeat(seatName: "tc", providerId: "codex", modelId: "model-a")
        let cc = EngineHelperFactorySeat(seatName: "cc", providerId: "gemini", modelId: "model-a")
        let addReqs = [
            EngineHelperFactoryRequirementInput(text: "add(2, 3) returns 5"),
            EngineHelperFactoryRequirementInput(text: "docs/guide.md is unchanged"),
        ]

        _ = try await client.sayInRoomV5(roomId: "fit", expectedRevision: 5, body: "build this with a dark theme @tc")
        _ = try await client.recordRoomDeliveryDeliveredV5(
            roomId: "fit",
            deliveryRequestId: "room-fit-7-oc",
            messageSeq: 7,
            seat: "oc",
            attempt: 1,
            body: "```task\nAdd a dark theme.\nProof: the settings page shows a Dark switch\n```"
        )
        _ = try await client.getRoomV5(roomId: "fit", afterSeq: 5, surface: .native)
        _ = try await client.prepareJob(
            roomId: "fit",
            workOrder: EngineHelperFactoryWorkOrderInput(
                outcome: "Add a dark theme.",
                projectPath: "/INVENTED_ROOT/project",
                allowedPaths: ["src"],
                forbiddenPaths: ["docs"],
                requirements: [EngineHelperFactoryRequirementInput(text: "the settings page shows a Dark switch")],
                builder: tc,
                checker: cc
            ),
            proposal: EngineHelperWorkOrderProvenanceV5(
                proposalId: "wp-040b06afeb66ad42ed957763",
                roomId: "fit",
                roomRevision: 6,
                ownerMessageSeq: 7,
                leadSeat: "oc",
                deliveryAttempt: 1
            )
        )
        _ = try await client.prepareJob(
            roomId: "fit",
            workOrder: EngineHelperFactoryWorkOrderInput(
                outcome: "Make add() add. INVENTED-V5-TASK-TEXT-NATIVE-ONLY",
                projectPath: nil,
                allowedPaths: ["src"],
                forbiddenPaths: ["docs"],
                requirements: addReqs,
                builder: oc,
                checker: tc
            ),
            drafter: .owner
        )
        _ = try await client.prepareJob(
            roomId: "fit",
            workOrder: EngineHelperFactoryWorkOrderInput(
                outcome: "Make add() add. INVENTED-V5-TASK-TEXT-NATIVE-ONLY",
                projectPath: "/INVENTED_ROOT/project",
                allowedPaths: ["src"],
                forbiddenPaths: ["docs"],
                requirements: addReqs,
                builder: oc,
                checker: tc
            ),
            jobId: "job-000000000000000000000003",
            expectedRevision: 1,
            drafter: .owner
        )
        _ = try await client.startJob(
            jobId: "job-000000000000000000000003",
            expectedRevision: 2,
            workOrderDigest: "0000000000000000000000000000000000000000000000000000000000000003",
            stagingRoot: "/INVENTED_ROOT/staging"
        )
        _ = try await client.claimPhase(
            jobId: "job-000000000000000000000003",
            expectedRevision: 7,
            phase: "build",
            attempt: 1,
            planRevision: 7,
            coordinatorPid: 4242
        )
        _ = try await client.recordPhase(
            jobId: "job-000000000000000000000003",
            expectedRevision: 9,
            phase: "build",
            attempt: 1,
            status: .pass
        )
        _ = try await client.recordPhase(
            jobId: "job-000000000000000000000003",
            expectedRevision: 11,
            phase: "review_1",
            attempt: 1,
            status: .fail,
            findings: [
                EngineHelperFactoryFinding(reqId: "req-1", met: false, evidence: "src/a.js line 1 subtracts the two numbers"),
                EngineHelperFactoryFinding(reqId: "req-2", met: true, evidence: "docs/guide.md has the same digest as before"),
            ]
        )
        _ = try await client.decideExport(
            jobId: "job-000000000000000000000003",
            expectedRevision: 20,
            decisionId: "00000000-0000-4000-8000-000000000003",
            manifestDigest: "d8d0dbb8929e49b88aa91b9e38e2c32494d5062c329e57fff439d776500b6ba4",
            action: .approve,
            diffReviewed: true
        )
        _ = try await client.beginExport(
            jobId: "job-000000000000000000000003",
            expectedRevision: 26,
            decisionId: "00000000-0000-4000-8000-000000000006"
        )
        _ = try await client.getExportFiles(jobId: "job-000000000000000000000003", limit: 3)
        _ = try await client.finishExport(
            jobId: "job-000000000000000000000003",
            expectedRevision: 29,
            exportAttemptId: "00000000-0000-4000-8000-000000000007",
            claimId: "00000000-0000-4000-8000-000000000008",
            outcome: .done,
            destinationManifestDigest: "d8d0dbb8929e49b88aa91b9e38e2c32494d5062c329e57fff439d776500b6ba4"
        )
        _ = try await client.prepareJob(
            roomId: "fit",
            workOrder: EngineHelperFactoryWorkOrderInput(
                recipe: .buildTest,
                outcome: "Make add() add. INVENTED-V5-TASK-TEXT-NATIVE-ONLY",
                projectPath: "/INVENTED_ROOT/project",
                allowedPaths: ["src"],
                forbiddenPaths: ["docs"],
                requirements: addReqs,
                builder: oc,
                checker: nil,
                runnerId: "node-test"
            ),
            drafter: .owner
        )
        _ = try await client.startOver(from: "job-000000000000000000000004", expectedRevision: 13)
        _ = try await client.stopJob(jobId: "job-000000000000000000000005", expectedRevision: 7)
        _ = try await client.discardJob(jobId: "job-000000000000000000000005", expectedRevision: 7)
        _ = try await client.reconcile()
        try await client.bye()

        let recorded = transport.recordedRequests
        #expect(recorded.count == targetCases.count)
        for (idx, caseNum) in targetCases.enumerated() {
            let expectedSend = CasesV5.sendObject(CasesV5.all[caseNum - 1])!
            let actualReq = recorded[idx].request
            #expect(actualReq["v"] as? Int == expectedSend["v"] as? Int, "case \(caseNum) version mismatch")
            #expect(actualReq["operation"] as? String == expectedSend["operation"] as? String, "case \(caseNum) op mismatch")
            let optionalNulls: [String: Set<String>] = [23, 29, 31].contains(caseNum)
                ? ["case\(caseNum).payload.workOrder": ["runnerId"]]
                : [:]
            assertJSONEqual(actualReq["payload"]!, expectedSend["payload"]!, path: "case\(caseNum).payload", optionalNullKeysByPath: optionalNulls)
        }
    }

    @Test("EngineHelperFactoryClient validates preconditions, strict v5 framing, and preserves refusal details")
    func clientPreconditionsAndRefusals() async throws {
        let transport = RecordingV5Transport(replies: [
            Data(#"{"v":5,"requestId":"r1","operation":"factory.discard","outcome":"refused","reason":"job-active","message":"The owner's yes to this export is being used.","job":{"jobId":"job-000000000000000000000003","status":"waiting-approval","jobRevision":21},"ledgerPending":false}"#.utf8),
            Data(#"{"v":4,"requestId":"r2","operation":"factory.list","outcome":"ok","jobs":[],"truncated":false,"nextCursor":null}"#.utf8),
            Data(#"{"v":5,"requestId":"r3","operation":"factory.prepare","outcome":"ok","jobId":"job-000000000000000000000009","title":"Desk Build #1111","status":"draft","jobRevision":1,"workOrder":{"roomId":"fit","recipe":"build-review","outcome":"Test","projectPath":null,"allowedPaths":["src"],"forbiddenPaths":[],"requirements":[{"reqId":"req-100000","text":"something"}],"builder":null,"checker":null,"runnerId":null,"limits":{"maxAgentCalls":6,"maxRounds":3,"maxMinutes":60},"needsSeparateChecker":false,"drafter":"owner"},"workOrderDigest":"0000000000000000000000000000000000000000000000000000000000000001","readyToStart":true,"blockers":[],"providersSeeingCopy":[],"recorded":true}"#.utf8),
        ])
        let client = EngineHelperFactoryClient(transport: transport)

        // finishExport refuses .done without digest locally without hitting the wire.
        await #expect(throws: EngineHelperV5Error.refused(reason: "invalid-payload", operation: "factory.export.finish", details: nil)) {
            try await client.finishExport(
                jobId: "job-000000000000000000000003",
                expectedRevision: 29,
                exportAttemptId: "a1",
                claimId: "c1",
                outcome: .done,
                destinationManifestDigest: nil
            )
        }

        // prepareJob requires jobId and expectedRevision together.
        let wo = EngineHelperFactoryWorkOrderInput(
            outcome: "test",
            allowedPaths: ["src"],
            requirements: [EngineHelperFactoryRequirementInput(text: "returns 5")]
        )
        await #expect(throws: EngineHelperV5Error.refused(reason: "invalid-payload", operation: "factory.prepare", details: nil)) {
            try await client.prepareJob(roomId: "fit", workOrder: wo, jobId: "job-000000000000000000000001", expectedRevision: nil)
        }
        // Fresh prepareJob requires proposal or drafter so the engine can record provenance.
        await #expect(throws: EngineHelperV5Error.refused(reason: "invalid-payload", operation: "factory.prepare", details: nil)) {
            try await client.prepareJob(roomId: "fit", workOrder: wo)
        }

        // Unknown operation refused by generic send.
        await #expect(throws: EngineHelperV5Error.refused(reason: "unknown-operation", operation: "factory.approve", details: nil)) {
            try await client.send(EngineHelperFactoryListReply.self, operation: "factory.approve", payload: [:])
        }

        // job-active refusal preserves structured details.
        do {
            _ = try await client.discardJob(jobId: "job-000000000000000000000003", expectedRevision: 21)
            Issue.record("expected job-active refusal")
        } catch let error as EngineHelperV5Error {
            #expect(error.refusalReason == .jobActive)
            guard case .refused(_, _, let details) = error else {
                Issue.record("unexpected error case: \(error)")
                return
            }
            #expect(details?.job?.status == .waitingApproval)
            #expect(details?.ledgerPending == false)
        }

        // v4 reply on v5 client fails closed as badReply.
        await #expect(throws: EngineHelperV5Error.helper(.badReply)) {
            try await client.listJobs()
        }

        // Returned req-100000 is flagged by hasValidRequirementIds even when readyToStart == true.
        let draft = try await client.startOver(from: "job-000000000000000000000003", expectedRevision: 10)
        #expect(draft.readyToStart == true)
        #expect(!draft.hasValidRequirementIds)
    }

    @Test("EngineHelperFactoryClient encodes all 14 factory.*, v5 hello/rooms.*, bye payloads and tiered timeouts")
    func clientEncodesAllOperationsAndTimeouts() async throws {
        let baseTransition = #"{"v":5,"requestId":"r","outcome":"ok","jobId":"job-000000000000000000000001","status":"draft","jobRevision":1,"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":true,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false}"#
        let emptyDraft = #"{"v":5,"requestId":"r","operation":"factory.prepare","outcome":"ok","jobId":"job-000000000000000000000001","title":"Desk Build #1111","status":"draft","jobRevision":1,"workOrder":{"roomId":"fit","recipe":"build-review","outcome":"Test","projectPath":null,"allowedPaths":["src"],"forbiddenPaths":[],"requirements":[{"reqId":"req-1","text":"works"}],"builder":null,"checker":null,"runnerId":null,"limits":{"maxAgentCalls":6,"maxRounds":3,"maxMinutes":60},"needsSeparateChecker":false,"drafter":"owner"},"workOrderDigest":"0000000000000000000000000000000000000000000000000000000000000001","readyToStart":true,"blockers":[],"providersSeeingCopy":[],"recorded":true}"#
        let helloOps = try String(decoding: JSONSerialization.data(withJSONObject: EngineHelperContractV5.operations), as: UTF8.self)
        let helloReply = #"{"v":5,"requestId":"r","operation":"hello","outcome":"ok","name":"h","helperVersion":"0.1.0","contractVersion":5,"operations":\#(helloOps),"logbook":"missing","memoryVault":"missing","vaultRevision":null,"decisions":"missing","snapshots":"missing","rooms":"missing","factory":"missing"}"#
        let roomSayReply = #"{"v":5,"requestId":"r","operation":"rooms.say","outcome":"ok","roomRevision":2,"message":{"seq":1,"id":"ev-1","at":"2026-01-15T12:00:00.000Z","type":"message","from":{"name":"owner","kind":"owner"},"to":["oc"],"body":"build this"},"unavailable":[],"unrouted":false,"nextDeliveryPlan":null,"halted":null,"proposal":null}"#
        let roomDeliveryReply = #"{"v":5,"requestId":"r","operation":"rooms.delivery.record","outcome":"ok","roomRevision":3,"recorded":true,"replyMessage":null,"subthreadProposed":null,"subthreadRefusedReason":null,"nextDeliveryPlan":null,"halted":null,"proposal":null}"#
        let roomGetReply = #"{"v":5,"requestId":"r","operation":"rooms.get","outcome":"ok","roomId":"fit","roomRevision":3,"title":"Fit","agentsMayAddress":true,"turnBudget":3,"turnsUsed":0,"lead":"oc","folder":null,"domains":[],"parent":null,"readFirst":[],"origin":null,"intent":null,"members":[],"halted":null,"pendingDeliveries":[],"unknownDeliveries":[],"pendingSubthreads":[],"events":[],"buildProposals":[],"truncated":false,"nextAfterSeq":null}"#
        let listReply = #"{"v":5,"requestId":"r","operation":"factory.list","outcome":"ok","jobs":[],"truncated":false,"nextCursor":null}"#
        let webGetReply = #"{"v":5,"requestId":"r","operation":"factory.get","outcome":"ok","surface":"webview","job":{"jobId":"job-000000000000000000000001","title":"Desk Build #1111","roomId":"fit","kind":"build-review","status":"draft","jobRevision":1,"phase":null,"round":0,"steps":{"total":0,"passed":0,"failed":0},"changedFileCount":0,"testsRun":null,"testsPassed":null,"failure":null,"canOpenBuild":true,"createdAt":"2026-01-15T12:00:00.000Z","updatedAt":"2026-01-15T12:00:00.000Z"}}"#
        let nativeGetReply = #"{"v":5,"requestId":"r","operation":"factory.get","outcome":"ok","surface":"native","job":{"jobId":"job-000000000000000000000001","title":"Desk Build #1111","roomId":"fit","kind":"build-review","status":"draft","jobRevision":1,"phase":null,"round":0,"steps":{"total":0,"passed":0,"failed":0},"changedFileCount":0,"testsRun":null,"testsPassed":null,"failure":null,"canOpenBuild":true,"createdAt":"2026-01-15T12:00:00.000Z","updatedAt":"2026-01-15T12:00:00.000Z","workOrder":{"roomId":"fit","recipe":"build-review","outcome":"Test","projectPath":null,"allowedPaths":["src"],"forbiddenPaths":[],"requirements":[{"reqId":"req-1","text":"works"}],"builder":null,"checker":null,"runnerId":null,"limits":{"maxAgentCalls":6,"maxRounds":3,"maxMinutes":60},"needsSeparateChecker":false,"drafter":"owner"},"workOrderDigest":"0000000000000000000000000000000000000000000000000000000000000001","readyToStart":true,"blockers":[],"proposal":null,"startedFrom":null,"baseCommit":null,"branch":null,"stagingPath":null,"agentCalls":0,"phases":[],"exportAttempt":null,"participation":[],"leftAlone":[],"approval":null,"diff":{"manifestDigest":null,"changedFileCount":0,"testFilesTouched":[],"testFilesTouchedCount":0,"entries":[],"nextCursor":null}}}"#
        let exportFilesReply = #"{"v":5,"requestId":"r","operation":"factory.get","outcome":"ok","surface":"native","include":"export-files","jobId":"job-000000000000000000000001","jobRevision":1,"exportAttemptId":"a1","manifestDigest":"0000000000000000000000000000000000000000000000000000000000000001","tempPath":"/tmp/t","destinationPath":"/tmp/d","fileCount":0,"files":[],"filesTruncated":false,"nextFileCursor":null}"#
        let plan = #"{"jobId":"job-000000000000000000000001","phase":"build","attempt":1,"planRevision":2,"workOrderDigest":"0000000000000000000000000000000000000000000000000000000000000001","deadlineAt":"2026-01-15T13:00:00.000Z","role":"builder","seat":null,"prompt":null,"test":null,"spend":null,"fencePlan":{"snapshotId":"fc-0","worker":"agent","tool":"none","writable":true,"workDir":null,"readOnly":[],"needsScratchDir":false,"network":"none","denySubprocessExec":false,"requiresProviderHostApproval":false,"requiresMeteredSpendConfirmation":false}}"#
        let startReply = #"{"v":5,"requestId":"r","operation":"factory.start","outcome":"ok","jobId":"job-000000000000000000000001","status":"running","jobRevision":2,"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":false,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false,"decisionId":"d1","plan":\#(plan)}"#
        let nextReply = #"{"v":5,"requestId":"r","operation":"factory.next","outcome":"ok","kind":"in-progress","jobId":"job-000000000000000000000001","jobRevision":2,"phase":"build","attempt":1}"#
        let claimReply = #"{"v":5,"requestId":"r","operation":"factory.phase.claim","outcome":"ok","jobId":"job-000000000000000000000001","jobRevision":2,"recorded":true,"workersRegistered":false,"authorization":null,"plan":null}"#
        let recordReply = #"{"v":5,"requestId":"r","operation":"factory.phase.record","outcome":"ok","jobId":"job-000000000000000000000001","status":"running","jobRevision":3,"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":false,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false,"approval":null}"#
        let stopReply = baseTransition.replacingOccurrences(of: #""outcome":"ok""#, with: #""operation":"factory.stop","outcome":"ok""#)
        let reconcileReply = #"{"v":5,"requestId":"r","operation":"factory.reconcile","outcome":"ok","factory":"ready","reconciled":[],"activeJobs":[],"problems":[],"ledgerPending":[],"isLedgerReadable":true,"truncated":false}"#
        let reissueReply = #"{"v":5,"requestId":"r","operation":"factory.approval.reissue","outcome":"ok","jobId":"job-000000000000000000000001","status":"waiting-approval","jobRevision":4,"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":true,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false,"approval":null}"#
        let decideReply = baseTransition.replacingOccurrences(of: #""outcome":"ok""#, with: #""operation":"factory.export.decide","outcome":"ok""#)
        let beginReply = #"{"v":5,"requestId":"r","operation":"factory.export.begin","outcome":"ok","jobId":"job-000000000000000000000001","status":"exporting","jobRevision":5,"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":false,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false,"exportAttemptId":"a1","claimId":"c1","manifestDigest":"0000000000000000000000000000000000000000000000000000000000000001","tempPath":"/tmp/t","destinationPath":"/tmp/d","fileCount":0,"files":[],"filesTruncated":false,"nextFileCursor":null}"#
        let finishReply = #"{"v":5,"requestId":"r","operation":"factory.export.finish","outcome":"ok","jobId":"job-000000000000000000000001","status":"exported","jobRevision":6,"failure":null,"recorded":true,"runsUpdated":true,"reservationReleased":true,"cleanupPending":false,"coordinationPending":false,"ledgerPending":false,"ledgerOutcome":"done","approval":null}"#
        let discardReply = baseTransition.replacingOccurrences(of: #""outcome":"ok""#, with: #""operation":"factory.discard","outcome":"ok""#)
        let snapReply = #"{"v":5,"requestId":"r","operation":"fence.snapshots.create","outcome":"ok"}"#
        let byeReply = #"{"v":5,"requestId":"r","operation":"bye","outcome":"ok"}"#

        let transport = RecordingV5Transport(replies: [
            helloReply, roomSayReply, roomDeliveryReply, roomGetReply,
            listReply, webGetReply, nativeGetReply, exportFilesReply,
            emptyDraft, startReply, nextReply, claimReply, claimReply,
            recordReply, stopReply, reconcileReply, reissueReply,
            decideReply, beginReply, finishReply, discardReply,
            snapReply, byeReply,
        ].map { Data($0.utf8) })
        let client = EngineHelperFactoryClient(transport: transport)
        let wo = EngineHelperFactoryWorkOrderInput(
            outcome: "Test",
            allowedPaths: ["src"],
            requirements: [EngineHelperFactoryRequirementInput(text: "works")]
        )
        let digest = String(repeating: "0", count: 63) + "1"

        do {
            _ = try await client.hello()
            _ = try await client.sayInRoomV5(roomId: "fit", expectedRevision: 1, body: "build this")
            _ = try await client.recordRoomDeliveryDeliveredV5(roomId: "fit", deliveryRequestId: "d1", messageSeq: 1, seat: "oc", attempt: 1, body: "ok")
            _ = try await client.getRoomV5(roomId: "fit", surface: .native)
            _ = try await client.listJobs(roomId: "fit", limit: 10)
            _ = try await client.getJobWebView(jobId: "job-000000000000000000000001")
            _ = try await client.getJobNative(jobId: "job-000000000000000000000001", limit: 50)
            _ = try await client.getExportFiles(jobId: "job-000000000000000000000001", limit: 50)
            _ = try await client.prepareJob(roomId: "fit", workOrder: wo, drafter: .owner)
            _ = try await client.startJob(jobId: "job-000000000000000000000001", expectedRevision: 1, workOrderDigest: digest, stagingRoot: "/tmp/s")
            _ = try await client.nextStep(jobId: "job-000000000000000000000001", expectedRevision: 2)
            _ = try await client.claimPhase(jobId: "job-000000000000000000000001", expectedRevision: 2, phase: "build", attempt: 1, planRevision: 2, coordinatorPid: 42)
            _ = try await client.registerWorkers(jobId: "job-000000000000000000000001", expectedRevision: 2, phase: "build", attempt: 1, planRevision: 2, coordinatorPid: 42, workerPids: [99])
            _ = try await client.recordPhase(jobId: "job-000000000000000000000001", expectedRevision: 2, phase: "build", attempt: 1, status: .pass)
            _ = try await client.stopJob(jobId: "job-000000000000000000000001", expectedRevision: 3)
            _ = try await client.reconcile()
            _ = try await client.reissueApproval(jobId: "job-000000000000000000000001", expectedRevision: 3, decisionId: "d1", manifestDigest: digest)
            _ = try await client.decideExport(jobId: "job-000000000000000000000001", expectedRevision: 4, decisionId: "d1", manifestDigest: digest, action: .approve, diffReviewed: true)
            _ = try await client.beginExport(jobId: "job-000000000000000000000001", expectedRevision: 4, decisionId: "d1")
            _ = try await client.finishExport(jobId: "job-000000000000000000000001", expectedRevision: 5, exportAttemptId: "a1", claimId: "c1", outcome: .done, destinationManifestDigest: digest)
            _ = try await client.discardJob(jobId: "job-000000000000000000000001", expectedRevision: 6)
            _ = try await client.send(EngineHelperV5BlankReply.self, operation: "fence.snapshots.create", payload: [:])
            try await client.bye()
        } catch {
            Issue.record("failed at recorded index \(transport.recordedRequests.count): \(transport.recordedRequests.last?.request["operation"] ?? "none") -> \(error)")
            return
        }

        let recorded = transport.recordedRequests
        #expect(recorded.count == 23)
        for item in recorded {
            #expect(item.request["v"] as? Int == 5)
            let op = item.request["operation"] as? String ?? ""
            if EngineHelperContractV5.filesystemFactoryOperations.contains(op)
                || EngineHelperContractV3.filesystemSnapshotOperations.contains(op) {
                #expect(item.timeout == EngineHelperContractV5.filesystemTimeout, "expected 60s timeout for \(op)")
            } else {
                #expect(item.timeout == EngineHelperContractV5.defaultTimeout, "expected 5s timeout for \(op)")
            }
        }
        let claimWithWorkers = recorded[12].request["payload"] as? [String: Any]
        #expect((claimWithWorkers?["workerPids"] as? [Int]) == [99])
        let exportFilesPayload = recorded[7].request["payload"] as? [String: Any]
        #expect(exportFilesPayload?["include"] as? String == "export-files")
        #expect(exportFilesPayload?["surface"] as? String == "native")
    }

    @Test("Contract v5 applies 60s filesystem timeouts, operation-scoped refusal wording, and strict spend/network decoding")
    func timeoutsOperationScopedRefusalsAndStrictSafetyFields() throws {
        // F1: All 14 factory.* ops and 5 snapshot ops get 60s; other standard and rooms.* ops get 5s.
        #expect(EngineHelperContractV5.filesystemFactoryOperations == Set(EngineHelperContractV5.factoryOperations))
        #expect(EngineHelperContractV5.filesystemFactoryOperations.count == 14)
        for op in EngineHelperContractV5.filesystemFactoryOperations.union(EngineHelperContractV3.filesystemSnapshotOperations) {
            #expect(EngineHelperContractV5.timeout(for: op) == EngineHelperContractV5.filesystemTimeout, "expected 60s for \(op)")
        }
        for op in ["hello", "rooms.say", "rooms.delivery.record", "rooms.get", "bye"] {
            #expect(EngineHelperContractV5.timeout(for: op) == EngineHelperContractV5.defaultTimeout, "expected 5s for \(op)")
        }

        // F2: Refusal wording tracks the refused operation instead of blaming builds for room/memory/decision calls.
        let roomConflict = EngineHelperV5Error.refused(reason: "revision-conflict", operation: "rooms.say", details: nil)
        #expect(roomConflict.plainWords == EngineHelperRefusalReasonV4.plainWords(for: "revision-conflict", operation: "rooms.say"))
        #expect(roomConflict.plainWords.lowercased().contains("room"))
        let roomTransition = EngineHelperV5Error.refused(reason: "invalid-transition", operation: "rooms.delivery.record", details: nil)
        #expect(roomTransition.plainWords == EngineHelperRefusalReasonV4.invalidTransition.plainWords)
        #expect(roomTransition.plainWords.lowercased().contains("room"))
        let memoryConflict = EngineHelperV5Error.refused(reason: "revision-conflict", operation: "memory.set", details: nil)
        #expect(memoryConflict.plainWords == EngineHelperRefusalReasonV4.plainWords(for: "revision-conflict", operation: "memory.set"))
        #expect(memoryConflict.plainWords.lowercased().contains("memory"))
        let decisionRule = EngineHelperV5Error.refused(reason: "rule-refused", operation: "decisions.decide", details: nil)
        #expect(decisionRule.plainWords == EngineHelperRefusalReasonV3.ruleRefused.plainWords)
        let deferredRoom = EngineHelperV5Error.refused(reason: "build-deferred-slice-6", operation: "rooms.say", details: nil)
        #expect(!deferredRoom.plainWords.contains("Slice 6"))
        #expect(deferredRoom.plainWords == "Building from a room is not turned on here. Nothing was started.")
        let factoryConflict = EngineHelperV5Error.refused(reason: "revision-conflict", operation: "factory.prepare", details: nil)
        #expect(factoryConflict.plainWords == EngineHelperRefusalReasonV5.revisionConflict.plainWords)
        let factoryTransition = EngineHelperV5Error.refused(reason: "invalid-transition", operation: "factory.start", details: nil)
        #expect(factoryTransition.plainWords == EngineHelperRefusalReasonV5.invalidTransition.plainWords)

        // F3: Spend descriptor requires chargeableRoute (fixed enum) and callCeiling; FencePlan network uses fixed enum.
        let decoder = JSONDecoder()
        for route in ["metered", "subscription", "none"] {
            let validSpend = Data(#"{"providerId":"claude","chargeableRoute":"\#(route)","callCeiling":1}"#.utf8)
            let decoded = try decoder.decode(EngineHelperFactorySpendDescriptor.self, from: validSpend)
            #expect(decoded.chargeableRoute.rawValue == route)
            #expect(decoded.callCeiling == 1)
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(EngineHelperFactorySpendDescriptor.self, from: Data(#"{"providerId":"claude","callCeiling":1}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(EngineHelperFactorySpendDescriptor.self, from: Data(#"{"providerId":"claude","chargeableRoute":"free","callCeiling":1}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(EngineHelperFactorySpendDescriptor.self, from: Data(#"{"providerId":"claude","chargeableRoute":"metered"}"#.utf8))
        }
        let noneFence = Data(#"{"snapshotId":"fc-0","worker":"registered-test-runner","tool":"none","writable":true,"workDir":null,"readOnly":[],"needsScratchDir":true,"network":"none","denySubprocessExec":false,"requiresProviderHostApproval":false,"requiresMeteredSpendConfirmation":false}"#.utf8)
        let proxyFence = Data(#"{"snapshotId":"fc-1","worker":"agent","tool":"claude","writable":true,"workDir":"/tmp/s","readOnly":[],"needsScratchDir":false,"network":"proxy","denySubprocessExec":false,"requiresProviderHostApproval":true,"requiresMeteredSpendConfirmation":false}"#.utf8)
        let onFence = Data(#"{"snapshotId":"fc-2","worker":"agent","tool":"claude","writable":true,"workDir":"/tmp/s","readOnly":[],"needsScratchDir":false,"network":"on","denySubprocessExec":false,"requiresProviderHostApproval":true,"requiresMeteredSpendConfirmation":false}"#.utf8)
        let badFence = Data(#"{"snapshotId":"fc-3","worker":"agent","tool":"claude","writable":true,"workDir":"/tmp/s","readOnly":[],"needsScratchDir":false,"network":"unrestricted","denySubprocessExec":false,"requiresProviderHostApproval":true,"requiresMeteredSpendConfirmation":false}"#.utf8)
        #expect(try decoder.decode(EngineHelperFactoryFencePlan.self, from: noneFence).network == .none)
        #expect(try decoder.decode(EngineHelperFactoryFencePlan.self, from: proxyFence).network == .proxy)
        #expect(throws: DecodingError.self) {
            try decoder.decode(EngineHelperFactoryFencePlan.self, from: onFence)
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(EngineHelperFactoryFencePlan.self, from: badFence)
        }

        // Negative codec tests on mutated copies of pinned Cases 41 (agent phase) and 95 (offline test runner).
        for caseNum in [41, 95] {
            let entry = CasesV5.all[caseNum - 1]
            let expect = entry["expect"] as! [String: Any]
            let reqId = expect["requestId"] as! String
            let op = expect["operation"] as! String
            for invalidNetwork in ["on", "unrestricted"] {
                var mutated = expect
                var plan = mutated["plan"] as! [String: Any]
                var fencePlan = plan["fencePlan"] as! [String: Any]
                fencePlan["network"] = invalidNetwork
                plan["fencePlan"] = fencePlan
                mutated["plan"] = plan
                let bytes = try JSONSerialization.data(withJSONObject: mutated)
                if case .failure(.helper(.badReply)) = EngineHelperCodecV5.decode(EngineHelperFactoryPhaseClaimReply.self, bytes, id: reqId, operation: op) {
                    // expected
                } else {
                    Issue.record("case \(caseNum) with network=\(invalidNetwork) should fail decode as badReply")
                }
            }
        }
    }

    @Test("EngineHelperFactorySettings enforces fail-closed isolation and non-overlap guards")
    func factorySettingsFailClosedGuards() throws {
        let home = try makeFactoryTestDir(prefix: "eh-v5-home-")
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("sandbox", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stores = makeIsolatedV5Stores(root: root)

        // Unset returns .notSet.
        let unset = EngineHelperFactorySettings(factoryDir: "", keysMode: .testKeychain)
        #expect(unset.validateCumulativeV5Startup(
            logbookPath: stores.logbook,
            memorySettings: stores.memory,
            fenceSettings: stores.fence,
            roomsSettings: stores.rooms,
            home: home.path
        ) == .notSet)

        // Valid isolated Test config passes.
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.logbook,
            memorySettings: stores.memory,
            fenceSettings: stores.fence,
            roomsSettings: stores.rooms,
            home: home.path
        ) == nil)

        // Real keychain mode rejected in Test mode.
        let realKey = EngineHelperFactorySettings(factoryDir: stores.factory.factoryDir, keysMode: .keychain)
        #expect(realKey.refusal(allowRealKeychain: false, home: home.path) == .refusedRealKeyMode)

        // Non-.test key service rejected in Test mode.
        let badSvc = EngineHelperFactorySettings(
            factoryDir: stores.factory.factoryDir,
            keysMode: .testKeychain,
            factoryKeyServiceName: "convo-core.factory-key"
        )
        #expect(badSvc.refusal(allowRealKeychain: false, home: home.path) == .refusedInvalidTestKeyService)

        // Half-configured v5 & single missing prerequisites.
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: nil, memorySettings: nil, fenceSettings: nil, roomsSettings: nil, home: home.path
        ) == .halfConfiguredV5)
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: nil, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
        ) == .missingLogbookForV5)
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: nil, home: home.path
        ) == .missingRoomsForV5)

        // Conflicting keys mode refused.
        let memKeys = EngineHelperFactorySettings(factoryDir: stores.factory.factoryDir, keysMode: .memory)
        #expect(memKeys.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
        ) == .conflictingKeysMode)

        // Symlinked factoryDir refused.
        let linkPath = root.appendingPathComponent("factory-link").path
        let targetDir = root.appendingPathComponent("factory-target")
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: targetDir.path)
        let symFactory = EngineHelperFactorySettings(factoryDir: linkPath, keysMode: .testKeychain)
        #expect(symFactory.refusal(allowRealKeychain: false, home: home.path) == .refusedSymlinkStore)

        // Real ~/.tca and ~/.dpi refused.
        let realTca = EngineHelperFactorySettings(factoryDir: home.appendingPathComponent(".tca/factory").path, keysMode: .testKeychain)
        #expect(realTca.refusal(allowRealKeychain: false, home: home.path) == .refusedRealTcaPath)
        let realDpi = EngineHelperFactorySettings(factoryDir: home.appendingPathComponent(".dpi/factory").path, keysMode: .testKeychain)
        #expect(realDpi.refusal(allowRealKeychain: false, home: home.path) == .refusedRealDpiPath)

        // Cloud-synced, broad root, protected home refused.
        let cloud = EngineHelperFactorySettings(factoryDir: home.appendingPathComponent("Library/Mobile Documents/factory").path, keysMode: .testKeychain)
        #expect(cloud.refusal(allowRealKeychain: false, home: home.path) == .refusedCloudSyncedFactory)
        let broad = EngineHelperFactorySettings(factoryDir: "/private/tmp", keysMode: .testKeychain)
        #expect(broad.refusal(allowRealKeychain: false, home: home.path) == .refusedBroadFactoryRoot)
        let ssh = EngineHelperFactorySettings(factoryDir: home.appendingPathComponent(".ssh/factory").path, keysMode: .testKeychain)
        #expect(ssh.refusal(allowRealKeychain: false, home: home.path) == .refusedProtectedHomeDir)

        // Overlap with roomsDir, snapshotsDir, toolHome, and logbook sidecar refused.
        let overlapRooms = EngineHelperFactorySettings(factoryDir: root.appendingPathComponent("rooms/nested").path, keysMode: .testKeychain)
        #expect(overlapRooms.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
        ) == .overlappingStores)
        let overlapTool = EngineHelperFactorySettings(factoryDir: root.appendingPathComponent("tool-home/factory").path, keysMode: .testKeychain)
        #expect(overlapTool.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
        ) == .overlappingStores)
        let overlapWal = EngineHelperFactorySettings(factoryDir: stores.logbook + "-wal", keysMode: .testKeychain)
        #expect(overlapWal.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
        ) == .overlappingStores)

        // Pairwise v4 overlap, -journal sidecars, and real ~/.dpi logbook are rejected.
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.memory.memoryDbPath, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
        ) == .overlappingStores)
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: home.appendingPathComponent(".dpi/trace.db").path, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
        ) == .refusedRealDpiPath)
        let overlapLogJournal = EngineHelperRoomsSettings(roomsDir: stores.logbook + "-journal", keysMode: .testKeychain)
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: overlapLogJournal, home: home.path
        ) == .overlappingStores)
        let overlapMemJournal = EngineHelperRoomsSettings(roomsDir: stores.memory.memoryDbPath + "-journal", keysMode: .testKeychain)
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: overlapMemJournal, home: home.path
        ) == .overlappingStores)

        // Required protected paths fail closed on empty required stores and include -journal, locks, and coord files.
        let emptyRooms = EngineHelperRoomsSettings(roomsDir: "", keysMode: .testKeychain)
        #expect(stores.factory.requiredProtectedStorePaths(
            memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: emptyRooms, logbookPath: stores.logbook, home: home.path
        ) == nil)
        let protected = try #require(stores.factory.requiredProtectedStorePaths(
            memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, logbookPath: stores.logbook, allowRealKeychain: true, home: home.path
        ))
        let canonicalFactory = try #require(EngineHelperMemorySettings.resolveCanonical(stores.factory.factoryDir))
        let canonicalLogbook = try #require(EngineHelperMemorySettings.resolveCanonical(stores.logbook))
        let canonicalMemDb = try #require(EngineHelperMemorySettings.resolveCanonical(stores.memory.memoryDbPath))
        let testCoordDir = try #require(EngineHelperFactorySettings.sharedCoordinationDir(home: home.path, testMode: true))
        for expected in [
            canonicalLogbook + "-journal",
            canonicalMemDb + "-journal",
            (canonicalFactory as NSString).appendingPathComponent("factory.lock"),
            (canonicalFactory as NSString).appendingPathComponent("_reservations.sealed"),
            testCoordDir,
            (testCoordDir as NSString).appendingPathComponent("active-job.lock"),
            (testCoordDir as NSString).appendingPathComponent("coordination.lock"),
            (testCoordDir as NSString).appendingPathComponent("reservations.json"),
            (testCoordDir as NSString).appendingPathComponent("external-holds.json"),
        ] {
            #expect(protected.contains(expected), "missing protected path \(expected)")
        }
        let realCoordFactory = EngineHelperFactorySettings(factoryDir: home.appendingPathComponent(".convo-core-factory-coord").path, keysMode: .testKeychain)
        let testCoordFactory = EngineHelperFactorySettings(factoryDir: home.appendingPathComponent(".convo-core-factory-coord-test").path, keysMode: .testKeychain)
        #expect(realCoordFactory.refusal(allowRealKeychain: false, home: home.path) == .overlappingStores)
        #expect(testCoordFactory.refusal(allowRealKeychain: false, home: home.path) == .overlappingStores)

        // F4: Cumulative startup rejects earlier stores, companion files, and toolHome overlapping either coord dir.
        for coordName in [".convo-core-factory-coord", ".convo-core-factory-coord-test"] {
            let coordRoot = home.appendingPathComponent(coordName, isDirectory: true)
            #expect(stores.factory.validateCumulativeV5Startup(
                logbookPath: coordRoot.appendingPathComponent("reservations.json").path,
                memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
            ) == .overlappingStores)
            #expect(stores.factory.validateCumulativeV5Startup(
                logbookPath: coordRoot.appendingPathComponent("active-job.lock").path,
                memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
            ) == .overlappingStores)
            #expect(stores.factory.validateCumulativeV5Startup(
                logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence,
                roomsSettings: EngineHelperRoomsSettings(roomsDir: coordRoot.appendingPathComponent("rooms").path, keysMode: .testKeychain),
                home: home.path
            ) == .overlappingStores)
            #expect(stores.factory.validateCumulativeV5Startup(
                logbookPath: stores.logbook,
                memorySettings: EngineHelperMemorySettings(vaultDir: coordRoot.appendingPathComponent("vault").path, memoryDbPath: stores.memory.memoryDbPath, keysMode: .testKeychain),
                fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
            ) == .overlappingStores)
            #expect(stores.factory.validateCumulativeV5Startup(
                logbookPath: stores.logbook,
                memorySettings: EngineHelperMemorySettings(vaultDir: stores.memory.vaultDir, memoryDbPath: coordRoot.appendingPathComponent("memory.db").path, keysMode: .testKeychain),
                fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
            ) == .overlappingStores)
            #expect(stores.factory.validateCumulativeV5Startup(
                logbookPath: stores.logbook, memorySettings: stores.memory,
                fenceSettings: EngineHelperFenceSettings(decisionsDir: coordRoot.appendingPathComponent("decisions").path, decisionsStorePath: stores.fence.decisionsStorePath, snapshotsDir: stores.fence.snapshotsDir, keysMode: .testKeychain, toolHome: stores.fence.toolHome),
                roomsSettings: stores.rooms, home: home.path
            ) == .overlappingStores)
            #expect(stores.factory.validateCumulativeV5Startup(
                logbookPath: stores.logbook, memorySettings: stores.memory,
                fenceSettings: EngineHelperFenceSettings(decisionsDir: stores.fence.decisionsDir, decisionsStorePath: coordRoot.appendingPathComponent("decisions.json").path, snapshotsDir: stores.fence.snapshotsDir, keysMode: .testKeychain, toolHome: stores.fence.toolHome),
                roomsSettings: stores.rooms, home: home.path
            ) == .overlappingStores)
            #expect(stores.factory.validateCumulativeV5Startup(
                logbookPath: stores.logbook, memorySettings: stores.memory,
                fenceSettings: EngineHelperFenceSettings(decisionsDir: stores.fence.decisionsDir, decisionsStorePath: stores.fence.decisionsStorePath, snapshotsDir: coordRoot.appendingPathComponent("snapshots").path, keysMode: .testKeychain, toolHome: stores.fence.toolHome),
                roomsSettings: stores.rooms, home: home.path
            ) == .overlappingStores)
            #expect(stores.factory.validateCumulativeV5Startup(
                logbookPath: stores.logbook, memorySettings: stores.memory,
                fenceSettings: EngineHelperFenceSettings(decisionsDir: stores.fence.decisionsDir, decisionsStorePath: stores.fence.decisionsStorePath, snapshotsDir: stores.fence.snapshotsDir, keysMode: .testKeychain, toolHome: coordRoot.path),
                roomsSettings: stores.rooms, home: home.path
            ) == .overlappingStores)
        }

        // Real keychain mode with allowRealKeychain: true selects non-test coordination dir.
        let nonTestFactory = EngineHelperFactorySettings(factoryDir: stores.factory.factoryDir, keysMode: .keychain)
        let nonTestProtected = try #require(nonTestFactory.requiredProtectedStorePaths(
            memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, logbookPath: stores.logbook, allowRealKeychain: true, home: home.path
        ))
        let nonTestCoordDir = try #require(EngineHelperFactorySettings.sharedCoordinationDir(home: home.path, testMode: false))
        #expect(nonTestProtected.contains(nonTestCoordDir))

        // F5: .testKeychain keeps Test protections even when allowRealKeychain is true.
        #expect(realTca.refusal(allowRealKeychain: true, home: home.path) == .refusedRealTcaPath)
        #expect(realDpi.refusal(allowRealKeychain: true, home: home.path) == .refusedRealDpiPath)
        #expect(badSvc.refusal(allowRealKeychain: true, home: home.path) == .refusedInvalidTestKeyService)
        let realTcaRooms = EngineHelperRoomsSettings(roomsDir: home.appendingPathComponent(".tca/rooms").path, keysMode: .testKeychain)
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: realTcaRooms, allowRealKeychain: true, home: home.path
        ) == .refusedRealTcaPath)
        let badRoomsSvc = EngineHelperRoomsSettings(roomsDir: stores.rooms.roomsDir, keysMode: .testKeychain, roomsKeyServiceName: "convo-core.rooms-key")
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: badRoomsSvc, allowRealKeychain: true, home: home.path
        ) == .refusedInvalidTestKeyService)

        // F8: Untrimmed logbookPath is rejected rather than silently trimmed.
        #expect(stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.logbook + " ", memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: stores.rooms, home: home.path
        ) == .earlierStoreInvalid(.invalidPath))

        // F9: Earlier-store refusals keep their own plain-words message instead of blaming build safe.
        let cloudRooms = EngineHelperRoomsSettings(roomsDir: home.appendingPathComponent("Library/Mobile Documents/rooms").path, keysMode: .testKeychain)
        let cloudRefusal = stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: cloudRooms, home: home.path
        )
        #expect(cloudRefusal == .earlierStoreInvalid(.refusedCloudSyncedRooms))
        #expect(cloudRefusal?.plainWords == EngineHelperRoomsSettingsRefusal.refusedCloudSyncedRooms.plainWords)
        #expect(cloudRefusal?.plainWords.lowercased().contains("meeting room") == true)
        let broadRooms = EngineHelperRoomsSettings(roomsDir: "/private/tmp", keysMode: .testKeychain)
        let broadRefusal = stores.factory.validateCumulativeV5Startup(
            logbookPath: stores.logbook, memorySettings: stores.memory, fenceSettings: stores.fence, roomsSettings: broadRooms, home: home.path
        )
        #expect(broadRefusal == .earlierStoreInvalid(.refusedBroadRoomsRoot))
        #expect(broadRefusal?.plainWords.lowercased().contains("meeting rooms") == true)

        // Every refusal reason has plain white-label wording.
        let allRefusals: [EngineHelperFactorySettingsRefusal] = [
            .notSet, .halfConfiguredV5, .missingLogbookForV5, .missingMemoryForV5, .missingFenceForV5, .missingRoomsForV5,
            .invalidPath, .refusedRealTcaPath, .refusedRealDpiPath, .refusedSymlinkStore, .refusedCloudSyncedFactory,
            .refusedBroadFactoryRoot, .refusedProtectedHomeDir, .overlappingStores, .earlierStoreInvalid(.refusedCloudSyncedRooms),
            .refusedRealKeyMode, .conflictingKeysMode, .refusedInvalidTestKeyService,
        ]
        for r in allRefusals {
            #expect(!r.plainWords.isEmpty)
        }
    }
}
