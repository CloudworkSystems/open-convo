import DeskHost
@testable import DeskHostWebKit
import Foundation
import Testing

/// Proves the D3 WebView vs. Native AppKit authority boundary (Requirement #3):
/// - Real shipping app (`roomsLane == nil`, `acceptsRooms == false`): EVERY `rooms.*`
///   operation (all 6 WebView ops and all 12 native-only ops) returns `unknown-operation`.
/// - True Convo Test (`roomsLane != nil`, `acceptsRooms == true`): admits ONLY the 6
///   non-authority operations (`rooms.list`, `rooms.get`, `rooms.say`, `rooms.stop`,
///   `rooms.delivery.retry`, and zero-arg `rooms.manageOpen`), enforces connection /
///   generation / lock checks, refuses non-empty `rooms.manageOpen` payloads, and returns
///   `unknown-operation` for ALL 12 native-only operations before reaching `roomsLane`.
@Suite("DeskRoomsWebView authority boundary (Requirement #3)")
struct DeskRoomsAuthorityBoundaryTests {
    private actor RecordingRoomsLane: DeskRoomsWebViewLane {
        private(set) var handledOperations: [String] = []
        private(set) var closedCount = 0

        func handle(_ request: DeskRoomsWebViewRequest) async -> HostResponse {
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

    @Test("Real app (acceptsRooms == false) returns unknown-operation for ALL 18 rooms.* operations")
    func realAppRefusesAllRoomsOperations() {
        let all18 = Array(DeskRoomsWebViewOperation.allowedNames) + Array(DeskRoomsWebViewOperation.forbiddenNativeOnlyNames)
        #expect(all18.count == 18)
        for op in all18 {
            let body = Self.makeEnvelope(operation: op)
            let decoded = HostRequestPipeline.decodeWithRooms(body, acceptsParticipant: false, acceptsRooms: false)
            guard case .refused(let response) = decoded else {
                Issue.record("Expected refusal for \(op) when acceptsRooms == false, got \(decoded)")
                continue
            }
            #expect(response.outcome == .refused)
            #expect(response.reason == .unknownOperation)
            #expect(response.operation == op)
        }
    }

    @Test("True Convo Test (acceptsRooms == true) admits ONLY the 6 WebView room ops and refuses all 12 native-only ops")
    func testModeAdmitsOnlySixWebViewOps() {
        for op in DeskRoomsWebViewOperation.allCases {
            let body = Self.makeEnvelope(operation: op.rawValue, payload: [:])
            let decoded = HostRequestPipeline.decodeWithRooms(body, acceptsParticipant: false, acceptsRooms: true)
            guard case .roomsRequest(let req) = decoded else {
                Issue.record("Expected roomsRequest for \(op.rawValue), got \(decoded)")
                continue
            }
            #expect(req.operation == op)
        }

        // Non-empty payload on zero-arg `rooms.manageOpen` MUST be refused.
        let badManageOpen = Self.makeEnvelope(operation: "rooms.manageOpen", payload: ["roomId": "sneaky"])
        let badDecoded = HostRequestPipeline.decodeWithRooms(badManageOpen, acceptsParticipant: false, acceptsRooms: true)
        guard case .refused(let manageRefusal) = badDecoded else {
            Issue.record("Expected refusal for non-empty rooms.manageOpen payload")
            return
        }
        #expect(manageRefusal.reason == .unknownField)

        // All 12 native-only authority and coordinator operations MUST return unknown-operation even when acceptsRooms == true.
        #expect(DeskRoomsWebViewOperation.forbiddenNativeOnlyNames.count == 12)
        for forbidden in DeskRoomsWebViewOperation.forbiddenNativeOnlyNames {
            let body = Self.makeEnvelope(operation: forbidden, payload: ["roomId": "r1"])
            let decoded = HostRequestPipeline.decodeWithRooms(body, acceptsParticipant: false, acceptsRooms: true)
            guard case .refused(let response) = decoded else {
                Issue.record("Native-only op \(forbidden) MUST NOT be admitted through WebView!")
                continue
            }
            #expect(response.outcome == .refused)
            #expect(response.reason == .unknownOperation)
            #expect(response.operation == forbidden)
        }
    }

    @Test("DeskRoomsWebViewOperation allowed and forbidden sets are disjoint and cover all 18 room ops")
    func allowedAndForbiddenSetsAreDisjoint() {
        #expect(DeskRoomsWebViewOperation.allowedNames.count == 6)
        #expect(DeskRoomsWebViewOperation.forbiddenNativeOnlyNames.count == 12)
        #expect(DeskRoomsWebViewOperation.allowedNames.isDisjoint(with: DeskRoomsWebViewOperation.forbiddenNativeOnlyNames))
    }

    @Test("HostMessageHandler enforces connection, generation, and lock checks before calling roomsLane")
    @MainActor
    func handlerChecksConnectionAndLockBeforeDispatch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rooms-authority-\(UUID().uuidString)", isDirectory: true)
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
        let lane = RecordingRoomsLane()

        // Confirm valid vs unknown/stale connection checks on the host protocol directly.
        #expect(hostProtocol.checkConnection(conn.id, generation: conn.generation) == .valid)
        #expect(hostProtocol.checkConnection("wrong-conn", generation: conn.generation) == .unknownConnection)
        #expect(hostProtocol.checkConnection(conn.id, generation: conn.generation + 1) == .staleGeneration)

        // Drive `dispatchRoomsRequest` directly through valid, unknownConnection, staleGeneration,
        // locked (`deliversAnswers == false`), and shutDown states!
        let testAppHandler = HostMessageHandler(hostProtocol: hostProtocol, expectedScheme: "trueconvo-desk", expectedHost: "app", roomsLane: lane)
        var delivers = true
        testAppHandler.deliversAnswers = { delivers }

        func dispatch(_ req: DeskRoomsWebViewRequest, on handler: HostMessageHandler) async -> (reply: [String: Any]?, error: String?) {
            await withCheckedContinuation { cont in
                handler.dispatchRoomsRequest(req) { obj, err in
                    cont.resume(returning: (obj as? [String: Any], err))
                }
            }
        }

        // 1. Unknown connection -> refused `unknown-connection`, 0 calls to lane.
        let badConnReq = DeskRoomsWebViewRequest(requestId: UUID(), connectionId: "wrong-conn", generation: conn.generation, operation: .list, payload: [:])
        let badConnRes = await dispatch(badConnReq, on: testAppHandler)
        #expect(badConnRes.reply?["reason"] as? String == HostRefusal.unknownConnection.rawValue)
        #expect(await lane.handledOperations.isEmpty)

        // 2. Stale generation -> refused `stale-generation`, 0 calls to lane.
        let staleReq = DeskRoomsWebViewRequest(requestId: UUID(), connectionId: conn.id, generation: conn.generation + 1, operation: .list, payload: [:])
        let staleRes = await dispatch(staleReq, on: testAppHandler)
        #expect(staleRes.reply?["reason"] as? String == HostRefusal.staleGeneration.rawValue)
        #expect(await lane.handledOperations.isEmpty)

        // 3. Locked host (`deliversAnswers == false`) -> refused `locked`, 0 calls to lane.
        delivers = false
        let lockedReq = DeskRoomsWebViewRequest(requestId: UUID(), connectionId: conn.id, generation: conn.generation, operation: .say, payload: ["roomId": .string("r1")])
        let lockedRes = await dispatch(lockedReq, on: testAppHandler)
        #expect(lockedRes.reply?["reason"] as? String == HostRefusal.locked.rawValue)
        #expect(await lane.handledOperations.isEmpty)

        // 4. Valid live connection -> reaches `roomsLane` once!
        delivers = true
        let okReq = DeskRoomsWebViewRequest(requestId: UUID(), connectionId: conn.id, generation: conn.generation, operation: .manageOpen, payload: [:])
        let okRes = await dispatch(okReq, on: testAppHandler)
        #expect(okRes.reply?["outcome"] as? String == "ok")
        #expect(await lane.handledOperations == ["rooms.manageOpen"])

        // 5. Shut-down handler -> transport error, never reaches `roomsLane`.
        testAppHandler.shutDown()
        let shutReq = DeskRoomsWebViewRequest(requestId: UUID(), connectionId: conn.id, generation: conn.generation, operation: .list, payload: [:])
        let shutRes = await dispatch(shutReq, on: testAppHandler)
        #expect(shutRes.error == HostMessageHandler.transportError)
        #expect(await lane.handledOperations == ["rooms.manageOpen"])

        // 6. Real shipping app handler (`roomsLane == nil`) -> `unknown-operation`.
        let realAppHandler = HostMessageHandler(hostProtocol: hostProtocol, expectedScheme: "trueconvo-desk", expectedHost: "app", roomsLane: nil)
        let realRes = await dispatch(okReq, on: realAppHandler)
        #expect(realRes.reply?["reason"] as? String == HostRefusal.unknownOperation.rawValue)

        // 7. F15: `host.capabilities` omits all `rooms.*` ops without a rooms lane (real app)
        //    and advertises the exact 6 allowed `rooms.*` ops (0 native-only ops) when attached (Test app).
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
        let baseOps = baseOpsVal.compactMap(\.stringValue)
        #expect(baseOps == HostOperation.advertised.map(\.rawValue))
        #expect(baseOps.allSatisfy { !$0.hasPrefix("rooms.") })

        let testCaps = HostMessageHandler.augmentCapabilitiesWithRooms(baseCaps)
        guard case .object(let testCapsObj)? = testCaps.fields["capabilities"],
              case .array(let testOpsVal)? = testCapsObj["operations"] else {
            Issue.record("Missing capabilities.operations on rooms-enabled host")
            await hostProtocol.close()
            return
        }
        let testOps = testOpsVal.compactMap(\.stringValue)
        let expectedTestOps = HostOperation.advertised.map(\.rawValue) + DeskRoomsWebViewOperation.allCases.map(\.rawValue)
        #expect(testOps == expectedTestOps)
        for forbidden in DeskRoomsWebViewOperation.forbiddenNativeOnlyNames {
            #expect(!testOps.contains(forbidden))
        }
        await hostProtocol.close()
    }
}
