import Foundation

// Cumulative engine-helper wire contract v4 (docs/engine-helper-contract-v4.md).
// Pure Swift models, strict v4 codec, tiered 5s/60s operation timeouts, and typed
// async actor client covering all 53 cumulative operations (4 core/runs +
// 17 memory.* + 7 decisions.* + 9 fence.* + 16 rooms.*). Leaves Contract v1,
// Contract v2, and Contract v3 files completely untouched.

public enum EngineHelperContractV4 {
    public static let version = 4

    public static let roomsOperations: [String] = [
        "rooms.list",
        "rooms.get",
        "rooms.say",
        "rooms.delivery.record",
        "rooms.delivery.retry",
        "rooms.resume",
        "rooms.create",
        "rooms.member.add",
        "rooms.member.remove",
        "rooms.attach",
        "rooms.readFirst.set",
        "rooms.label.set",
        "rooms.nest.set",
        "rooms.lead.set",
        "rooms.subthread.decide",
        "rooms.importLegacy",
    ]

    public static let operations: [String] = EngineHelperContractV3.operations + roomsOperations

    /// Wire operations permitted from the gated Desk WebView bridge (True Convo Test only).
    /// (`rooms.stop` and `rooms.manageOpen` are handled in DeskHostWebKit / RoomTurnCoordinator.)
    public static let webViewAllowedRoomsOperations: Set<String> = [
        "rooms.list",
        "rooms.get",
        "rooms.say",
        "rooms.delivery.retry",
    ]

    /// Wire operations strictly reserved for native AppKit or native RoomTurnCoordinator.
    public static let nativeOnlyRoomsOperations: Set<String> = [
        "rooms.delivery.record",
        "rooms.resume",
        "rooms.create",
        "rooms.member.add",
        "rooms.member.remove",
        "rooms.attach",
        "rooms.readFirst.set",
        "rooms.label.set",
        "rooms.nest.set",
        "rooms.lead.set",
        "rooms.subthread.decide",
        "rooms.importLegacy",
    ]

    /// Default fast-operation deadline (5 seconds).
    public static let defaultTimeout: Duration = EngineHelperContractV3.defaultTimeout
    /// Filesystem-scanning snapshot deadline (60 seconds).
    public static let filesystemTimeout: Duration = EngineHelperContractV3.filesystemTimeout
    /// Longest request line accepted by the helper, in UTF-8 bytes (newline excluded).
    public static let maxRequestBytes = EngineHelperContractV3.maxRequestBytes
    /// Longest reply line read, in UTF-8 bytes: the helper's 1 MiB limit plus 64 KiB.
    public static let maxReplyBytes = EngineHelperContractV3.maxReplyBytes
    /// Maximum character count for room messages and agent replies.
    public static let maxBodyChars = 20_000
    /// Maximum number of `readFirst` files attached to one room.
    public static let maxReadFirstFiles = 20
    /// Allowed room turn-budget range per owner message.
    public static let turnBudgetRange = 1...5
    /// Default turn budget per owner message.
    public static let defaultTurnBudget = 3
    /// Maximum room nesting depth (parent + children).
    public static let maxNestDepth = 3
    /// Pinned SHA-256 of `docs/engine-helper-v4.json` (50 invented shared test cases).
    public static let pinnedVectorsSHA256 = "efe41088add33b0e8a15b6adb3afcc34cead1aec81be1a1cb8a04e72f50aae7a"

    /// Returns the bounded deadline for `operation`: 60s for the five filesystem-scanning
    /// snapshot ops, and 5s for all standard and `rooms.*` operations.
    public static func timeout(for operation: String,
                               fast: Duration = defaultTimeout,
                               filesystem: Duration = filesystemTimeout) -> Duration {
        EngineHelperContractV3.timeout(for: operation, fast: fast, filesystem: filesystem)
    }
}

public enum EngineHelperRoomsStoreStatus: String, Equatable, Sendable, Decodable {
    case ready
    case missing
    case locked
    case unreadable
    case busy
}

public enum EngineHelperRoomSeatKind: String, Equatable, Sendable, Decodable {
    case owner
    case lane
}

public enum EngineHelperRoomDeliveryStatus: String, Equatable, Sendable, Decodable {
    case sent
    case delivered
    case unknown
}

public enum EngineHelperRoomPendingDeliveryStatus: String, Equatable, Sendable, Decodable {
    case none
    case sent
    case retryPending = "retry-pending"
}

public enum EngineHelperRoomSubthreadVerdict: String, Equatable, Sendable, Decodable {
    case confirmed
    case corrected
}

public enum EngineHelperRoomSeatTransport: String, Equatable, Sendable, Decodable {
    case fencedCLI = "fenced-cli"
    case localOllama = "local-ollama"
}

public enum EngineHelperRoomFenceTool: String, Equatable, Sendable, Decodable {
    case claude
    case gemini
    case codex
    case grok
    case muse
    case none
}

/// Known Contract v4 refusal reasons (cumulative over v1, v2, and v3) with plain-English wording
/// (docs/plans/engine-join-rooms.md, "When It Goes Wrong").
public enum EngineHelperRefusalReasonV4: String, Equatable, Sendable, CaseIterable {
    case malformedEnvelope = "malformed-envelope"
    case unsupportedVersion = "unsupported-version"
    case unknownOperation = "unknown-operation"
    case unknownField = "unknown-field"
    case invalidPayload = "invalid-payload"
    case payloadTooLarge = "payload-too-large"
    case runNotFound = "run-not-found"
    case logbookMissing = "logbook-missing"
    case logbookUnreadable = "logbook-unreadable"
    case vaultMissing = "vault-missing"
    case vaultLocked = "vault-locked"
    case vaultUnreadable = "vault-unreadable"
    case vaultBusy = "vault-busy"
    case revisionConflict = "revision-conflict"
    case proposalNotFound = "proposal-not-found"
    case memoryNotFound = "memory-not-found"
    case sensitiveRequiresSave = "sensitive-requires-save"
    case decisionsUnreadable = "decisions-unreadable"
    case decisionsBusy = "decisions-busy"
    case decisionNotFound = "decision-not-found"
    case decisionConflict = "decision-conflict"
    case snapshotsUnreadable = "snapshots-unreadable"
    case snapshotNotFound = "snapshot-not-found"
    case workspaceBusy = "workspace-busy"
    case undoConflict = "undo-conflict"
    case ruleRefused = "rule-refused"
    case roomsMissing = "rooms-missing"
    case roomsLocked = "rooms-locked"
    case roomsUnreadable = "rooms-unreadable"
    case roomsBusy = "rooms-busy"
    case roomNotFound = "room-not-found"
    case roomExists = "room-exists"
    case buildDeferredSlice6 = "build-deferred-slice-6"
    case replyTooLong = "reply-too-long"
    case invalidTransition = "invalid-transition"

    public var plainWords: String {
        switch self {
        case .roomsMissing:
            return "No meeting rooms yet."
        case .roomsLocked:
            return "Your room safe is locked. Unlock your Mac and try again."
        case .roomsUnreadable:
            return "Room store is unreadable. Nothing was changed or reset."
        case .roomsBusy:
            return "Room store is busy in another window. Try again in a moment."
        case .roomNotFound:
            return "That meeting room could not be found."
        case .roomExists:
            return "A meeting room with that ID already exists."
        case .buildDeferredSlice6:
            return "Room-triggered builds arrive in Join Slice 6. Meeting rooms are read-only discussion right now."
        case .replyTooLong:
            return "That reply exceeded the room's 20,000-character limit and was not saved."
        case .invalidTransition:
            return "That room reply state changed before this step completed. Refresh the room and try again."
        case .revisionConflict:
            return "Updated elsewhere — review the latest state and try again."
        default:
            return EngineHelperRefusalReasonV3.plainWords(for: rawValue)
        }
    }

    public static func plainWords(for rawReason: String, operation: String? = nil) -> String {
        if rawReason == EngineHelperRefusalReasonV4.revisionConflict.rawValue,
           let op = operation {
            if op.hasPrefix("rooms.") {
                return "Room updated elsewhere — review the latest room before trying again."
            }
            if op.hasPrefix("memory.") {
                return "Memory updated elsewhere — review the latest item and try again."
            }
        }
        return EngineHelperRefusalReasonV4(rawValue: rawReason)?.plainWords ?? "The engine refused that request."
    }
}

// MARK: - Handshake & Room Models

public struct EngineHelperHelloV4: Equatable, Sendable, Decodable {
    public let name: String
    public let helperVersion: String
    public let contractVersion: Int
    public let operations: [String]
    public let logbook: String
    public let memoryVault: EngineHelperVaultStatus
    public let vaultRevision: Int?
    public let decisions: EngineHelperStoreStatus
    public let snapshots: EngineHelperStoreStatus
    public let rooms: EngineHelperRoomsStoreStatus
}

public enum EngineHelperV4Handshake: Equatable, Sendable {
    case ready(EngineHelperHelloV4)
    case versionMismatch(seen: Int)
    /// Helper spoke Contract v4 and listed all 53 operations, but rejected `attempt`/`haltTurn`
    /// delivery-record fields (e.g. an older v4 build prior to attempt-bound retries).
    case incompatibleHelper(reason: String)
}

public struct EngineHelperRoomMember: Equatable, Sendable, Decodable, Identifiable {
    public let name: String
    public let kind: EngineHelperRoomSeatKind
    public let lane: String?
    public let model: String?
    public let folder: String?
    public let speaksFor: String?
    public let generation: Int?
    public let joinedSeq: Int?

    public var id: String { name }
}

public struct EngineHelperRoomAuthor: Equatable, Sendable, Decodable {
    public let name: String
    public let kind: EngineHelperRoomSeatKind
    public let lane: String?
}

public struct EngineHelperRoomMessage: Equatable, Sendable, Decodable, Identifiable {
    public let seq: Int
    public let id: String
    public let at: String
    public let type: String
    public let from: EngineHelperRoomAuthor
    public let to: [String]
    public let body: String
    public let replyTo: Int?
    public let unavailable: [String]?
    public let lead: String?
}

public struct EngineHelperRoomSummary: Equatable, Sendable, Decodable, Identifiable {
    public let roomId: String
    public let roomRevision: Int
    public let title: String
    public let lead: String?
    public let memberCount: Int
    public let domains: [String]
    public let parent: String?
    public let hasFolder: Bool
    public let pendingSubthread: Bool

    public var id: String { roomId }
}

public struct EngineHelperRoomOrigin: Equatable, Sendable, Decodable {
    public let parent: String
    public let message: Int
    public let by: String
}

public struct EngineHelperRoomIntent: Equatable, Sendable, Decodable {
    public let verdict: EngineHelperRoomSubthreadVerdict
    public let note: String?
}

public struct EngineHelperRoomPendingDelivery: Equatable, Sendable, Decodable, Identifiable {
    public let messageSeq: Int
    public let seat: String
    public let deliveryRequestId: String
    public let status: EngineHelperRoomPendingDeliveryStatus

    public var id: String { deliveryRequestId }
}

public struct EngineHelperRoomUnknownDelivery: Equatable, Sendable, Decodable, Identifiable {
    public let messageSeq: Int
    public let seat: String
    public let deliveryRequestId: String
    public let error: String?

    public var id: String { deliveryRequestId }
}

public struct EngineHelperRoomPendingSubthread: Equatable, Sendable, Decodable, Identifiable {
    public let roomId: String
    public let title: String
    public let by: String

    public var id: String { roomId }
}

public struct EngineHelperRoomEvent: Equatable, Sendable, Decodable, Identifiable {
    public let seq: Int
    public let id: String
    public let at: String
    public let type: String
    public let title: String?
    public let agentsMayAddress: Bool?
    public let turnBudget: Int?
    public let member: EngineHelperRoomMember?
    public let name: String?
    public let folder: String?
    public let domains: [String]?
    public let files: [String]?
    public let parent: String?
    public let from: EngineHelperRoomAuthor?
    /// Normalized recipient list: `message` events send `to: [String]`, while `delivery` and
    /// `delivery-retry` events send a single seat name `to: String`, normalized here to `[seat]`.
    public let to: [String]?
    public let body: String?
    public let replyTo: Int?
    public let unavailable: [String]?
    public let lead: String?
    public let message: Int?
    public let status: String?
    public let requestId: String?
    public let error: String?
    public let reason: String?
    public let pending: [String]?
    public let child: String?
    public let by: String?
    public let verdict: EngineHelperRoomSubthreadVerdict?
    public let note: String?

    private enum CodingKeys: String, CodingKey {
        case seq, id, at, type, title, agentsMayAddress, turnBudget, member, name
        case folder, domains, files, parent, from, to, body, replyTo, unavailable
        case lead, message, status, requestId, error, reason, pending, child, by
        case verdict, note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.seq = try c.decode(Int.self, forKey: .seq)
        self.id = try c.decode(String.self, forKey: .id)
        self.at = try c.decode(String.self, forKey: .at)
        self.type = try c.decode(String.self, forKey: .type)
        self.title = try c.decodeIfPresent(String.self, forKey: .title)
        self.agentsMayAddress = try c.decodeIfPresent(Bool.self, forKey: .agentsMayAddress)
        self.turnBudget = try c.decodeIfPresent(Int.self, forKey: .turnBudget)
        self.member = try c.decodeIfPresent(EngineHelperRoomMember.self, forKey: .member)
        self.name = try c.decodeIfPresent(String.self, forKey: .name)
        self.folder = try c.decodeIfPresent(String.self, forKey: .folder)
        self.domains = try c.decodeIfPresent([String].self, forKey: .domains)
        self.files = try c.decodeIfPresent([String].self, forKey: .files)
        self.parent = try c.decodeIfPresent(String.self, forKey: .parent)
        self.from = try c.decodeIfPresent(EngineHelperRoomAuthor.self, forKey: .from)
        if c.contains(.to), !(try c.decodeNil(forKey: .to)) {
            if let list = try? c.decode([String].self, forKey: .to) {
                self.to = list
            } else {
                let single = try c.decode(String.self, forKey: .to)
                self.to = [single]
            }
        } else {
            self.to = nil
        }
        self.body = try c.decodeIfPresent(String.self, forKey: .body)
        self.replyTo = try c.decodeIfPresent(Int.self, forKey: .replyTo)
        self.unavailable = try c.decodeIfPresent([String].self, forKey: .unavailable)
        self.lead = try c.decodeIfPresent(String.self, forKey: .lead)
        self.message = try c.decodeIfPresent(Int.self, forKey: .message)
        self.status = try c.decodeIfPresent(String.self, forKey: .status)
        self.requestId = try c.decodeIfPresent(String.self, forKey: .requestId)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason)
        self.pending = try c.decodeIfPresent([String].self, forKey: .pending)
        self.child = try c.decodeIfPresent(String.self, forKey: .child)
        self.by = try c.decodeIfPresent(String.self, forKey: .by)
        self.verdict = try c.decodeIfPresent(EngineHelperRoomSubthreadVerdict.self, forKey: .verdict)
        self.note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}

public struct EngineHelperRoomSeatFencePlan: Equatable, Sendable, Decodable {
    public let jobId: String
    public let transport: EngineHelperRoomSeatTransport
    public let writable: Bool
    public let tool: EngineHelperRoomFenceTool
    public let readOnly: [String]
    public let needsIsolatedReadOnlyDir: Bool
    public let network: EngineHelperFenceNetworkMode
    public let denySubprocessExec: Bool
    public let requiresProviderHostApproval: Bool
    public let requiresMeteredSpendConfirmation: Bool
}

public struct EngineHelperRoomDeliveryPlan: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let messageSeq: Int
    public let seat: String
    public let lane: String
    public let model: String?
    public let speaksFor: String?
    public let generation: Int
    public let deliveryRequestId: String
    public let attempt: Int
    public let jobId: String
    public let prompt: String
    public let fencePlan: EngineHelperRoomSeatFencePlan
}

public struct EngineHelperRoomSubthreadProposal: Equatable, Sendable, Decodable {
    public let childId: String
    public let title: String
    public let by: String
}

public struct EngineHelperRoomReconciledDelivery: Equatable, Sendable, Decodable, Identifiable {
    public let roomId: String
    public let messageSeq: Int
    public let seat: String
    public let deliveryRequestId: String

    public var id: String { deliveryRequestId }
}

// MARK: - Room Reply Structs (16 Operations)

public struct EngineHelperRoomsListReply: Equatable, Sendable, Decodable {
    public let rooms: [EngineHelperRoomSummary]
    public let truncated: Bool
    public let nextCursor: String?
}

public struct EngineHelperRoomGetReply: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let title: String
    public let agentsMayAddress: Bool
    public let turnBudget: Int
    public let turnsUsed: Int
    public let lead: String?
    public let folder: String?
    public let domains: [String]
    public let parent: String?
    public let readFirst: [String]
    public let origin: EngineHelperRoomOrigin?
    public let intent: EngineHelperRoomIntent?
    public let members: [EngineHelperRoomMember]
    public let halted: [String]?
    public let pendingDeliveries: [EngineHelperRoomPendingDelivery]
    public let unknownDeliveries: [EngineHelperRoomUnknownDelivery]
    public let pendingSubthreads: [EngineHelperRoomPendingSubthread]
    public let events: [EngineHelperRoomEvent]
    public let truncated: Bool
    public let nextAfterSeq: Int?
}

public struct EngineHelperRoomSayReply: Equatable, Sendable, Decodable {
    public let roomRevision: Int
    public let message: EngineHelperRoomMessage
    public let unavailable: [String]
    public let unrouted: Bool
    public let nextDeliveryPlan: EngineHelperRoomDeliveryPlan?
    public let halted: [String]?
}

public struct EngineHelperRoomDeliveryRecordReply: Equatable, Sendable, Decodable {
    public let roomRevision: Int
    public let recorded: Bool
    public let replyMessage: EngineHelperRoomMessage?
    public let subthreadProposed: EngineHelperRoomSubthreadProposal?
    public let subthreadRefusedReason: String?
    public let nextDeliveryPlan: EngineHelperRoomDeliveryPlan?
    public let halted: [String]?
}

public struct EngineHelperRoomDeliveryRetryReply: Equatable, Sendable, Decodable {
    public let roomRevision: Int
    public let nextDeliveryPlan: EngineHelperRoomDeliveryPlan
}

public struct EngineHelperRoomResumeReply: Equatable, Sendable, Decodable {
    public let reconciled: [EngineHelperRoomReconciledDelivery]
    public let activeDeliveries: [EngineHelperRoomReconciledDelivery]
    public let nextDeliveryPlan: EngineHelperRoomDeliveryPlan?
}

public struct EngineHelperRoomCreateReply: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let title: String
    public let turnBudget: Int
    public let domains: [String]
    public let parent: String?
    public let members: [EngineHelperRoomMember]
}

public struct EngineHelperRoomMemberAddReply: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let members: [EngineHelperRoomMember]
}

public struct EngineHelperRoomMemberRemoveReply: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let lead: String?
    public let members: [EngineHelperRoomMember]
}

public struct EngineHelperRoomAttachReply: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let folder: String?
}

public struct EngineHelperRoomReadFirstReply: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let readFirst: [String]
}

public struct EngineHelperRoomLabelReply: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let domains: [String]
}

public struct EngineHelperRoomNestReply: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let parent: String?
}

public struct EngineHelperRoomLeadReply: Equatable, Sendable, Decodable {
    public let roomId: String
    public let roomRevision: Int
    public let lead: String?
}

public struct EngineHelperRoomSubthreadDecideReply: Equatable, Sendable, Decodable {
    public let roomRevision: Int
    public let message: EngineHelperRoomMessage
    public let nextDeliveryPlan: EngineHelperRoomDeliveryPlan?
    public let halted: [String]?
}

public struct EngineHelperRoomImportLegacyReply: Equatable, Sendable, Decodable {
    public let imported: [String]
    public let skipped: [String]
}

// MARK: - Contract v4 Error

/// Typed error surface for Contract v4 calls, preserving structured `undo-conflict`
/// refusal details alongside standard `EngineHelperError` transport/protocol errors
/// and routing all 35 Contract v4 refusal reasons through `EngineHelperRefusalReasonV4.plainWords`.
public enum EngineHelperV4Error: Error, Equatable, Sendable {
    case helper(EngineHelperError)
    case refused(reason: String, operation: String)
    case undoConflict(EngineHelperUndoConflictDetails)

    public var plainWords: String {
        switch self {
        case .undoConflict(let details):
            if let warning = details.warning, !warning.isEmpty {
                return warning
            }
            return EngineHelperRefusalReasonV4.undoConflict.plainWords
        case .refused(let reason, let operation):
            return EngineHelperRefusalReasonV4.plainWords(for: reason, operation: operation)
        case .helper(.refused(let raw)):
            return EngineHelperRefusalReasonV4.plainWords(for: raw)
        case .helper(let err):
            return err.plainWords
        }
    }
}

// MARK: - Strict Contract v4 Codec

enum EngineHelperCodecV4 {
    static func isValidHex64(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
        }
    }

    static func isValidRoomId(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 80,
              value != "__proto__", value != "constructor", value != "prototype" else {
            return false
        }
        guard let first = value.unicodeScalars.first, first.value >= 97 && first.value <= 122 else {
            return false
        }
        return value.unicodeScalars.allSatisfy { s in
            (s.value >= 97 && s.value <= 122)
                || (s.value >= 48 && s.value <= 57)
                || s.value == 95
                || s.value == 45
        }
    }

    static func encodeRequestLine(id: String, operation: String, payload: [String: Any]) -> Result<Data, EngineHelperV4Error> {
        guard !id.isEmpty, id.utf16.count <= 128 else {
            return .failure(.refused(reason: EngineHelperRefusalReasonV4.invalidPayload.rawValue, operation: operation))
        }
        guard EngineHelperContractV4.operations.contains(operation) else {
            return .failure(.refused(reason: EngineHelperRefusalReasonV4.unknownOperation.rawValue, operation: operation))
        }
        guard !payload.keys.contains("actor"), !payload.keys.contains("source") else {
            return .failure(.refused(reason: EngineHelperRefusalReasonV4.unknownField.rawValue, operation: operation))
        }
        let object: [String: Any] = [
            "v": EngineHelperContractV4.version,
            "requestId": id,
            "operation": operation,
            "payload": payload,
        ]
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return .failure(.refused(reason: EngineHelperRefusalReasonV4.invalidPayload.rawValue, operation: operation))
        }
        if data.count > EngineHelperContractV4.maxRequestBytes {
            return .failure(.refused(reason: EngineHelperRefusalReasonV4.payloadTooLarge.rawValue, operation: operation))
        }
        data.append(0x0A)
        return .success(data)
    }

    static func requestLine(id: String, operation: String, payload: [String: Any]) -> Data? {
        try? encodeRequestLine(id: id, operation: operation, payload: payload).get()
    }

    static func envelopeVersion(_ line: Data, id: String, operation: String) -> Int? {
        guard line.count <= EngineHelperContractV4.maxReplyBytes,
              let head = try? JSONDecoder().decode(EngineHelperReplyHead.self, from: line),
              head.requestId == id,
              head.operation == operation,
              head.outcome == "ok" || head.outcome == "refused" else {
            return nil
        }
        return head.v
    }

    static func head(_ line: Data, id: String, operation: String) -> Result<EngineHelperReplyHead, EngineHelperV4Error> {
        guard line.count <= EngineHelperContractV4.maxReplyBytes,
              let head = try? JSONDecoder().decode(EngineHelperReplyHead.self, from: line),
              head.v == EngineHelperContractV4.version,
              head.requestId == id,
              head.operation == operation else {
            return .failure(.helper(.badReply))
        }
        switch head.outcome {
        case "ok":
            guard head.reason == nil else { return .failure(.helper(.badReply)) }
            return .success(head)
        case "refused":
            guard let reason = head.reason, !reason.isEmpty else {
                return .failure(.helper(.badReply))
            }
            if reason == EngineHelperRefusalReasonV4.undoConflict.rawValue {
                guard let details = try? JSONDecoder().decode(EngineHelperUndoConflictDetails.self, from: line),
                      !details.jobId.isEmpty,
                      Self.isValidHex64(details.conflictStateHash) else {
                    return .failure(.helper(.badReply))
                }
                return .failure(.undoConflict(details))
            }
            return .failure(.refused(reason: reason, operation: operation))
        default:
            return .failure(.helper(.badReply))
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ line: Data, id: String, operation: String) -> Result<T, EngineHelperV4Error> {
        switch head(line, id: id, operation: operation) {
        case .failure(let error):
            return .failure(error)
        case .success:
            guard let value = try? JSONDecoder().decode(type, from: line),
                  Self.isValidDecoded(value) else {
                return .failure(.helper(.badReply))
            }
            return .success(value)
        }
    }

    private static func isValidDeliveryPlan(_ plan: EngineHelperRoomDeliveryPlan) -> Bool {
        guard Self.isValidRoomId(plan.roomId),
              plan.roomRevision >= 1,
              plan.messageSeq >= 1,
              !plan.seat.isEmpty,
              !plan.lane.isEmpty,
              plan.generation >= 1,
              !plan.deliveryRequestId.isEmpty,
              plan.attempt >= 1,
              !plan.jobId.isEmpty,
              plan.jobId.count <= 80,
              plan.fencePlan.jobId == plan.jobId,
              plan.fencePlan.writable == false,
              plan.fencePlan.network != .on,
              plan.fencePlan.readOnly.count <= 1,
              plan.fencePlan.needsIsolatedReadOnlyDir == plan.fencePlan.readOnly.isEmpty else {
            return false
        }

        // F1: Validate transport, tool, network, subprocess restriction, and approval flags
        // strictly against the canonical Contract v4 lane table so a faulty helper can never
        // downgrade metered-spend confirmation, host approval, or Codex exec restriction.
        let lane = plan.lane.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let f = plan.fencePlan
        switch lane {
        case "claude":
            return f.transport == .fencedCLI
                && f.tool == .claude
                && f.network == .proxy
                && !f.denySubprocessExec
                && f.requiresProviderHostApproval
                && !f.requiresMeteredSpendConfirmation
        case "codex":
            return f.transport == .fencedCLI
                && f.tool == .codex
                && f.network == .proxy
                && f.denySubprocessExec
                && f.requiresProviderHostApproval
                && !f.requiresMeteredSpendConfirmation
        case "gemini":
            return f.transport == .fencedCLI
                && f.tool == .gemini
                && f.network == .proxy
                && !f.denySubprocessExec
                && f.requiresProviderHostApproval
                && f.requiresMeteredSpendConfirmation
        case "grok":
            return f.transport == .fencedCLI
                && f.tool == .grok
                && f.network == .proxy
                && !f.denySubprocessExec
                && f.requiresProviderHostApproval
                && f.requiresMeteredSpendConfirmation
        case "muse":
            return f.transport == .fencedCLI
                && f.tool == .muse
                && f.network == .proxy
                && !f.denySubprocessExec
                && f.requiresProviderHostApproval
                && f.requiresMeteredSpendConfirmation
        case "ollama":
            return f.transport == .localOllama
                && f.tool == .none
                && f.network == .none
                && !f.denySubprocessExec
                && !f.requiresProviderHostApproval
                && !f.requiresMeteredSpendConfirmation
        default:
            return f.transport == .fencedCLI
                && f.tool == .none
                && f.network == .none
                && !f.denySubprocessExec
                && !f.requiresProviderHostApproval
                && !f.requiresMeteredSpendConfirmation
        }
    }

    private static func isValidDecoded<T>(_ value: T) -> Bool {
        switch value {
        case let hello as EngineHelperHelloV4:
            if hello.memoryVault == .ready {
                return (hello.vaultRevision ?? -1) >= 0
            }
            return hello.vaultRevision == nil
        case let list as EngineHelperRoomsListReply:
            if !list.truncated && list.nextCursor != nil { return false }
            return list.rooms.allSatisfy { Self.isValidRoomId($0.roomId) && $0.roomRevision >= 1 && $0.memberCount >= 1 }
        case let room as EngineHelperRoomGetReply:
            if !room.truncated && room.nextAfterSeq != nil { return false }
            return Self.isValidRoomId(room.roomId)
                && room.roomRevision >= 1
                && EngineHelperContractV4.turnBudgetRange.contains(room.turnBudget)
                && room.turnsUsed >= 0
        case let say as EngineHelperRoomSayReply:
            guard say.roomRevision >= 1 else { return false }
            if let plan = say.nextDeliveryPlan, !Self.isValidDeliveryPlan(plan) { return false }
            return true
        case let rec as EngineHelperRoomDeliveryRecordReply:
            guard rec.roomRevision >= 1 else { return false }
            if let plan = rec.nextDeliveryPlan, !Self.isValidDeliveryPlan(plan) { return false }
            return true
        case let retry as EngineHelperRoomDeliveryRetryReply:
            return retry.roomRevision >= 1 && Self.isValidDeliveryPlan(retry.nextDeliveryPlan)
        case let resume as EngineHelperRoomResumeReply:
            if let plan = resume.nextDeliveryPlan, !Self.isValidDeliveryPlan(plan) { return false }
            return true
        case let created as EngineHelperRoomCreateReply:
            return Self.isValidRoomId(created.roomId)
                && created.roomRevision >= 1
                && EngineHelperContractV4.turnBudgetRange.contains(created.turnBudget)
        case let added as EngineHelperRoomMemberAddReply:
            return Self.isValidRoomId(added.roomId) && added.roomRevision >= 1
        case let removed as EngineHelperRoomMemberRemoveReply:
            return Self.isValidRoomId(removed.roomId) && removed.roomRevision >= 1
        case let attached as EngineHelperRoomAttachReply:
            return Self.isValidRoomId(attached.roomId) && attached.roomRevision >= 1
        case let readFirst as EngineHelperRoomReadFirstReply:
            return Self.isValidRoomId(readFirst.roomId) && readFirst.roomRevision >= 1
        case let labeled as EngineHelperRoomLabelReply:
            return Self.isValidRoomId(labeled.roomId) && labeled.roomRevision >= 1
        case let nested as EngineHelperRoomNestReply:
            return Self.isValidRoomId(nested.roomId) && nested.roomRevision >= 1
        case let lead as EngineHelperRoomLeadReply:
            return Self.isValidRoomId(lead.roomId) && lead.roomRevision >= 1
        case let decided as EngineHelperRoomSubthreadDecideReply:
            guard decided.roomRevision >= 1 else { return false }
            if let plan = decided.nextDeliveryPlan, !Self.isValidDeliveryPlan(plan) { return false }
            return true
        // Cumulative v3 invariants
        case let inbox as EngineHelperDecisionsInbox:
            guard inbox.status != .unreadable else { return false }
            if inbox.status == .missing {
                return inbox.pending.isEmpty && !inbox.truncated && inbox.nextCursor == nil
            }
            return true
        case let history as EngineHelperDecisionsHistory:
            guard history.status != .unreadable else { return false }
            if history.status == .missing { return history.entries.isEmpty && !history.truncated }
            return true
        case let snapshots as EngineHelperSnapshotListReply:
            guard snapshots.status != .unreadable else { return false }
            if snapshots.status == .missing {
                return snapshots.snapshots.isEmpty && !snapshots.truncated && snapshots.nextCursor == nil
            }
            return true
        case let inspect as EngineHelperSnapshotInspectReply:
            return !inspect.jobId.isEmpty
                && Self.isValidHex64(inspect.conflictStateHash)
                && inspect.changesToRevertCount >= 0
        case let planned as EngineHelperFenceProfileReply:
            return planned.profile.protectedNamesCount == planned.profile.protectedNames.count
                && planned.profile.protectedDirsCount == planned.profile.protectedDirs.count
        // Cumulative v2 memory invariants (1:1 with EngineHelperCodecV3)
        case let overview as EngineHelperMemoryOverview:
            guard Self.validVaultStatusAndRevision(overview.vaultStatus, overview.vaultRevision) else { return false }
            if overview.vaultStatus == .missing {
                return overview.spaces.isEmpty && overview.projects.isEmpty
                    && overview.counts.memories == 0 && overview.counts.inbox == 0
                    && overview.counts.trash == 0 && overview.counts.records == 0
            }
            return true
        case let list as EngineHelperMemoryList:
            guard Self.validVaultStatusAndRevision(list.vaultStatus, list.vaultRevision) else { return false }
            if list.vaultStatus == .missing { return list.memories.isEmpty && !list.truncated }
            return true
        case let inbox as EngineHelperMemoryInbox:
            guard Self.validVaultStatusAndRevision(inbox.vaultStatus, inbox.vaultRevision) else { return false }
            if inbox.vaultStatus == .missing { return inbox.proposals.isEmpty && !inbox.truncated }
            return true
        case let trash as EngineHelperMemoryTrash:
            guard Self.validVaultStatusAndRevision(trash.vaultStatus, trash.vaultRevision) else { return false }
            if trash.vaultStatus == .missing { return trash.items.isEmpty && !trash.truncated }
            return trash.items.allSatisfy { (0...30).contains($0.daysRemaining) }
        case let search as EngineHelperMemorySearch:
            guard Self.validVaultStatusAndRevision(search.vaultStatus, search.vaultRevision) else { return false }
            if search.vaultStatus == .missing { return search.abstained && search.hits.isEmpty && !search.truncated }
            return true
        case let detail as EngineHelperMemoryDetail:
            return detail.vaultRevision >= 0
        case let decide as EngineHelperMemoryDecideReply:
            return decide.vaultRevision >= 0
        case let mutation as EngineHelperMemoryMutationReply:
            return mutation.vaultRevision >= 0
        case let forget as EngineHelperMemoryForgetReply:
            return forget.vaultRevision >= 0
        case let undo as EngineHelperMemoryUndoReply:
            return undo.vaultRevision >= 0
        case let pin as EngineHelperMemoryPinReply:
            return pin.vaultRevision >= 0
        case let spaceAdd as EngineHelperMemorySpaceAddReply:
            return spaceAdd.vaultRevision >= 0
        case let projectAssign as EngineHelperMemoryProjectAssignReply:
            return projectAssign.vaultRevision >= 0
        default:
            return true
        }
    }

    private static func validVaultStatusAndRevision(_ status: EngineHelperVaultStatus, _ revision: Int?) -> Bool {
        switch status {
        case .ready:
            return (revision ?? -1) >= 0
        case .missing:
            return revision == nil
        case .locked, .unreadable:
            return false
        }
    }
}

// MARK: - Typed Cumulative Contract v4 Client

/// Typed Contract v4 client covering all 53 cumulative operations over any line transport
/// (`EngineHelperV3Transport`). Enforces one in-flight request at a time via a FIFO turn gate,
/// strict `v: 4` envelopes, and tiered per-operation timeouts (5s default for fast & `rooms.*`
/// ops, 60s for the five filesystem-scanning snapshot ops).
public actor EngineHelperRoomsClient {
    private let transport: any EngineHelperV3Transport
    private let idGenerator: @Sendable () -> String
    private let fastTimeout: Duration
    private let filesystemTimeout: Duration
    private var isExchanging = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(transport: any EngineHelperV3Transport,
                fastTimeout: Duration = EngineHelperContractV4.defaultTimeout,
                filesystemTimeout: Duration = EngineHelperContractV4.filesystemTimeout,
                idGenerator: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.transport = transport
        self.fastTimeout = fastTimeout
        self.filesystemTimeout = filesystemTimeout
        self.idGenerator = idGenerator
    }

    // MARK: Core & Runs (4 ops)

    public func handshake(verifyDeliveryCapabilities: Bool = true) async throws -> EngineHelperV4Handshake {
        await acquireTurn()
        defer { releaseTurn() }
        try Task.checkCancellation()

        let id = idGenerator()
        let line: Data
        switch EngineHelperCodecV4.encodeRequestLine(id: id, operation: "hello", payload: [:]) {
        case .success(let encoded): line = encoded
        case .failure(let error): throw error
        }
        let replyLine = try await exchangeMapped(line, operation: "hello")
        if let seenVersion = EngineHelperCodecV4.envelopeVersion(replyLine, id: id, operation: "hello"),
           seenVersion != EngineHelperContractV4.version {
            return .versionMismatch(seen: seenVersion)
        }
        let reply: EngineHelperHelloV4
        switch EngineHelperCodecV4.decode(EngineHelperHelloV4.self, replyLine, id: id, operation: "hello") {
        case .success(let value): reply = value
        case .failure(let error): throw error
        }
        guard reply.contractVersion == EngineHelperContractV4.version else {
            return .versionMismatch(seen: reply.contractVersion)
        }
        guard Set(EngineHelperContractV4.operations).isSubset(of: Set(reply.operations)) else {
            throw EngineHelperV4Error.helper(.badReply)
        }
        if verifyDeliveryCapabilities {
            // Zero-side-effect schema probe: an up-to-date v4 helper accepts `attempt` and `haltTurn`
            // in `onlyKeys` and immediately refuses missing `roomId` with `invalid-payload` before
            // touching disk or Keychain; an older v4 build refuses them with `unknown-field`.
            let probeId = idGenerator()
            let probeLine: Data
            switch EngineHelperCodecV4.encodeRequestLine(
                id: probeId,
                operation: "rooms.delivery.record",
                payload: ["attempt": 1, "haltTurn": true]
            ) {
            case .success(let encoded): probeLine = encoded
            case .failure(let error): throw error
            }
            let probeReply = try await exchangeMapped(probeLine, operation: "rooms.delivery.record")
            switch EngineHelperCodecV4.head(probeReply, id: probeId, operation: "rooms.delivery.record") {
            case .failure(.refused(reason: EngineHelperRefusalReasonV4.invalidPayload.rawValue, operation: "rooms.delivery.record")):
                break
            case .failure(.refused(reason: EngineHelperRefusalReasonV4.unknownField.rawValue, operation: "rooms.delivery.record")):
                return .incompatibleHelper(
                    reason: "This engine helper does not support attempt-bound room deliveries. Update the engine helper and try again."
                )
            case .success:
                throw EngineHelperV4Error.helper(.badReply)
            case .failure(let error):
                throw error
            }
        }
        return .ready(reply)
    }

    public func hello(verifyDeliveryCapabilities: Bool = true) async throws -> EngineHelperHelloV4 {
        switch try await handshake(verifyDeliveryCapabilities: verifyDeliveryCapabilities) {
        case .ready(let reply): return reply
        case .versionMismatch, .incompatibleHelper: throw EngineHelperV4Error.helper(.badReply)
        }
    }

    public func listRuns(limit: Int = 50) async throws -> EngineHelperRunList {
        try await ask(EngineHelperRunList.self, "runs.list", ["limit": max(1, min(200, limit))])
    }

    public func run(id runId: String) async throws -> EngineHelperRunDetail {
        try await ask(EngineHelperRunDetail.self, "runs.get", ["runId": runId])
    }

    public func bye() async throws -> EngineHelperByeReply {
        try await ask(EngineHelperByeReply.self, "bye", [:])
    }

    // MARK: Cumulative Memory (17 ops)

    public func memoryOverview() async throws -> EngineHelperMemoryOverview {
        try await ask(EngineHelperMemoryOverview.self, "memory.overview", [:])
    }

    public func listMemories(space: String? = nil, limit: Int? = nil) async throws -> EngineHelperMemoryList {
        var payload: [String: Any] = [:]
        if let space { payload["space"] = space }
        if let limit { payload["limit"] = max(1, min(200, limit)) }
        return try await ask(EngineHelperMemoryList.self, "memory.list", payload)
    }

    public func getMemory(id memoryId: String) async throws -> EngineHelperMemoryDetail {
        try await ask(EngineHelperMemoryDetail.self, "memory.get", ["memoryId": memoryId])
    }

    public func memoryInbox(limit: Int? = nil) async throws -> EngineHelperMemoryInbox {
        var payload: [String: Any] = [:]
        if let limit { payload["limit"] = max(1, min(200, limit)) }
        return try await ask(EngineHelperMemoryInbox.self, "memory.inbox", payload)
    }

    public func memoryTrash(limit: Int? = nil) async throws -> EngineHelperMemoryTrash {
        var payload: [String: Any] = [:]
        if let limit { payload["limit"] = max(1, min(200, limit)) }
        return try await ask(EngineHelperMemoryTrash.self, "memory.trash", payload)
    }

    public func searchMemories(query: String, space: String? = nil, limit: Int? = nil) async throws -> EngineHelperMemorySearch {
        var payload: [String: Any] = ["query": query]
        if let space { payload["space"] = space }
        if let limit { payload["limit"] = max(1, min(50, limit)) }
        return try await ask(EngineHelperMemorySearch.self, "memory.search", payload)
    }

    public func decideMemory(expectedRevision: Int,
                             proposalId: String,
                             action: EngineHelperDecideAction,
                             text: String? = nil,
                             space: String? = nil,
                             subject: String? = nil,
                             save: Bool? = nil) async throws -> EngineHelperMemoryDecideReply {
        var payload: [String: Any] = [
            "expectedRevision": expectedRevision,
            "proposalId": proposalId,
            "action": action.rawValue,
        ]
        if let text { payload["text"] = text }
        if let space { payload["space"] = space }
        if let subject { payload["subject"] = subject }
        if let save { payload["save"] = save }
        return try await ask(EngineHelperMemoryDecideReply.self, "memory.decide", payload)
    }

    public func correctMemory(expectedRevision: Int, memoryId: String, text: String) async throws -> EngineHelperMemoryMutationReply {
        try await ask(EngineHelperMemoryMutationReply.self, "memory.correct", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
            "text": text,
        ])
    }

    public func forgetMemory(expectedRevision: Int, memoryId: String) async throws -> EngineHelperMemoryForgetReply {
        try await ask(EngineHelperMemoryForgetReply.self, "memory.forget", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
        ])
    }

    public func restoreMemory(expectedRevision: Int, memoryId: String) async throws -> EngineHelperMemoryMutationReply {
        try await ask(EngineHelperMemoryMutationReply.self, "memory.restore", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
        ])
    }

    public func undoMemory(expectedRevision: Int, opId: String) async throws -> EngineHelperMemoryUndoReply {
        try await ask(EngineHelperMemoryUndoReply.self, "memory.undo", [
            "expectedRevision": expectedRevision,
            "opId": opId,
        ])
    }

    public func allowMemoryCloud(expectedRevision: Int, memoryId: String) async throws -> EngineHelperMemoryMutationReply {
        try await ask(EngineHelperMemoryMutationReply.self, "memory.allowCloud", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
        ])
    }

    public func shareMemory(expectedRevision: Int, memoryId: String, spaceId: String) async throws -> EngineHelperMemoryMutationReply {
        try await ask(EngineHelperMemoryMutationReply.self, "memory.share", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
            "spaceId": spaceId,
        ])
    }

    public func moveMemory(expectedRevision: Int, memoryId: String, spaceId: String, subject: String? = nil) async throws -> EngineHelperMemoryMutationReply {
        var payload: [String: Any] = [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
            "spaceId": spaceId,
        ]
        if let subject { payload["subject"] = subject }
        return try await ask(EngineHelperMemoryMutationReply.self, "memory.move", payload)
    }

    public func pinMemory(expectedRevision: Int, memoryId: String, pinned: Bool) async throws -> EngineHelperMemoryPinReply {
        try await ask(EngineHelperMemoryPinReply.self, "memory.pin", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
            "pinned": pinned,
        ])
    }

    public func addMemorySpace(expectedRevision: Int, id: String, name: String, kind: EngineHelperAddableSpaceKind) async throws -> EngineHelperMemorySpaceAddReply {
        try await ask(EngineHelperMemorySpaceAddReply.self, "memory.spaceAdd", [
            "expectedRevision": expectedRevision,
            "id": id,
            "name": name,
            "kind": kind.rawValue,
        ])
    }

    public func assignMemoryProject(expectedRevision: Int, project: String, spaceId: String?) async throws -> EngineHelperMemoryProjectAssignReply {
        let spaceValue: Any = spaceId ?? NSNull()
        return try await ask(EngineHelperMemoryProjectAssignReply.self, "memory.projectAssign", [
            "expectedRevision": expectedRevision,
            "project": project,
            "spaceId": spaceValue,
        ])
    }

    // MARK: Cumulative Decision Inbox (7 ops)

    public func decisionsInbox(limit: Int? = nil, afterCursor: String? = nil) async throws -> EngineHelperDecisionsInbox {
        var payload: [String: Any] = [:]
        if let limit { payload["limit"] = max(1, min(200, limit)) }
        if let afterCursor { payload["afterCursor"] = afterCursor }
        return try await ask(EngineHelperDecisionsInbox.self, "decisions.inbox", payload)
    }

    public func decisionsHistory(fromSeq: Int? = nil, toSeq: Int? = nil, limit: Int? = nil) async throws -> EngineHelperDecisionsHistory {
        var payload: [String: Any] = [:]
        if let fromSeq { payload["fromSeq"] = fromSeq }
        if let toSeq { payload["toSeq"] = toSeq }
        if let limit { payload["limit"] = max(1, min(200, limit)) }
        return try await ask(EngineHelperDecisionsHistory.self, "decisions.history", payload)
    }

    public func decisionStatus(decisionId: String) async throws -> EngineHelperDecisionStatusReply {
        try await ask(EngineHelperDecisionStatusReply.self, "decisions.status", ["decisionId": decisionId])
    }

    public func askDecision(decisionId: String,
                            actionId: String,
                            description: String,
                            details: EngineHelperDecisionAskDetails) async throws -> EngineHelperDecisionAskReply {
        try await ask(EngineHelperDecisionAskReply.self, "decisions.ask", [
            "decisionId": decisionId,
            "actionId": actionId,
            "fenceKind": details.fenceKind.rawValue,
            "description": description,
            "details": details.toPayload(),
        ])
    }

    public func decide(decisionId: String,
                       decision: EngineHelperDecisionAction,
                       deferMode: EngineHelperDecisionDeferMode? = nil) async throws -> EngineHelperDecisionDecideReply {
        var payload: [String: Any] = [
            "decisionId": decisionId,
            "decision": decision.rawValue,
        ]
        if let deferMode { payload["deferMode"] = deferMode.rawValue }
        return try await ask(EngineHelperDecisionDecideReply.self, "decisions.decide", payload)
    }

    public func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> EngineHelperDecisionClaimReply {
        try await ask(EngineHelperDecisionClaimReply.self, "decisions.claim", [
            "decisionId": decisionId,
            "actionId": actionId,
            "digest": digest,
        ])
    }

    public func finishDecision(decisionId: String,
                               claimId: String,
                               outcome: EngineHelperDecisionCompletionOutcome) async throws -> EngineHelperDecisionFinishReply {
        try await ask(EngineHelperDecisionFinishReply.self, "decisions.finish", [
            "decisionId": decisionId,
            "claimId": claimId,
            "outcome": outcome.rawValue,
        ])
    }

    // MARK: Cumulative Fence & Snapshots (9 ops)

    public func planFenceProfile(jobId: String,
                                 workDir: String,
                                 readOnly: [String]? = nil,
                                 tool: String? = nil,
                                 toolHome: String? = nil,
                                 network: EngineHelperFenceNetworkMode? = nil,
                                 proxyPorts: [Int]? = nil,
                                 denySubprocessExec: Bool? = nil,
                                 allowedExecBinary: String? = nil) async throws -> EngineHelperFenceProfileReply {
        var payload: [String: Any] = ["jobId": jobId, "workDir": workDir]
        if let readOnly { payload["readOnly"] = readOnly }
        if let tool { payload["tool"] = tool }
        if let toolHome { payload["toolHome"] = toolHome }
        if let network { payload["network"] = network.rawValue }
        if let proxyPorts { payload["proxyPorts"] = proxyPorts }
        if let denySubprocessExec { payload["denySubprocessExec"] = denySubprocessExec }
        if let allowedExecBinary { payload["allowedExecBinary"] = allowedExecBinary }
        return try await ask(EngineHelperFenceProfileReply.self, "fence.profile.plan", payload)
    }

    public func createSnapshot(jobId: String, workDir: String, retentionDays: Int? = nil) async throws -> EngineHelperSnapshotCreateReply {
        var payload: [String: Any] = ["jobId": jobId, "workDir": workDir]
        if let retentionDays { payload["retentionDays"] = retentionDays }
        return try await ask(EngineHelperSnapshotCreateReply.self, "fence.snapshots.create", payload)
    }

    public func finishSnapshot(jobId: String,
                               status: EngineHelperSnapshotCompletionStatus = .completed) async throws -> EngineHelperSnapshotFinishReply {
        try await ask(EngineHelperSnapshotFinishReply.self, "fence.snapshots.finish", [
            "jobId": jobId,
            "status": status.rawValue,
        ])
    }

    public func listSnapshots(limit: Int? = nil, afterCursor: String? = nil) async throws -> EngineHelperSnapshotListReply {
        var payload: [String: Any] = [:]
        if let limit { payload["limit"] = max(1, min(200, limit)) }
        if let afterCursor { payload["afterCursor"] = afterCursor }
        return try await ask(EngineHelperSnapshotListReply.self, "fence.snapshots.list", payload)
    }

    public func inspectSnapshot(jobId: String,
                                afterPath: String? = nil,
                                expectedConflictStateHash: String? = nil,
                                limit: Int? = nil) async throws -> EngineHelperSnapshotInspectReply {
        var payload: [String: Any] = ["jobId": jobId]
        if let afterPath { payload["afterPath"] = afterPath }
        if let expectedConflictStateHash { payload["expectedConflictStateHash"] = expectedConflictStateHash }
        if let limit { payload["limit"] = max(1, min(200, limit)) }
        return try await ask(EngineHelperSnapshotInspectReply.self, "fence.snapshots.inspect", payload)
    }

    public func undoSnapshot(jobId: String,
                             confirmConflictOverwrite: Bool = false,
                             expectedConflictStateHash: String? = nil) async throws -> EngineHelperSnapshotUndoReply {
        var payload: [String: Any] = [
            "jobId": jobId,
            "confirmConflictOverwrite": confirmConflictOverwrite,
        ]
        if let expectedConflictStateHash { payload["expectedConflictStateHash"] = expectedConflictStateHash }
        return try await ask(EngineHelperSnapshotUndoReply.self, "fence.snapshots.undo", payload)
    }

    public func pruneSnapshots(retentionDays: Int? = nil) async throws -> EngineHelperSnapshotPruneReply {
        var payload: [String: Any] = [:]
        if let retentionDays { payload["retentionDays"] = retentionDays }
        return try await ask(EngineHelperSnapshotPruneReply.self, "fence.snapshots.prune", payload)
    }

    public func listJobKeys(jobId: String) async throws -> EngineHelperJobKeysListReply {
        try await ask(EngineHelperJobKeysListReply.self, "fence.keys.list", ["jobId": jobId])
    }

    public func toggleJobKey(jobId: String, keyName: String, enabled: Bool) async throws -> EngineHelperJobKeyToggleReply {
        try await ask(EngineHelperJobKeyToggleReply.self, "fence.keys.toggle", [
            "jobId": jobId,
            "keyName": keyName,
            "enabled": enabled,
        ])
    }

    // MARK: Meeting Rooms (16 ops)

    public func listRooms(domain: String? = nil,
                          parent: String?? = nil,
                          cursor: String? = nil,
                          limit: Int? = nil) async throws -> EngineHelperRoomsListReply {
        var payload: [String: Any] = [:]
        if let domain { payload["domain"] = domain }
        if let parentOpt = parent {
            payload["parent"] = parentOpt ?? NSNull()
        }
        if let cursor { payload["cursor"] = cursor }
        if let limit { payload["limit"] = max(1, min(100, limit)) }
        return try await ask(EngineHelperRoomsListReply.self, "rooms.list", payload)
    }

    public func getRoom(roomId: String,
                        afterSeq: Int? = nil,
                        limit: Int? = nil) async throws -> EngineHelperRoomGetReply {
        var payload: [String: Any] = ["roomId": roomId]
        if let afterSeq { payload["afterSeq"] = max(0, afterSeq) }
        if let limit { payload["limit"] = max(1, min(100, limit)) }
        return try await ask(EngineHelperRoomGetReply.self, "rooms.get", payload)
    }

    public func sayInRoom(roomId: String,
                          body: String,
                          expectedRevision: Int) async throws -> EngineHelperRoomSayReply {
        try await ask(EngineHelperRoomSayReply.self, "rooms.say", [
            "roomId": roomId,
            "body": body,
            "expectedRevision": expectedRevision,
        ])
    }

    /// Native `RoomTurnCoordinator` only: claim a delivery (`status: "sent"`) atomically bound to
    /// `planRevision` and `attempt`. Launch a worker ONLY when `reply.recorded == true`.
    public func recordRoomDeliverySent(roomId: String,
                                       deliveryRequestId: String,
                                       messageSeq: Int,
                                       seat: String,
                                       planRevision: Int,
                                       attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
        guard attempt >= 1 else {
            throw EngineHelperV4Error.refused(
                reason: EngineHelperRefusalReasonV4.invalidPayload.rawValue,
                operation: "rooms.delivery.record"
            )
        }
        return try await ask(EngineHelperRoomDeliveryRecordReply.self, "rooms.delivery.record", [
            "roomId": roomId,
            "deliveryRequestId": deliveryRequestId,
            "messageSeq": messageSeq,
            "seat": seat,
            "status": EngineHelperRoomDeliveryStatus.sent.rawValue,
            "planRevision": planRevision,
            "attempt": attempt,
        ])
    }

    /// Native `RoomTurnCoordinator` only: record a completed seat reply (`status: "delivered"`),
    /// bound to the active `attempt` so a late completion from attempt 1 can never finish attempt 2.
    public func recordRoomDeliveryDelivered(roomId: String,
                                            deliveryRequestId: String,
                                            messageSeq: Int,
                                            seat: String,
                                            body: String,
                                            attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
        guard attempt >= 1 else {
            throw EngineHelperV4Error.refused(
                reason: EngineHelperRefusalReasonV4.invalidPayload.rawValue,
                operation: "rooms.delivery.record"
            )
        }
        return try await ask(EngineHelperRoomDeliveryRecordReply.self, "rooms.delivery.record", [
            "roomId": roomId,
            "deliveryRequestId": deliveryRequestId,
            "messageSeq": messageSeq,
            "seat": seat,
            "status": EngineHelperRoomDeliveryStatus.delivered.rawValue,
            "body": body,
            "attempt": attempt,
        ])
    }

    /// Native `RoomTurnCoordinator` only: record an interrupted or cancelled delivery (`status: "unknown"`),
    /// bound to the active `attempt` so a late cancellation from attempt 1 can never cancel attempt 2.
    /// Set `haltTurn: true` when the owner clicks Stop so multi-seat rooms stay paused across relaunch.
    public func recordRoomDeliveryUnknown(roomId: String,
                                          deliveryRequestId: String,
                                          messageSeq: Int,
                                          seat: String,
                                          attempt: Int,
                                          error: String? = nil,
                                          haltTurn: Bool? = nil) async throws -> EngineHelperRoomDeliveryRecordReply {
        guard attempt >= 1 else {
            throw EngineHelperV4Error.refused(
                reason: EngineHelperRefusalReasonV4.invalidPayload.rawValue,
                operation: "rooms.delivery.record"
            )
        }
        var payload: [String: Any] = [
            "roomId": roomId,
            "deliveryRequestId": deliveryRequestId,
            "messageSeq": messageSeq,
            "seat": seat,
            "status": EngineHelperRoomDeliveryStatus.unknown.rawValue,
            "attempt": attempt,
        ]
        if let error { payload["error"] = error }
        if let haltTurn { payload["haltTurn"] = haltTurn }
        return try await ask(EngineHelperRoomDeliveryRecordReply.self, "rooms.delivery.record", payload)
    }

    public func retryRoomDelivery(roomId: String,
                                  deliveryRequestId: String,
                                  expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply {
        try await ask(EngineHelperRoomDeliveryRetryReply.self, "rooms.delivery.retry", [
            "roomId": roomId,
            "deliveryRequestId": deliveryRequestId,
            "expectedRevision": expectedRevision,
        ])
    }

    /// Native `RoomTurnCoordinator` only: reconcile dangling `"sent"` / `"retry-pending"` deliveries
    /// on startup or helper restart without auto-resending. Pass `activeDeliveryRequestIds` when only
    /// `engine-helper` restarted while supervised workers remain live in the same app process.
    public func resumeRooms(roomId: String? = nil,
                            activeDeliveryRequestIds: [String]? = nil) async throws -> EngineHelperRoomResumeReply {
        var payload: [String: Any] = [:]
        if let roomId { payload["roomId"] = roomId }
        if let activeDeliveryRequestIds { payload["activeDeliveryRequestIds"] = activeDeliveryRequestIds }
        return try await ask(EngineHelperRoomResumeReply.self, "rooms.resume", payload)
    }

    /// Native AppKit only.
    public func createRoom(roomId: String,
                           title: String? = nil,
                           agentsMayAddress: Bool? = nil,
                           turnBudget: Int? = nil,
                           domains: [String]? = nil,
                           parent: String? = nil) async throws -> EngineHelperRoomCreateReply {
        var payload: [String: Any] = ["roomId": roomId]
        if let title { payload["title"] = title }
        if let agentsMayAddress { payload["agentsMayAddress"] = agentsMayAddress }
        if let turnBudget { payload["turnBudget"] = turnBudget }
        if let domains { payload["domains"] = domains }
        if let parent { payload["parent"] = parent }
        return try await ask(EngineHelperRoomCreateReply.self, "rooms.create", payload)
    }

    /// Native AppKit only.
    public func addRoomMember(roomId: String,
                              expectedRevision: Int,
                              name: String,
                              lane: String,
                              model: String? = nil,
                              folder: String? = nil,
                              speaksFor: String? = nil) async throws -> EngineHelperRoomMemberAddReply {
        var payload: [String: Any] = [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "name": name,
            "lane": lane,
        ]
        if let model { payload["model"] = model }
        if let folder { payload["folder"] = folder }
        if let speaksFor { payload["speaksFor"] = speaksFor }
        return try await ask(EngineHelperRoomMemberAddReply.self, "rooms.member.add", payload)
    }

    /// Native AppKit only.
    public func removeRoomMember(roomId: String,
                                 expectedRevision: Int,
                                 name: String) async throws -> EngineHelperRoomMemberRemoveReply {
        try await ask(EngineHelperRoomMemberRemoveReply.self, "rooms.member.remove", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "name": name,
        ])
    }

    /// Native AppKit only. Pass `nil` for `folder` to detach the room folder.
    public func attachRoomFolder(roomId: String,
                                 expectedRevision: Int,
                                 folder: String?) async throws -> EngineHelperRoomAttachReply {
        try await ask(EngineHelperRoomAttachReply.self, "rooms.attach", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "folder": folder ?? NSNull(),
        ])
    }

    /// Native AppKit only.
    public func setRoomReadFirst(roomId: String,
                                 expectedRevision: Int,
                                 files: [String]) async throws -> EngineHelperRoomReadFirstReply {
        try await ask(EngineHelperRoomReadFirstReply.self, "rooms.readFirst.set", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "files": files,
        ])
    }

    /// Native AppKit only.
    public func setRoomDomains(roomId: String,
                               expectedRevision: Int,
                               domains: [String]) async throws -> EngineHelperRoomLabelReply {
        try await ask(EngineHelperRoomLabelReply.self, "rooms.label.set", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "domains": domains,
        ])
    }

    /// Native AppKit only. Pass `nil` for `parent` to un-nest a room.
    public func setRoomParent(roomId: String,
                              expectedRevision: Int,
                              parent: String?) async throws -> EngineHelperRoomNestReply {
        try await ask(EngineHelperRoomNestReply.self, "rooms.nest.set", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "parent": parent ?? NSNull(),
        ])
    }

    /// Native AppKit only.
    public func setRoomLead(roomId: String,
                            expectedRevision: Int,
                            name: String) async throws -> EngineHelperRoomLeadReply {
        try await ask(EngineHelperRoomLeadReply.self, "rooms.lead.set", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "name": name,
        ])
    }

    /// Native AppKit only.
    public func decideRoomSubthread(roomId: String,
                                    expectedRevision: Int,
                                    verdict: EngineHelperRoomSubthreadVerdict,
                                    note: String? = nil) async throws -> EngineHelperRoomSubthreadDecideReply {
        var payload: [String: Any] = [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "verdict": verdict.rawValue,
        ]
        if let note { payload["note"] = note }
        return try await ask(EngineHelperRoomSubthreadDecideReply.self, "rooms.subthread.decide", payload)
    }

    /// Native AppKit only (hard-refused by helper in True Convo Test mode).
    public func importLegacyRooms(roomId: String? = nil,
                                  legacyDir: String? = nil) async throws -> EngineHelperRoomImportLegacyReply {
        var payload: [String: Any] = [:]
        if let roomId { payload["roomId"] = roomId }
        if let legacyDir { payload["legacyDir"] = legacyDir }
        return try await ask(EngineHelperRoomImportLegacyReply.self, "rooms.importLegacy", payload)
    }

    // MARK: Internals (FIFO Turn Gate + Strict v4 Framing)

    private func ask<T: Decodable>(_ type: T.Type,
                                   _ operation: String,
                                   _ payload: [String: Any]) async throws -> T {
        await acquireTurn()
        defer { releaseTurn() }
        try Task.checkCancellation()

        let id = idGenerator()
        let line: Data
        switch EngineHelperCodecV4.encodeRequestLine(id: id, operation: operation, payload: payload) {
        case .success(let encoded): line = encoded
        case .failure(let error): throw error
        }
        let replyLine = try await exchangeMapped(line, operation: operation)
        switch EngineHelperCodecV4.decode(type, replyLine, id: id, operation: operation) {
        case .success(let value): return value
        case .failure(let error): throw error
        }
    }

    private func exchangeMapped(_ line: Data, operation: String) async throws -> Data {
        let deadline = EngineHelperContractV4.timeout(for: operation, fast: fastTimeout, filesystem: filesystemTimeout)
        do {
            return try await transport.exchange(line, timeout: deadline)
        } catch let error as EngineHelperV4Error {
            throw error
        } catch let error as EngineHelperV3Error {
            switch error {
            case .helper(let helperError):
                throw EngineHelperV4Error.helper(helperError)
            case .undoConflict(let details):
                throw EngineHelperV4Error.undoConflict(details)
            }
        } catch let error as EngineHelperError {
            throw EngineHelperV4Error.helper(error)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw EngineHelperV4Error.helper(.stopped)
        }
    }

    private func acquireTurn() async {
        if !isExchanging {
            isExchanging = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseTurn() {
        if waiters.isEmpty {
            isExchanging = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}
