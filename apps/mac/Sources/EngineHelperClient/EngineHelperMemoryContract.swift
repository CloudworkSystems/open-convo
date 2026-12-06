import Foundation

// The engine helper's wire, contract v2 (docs/engine-helper-contract-v2.md).
// Pure Swift models, strict codec, and typed async client over a line transport.
// Contract v1 (EngineHelperContract.swift) stays untouched so existing Runs
// wiring and tests remain green during transition.

public enum EngineHelperContractV2 {
    public static let version = 2
    public static let operations: [String] = [
        "hello",
        "runs.list",
        "runs.get",
        "bye",
        "memory.overview",
        "memory.list",
        "memory.get",
        "memory.inbox",
        "memory.trash",
        "memory.search",
        "memory.decide",
        "memory.correct",
        "memory.forget",
        "memory.restore",
        "memory.undo",
        "memory.allowCloud",
        "memory.share",
        "memory.move",
        "memory.pin",
        "memory.spaceAdd",
        "memory.projectAssign",
    ]
    /// Longest request line accepted by the helper, in UTF-8 bytes (newline excluded).
    public static let maxRequestBytes = 64 * 1024
    /// Longest reply line read, in UTF-8 bytes: the helper's 1 MiB limit plus 64 KiB.
    public static let maxReplyBytes = 1_048_576 + 65_536
    /// Pinned SHA-256 of `docs/engine-helper-v2.json` (48 invented shared test cases).
    public static let pinnedVectorsSHA256 = "771de578f5a6cc1dde69e3fe55b335f1463bc87470879b601aab27c78737bdc6"
}

/// Key custody mode passed to `--keys` when launching `engine-helper --contract 2`.
public enum EngineHelperKeysMode: String, Equatable, Sendable, CaseIterable {
    case memory = "memory"
    case testKeychain = "test-keychain"
    case keychain = "keychain"
}

public enum EngineHelperVaultStatus: String, Equatable, Sendable, Decodable {
    case ready
    case missing
    case locked
    case unreadable
}

public enum EngineHelperSpaceKind: String, Equatable, Sendable, Decodable {
    case personal
    case business
    case family
}

/// Space kinds allowed for `memory.spaceAdd` (`personal` already exists).
public enum EngineHelperAddableSpaceKind: String, Equatable, Sendable {
    case business
    case family
}

public enum EngineHelperProposalKind: String, Equatable, Sendable, Decodable {
    case new
    case update
    case retire
    case merge
}

public enum EngineHelperDecideAction: String, Equatable, Sendable {
    case keep
    case edit
    case drop
}

public enum EngineHelperSearchHitKind: String, Equatable, Sendable, Decodable {
    case memory
    case record
}

/// Known Contract v2 refusal reasons and their plain-English messages
/// (docs/plans/engine-join-memory.md, "When It Goes Wrong").
public enum EngineHelperRefusalReason: String, Equatable, Sendable, CaseIterable {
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
    case ruleRefused = "rule-refused"

    public var plainWords: String {
        switch self {
        case .vaultMissing:
            return "No memory safe at this path yet — initialize the test vault once before saving."
        case .vaultLocked:
            return "Your memory safe is locked because its Mac Keychain key could not be read. Nothing was changed or reset."
        case .vaultUnreadable:
            return "Your memory safe could not be opened. Nothing was changed or reset."
        case .vaultBusy, .revisionConflict:
            return "Memory updated elsewhere — review the latest item and try again."
        case .proposalNotFound:
            return "That proposal is no longer waiting in your inbox."
        case .memoryNotFound:
            return "That memory could not be found."
        case .sensitiveRequiresSave:
            return "This sensitive memory needs an explicit Save before it is kept."
        case .ruleRefused:
            return "The memory rules did not allow that change."
        case .runNotFound:
            return "That job could not be found."
        case .logbookMissing:
            return "No jobs have run yet."
        case .logbookUnreadable:
            return "The job logbook could not be opened."
        case .malformedEnvelope, .unsupportedVersion, .unknownOperation, .unknownField, .invalidPayload, .payloadTooLarge:
            return "The engine refused that request."
        }
    }

    public static func plainWords(for rawReason: String) -> String {
        EngineHelperRefusalReason(rawValue: rawReason)?.plainWords ?? "The engine refused that request."
    }
}

// MARK: - Reply Models

public struct EngineHelperHelloV2: Equatable, Sendable, Decodable {
    public let name: String
    public let helperVersion: String
    public let contractVersion: Int
    public let operations: [String]
    /// `ready`, `missing`, or `unreadable`.
    public let logbook: String
    public let memoryVault: EngineHelperVaultStatus
    /// Non-negative integer when `memoryVault == .ready`, else `nil`.
    public let vaultRevision: Int?
}

public struct EngineHelperMemoryLabel: Equatable, Sendable, Decodable {
    public let kind: String
    public let date: String
}

public struct EngineHelperMemorySpace: Equatable, Sendable, Decodable, Identifiable {
    public let id: String
    public let name: String
    public let kind: EngineHelperSpaceKind
}

public struct EngineHelperMemoryCounts: Equatable, Sendable, Decodable {
    public let memories: Int
    public let inbox: Int
    public let trash: Int
    public let records: Int
}

public struct EngineHelperMemoryOverview: Equatable, Sendable, Decodable {
    public let vaultStatus: EngineHelperVaultStatus
    public let vaultRevision: Int?
    public let spaces: [EngineHelperMemorySpace]
    public let projects: [String: String]
    public let counts: EngineHelperMemoryCounts
}

public struct EngineHelperMemoryCard: Equatable, Sendable, Decodable, Identifiable {
    public let id: String
    public let text: String
    public let space: String
    public let subject: String
    public let shares: [String]
    public let cloud: Bool
    public let sensitive: Bool
    public let label: EngineHelperMemoryLabel
    public let quote: String
    public let recordId: Int
    public let keptAt: String
    public let pinned: Bool
    public let historyCount: Int
    public let latestUndoableOpId: String?
}

public struct EngineHelperMemoryList: Equatable, Sendable, Decodable {
    public let vaultStatus: EngineHelperVaultStatus
    public let vaultRevision: Int?
    public let memories: [EngineHelperMemoryCard]
    public let truncated: Bool
}

public struct EngineHelperMemoryHistoryEntry: Equatable, Sendable, Decodable {
    public let text: String
    public let actor: String
    public let at: String
}

public struct EngineHelperUndoableOp: Equatable, Sendable, Decodable, Identifiable {
    public let opId: String
    public let type: String
    public let at: String

    public var id: String { opId }
}

public struct EngineHelperMemoryDetailCard: Equatable, Sendable, Decodable, Identifiable {
    public let id: String
    public let text: String
    public let space: String
    public let subject: String
    public let shares: [String]
    public let cloud: Bool
    public let sensitive: Bool
    public let label: EngineHelperMemoryLabel
    public let quote: String
    public let recordId: Int
    public let keptAt: String
    public let pinned: Bool
    public let historyCount: Int
    public let latestUndoableOpId: String?
    public let history: [EngineHelperMemoryHistoryEntry]
    public let recentUndoableOps: [EngineHelperUndoableOp]
}

public struct EngineHelperMemoryDetail: Equatable, Sendable, Decodable {
    public let vaultRevision: Int
    public let memory: EngineHelperMemoryDetailCard
    public let truncated: Bool
}

public struct EngineHelperProposalCard: Equatable, Sendable, Decodable, Identifiable {
    public let id: String
    public let kind: EngineHelperProposalKind
    public let text: String
    public let targets: [String]
    public let space: String?
    public let subject: String
    public let sensitive: Bool
    public let proposedBy: String
    public let quote: String
    public let recordId: Int
    /// `"room"`, `"job"`, `"interview"`, or `"chat"`; `nil` if the source record is absent from `memory.db`.
    public let source: String?
    public let sourceId: String?
    public let line: Int?
    /// Timestamp of the underlying source record; `nil` if the source record is absent from `memory.db`.
    public let sourceAt: String?
    public let createdAt: String
}

public struct EngineHelperMemoryInbox: Equatable, Sendable, Decodable {
    public let vaultStatus: EngineHelperVaultStatus
    public let vaultRevision: Int?
    public let proposals: [EngineHelperProposalCard]
    public let truncated: Bool
}

public struct EngineHelperTrashItem: Equatable, Sendable, Decodable, Identifiable {
    public let id: String
    public let text: String
    public let forgottenAt: String
    public let daysRemaining: Int
    public let forgetOpId: String?
}

public struct EngineHelperMemoryTrash: Equatable, Sendable, Decodable {
    public let vaultStatus: EngineHelperVaultStatus
    public let vaultRevision: Int?
    public let items: [EngineHelperTrashItem]
    public let truncated: Bool
}

public struct EngineHelperMemorySearchHit: Equatable, Sendable, Decodable, Identifiable {
    public let kind: EngineHelperSearchHitKind
    public let id: String
    public let text: String
    public let quote: String
    public let source: String
    public let sourceId: String
    public let line: Int?
    public let at: String
    public let author: String?
    public let authorKind: String
    public let space: String?
    public let confirmed: Bool
    public let cloud: Bool
}

public struct EngineHelperMemorySearch: Equatable, Sendable, Decodable {
    public let vaultStatus: EngineHelperVaultStatus
    public let vaultRevision: Int?
    public let abstained: Bool
    public let hits: [EngineHelperMemorySearchHit]
    public let truncated: Bool
}

public struct EngineHelperMemoryDecideReply: Equatable, Sendable, Decodable {
    public let vaultRevision: Int
    /// Ordered newest-first (reverse application order); empty when dropped.
    public let undoableOpIds: [String]
    /// `nil` when dropped or when a `retire` proposal is kept.
    public let memory: EngineHelperMemoryCard?
}

public struct EngineHelperMemoryMutationReply: Equatable, Sendable, Decodable {
    public let vaultRevision: Int
    /// Ordered newest-first; empty for non-undoable operations such as `memory.restore`.
    public let undoableOpIds: [String]
    public let memory: EngineHelperMemoryCard
}

public struct EngineHelperMemoryForgetReply: Equatable, Sendable, Decodable {
    public let vaultRevision: Int
    public let undoableOpIds: [String]
}

public struct EngineHelperMemoryUndoReply: Equatable, Sendable, Decodable {
    public let vaultRevision: Int
    public let undoneOpId: String
}

public struct EngineHelperMemoryPinReply: Equatable, Sendable, Decodable {
    public let vaultRevision: Int
    public let memory: EngineHelperMemoryCard
}

public struct EngineHelperMemorySpaceAddReply: Equatable, Sendable, Decodable {
    public let vaultRevision: Int
    public let space: EngineHelperMemorySpace
}

public struct EngineHelperMemoryProjectAssignReply: Equatable, Sendable, Decodable {
    public let vaultRevision: Int
    public let projects: [String: String]
}

public struct EngineHelperByeReply: Equatable, Sendable, Decodable {}

// MARK: - Strict Contract v2 Codec

public enum EngineHelperCodecV2 {
    /// Builds one newline-terminated Contract v2 JSON request line.
    /// Returns `nil` if `id` is invalid, `payload` attempts to pass `actor`,
    /// or the serialized line exceeds `EngineHelperContractV2.maxRequestBytes`.
    public static func requestLine(id: String, operation: String, payload: [String: Any]) -> Data? {
        guard !id.isEmpty, id.utf16.count <= 128 else { return nil }
        guard !payload.keys.contains("actor") else { return nil }
        let object: [String: Any] = [
            "v": EngineHelperContractV2.version,
            "requestId": id,
            "operation": operation,
            "payload": payload,
        ]
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              data.count <= EngineHelperContractV2.maxRequestBytes else { return nil }
        data.append(0x0A)
        return data
    }

    /// Reads the envelope `v` on a reply line whose `requestId` and `operation` match,
    /// even when `v != 2` (for example, a Contract v1 helper replying `{"v":1,...,"outcome":"refused","reason":"unsupported-version"}`).
    public static func envelopeVersion(_ line: Data, id: String, operation: String) -> Int? {
        guard line.count <= EngineHelperContractV2.maxReplyBytes,
              let head = try? JSONDecoder().decode(EngineHelperReplyHead.self, from: line),
              head.requestId == id,
              head.operation == operation,
              head.outcome == "ok" || head.outcome == "refused" else { return nil }
        return head.v
    }

    /// Reads and validates a Contract v2 reply envelope against the request it answers.
    static func head(_ line: Data, id: String, operation: String) -> Result<EngineHelperReplyHead, EngineHelperError> {
        guard line.count <= EngineHelperContractV2.maxReplyBytes else { return .failure(.badReply) }
        guard let head = try? JSONDecoder().decode(EngineHelperReplyHead.self, from: line),
              head.v == EngineHelperContractV2.version,
              head.requestId == id,
              head.operation == operation else { return .failure(.badReply) }
        switch head.outcome {
        case "ok":
            guard head.reason == nil else { return .failure(.badReply) }
            return .success(head)
        case "refused":
            guard let reason = head.reason, !reason.isEmpty else { return .failure(.badReply) }
            return .failure(.refused(reason))
        default:
            return .failure(.badReply)
        }
    }

    /// Reads a Contract v2 reply envelope and decodes its typed body.
    public static func decode<T: Decodable>(_ type: T.Type, _ line: Data, id: String, operation: String) -> Result<T, EngineHelperError> {
        switch head(line, id: id, operation: operation) {
        case .failure(let error):
            return .failure(error)
        case .success:
            guard let value = try? JSONDecoder().decode(type, from: line),
                  Self.isValidDecoded(value) else { return .failure(.badReply) }
            return .success(value)
        }
    }

    /// Checks structural invariants the JSON schema alone cannot enforce.
    private static func isValidDecoded<T>(_ value: T) -> Bool {
        switch value {
        case let hello as EngineHelperHelloV2:
            if hello.memoryVault == .ready {
                return (hello.vaultRevision ?? -1) >= 0
            }
            return hello.vaultRevision == nil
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

// MARK: - Transport & Typed Contract v2 Client

/// Line-oriented request/reply transport (one JSON line in, one JSON line out).
public protocol EngineHelperV2Transport: Sendable {
    func exchange(_ requestLine: Data) async throws -> Data
}

/// Result of a Contract v2 `hello` handshake, preserving a contract version mismatch
/// so the window can show the exact versions seen and expected.
public enum EngineHelperV2Handshake: Equatable, Sendable {
    case ready(EngineHelperHelloV2)
    case versionMismatch(seen: Int)
}

/// Typed Contract v2 client covering all 21 operations over any line transport.
/// Enforces one in-flight request at a time via an explicit FIFO turn gate
/// (preventing Swift actor reentrancy across `await transport.exchange`), strict
/// v2 envelopes, and explicit version / capability verification on `handshake()` / `hello()`.
public actor EngineHelperMemoryClient {
    private let transport: any EngineHelperV2Transport
    private let idGenerator: @Sendable () -> String
    private var isExchanging = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(transport: any EngineHelperV2Transport,
                idGenerator: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.transport = transport
        self.idGenerator = idGenerator
    }

    /// Performs `hello` and reports a `contractVersion` mismatch explicitly so callers
    /// can show which versions were seen (docs/plans/engine-join-memory.md, "When It Goes Wrong").
    /// Checks envelope `v` first so an older Contract v1 helper replying `unsupported-version`
    /// surfaces `.versionMismatch(seen: 1)` instead of `.badReply`.
    public func handshake() async throws -> EngineHelperV2Handshake {
        await acquireTurn()
        defer { releaseTurn() }

        let id = idGenerator()
        guard let line = EngineHelperCodecV2.requestLine(id: id, operation: "hello", payload: [:]) else {
            throw EngineHelperError.badReply
        }
        let replyLine = try await transport.exchange(line)
        if let seenVersion = EngineHelperCodecV2.envelopeVersion(replyLine, id: id, operation: "hello"),
           seenVersion != EngineHelperContractV2.version {
            return .versionMismatch(seen: seenVersion)
        }
        let reply: EngineHelperHelloV2
        switch EngineHelperCodecV2.decode(EngineHelperHelloV2.self, replyLine, id: id, operation: "hello") {
        case .success(let value): reply = value
        case .failure(let error): throw error
        }
        guard reply.contractVersion == EngineHelperContractV2.version else {
            return .versionMismatch(seen: reply.contractVersion)
        }
        guard Set(EngineHelperContractV2.operations).isSubset(of: Set(reply.operations)) else {
            throw EngineHelperError.badReply
        }
        return .ready(reply)
    }

    public func hello() async throws -> EngineHelperHelloV2 {
        switch try await handshake() {
        case .ready(let reply):
            return reply
        case .versionMismatch:
            throw EngineHelperError.badReply
        }
    }

    public func listRuns(limit: Int = 50) async throws -> EngineHelperRunList {
        try await ask(EngineHelperRunList.self, "runs.list", ["limit": max(1, min(200, limit))])
    }

    public func run(id runId: String) async throws -> EngineHelperRunDetail {
        try await ask(EngineHelperRunDetail.self, "runs.get", ["runId": runId])
    }

    public func overview() async throws -> EngineHelperMemoryOverview {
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

    public func inbox(limit: Int? = nil) async throws -> EngineHelperMemoryInbox {
        var payload: [String: Any] = [:]
        if let limit { payload["limit"] = max(1, min(200, limit)) }
        return try await ask(EngineHelperMemoryInbox.self, "memory.inbox", payload)
    }

    public func trash(limit: Int? = nil) async throws -> EngineHelperMemoryTrash {
        var payload: [String: Any] = [:]
        if let limit { payload["limit"] = max(1, min(200, limit)) }
        return try await ask(EngineHelperMemoryTrash.self, "memory.trash", payload)
    }

    public func search(query: String, space: String? = nil, limit: Int? = nil) async throws -> EngineHelperMemorySearch {
        var payload: [String: Any] = ["query": query]
        if let space { payload["space"] = space }
        if let limit { payload["limit"] = max(1, min(50, limit)) }
        return try await ask(EngineHelperMemorySearch.self, "memory.search", payload)
    }

    public func decide(expectedRevision: Int,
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

    public func correct(expectedRevision: Int, memoryId: String, text: String) async throws -> EngineHelperMemoryMutationReply {
        try await ask(EngineHelperMemoryMutationReply.self, "memory.correct", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
            "text": text,
        ])
    }

    public func forget(expectedRevision: Int, memoryId: String) async throws -> EngineHelperMemoryForgetReply {
        try await ask(EngineHelperMemoryForgetReply.self, "memory.forget", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
        ])
    }

    public func restore(expectedRevision: Int, memoryId: String) async throws -> EngineHelperMemoryMutationReply {
        try await ask(EngineHelperMemoryMutationReply.self, "memory.restore", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
        ])
    }

    public func undo(expectedRevision: Int, opId: String) async throws -> EngineHelperMemoryUndoReply {
        try await ask(EngineHelperMemoryUndoReply.self, "memory.undo", [
            "expectedRevision": expectedRevision,
            "opId": opId,
        ])
    }

    public func allowCloud(expectedRevision: Int, memoryId: String) async throws -> EngineHelperMemoryMutationReply {
        try await ask(EngineHelperMemoryMutationReply.self, "memory.allowCloud", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
        ])
    }

    public func share(expectedRevision: Int, memoryId: String, spaceId: String) async throws -> EngineHelperMemoryMutationReply {
        try await ask(EngineHelperMemoryMutationReply.self, "memory.share", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
            "spaceId": spaceId,
        ])
    }

    public func move(expectedRevision: Int, memoryId: String, spaceId: String, subject: String? = nil) async throws -> EngineHelperMemoryMutationReply {
        var payload: [String: Any] = [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
            "spaceId": spaceId,
        ]
        if let subject { payload["subject"] = subject }
        return try await ask(EngineHelperMemoryMutationReply.self, "memory.move", payload)
    }

    public func pin(expectedRevision: Int, memoryId: String, pinned: Bool) async throws -> EngineHelperMemoryPinReply {
        try await ask(EngineHelperMemoryPinReply.self, "memory.pin", [
            "expectedRevision": expectedRevision,
            "memoryId": memoryId,
            "pinned": pinned,
        ])
    }

    public func addSpace(expectedRevision: Int, id: String, name: String, kind: EngineHelperAddableSpaceKind) async throws -> EngineHelperMemorySpaceAddReply {
        try await ask(EngineHelperMemorySpaceAddReply.self, "memory.spaceAdd", [
            "expectedRevision": expectedRevision,
            "id": id,
            "name": name,
            "kind": kind.rawValue,
        ])
    }

    public func assignProject(expectedRevision: Int, project: String, spaceId: String?) async throws -> EngineHelperMemoryProjectAssignReply {
        let spaceValue: Any = spaceId ?? NSNull()
        return try await ask(EngineHelperMemoryProjectAssignReply.self, "memory.projectAssign", [
            "expectedRevision": expectedRevision,
            "project": project,
            "spaceId": spaceValue,
        ])
    }

    public func bye() async throws -> EngineHelperByeReply {
        try await ask(EngineHelperByeReply.self, "bye", [:])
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
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            isExchanging = false
        }
    }

    private func ask<T: Decodable>(_ type: T.Type, _ operation: String, _ payload: [String: Any]) async throws -> T {
        await acquireTurn()
        defer { releaseTurn() }

        let id = idGenerator()
        guard let line = EngineHelperCodecV2.requestLine(id: id, operation: operation, payload: payload) else {
            throw EngineHelperError.badReply
        }
        let reply = try await transport.exchange(line)
        switch EngineHelperCodecV2.decode(type, reply, id: id, operation: operation) {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        }
    }
}
