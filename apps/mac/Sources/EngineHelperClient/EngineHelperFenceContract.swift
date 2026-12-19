import Foundation

// Cumulative engine-helper wire contract v3 (docs/engine-helper-contract-v3.md).
// Pure Swift models, strict codec, tiered 5s/60s operation timeouts, and typed
// async actor client covering all 37 cumulative operations (4 core/runs +
// 17 memory.* + 7 decisions.* + 9 fence.*). Leaves Contract v1 and Contract v2
// files completely untouched.

public enum EngineHelperContractV3 {
    public static let version = 3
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
    ]

    /// All five filesystem-scanning snapshot operations that use the bounded 60-second deadline.
    public static let filesystemSnapshotOperations: Set<String> = [
        "fence.snapshots.create",
        "fence.snapshots.finish",
        "fence.snapshots.inspect",
        "fence.snapshots.undo",
        "fence.snapshots.prune",
    ]

    /// Default fast-operation deadline (5 seconds).
    public static let defaultTimeout: Duration = .seconds(5)
    /// Filesystem-scanning snapshot deadline (60 seconds).
    public static let filesystemTimeout: Duration = .seconds(60)

    /// Longest request line accepted by the helper, in UTF-8 bytes (newline excluded).
    public static let maxRequestBytes = 64 * 1024
    /// Longest reply line read, in UTF-8 bytes: the helper's 1 MiB limit plus 64 KiB.
    public static let maxReplyBytes = 1_048_576 + 65_536
    /// Pinned SHA-256 of `docs/engine-helper-v3.json` (64 invented shared test cases).
    public static let pinnedVectorsSHA256 = "cb8941117ec2c5184f4c929fb5e003cc27567779d8be2a8e74610edac731e636"
    /// Allowed HTTP upload methods in Slice 4 (`CONNECT` tunnels are refused outright).
    public static let allowedUploadMethods: Set<String> = Set(EngineHelperUploadMethod.allCases.map(\.rawValue))

    /// Returns the bounded deadline for `operation`: `filesystem` (60s default) for
    /// all five filesystem-scanning snapshot ops, and `fast` (5s default) for all others.
    public static func timeout(for operation: String,
                               fast: Duration = defaultTimeout,
                               filesystem: Duration = filesystemTimeout) -> Duration {
        filesystemSnapshotOperations.contains(operation) ? filesystem : fast
    }
}

public enum EngineHelperStoreStatus: String, Equatable, Sendable, Decodable {
    case ready
    case missing
    case unreadable
}

public enum EngineHelperFenceDecisionKind: String, Equatable, Sendable, Decodable, CaseIterable {
    case extraFolder = "extra-folder"
    case unfencedOverride = "unfenced-override"
    case delegation = "delegation"
    case upload = "upload"
    case install = "install"
    case keyBrokerFirstUse = "key-broker-first-use"
    case factoryStart = "factory-start"
    case factoryExport = "factory-export"
}

public enum EngineHelperDecisionAction: String, Equatable, Sendable {
    case approve
    case deny
    case `defer`
}

public enum EngineHelperDecisionDeferMode: String, Equatable, Sendable {
    case keepPending = "keep-pending"
    case withdraw = "withdraw"
}

public enum EngineHelperDecisionCompletionOutcome: String, Equatable, Sendable, Decodable {
    case done
    case failed
    case unknown
}

public enum EngineHelperSnapshotCompletionStatus: String, Equatable, Sendable {
    case completed
    case interrupted
}

public enum EngineHelperFenceNetworkMode: String, Equatable, Sendable, Decodable {
    case none
    case proxy
    case on
}

/// Known Contract v3 refusal reasons (cumulative over v1 and v2) with plain-English wording
/// (docs/plans/engine-join-fence.md, "When It Goes Wrong").
public enum EngineHelperRefusalReasonV3: String, Equatable, Sendable, CaseIterable {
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
    case decisionsUnreadable = "decisions-unreadable"
    case decisionsBusy = "decisions-busy"
    case decisionNotFound = "decision-not-found"
    case decisionConflict = "decision-conflict"
    case snapshotsUnreadable = "snapshots-unreadable"
    case snapshotNotFound = "snapshot-not-found"
    case workspaceBusy = "workspace-busy"
    case undoConflict = "undo-conflict"

    public var plainWords: String {
        switch self {
        case .ruleRefused:
            return "The engine rules did not allow that request."
        case .decisionsUnreadable:
            return "Your approval ledger could not be opened safely. Nothing was changed or reset."
        case .decisionsBusy:
            return "Another approval action is running right now. Try again in a moment."
        case .decisionNotFound:
            return "That approval request could not be found."
        case .decisionConflict:
            return "That approval request was already decided, claimed, expired, or withdrawn."
        case .snapshotsUnreadable:
            return "Your Undo snapshots folder could not be opened safely. Nothing was changed or reset."
        case .snapshotNotFound:
            return "No Undo snapshot was found for that job."
        case .workspaceBusy:
            return "Another job or Undo is already active in this folder. Wait for it to finish or use a separate folder."
        case .undoConflict:
            return "Files in this project changed since the job ended. Review the changes and confirm before undoing."
        default:
            return EngineHelperRefusalReason.plainWords(for: rawValue)
        }
    }

    public static func plainWords(for rawReason: String) -> String {
        EngineHelperRefusalReasonV3(rawValue: rawReason)?.plainWords ?? "The engine refused that request."
    }
}

// MARK: - Reply Models

public struct EngineHelperHelloV3: Equatable, Sendable, Decodable {
    public let name: String
    public let helperVersion: String
    public let contractVersion: Int
    public let operations: [String]
    public let logbook: String
    public let memoryVault: EngineHelperVaultStatus
    public let vaultRevision: Int?
    public let decisions: EngineHelperStoreStatus
    public let snapshots: EngineHelperStoreStatus
}

public struct EngineHelperDecisionCard: Equatable, Sendable, Decodable, Identifiable {
    public let decisionId: String
    public let actionId: String
    public let kind: String
    public let fenceKind: EngineHelperFenceDecisionKind?
    public let actionTarget: String?
    public let digest: String?
    public let description: String
    public let askedAt: String?
    public let expiresAt: String?
    public let state: String
    public let answer: String?
    public let answeredAt: String?
    public let source: String?
    public let withdrawnAt: String?
    public let claimId: String?
    public let completionOutcome: EngineHelperDecisionCompletionOutcome?

    public var id: String { decisionId }
}

public struct EngineHelperDecisionsInbox: Equatable, Sendable, Decodable {
    public let status: EngineHelperStoreStatus
    public let emptyMessage: String?
    public let pending: [EngineHelperDecisionCard]
    public let truncated: Bool
    /// Keyset cursor emitted when `truncated == true` so callers can page past 200 cards cleanly.
    public let nextCursor: String?
}

public struct EngineHelperDecisionHistoryEntry: Equatable, Sendable, Decodable, Identifiable {
    public let seq: Int
    public let type: String
    public let decisionId: String?
    public let actionId: String?
    public let kind: String?
    public let description: String?
    public let answer: String?
    public let source: String?
    public let outcome: String?
    public let at: String?

    public var id: Int { seq }
}

public struct EngineHelperDecisionsHistory: Equatable, Sendable, Decodable {
    public let status: EngineHelperStoreStatus
    public let entries: [EngineHelperDecisionHistoryEntry]
    public let truncated: Bool
}

public struct EngineHelperDecisionStatusReply: Equatable, Sendable, Decodable {
    public let decision: EngineHelperDecisionCard
}

public struct EngineHelperDecisionAskReply: Equatable, Sendable, Decodable {
    public let decisionId: String
    public let actionId: String
    public let fenceKind: EngineHelperFenceDecisionKind
    public let kind: String
    public let actionTarget: String
    public let description: String
    public let digest: String
    public let status: String
}

public struct EngineHelperDecisionDecideReply: Equatable, Sendable, Decodable {
    public let decisionId: String
    public let decision: String
    public let action: String?
    public let answer: String?
    public let source: String?
    public let state: String
}

public struct EngineHelperDecisionClaimReply: Equatable, Sendable, Decodable {
    public let decisionId: String
    public let actionId: String
    public let claimId: String
    public let status: String
}

public struct EngineHelperDecisionFinishReply: Equatable, Sendable, Decodable {
    public let decisionId: String
    public let claimId: String
    public let completionOutcome: EngineHelperDecisionCompletionOutcome
    public let status: String
}

/// Full structured canonical fence inputs returned by `fence.profile.plan`
/// (never an opaque SBPL string; Swift compiles & verifies SBPL directly from these fields).
public struct EngineHelperFenceProfile: Equatable, Sendable, Decodable {
    public let fenceVersion: Int
    public let jobId: String
    public let home: String
    public let workDir: String
    public let readOnly: [String]
    public let fenceCode: String
    public let tool: String
    public let toolHome: String?
    public let toolDirs: [String]
    public let runtimeDirs: [String]
    public let protectedNames: [String]
    public let protectedDirs: [String]
    public let protectedNamesCount: Int
    public let protectedDirsCount: Int
    public let network: EngineHelperFenceNetworkMode
    public let proxyPorts: [Int]
    public let denySubprocessExec: Bool
    public let allowedExecBinary: String?
}

public struct EngineHelperFenceProfileReply: Equatable, Sendable, Decodable {
    public let profile: EngineHelperFenceProfile
}

public struct EngineHelperSnapshotGitMarker: Equatable, Sendable, Decodable {
    public let isGitRepo: Bool
    public let repoRoot: String?
    public let headCommit: String?
    public let branch: String?
    public let dirty: Bool
    public let markerRef: String?
}

public struct EngineHelperSnapshotSummary: Equatable, Sendable, Decodable, Identifiable {
    public let jobId: String
    public let workDir: String
    public let createdAt: String?
    public let expiresAt: String?
    public let status: String
    public let cloneMethod: String
    public let backupExcluded: Bool
    public let fileCount: Int
    public let gitMarker: EngineHelperSnapshotGitMarker?
    public let completedAt: String?
    public let undoneAt: String?

    public var id: String { jobId }
}

public struct EngineHelperSnapshotCreateReply: Equatable, Sendable, Decodable {
    public let snapshot: EngineHelperSnapshotSummary
}

public struct EngineHelperSnapshotFinishReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let status: String
    public let completedAt: String?
    public let changedDuringJob: Int?
}

public struct EngineHelperSnapshotListReply: Equatable, Sendable, Decodable {
    public let status: EngineHelperStoreStatus
    public let emptyMessage: String?
    public let snapshots: [EngineHelperSnapshotSummary]
    public let truncated: Bool
    /// Keyset cursor emitted when `truncated == true` so callers can page past 200 snapshots cleanly.
    public let nextCursor: String?
}

public struct EngineHelperSnapshotFileChange: Equatable, Sendable, Decodable {
    public let path: String
    public let change: String
}

public struct EngineHelperSnapshotInspectReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let status: String
    public let isActive: Bool
    public let jobInterrupted: Bool
    public let undoInterrupted: Bool
    public let hasConflicts: Bool
    public let conflictStateHash: String
    public let conflicts: [EngineHelperSnapshotFileChange]
    public let changesToRevert: [EngineHelperSnapshotFileChange]
    public let changesToRevertCount: Int
    public let warning: String?
    public let truncated: Bool
    /// State-bound path cursor emitted when `truncated == true` for paging past 100 files.
    public let nextAfterPath: String?
}

public struct EngineHelperSnapshotUndoReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let restoredCount: Int
    public let removedCount: Int
    public let verifiedByteForByte: Bool
    public let recoveredFromInterruptedUndo: Bool
    public let undoneAt: String?
}

/// Structured conflict details carried on an `undo-conflict` refusal reply from
/// `fence.snapshots.undo` or a stale `fence.snapshots.inspect`.
public struct EngineHelperUndoConflictDetails: Equatable, Sendable, Decodable {
    public let jobId: String
    public let conflictStateHash: String
    public let conflictStateChanged: Bool
    public let jobInterrupted: Bool
    public let undoInterrupted: Bool
    public let conflicts: [EngineHelperSnapshotFileChange]
    public let warning: String?
    public let truncated: Bool
}

public struct EngineHelperSnapshotPruneReply: Equatable, Sendable, Decodable {
    public let removed: [String]
    public let removedCount: Int
    public let kept: Int
    public let truncated: Bool
}

public struct EngineHelperJobKeySwitch: Equatable, Sendable, Decodable, Identifiable {
    public let keyName: String
    public let enabled: Bool

    public var id: String { keyName }
}

public struct EngineHelperJobKeysListReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let keys: [EngineHelperJobKeySwitch]
}

public struct EngineHelperJobKeyToggleReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let keyName: String
    public let enabled: Bool
}

// MARK: - Errors & Handshake

/// Typed error surface for Contract v3 calls, preserving structured `undo-conflict`
/// refusal details alongside standard `EngineHelperError` transport/protocol errors.
public enum EngineHelperV3Error: Error, Equatable, Sendable {
    case helper(EngineHelperError)
    case undoConflict(EngineHelperUndoConflictDetails)

    public var plainWords: String {
        switch self {
        case .undoConflict(let details):
            if let warning = details.warning, !warning.isEmpty {
                return warning
            }
            return EngineHelperRefusalReasonV3.undoConflict.plainWords
        case .helper(.refused(let raw)):
            return EngineHelperRefusalReasonV3.plainWords(for: raw)
        case .helper(let err):
            return err.plainWords
        }
    }
}

public enum EngineHelperV3Handshake: Equatable, Sendable {
    case ready(EngineHelperHelloV3)
    case versionMismatch(seen: Int)
}

// MARK: - Strict Contract v3 Codec

enum EngineHelperCodecV3 {
    static func isValidHex64(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
        }
    }

    static func requestLine(id: String, operation: String, payload: [String: Any]) -> Data? {
        guard !id.isEmpty, id.utf16.count <= 128, !operation.isEmpty else { return nil }
        guard !payload.keys.contains("actor"), !payload.keys.contains("source") else { return nil }
        let object: [String: Any] = [
            "v": EngineHelperContractV3.version,
            "requestId": id,
            "operation": operation,
            "payload": payload,
        ]
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              data.count <= EngineHelperContractV3.maxRequestBytes else {
            return nil
        }
        data.append(0x0A)
        return data
    }

    static func envelopeVersion(_ line: Data, id: String, operation: String) -> Int? {
        guard line.count <= EngineHelperContractV3.maxReplyBytes,
              let head = try? JSONDecoder().decode(EngineHelperReplyHead.self, from: line),
              head.requestId == id,
              head.operation == operation,
              head.outcome == "ok" || head.outcome == "refused" else {
            return nil
        }
        return head.v
    }

    static func head(_ line: Data, id: String, operation: String) -> Result<EngineHelperReplyHead, EngineHelperV3Error> {
        guard line.count <= EngineHelperContractV3.maxReplyBytes,
              let head = try? JSONDecoder().decode(EngineHelperReplyHead.self, from: line),
              head.v == EngineHelperContractV3.version,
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
            if reason == EngineHelperRefusalReasonV3.undoConflict.rawValue {
                guard let details = try? JSONDecoder().decode(EngineHelperUndoConflictDetails.self, from: line),
                      !details.jobId.isEmpty,
                      Self.isValidHex64(details.conflictStateHash) else {
                    return .failure(.helper(.badReply))
                }
                return .failure(.undoConflict(details))
            }
            return .failure(.helper(.refused(reason)))
        default:
            return .failure(.helper(.badReply))
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ line: Data, id: String, operation: String) -> Result<T, EngineHelperV3Error> {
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

    private static func isValidDecoded<T>(_ value: T) -> Bool {
        switch value {
        case let hello as EngineHelperHelloV3:
            if hello.memoryVault == .ready {
                return (hello.vaultRevision ?? -1) >= 0
            }
            return hello.vaultRevision == nil
        case let inbox as EngineHelperDecisionsInbox:
            guard inbox.status != .unreadable else { return false }
            if inbox.status == .missing {
                return inbox.pending.isEmpty && !inbox.truncated && inbox.nextCursor == nil
            }
            return true
        case let history as EngineHelperDecisionsHistory:
            guard history.status != .unreadable else { return false }
            if history.status == .missing {
                return history.entries.isEmpty && !history.truncated
            }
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
        // Cumulative v2 memory invariants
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

// MARK: - Transport & Typed Contract v3 Client

/// Line-oriented request/reply transport with explicit per-operation timeout.
public protocol EngineHelperV3Transport: Sendable {
    func exchange(_ requestLine: Data, timeout: Duration) async throws -> Data
}

/// Allowed HTTP upload methods for `decisions.ask(fenceKind: .upload)`.
/// Opaque `CONNECT` tunnels are excluded by type and refused by Contract v3.
public enum EngineHelperUploadMethod: String, Equatable, Sendable, Decodable, CaseIterable {
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
}

/// Typed structured details for `decisions.ask`.
public enum EngineHelperDecisionAskDetails: Equatable, Sendable {
    case extraFolder(folder: String, jobId: String? = nil)
    case unfencedOverride(jobId: String, tool: String, workDir: String, reason: String? = nil)
    case upload(host: String, port: Int? = nil, method: EngineHelperUploadMethod, path: String? = nil, jobId: String? = nil)
    case install(host: String, port: Int? = nil, packageName: String, jobId: String? = nil)
    case delegation(parentJobId: String, childJobId: String, tool: String, workDir: String)
    case keyBrokerFirstUse(service: String, keyName: String, jobId: String? = nil)

    public var fenceKind: EngineHelperFenceDecisionKind {
        switch self {
        case .extraFolder: return .extraFolder
        case .unfencedOverride: return .unfencedOverride
        case .upload: return .upload
        case .install: return .install
        case .delegation: return .delegation
        case .keyBrokerFirstUse: return .keyBrokerFirstUse
        }
    }

    func toPayload() -> [String: Any] {
        switch self {
        case .extraFolder(let folder, let jobId):
            var out: [String: Any] = ["folder": folder, "access": "read-only"]
            if let jobId { out["jobId"] = jobId }
            return out
        case .unfencedOverride(let jobId, let tool, let workDir, let reason):
            var out: [String: Any] = ["jobId": jobId, "tool": tool, "workDir": workDir]
            if let reason { out["reason"] = reason }
            return out
        case .upload(let host, let port, let method, let path, let jobId):
            var out: [String: Any] = ["host": host, "method": method.rawValue]
            if let port { out["port"] = port }
            if let path { out["path"] = path }
            if let jobId { out["jobId"] = jobId }
            return out
        case .install(let host, let port, let packageName, let jobId):
            var out: [String: Any] = ["host": host, "packageName": packageName]
            if let port { out["port"] = port }
            if let jobId { out["jobId"] = jobId }
            return out
        case .delegation(let parentJobId, let childJobId, let tool, let workDir):
            return ["parentJobId": parentJobId, "childJobId": childJobId, "tool": tool, "workDir": workDir]
        case .keyBrokerFirstUse(let service, let keyName, let jobId):
            var out: [String: Any] = ["service": service, "keyName": keyName]
            if let jobId { out["jobId"] = jobId }
            return out
        }
    }
}

/// Typed Contract v3 client covering all 37 cumulative operations over any line transport.
/// Enforces one in-flight request at a time via a FIFO turn gate, strict v3 envelopes,
/// and tiered per-operation timeouts (5s default for fast ops, 60s for all five
/// filesystem-scanning snapshot ops).
public actor EngineHelperFenceClient {
    private let transport: any EngineHelperV3Transport
    private let idGenerator: @Sendable () -> String
    private let fastTimeout: Duration
    private let filesystemTimeout: Duration
    private var isExchanging = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(transport: any EngineHelperV3Transport,
                fastTimeout: Duration = EngineHelperContractV3.defaultTimeout,
                filesystemTimeout: Duration = EngineHelperContractV3.filesystemTimeout,
                idGenerator: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.transport = transport
        self.fastTimeout = fastTimeout
        self.filesystemTimeout = filesystemTimeout
        self.idGenerator = idGenerator
    }

    // MARK: Core & Runs (4 ops)

    public func handshake() async throws -> EngineHelperV3Handshake {
        await acquireTurn()
        defer { releaseTurn() }
        try Task.checkCancellation()

        let id = idGenerator()
        guard let line = EngineHelperCodecV3.requestLine(id: id, operation: "hello", payload: [:]) else {
            throw EngineHelperV3Error.helper(.badReply)
        }
        let replyLine = try await exchangeMapped(line, operation: "hello")
        if let seenVersion = EngineHelperCodecV3.envelopeVersion(replyLine, id: id, operation: "hello"),
           seenVersion != EngineHelperContractV3.version {
            return .versionMismatch(seen: seenVersion)
        }
        let reply: EngineHelperHelloV3
        switch EngineHelperCodecV3.decode(EngineHelperHelloV3.self, replyLine, id: id, operation: "hello") {
        case .success(let value): reply = value
        case .failure(let error): throw error
        }
        guard reply.contractVersion == EngineHelperContractV3.version else {
            return .versionMismatch(seen: reply.contractVersion)
        }
        guard Set(EngineHelperContractV3.operations).isSubset(of: Set(reply.operations)) else {
            throw EngineHelperV3Error.helper(.badReply)
        }
        return .ready(reply)
    }

    public func hello() async throws -> EngineHelperHelloV3 {
        switch try await handshake() {
        case .ready(let reply): return reply
        case .versionMismatch: throw EngineHelperV3Error.helper(.badReply)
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

    // MARK: Decision Inbox (7 ops)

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

    // MARK: Fence & Snapshots (9 ops)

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

    // MARK: Internals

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

    private func exchangeMapped(_ line: Data, operation: String) async throws -> Data {
        let deadline = EngineHelperContractV3.timeout(for: operation, fast: fastTimeout, filesystem: filesystemTimeout)
        do {
            return try await transport.exchange(line, timeout: deadline)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as EngineHelperV3Error {
            throw error
        } catch let error as EngineHelperError {
            throw EngineHelperV3Error.helper(error)
        } catch {
            throw EngineHelperV3Error.helper(.stopped)
        }
    }

    private func ask<T: Decodable>(_ type: T.Type, _ operation: String, _ payload: [String: Any]) async throws -> T {
        await acquireTurn()
        defer { releaseTurn() }
        try Task.checkCancellation()

        let id = idGenerator()
        guard let line = EngineHelperCodecV3.requestLine(id: id, operation: operation, payload: payload) else {
            throw EngineHelperV3Error.helper(.badReply)
        }
        let reply = try await exchangeMapped(line, operation: operation)
        switch EngineHelperCodecV3.decode(type, reply, id: id, operation: operation) {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        }
    }
}
