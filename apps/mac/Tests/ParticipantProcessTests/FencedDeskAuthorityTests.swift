import DeskHost
import Foundation
import Testing

// Join Slice 4 Requirement #18 (F4 authority boundary):
// Proves the web-facing `DeskHostProtocol` / `HostOperation` surface exposes ZERO
// human-only decision, approval, claim, snapshot/Undo, key-toggle, or unfenced-override
// operations — those stay strictly on native AppKit (`DeskWindowKit`) over private stdio.
@Suite("PR 2b authority boundary: DeskHostProtocol exposes zero human-only fence or decision operations")
struct FencedDeskAuthorityTests {
    private static let forbiddenTokens: [String] = [
        "decisions.",
        "fence.",
        "approve",
        "decide",
        "claim",
        "override",
        "unfenced",
        "snapshot",
        "undo",
        "keys.toggle",
        "key_toggle",
        "memory.confirm",
    ]

    private static let forbiddenOperations: [String] = [
        "decisions.inbox",
        "decisions.history",
        "decisions.status",
        "decisions.ask",
        "decisions.decide",
        "decisions.claim",
        "decisions.finish",
        "fence.profile.plan",
        "fence.snapshots.create",
        "fence.snapshots.finish",
        "fence.snapshots.list",
        "fence.snapshots.inspect",
        "fence.snapshots.undo",
        "fence.snapshots.prune",
        "fence.keys.list",
        "fence.keys.toggle",
        "fence.unfenced-override",
    ]

    @Test("HostOperation.allCases and advertised capability lists contain zero human-only decision/fence operations")
    func hostOperationsExposeNoFenceOrDecisionAuthority() {
        let allNames = Set(
            HostOperation.allCases.map(\.rawValue)
                + HostOperation.advertised.map(\.rawValue)
                + HostOperation.participantAdvertised.map(\.rawValue)
        )
        #expect(!allNames.isEmpty)
        for op in allNames {
            let lower = op.lowercased()
            for token in Self.forbiddenTokens {
                #expect(!lower.contains(token), "DeskHostProtocol must never expose human-only operation \(op) (matched \(token))")
            }
        }
    }

    @Test("DeskHostProtocol wire decoder refuses every human-only decision, snapshot, key-toggle, and override operation as unknown-operation")
    func hostRequestDecoderRefusesAllHumanOnlyOperations() throws {
        let reqId = UUID().uuidString.lowercased()
        for op in Self.forbiddenOperations {
            let payload: [String: Any] = [
                "v": DeskHost.protocolVersion,
                "requestId": reqId,
                "connectionId": "invented-conn-1",
                "generation": 1,
                "operation": op,
                "payload": [:] as [String: Any],
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            for acceptsParticipant in [false, true] {
                do {
                    _ = try HostRequest.decode(data, acceptsParticipant: acceptsParticipant)
                    Issue.record("DeskHostProtocol accepted forbidden human-only operation \(op) (acceptsParticipant=\(acceptsParticipant))")
                } catch let rejection as HostRequestRejection {
                    #expect(rejection.refusal == .unknownOperation, "expected .unknownOperation for \(op), got \(rejection.refusal)")
                }
            }
        }
    }
}
