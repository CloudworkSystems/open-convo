import Foundation

// Cumulative engine-helper wire contract v5 (docs/engine-helper-contract-v5.md).
// Pure Swift models, strict v5 codec, tiered 5s/60s operation timeouts, requirement-ID
// client helpers, and typed async actor client covering all 67 cumulative operations
// (4 core/runs + 17 memory.* + 7 decisions.* + 9 fence.* + 16 rooms.* + 14 factory.*).
// Leaves Contract v1, v2, v3, and v4 files untouched except the two additive
// `factory-start` and `factory-export` cases on `EngineHelperFenceDecisionKind`.

public enum EngineHelperContractV5 {
    public static let version = 5

    public static let factoryOperations: [String] = [
        "factory.list",
        "factory.get",
        "factory.prepare",
        "factory.start",
        "factory.next",
        "factory.phase.claim",
        "factory.phase.record",
        "factory.stop",
        "factory.reconcile",
        "factory.approval.reissue",
        "factory.export.decide",
        "factory.export.begin",
        "factory.export.finish",
        "factory.discard",
    ]

    public static let operations: [String] = EngineHelperContractV4.operations + factoryOperations

    /// Wire `factory.*` operations permitted from the gated Desk WebView bridge
    /// (True Convo Test only). `factory.workOrderOpen` is handled natively by
    /// `DeskHostWebKit` / `FactoryJobCoordinator` rather than sent over the wire.
    public static let webViewAllowedFactoryOperations: Set<String> = [
        "factory.list",
        "factory.get",
        "factory.stop",
    ]

    /// Wire `factory.*` operations strictly reserved for native AppKit or the
    /// native `FactoryJobCoordinator`.
    public static let nativeOnlyFactoryOperations: Set<String> = [
        "factory.prepare",
        "factory.start",
        "factory.next",
        "factory.phase.claim",
        "factory.phase.record",
        "factory.reconcile",
        "factory.approval.reissue",
        "factory.export.decide",
        "factory.export.begin",
        "factory.export.finish",
        "factory.discard",
    ]

    /// Default fast-operation deadline (5 seconds).
    public static let defaultTimeout: Duration = EngineHelperContractV4.defaultTimeout
    /// Filesystem-scanning snapshot deadline (60 seconds).
    public static let filesystemTimeout: Duration = EngineHelperContractV4.filesystemTimeout

    /// True for internal factory staging snapshots (`fc-*`) hidden from owner-facing Undo Jobs.
    public static func isInternalFactorySnapshotId(_ jobId: String) -> Bool {
        jobId.lowercased().hasPrefix("fc-")
    }
    /// Longest request line accepted by the helper, in UTF-8 bytes (newline excluded).
    public static let maxRequestBytes = EngineHelperContractV4.maxRequestBytes
    /// Longest reply line read, in UTF-8 bytes: the helper's 1 MiB limit plus 64 KiB.
    public static let maxReplyBytes = EngineHelperContractV4.maxReplyBytes
    /// Default and maximum list pagination limits.
    public static let defaultListLimit = 20
    public static let maxListLimit = 50
    /// Default and maximum diff / export-files pagination limits.
    public static let maxDiffLimit = 200
    /// Maximum length for pagination cursors.
    public static let maxCursorLength = 512
    /// Maximum requestId length accepted by `protocol-v5.ts`.
    public static let maxRequestIdLength = 128
    /// Maximum worker PIDs accepted in one `factory.phase.claim` registration call.
    public static let maxWorkerPids = 100
    /// Pinned SHA-256 of `docs/engine-helper-v5.json` (120 invented shared test cases).
    public static let pinnedVectorsSHA256 = "3986f692ae6e6cae93a87a8d98d003fa9574fb3a9918f44f24ba3ef5d291d6d4"

    /// Exact saved-requirement ID format enforced by `factory.phase.record` checker findings and disputes.
    public static let reqIdRegex = try! NSRegularExpression(pattern: #"\Areq-[1-9][0-9]{0,4}\z"#)
    /// Exact job ID format (`job-` + 24 lowercase hex digits).
    public static let jobIdRegex = try! NSRegularExpression(pattern: #"\Ajob-[0-9a-f]{24}\z"#)
    /// Exact SHA-256 hex digest format.
    public static let digestRegex = try! NSRegularExpression(pattern: #"\A[0-9a-f]{64}\z"#)

    /// All 14 factory operations can scan projects, open saved encrypted jobs, copy/hash
    /// staging or export trees, or remove temporary folders, so all 14 use the bounded
    /// 60-second filesystem deadline.
    public static let filesystemFactoryOperations: Set<String> = Set(factoryOperations)

    /// Returns the bounded deadline for `operation`: 60s for the five filesystem-scanning
    /// snapshot ops and all 14 `factory.*` ops, and 5s for all other standard and `rooms.*`
    /// operations.
    public static func timeout(for operation: String,
                               fast: Duration = defaultTimeout,
                               filesystem: Duration = filesystemTimeout) -> Duration {
        if filesystemFactoryOperations.contains(operation) {
            return filesystem
        }
        return EngineHelperContractV4.timeout(for: operation, fast: fast, filesystem: filesystem)
    }
}

// MARK: - Enums

public enum EngineHelperFactoryStoreStatus: String, Equatable, Sendable, Decodable, CaseIterable {
    case ready
    case missing
    case locked
    case unreadable
    case busy
}

public enum EngineHelperFactoryJobStatus: String, Equatable, Sendable, Decodable, CaseIterable {
    case draft
    case running
    case stopping
    case waitingApproval = "waiting-approval"
    case exporting
    case exported
    case declined
    case failed
    case stopped
    case unknown
    case disputed
    case discarded

    public var isActive: Bool {
        switch self {
        case .running, .stopping, .exporting: return true
        default: return false
        }
    }

    public var canStartOver: Bool {
        switch self {
        case .failed, .stopped, .unknown, .disputed, .declined: return true
        default: return false
        }
    }
}

public enum EngineHelperFactoryRunsStatus: String, Equatable, Sendable, Decodable, CaseIterable {
    case running
    case waitingApproval = "waiting-approval"
    case exporting
    case exported
    case declined
    case failed
    case stopped
    case unknown
    case discarded
    case disputed
}

public enum EngineHelperFactoryFailureCode: String, Equatable, Sendable, Decodable, CaseIterable {
    case testsModified = "tests-modified"
    case zeroTestsRan = "zero-tests-ran"
    case checksFailed = "checks-failed"
    case budgetExceeded = "budget-exceeded"
    case stoppedByOwner = "stopped-by-owner"
    case interrupted
    case exportFailed = "export-failed"
    case disputed
    case noValidChanges = "no-valid-changes"
    case reportUnverified = "report-unverified"
    case unsafeFile = "unsafe-file"
    case candidateChanged = "candidate-changed"
    case projectChanged = "project-changed"
    case proofNotDone = "proof-not-done"
    case stagingFailed = "staging-failed"
    case providerUnavailable = "provider-unavailable"
    case stepFailed = "step-failed"
}

public enum EngineHelperFactoryRecipe: String, Equatable, Sendable, Codable, CaseIterable {
    case buildReview = "build-review"
    case buildTest = "build-test"
}

public enum EngineHelperFactoryRunnerId: String, Equatable, Sendable, Codable, CaseIterable {
    case swiftTest = "swift-test"
    case nodeTest = "node-test"
    case pytest
}

public enum EngineHelperFactorySurface: String, Equatable, Sendable, Codable {
    case native
    case webview
}

public enum EngineHelperFactoryPhaseRecordStatus: String, Equatable, Sendable, Codable {
    case pass
    case fail
    case unknown
}

public enum EngineHelperFactoryExportAction: String, Equatable, Sendable, Codable {
    case approve
    case decline
}

public enum EngineHelperFactoryExportOutcome: String, Equatable, Sendable, Codable {
    case done
    case failed
    case unknown
}

public enum EngineHelperWorkOrderProposalStatus: String, Equatable, Sendable, Decodable, CaseIterable {
    case drafting
    case interrupted
    case superseded
    case leadChanged = "lead-changed"
    case ready
    case needsTask = "needs-task"
}

public enum EngineHelperFactoryBlockerCode: String, Equatable, Sendable, Decodable {
    case noFolder = "no-folder"
    case projectUnreadable = "project-unreadable"
    case rolesNeeded = "roles-needed"
    case proofNotDone = "proof-not-done"
    case runnerUnsupported = "runner-unsupported"
}

/// Cumulative Contract v5 refusal reasons (48 total over v1 to v4).
public enum EngineHelperRefusalReasonV5: String, Equatable, Sendable, Decodable, CaseIterable {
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
    case factoryMissing = "factory-missing"
    case factoryLocked = "factory-locked"
    case factoryUnreadable = "factory-unreadable"
    case factoryBusy = "factory-busy"
    case jobNotFound = "job-not-found"
    case jobActive = "job-active"
    case proofNotDone = "proof-not-done"
    case runnerUnsupported = "runner-unsupported"
    case testsModified = "tests-modified"
    case zeroTestsRan = "zero-tests-ran"
    case exportDestinationExists = "export-destination-exists"
    case exportCandidateChanged = "export-candidate-changed"
    case exportUnsafeFile = "export-unsafe-file"

    public var plainWords: String {
        switch self {
        case .invalidTransition:
            return "This build is not at a point where that action can run."
        case .factoryMissing:
            return "No builds exist yet."
        case .factoryLocked:
            return "Your build safe is locked. Check your key setting and try again."
        case .factoryUnreadable:
            return "Your build safe is unreadable. Nothing was overwritten."
        case .factoryBusy:
            return "This folder or build safe is busy right now. Wait for the active work to finish and try again."
        case .jobNotFound:
            return "That build could not be found."
        case .jobActive:
            return "Another build or approved export is active right now. Wait for it to finish or settle first."
        case .proofNotDone:
            return "Pick a separate second agent (or supported test suite) to check this build."
        case .runnerUnsupported:
            return "Your tests check it is not available for this folder because no supported test runner was found."
        case .testsModified:
            return "The build changed the tests that were meant to check it, so it stopped."
        case .zeroTestsRan:
            return "No tests ran, so nothing was checked."
        case .exportDestinationExists:
            return "Cannot export release because its release folder already exists. Your project was not changed."
        case .exportCandidateChanged:
            return "Cannot export release because the reviewed build files changed after checking."
        case .exportUnsafeFile:
            return "Cannot export release because an unsafe file was found. Your project was not changed."
        case .buildDeferredSlice6:
            return "Building from a room is not turned on here. Nothing was started."
        case .revisionConflict:
            return "This build changed elsewhere and has been refreshed. Review its current state before acting."
        case .ruleRefused:
            return "That action is not allowed by the build safety rules."
        default:
            if let v4 = EngineHelperRefusalReasonV4(rawValue: rawValue) {
                return v4.plainWords
            }
            return "The engine could not complete that request."
        }
    }

    public func plainWords(forOperation operation: String?) -> String {
        guard let op = operation, !op.hasPrefix("factory.") else {
            return plainWords
        }
        if self == .buildDeferredSlice6 {
            return "Building from a room is not turned on here. Nothing was started."
        }
        if EngineHelperRefusalReasonV4(rawValue: rawValue) != nil {
            return EngineHelperRefusalReasonV4.plainWords(for: rawValue, operation: op)
        }
        return plainWords
    }

    public static func plainWords(for rawReason: String, operation: String? = nil) -> String {
        if let known = EngineHelperRefusalReasonV5(rawValue: rawReason) {
            return known.plainWords(forOperation: operation)
        }
        return EngineHelperError.refused(rawReason).plainWords
    }
}

// MARK: - Requirement ID Validation & Submission Helper (Contract v5 F10)

/// Validates saved `reqId` values and prepares Work Order proof-line submissions.
/// Because `work-order.ts` preserves explicitly supplied `reqId` values even when text
/// changes and increments `++last` without a `99,999` cap, Swift omits `reqId` for new
/// or edited statements (echoing a prior ID only on a verbatim text match) and validates
/// every returned `reqId` before enabling Start Build.
public enum EngineHelperFactoryRequirementValidator {
    public static func isValidReqId(_ value: String) -> Bool {
        guard !value.isEmpty, !value.contains("\n"), !value.contains("\r") else { return false }
        let range = NSRange(value.startIndex..., in: value)
        guard let match = EngineHelperContractV5.reqIdRegex.firstMatch(in: value, options: [], range: range) else {
            return false
        }
        return match.range.location == 0 && match.range.length == range.length
    }

    public static func hasValidRequirementIds(_ requirements: [EngineHelperFactoryRequirement]) -> Bool {
        !requirements.isEmpty && requirements.allSatisfy { isValidReqId($0.reqId) }
    }

    /// Returns any requirements whose `reqId` exceeds the 5-digit checker limit.
    public static func invalidRequirements(in requirements: [EngineHelperFactoryRequirement]) -> [EngineHelperFactoryRequirement] {
        requirements.filter { !isValidReqId($0.reqId) }
    }

    /// Prepares submission items for `factory.prepare`: echoes a prior `reqId` ONLY when
    /// the statement text is UTF-8 byte-for-byte unchanged from `previous`, omitting `reqId`
    /// for all new or edited lines.
    public static func submissionItems(texts: [String],
                                       previous: [EngineHelperFactoryRequirement] = []) -> [EngineHelperFactoryRequirementInput] {
        var used = Set<String>()
        return texts.map { text in
            if let match = previous.first(where: { $0.text.utf8.elementsEqual(text.utf8) && !used.contains($0.reqId) && isValidReqId($0.reqId) }) {
                used.insert(match.reqId)
                return EngineHelperFactoryRequirementInput(text: text, reqId: match.reqId)
            }
            return EngineHelperFactoryRequirementInput(text: text, reqId: nil)
        }
    }
}

// MARK: - Shared Input / Output Models

public struct EngineHelperFactorySeat: Equatable, Sendable, Codable {
    public let seatName: String
    public let providerId: String
    public let modelId: String

    public init(seatName: String, providerId: String, modelId: String) {
        self.seatName = seatName
        self.providerId = providerId
        self.modelId = modelId
    }

    func toJSON() -> [String: Any] {
        ["seatName": seatName, "providerId": providerId, "modelId": modelId]
    }
}

public enum EngineHelperFactoryDrafter: Equatable, Sendable, Codable {
    case owner
    case seat(EngineHelperFactorySeat)

    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let str = try? single.decode(String.self) {
            guard str == "owner" else {
                throw DecodingError.dataCorruptedError(in: single, debugDescription: "expected 'owner' or seat object for drafter")
            }
            self = .owner
            return
        }
        self = .seat(try single.decode(EngineHelperFactorySeat.self))
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        switch self {
        case .owner: try single.encode("owner")
        case .seat(let seat): try single.encode(seat)
        }
    }

    func toJSON() -> Any {
        switch self {
        case .owner: return "owner"
        case .seat(let seat): return seat.toJSON()
        }
    }
}

public struct EngineHelperFactoryRequirement: Equatable, Sendable, Codable {
    public let reqId: String
    public let text: String

    public init(reqId: String, text: String) {
        self.reqId = reqId
        self.text = text
    }
}

public struct EngineHelperFactoryRequirementInput: Equatable, Sendable {
    public let text: String
    public let reqId: String?

    public init(text: String, reqId: String? = nil) {
        self.text = text
        self.reqId = reqId
    }

    func toJSON() -> Any {
        if let reqId {
            return ["text": text, "reqId": reqId]
        }
        return text
    }
}

public struct EngineHelperFactoryLimits: Equatable, Sendable, Codable {
    public let maxAgentCalls: Int
    public let maxRounds: Int
    public let maxMinutes: Int

    public init(maxAgentCalls: Int, maxRounds: Int, maxMinutes: Int) {
        self.maxAgentCalls = maxAgentCalls
        self.maxRounds = maxRounds
        self.maxMinutes = maxMinutes
    }

    func toJSON() -> [String: Any] {
        ["maxAgentCalls": maxAgentCalls, "maxRounds": maxRounds, "maxMinutes": maxMinutes]
    }
}

public struct EngineHelperFactoryLimitsInput: Equatable, Sendable {
    public let maxAgentCalls: Int?
    public let maxRounds: Int?
    public let maxMinutes: Int?

    public init(maxAgentCalls: Int? = nil, maxRounds: Int? = nil, maxMinutes: Int? = nil) {
        self.maxAgentCalls = maxAgentCalls
        self.maxRounds = maxRounds
        self.maxMinutes = maxMinutes
    }

    func toJSON() -> [String: Any] {
        var obj: [String: Any] = [:]
        if let maxAgentCalls { obj["maxAgentCalls"] = maxAgentCalls }
        if let maxRounds { obj["maxRounds"] = maxRounds }
        if let maxMinutes { obj["maxMinutes"] = maxMinutes }
        return obj
    }
}

public struct EngineHelperFactoryWorkOrder: Equatable, Sendable, Decodable {
    public let roomId: String?
    public let recipe: EngineHelperFactoryRecipe
    public let outcome: String
    public let projectPath: String?
    public let allowedPaths: [String]
    public let forbiddenPaths: [String]
    public let requirements: [EngineHelperFactoryRequirement]
    public let builder: EngineHelperFactorySeat?
    public let checker: EngineHelperFactorySeat?
    public let runnerId: String?
    public let limits: EngineHelperFactoryLimits
    public let needsSeparateChecker: Bool?
    public let drafter: EngineHelperFactoryDrafter?
}

public struct EngineHelperFactoryWorkOrderInput: Equatable, Sendable {
    public let recipe: EngineHelperFactoryRecipe?
    public let outcome: String
    public let projectPath: String?
    public let allowedPaths: [String]
    public let forbiddenPaths: [String]?
    public let requirements: [EngineHelperFactoryRequirementInput]
    public let builder: EngineHelperFactorySeat?
    public let checker: EngineHelperFactorySeat?
    public let runnerId: String?
    public let limits: EngineHelperFactoryLimitsInput?
    public let needsSeparateChecker: Bool?

    public init(recipe: EngineHelperFactoryRecipe? = nil,
                outcome: String,
                projectPath: String? = nil,
                allowedPaths: [String],
                forbiddenPaths: [String]? = nil,
                requirements: [EngineHelperFactoryRequirementInput],
                builder: EngineHelperFactorySeat? = nil,
                checker: EngineHelperFactorySeat? = nil,
                runnerId: String? = nil,
                limits: EngineHelperFactoryLimitsInput? = nil,
                needsSeparateChecker: Bool? = nil) {
        self.recipe = recipe
        self.outcome = outcome
        self.projectPath = projectPath
        self.allowedPaths = allowedPaths
        self.forbiddenPaths = forbiddenPaths
        self.requirements = requirements
        self.builder = builder
        self.checker = checker
        self.runnerId = runnerId
        self.limits = limits
        self.needsSeparateChecker = needsSeparateChecker
    }

    func toJSON() -> [String: Any] {
        var obj: [String: Any] = [
            "outcome": outcome,
            "allowedPaths": allowedPaths,
            "requirements": requirements.map { $0.toJSON() },
        ]
        if let recipe { obj["recipe"] = recipe.rawValue }
        if let projectPath {
            obj["projectPath"] = projectPath
        } else {
            obj["projectPath"] = NSNull()
        }
        if let forbiddenPaths { obj["forbiddenPaths"] = forbiddenPaths }
        if let builder { obj["builder"] = builder.toJSON() } else { obj["builder"] = NSNull() }
        if let checker { obj["checker"] = checker.toJSON() } else { obj["checker"] = NSNull() }
        if let runnerId { obj["runnerId"] = runnerId } else { obj["runnerId"] = NSNull() }
        if let limits { obj["limits"] = limits.toJSON() }
        if let needsSeparateChecker { obj["needsSeparateChecker"] = needsSeparateChecker }
        return obj
    }
}

public struct EngineHelperFactoryBlocker: Equatable, Sendable, Decodable {
    public let code: EngineHelperFactoryBlockerCode
    public let message: String
}

public struct EngineHelperFactoryStepCounts: Equatable, Sendable, Decodable {
    public let total: Int
    public let passed: Int
    public let failed: Int
}

public struct EngineHelperFactoryJobPosition: Equatable, Sendable, Decodable {
    public let jobId: String
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
}

public struct EngineHelperFactoryRefusalDetails: Equatable, Sendable, Decodable {
    public let message: String?
    public let job: EngineHelperFactoryJobPosition?
    public let ledgerPending: Bool?
    public let recoveryPending: Bool?
    /// Native-only path detail (omitted by the helper on `factory.list`, `factory.get`, and `factory.stop`).
    public let path: String?
}

public struct EngineHelperFactoryApprovalCard: Equatable, Sendable, Decodable {
    public let kind: String
    public let decisionId: String
    public let jobId: String
    public let digest: String
    public let description: String
    public let askedAt: String
    public let expiresAt: String
    /// Present only inside `factory.get(surface: "native").job.approval`.
    public let state: String?
    public let isExpired: Bool?
}

public struct EngineHelperFactoryFileMeta: Equatable, Sendable, Decodable {
    public let size: Int?
    public let sha256: String?
    public let mode: Int?
}

public struct EngineHelperFactoryDiffEntry: Equatable, Sendable, Decodable {
    public let path: String
    public let previousPath: String?
    public let change: String
    public let kind: String
    public let before: EngineHelperFactoryFileMeta?
    public let after: EngineHelperFactoryFileMeta?
}

public struct EngineHelperFactoryDiff: Equatable, Sendable, Decodable {
    public let manifestDigest: String?
    public let changedFileCount: Int
    public let testFilesTouched: [String]
    public let testFilesTouchedCount: Int
    public let entries: [EngineHelperFactoryDiffEntry]
    public let nextCursor: String?
}

public struct EngineHelperFactoryExportFile: Equatable, Sendable, Decodable {
    public let path: String
    public let size: Int?
    public let sha256: String?
    public let mode: Int?
}

public struct EngineHelperFactoryParticipation: Equatable, Sendable, Decodable {
    public let role: String
    public let seatName: String
    public let providerId: String
    public let modelId: String
    public let jobId: String
}

public struct EngineHelperFactoryLeftAlone: Equatable, Sendable, Decodable {
    public let kind: String
    public let path: String
}

public struct EngineHelperFactoryGateResult: Equatable, Sendable, Decodable {
    public let gate: String
    public let passed: Bool
}

public struct EngineHelperFactoryFinding: Equatable, Sendable, Codable {
    public let reqId: String
    public let met: Bool
    public let evidence: String
    public let disputed: Bool?

    public init(reqId: String, met: Bool, evidence: String, disputed: Bool? = nil) {
        self.reqId = reqId
        self.met = met
        self.evidence = evidence
        self.disputed = disputed
    }

    func toJSON() -> [String: Any] {
        var obj: [String: Any] = ["reqId": reqId, "met": met, "evidence": evidence]
        if let disputed { obj["disputed"] = disputed }
        return obj
    }
}

public struct EngineHelperFactoryDispute: Equatable, Sendable, Codable {
    public let reqId: String
    public let reason: String

    public init(reqId: String, reason: String) {
        self.reqId = reqId
        self.reason = reason
    }

    func toJSON() -> [String: Any] {
        ["reqId": reqId, "reason": reason]
    }
}

public struct EngineHelperFactoryPhaseSummary: Equatable, Sendable, Decodable {
    public let name: String
    public let attempt: Int
    public let status: String
    public let claimedAt: String?
    public let endedAt: String?
    public let error: String?
    public let gates: [EngineHelperFactoryGateResult]?
    public let findings: [EngineHelperFactoryFinding]?
    public let disputes: [EngineHelperFactoryDispute]?
    public let testsRun: Int?
    public let testsPassed: Int?
    public let summary: String?
    public let manifestDigest: String?
}

public struct EngineHelperFactoryExportAttemptSummary: Equatable, Sendable, Decodable {
    public let exportAttemptId: String
    public let claimId: String
    public let isOpen: Bool
}

public enum EngineHelperFactoryChargeableRoute: String, Equatable, Sendable, Decodable, CaseIterable {
    case metered
    case subscription
    case none
}

public struct EngineHelperFactorySpendDescriptor: Equatable, Sendable, Decodable {
    public let providerId: String
    public let chargeableRoute: EngineHelperFactoryChargeableRoute
    public let callCeiling: Int
}

public struct EngineHelperFactoryTestPlan: Equatable, Sendable, Decodable {
    public let runnerId: EngineHelperFactoryRunnerId
    public let args: [String]
    public let env: [String: String]
    public let testFiles: [String]
}

public enum EngineHelperFactoryNetworkMode: String, Equatable, Sendable, Decodable, CaseIterable {
    case none
    case proxy
}

public struct EngineHelperFactoryFencePlan: Equatable, Sendable, Decodable {
    public let snapshotId: String
    public let worker: String
    public let tool: String
    public let writable: Bool
    public let workDir: String?
    public let readOnly: [String]
    public let needsScratchDir: Bool
    public let network: EngineHelperFactoryNetworkMode
    public let denySubprocessExec: Bool
    public let requiresProviderHostApproval: Bool
    public let requiresMeteredSpendConfirmation: Bool
}

public struct EngineHelperFactoryPhasePlan: Equatable, Sendable, Decodable {
    public let jobId: String
    public let phase: String
    public let attempt: Int
    public let planRevision: Int
    public let workOrderDigest: String
    public let deadlineAt: String
    public let role: String
    public let seat: EngineHelperFactorySeat?
    public let prompt: String?
    public let test: EngineHelperFactoryTestPlan?
    public let spend: EngineHelperFactorySpendDescriptor?
    public let fencePlan: EngineHelperFactoryFencePlan
}

public struct EngineHelperFactoryAuthorization: Equatable, Sendable, Decodable {
    public let authorizationId: String
    public let jobId: String
    public let phase: String
    public let attempt: Int
    public let providerId: String
    public let chargeableRoute: EngineHelperFactoryChargeableRoute
    public let callCeiling: Int
    public let consumedAt: String
}

public enum EngineHelperV5Handshake: Equatable, Sendable {
    case ready(EngineHelperHelloV5)
    case versionMismatch(seen: Int)
    case incompatibleHelper(reason: String)
}

// MARK: - Work Order Proposal & Contract v5 Rooms Extensions

public struct EngineHelperWorkOrderProvenanceV5: Equatable, Sendable, Codable {
    public let proposalId: String
    public let roomId: String
    public let roomRevision: Int
    public let ownerMessageSeq: Int
    public let leadSeat: String?
    public let deliveryAttempt: Int

    public init(proposalId: String,
                roomId: String,
                roomRevision: Int,
                ownerMessageSeq: Int,
                leadSeat: String?,
                deliveryAttempt: Int) {
        self.proposalId = proposalId
        self.roomId = roomId
        self.roomRevision = roomRevision
        self.ownerMessageSeq = ownerMessageSeq
        self.leadSeat = leadSeat
        self.deliveryAttempt = deliveryAttempt
    }

    func toJSON() -> [String: Any] {
        [
            "proposalId": proposalId,
            "roomId": roomId,
            "roomRevision": roomRevision,
            "ownerMessageSeq": ownerMessageSeq,
            "leadSeat": leadSeat ?? NSNull(),
            "deliveryAttempt": deliveryAttempt,
        ]
    }
}

public struct EngineHelperWorkOrderLeadV5: Equatable, Sendable, Decodable {
    public let seatName: String
    public let lane: String
    public let model: String?
}

public struct EngineHelperWorkOrderProposalV5: Equatable, Sendable, Decodable {
    public let provenance: EngineHelperWorkOrderProvenanceV5
    public let status: EngineHelperWorkOrderProposalStatus
    public let task: String?
    public let proof: [String]?
    public let drafter: String?
    public let lead: EngineHelperWorkOrderLeadV5?
    public let notice: String?
}

public struct EngineHelperWorkOrderProposalEntryV5: Equatable, Sendable, Decodable {
    public let proposalId: String
    public let roomId: String
    public let roomRevision: Int
    public let ownerMessageSeq: Int
    public let leadSeat: String?
    public let deliveryAttempt: Int
    public let status: EngineHelperWorkOrderProposalStatus
    public let drafter: String?
    public let hasTask: Bool
    public let proofCount: Int
    /// Populated only when `rooms.get` is called with `surface: "native"`.
    public let lead: EngineHelperWorkOrderLeadV5?
    public let notice: String?
    public let task: String?
    public let proof: [String]?
}

// MARK: - Reply Models

public struct EngineHelperHelloV5: Equatable, Sendable, Decodable {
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
    public let factory: EngineHelperFactoryStoreStatus
}

public struct EngineHelperFactoryTransition: Equatable, Sendable, Decodable {
    public let jobId: String
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let failure: EngineHelperFactoryFailureCode?
    public let recorded: Bool
    public let runsUpdated: Bool?
    public let reservationReleased: Bool
    public let cleanupPending: Bool
    public let coordinationPending: Bool
    public let ledgerPending: Bool?
}

public struct EngineHelperFactoryJobSummary: Equatable, Sendable, Decodable, Identifiable {
    public let jobId: String
    public let title: String
    public let roomId: String
    public let kind: EngineHelperFactoryRecipe
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let phase: String?
    public let round: Int
    public let steps: EngineHelperFactoryStepCounts
    public let changedFileCount: Int
    public let testsRun: Int?
    public let testsPassed: Int?
    public let failure: EngineHelperFactoryFailureCode?
    public let canOpenBuild: Bool
    public let createdAt: String
    public let updatedAt: String

    public var id: String { jobId }
}

public struct EngineHelperFactoryJobNative: Equatable, Sendable, Decodable, Identifiable {
    public let jobId: String
    public let title: String
    public let roomId: String
    public let kind: EngineHelperFactoryRecipe
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let phase: String?
    public let round: Int
    public let steps: EngineHelperFactoryStepCounts
    public let changedFileCount: Int
    public let testsRun: Int?
    public let testsPassed: Int?
    public let failure: EngineHelperFactoryFailureCode?
    public let canOpenBuild: Bool
    public let createdAt: String
    public let updatedAt: String
    public let workOrder: EngineHelperFactoryWorkOrder
    public let workOrderDigest: String
    public let readyToStart: Bool
    public let blockers: [EngineHelperFactoryBlocker]
    public let proposal: EngineHelperWorkOrderProvenanceV5?
    public let startedFrom: String?
    public let baseCommit: String?
    public let branch: String?
    public let stagingPath: String?
    public let agentCalls: Int
    public let phases: [EngineHelperFactoryPhaseSummary]
    public let exportAttempt: EngineHelperFactoryExportAttemptSummary?
    public let participation: [EngineHelperFactoryParticipation]
    public let leftAlone: [EngineHelperFactoryLeftAlone]
    public let approval: EngineHelperFactoryApprovalCard?
    public let diff: EngineHelperFactoryDiff

    public var id: String { jobId }

    public var hasValidRequirementIds: Bool {
        EngineHelperFactoryRequirementValidator.hasValidRequirementIds(workOrder.requirements)
    }
}

public struct EngineHelperFactoryListReply: Equatable, Sendable, Decodable {
    public let jobs: [EngineHelperFactoryJobSummary]
    public let truncated: Bool
    public let nextCursor: String?
}

public struct EngineHelperFactoryGetWebViewReply: Equatable, Sendable, Decodable {
    public let surface: EngineHelperFactorySurface
    public let job: EngineHelperFactoryJobSummary
}

public struct EngineHelperFactoryGetNativeReply: Equatable, Sendable, Decodable {
    public let surface: EngineHelperFactorySurface
    public let job: EngineHelperFactoryJobNative
}

public struct EngineHelperFactoryExportFilesReply: Equatable, Sendable, Decodable {
    public let surface: EngineHelperFactorySurface
    public let include: String
    public let jobId: String
    public let jobRevision: Int
    public let exportAttemptId: String
    public let manifestDigest: String
    public let tempPath: String
    public let destinationPath: String
    public let fileCount: Int
    public let files: [EngineHelperFactoryExportFile]
    public let filesTruncated: Bool
    public let nextFileCursor: String?
}

public struct EngineHelperFactoryDraftResult: Equatable, Sendable, Decodable {
    public let jobId: String
    public let title: String
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let workOrder: EngineHelperFactoryWorkOrder
    public let workOrderDigest: String
    public let readyToStart: Bool
    public let blockers: [EngineHelperFactoryBlocker]
    public let providersSeeingCopy: [String]
    public let recorded: Bool

    public var hasValidRequirementIds: Bool {
        EngineHelperFactoryRequirementValidator.hasValidRequirementIds(workOrder.requirements)
    }
}

public struct EngineHelperFactoryStartReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let failure: EngineHelperFactoryFailureCode?
    public let recorded: Bool
    public let runsUpdated: Bool?
    public let reservationReleased: Bool
    public let cleanupPending: Bool
    public let coordinationPending: Bool
    public let ledgerPending: Bool
    public let decisionId: String
    public let plan: EngineHelperFactoryPhasePlan
}

public enum EngineHelperFactoryNextReply: Equatable, Sendable, Decodable {
    case phase(jobId: String, jobRevision: Int, plan: EngineHelperFactoryPhasePlan)
    case inProgress(jobId: String, jobRevision: Int, phase: String, attempt: Int)
    case ended(transition: EngineHelperFactoryTransition, approval: EngineHelperFactoryApprovalCard?)

    private enum CodingKeys: String, CodingKey {
        case kind, jobId, jobRevision, plan, phase, attempt, approval
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "phase":
            self = .phase(
                jobId: try container.decode(String.self, forKey: .jobId),
                jobRevision: try container.decode(Int.self, forKey: .jobRevision),
                plan: try container.decode(EngineHelperFactoryPhasePlan.self, forKey: .plan)
            )
        case "in-progress":
            self = .inProgress(
                jobId: try container.decode(String.self, forKey: .jobId),
                jobRevision: try container.decode(Int.self, forKey: .jobRevision),
                phase: try container.decode(String.self, forKey: .phase),
                attempt: try container.decode(Int.self, forKey: .attempt)
            )
        case "ended":
            let transition = try EngineHelperFactoryTransition(from: decoder)
            let approval = try container.decodeIfPresent(EngineHelperFactoryApprovalCard.self, forKey: .approval)
            self = .ended(transition: transition, approval: approval)
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "unexpected factory.next kind: \(kind)")
        }
    }
}

public struct EngineHelperFactoryPhaseClaimReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let jobRevision: Int
    public let recorded: Bool
    public let workersRegistered: Bool
    public let authorization: EngineHelperFactoryAuthorization?
    public let plan: EngineHelperFactoryPhasePlan?
}

public struct EngineHelperFactoryPhaseRecordReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let failure: EngineHelperFactoryFailureCode?
    public let recorded: Bool
    public let runsUpdated: Bool?
    public let reservationReleased: Bool
    public let cleanupPending: Bool
    public let coordinationPending: Bool
    public let ledgerPending: Bool
    public let approval: EngineHelperFactoryApprovalCard?
}

public struct EngineHelperFactoryReconciledItem: Equatable, Sendable, Decodable {
    public let jobId: String
    public let from: EngineHelperFactoryJobStatus
    public let to: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let failure: EngineHelperFactoryFailureCode?
}

public struct EngineHelperFactoryReconcileProblem: Equatable, Sendable, Decodable {
    public let jobId: String
    public let code: String
}

public struct EngineHelperFactoryReconcileReply: Equatable, Sendable, Decodable {
    public let factory: EngineHelperFactoryStoreStatus
    public let reconciled: [EngineHelperFactoryReconciledItem]
    public let activeJobs: [String]
    public let problems: [EngineHelperFactoryReconcileProblem]
    public let ledgerPending: [String]
    public let isLedgerReadable: Bool
    public let truncated: Bool
}

public struct EngineHelperFactoryApprovalReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let failure: EngineHelperFactoryFailureCode?
    public let recorded: Bool
    public let runsUpdated: Bool?
    public let reservationReleased: Bool
    public let cleanupPending: Bool
    public let coordinationPending: Bool
    public let ledgerPending: Bool
    public let approval: EngineHelperFactoryApprovalCard?
}

public struct EngineHelperFactoryExportBeginReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let failure: EngineHelperFactoryFailureCode?
    public let recorded: Bool
    public let runsUpdated: Bool?
    public let reservationReleased: Bool
    public let cleanupPending: Bool
    public let coordinationPending: Bool
    public let ledgerPending: Bool
    public let exportAttemptId: String
    public let claimId: String
    public let manifestDigest: String
    public let tempPath: String
    public let destinationPath: String
    public let fileCount: Int
    public let files: [EngineHelperFactoryExportFile]
    public let filesTruncated: Bool
    public let nextFileCursor: String?
}

public struct EngineHelperFactoryExportFinishReply: Equatable, Sendable, Decodable {
    public let jobId: String
    public let status: EngineHelperFactoryJobStatus
    public let jobRevision: Int
    public let failure: EngineHelperFactoryFailureCode?
    public let recorded: Bool
    public let runsUpdated: Bool?
    public let reservationReleased: Bool
    public let cleanupPending: Bool
    public let coordinationPending: Bool
    public let ledgerPending: Bool
    public let ledgerOutcome: EngineHelperFactoryExportOutcome
    public let approval: EngineHelperFactoryApprovalCard?
}

public struct EngineHelperRoomsSayReplyV5: Equatable, Sendable, Decodable {
    public let roomRevision: Int
    public let message: EngineHelperRoomMessage
    public let unavailable: [String]
    public let unrouted: Bool
    public let nextDeliveryPlan: EngineHelperRoomDeliveryPlan?
    public let halted: [String]?
    public let proposal: EngineHelperWorkOrderProposalV5?

    public var asV4Reply: EngineHelperRoomSayReply {
        EngineHelperRoomSayReply(
            roomRevision: roomRevision,
            message: message,
            unavailable: unavailable,
            unrouted: unrouted,
            nextDeliveryPlan: nextDeliveryPlan,
            halted: halted
        )
    }
}

public struct EngineHelperRoomDeliveryRecordReplyV5: Equatable, Sendable, Decodable {
    public let roomRevision: Int
    public let recorded: Bool
    public let replyMessage: EngineHelperRoomMessage?
    public let subthreadProposed: EngineHelperRoomSubthreadProposal?
    public let subthreadRefusedReason: String?
    public let nextDeliveryPlan: EngineHelperRoomDeliveryPlan?
    public let halted: [String]?
    public let proposal: EngineHelperWorkOrderProposalV5?

    public var asV4Reply: EngineHelperRoomDeliveryRecordReply {
        EngineHelperRoomDeliveryRecordReply(
            roomRevision: roomRevision,
            recorded: recorded,
            replyMessage: replyMessage,
            subthreadProposed: subthreadProposed,
            subthreadRefusedReason: subthreadRefusedReason,
            nextDeliveryPlan: nextDeliveryPlan,
            halted: halted
        )
    }
}

public struct EngineHelperRoomGetReplyV5: Equatable, Sendable, Decodable {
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
    public let buildProposals: [EngineHelperWorkOrderProposalEntryV5]?
    public let truncated: Bool
    public let nextAfterSeq: Int?

    public var asV4Reply: EngineHelperRoomGetReply {
        EngineHelperRoomGetReply(
            roomId: roomId,
            roomRevision: roomRevision,
            title: title,
            agentsMayAddress: agentsMayAddress,
            turnBudget: turnBudget,
            turnsUsed: turnsUsed,
            lead: lead,
            folder: folder,
            domains: domains,
            parent: parent,
            readFirst: readFirst,
            origin: origin,
            intent: intent,
            members: members,
            halted: halted,
            pendingDeliveries: pendingDeliveries,
            unknownDeliveries: unknownDeliveries,
            pendingSubthreads: pendingSubthreads,
            events: events,
            truncated: truncated,
            nextAfterSeq: nextAfterSeq
        )
    }
}

// MARK: - Errors & Strict Contract v5 Codec

public enum EngineHelperV5Error: Error, Equatable, Sendable {
    case helper(EngineHelperError)
    case refused(reason: String, operation: String, details: EngineHelperFactoryRefusalDetails?)
    case undoConflict(EngineHelperUndoConflictDetails)

    public var refusalReason: EngineHelperRefusalReasonV5? {
        switch self {
        case .refused(let reason, _, _):
            return EngineHelperRefusalReasonV5(rawValue: reason)
        case .helper(.refused(let reason)):
            return EngineHelperRefusalReasonV5(rawValue: reason)
        default:
            return nil
        }
    }

    public var plainWords: String {
        switch self {
        case .refused(let reason, let operation, let details):
            if let message = details?.message, !message.isEmpty {
                return message
            }
            return EngineHelperRefusalReasonV5.plainWords(for: reason, operation: operation)
        case .helper(let error):
            return error.plainWords
        case .undoConflict(let details):
            if let warning = details.warning, !warning.isEmpty {
                return warning
            }
            return EngineHelperRefusalReasonV4.undoConflict.plainWords
        }
    }
}

private struct EngineHelperV5ReplyHead: Decodable {
    let v: Int
    let requestId: String?
    let operation: String?
    let outcome: String
    let reason: String?
}

private struct EngineHelperV5RefusalDetailsEnvelope: Decodable {
    let message: String?
    let job: EngineHelperFactoryJobPosition?
    let ledgerPending: Bool?
    let recoveryPending: Bool?
    let path: String?

    var refusalDetails: EngineHelperFactoryRefusalDetails? {
        if message == nil && job == nil && ledgerPending == nil && recoveryPending == nil && path == nil {
            return nil
        }
        return EngineHelperFactoryRefusalDetails(
            message: message,
            job: job,
            ledgerPending: ledgerPending,
            recoveryPending: recoveryPending,
            path: path
        )
    }
}

public enum EngineHelperCodecV5 {
    public static func encodeRequestLine(id: String,
                                         operation: String,
                                         payload: [String: Any]) -> Result<Data, EngineHelperV5Error> {
        guard !id.isEmpty, id.utf16.count <= EngineHelperContractV5.maxRequestIdLength else {
            return .failure(.refused(reason: EngineHelperRefusalReasonV5.malformedEnvelope.rawValue, operation: operation, details: nil))
        }
        let envelope: [String: Any] = [
            "v": EngineHelperContractV5.version,
            "requestId": id,
            "operation": operation,
            "payload": payload,
        ]
        guard JSONSerialization.isValidJSONObject(envelope),
              var bytes = try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]) else {
            return .failure(.refused(reason: EngineHelperRefusalReasonV5.invalidPayload.rawValue, operation: operation, details: nil))
        }
        guard bytes.count <= EngineHelperContractV5.maxRequestBytes else {
            return .failure(.refused(reason: EngineHelperRefusalReasonV5.payloadTooLarge.rawValue, operation: operation, details: nil))
        }
        bytes.append(0x0A)
        return .success(bytes)
    }

    /// Extracts the refusal reason from a malformed-envelope reply whose `requestId`
    /// and `operation` are both `null` (such as unparseable JSON on stdin). Normal
    /// `decodeHead(_:id:operation:)` still rejects those replies as `.badReply`.
    public static func decodeMalformedRefusalReason(_ line: Data) -> EngineHelperRefusalReasonV5? {
        let trimmed = line.last == 0x0A ? Data(line.dropLast()) : line
        guard trimmed.count <= EngineHelperContractV5.maxReplyBytes,
              let head = try? JSONDecoder().decode(EngineHelperV5ReplyHead.self, from: trimmed),
              head.v == EngineHelperContractV5.version,
              head.requestId == nil,
              head.operation == nil,
              head.outcome == "refused",
              head.reason == EngineHelperRefusalReasonV5.malformedEnvelope.rawValue else {
            return nil
        }
        return .malformedEnvelope
    }

    /// Returns the envelope `v` field when the reply matches `id` and `operation`,
    /// enabling contract-version mismatch detection during handshake.
    public static func envelopeVersion(_ line: Data, id: String, operation: String) -> Int? {
        let trimmed = line.last == 0x0A ? Data(line.dropLast()) : line
        guard trimmed.count <= EngineHelperContractV5.maxReplyBytes,
              let head = try? JSONDecoder().decode(EngineHelperV5ReplyHead.self, from: trimmed),
              head.requestId == id,
              head.operation == operation else {
            return nil
        }
        return head.v
    }

    public static func decodeHead(_ line: Data,
                                  id: String,
                                  operation: String) -> Result<Void, EngineHelperV5Error> {
        let trimmed = line.last == 0x0A ? Data(line.dropLast()) : line
        guard trimmed.count <= EngineHelperContractV5.maxReplyBytes else {
            return .failure(.helper(.badReply))
        }
        guard let head = try? JSONDecoder().decode(EngineHelperV5ReplyHead.self, from: trimmed),
              head.v == EngineHelperContractV5.version,
              head.requestId == id,
              head.operation == operation else {
            return .failure(.helper(.badReply))
        }
        switch head.outcome {
        case "ok":
            return .success(())
        case "refused":
            guard let reason = head.reason, !reason.isEmpty else {
                return .failure(.helper(.badReply))
            }
            if reason == EngineHelperRefusalReasonV5.undoConflict.rawValue,
               let details = try? JSONDecoder().decode(EngineHelperUndoConflictDetails.self, from: trimmed) {
                return .failure(.undoConflict(details))
            }
            let details = (try? JSONDecoder().decode(EngineHelperV5RefusalDetailsEnvelope.self, from: trimmed))?.refusalDetails
            return .failure(.refused(reason: reason, operation: operation, details: details))
        default:
            return .failure(.helper(.badReply))
        }
    }

    public static func decode<T: Decodable>(_ type: T.Type,
                                            _ line: Data,
                                            id: String,
                                            operation: String) -> Result<T, EngineHelperV5Error> {
        switch decodeHead(line, id: id, operation: operation) {
        case .failure(let error):
            return .failure(error)
        case .success:
            let trimmed = line.last == 0x0A ? Data(line.dropLast()) : line
            guard let value = try? JSONDecoder().decode(type, from: trimmed) else {
                return .failure(.helper(.badReply))
            }
            return .success(value)
        }
    }
}

// MARK: - FIFO Contract v5 Actor Client

public actor EngineHelperFactoryClient {
    private let transport: EngineHelperV3Transport
    private let fastTimeout: Duration
    private let filesystemTimeout: Duration
    private let idGenerator: @Sendable () -> String
    private var isExchanging = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(transport: EngineHelperV3Transport,
                fastTimeout: Duration = EngineHelperContractV5.defaultTimeout,
                filesystemTimeout: Duration = EngineHelperContractV5.filesystemTimeout,
                idGenerator: @escaping @Sendable () -> String = { UUID().uuidString }) {
        self.transport = transport
        self.fastTimeout = fastTimeout
        self.filesystemTimeout = filesystemTimeout
        self.idGenerator = idGenerator
    }

    // MARK: Core & v5 Rooms

    public func handshake(verifyDeliveryCapabilities: Bool = true) async throws -> EngineHelperV5Handshake {
        await acquireTurn()
        defer { releaseTurn() }
        try Task.checkCancellation()

        let id = idGenerator()
        let line: Data
        switch EngineHelperCodecV5.encodeRequestLine(id: id, operation: "hello", payload: [:]) {
        case .success(let encoded): line = encoded
        case .failure(let error): throw error
        }
        let replyLine = try await exchangeMapped(line, operation: "hello")
        if let seenVersion = EngineHelperCodecV5.envelopeVersion(replyLine, id: id, operation: "hello"),
           seenVersion != EngineHelperContractV5.version {
            return .versionMismatch(seen: seenVersion)
        }
        let reply: EngineHelperHelloV5
        switch EngineHelperCodecV5.decode(EngineHelperHelloV5.self, replyLine, id: id, operation: "hello") {
        case .success(let value): reply = value
        case .failure(let error): throw error
        }
        guard reply.contractVersion == EngineHelperContractV5.version else {
            return .versionMismatch(seen: reply.contractVersion)
        }
        guard Set(EngineHelperContractV5.operations).isSubset(of: Set(reply.operations)) else {
            throw EngineHelperV5Error.helper(.badReply)
        }
        if verifyDeliveryCapabilities {
            // Zero-side-effect schema probe mirroring v4 handshake.
            let probeId = idGenerator()
            let probeLine: Data
            switch EngineHelperCodecV5.encodeRequestLine(
                id: probeId,
                operation: "rooms.delivery.record",
                payload: ["attempt": 1, "haltTurn": true]
            ) {
            case .success(let encoded): probeLine = encoded
            case .failure(let error): throw error
            }
            let probeReply = try await exchangeMapped(probeLine, operation: "rooms.delivery.record")
            switch EngineHelperCodecV5.decodeHead(probeReply, id: probeId, operation: "rooms.delivery.record") {
            case .failure(.refused(reason: EngineHelperRefusalReasonV5.invalidPayload.rawValue, operation: "rooms.delivery.record", details: _)):
                break
            case .failure(.refused(reason: EngineHelperRefusalReasonV5.unknownField.rawValue, operation: "rooms.delivery.record", details: _)):
                return .incompatibleHelper(
                    reason: "This engine helper does not support attempt-bound room deliveries. Update the engine helper and try again."
                )
            case .success:
                throw EngineHelperV5Error.helper(.badReply)
            case .failure(let error):
                throw error
            }
        }
        return .ready(reply)
    }

    public func hello() async throws -> EngineHelperHelloV5 {
        try await ask(EngineHelperHelloV5.self, "hello", [:])
    }

    public func listRuns(limit: Int = 50) async throws -> EngineHelperRunList {
        try await ask(EngineHelperRunList.self, "runs.list", ["limit": max(1, min(200, limit))])
    }

    public func run(id runId: String) async throws -> EngineHelperRunDetail {
        try await ask(EngineHelperRunDetail.self, "runs.get", ["runId": runId])
    }

    public func bye() async throws {
        _ = try await ask(EngineHelperV5ReplyHead.self, "bye", [:])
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
        try await ask(EngineHelperMemoryProjectAssignReply.self, "memory.projectAssign", [
            "expectedRevision": expectedRevision,
            "project": project,
            "spaceId": spaceId ?? NSNull(),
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

    // MARK: Cumulative Meeting Rooms (16 ops)

    public func listRooms(domain: String? = nil,
                          parent: String?? = nil,
                          cursor: String? = nil,
                          limit: Int? = nil) async throws -> EngineHelperRoomsListReply {
        var payload: [String: Any] = [:]
        if let domain { payload["domain"] = domain }
        if let parentOpt = parent { payload["parent"] = parentOpt ?? NSNull() }
        if let cursor { payload["cursor"] = cursor }
        if let limit { payload["limit"] = max(1, min(100, limit)) }
        return try await ask(EngineHelperRoomsListReply.self, "rooms.list", payload)
    }

    public func recordRoomDeliverySent(roomId: String,
                                       deliveryRequestId: String,
                                       messageSeq: Int,
                                       seat: String,
                                       planRevision: Int,
                                       attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReplyV5 {
        guard attempt >= 1 else {
            throw EngineHelperV5Error.refused(reason: EngineHelperRefusalReasonV5.invalidPayload.rawValue, operation: "rooms.delivery.record", details: nil)
        }
        return try await ask(EngineHelperRoomDeliveryRecordReplyV5.self, "rooms.delivery.record", [
            "roomId": roomId,
            "deliveryRequestId": deliveryRequestId,
            "messageSeq": messageSeq,
            "seat": seat,
            "status": EngineHelperRoomDeliveryStatus.sent.rawValue,
            "planRevision": planRevision,
            "attempt": attempt,
        ])
    }

    public func recordRoomDeliveryUnknown(roomId: String,
                                          deliveryRequestId: String,
                                          messageSeq: Int,
                                          seat: String,
                                          attempt: Int,
                                          error: String? = nil,
                                          haltTurn: Bool? = nil) async throws -> EngineHelperRoomDeliveryRecordReplyV5 {
        guard attempt >= 1 else {
            throw EngineHelperV5Error.refused(reason: EngineHelperRefusalReasonV5.invalidPayload.rawValue, operation: "rooms.delivery.record", details: nil)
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
        return try await ask(EngineHelperRoomDeliveryRecordReplyV5.self, "rooms.delivery.record", payload)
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

    public func resumeRooms(roomId: String? = nil,
                            activeDeliveryRequestIds: [String]? = nil) async throws -> EngineHelperRoomResumeReply {
        var payload: [String: Any] = [:]
        if let roomId { payload["roomId"] = roomId }
        if let activeDeliveryRequestIds { payload["activeDeliveryRequestIds"] = activeDeliveryRequestIds }
        return try await ask(EngineHelperRoomResumeReply.self, "rooms.resume", payload)
    }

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

    public func removeRoomMember(roomId: String,
                                 expectedRevision: Int,
                                 name: String) async throws -> EngineHelperRoomMemberRemoveReply {
        try await ask(EngineHelperRoomMemberRemoveReply.self, "rooms.member.remove", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "name": name,
        ])
    }

    public func attachRoomFolder(roomId: String,
                                 expectedRevision: Int,
                                 folder: String?) async throws -> EngineHelperRoomAttachReply {
        try await ask(EngineHelperRoomAttachReply.self, "rooms.attach", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "folder": folder ?? NSNull(),
        ])
    }

    public func setRoomReadFirst(roomId: String,
                                 expectedRevision: Int,
                                 files: [String]) async throws -> EngineHelperRoomReadFirstReply {
        try await ask(EngineHelperRoomReadFirstReply.self, "rooms.readFirst.set", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "files": files,
        ])
    }

    public func setRoomDomains(roomId: String,
                               expectedRevision: Int,
                               domains: [String]) async throws -> EngineHelperRoomLabelReply {
        try await ask(EngineHelperRoomLabelReply.self, "rooms.label.set", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "domains": domains,
        ])
    }

    public func setRoomParent(roomId: String,
                              expectedRevision: Int,
                              parent: String?) async throws -> EngineHelperRoomNestReply {
        try await ask(EngineHelperRoomNestReply.self, "rooms.nest.set", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "parent": parent ?? NSNull(),
        ])
    }

    public func setRoomLead(roomId: String,
                            expectedRevision: Int,
                            name: String) async throws -> EngineHelperRoomLeadReply {
        try await ask(EngineHelperRoomLeadReply.self, "rooms.lead.set", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "name": name,
        ])
    }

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

    public func importLegacyRooms(roomId: String? = nil,
                                  legacyDir: String? = nil) async throws -> EngineHelperRoomImportLegacyReply {
        var payload: [String: Any] = [:]
        if let roomId { payload["roomId"] = roomId }
        if let legacyDir { payload["legacyDir"] = legacyDir }
        return try await ask(EngineHelperRoomImportLegacyReply.self, "rooms.importLegacy", payload)
    }

    public func sayInRoomV5(roomId: String,
                            expectedRevision: Int,
                            body: String) async throws -> EngineHelperRoomsSayReplyV5 {
        try await ask(EngineHelperRoomsSayReplyV5.self, "rooms.say", [
            "roomId": roomId,
            "expectedRevision": expectedRevision,
            "body": body,
        ])
    }

    public func recordRoomDeliveryDeliveredV5(roomId: String,
                                              deliveryRequestId: String,
                                              messageSeq: Int,
                                              seat: String,
                                              attempt: Int,
                                              body: String) async throws -> EngineHelperRoomDeliveryRecordReplyV5 {
        guard attempt >= 1 else {
            throw EngineHelperV5Error.refused(reason: EngineHelperRefusalReasonV5.invalidPayload.rawValue, operation: "rooms.delivery.record", details: nil)
        }
        return try await ask(EngineHelperRoomDeliveryRecordReplyV5.self, "rooms.delivery.record", [
            "roomId": roomId,
            "deliveryRequestId": deliveryRequestId,
            "messageSeq": messageSeq,
            "seat": seat,
            "status": EngineHelperRoomDeliveryStatus.delivered.rawValue,
            "attempt": attempt,
            "body": body,
        ])
    }

    public func getRoomV5(roomId: String,
                          afterSeq: Int? = nil,
                          limit: Int? = nil,
                          surface: EngineHelperFactorySurface? = nil) async throws -> EngineHelperRoomGetReplyV5 {
        var payload: [String: Any] = ["roomId": roomId]
        if let afterSeq { payload["afterSeq"] = afterSeq }
        if let limit { payload["limit"] = limit }
        if let surface { payload["surface"] = surface.rawValue }
        return try await ask(EngineHelperRoomGetReplyV5.self, "rooms.get", payload)
    }

    // MARK: All 14 factory.* Operations

    public func listJobs(roomId: String? = nil,
                         cursor: String? = nil,
                         limit: Int? = nil) async throws -> EngineHelperFactoryListReply {
        var payload: [String: Any] = [:]
        if let roomId { payload["roomId"] = roomId }
        if let cursor { payload["cursor"] = cursor }
        if let limit { payload["limit"] = limit }
        return try await ask(EngineHelperFactoryListReply.self, "factory.list", payload)
    }

    public func getJobWebView(jobId: String) async throws -> EngineHelperFactoryGetWebViewReply {
        try await ask(EngineHelperFactoryGetWebViewReply.self, "factory.get", [
            "jobId": jobId,
            "surface": EngineHelperFactorySurface.webview.rawValue,
        ])
    }

    public func getJobNative(jobId: String,
                             afterCursor: String? = nil,
                             limit: Int? = nil) async throws -> EngineHelperFactoryGetNativeReply {
        var payload: [String: Any] = [
            "jobId": jobId,
            "surface": EngineHelperFactorySurface.native.rawValue,
        ]
        if let afterCursor { payload["afterCursor"] = afterCursor }
        if let limit { payload["limit"] = limit }
        return try await ask(EngineHelperFactoryGetNativeReply.self, "factory.get", payload)
    }

    public func getExportFiles(jobId: String,
                               afterCursor: String? = nil,
                               limit: Int? = nil) async throws -> EngineHelperFactoryExportFilesReply {
        var payload: [String: Any] = [
            "jobId": jobId,
            "surface": EngineHelperFactorySurface.native.rawValue,
            "include": "export-files",
        ]
        if let afterCursor { payload["afterCursor"] = afterCursor }
        if let limit { payload["limit"] = limit }
        return try await ask(EngineHelperFactoryExportFilesReply.self, "factory.get", payload)
    }

    /// Native AppKit only: create or edit a Work Order draft.
    public func prepareJob(roomId: String,
                           workOrder: EngineHelperFactoryWorkOrderInput,
                           jobId: String? = nil,
                           expectedRevision: Int? = nil,
                           proposal: EngineHelperWorkOrderProvenanceV5? = nil,
                           drafter: EngineHelperFactoryDrafter? = nil,
                           ownerAdopted: Bool? = nil,
                           seeders: [EngineHelperFactorySeat]? = nil) async throws -> EngineHelperFactoryDraftResult {
        guard (jobId == nil) == (expectedRevision == nil),
              jobId != nil || proposal != nil || drafter != nil else {
            throw EngineHelperV5Error.refused(reason: EngineHelperRefusalReasonV5.invalidPayload.rawValue, operation: "factory.prepare", details: nil)
        }
        var payload: [String: Any] = [
            "roomId": roomId,
            "workOrder": workOrder.toJSON(),
        ]
        if let jobId, let expectedRevision {
            payload["jobId"] = jobId
            payload["expectedRevision"] = expectedRevision
        }
        if let proposal { payload["proposal"] = proposal.toJSON() }
        if let drafter { payload["drafter"] = drafter.toJSON() }
        if let ownerAdopted { payload["ownerAdopted"] = ownerAdopted }
        if let seeders { payload["seeders"] = seeders.map { $0.toJSON() } }
        return try await ask(EngineHelperFactoryDraftResult.self, "factory.prepare", payload)
    }

    /// Native AppKit only: Start Over from an ended build (`failed`, `stopped`, `unknown`, `disputed`, `declined`).
    public func startOver(from jobId: String,
                          expectedRevision: Int) async throws -> EngineHelperFactoryDraftResult {
        try await ask(EngineHelperFactoryDraftResult.self, "factory.prepare", [
            "startOverFrom": jobId,
            "expectedRevision": expectedRevision,
        ])
    }

    /// Native AppKit only.
    public func startJob(jobId: String,
                         expectedRevision: Int,
                         workOrderDigest: String,
                         stagingRoot: String) async throws -> EngineHelperFactoryStartReply {
        try await ask(EngineHelperFactoryStartReply.self, "factory.start", [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
            "workOrderDigest": workOrderDigest,
            "stagingRoot": stagingRoot,
        ])
    }

    /// Native coordinator only.
    public func nextStep(jobId: String,
                         expectedRevision: Int) async throws -> EngineHelperFactoryNextReply {
        try await ask(EngineHelperFactoryNextReply.self, "factory.next", [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
        ])
    }

    /// Native coordinator only: claim the next step once.
    public func claimPhase(jobId: String,
                           expectedRevision: Int,
                           phase: String,
                           attempt: Int,
                           planRevision: Int,
                           coordinatorPid: Int) async throws -> EngineHelperFactoryPhaseClaimReply {
        try await ask(EngineHelperFactoryPhaseClaimReply.self, "factory.phase.claim", [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
            "phase": phase,
            "attempt": attempt,
            "planRevision": planRevision,
            "coordinatorPid": coordinatorPid,
        ])
    }

    /// Native coordinator only: register active worker PIDs for a claimed `sent` step.
    public func registerWorkers(jobId: String,
                                expectedRevision: Int,
                                phase: String,
                                attempt: Int,
                                planRevision: Int,
                                coordinatorPid: Int,
                                workerPids: [Int]) async throws -> EngineHelperFactoryPhaseClaimReply {
        guard !workerPids.isEmpty, workerPids.count <= EngineHelperContractV5.maxWorkerPids, workerPids.allSatisfy({ $0 >= 1 }) else {
            throw EngineHelperV5Error.refused(reason: EngineHelperRefusalReasonV5.invalidPayload.rawValue, operation: "factory.phase.claim", details: nil)
        }
        return try await ask(EngineHelperFactoryPhaseClaimReply.self, "factory.phase.claim", [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
            "phase": phase,
            "attempt": attempt,
            "planRevision": planRevision,
            "coordinatorPid": coordinatorPid,
            "workerPids": workerPids,
        ])
    }

    /// Native coordinator only.
    public func recordPhase(jobId: String,
                            expectedRevision: Int,
                            phase: String,
                            attempt: Int,
                            status: EngineHelperFactoryPhaseRecordStatus,
                            failureCode: String? = nil,
                            findings: [EngineHelperFactoryFinding]? = nil,
                            disputes: [EngineHelperFactoryDispute]? = nil,
                            testsRun: Int? = nil,
                            testsPassed: Int? = nil,
                            summary: String? = nil) async throws -> EngineHelperFactoryPhaseRecordReply {
        var payload: [String: Any] = [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
            "phase": phase,
            "attempt": attempt,
            "status": status.rawValue,
        ]
        if let failureCode { payload["failureCode"] = failureCode }
        if let findings { payload["findings"] = findings.map { $0.toJSON() } }
        if let disputes { payload["disputes"] = disputes.map { $0.toJSON() } }
        if let testsRun { payload["testsRun"] = testsRun }
        if let testsPassed { payload["testsPassed"] = testsPassed }
        if let summary { payload["summary"] = summary }
        return try await ask(EngineHelperFactoryPhaseRecordReply.self, "factory.phase.record", payload)
    }

    public func stopJob(jobId: String,
                        expectedRevision: Int) async throws -> EngineHelperFactoryTransition {
        try await ask(EngineHelperFactoryTransition.self, "factory.stop", [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
        ])
    }

    /// Native coordinator only.
    public func reconcile() async throws -> EngineHelperFactoryReconcileReply {
        try await ask(EngineHelperFactoryReconcileReply.self, "factory.reconcile", [:])
    }

    /// Native AppKit only.
    public func reissueApproval(jobId: String,
                                expectedRevision: Int,
                                decisionId: String,
                                manifestDigest: String) async throws -> EngineHelperFactoryApprovalReply {
        try await ask(EngineHelperFactoryApprovalReply.self, "factory.approval.reissue", [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
            "decisionId": decisionId,
            "manifestDigest": manifestDigest,
        ])
    }

    /// Native AppKit only.
    public func decideExport(jobId: String,
                             expectedRevision: Int,
                             decisionId: String,
                             manifestDigest: String,
                             action: EngineHelperFactoryExportAction,
                             diffReviewed: Bool? = nil) async throws -> EngineHelperFactoryTransition {
        var payload: [String: Any] = [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
            "decisionId": decisionId,
            "manifestDigest": manifestDigest,
            "action": action.rawValue,
        ]
        if let diffReviewed { payload["diffReviewed"] = diffReviewed }
        return try await ask(EngineHelperFactoryTransition.self, "factory.export.decide", payload)
    }

    /// Native coordinator only.
    public func beginExport(jobId: String,
                            expectedRevision: Int,
                            decisionId: String) async throws -> EngineHelperFactoryExportBeginReply {
        try await ask(EngineHelperFactoryExportBeginReply.self, "factory.export.begin", [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
            "decisionId": decisionId,
        ])
    }

    /// Native coordinator only.
    public func finishExport(jobId: String,
                             expectedRevision: Int,
                             exportAttemptId: String,
                             claimId: String,
                             outcome: EngineHelperFactoryExportOutcome,
                             destinationManifestDigest: String? = nil) async throws -> EngineHelperFactoryExportFinishReply {
        if outcome == .done && destinationManifestDigest == nil {
            throw EngineHelperV5Error.refused(reason: EngineHelperRefusalReasonV5.invalidPayload.rawValue, operation: "factory.export.finish", details: nil)
        }
        var payload: [String: Any] = [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
            "exportAttemptId": exportAttemptId,
            "claimId": claimId,
            "outcome": outcome.rawValue,
        ]
        if let destinationManifestDigest { payload["destinationManifestDigest"] = destinationManifestDigest }
        return try await ask(EngineHelperFactoryExportFinishReply.self, "factory.export.finish", payload)
    }

    /// Native AppKit only.
    public func discardJob(jobId: String,
                           expectedRevision: Int) async throws -> EngineHelperFactoryTransition {
        try await ask(EngineHelperFactoryTransition.self, "factory.discard", [
            "jobId": jobId,
            "expectedRevision": expectedRevision,
        ])
    }

    // MARK: Cumulative v5 Raw Request Helper (all 67 operations)

    /// Sends any cumulative Contract v5 operation over the same FIFO turn gate and
    /// strict `v == 5` envelope framing, decoding into `T`.
    public func send<T: Decodable>(_ type: T.Type,
                                   operation: String,
                                   payload: [String: Any]) async throws -> T {
        guard EngineHelperContractV5.operations.contains(operation) else {
            throw EngineHelperV5Error.refused(reason: EngineHelperRefusalReasonV5.unknownOperation.rawValue, operation: operation, details: nil)
        }
        return try await ask(type, operation, payload)
    }

    // MARK: Internals

    private func ask<T: Decodable>(_ type: T.Type,
                                   _ operation: String,
                                   _ payload: [String: Any]) async throws -> T {
        await acquireTurn()
        defer { releaseTurn() }
        try Task.checkCancellation()

        let id = idGenerator()
        let line: Data
        switch EngineHelperCodecV5.encodeRequestLine(id: id, operation: operation, payload: payload) {
        case .success(let encoded): line = encoded
        case .failure(let error): throw error
        }
        let replyLine = try await exchangeMapped(line, operation: operation)
        switch EngineHelperCodecV5.decode(type, replyLine, id: id, operation: operation) {
        case .success(let value): return value
        case .failure(let error): throw error
        }
    }

    private func exchangeMapped(_ line: Data, operation: String) async throws -> Data {
        let deadline = EngineHelperContractV5.timeout(for: operation, fast: fastTimeout, filesystem: filesystemTimeout)
        do {
            return try await transport.exchange(line, timeout: deadline)
        } catch let error as EngineHelperV5Error {
            throw error
        } catch let error as EngineHelperV4Error {
            switch error {
            case .helper(let helperError): throw EngineHelperV5Error.helper(helperError)
            case .refused(let reason, let op): throw EngineHelperV5Error.refused(reason: reason, operation: op, details: nil)
            case .undoConflict(let details): throw EngineHelperV5Error.undoConflict(details)
            }
        } catch let error as EngineHelperV3Error {
            switch error {
            case .helper(let helperError): throw EngineHelperV5Error.helper(helperError)
            case .undoConflict(let details): throw EngineHelperV5Error.undoConflict(details)
            }
        } catch let error as EngineHelperError {
            throw EngineHelperV5Error.helper(error)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw EngineHelperV5Error.helper(.stopped)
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
