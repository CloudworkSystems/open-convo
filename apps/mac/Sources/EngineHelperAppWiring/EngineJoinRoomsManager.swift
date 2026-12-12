import DeskWindowKit
import EngineHelperClient
import EngineHelperDeskControls
import Foundation

/// Concrete native AppKit provider bridging `DeskRoomManageWindowController` (PR 3) to
/// Contract v4 `EngineHelperConnection` + `RoomTurnCoordinator` (PR 2a / PR 2b) in
/// True Convo Test only (docs/plans/engine-join-rooms.md, PR 4).
///
/// Every room authority mutation (create, member add/remove, folder attach/detach,
/// read-first, domains, parent, lead, subthread confirm/correct) runs exclusively through
/// this native AppKit provider — never through Desk WebView JavaScript.
@MainActor
public final class EngineJoinRoomsManager: DeskEngineRoomsProviding {
    private let connection: EngineHelperConnection
    private let coordinator: RoomTurnCoordinator
    private let controls: EngineHelperDeskControls
    private let currentSettings: @Sendable () -> EngineHelperSettings

    public init(connection: EngineHelperConnection,
                coordinator: RoomTurnCoordinator,
                controls: EngineHelperDeskControls,
                currentSettings: @escaping @Sendable () -> EngineHelperSettings) {
        self.connection = connection
        self.coordinator = coordinator
        self.controls = controls
        self.currentSettings = currentSettings
    }

    public func listRooms(afterCursor: String?) async -> Result<DeskRoomsListPage, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            let reply = try await connection.runRooms {
                try await $0.listRooms(cursor: afterCursor)
            }
            let status: DeskRoomsStoreStatus = reply.rooms.isEmpty ? .missing : .ready
            return .success(DeskRoomsListPage(
                status: status,
                rooms: reply.rooms.map(Self.mapSummary),
                truncated: reply.truncated,
                nextCursor: reply.nextCursor
            ))
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func getRoom(roomId: String) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            let reply = try await connection.runRooms {
                try await $0.getRoom(roomId: roomId)
            }
            return .success(Self.mapDetail(reply))
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func createRoom(roomId: String,
                           title: String?,
                           agentsMayAddress: Bool,
                           turnBudget: Int,
                           domains: [String],
                           parent: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            _ = try await connection.runRooms {
                try await $0.createRoom(
                    roomId: roomId,
                    title: title,
                    agentsMayAddress: agentsMayAddress,
                    turnBudget: turnBudget,
                    domains: domains,
                    parent: parent
                )
            }
            return await getRoom(roomId: roomId)
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func addMember(roomId: String,
                          expectedRevision: Int,
                          name: String,
                          lane: String,
                          model: String?,
                          folder: String?,
                          speaksFor: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            _ = try await connection.runRooms {
                try await $0.addRoomMember(
                    roomId: roomId,
                    expectedRevision: expectedRevision,
                    name: name,
                    lane: lane,
                    model: model,
                    folder: folder,
                    speaksFor: speaksFor
                )
            }
            return await getRoom(roomId: roomId)
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func removeMember(roomId: String,
                             expectedRevision: Int,
                             name: String) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            // Route through RoomTurnCoordinator so removing a seat stops any active worker for that seat atomically.
            _ = try await coordinator.removeMember(
                roomId: roomId,
                expectedRevision: expectedRevision,
                name: name
            )
            return await getRoom(roomId: roomId)
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func attachFolder(roomId: String,
                             expectedRevision: Int,
                             folder: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            _ = try await connection.runRooms {
                try await $0.attachRoomFolder(
                    roomId: roomId,
                    expectedRevision: expectedRevision,
                    folder: folder
                )
            }
            return await getRoom(roomId: roomId)
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func setReadFirst(roomId: String,
                             expectedRevision: Int,
                             files: [String]) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            _ = try await connection.runRooms {
                try await $0.setRoomReadFirst(
                    roomId: roomId,
                    expectedRevision: expectedRevision,
                    files: files
                )
            }
            return await getRoom(roomId: roomId)
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func setDomains(roomId: String,
                           expectedRevision: Int,
                           domains: [String]) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            _ = try await connection.runRooms {
                try await $0.setRoomDomains(
                    roomId: roomId,
                    expectedRevision: expectedRevision,
                    domains: domains
                )
            }
            return await getRoom(roomId: roomId)
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func setParent(roomId: String,
                          expectedRevision: Int,
                          parent: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            _ = try await connection.runRooms {
                try await $0.setRoomParent(
                    roomId: roomId,
                    expectedRevision: expectedRevision,
                    parent: parent
                )
            }
            return await getRoom(roomId: roomId)
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func setLead(roomId: String,
                        expectedRevision: Int,
                        name: String) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            _ = try await connection.runRooms {
                try await $0.setRoomLead(
                    roomId: roomId,
                    expectedRevision: expectedRevision,
                    name: name
                )
            }
            return await getRoom(roomId: roomId)
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func decideSubthread(roomId: String,
                                expectedRevision: Int,
                                verdict: DeskRoomSubthreadVerdict,
                                note: String?) async -> Result<DeskRoomSubthreadDecisionOutcome, DeskRoomManagerError> {
        if let setupError = roomsSetupErrorIfAny() {
            return .failure(setupError)
        }
        do {
            let wireVerdict: EngineHelperRoomSubthreadVerdict = (verdict == .confirmed) ? .confirmed : .corrected
            let reply = try await connection.runRooms {
                try await $0.decideRoomSubthread(
                    roomId: roomId,
                    expectedRevision: expectedRevision,
                    verdict: wireVerdict,
                    note: note
                )
            }
            let startedFirstTurn: Bool
            if let nextPlan = reply.nextDeliveryPlan {
                startedFirstTurn = await coordinator.dispatchPlannedDelivery(nextPlan)
            } else {
                startedFirstTurn = false
            }
            return .success(DeskRoomSubthreadDecisionOutcome(
                roomId: roomId,
                roomRevision: reply.roomRevision,
                verdict: verdict,
                startedFirstTurn: startedFirstTurn
            ))
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func retryConnection() async {
        await controls.retry()
    }

    // MARK: - Setup & Error Mapping

    private func roomsSetupErrorIfAny() -> DeskRoomManagerError? {
        let settings = currentSettings()
        guard let rooms = settings.rooms else {
            return .notSet
        }
        guard let refusal = rooms.validateCumulativeV4Startup(
            memorySettings: settings.memory,
            fenceSettings: settings.fence,
            logbookPath: settings.logbookPath,
            allowRealKeychain: false
        ) else {
            return nil
        }
        if refusal == .notSet {
            return .notSet
        }
        return .halfConfigured(refusal.plainWords)
    }

    private static func mapSummary(_ s: EngineHelperRoomSummary) -> DeskRoomSummary {
        DeskRoomSummary(
            roomId: s.roomId,
            roomRevision: s.roomRevision,
            title: s.title,
            lead: s.lead,
            memberCount: s.memberCount,
            domains: s.domains,
            parent: s.parent,
            hasFolder: s.hasFolder,
            pendingSubthread: s.pendingSubthread
        )
    }

    private static func mapDetail(_ d: EngineHelperRoomGetReply) -> DeskRoomDetail {
        let proposalBrief: String?
        if d.origin != nil && d.intent == nil {
            proposalBrief = d.events.first(where: { $0.type == "message" && !($0.body ?? "").isEmpty })?.body
        } else {
            proposalBrief = nil
        }
        return DeskRoomDetail(
            roomId: d.roomId,
            roomRevision: d.roomRevision,
            title: d.title,
            agentsMayAddress: d.agentsMayAddress,
            turnBudget: d.turnBudget,
            turnsUsed: d.turnsUsed,
            lead: d.lead,
            folder: d.folder,
            domains: d.domains,
            parent: d.parent,
            readFirst: d.readFirst,
            origin: d.origin.map { DeskRoomOrigin(parent: $0.parent, message: $0.message, by: $0.by) },
            intent: d.intent.map {
                DeskRoomIntent(
                    verdict: $0.verdict == .confirmed ? .confirmed : .corrected,
                    note: $0.note
                )
            },
            proposalBrief: proposalBrief,
            members: d.members.map { m in
                DeskRoomMember(
                    name: m.name,
                    kind: m.kind == .owner ? .owner : .lane,
                    lane: m.lane,
                    model: m.model,
                    folder: m.folder,
                    speaksFor: m.speaksFor
                )
            },
            halted: d.halted,
            unknownDeliveries: d.unknownDeliveries.map { u in
                DeskRoomUnknownDelivery(
                    messageSeq: u.messageSeq,
                    seat: u.seat,
                    deliveryRequestId: u.deliveryRequestId,
                    error: u.error
                )
            },
            pendingSubthreads: d.pendingSubthreads.map { p in
                DeskRoomPendingSubthread(roomId: p.roomId, title: p.title, by: p.by)
            }
        )
    }

    private static func mapError(_ error: Error) -> DeskRoomManagerError {
        if let v4Err = error as? EngineHelperV4Error {
            switch v4Err {
            case .refused(let reason, _):
                return mapRefusalReason(reason, fallback: v4Err.plainWords)
            case .helper(let helperErr):
                return mapHelperError(helperErr)
            case .undoConflict:
                return .refused(v4Err.plainWords)
            }
        }
        if let helperErr = error as? EngineHelperError {
            return mapHelperError(helperErr)
        }
        return .disconnected
    }

    private static func mapHelperError(_ error: EngineHelperError) -> DeskRoomManagerError {
        switch error {
        case .notRunning:
            return .disconnected
        case .stopped:
            return .stopped
        case .stuck:
            return .timedOut
        case .badReply:
            return .refused("The engine helper sent an unexpected reply.")
        case .refused(let reason):
            return mapRefusalReason(reason, fallback: EngineHelperRefusalReasonV4.plainWords(for: reason))
        }
    }

    private static func mapRefusalReason(_ reason: String, fallback: String) -> DeskRoomManagerError {
        switch reason {
        case "rooms-locked": return .roomsLocked
        case "rooms-unreadable": return .roomsUnreadable
        case "rooms-busy": return .roomsBusy
        case "revision-conflict": return .revisionConflict
        case "room-not-found": return .roomNotFound
        case "room-exists": return .roomExists
        case "build-deferred-slice-6": return .buildDeferredSlice6
        case "rule-refused", "invalid-folder", "read-first-refused", "legacy-import-disabled", "subthread-already-decided":
            return .ruleRefused(fallback)
        case "invalid-payload", "unknown-field", "reply-too-long":
            return .invalidInput(fallback)
        case "unsupported-version":
            return .versionMismatch(seen: 3)
        default:
            return .refused(fallback)
        }
    }
}
