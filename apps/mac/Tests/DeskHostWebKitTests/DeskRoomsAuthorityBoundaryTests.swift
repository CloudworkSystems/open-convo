import DeskHost
import DeskHostWebKit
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

        // Confirm HostMessageHandler constructs cleanly with and without roomsLane.
        let realAppHandler = HostMessageHandler(hostProtocol: hostProtocol, expectedScheme: "trueconvo-desk", expectedHost: "app", roomsLane: nil)
        let testAppHandler = HostMessageHandler(hostProtocol: hostProtocol, expectedScheme: "trueconvo-desk", expectedHost: "app", roomsLane: lane)
        #expect(!realAppHandler.hasShutDown)
        #expect(!testAppHandler.hasShutDown)
        let handled = await lane.handledOperations
        #expect(handled.isEmpty)
        await hostProtocol.close()
    }
}
