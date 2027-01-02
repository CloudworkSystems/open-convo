import DeskHost
@testable import DeskHostWebKit
import Foundation
import Testing

/// Proves the Join Slice 6 WebView vs. Native AppKit authority boundary:
/// - Real shipping app (`factoryLane == nil`, `acceptsFactory == false`): EVERY `factory.*`
///   operation (all 4 WebView ops and all 11 native-only ops) returns `unknown-operation`.
/// - True Convo Test (`factoryLane != nil`, `acceptsFactory == true`): admits ONLY the 4
///   non-authority operations (`factory.list`, `factory.get`, `factory.stop`, and
///   `factory.workOrderOpen`), validates `factory.workOrderOpen` payload keys/types,
///   enforces connection / generation / lock / shutdown checks, augments `host.capabilities`
///   with exact 4 ops, and returns `unknown-operation` for ALL 11 native-only operations.
@Suite("DeskFactoryWebView authority boundary (Join Slice 6)")
struct DeskFactoryAuthorityBoundaryTests {
    private actor RecordingFactoryLane: DeskFactoryWebViewLane {
        private(set) var handledOperations: [String] = []
        private(set) var closedCount = 0

        func handle(_ request: DeskFactoryWebViewRequest) async -> HostResponse {
            handledOperations.append(request.operation.rawValue)
            return .ok(request.echo, ["handled": .string(request.operation.rawValue)])
        }

        func handleWindowClosed() async {
            closedCount += 1
        }
    }

    private static func makeEnvelope(operation: String,
                                     connectionId: String = "conn-1",
                                     generation: Int = 1,
                                     payload: [String: Any] = [:]) -> NSDictionary {
        [
            "v": DeskHost.protocolVersion,
            "requestId": UUID().uuidString.lowercased(),
            "connectionId": connectionId,
            "generation": generation,
            "operation": operation,
            "payload": payload,
        ] as NSDictionary
    }

    @Test("Real app (acceptsFactory == false) returns unknown-operation for ALL 15 factory.* operations")
    func realAppRefusesAllFactoryOperations() {
        let all15 = Array(DeskFactoryWebViewOperation.allowedNames) + Array(DeskFactoryWebViewOperation.forbiddenNativeOnlyNames)
        #expect(all15.count == 15)
        for op in all15 {
            let body = Self.makeEnvelope(operation: op)
            let decoded = HostRequestPipeline.decodeWithLanes(body, acceptsParticipant: false, acceptsRooms: false, acceptsFactory: false)
            guard case .refused(let response) = decoded else {
                Issue.record("Expected refusal for \(op) when acceptsFactory == false, got \(decoded)")
                continue
            }
            #expect(response.outcome == .refused)
            #expect(response.reason == .unknownOperation)
            #expect(response.operation == op)
        }
    }

    @Test("True Convo Test (acceptsFactory == true) admits ONLY the 4 WebView factory ops and refuses all 11 native-only ops")
    func testModeAdmitsOnlyFourWebViewOps() {
        for op in DeskFactoryWebViewOperation.allCases {
            let body = Self.makeEnvelope(operation: op.rawValue, payload: [:])
            let decoded = HostRequestPipeline.decodeWithLanes(body, acceptsParticipant: false, acceptsRooms: false, acceptsFactory: true)
            guard case .factoryRequest(let req) = decoded else {
                Issue.record("Expected factoryRequest for \(op.rawValue), got \(decoded)")
                continue
            }
            #expect(req.operation == op)
        }

        // Valid subset of string keys on `factory.workOrderOpen` is admitted.
        let validWorkOrderOpen = Self.makeEnvelope(
            operation: "factory.workOrderOpen",
            payload: ["jobId": "job-1", "roomId": "room-a", "proposalId": "prop-1"]
        )
        let validDecoded = HostRequestPipeline.decodeWithLanes(validWorkOrderOpen, acceptsParticipant: false, acceptsRooms: false, acceptsFactory: true)
        guard case .factoryRequest(let req) = validDecoded else {
            Issue.record("Expected valid factory.workOrderOpen to decode, got \(validDecoded)")
            return
        }
        #expect(req.operation == .workOrderOpen)

        // Unknown key on `factory.workOrderOpen` MUST be refused.
        let badKey = Self.makeEnvelope(operation: "factory.workOrderOpen", payload: ["projectPath": "/tmp/evil"])
        guard case .refused(let badKeyRefusal) = HostRequestPipeline.decodeWithLanes(badKey, acceptsParticipant: false, acceptsRooms: false, acceptsFactory: true) else {
            Issue.record("Expected refusal for unknown key on factory.workOrderOpen")
            return
        }
        #expect(badKeyRefusal.reason == .unknownField)

        // Non-string value on `factory.workOrderOpen` MUST be refused.
        let badType = Self.makeEnvelope(operation: "factory.workOrderOpen", payload: ["jobId": 42])
        guard case .refused(let badTypeRefusal) = HostRequestPipeline.decodeWithLanes(badType, acceptsParticipant: false, acceptsRooms: false, acceptsFactory: true) else {
            Issue.record("Expected refusal for non-string value on factory.workOrderOpen")
            return
        }
        #expect(badTypeRefusal.reason == .malformedEnvelope)

        // All 11 native-only authority and coordinator operations MUST return unknown-operation even when acceptsFactory == true.
        #expect(DeskFactoryWebViewOperation.forbiddenNativeOnlyNames.count == 11)
        for forbidden in DeskFactoryWebViewOperation.forbiddenNativeOnlyNames {
            let body = Self.makeEnvelope(operation: forbidden, payload: ["jobId": "job-1"])
            let decoded = HostRequestPipeline.decodeWithLanes(body, acceptsParticipant: false, acceptsRooms: false, acceptsFactory: true)
            guard case .refused(let response) = decoded else {
                Issue.record("Native-only op \(forbidden) MUST NOT be admitted through WebView!")
                continue
            }
            #expect(response.outcome == .refused)
            #expect(response.reason == .unknownOperation)
            #expect(response.operation == forbidden)
        }
    }

    @Test("DeskFactoryWebViewOperation allowed and forbidden sets are disjoint and cover all 15 factory ops")
    func allowedAndForbiddenSetsAreDisjoint() {
        #expect(DeskFactoryWebViewOperation.allowedNames.count == 4)
        #expect(DeskFactoryWebViewOperation.forbiddenNativeOnlyNames.count == 11)
        #expect(DeskFactoryWebViewOperation.allowedNames.isDisjoint(with: DeskFactoryWebViewOperation.forbiddenNativeOnlyNames))
    }

    @Test("HostMessageHandler enforces connection, generation, lock, shutdown, and capabilities augmentation for factoryLane")
    @MainActor
    func handlerChecksConnectionAndLockBeforeDispatch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("factory-authority-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let keys = InventedInMemoryKeyProvider()
        let store = try ProofStore(directory: dir, keys: keys, seed: .inventedRevisionZero())
        let connections = ConnectionRegistry()
        let drafts = DraftBindingRegistry()
        let hostProtocol = DeskHostProtocol(
            store: store,
            connections: connections,
            drafts: drafts,
            info: HostInfo(appVersion: "1.0.0-test", hostBuild: "test")
        )
        let conn = await hostProtocol.issueConnection()
        let lane = RecordingFactoryLane()

        let testAppHandler = HostMessageHandler(hostProtocol: hostProtocol, expectedScheme: "trueconvo-desk", expectedHost: "app", factoryLane: lane)
        var delivers = true
        testAppHandler.deliversAnswers = { delivers }

        func dispatch(_ req: DeskFactoryWebViewRequest, on handler: HostMessageHandler) async -> (reply: [String: Any]?, error: String?) {
            await withCheckedContinuation { cont in
                handler.dispatchFactoryRequest(req) { obj, err in
                    cont.resume(returning: (obj as? [String: Any], err))
                }
            }
        }

        let badConnReq = DeskFactoryWebViewRequest(requestId: UUID(), connectionId: "wrong-conn", generation: conn.generation, operation: .list, payload: [:])
        #expect(await dispatch(badConnReq, on: testAppHandler).reply?["reason"] as? String == HostRefusal.unknownConnection.rawValue)
        #expect(await lane.handledOperations.isEmpty)

        let staleReq = DeskFactoryWebViewRequest(requestId: UUID(), connectionId: conn.id, generation: conn.generation + 1, operation: .list, payload: [:])
        #expect(await dispatch(staleReq, on: testAppHandler).reply?["reason"] as? String == HostRefusal.staleGeneration.rawValue)
        #expect(await lane.handledOperations.isEmpty)

        delivers = false
        let lockedReq = DeskFactoryWebViewRequest(requestId: UUID(), connectionId: conn.id, generation: conn.generation, operation: .stop, payload: ["jobId": .string("j1")])
        #expect(await dispatch(lockedReq, on: testAppHandler).reply?["reason"] as? String == HostRefusal.locked.rawValue)
        #expect(await lane.handledOperations.isEmpty)

        delivers = true
        let okReq = DeskFactoryWebViewRequest(requestId: UUID(), connectionId: conn.id, generation: conn.generation, operation: .workOrderOpen, payload: [:])
        #expect(await dispatch(okReq, on: testAppHandler).reply?["outcome"] as? String == "ok")
        #expect(await lane.handledOperations == ["factory.workOrderOpen"])

        testAppHandler.shutDown()
        let shutReq = DeskFactoryWebViewRequest(requestId: UUID(), connectionId: conn.id, generation: conn.generation, operation: .list, payload: [:])
        #expect(await dispatch(shutReq, on: testAppHandler).error == HostMessageHandler.transportError)
        #expect(await lane.handledOperations == ["factory.workOrderOpen"])

        let realAppHandler = HostMessageHandler(hostProtocol: hostProtocol, expectedScheme: "trueconvo-desk", expectedHost: "app", factoryLane: nil)
        #expect(await dispatch(okReq, on: realAppHandler).reply?["reason"] as? String == HostRefusal.unknownOperation.rawValue)

        let capReq = try HostRequest(validating: .object([
            "v": .number(Double(DeskHost.protocolVersion)),
            "requestId": .string(UUID().uuidString.lowercased()),
            "connectionId": .string(conn.id),
            "generation": .number(Double(conn.generation)),
            "operation": .string("host.capabilities"),
            "payload": .object([:]),
        ]))
        let baseCaps = await hostProtocol.handle(capReq)
        guard case .object(let baseCapsObj)? = baseCaps.fields["capabilities"],
              case .array(let baseOpsVal)? = baseCapsObj["operations"] else {
            Issue.record("Missing capabilities.operations on base host")
            await hostProtocol.close()
            return
        }
        #expect(baseOpsVal.compactMap(\.stringValue).allSatisfy { !$0.hasPrefix("factory.") })

        let testCaps = HostMessageHandler.augmentCapabilitiesWithFactory(baseCaps)
        guard case .object(let testCapsObj)? = testCaps.fields["capabilities"],
              case .array(let testOpsVal)? = testCapsObj["operations"] else {
            Issue.record("Missing capabilities.operations on factory-enabled host")
            await hostProtocol.close()
            return
        }
        let testOps = testOpsVal.compactMap(\.stringValue)
        #expect(testOps == HostOperation.advertised.map(\.rawValue) + DeskFactoryWebViewOperation.allCases.map(\.rawValue))
        for forbidden in DeskFactoryWebViewOperation.forbiddenNativeOnlyNames {
            #expect(!testOps.contains(forbidden))
        }
        await hostProtocol.close()
    }

    @Test("HostMessageHandler passes live MainActor isStillActive check to factoryLane (Claude F6)")
    @MainActor
    func handlerPassesLiveIsStillActiveCheck() async throws {
        actor GateCheckingLane: DeskFactoryWebViewLane {
            var opened = false
            var releaseCheck: CheckedContinuation<Void, Never>?
            var enteredCheck: CheckedContinuation<Void, Never>?
            private var entered = false

            func waitEntered() async {
                if entered { return }
                await withCheckedContinuation { enteredCheck = $0 }
            }

            func release() {
                releaseCheck?.resume()
                releaseCheck = nil
            }

            func handle(_ request: DeskFactoryWebViewRequest) async -> HostResponse {
                .ok(request.echo, ["opened": .bool(true)])
            }

            func handle(_ request: DeskFactoryWebViewRequest,
                        isStillActive: @escaping @MainActor @Sendable () -> Bool) async -> HostResponse {
                entered = true
                enteredCheck?.resume()
                enteredCheck = nil
                await withCheckedContinuation { releaseCheck = $0 }
                let stillActive = await MainActor.run { isStillActive() }
                if stillActive { opened = true }
                return stillActive ? .ok(request.echo, ["opened": .bool(true)]) : .refused(.locked, echo: request.echo)
            }

            func handleWindowClosed() async {}
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("factory-f6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try ProofStore(directory: dir, keys: InventedInMemoryKeyProvider(), seed: .inventedRevisionZero())
        let hostProtocol = DeskHostProtocol(
            store: store,
            connections: ConnectionRegistry(),
            drafts: DraftBindingRegistry(),
            info: HostInfo(appVersion: "1.0.0-test", hostBuild: "test")
        )
        let conn = await hostProtocol.issueConnection()
        let lane = GateCheckingLane()
        let handler = HostMessageHandler(hostProtocol: hostProtocol, expectedScheme: "trueconvo-desk", expectedHost: "app", factoryLane: lane)
        var delivers = true
        handler.deliversAnswers = { delivers }

        let req = DeskFactoryWebViewRequest(requestId: UUID(), connectionId: conn.id, generation: conn.generation, operation: .workOrderOpen, payload: [:])
        async let replyTuple: ([String: Any]?, String?) = withCheckedContinuation { cont in
            handler.dispatchFactoryRequest(req) { obj, err in
                cont.resume(returning: (obj as? [String: Any], err))
            }
        }
        await lane.waitEntered()
        delivers = false
        await lane.release()
        let reply = await replyTuple
        #expect(reply.0?["reason"] as? String == HostRefusal.locked.rawValue || reply.1 == HostMessageHandler.transportError)
        #expect(await !lane.opened)
        await hostProtocol.close()
    }
}
