import Darwin
import Foundation
import ParticipantProcess
import ParticipantSupervisorCore

// MARK: - Helper Bridge & Local Model Dispatch Seams

/// Minimal Contract v4 helper surface required by `RoomTurnCoordinator`.
/// Concrete production adapter: `EngineHelperConnectionRoomsBridge`.
public protocol RoomCoordinatorHelperBridging: Sendable {
    func listRooms(domain: String?, parent: String??, cursor: String?, limit: Int?) async throws -> EngineHelperRoomsListReply
    func getRoom(roomId: String, afterSeq: Int?, limit: Int?) async throws -> EngineHelperRoomGetReply
    func sayInRoom(roomId: String, body: String, expectedRevision: Int) async throws -> EngineHelperRoomSayReply
    func removeRoomMember(roomId: String, expectedRevision: Int, name: String) async throws -> EngineHelperRoomMemberRemoveReply
    func retryRoomDelivery(roomId: String, deliveryRequestId: String, expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply
    func recordRoomDeliverySent(roomId: String,
                                deliveryRequestId: String,
                                messageSeq: Int,
                                seat: String,
                                planRevision: Int,
                                attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply
    func recordRoomDeliveryDelivered(roomId: String,
                                     deliveryRequestId: String,
                                     messageSeq: Int,
                                     seat: String,
                                     body: String,
                                     attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply
    func recordRoomDeliveryUnknown(roomId: String,
                                   deliveryRequestId: String,
                                   messageSeq: Int,
                                   seat: String,
                                   attempt: Int,
                                   error: String?,
                                   haltTurn: Bool?) async throws -> EngineHelperRoomDeliveryRecordReply
    func resumeRooms(roomId: String?, activeDeliveryRequestIds: [String]?) async throws -> EngineHelperRoomResumeReply
}

/// Concrete production `RoomCoordinatorHelperBridging` backed by `EngineHelperConnection` (`--contract 4` or `5`).
public final class EngineHelperConnectionRoomsBridge: RoomCoordinatorHelperBridging, Sendable {
    private let connection: EngineHelperConnection

    public init(connection: EngineHelperConnection) {
        self.connection = connection
    }

    public func listRooms(domain: String? = nil,
                          parent: String?? = nil,
                          cursor: String? = nil,
                          limit: Int? = nil) async throws -> EngineHelperRoomsListReply {
        try await connection.runRoomsCumulative(
            v4: { try await $0.listRooms(domain: domain, parent: parent, cursor: cursor, limit: limit) },
            v5: { try await $0.listRooms(domain: domain, parent: parent, cursor: cursor, limit: limit) }
        )
    }

    public func getRoom(roomId: String, afterSeq: Int? = nil, limit: Int? = nil) async throws -> EngineHelperRoomGetReply {
        try await connection.runRoomsCumulative(
            v4: { try await $0.getRoom(roomId: roomId, afterSeq: afterSeq, limit: limit) },
            v5: { try await $0.getRoomV5(roomId: roomId, afterSeq: afterSeq, limit: limit, surface: .native).asV4Reply }
        )
    }

    public func sayInRoom(roomId: String, body: String, expectedRevision: Int) async throws -> EngineHelperRoomSayReply {
        try await connection.runRoomsCumulative(
            v4: { try await $0.sayInRoom(roomId: roomId, body: body, expectedRevision: expectedRevision) },
            v5: { try await $0.sayInRoomV5(roomId: roomId, expectedRevision: expectedRevision, body: body).asV4Reply }
        )
    }

    public func removeRoomMember(roomId: String, expectedRevision: Int, name: String) async throws -> EngineHelperRoomMemberRemoveReply {
        try await connection.runRoomsCumulative(
            v4: { try await $0.removeRoomMember(roomId: roomId, expectedRevision: expectedRevision, name: name) },
            v5: { try await $0.removeRoomMember(roomId: roomId, expectedRevision: expectedRevision, name: name) }
        )
    }

    public func retryRoomDelivery(roomId: String,
                                  deliveryRequestId: String,
                                  expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply {
        try await connection.runRoomsCumulative(
            v4: { try await $0.retryRoomDelivery(roomId: roomId, deliveryRequestId: deliveryRequestId, expectedRevision: expectedRevision) },
            v5: { try await $0.retryRoomDelivery(roomId: roomId, deliveryRequestId: deliveryRequestId, expectedRevision: expectedRevision) }
        )
    }

    public func recordRoomDeliverySent(roomId: String,
                                       deliveryRequestId: String,
                                       messageSeq: Int,
                                       seat: String,
                                       planRevision: Int,
                                       attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
        try await connection.runRoomsCumulative(
            v4: {
                try await $0.recordRoomDeliverySent(
                    roomId: roomId,
                    deliveryRequestId: deliveryRequestId,
                    messageSeq: messageSeq,
                    seat: seat,
                    planRevision: planRevision,
                    attempt: attempt
                )
            },
            v5: {
                try await $0.recordRoomDeliverySent(
                    roomId: roomId,
                    deliveryRequestId: deliveryRequestId,
                    messageSeq: messageSeq,
                    seat: seat,
                    planRevision: planRevision,
                    attempt: attempt
                ).asV4Reply
            }
        )
    }

    public func recordRoomDeliveryDelivered(roomId: String,
                                            deliveryRequestId: String,
                                            messageSeq: Int,
                                            seat: String,
                                            body: String,
                                            attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
        try await connection.runRoomsCumulative(
            v4: {
                try await $0.recordRoomDeliveryDelivered(
                    roomId: roomId,
                    deliveryRequestId: deliveryRequestId,
                    messageSeq: messageSeq,
                    seat: seat,
                    body: body,
                    attempt: attempt
                )
            },
            v5: {
                try await $0.recordRoomDeliveryDeliveredV5(
                    roomId: roomId,
                    deliveryRequestId: deliveryRequestId,
                    messageSeq: messageSeq,
                    seat: seat,
                    attempt: attempt,
                    body: body
                ).asV4Reply
            }
        )
    }

    public func recordRoomDeliveryUnknown(roomId: String,
                                          deliveryRequestId: String,
                                          messageSeq: Int,
                                          seat: String,
                                          attempt: Int,
                                          error: String? = nil,
                                          haltTurn: Bool? = nil) async throws -> EngineHelperRoomDeliveryRecordReply {
        try await connection.runRoomsCumulative(
            v4: {
                try await $0.recordRoomDeliveryUnknown(
                    roomId: roomId,
                    deliveryRequestId: deliveryRequestId,
                    messageSeq: messageSeq,
                    seat: seat,
                    attempt: attempt,
                    error: error,
                    haltTurn: haltTurn
                )
            },
            v5: {
                try await $0.recordRoomDeliveryUnknown(
                    roomId: roomId,
                    deliveryRequestId: deliveryRequestId,
                    messageSeq: messageSeq,
                    seat: seat,
                    attempt: attempt,
                    error: error,
                    haltTurn: haltTurn
                ).asV4Reply
            }
        )
    }

    public func resumeRooms(roomId: String? = nil,
                            activeDeliveryRequestIds: [String]? = nil) async throws -> EngineHelperRoomResumeReply {
        try await connection.runRoomsCumulative(
            v4: { try await $0.resumeRooms(roomId: roomId, activeDeliveryRequestIds: activeDeliveryRequestIds) },
            v5: { try await $0.resumeRooms(roomId: roomId, activeDeliveryRequestIds: activeDeliveryRequestIds) }
        )
    }
}

/// Result returned by a toolless local-model runner (`transport: "local-ollama"`).
public enum RoomLocalModelDispatchResult: Equatable, Sendable {
    case replied(String)
    case replyTooLong
    case stopped
    case refused(String)
    case failed(String)
}

/// Seam implemented by `LocalOllamaRoomDriver` (via `ParticipantRoomBridge`) in True Convo Test.
public protocol RoomLocalModelDispatching: Sendable {
    func runTurn(runId: String,
                 sessionId: String,
                 requestedModel: String?,
                 prompt: String) async -> RoomLocalModelDispatchResult
    func cancel(runId: String) async
    func cancelAll() async
}

/// Closure-backed `RoomLocalModelDispatching` adapter so `EngineHelperAppWiring` can receive a
/// local Ollama runner from `VoiceCursorMac` without linking `LocalModelRoute` directly.
public struct ClosureRoomLocalModelDispatcher: RoomLocalModelDispatching, Sendable {
    private let runClosure: @Sendable (String, String, String?, String) async -> RoomLocalModelDispatchResult
    private let cancelClosure: @Sendable (String) async -> Void
    private let cancelAllClosure: @Sendable () async -> Void

    public init(run: @escaping @Sendable (String, String, String?, String) async -> RoomLocalModelDispatchResult,
                cancel: @escaping @Sendable (String) async -> Void,
                cancelAll: @escaping @Sendable () async -> Void) {
        self.runClosure = run
        self.cancelClosure = cancel
        self.cancelAllClosure = cancelAll
    }

    public func runTurn(runId: String,
                        sessionId: String,
                        requestedModel: String?,
                        prompt: String) async -> RoomLocalModelDispatchResult {
        await runClosure(runId, sessionId, requestedModel, prompt)
    }

    public func cancel(runId: String) async {
        await cancelClosure(runId)
    }

    public func cancelAll() async {
        await cancelAllClosure()
    }
}

// MARK: - Verified No-History CLI Lane Policy

/// Verified stateless, zero-transcript launch specification for one fenced CLI seat lane.
public struct RoomCLILaneSpec: Equatable, Sendable {
    public var lane: String
    public var binaryPath: String
    /// Arguments guaranteed to disable CLI-local transcript/history persistence (e.g. `--no-session-persistence`, `--ephemeral`).
    public var noHistoryArguments: [String]
    /// Optional flag used to pass a seat's `model` when non-empty (e.g. `"--model"` or `"-m"`).
    public var modelFlag: String?
    /// Provider host verified against Slice 4's D5 `ProviderHostApprovalStore` when `network != "none"`.
    public var providerHost: String?
    /// Chargeable route verified against Slice 4's in-memory `MeteredRouteSpendConfirmationOwner` when `requiresMeteredSpendConfirmation == true`.
    public var meteredChargeableRoute: String?
    /// Environment variable pointing the CLI at the per-job loopback broker sidecar (e.g. `ANTHROPIC_BASE_URL`, `OPENAI_BASE_URL`).
    public var baseURLEnvName: String?
    /// Optional `*_KEY` environment variable populated with `tca-placeholder-<jobId>` when targeting the local broker.
    public var placeholderKeyEnvName: String?

    public init(lane: String,
                binaryPath: String,
                noHistoryArguments: [String],
                modelFlag: String? = nil,
                providerHost: String? = nil,
                meteredChargeableRoute: String? = nil,
                baseURLEnvName: String? = nil,
                placeholderKeyEnvName: String? = nil) {
        self.lane = lane.lowercased()
        self.binaryPath = binaryPath
        self.noHistoryArguments = noHistoryArguments
        self.modelFlag = modelFlag
        self.providerHost = providerHost
        self.meteredChargeableRoute = meteredChargeableRoute
        self.baseURLEnvName = baseURLEnvName
        self.placeholderKeyEnvName = placeholderKeyEnvName
    }

    /// Builds the final worker argument list, always keeping the verified no-history flags intact.
    public func arguments(forModel model: String?) -> [String] {
        var args = noHistoryArguments
        if let modelFlag, let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            args.append(contentsOf: [modelFlag, model])
        }
        return args
    }
}

/// Fail-closed registry of verified no-history CLI lanes.
/// Any lane without a verified stateless launch mode (zero plaintext transcript persistence) is refused BEFORE spawn.
public struct RoomCLILanePolicy: Equatable, Sendable {
    /// Required no-history flags per built-in real CLI lane.
    public static let requiredNoHistoryFlags: [String: String] = [
        "claude": "--no-session-persistence",
        "codex": "--ephemeral",
    ]

    public var specsByLane: [String: RoomCLILaneSpec]

    public init(specs: [RoomCLILaneSpec] = []) {
        var map: [String: RoomCLILaneSpec] = [:]
        for spec in specs {
            map[spec.lane.lowercased()] = spec
        }
        self.specsByLane = map
    }

    /// Strictly read-only Claude Code consultation tools permitted in Slice 5 (D4: zero Bash/Edit/Write).
    public static let allowedClaudeConsultationTools: Set<String> = ["Read", "Glob", "Grep"]

    private static let forbiddenBypassFlags: Set<String> = [
        "--dangerously-skip-permissions",
        "--allow-dangerously-skip-permissions",
        "--dangerously-bypass-approvals-and-sandbox",
    ]

    public static func defaultVerified(claudeBinary: String? = nil,
                                       codexBinary: String? = nil,
                                       providerHostOverride: String? = nil) -> RoomCLILanePolicy {
        var specs: [RoomCLILaneSpec] = []
        if let claudeBinary, !claudeBinary.isEmpty {
            specs.append(RoomCLILaneSpec(
                lane: "claude",
                binaryPath: claudeBinary,
                noHistoryArguments: [
                    "-p",
                    "--no-session-persistence",
                    "--output-format", "text",
                    "--tools", "Read,Glob,Grep",
                    "--permission-mode", "dontAsk",
                ],
                modelFlag: "--model",
                providerHost: providerHostOverride ?? "api.anthropic.com",
                meteredChargeableRoute: nil,
                baseURLEnvName: "ANTHROPIC_BASE_URL",
                placeholderKeyEnvName: "ANTHROPIC_API_KEY"
            ))
        }
        if let codexBinary, !codexBinary.isEmpty {
            specs.append(RoomCLILaneSpec(
                lane: "codex",
                binaryPath: codexBinary,
                noHistoryArguments: [
                    "exec",
                    "--ephemeral",
                    "--skip-git-repo-check",
                    "-s", "read-only",
                    "--disable", "shell_tool",
                    "-",
                ],
                modelFlag: "-m",
                providerHost: providerHostOverride ?? "api.openai.com",
                meteredChargeableRoute: nil,
                baseURLEnvName: "OPENAI_BASE_URL",
                placeholderKeyEnvName: "OPENAI_API_KEY"
            ))
        }
        return RoomCLILanePolicy(specs: specs)
    }

    /// Returns the verified no-history, consultation-only `RoomCLILaneSpec` for `lane`,
    /// or `nil` if unsupported or missing its required no-history or read-only tool flags (F4 & F12).
    public func verifiedSpec(for lane: String) -> RoomCLILaneSpec? {
        let key = lane.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let spec = specsByLane[key],
              EngineHelperCommandLineRule.isValidPath(spec.binaryPath),
              !spec.noHistoryArguments.isEmpty else {
            return nil
        }
        if spec.noHistoryArguments.contains(where: { Self.forbiddenBypassFlags.contains($0) }) {
            return nil
        }
        if let requiredFlag = Self.requiredNoHistoryFlags[key],
           !spec.noHistoryArguments.contains(requiredFlag) {
            return nil
        }
        if key == "claude" {
            // Require explicit `--tools` restricting built-in tools to read-only consultation only (F4).
            guard let toolsIdx = spec.noHistoryArguments.firstIndex(of: "--tools"),
                  toolsIdx + 1 < spec.noHistoryArguments.count else {
                return nil
            }
            let rawTools = spec.noHistoryArguments[toolsIdx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawTools.isEmpty {
                let parts = rawTools.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard !parts.isEmpty, parts.allSatisfy({ Self.allowedClaudeConsultationTools.contains($0) }) else {
                    return nil
                }
            }
            guard let permIdx = spec.noHistoryArguments.firstIndex(of: "--permission-mode"),
                  permIdx + 1 < spec.noHistoryArguments.count,
                  ["dontAsk", "plan"].contains(spec.noHistoryArguments[permIdx + 1]) else {
                return nil
            }
        } else if key == "codex" {
            // Require non-Git empty scratch support (`--skip-git-repo-check`, F12),
            // `read-only` sandbox, and disabled `shell_tool` (F4).
            guard spec.noHistoryArguments.contains("--skip-git-repo-check"),
                  Self.hasFlagPair(spec.noHistoryArguments, flags: ["-s", "--sandbox"], value: "read-only"),
                  Self.hasFlagPair(spec.noHistoryArguments, flags: ["--disable"], value: "shell_tool") else {
                return nil
            }
        }
        return spec
    }

    private static func hasFlagPair(_ args: [String], flags: [String], value: String) -> Bool {
        for idx in args.indices {
            if flags.contains(args[idx]), idx + 1 < args.count, args[idx + 1] == value {
                return true
            }
        }
        return false
    }
}

// MARK: - Per-Job Loopback Proxy Sidecar (`strictAllowedTargets` + Single-Use Upload Gatekeeper)

public struct RoomAllowedProxyTarget: Hashable, Equatable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.port = port
    }
}

/// Upload request metadata presented to the single-use upload gatekeeper (F2).
public struct RoomProxyUploadRequest: Equatable, Sendable {
    public var jobId: String
    public var host: String
    public var port: Int
    public var method: String
    public var path: String

    public init(jobId: String, host: String, port: Int, method: String, path: String) {
        self.jobId = jobId
        self.host = host
        self.port = port
        self.method = method
        self.path = path
    }
}

public enum RoomProxyUploadAuthorization: Equatable, Sendable {
    case approved(decisionId: String, claimId: String)
    case denied(reason: String)
}

/// Completion status recorded when finishing a single-use upload decision claim (F12).
public enum RoomProxyUploadOutcome: String, Equatable, Sendable {
    /// Upstream returned an HTTP 2xx status response.
    case done
    /// Upstream returned a non-2xx HTTP status (e.g. 401/403/500) or the claim timed out unused.
    case failed
    /// Upstream connection dropped or returned an incomplete/unparseable HTTP status.
    case unknown
}

/// Single-use upload gatekeeper enforced by `LoopbackRoomProxySidecar` before forwarding any upload (F2).
public protocol RoomProxyUploadGatekeeping: Sendable {
    func authorizeUpload(_ request: RoomProxyUploadRequest) async -> RoomProxyUploadAuthorization
    func finishUpload(decisionId: String, claimId: String, outcome: RoomProxyUploadOutcome) async
}

/// Minimal Contract v3/v4 decision-ledger surface required by `EngineHelperRoomUploadGatekeeper`.
public protocol RoomUploadDecisionBridging: Sendable {
    func askDecision(decisionId: String,
                     actionId: String,
                     description: String,
                     details: EngineHelperDecisionAskDetails) async throws -> EngineHelperDecisionAskReply
    func decisionStatus(decisionId: String) async throws -> EngineHelperDecisionStatusReply
    func claimDecision(decisionId: String, actionId: String, digest: String) async throws -> String
    func finishDecision(decisionId: String, claimId: String, outcome: String) async throws
}

extension EngineHelperConnectionFenceBridge: RoomUploadDecisionBridging {}

/// Concrete Slice 4 single-use upload gatekeeper backed by `engine-helper`'s Decision Inbox ledger
/// (`decisions.ask(fenceKind: .upload)` -> owner approves -> single-use `decisions.claim` -> `decisions.finish`).
/// - F1: Keys and verifies exact `(jobId, host, port, method, path)` AND `card.actionTarget` so two
///   POSTs to different paths on the same host can never consume each other's single-use approval.
/// - F2: Keeps the requesting turn waiting cooperatively (with `Task.isCancelled` Stop & timeout support)
///   after posting a pending Decision Inbox card so approving that card completes the original turn
///   without forcing a new `jobId` retry.
public actor EngineHelperRoomUploadGatekeeper: RoomProxyUploadGatekeeping {
    private let bridge: any RoomUploadDecisionBridging
    private let approvalWaitTimeout: Duration
    private let approvalPollInterval: Duration
    /// Candidate decision IDs keyed by `jobId|host:port|method|path` (F1).
    private var decisionIdsByKey: [String: [String]] = [:]

    public init(bridge: any RoomUploadDecisionBridging,
                approvalWaitTimeout: Duration = .seconds(60),
                approvalPollInterval: Duration = .milliseconds(100)) {
        self.bridge = bridge
        self.approvalWaitTimeout = approvalWaitTimeout
        self.approvalPollInterval = approvalPollInterval
    }

    /// Registers an upload decision ID (matching exact host, port, method, and path) for claiming.
    public func registerUploadDecision(decisionId: String,
                                       jobId: String,
                                       host: String,
                                       port: Int,
                                       method: String,
                                       path: String) {
        let key = Self.key(jobId: jobId, host: host, port: port, method: method, path: path)
        var list = decisionIdsByKey[key] ?? []
        if !list.contains(decisionId) {
            list.append(decisionId)
            decisionIdsByKey[key] = list
        }
    }

    /// Formats a host for CONVO-CORE `decisions.ts` `HOST_RE` (bracketing IPv6 literals like `::1` -> `[::1]`).
    public static func wireHost(_ host: String) -> String {
        let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean.contains(":") && !(clean.hasPrefix("[") && clean.hasSuffix("]")) {
            return "[\(clean)]"
        }
        return clean
    }

    /// Canonical `actionTarget` format emitted by `CONVO-CORE/tca/bridge/src/helper/decisions.ts`.
    public static func expectedActionTarget(host: String,
                                            port: Int,
                                            method: String,
                                            path: String,
                                            jobId: String?) -> String {
        let cleanHost = wireHost(host)
        let cleanMethod = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = (jobId?.isEmpty == false) ? " [job:\(jobId!)]" : ""
        return "\(cleanMethod) \(cleanHost):\(port)\(cleanPath)\(suffix)"
    }

    private static func cardMatchesRequest(_ card: EngineHelperDecisionCard,
                                           request: RoomProxyUploadRequest,
                                           method: EngineHelperUploadMethod) -> Bool {
        guard card.fenceKind == .upload,
              let target = card.actionTarget, !target.isEmpty else {
            return false
        }
        let exact = expectedActionTarget(
            host: request.host,
            port: request.port,
            method: method.rawValue,
            path: request.path,
            jobId: request.jobId.isEmpty ? nil : request.jobId
        )
        let withoutJob = expectedActionTarget(
            host: request.host,
            port: request.port,
            method: method.rawValue,
            path: request.path,
            jobId: nil
        )
        return target == exact || target == withoutJob
    }

    public func authorizeUpload(_ request: RoomProxyUploadRequest) async -> RoomProxyUploadAuthorization {
        guard let uploadMethod = EngineHelperUploadMethod(rawValue: request.method.uppercased()) else {
            return .denied(reason: "upload-method-refused")
        }
        let exactKey = Self.key(jobId: request.jobId, host: request.host, port: request.port, method: uploadMethod.rawValue, path: request.path)
        let wildcardJobKey = Self.key(jobId: "*", host: request.host, port: request.port, method: uploadMethod.rawValue, path: request.path)
        let candidates = (decisionIdsByKey[exactKey] ?? []) + (decisionIdsByKey[wildcardJobKey] ?? [])

        if let approved = await tryClaimApprovedCandidate(ids: candidates, request: request, method: uploadMethod, exactKey: exactKey, wildcardJobKey: wildcardJobKey) {
            return approved
        }

        // No approved unclaimed single-use decision exists yet: reuse an existing pending card for this exact
        // request or post a fresh card in the native Decision Inbox, then wait cooperatively for owner decision (F2).
        var pendingDecisionId: String? = await findPendingDecision(ids: candidates, request: request, method: uploadMethod)
        if pendingDecisionId == nil {
            let newDecisionId = "upload-\(UUID().uuidString.lowercased())"
            let newActionId = "act-\(UUID().uuidString.lowercased())"
            let wireTargetHost = Self.wireHost(request.host)
            if let asked = try? await bridge.askDecision(
                decisionId: newDecisionId,
                actionId: newActionId,
                description: "Allow one \(uploadMethod.rawValue) upload to \(wireTargetHost):\(request.port)\(request.path)",
                details: .upload(
                    host: wireTargetHost,
                    port: request.port,
                    method: uploadMethod,
                    path: request.path,
                    jobId: request.jobId.isEmpty ? nil : request.jobId
                )
            ) {
                var list = decisionIdsByKey[exactKey] ?? []
                list.append(asked.decisionId)
                decisionIdsByKey[exactKey] = list
                pendingDecisionId = asked.decisionId
            }
        }

        guard let decisionId = pendingDecisionId, approvalWaitTimeout > .zero else {
            return .denied(reason: "upload-approval-required")
        }

        // F2: Wait cooperatively for the owner to approve/deny this exact card in the native Decision Inbox
        // while respecting Stop (`Task.isCancelled`) and bounded timeout!
        let deadline = ContinuousClock.now.advanced(by: approvalWaitTimeout)
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if let status = try? await bridge.decisionStatus(decisionId: decisionId) {
                let card = status.decision
                if card.state == "approved" {
                    guard Self.cardMatchesRequest(card, request: request, method: uploadMethod),
                          card.claimId == nil,
                          let digest = card.digest, !digest.isEmpty else {
                        return .denied(reason: "upload-approval-target-mismatch")
                    }
                    if Task.isCancelled {
                        return .denied(reason: "upload-approval-cancelled")
                    }
                    if let claimId = try? await bridge.claimDecision(
                        decisionId: card.decisionId,
                        actionId: card.actionId,
                        digest: digest
                    ) {
                        decisionIdsByKey[exactKey]?.removeAll { $0 == decisionId }
                        decisionIdsByKey[wildcardJobKey]?.removeAll { $0 == decisionId }
                        return .approved(decisionId: card.decisionId, claimId: claimId)
                    }
                    return .denied(reason: "upload-claim-failed")
                }
                if card.state != "pending" {
                    decisionIdsByKey[exactKey]?.removeAll { $0 == decisionId }
                    return .denied(reason: "upload-approval-\(card.state)")
                }
            }
            try? await Task.sleep(for: approvalPollInterval)
        }
        return .denied(reason: Task.isCancelled ? "upload-approval-cancelled" : "upload-approval-timeout")
    }

    public func finishUpload(decisionId: String, claimId: String, outcome: RoomProxyUploadOutcome) async {
        _ = try? await bridge.finishDecision(
            decisionId: decisionId,
            claimId: claimId,
            outcome: outcome.rawValue
        )
    }

    private func tryClaimApprovedCandidate(ids: [String],
                                           request: RoomProxyUploadRequest,
                                           method: EngineHelperUploadMethod,
                                           exactKey: String,
                                           wildcardJobKey: String) async -> RoomProxyUploadAuthorization? {
        for decisionId in ids {
            guard let status = try? await bridge.decisionStatus(decisionId: decisionId) else { continue }
            let card = status.decision
            guard Self.cardMatchesRequest(card, request: request, method: method),
                  card.state == "approved",
                  card.claimId == nil,
                  let digest = card.digest, !digest.isEmpty else {
                continue
            }
            if let claimId = try? await bridge.claimDecision(
                decisionId: card.decisionId,
                actionId: card.actionId,
                digest: digest
            ) {
                decisionIdsByKey[exactKey]?.removeAll { $0 == decisionId }
                decisionIdsByKey[wildcardJobKey]?.removeAll { $0 == decisionId }
                return .approved(decisionId: card.decisionId, claimId: claimId)
            }
        }
        return nil
    }

    private func findPendingDecision(ids: [String],
                                     request: RoomProxyUploadRequest,
                                     method: EngineHelperUploadMethod) async -> String? {
        for decisionId in ids {
            if let status = try? await bridge.decisionStatus(decisionId: decisionId),
               status.decision.state == "pending",
               Self.cardMatchesRequest(status.decision, request: request, method: method) {
                return decisionId
            }
        }
        return nil
    }

    private static func key(jobId: String, host: String, port: Int, method: String, path: String) -> String {
        "\(jobId)|\(host.lowercased()):\(port)|\(method.uppercased())|\(path)"
    }
}

public enum LoopbackRoomProxyError: Error, Equatable, Sendable {
    case emptyStrictAllowedTargets
    case invalidTarget(String)
    case socketFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
}

/// Pure-Darwin-socket per-job loopback HTTP proxy & local broker sidecar (`127.0.0.1:0`) enforcing:
/// 1. Numeric loopback destinations ONLY (`127.0.0.0/8` or `::1`, zero DNS resolution — F1).
/// 2. `strictAllowedTargets` exact `(host, port)` match.
/// 3. Refusal of opaque `CONNECT` tunnels and mandatory single-use upload gatekeeping before forwarding
///    any mutating or body-carrying HTTP request (F2).
/// 4. Local broker forwarding (`defaultBrokerTarget`) for origin-form `*_BASE_URL` client requests (F3).
/// 5. Synchronized two-sided socket shutdown (both client and upstream descriptors) on `stop()` (F16).
public final class LoopbackRoomProxySidecar: @unchecked Sendable {
    public let port: Int
    public let strictAllowedTargets: Set<RoomAllowedProxyTarget>
    public let defaultBrokerTarget: RoomAllowedProxyTarget?

    private let jobId: String
    private let uploadGatekeeper: (any RoomProxyUploadGatekeeping)?
    private let uploadAuthTimeoutSeconds: TimeInterval
    private let listenFd: Int32
    private let stateLock = NSLock()
    private var stopped = false
    private var activeClientFds: Set<Int32> = []
    private var activeUpstreamFds: Set<Int32> = []
    private var activeAuthTasks: [UUID: Task<Void, Never>] = [:]
    private let acceptQueue: DispatchQueue
    private let workerQueue: DispatchQueue
    private var acceptSource: DispatchSourceRead?
    private var _rejectedCount = 0
    private var _forwardedCount = 0

    /// Returns `true` ONLY for literal numeric IPv4 loopback (`127.0.0.0/8`) or IPv6 loopback (`::1`).
    /// Hostnames (`localhost`, external domains) and non-loopback IPs are rejected without DNS lookup (F1).
    public static func isNumericLoopbackHost(_ raw: String) -> Bool {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty, !host.contains("%"), !host.contains("/") else { return false }
        var addr4 = in_addr()
        if inet_pton(AF_INET, host, &addr4) == 1 {
            return (UInt32(bigEndian: addr4.s_addr) & 0xff00_0000) == 0x7f00_0000
        }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, host, &addr6) == 1 {
            return withUnsafeBytes(of: addr6) { bytes in
                guard bytes.count == 16 else { return false }
                for i in 0..<15 where bytes[i] != 0 { return false }
                return bytes[15] == 1
            }
        }
        return false
    }

    public var rejectedCount: Int {
        stateLock.withLock { _rejectedCount }
    }

    public var forwardedCount: Int {
        stateLock.withLock { _forwardedCount }
    }

    public init(strictAllowedTargets: [RoomAllowedProxyTarget],
                defaultBrokerTarget: RoomAllowedProxyTarget? = nil,
                jobId: String = "",
                uploadGatekeeper: (any RoomProxyUploadGatekeeping)? = nil,
                uploadAuthTimeoutSeconds: TimeInterval = 65) throws {
        guard !strictAllowedTargets.isEmpty else {
            throw LoopbackRoomProxyError.emptyStrictAllowedTargets
        }
        var allowed = Set<RoomAllowedProxyTarget>()
        for target in strictAllowedTargets {
            guard Self.isNumericLoopbackHost(target.host), (1...65535).contains(target.port) else {
                throw LoopbackRoomProxyError.invalidTarget("\(target.host):\(target.port)")
            }
            allowed.insert(target)
        }
        if let defaultBrokerTarget {
            guard Self.isNumericLoopbackHost(defaultBrokerTarget.host),
                  (1...65535).contains(defaultBrokerTarget.port),
                  allowed.contains(defaultBrokerTarget) else {
                throw LoopbackRoomProxyError.invalidTarget("\(defaultBrokerTarget.host):\(defaultBrokerTarget.port)")
            }
        }
        self.strictAllowedTargets = allowed
        self.defaultBrokerTarget = defaultBrokerTarget
        self.jobId = jobId
        self.uploadGatekeeper = uploadGatekeeper
        self.uploadAuthTimeoutSeconds = max(0.05, uploadAuthTimeoutSeconds)

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LoopbackRoomProxyError.socketFailed(errno) }
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            throw LoopbackRoomProxyError.bindFailed(err)
        }
        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            _ = Darwin.close(fd)
            throw LoopbackRoomProxyError.listenFailed(err)
        }

        var actualAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actualAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &addrLen)
            }
        }
        let currentFlags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
        self.port = Int(UInt16(bigEndian: actualAddr.sin_port))
        self.listenFd = fd
        self.acceptQueue = DispatchQueue(label: "room-loopback-proxy-accept-\(self.port)")
        self.workerQueue = DispatchQueue(label: "room-loopback-proxy-work-\(self.port)", attributes: .concurrent)
        startAcceptLoop()
    }

    deinit {
        stop()
    }

    public func stop() {
        let (source, authTasksToCancel): (DispatchSourceRead?, [Task<Void, Never>]) = stateLock.withLock {
            if stopped { return (nil, []) }
            stopped = true
            let s = acceptSource
            acceptSource = nil
            let tasks = Array(activeAuthTasks.values)
            activeAuthTasks.removeAll()
            // Call `shutdown()` on BOTH client and upstream FDs while holding `stateLock`,
            // synchronized with each handler's `defer` which removes the FD under `stateLock`
            // BEFORE `Darwin.close(fd)`. This guarantees zero FD-reuse race (F16).
            for cfd in activeClientFds {
                _ = Darwin.shutdown(cfd, SHUT_RDWR)
            }
            for ufd in activeUpstreamFds {
                _ = Darwin.shutdown(ufd, SHUT_RDWR)
            }
            return (s, tasks)
        }
        // Cancel any in-flight upload approval waits so Stop/teardown returns immediately (F2 & F11).
        for task in authTasksToCancel {
            task.cancel()
        }
        // Cancel the DispatchSourceRead so its cancel handler closes `listenFd` on macOS
        // without relying on `shutdown()` unblocking a blocking `accept()` (which returns ENOTCONN).
        source?.cancel()
    }

    private func startAcceptLoop() {
        let fd = self.listenFd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.drainPendingAccepts()
        }
        source.setCancelHandler {
            _ = Darwin.close(fd)
        }
        stateLock.withLock {
            acceptSource = source
        }
        source.resume()
    }

    private func drainPendingAccepts() {
        while true {
            if stateLock.withLock({ stopped }) { break }
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(self.listenFd, sa, &clientLen)
                }
            }
            if clientFd < 0 {
                if errno == EINTR { continue }
                // EAGAIN / EWOULDBLOCK: no more pending connections right now.
                break
            }
            let shouldRejectPostStop: Bool = stateLock.withLock {
                if stopped { return true }
                _ = activeClientFds.insert(clientFd)
                return false
            }
            if shouldRejectPostStop {
                _ = Darwin.close(clientFd)
                break
            }
            _ = fcntl(clientFd, F_SETFD, FD_CLOEXEC)
            // Ensure client socket is blocking (it inherits O_NONBLOCK from listenFd on some BSDs).
            let cflags = fcntl(clientFd, F_GETFL)
            if cflags >= 0 && (cflags & O_NONBLOCK) != 0 {
                _ = fcntl(clientFd, F_SETFL, cflags & ~O_NONBLOCK)
            }
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            workerQueue.async { [weak self] in
                guard let self else {
                    _ = Darwin.close(clientFd)
                    return
                }
                self.handleClient(clientFd)
            }
        }
    }

    private static let uploadMethods: Set<String> = ["POST", "PUT", "PATCH", "DELETE"]

    private func handleClient(_ clientFd: Int32) {
        defer {
            stateLock.withLock { _ = activeClientFds.remove(clientFd) }
            _ = Darwin.close(clientFd)
        }
        guard let readReq = Self.readHTTPRequest(from: clientFd),
              let parsed = Self.parseHTTPRequestTarget(headerData: readReq.headerData, bodyOrTail: readReq.tailData) else {
            Self.writeAll(clientFd, Data("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        let upperMethod = parsed.method.uppercased()
        // Slice 4 & F2: Opaque CONNECT tunnels bypass per-upload inspection and are refused outright.
        if upperMethod == "CONNECT" {
            stateLock.withLock { _rejectedCount += 1 }
            Self.writeAll(clientFd, Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }

        // F3: Support local broker origin-form requests sent to `http://127.0.0.1:<sidecar.port>/...`
        // (e.g. `ANTHROPIC_BASE_URL` / `OPENAI_BASE_URL`) by mapping them to the verified `defaultBrokerTarget`.
        let target: RoomAllowedProxyTarget
        if parsed.isOriginForm,
           let broker = defaultBrokerTarget,
           Self.isNumericLoopbackHost(parsed.host),
           parsed.port == self.port {
            target = broker
        } else {
            target = RoomAllowedProxyTarget(host: parsed.host, port: parsed.port)
        }

        guard Self.isNumericLoopbackHost(target.host), strictAllowedTargets.contains(target) else {
            stateLock.withLock { _rejectedCount += 1 }
            Self.writeAll(clientFd, Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }

        // F2: Every mutating or body-carrying HTTP request MUST pass the single-use upload gatekeeper.
        // Fail closed (`403 Forbidden`) when no gatekeeper is configured or approval is denied/consumed.
        var claimedUpload: (decisionId: String, claimId: String)?
        let requiresUploadGate = Self.uploadMethods.contains(upperMethod) || !readReq.tailData.isEmpty
        if requiresUploadGate {
            guard let gatekeeper = uploadGatekeeper else {
                stateLock.withLock { _rejectedCount += 1 }
                Self.writeAll(clientFd, Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
                return
            }
            let uploadReq = RoomProxyUploadRequest(
                jobId: jobId,
                host: target.host,
                port: target.port,
                method: upperMethod,
                path: parsed.originPath
            )
            let auth = self.awaitUploadAuthorization(gatekeeper: gatekeeper, request: uploadReq)
            switch auth {
            case .approved(let decisionId, let claimId):
                claimedUpload = (decisionId, claimId)
            case .denied:
                stateLock.withLock { _rejectedCount += 1 }
                Self.writeAll(clientFd, Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
                return
            }
        }

        // F12: Track exact HTTP response outcome (`done` ONLY on 2xx, `failed` on non-2xx, `unknown` on incomplete).
        var uploadOutcome: RoomProxyUploadOutcome = .failed
        defer {
            if let claimedUpload, let gatekeeper = uploadGatekeeper {
                let finalOutcome = uploadOutcome
                Self.awaitUploadFinish(
                    gatekeeper: gatekeeper,
                    decisionId: claimedUpload.decisionId,
                    claimId: claimedUpload.claimId,
                    outcome: finalOutcome
                )
            }
        }

        guard let upstreamFd = Self.connectUpstreamLoopback(host: target.host, port: target.port) else {
            uploadOutcome = .failed
            Self.writeAll(clientFd, Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        let stoppedBeforeRegister: Bool = stateLock.withLock {
            if stopped { return true }
            _ = activeUpstreamFds.insert(upstreamFd)
            return false
        }
        if stoppedBeforeRegister {
            uploadOutcome = .failed
            _ = Darwin.close(upstreamFd)
            return
        }
        defer {
            stateLock.withLock { _ = activeUpstreamFds.remove(upstreamFd) }
            _ = Darwin.close(upstreamFd)
        }
        stateLock.withLock { _forwardedCount += 1 }

        // Rewrite absolute-form request target (`http://127.0.0.1:8080/path`) to origin-form (`/path`),
        // pin `Host:` to the strictly verified numeric loopback target, and force `Connection: close`.
        let rewritten = Self.rewriteProxyRequest(
            headerData: readReq.headerData,
            bodyData: readReq.tailData,
            originPath: parsed.originPath,
            canonicalHostHeader: Self.formatHostHeader(host: target.host, port: target.port)
        )
        Self.writeAll(upstreamFd, rewritten)
        var buf = [UInt8](repeating: 0, count: 16_384)
        var statusPrefix = Data()
        var parsedStatusCode: Int?
        var readErrored = false
        while true {
            let n = Darwin.read(upstreamFd, &buf, buf.count)
            if n > 0 {
                let chunk = Data(buf[0..<n])
                if parsedStatusCode == nil && statusPrefix.count < 1024 {
                    statusPrefix.append(chunk.prefix(1024 - statusPrefix.count))
                    parsedStatusCode = Self.parseHTTPResponseStatusCode(statusPrefix)
                }
                Self.writeAll(clientFd, chunk)
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                if n < 0 { readErrored = true }
                break
            }
        }
        // F12: Only HTTP 2xx with clean read EOF records `.done`; non-2xx HTTP status (401/403/500)
        // records `.failed`; incomplete/unparseable or interrupted reads record `.unknown`.
        if let code = parsedStatusCode {
            if !readErrored && (200..<300).contains(code) {
                uploadOutcome = .done
            } else if (200..<300).contains(code) {
                uploadOutcome = .unknown
            } else {
                uploadOutcome = .failed
            }
        } else {
            uploadOutcome = .unknown
        }
    }

    private static func parseHTTPResponseStatusCode(_ data: Data) -> Int? {
        guard let lineEnd = data.range(of: Data("\r\n".utf8)),
              let statusLine = String(data: data[..<lineEnd.lowerBound], encoding: .utf8) else {
            return nil
        }
        let parts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2,
              parts[0].uppercased().hasPrefix("HTTP/"),
              parts[1].count == 3,
              let code = Int(parts[1]),
              (100...599).contains(code) else {
            return nil
        }
        return code
    }

    /// Synchronized upload authorization wait eliminating timeout data races AND finishing any late
    /// single-use approval claim as `.failed` if it completes after timeout or proxy stop (F11).
    private func awaitUploadAuthorization(gatekeeper: any RoomProxyUploadGatekeeping,
                                          request: RoomProxyUploadRequest) -> RoomProxyUploadAuthorization {
        final class UploadAuthCoordinator: @unchecked Sendable {
            enum State {
                case pending
                case completed(RoomProxyUploadAuthorization)
                case timedOutOrStopped
            }
            private let lock = NSLock()
            private var state: State = .pending

            /// Returns `true` if the caller still owns this authorization; `false` if already timed out/stopped.
            func deliver(_ auth: RoomProxyUploadAuthorization) -> Bool {
                lock.withLock {
                    guard case .pending = state else { return false }
                    state = .completed(auth)
                    return true
                }
            }

            func resolveAfterWait() -> RoomProxyUploadAuthorization {
                lock.withLock {
                    switch state {
                    case .completed(let auth):
                        return auth
                    case .pending, .timedOutOrStopped:
                        state = .timedOutOrStopped
                        return .denied(reason: "upload-gate-timeout")
                    }
                }
            }
        }

        let coordinator = UploadAuthCoordinator()
        let sem = DispatchSemaphore(value: 0)
        let taskId = UUID()
        let task = Task.detached { [weak self] in
            defer {
                self?.stateLock.withLock { _ = self?.activeAuthTasks.removeValue(forKey: taskId) }
                sem.signal()
            }
            let auth = await gatekeeper.authorizeUpload(request)
            let accepted = coordinator.deliver(auth)
            if !accepted, case .approved(let decisionId, let claimId) = auth {
                // F11: Timeout/stop already denied the proxy request; finish the late claim immediately
                // so it is never left dangling or unaccounted for in the ledger.
                await gatekeeper.finishUpload(decisionId: decisionId, claimId: claimId, outcome: .failed)
            }
        }

        let alreadyStopped: Bool = stateLock.withLock {
            if stopped { return true }
            activeAuthTasks[taskId] = task
            return false
        }
        if alreadyStopped {
            task.cancel()
            _ = coordinator.resolveAfterWait()
            return .denied(reason: "proxy-stopped")
        }

        let waitResult = sem.wait(timeout: .now() + uploadAuthTimeoutSeconds)
        if waitResult == .timedOut {
            task.cancel()
        }
        stateLock.withLock { _ = activeAuthTasks.removeValue(forKey: taskId) }
        return coordinator.resolveAfterWait()
    }

    private static func awaitUploadFinish(gatekeeper: any RoomProxyUploadGatekeeping,
                                          decisionId: String,
                                          claimId: String,
                                          outcome: RoomProxyUploadOutcome) {
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            await gatekeeper.finishUpload(decisionId: decisionId, claimId: claimId, outcome: outcome)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 5)
    }

    private struct ReadHTTPRequest {
        let headerData: Data
        let tailData: Data
    }

    private struct ParsedTarget {
        let method: String
        let host: String
        let port: Int
        let originPath: String
        let isOriginForm: Bool
    }

    private static func readHTTPRequest(from fd: Int32) -> ReadHTTPRequest? {
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 8_192)
        let headerSep = Data("\r\n\r\n".utf8)
        var headerEnd: Int? = nil
        var isConnect = false
        var contentLength = 0

        while data.count < 512 * 1024 {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                data.append(contentsOf: buf[0..<n])
                if headerEnd == nil, let range = data.range(of: headerSep) {
                    headerEnd = range.upperBound
                    guard let headerText = String(data: data[..<range.lowerBound], encoding: .utf8) else {
                        return nil
                    }
                    let lines = headerText.components(separatedBy: "\r\n")
                    guard let firstLine = lines.first else { return nil }
                    isConnect = firstLine.uppercased().hasPrefix("CONNECT ")
                    var seenContentLength = false
                    for line in lines.dropFirst() {
                        let lower = line.lowercased()
                        // Reject Transfer-Encoding to eliminate CL/TE request smuggling.
                        if lower.hasPrefix("transfer-encoding:") {
                            return nil
                        }
                        if lower.hasPrefix("content-length:") {
                            if seenContentLength { return nil } // duplicate Content-Length refused
                            seenContentLength = true
                            let raw = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                            guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }), let parsedLen = Int(raw), parsedLen >= 0 else {
                                return nil
                            }
                            contentLength = parsedLen
                        }
                    }
                    if isConnect && contentLength > 0 {
                        return nil
                    }
                }
                if let end = headerEnd {
                    if isConnect {
                        return ReadHTTPRequest(headerData: Data(data[..<(end - 4)]), tailData: Data(data[end...]))
                    }
                    let bodyCount = data.count - end
                    if bodyCount > contentLength {
                        // Reject excess pipelined bytes past Content-Length.
                        return nil
                    }
                    if bodyCount == contentLength {
                        return ReadHTTPRequest(headerData: Data(data[..<(end - 4)]), tailData: Data(data[end...]))
                    }
                }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        if let end = headerEnd, !isConnect, (data.count - end) == contentLength {
            return ReadHTTPRequest(headerData: Data(data[..<(end - 4)]), tailData: Data(data[end...]))
        }
        return nil
    }

    private static func parseHostAndPort(_ authority: String, defaultPort: Int?) -> (host: String, port: Int)? {
        let trimmed = authority.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains("@") else { return nil }
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return nil }
            let ipv6Host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx]).lowercased()
            guard !ipv6Host.isEmpty else { return nil }
            let rest = trimmed[trimmed.index(after: closeIdx)...]
            if rest.isEmpty {
                guard let defaultPort else { return nil }
                return (ipv6Host, defaultPort)
            }
            guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()), (1...65535).contains(port) else {
                return nil
            }
            return (ipv6Host, port)
        }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 1 {
            guard let defaultPort else { return nil }
            return (String(parts[0]).lowercased(), defaultPort)
        }
        if parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port), !parts[0].isEmpty {
            return (String(parts[0]).lowercased(), port)
        }
        return nil
    }

    private static func formatHostHeader(host: String, port: Int) -> String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    private static func parseHTTPRequestTarget(headerData: Data, bodyOrTail: Data) -> ParsedTarget? {
        _ = bodyOrTail
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3 else { return nil }
        let method = String(parts[0])
        let rawTarget = String(parts[1])

        // Extract single Host header if present (reject duplicate Host headers).
        var hostHeaderValue: String?
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("host:") {
                if hostHeaderValue != nil { return nil }
                hostHeaderValue = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            }
        }

        if method.uppercased() == "CONNECT" {
            guard let hp = parseHostAndPort(rawTarget, defaultPort: nil) else { return nil }
            if let hh = hostHeaderValue {
                guard let parsedHost = parseHostAndPort(hh, defaultPort: hp.port),
                      parsedHost.host == hp.host && parsedHost.port == hp.port else {
                    return nil
                }
            }
            return ParsedTarget(method: method, host: hp.host, port: hp.port, originPath: "/", isOriginForm: false)
        }

        if rawTarget.lowercased().hasPrefix("http://") || rawTarget.lowercased().hasPrefix("https://"),
           let url = URL(string: rawTarget),
           let rawHost = url.host?.lowercased() {
            let cleanHost = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
                ? String(rawHost.dropFirst().dropLast())
                : rawHost
            let defaultPort = (url.scheme?.lowercased() == "https") ? 443 : 80
            let port = url.port ?? defaultPort
            if let hh = hostHeaderValue {
                guard let parsedHost = parseHostAndPort(hh, defaultPort: defaultPort),
                      parsedHost.host == cleanHost && parsedHost.port == port else {
                    return nil
                }
            }
            var originPath = url.path.isEmpty ? "/" : url.path
            if let query = url.query { originPath += "?\(query)" }
            return ParsedTarget(method: method, host: cleanHost, port: port, originPath: originPath, isOriginForm: false)
        }

        // Origin-form request: require a valid Host header and leading `/`.
        guard rawTarget.hasPrefix("/"),
              let hh = hostHeaderValue,
              let hp = parseHostAndPort(hh, defaultPort: 80) else {
            return nil
        }
        return ParsedTarget(method: method, host: hp.host, port: hp.port, originPath: rawTarget, isOriginForm: true)
    }

    private static func rewriteProxyRequest(headerData: Data,
                                            bodyData: Data,
                                            originPath: String,
                                            canonicalHostHeader: String) -> Data {
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return headerData + Data("\r\n\r\n".utf8) + bodyData
        }
        var lines = headerText.components(separatedBy: "\r\n")
        guard let first = lines.first else { return headerData + Data("\r\n\r\n".utf8) + bodyData }
        let parts = first.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 3 else { return headerData + Data("\r\n\r\n".utf8) + bodyData }
        lines[0] = "\(parts[0]) \(originPath) \(parts[2])"
        lines = lines.filter { line in
            let lower = line.lowercased()
            return !lower.hasPrefix("proxy-connection:")
                && !lower.hasPrefix("connection:")
                && !lower.hasPrefix("host:")
        }
        lines.insert("Host: \(canonicalHostHeader)", at: 1)
        lines.append("Connection: close")
        var out = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        out.append(bodyData)
        return out
    }

    /// Connects directly to a verified literal numeric loopback socket address (IPv4 `127.0.0.0/8` or IPv6 `::1`)
    /// with ZERO DNS resolution (`getaddrinfo` is never called), eliminating any off-Mac egress risk (F1).
    private static func connectUpstreamLoopback(host: String, port: Int) -> Int32? {
        guard isNumericLoopbackHost(host), (1...65535).contains(port) else { return nil }
        var addr4 = in_addr()
        if inet_pton(AF_INET, host, &addr4) == 1 {
            guard (UInt32(bigEndian: addr4.s_addr) & 0xff00_0000) == 0x7f00_0000 else { return nil }
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var noSigPipe: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var sa = sockaddr_in()
            sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_port = UInt16(port).bigEndian
            sa.sin_addr = addr4
            let connected = withUnsafePointer(to: &sa) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                    Darwin.connect(fd, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connected == 0 else {
                _ = Darwin.close(fd)
                return nil
            }
            return fd
        }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, host, &addr6) == 1 {
            let isLoopback6 = withUnsafeBytes(of: addr6) { bytes -> Bool in
                guard bytes.count == 16 else { return false }
                for i in 0..<15 where bytes[i] != 0 { return false }
                return bytes[15] == 1
            }
            guard isLoopback6 else { return nil }
            let fd = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var noSigPipe: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var sa6 = sockaddr_in6()
            sa6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sa6.sin6_family = sa_family_t(AF_INET6)
            sa6.sin6_port = UInt16(port).bigEndian
            sa6.sin6_addr = addr6
            let connected = withUnsafePointer(to: &sa6) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                    Darwin.connect(fd, raw, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
            guard connected == 0 else {
                _ = Darwin.close(fd)
                return nil
            }
            return fd
        }
        return nil
    }

    private static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}

// MARK: - RoomTurnCoordinator

public enum RoomTurnCoordinatorError: Error, Equatable, Sendable {
    case unsupportedNoHistoryLane(String)
    case localModelRunnerUnavailable
    case fencedLauncherUnavailable
    case proxySidecarFailed(String)
    /// F4: Another seat turn is already active in this room; refuse Retry before mutating helper state.
    case roomTurnBusy(String)
}

/// Native gate approval request surfaced when a fenced room seat hits an unapproved D5 provider host
/// or unconfirmed per-launch metered spend route (F3).
public enum RoomNativeGateRequest: Equatable, Sendable {
    case providerHost(providerId: String, host: String, jobId: String)
    case meteredSpend(providerId: String, chargeableRoute: String, jobId: String)
}

/// Coordinates per-room multi-seat turns across fenced CLI seats and local-only Ollama seats
/// (docs/plans/engine-join-rooms.md, Requirements #4 & #6).
///
/// Key invariants enforced here:
/// - **Atomic stored-revision & cross-process interrupt/remove:** `say` and `removeMember` submit
///   to `engine-helper` FIRST and stop any superseded local worker ONLY after `outcome: "ok"`.
/// - **Single-winner pre-dispatch claim:** `rooms.delivery.record(status: "sent", planRevision:, attempt:)`
///   runs BEFORE spawning any CLI or sending any Ollama HTTP request; workers launch ONLY when
///   `recorded == true`.
/// - **Strict read-only fenced isolation:** `writable: false`, fresh per-job `0700` scratch `workDir`
///   and ephemeral `0700` `toolHome` (wiped on teardown), isolated empty `0700` read-only dir when
///   `fencePlan.needsIsolatedReadOnlyDir == true`, verified no-history CLI flags, per-job loopback
///   proxy sidecar (`strictAllowedTargets`), and Slice 4's `FencedAgentLauncher` (D5 host approval,
///   separate in-memory metered spend consent, and `--rooms-dir` in `requiredProtectedStorePaths`).
/// - **Stop during active run OR pre-dispatch retry approval:** cancels local workers or pending
///   approvals, invalidates late approvals, and durably records `unknown` with `attempt` + `haltTurn: true`
///   so multi-seat rooms stay paused across relaunch.
/// - **Helper-restart vs. app-crash ownership:** tracks active local workers independently of
///   `engine-helper`'s PID and passes `activeDeliveryRequestIds` on helper-only restarts so live
///   supervised turns never become prematurely retryable.
public actor RoomTurnCoordinator {
    public struct ActiveDeliverySnapshot: Equatable, Sendable {
        public let roomId: String
        public let deliveryRequestId: String
        public let messageSeq: Int
        public let seat: String
        public let attempt: Int
        public let jobId: String
        public let transport: EngineHelperRoomSeatTransport
        public let isPendingRetryApproval: Bool
    }

    public struct RoomStopResult: Equatable, Sendable {
        public let hadActiveTurn: Bool
        public let localStopped: Bool
        public let saved: Bool

        public init(hadActiveTurn: Bool, localStopped: Bool, saved: Bool) {
            self.hadActiveTurn = hadActiveTurn
            self.localStopped = localStopped
            self.saved = saved
        }
    }

    private struct ActiveDelivery {
        let roomId: String
        let deliveryRequestId: String
        /// Fresh lowercase UUIDv4 per attempt for `OllamaAlias.name(forRunId:)` & retry-isolated cancellation.
        let localRunId: String
        let messageSeq: Int
        let seat: String
        let planRevision: Int
        let attempt: Int
        let jobId: String
        let transport: EngineHelperRoomSeatTransport
        let isRetry: Bool
        var isPendingRetryApproval: Bool
        var sentRecorded: Bool
        /// True when a local Stop tore down the worker (or prevented launch) and saving `unknown(haltTurn: true)`
        /// to the helper still needs confirmation; kept in `activeDeliveries` so repeating Stop retries saving it (F6/F7).
        var pendingHaltSave: Bool = false
    }

    /// Retained completed reply or non-halting failure awaiting helper commit after `rooms-busy` (F7).
    private struct PendingTerminalCommit {
        enum Payload {
            case delivered(body: String)
            case unknown(error: String, haltTurn: Bool)
        }
        let roomId: String
        let deliveryRequestId: String
        let messageSeq: Int
        let seat: String
        let attempt: Int
        let startStopEpoch: UInt64
        let startTeardownEpoch: UInt64
        var stopRequested: Bool = false
        let payload: Payload
    }

    private struct PendingFlushOutcome: Sendable {
        let flushed: Bool
        let haltSaved: Bool
    }

    private static let roomWorkerStdoutLimitBytes = 256 * 1024
    public static let defaultTurnTimeout: Duration = .seconds(120)
    public static let defaultPendingCommitRetrySchedule: [Duration] = [
        .milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30)
    ]

    private let helper: any RoomCoordinatorHelperBridging
    private let fencedLauncherProvider: @Sendable () async -> FencedAgentLauncher?
    private let localModelRunner: (any RoomLocalModelDispatching)?
    private var cliPolicy: RoomCLILanePolicy
    private let scratchParent: URL
    private var strictProxyTargets: [RoomAllowedProxyTarget]
    private var uploadGatekeeper: (any RoomProxyUploadGatekeeping)?
    private let nativeGateApprovalHandler: (@Sendable (RoomNativeGateRequest) async -> Bool)?
    private let turnTimeout: Duration
    private let retryApprovalGate: (@Sendable (EngineHelperRoomDeliveryPlan) async -> Bool)?
    private let workspaceCenter: NotificationCenter?
    private let pendingCommitRetrySchedule: [Duration]
    private let log: @Sendable (_ event: String, _ detail: String) -> Void

    private var activeDeliveries: [String: ActiveDelivery] = [:]
    /// Uncommitted terminal replies/failures retained across transient `rooms-busy` errors (F7).
    private var pendingTerminalCommits: [String: PendingTerminalCommit] = [:]
    private var inFlightFlushTasks: [String: Task<PendingFlushOutcome, Never>] = [:]
    private var pendingCommitFlushTask: Task<Void, Never>?
    private var pendingCommitRecoveryGen: UInt64 = 0
    private var roomTasks: [String: Task<Void, Never>] = [:]
    private var roomStopEpoch: [String: UInt64] = [:]
    /// Monotonic lifecycle counter bumped at the start of `tearDownAllWorkers` so any in-flight
    /// `say` or `retryDelivery` awaiting the helper never dispatches a worker after teardown (F5).
    private var teardownEpoch: UInt64 = 0
    private var haltedAttempts: Set<String> = []
    private var supersededAttempts: Set<String> = []
    private var invalidatedRetryApprovals: Set<String> = []
    /// Records whether a racing normal terminal write (`delivered` / non-halting `unknown`) that beat
    /// `stopRoomWithStatus` on the helper durably halted any returned `nextDeliveryPlan` (Codex PR #379 P1).
    private var terminalWriteStopHaltSaved: [String: Bool] = [:]
    private var sleepObserver: NSObjectProtocol?
    private var activeSidecars: [String: LoopbackRoomProxySidecar] = [:]
    /// In-flight native gate approval waits keyed by `jobId`, cancelled on Stop/teardown/supersede/timeout.
    private var activeGateTasks: [String: Task<Bool, Never>] = [:]

    public init(helper: any RoomCoordinatorHelperBridging,
                fencedLauncher: FencedAgentLauncher? = nil,
                fencedLauncherProvider: (@Sendable () async -> FencedAgentLauncher?)? = nil,
                localModelRunner: (any RoomLocalModelDispatching)? = nil,
                cliPolicy: RoomCLILanePolicy = RoomCLILanePolicy(),
                scratchParent: URL,
                strictProxyTargets: [RoomAllowedProxyTarget] = [],
                uploadGatekeeper: (any RoomProxyUploadGatekeeping)? = nil,
                nativeGateApprovalHandler: (@Sendable (RoomNativeGateRequest) async -> Bool)? = nil,
                turnTimeout: Duration = RoomTurnCoordinator.defaultTurnTimeout,
                retryApprovalGate: (@Sendable (EngineHelperRoomDeliveryPlan) async -> Bool)? = nil,
                workspaceCenter: NotificationCenter? = nil,
                pendingCommitRetrySchedule: [Duration] = RoomTurnCoordinator.defaultPendingCommitRetrySchedule,
                log: @escaping @Sendable (_ event: String, _ detail: String) -> Void = { _, _ in }) {
        self.helper = helper
        self.fencedLauncherProvider = fencedLauncherProvider ?? { fencedLauncher }
        self.localModelRunner = localModelRunner
        self.cliPolicy = cliPolicy
        self.scratchParent = scratchParent
        self.strictProxyTargets = strictProxyTargets
        self.uploadGatekeeper = uploadGatekeeper
        self.nativeGateApprovalHandler = nativeGateApprovalHandler
        self.turnTimeout = turnTimeout
        self.retryApprovalGate = retryApprovalGate
        self.workspaceCenter = workspaceCenter
        self.pendingCommitRetrySchedule = pendingCommitRetrySchedule
        self.log = log
    }

    deinit {
        pendingCommitFlushTask?.cancel()
    }

    /// Updates the verified no-history CLI lane policy for subsequent fenced room turns.
    public func configureCLI(policy: RoomCLILanePolicy) {
        self.cliPolicy = policy
    }

    /// Updates the strict allowed loopback proxy targets for subsequent proxied fenced room turns.
    public func configureStrictProxyTargets(_ targets: [RoomAllowedProxyTarget]) {
        self.strictProxyTargets = targets
    }

    /// Updates the single-use upload gatekeeper for subsequent proxied fenced room turns.
    public func configureUploadGatekeeper(_ gatekeeper: (any RoomProxyUploadGatekeeping)?) {
        self.uploadGatekeeper = gatekeeper
    }

    // MARK: Lifecycle Observers & Reconciliation

    public func startSleepObserver() {
        guard sleepObserver == nil, let workspaceCenter else { return }
        sleepObserver = workspaceCenter.addObserver(
            forName: PaidUsageEndSignals.willSleep,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.tearDownAllWorkers(reason: "system-sleep") }
        }
    }

    public func stopSleepObserver() {
        if let token = sleepObserver, let workspaceCenter {
            workspaceCenter.removeObserver(token)
            sleepObserver = nil
        }
    }

    /// Returns currently live delivery request IDs owned by this coordinator process
    /// (independent of `engine-helper`'s PID), including any retained uncommitted terminal replies (F7).
    public func activeDeliveryRequestIds() -> [String] {
        var ids = Set(activeDeliveries.values
            .filter { $0.sentRecorded && !$0.isPendingRetryApproval }
            .map(\.deliveryRequestId))
        for pending in pendingTerminalCommits.values {
            ids.insert(pending.deliveryRequestId)
        }
        return ids.sorted()
    }

    public func hasPendingTerminalCommit(in roomId: String) -> Bool {
        pendingTerminalCommits[roomId] != nil
    }

    /// Attempts to flush all retained uncommitted terminal replies/failures without re-running workers (F7).
    /// - Schedules any returned `nextDeliveryPlan` under the same Stop/supersession/teardown guards used by `runPlanLoop`.
    /// - When Stop was requested for the room while the reply was awaiting recovery, durably halts any returned
    ///   `nextDeliveryPlan` via `persistDurableHaltForUnstartedPlan` so remaining seats never stay stuck pending (Codex PR #379 P1).
    /// - Drops entries on permanent contract refusals (`invalid-transition`, `room-not-found`, etc.) while
    ///   retaining only transient busy/helper-disconnected failures (Proof Check Round 4 P2 #2).
    @discardableResult
    public func flushPendingTerminalCommits() async -> Int {
        var flushed = 0
        let roomIds = Array(pendingTerminalCommits.keys)
        for roomId in roomIds {
            let outcome = await flushPendingTerminalCommit(roomId: roomId)
            if outcome.flushed {
                flushed += 1
            }
        }
        return flushed
    }

    private func flushPendingTerminalCommit(roomId: String) async -> PendingFlushOutcome {
        if let existingTask = inFlightFlushTasks[roomId] {
            return await existingTask.value
        }
        guard let commit = pendingTerminalCommits[roomId] else {
            return PendingFlushOutcome(flushed: false, haltSaved: true)
        }
        let task = Task<PendingFlushOutcome, Never> {
            await self.performFlushPendingTerminalCommit(roomId: roomId, commit: commit)
        }
        inFlightFlushTasks[roomId] = task
        let outcome = await task.value
        if inFlightFlushTasks[roomId] == task {
            inFlightFlushTasks.removeValue(forKey: roomId)
        }
        return outcome
    }

    private func performFlushPendingTerminalCommit(roomId: String,
                                                   commit: PendingTerminalCommit) async -> PendingFlushOutcome {
        do {
            let reply: EngineHelperRoomDeliveryRecordReply
            let isHaltingUnknown: Bool
            switch commit.payload {
            case .delivered(let body):
                isHaltingUnknown = false
                reply = try await helper.recordRoomDeliveryDelivered(
                    roomId: commit.roomId,
                    deliveryRequestId: commit.deliveryRequestId,
                    messageSeq: commit.messageSeq,
                    seat: commit.seat,
                    body: body,
                    attempt: commit.attempt
                )
            case .unknown(let errorCode, let haltTurn):
                isHaltingUnknown = haltTurn
                reply = try await helper.recordRoomDeliveryUnknown(
                    roomId: commit.roomId,
                    deliveryRequestId: commit.deliveryRequestId,
                    messageSeq: commit.messageSeq,
                    seat: commit.seat,
                    attempt: commit.attempt,
                    error: errorCode,
                    haltTurn: haltTurn
                )
            }
            let latestPending = pendingTerminalCommits[roomId]
            let stopRequested = commit.stopRequested
                || (latestPending?.deliveryRequestId == commit.deliveryRequestId
                    && latestPending?.attempt == commit.attempt
                    && (latestPending?.stopRequested ?? false))
                || (roomStopEpoch[roomId] ?? 0) != commit.startStopEpoch
            if latestPending?.deliveryRequestId == commit.deliveryRequestId,
               latestPending?.attempt == commit.attempt {
                pendingTerminalCommits.removeValue(forKey: roomId)
            }
            if reply.recorded,
               activeDeliveries[roomId]?.deliveryRequestId == commit.deliveryRequestId,
               activeDeliveries[roomId]?.attempt == commit.attempt {
                // Retire the committed seat even if Stop had pinned `pendingHaltSave = true` during
                // dual `rooms-busy` contention, so the Stop-halt step below sees a clear room slot.
                activeDeliveries.removeValue(forKey: roomId)
            }

            let key = Self.attemptKey(deliveryRequestId: commit.deliveryRequestId, attempt: commit.attempt)
            guard !isHaltingUnknown, reply.recorded, let nextPlan = reply.nextDeliveryPlan else {
                if stopRequested && reply.recorded {
                    terminalWriteStopHaltSaved[key] = true
                }
                return PendingFlushOutcome(flushed: true, haltSaved: true)
            }

            // Codex PR #379 P1: If Stop was requested while this finished reply was awaiting recovery
            // (and the turn was not superseded by a newer owner message or torn down), durably halt
            // the returned next-seat plan instead of silently discarding it!
            if stopRequested {
                if !supersededAttempts.contains(key),
                   teardownEpoch == commit.startTeardownEpoch,
                   activeDeliveries[roomId] == nil {
                    let haltSaved = await persistDurableHaltForUnstartedPlan(nextPlan)
                    terminalWriteStopHaltSaved[key] = haltSaved
                    return PendingFlushOutcome(flushed: true, haltSaved: haltSaved)
                }
                terminalWriteStopHaltSaved[key] = true
                return PendingFlushOutcome(flushed: true, haltSaved: true)
            }

            if activeDeliveries[roomId] == nil,
               teardownEpoch == commit.startTeardownEpoch,
               !haltedAttempts.contains(key),
               !supersededAttempts.contains(key) {
                schedulePlanLoop(
                    nextPlan,
                    isRetry: false,
                    startStopEpoch: commit.startStopEpoch,
                    startTeardownEpoch: commit.startTeardownEpoch
                )
            }
            return PendingFlushOutcome(flushed: true, haltSaved: true)
        } catch {
            if !Self.isRetainableTransientCommitError(error),
               pendingTerminalCommits[roomId]?.deliveryRequestId == commit.deliveryRequestId,
               pendingTerminalCommits[roomId]?.attempt == commit.attempt {
                // Permanent contract refusal (e.g. already closed by another window/removal): drop stale entry.
                pendingTerminalCommits.removeValue(forKey: roomId)
            }
            return PendingFlushOutcome(flushed: false, haltSaved: false)
        }
    }

    private func retainPendingTerminalCommit(_ commit: PendingTerminalCommit) {
        pendingTerminalCommits[commit.roomId] = commit
        schedulePendingTerminalCommitRecovery()
    }

    private func hasAnyPendingTerminalCommit() -> Bool {
        !pendingTerminalCommits.isEmpty
    }

    private func clearRecoveryTaskIfMatching(_ gen: UInt64) {
        if pendingCommitRecoveryGen == gen {
            pendingCommitFlushTask = nil
        }
    }

    /// Bounded background recovery for retained terminal replies/failures so brief cross-window `rooms-busy`
    /// contention recovers automatically as soon as the lock clears without requiring a helper restart.
    private func schedulePendingTerminalCommitRecovery() {
        guard !pendingCommitRetrySchedule.isEmpty else { return }
        pendingCommitFlushTask?.cancel()
        pendingCommitRecoveryGen &+= 1
        let gen = pendingCommitRecoveryGen
        let schedule = self.pendingCommitRetrySchedule
        pendingCommitFlushTask = Task { [weak self] in
            for delay in schedule {
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return }
                guard let self else { return }
                _ = await self.flushPendingTerminalCommits()
                if await !self.hasAnyPendingTerminalCommit() {
                    break
                }
            }
            await self?.clearRecoveryTaskIfMatching(gen)
        }
    }

    private static func isRetainableTransientCommitError(_ error: Error) -> Bool {
        if let v4Err = error as? EngineHelperV4Error {
            switch v4Err {
            case .refused(let reason, _):
                return reason == "rooms-busy"
            case .helper(let helperErr):
                return isRetainableTransientCommitError(helperErr)
            case .undoConflict:
                return false
            }
        }
        if let helperErr = error as? EngineHelperError {
            switch helperErr {
            case .refused(let reason):
                return reason == "rooms-busy"
            case .notRunning, .stopped, .stuck:
                return true
            case .badReply:
                return false
            }
        }
        return false
    }

    public func activeDelivery(in roomId: String) -> ActiveDeliverySnapshot? {
        guard let active = activeDeliveries[roomId] else { return nil }
        return ActiveDeliverySnapshot(
            roomId: active.roomId,
            deliveryRequestId: active.deliveryRequestId,
            messageSeq: active.messageSeq,
            seat: active.seat,
            attempt: active.attempt,
            jobId: active.jobId,
            transport: active.transport,
            isPendingRetryApproval: active.isPendingRetryApproval
        )
    }

    /// Reconciles dangling room deliveries without ever auto-resending.
    /// - On fresh app startup (`isHelperRestart == false`): passes `nil` so crashed prior-app
    ///   deliveries become `unknown` (preserving any other live process's lease).
    /// - On helper-only restart (`isHelperRestart == true`): passes `activeDeliveryRequestIds()`
    ///   so supervised workers still running in this process remain active and non-retryable,
    ///   and flushes any retained uncommitted terminal replies (F7).
    @discardableResult
    public func reconcileOnHelperStart(roomId: String? = nil,
                                       isHelperRestart: Bool = false) async throws -> EngineHelperRoomResumeReply {
        let liveIds: [String]? = isHelperRestart ? activeDeliveryRequestIds() : nil
        let reply = try await helper.resumeRooms(roomId: roomId, activeDeliveryRequestIds: liveIds)
        if isHelperRestart {
            _ = await flushPendingTerminalCommits()
        }
        return reply
    }

    /// Awaits completion of any in-flight turn loop in `roomId` (primarily for deterministic tests).
    public func waitForRoomIdle(_ roomId: String) async {
        while let task = roomTasks[roomId] {
            await task.value
            if roomTasks[roomId] == task { break }
        }
    }

    // MARK: Owner Commands (Atomic Stored-Revision & Cross-Process Safe)

    /// Submits an owner message against `expectedRevision` FIRST.
    /// Only if `engine-helper` returns `outcome: "ok"` (and neither teardown nor Stop occurred meanwhile, F5)
    /// does this coordinator stop a superseded local worker in `roomId` and begin executing `reply.nextDeliveryPlan`.
    public func say(roomId: String, body: String, expectedRevision: Int) async throws -> EngineHelperRoomSayReply {
        let startTeardownEpoch = teardownEpoch
        let startStopEpoch = roomStopEpoch[roomId] ?? 0
        let reply = try await helper.sayInRoom(roomId: roomId, body: body, expectedRevision: expectedRevision)
        // `outcome: "ok"` confirmed! Stop any local superseded worker in this room before starting the next plan,
        // and mark any retained pending commit as superseded so flushing it never schedules an obsolete seat.
        if let pending = pendingTerminalCommits[roomId] {
            supersededAttempts.insert(Self.attemptKey(deliveryRequestId: pending.deliveryRequestId, attempt: pending.attempt))
        }
        if let existing = activeDeliveries[roomId] {
            await cancelSupersededLocalDelivery(existing)
        }
        guard teardownEpoch == startTeardownEpoch else {
            // Window closed / locked / sleep / quit happened while `say` was in flight (F5): do not dispatch.
            return reply
        }
        if (roomStopEpoch[roomId] ?? 0) != startStopEpoch {
            // F5: Owner pressed Stop while `say` was awaiting the helper -> durably halt the accepted turn without launching!
            if let plan = reply.nextDeliveryPlan {
                _ = await persistDurableHaltForUnstartedPlan(plan)
            }
            return reply
        }
        if let nextPlan = reply.nextDeliveryPlan {
            schedulePlanLoop(nextPlan, isRetry: false, startStopEpoch: startStopEpoch, startTeardownEpoch: startTeardownEpoch)
        }
        return reply
    }

    /// Removes a seat against `expectedRevision` FIRST.
    /// Only if `engine-helper` returns `outcome: "ok"` does this coordinator stop an active local
    /// worker belonging to the removed seat (matching the helper's normalized lowercase seat name & roster, F14).
    public func removeMember(roomId: String,
                             expectedRevision: Int,
                             name: String) async throws -> EngineHelperRoomMemberRemoveReply {
        let reply = try await helper.removeRoomMember(roomId: roomId, expectedRevision: expectedRevision, name: name)
        let normalizedTarget = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let existing = activeDeliveries[roomId] {
            let activeSeatNorm = existing.seat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let stillInRoster = reply.members.contains {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == activeSeatNorm
            }
            if activeSeatNorm == normalizedTarget || !stillInRoster {
                await cancelSupersededLocalDelivery(existing)
            }
        }
        return reply
    }

    /// Snapshots per-room stop and teardown epochs BEFORE a native authority call (such as
    /// `decideRoomSubthread`) so a lock, window close, sleep, quit, or Stop arriving while that
    /// call is in flight prevents dispatching a stale worker turn afterwards.
    public func captureDispatchEpochs(for roomId: String) -> (stopEpoch: UInt64, teardownEpoch: UInt64) {
        (roomStopEpoch[roomId] ?? 0, teardownEpoch)
    }

    /// Schedules a helper-planned delivery returned outside `say`/`retryDelivery` (e.g. immediately
    /// after native AppKit subthread `confirm`/`correct` returns `nextDeliveryPlan`), honoring
    /// pre-captured teardown/Stop epochs and active/flushing turn state.
    @discardableResult
    public func dispatchPlannedDelivery(_ plan: EngineHelperRoomDeliveryPlan,
                                        startStopEpoch: UInt64,
                                        startTeardownEpoch: UInt64) async -> Bool {
        if teardownEpoch != startTeardownEpoch {
            return false
        }
        if (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch {
            _ = await persistDurableHaltForUnstartedPlan(plan)
            return false
        }
        guard activeDeliveries[plan.roomId] == nil,
              pendingTerminalCommits[plan.roomId] == nil,
              inFlightFlushTasks[plan.roomId] == nil else {
            return false
        }
        schedulePlanLoop(plan, isRetry: false, startStopEpoch: startStopEpoch, startTeardownEpoch: startTeardownEpoch)
        return true
    }

    /// Requests an explicit owner retry of an interrupted delivery (`rooms.delivery.retry`).
    /// F4: Refuses BEFORE mutating helper state if another participant turn is already active in `roomId`.
    /// F5: Honors both teardown and Stop arriving while awaiting `helper.retryRoomDelivery`.
    public func retryDelivery(roomId: String,
                              deliveryRequestId: String,
                              expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply {
        if activeDeliveries[roomId] != nil {
            throw RoomTurnCoordinatorError.roomTurnBusy(roomId)
        }
        let startTeardownEpoch = teardownEpoch
        let startStopEpoch = roomStopEpoch[roomId] ?? 0
        let reply = try await helper.retryRoomDelivery(
            roomId: roomId,
            deliveryRequestId: deliveryRequestId,
            expectedRevision: expectedRevision
        )
        let stoppedDuringRetry = (roomStopEpoch[roomId] ?? 0) != startStopEpoch
        let tornDownDuringRetry = teardownEpoch != startTeardownEpoch
        if stoppedDuringRetry || tornDownDuringRetry {
            let isOwnerStop = stoppedDuringRetry && !tornDownDuringRetry
            let plan = reply.nextDeliveryPlan
            let saved = (try? await helper.recordRoomDeliveryUnknown(
                roomId: plan.roomId,
                deliveryRequestId: plan.deliveryRequestId,
                messageSeq: plan.messageSeq,
                seat: plan.seat,
                attempt: plan.attempt,
                error: isOwnerStop ? "stopped-by-owner" : "interrupted-by-teardown",
                haltTurn: isOwnerStop
            ))?.recorded ?? false
            if isOwnerStop && !saved {
                activeDeliveries[roomId] = ActiveDelivery(
                    roomId: plan.roomId,
                    deliveryRequestId: plan.deliveryRequestId,
                    localRunId: UUID().uuidString.lowercased(),
                    messageSeq: plan.messageSeq,
                    seat: plan.seat,
                    planRevision: plan.roomRevision,
                    attempt: plan.attempt,
                    jobId: plan.jobId,
                    transport: plan.fencePlan.transport,
                    isRetry: true,
                    isPendingRetryApproval: false,
                    sentRecorded: false,
                    pendingHaltSave: true
                )
            }
            return reply
        }
        if activeDeliveries[roomId] != nil {
            // Another turn became active while `retryRoomDelivery` was in flight: close the accepted retry cleanly.
            let plan = reply.nextDeliveryPlan
            _ = try? await helper.recordRoomDeliveryUnknown(
                roomId: plan.roomId,
                deliveryRequestId: plan.deliveryRequestId,
                messageSeq: plan.messageSeq,
                seat: plan.seat,
                attempt: plan.attempt,
                error: "superseded-by-active-turn",
                haltTurn: false
            )
            throw RoomTurnCoordinatorError.roomTurnBusy(roomId)
        }
        schedulePlanLoop(reply.nextDeliveryPlan, isRetry: true, startStopEpoch: startStopEpoch, startTeardownEpoch: startTeardownEpoch)
        return reply
    }

    /// Stops an active turn OR a queued/pre-dispatch retry waiting on approval in `roomId`,
    /// tearing down the local worker/proxy and durably recording `unknown` with `haltTurn: true`
    /// so any remaining addressed seats stay paused across relaunch.
    /// Returns `true` ONLY when an active turn was stopped AND its durable halt was confirmed saved (F6/F7).
    @discardableResult
    public func stopRoom(_ roomId: String) async -> Bool {
        let result = await stopRoomWithStatus(roomId)
        return result.hadActiveTurn && result.saved
    }

    /// Detailed Stop outcome distinguishing local worker teardown from durable helper confirmation (F6/F7).
    /// Even when Stop wins before `recordRoomDeliverySent` begins, durably persists `halted` via
    /// `sent -> unknown(haltTurn: true)` without dispatching a worker, and preserves `pendingHaltSave = true`
    /// whenever saving fails so repeating Stop retries saving the halt.
    public func stopRoomWithStatus(_ roomId: String) async -> RoomStopResult {
        roomStopEpoch[roomId] = (roomStopEpoch[roomId] ?? 0) &+ 1
        guard let active = activeDeliveries[roomId] else {
            // Codex PR #379 P1: A finished seat reply retained after `rooms-busy` still owns an
            // unpersisted multi-seat turn. Mark stopRequested, attempt to flush and durably halt
            // any returned next-seat plan immediately, and return `saved: false` while retained
            // so either background recovery or repeating Stop finishes saving the durable halt!
            if pendingTerminalCommits[roomId] != nil || inFlightFlushTasks[roomId] != nil {
                pendingTerminalCommits[roomId]?.stopRequested = true
                let outcome = await flushPendingTerminalCommit(roomId: roomId)
                if outcome.flushed && outcome.haltSaved {
                    return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: true)
                }
                return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: false)
            }
            return RoomStopResult(hadActiveTurn: false, localStopped: false, saved: true)
        }
        let key = Self.attemptKey(deliveryRequestId: active.deliveryRequestId, attempt: active.attempt)
        haltedAttempts.insert(key)
        if active.isPendingRetryApproval {
            invalidatedRetryApprovals.insert(active.deliveryRequestId)
        }
        // Always mark `pendingHaltSave = true` BEFORE stopping the local worker or awaiting `roomTasks`
        // so `runPlanLoop` waking on `.stopped` cannot clear `activeDeliveries[roomId]` before the halt is saved (F6/F7).
        activeDeliveries[roomId]?.pendingHaltSave = true

        // Cancel any in-flight native gate approval wait, local worker, and proxy sidecar immediately.
        activeGateTasks.removeValue(forKey: active.jobId)?.cancel()
        if !active.isPendingRetryApproval {
            await stopLocalExecution(for: active)
        }
        activeSidecars.removeValue(forKey: active.jobId)?.stop()

        let alreadySentOrRetry = active.sentRecorded || active.isPendingRetryApproval || active.isRetry
        if alreadySentOrRetry {
            return await persistUnknownHalt(for: active, roomId: roomId)
        }

        // F6: Delivery was newly queued (not yet `sentRecorded`). Wait for `roomTasks[roomId]` to settle
        // (either it exited before calling `sent`, OR it called `sent` and saved `unknown(haltTurn: true)`).
        if let task = roomTasks[roomId] {
            await task.value
        }
        // Check if `runPlanLoop` already saved the halt (removed `activeDeliveries` or cleared `pendingHaltSave`)
        // vs exited BEFORE calling `recordRoomDeliverySent` (still `sentRecorded == false`).
        if let current = activeDeliveries[roomId],
           current.deliveryRequestId == active.deliveryRequestId,
           current.attempt == active.attempt {
            if current.sentRecorded {
                // `runPlanLoop` sent it and failed to save `unknown(haltTurn: true)` -> retry saving `unknown` now.
                return await persistUnknownHalt(for: current, roomId: roomId)
            }
            // `runPlanLoop` exited BEFORE `recordRoomDeliverySent`! Durably persist the halt on the helper
            // by transitioning `none -> sent -> unknown(haltTurn: true)` with ZERO worker launch (F6)!
            do {
                let sentReply = try await helper.recordRoomDeliverySent(
                    roomId: current.roomId,
                    deliveryRequestId: current.deliveryRequestId,
                    messageSeq: current.messageSeq,
                    seat: current.seat,
                    planRevision: current.planRevision,
                    attempt: current.attempt
                )
                if sentReply.recorded {
                    var sentActive = current
                    sentActive.sentRecorded = true
                    activeDeliveries[roomId] = sentActive
                    return await persistUnknownHalt(for: sentActive, roomId: roomId)
                }
                // Another process already claimed/closed it: cannot confirm our halt saved.
                activeDeliveries.removeValue(forKey: roomId)
                return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: false)
            } catch {
                // Keep `pendingHaltSave = true` so repeating Stop retries once helper/store recovers.
                return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: false)
            }
        }
        return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: true)
    }

    private func persistUnknownHalt(for active: ActiveDelivery, roomId: String) async -> RoomStopResult {
        let key = Self.attemptKey(deliveryRequestId: active.deliveryRequestId, attempt: active.attempt)
        do {
            let reply = try await helper.recordRoomDeliveryUnknown(
                roomId: active.roomId,
                deliveryRequestId: active.deliveryRequestId,
                messageSeq: active.messageSeq,
                seat: active.seat,
                attempt: active.attempt,
                error: "stopped-by-owner",
                haltTurn: true
            )
            if activeDeliveries[roomId]?.deliveryRequestId == active.deliveryRequestId,
               activeDeliveries[roomId]?.attempt == active.attempt {
                activeDeliveries.removeValue(forKey: roomId)
            }
            if reply.recorded {
                return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: true)
            }
            // If `delivered`/`unknown` beat Stop on the helper and returned `recorded: false`, wait for
            // any racing terminal write or background flush to finish durably halting `nextDeliveryPlan`.
            if let task = roomTasks[roomId] {
                await task.value
            }
            if let flushTask = inFlightFlushTasks[roomId] {
                _ = await flushTask.value
            }
            let racingSaved = terminalWriteStopHaltSaved.removeValue(forKey: key) ?? false
            return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: racingSaved)
        } catch {
            if !Self.isRetainableTransientCommitError(error) {
                // Codex PR #379 P1: Permanent refusal (e.g. `invalid-transition` because `delivered` or
                // non-halting `unknown` committed first on the helper). Retire the dead seat instead of
                // pinning it for unrecoverable retries, and wait for any racing terminal write or
                // background flush to finish durably halting any returned `nextDeliveryPlan`.
                if activeDeliveries[roomId]?.deliveryRequestId == active.deliveryRequestId,
                   activeDeliveries[roomId]?.attempt == active.attempt {
                    activeDeliveries.removeValue(forKey: roomId)
                }
                if let task = roomTasks[roomId] {
                    await task.value
                }
                if let flushTask = inFlightFlushTasks[roomId] {
                    _ = await flushTask.value
                }
                let racingSaved = terminalWriteStopHaltSaved.removeValue(forKey: key) ?? false
                return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: racingSaved)
            }
            if terminalWriteStopHaltSaved[key] == nil {
                var preserved = activeDeliveries[roomId] ?? active
                preserved.pendingHaltSave = true
                if preserved.deliveryRequestId == active.deliveryRequestId,
                   preserved.attempt == active.attempt {
                    activeDeliveries[roomId] = preserved
                }
            }
            return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: false)
        }
    }

    private func persistDurableHaltForUnstartedPlan(_ plan: EngineHelperRoomDeliveryPlan) async -> Bool {
        var sentWasRecorded = false
        do {
            let sentReply = try await helper.recordRoomDeliverySent(
                roomId: plan.roomId,
                deliveryRequestId: plan.deliveryRequestId,
                messageSeq: plan.messageSeq,
                seat: plan.seat,
                planRevision: plan.roomRevision,
                attempt: plan.attempt
            )
            guard sentReply.recorded else { return false }
            sentWasRecorded = true
            let unknownReply = try await helper.recordRoomDeliveryUnknown(
                roomId: plan.roomId,
                deliveryRequestId: plan.deliveryRequestId,
                messageSeq: plan.messageSeq,
                seat: plan.seat,
                attempt: plan.attempt,
                error: "stopped-by-owner",
                haltTurn: true
            )
            if !unknownReply.recorded {
                activeDeliveries[plan.roomId] = ActiveDelivery(
                    roomId: plan.roomId,
                    deliveryRequestId: plan.deliveryRequestId,
                    localRunId: UUID().uuidString.lowercased(),
                    messageSeq: plan.messageSeq,
                    seat: plan.seat,
                    planRevision: plan.roomRevision,
                    attempt: plan.attempt,
                    jobId: plan.jobId,
                    transport: plan.fencePlan.transport,
                    isRetry: false,
                    isPendingRetryApproval: false,
                    sentRecorded: true,
                    pendingHaltSave: true
                )
            }
            return unknownReply.recorded
        } catch {
            // Proof Check Round 4 P1 #3: Preserve exact `sentWasRecorded` so repeating Stop after a
            // post-`sent` `unknown` failure skips re-sending `sent` and calls `unknown(haltTurn: true)` directly.
            activeDeliveries[plan.roomId] = ActiveDelivery(
                roomId: plan.roomId,
                deliveryRequestId: plan.deliveryRequestId,
                localRunId: UUID().uuidString.lowercased(),
                messageSeq: plan.messageSeq,
                seat: plan.seat,
                planRevision: plan.roomRevision,
                attempt: plan.attempt,
                jobId: plan.jobId,
                transport: plan.fencePlan.transport,
                isRetry: false,
                isPendingRetryApproval: false,
                sentRecorded: sentWasRecorded,
                pendingHaltSave: true
            )
            return false
        }
    }

    /// Tears down all active workers and pending retry approvals across every room
    /// (called on window close, `NSWorkspace.willSleepNotification`, and app quit).
    /// F8: Signals cancellation and closes every proxy across ALL rooms FIRST in parallel,
    /// before waiting for ANY room's helper write to complete.
    public func tearDownAllWorkers(reason: String = "app-shutdown") async {
        teardownEpoch &+= 1
        pendingCommitFlushTask?.cancel()
        pendingCommitFlushTask = nil
        let snapshot = Array(activeDeliveries.values)

        // Phase 1: Immediately invalidate epochs, halt attempts, cancel gate waits, and close ALL proxy sidecars synchronously.
        for active in snapshot {
            roomStopEpoch[active.roomId] = (roomStopEpoch[active.roomId] ?? 0) &+ 1
            let key = Self.attemptKey(deliveryRequestId: active.deliveryRequestId, attempt: active.attempt)
            haltedAttempts.insert(key)
            if active.isPendingRetryApproval {
                invalidatedRetryApprovals.insert(active.deliveryRequestId)
            }
            activeGateTasks.removeValue(forKey: active.jobId)?.cancel()
            activeSidecars.removeValue(forKey: active.jobId)?.stop()
        }
        for (_, gateTask) in activeGateTasks {
            gateTask.cancel()
        }
        activeGateTasks.removeAll()

        // Phase 2: Signal cancellation to EVERY running worker & Ollama turn in parallel (never serialized behind helper I/O!).
        let launcher = await fencedLauncherProvider()
        let runner = self.localModelRunner
        await withTaskGroup(of: Void.self) { group in
            for active in snapshot where !active.isPendingRetryApproval {
                switch active.transport {
                case .fencedCLI:
                    if let launcher {
                        let jobId = active.jobId
                        group.addTask { _ = await launcher.cancelJob(jobId: jobId) }
                    }
                case .localOllama:
                    if let runner {
                        let runId = active.localRunId
                        group.addTask { await runner.cancel(runId: runId) }
                    }
                }
            }
            if let runner {
                group.addTask { await runner.cancelAll() }
            }
        }

        // Phase 3: Best-effort flush of any retained replies before exit (teardownEpoch already bumped so
        // no new seat will be scheduled), and persist terminal `unknown` outcomes for captured attempts.
        _ = await flushPendingTerminalCommits()
        for active in snapshot {
            if active.sentRecorded || active.isPendingRetryApproval || active.isRetry || active.pendingHaltSave {
                _ = try? await helper.recordRoomDeliveryUnknown(
                    roomId: active.roomId,
                    deliveryRequestId: active.deliveryRequestId,
                    messageSeq: active.messageSeq,
                    seat: active.seat,
                    attempt: active.attempt,
                    error: reason,
                    haltTurn: active.pendingHaltSave
                )
            }
            activeDeliveries.removeValue(forKey: active.roomId)
        }
    }

    // MARK: Turn Execution Loop

    private func schedulePlanLoop(_ plan: EngineHelperRoomDeliveryPlan,
                                  isRetry: Bool,
                                  startStopEpoch: UInt64,
                                  startTeardownEpoch: UInt64) {
        let roomId = plan.roomId
        let localRunId = UUID().uuidString.lowercased()
        // Synchronously register the queued delivery BEFORE returning from `say`/`retryDelivery`
        // so an immediate `stopRoom(roomId)` always sees it and never misses the turn.
        activeDeliveries[roomId] = ActiveDelivery(
            roomId: plan.roomId,
            deliveryRequestId: plan.deliveryRequestId,
            localRunId: localRunId,
            messageSeq: plan.messageSeq,
            seat: plan.seat,
            planRevision: plan.roomRevision,
            attempt: plan.attempt,
            jobId: plan.jobId,
            transport: plan.fencePlan.transport,
            isRetry: isRetry,
            isPendingRetryApproval: isRetry && retryApprovalGate != nil,
            sentRecorded: false
        )
        let previousTask = roomTasks[roomId]
        let task = Task { [weak self] in
            await previousTask?.value
            await self?.runPlanLoop(
                initialPlan: plan,
                initialLocalRunId: localRunId,
                isRetry: isRetry,
                startStopEpoch: startStopEpoch,
                startTeardownEpoch: startTeardownEpoch
            )
        }
        roomTasks[roomId] = task
    }

    private func runPlanLoop(initialPlan: EngineHelperRoomDeliveryPlan,
                             initialLocalRunId: String,
                             isRetry: Bool,
                             startStopEpoch: UInt64,
                             startTeardownEpoch: UInt64) async {
        var currentPlan: EngineHelperRoomDeliveryPlan? = initialPlan
        var currentLocalRunId = initialLocalRunId
        var currentIsRetry = isRetry

        while let plan = currentPlan {
            let key = Self.attemptKey(deliveryRequestId: plan.deliveryRequestId, attempt: plan.attempt)
            if haltedAttempts.contains(key)
                || supersededAttempts.contains(key)
                || (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                || teardownEpoch != startTeardownEpoch {
                clearActiveIfMatching(plan)
                break
            }

            let active = ActiveDelivery(
                roomId: plan.roomId,
                deliveryRequestId: plan.deliveryRequestId,
                localRunId: currentLocalRunId,
                messageSeq: plan.messageSeq,
                seat: plan.seat,
                planRevision: plan.roomRevision,
                attempt: plan.attempt,
                jobId: plan.jobId,
                transport: plan.fencePlan.transport,
                isRetry: currentIsRetry,
                isPendingRetryApproval: currentIsRetry && retryApprovalGate != nil,
                sentRecorded: false
            )
            activeDeliveries[plan.roomId] = active

            // 1. Optional pre-dispatch retry approval gate (supports Stop during `retry-pending`,
            //    invalidating any late approval so it can never claim `"sent"` or launch a worker).
            if currentIsRetry, let gate = retryApprovalGate {
                let approved = await gate(plan)
                if invalidatedRetryApprovals.remove(plan.deliveryRequestId) != nil
                    || haltedAttempts.contains(key)
                    || supersededAttempts.contains(key)
                    || (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                    || teardownEpoch != startTeardownEpoch {
                    clearActiveIfMatching(plan)
                    break
                }
                if !approved {
                    _ = try? await helper.recordRoomDeliveryUnknown(
                        roomId: plan.roomId,
                        deliveryRequestId: plan.deliveryRequestId,
                        messageSeq: plan.messageSeq,
                        seat: plan.seat,
                        attempt: plan.attempt,
                        error: "approval-denied",
                        haltTurn: false
                    )
                    clearActiveIfMatching(plan)
                    break
                }
                activeDeliveries[plan.roomId]?.isPendingRetryApproval = false
            }

            // 2. Single-winner pre-dispatch claim: `rooms.delivery.record(status: "sent", planRevision:, attempt:)`.
            //    Launch a worker or send an Ollama request ONLY when `recorded == true`.
            let claimReply: EngineHelperRoomDeliveryRecordReply
            do {
                claimReply = try await helper.recordRoomDeliverySent(
                    roomId: plan.roomId,
                    deliveryRequestId: plan.deliveryRequestId,
                    messageSeq: plan.messageSeq,
                    seat: plan.seat,
                    planRevision: plan.roomRevision,
                    attempt: plan.attempt
                )
            } catch {
                // F13: Fixed category only; never write roomId or seat names into the plain-text run log.
                log("rooms.delivery.sent-refused", "reason=helper-error")
                clearActiveIfMatching(plan)
                break
            }
            guard claimReply.recorded else {
                // F13: Fixed category only; never write roomId or seat names into the plain-text run log.
                log("rooms.delivery.not-recorded", "reason=already-claimed")
                clearActiveIfMatching(plan)
                break
            }
            if activeDeliveries[plan.roomId]?.deliveryRequestId == plan.deliveryRequestId,
               activeDeliveries[plan.roomId]?.attempt == plan.attempt {
                activeDeliveries[plan.roomId]?.sentRecorded = true
            }

            // Close the in-flight `sent` stop/teardown race: if Stop or teardown arrived while
            // `recordRoomDeliverySent` was suspended, durably close the newly recorded `"sent"` now!
            let stoppedDuringSent = haltedAttempts.contains(key) || (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
            let tornDownDuringSent = teardownEpoch != startTeardownEpoch
            if stoppedDuringSent || tornDownDuringSent {
                let isOwnerStop = stoppedDuringSent && !tornDownDuringSent
                do {
                    let unknownReply = try await helper.recordRoomDeliveryUnknown(
                        roomId: plan.roomId,
                        deliveryRequestId: plan.deliveryRequestId,
                        messageSeq: plan.messageSeq,
                        seat: plan.seat,
                        attempt: plan.attempt,
                        error: isOwnerStop ? "stopped-by-owner" : "interrupted-by-teardown",
                        haltTurn: isOwnerStop
                    )
                    if isOwnerStop && !unknownReply.recorded {
                        if activeDeliveries[plan.roomId]?.deliveryRequestId == plan.deliveryRequestId,
                           activeDeliveries[plan.roomId]?.attempt == plan.attempt {
                            activeDeliveries[plan.roomId]?.pendingHaltSave = true
                        }
                    } else {
                        // Halt confirmed saved! Clear `pendingHaltSave` before clearing `activeDeliveries`.
                        if activeDeliveries[plan.roomId]?.deliveryRequestId == plan.deliveryRequestId,
                           activeDeliveries[plan.roomId]?.attempt == plan.attempt {
                            activeDeliveries.removeValue(forKey: plan.roomId)
                        }
                    }
                } catch {
                    if isOwnerStop {
                        if activeDeliveries[plan.roomId]?.deliveryRequestId == plan.deliveryRequestId,
                           activeDeliveries[plan.roomId]?.attempt == plan.attempt {
                            activeDeliveries[plan.roomId]?.pendingHaltSave = true
                        }
                    } else {
                        clearActiveIfMatching(plan)
                    }
                }
                break
            }
            if supersededAttempts.contains(key) {
                clearActiveIfMatching(plan)
                break
            }

            // 3. Execute seat turn on the authorized transport (`fenced-cli` or `local-ollama`).
            let outcome = await executePlan(plan, localRunId: currentLocalRunId)

            // 4. If Stop, teardown, or an atomic interrupting `say`/`removeMember` already closed this attempt,
            //    do NOT overwrite its terminal status and do NOT advance to `nextDeliveryPlan`.
            if haltedAttempts.contains(key)
                || supersededAttempts.contains(key)
                || (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                || teardownEpoch != startTeardownEpoch {
                clearActiveIfMatching(plan)
                break
            }

            func isTransientBusyError(_ error: Error) -> Bool {
                if let v4Err = error as? EngineHelperV4Error,
                   case .refused(let reason, _) = v4Err,
                   reason == "rooms-busy" {
                    return true
                }
                if let helperErr = error as? EngineHelperError,
                   case .refused(let reason) = helperErr,
                   reason == "rooms-busy" {
                    return true
                }
                return false
            }

            func retireCommittedActiveSeat() {
                if activeDeliveries[plan.roomId]?.deliveryRequestId == plan.deliveryRequestId,
                   activeDeliveries[plan.roomId]?.attempt == plan.attempt {
                    activeDeliveries.removeValue(forKey: plan.roomId)
                }
            }

            func recordNonHaltingUnknown(errorCode: String) async -> EngineHelperRoomDeliveryPlan? {
                let backoffs: [Duration] = [.milliseconds(40), .milliseconds(80), .milliseconds(160), .milliseconds(320)]
                var attemptIdx = 0
                while true {
                    do {
                        let reply = try await helper.recordRoomDeliveryUnknown(
                            roomId: plan.roomId,
                            deliveryRequestId: plan.deliveryRequestId,
                            messageSeq: plan.messageSeq,
                            seat: plan.seat,
                            attempt: plan.attempt,
                            error: errorCode,
                            haltTurn: false
                        )
                        pendingTerminalCommits.removeValue(forKey: plan.roomId)
                        if reply.recorded {
                            retireCommittedActiveSeat()
                        } else {
                            clearActiveIfMatching(plan)
                        }
                        let stoppedByOwner = (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                            || haltedAttempts.contains(key)
                        if stoppedByOwner {
                            if reply.recorded {
                                if !supersededAttempts.contains(key),
                                   teardownEpoch == startTeardownEpoch,
                                   let nextPlan = reply.nextDeliveryPlan {
                                    let haltSaved = await persistDurableHaltForUnstartedPlan(nextPlan)
                                    terminalWriteStopHaltSaved[key] = haltSaved
                                } else {
                                    terminalWriteStopHaltSaved[key] = true
                                }
                            }
                            return nil
                        }
                        // F14: Honor the helper's `nextDeliveryPlan` after a non-halting failure (e.g. Seat 2
                        // in a two-seat room) using the exact same Stop/teardown/replacement guards!
                        if teardownEpoch != startTeardownEpoch || supersededAttempts.contains(key) {
                            return nil
                        }
                        return reply.recorded ? reply.nextDeliveryPlan : nil
                    } catch {
                        if isTransientBusyError(error), attemptIdx < backoffs.count {
                            try? await Task.sleep(for: backoffs[attemptIdx])
                            attemptIdx += 1
                            continue
                        }
                        // F7 + Proof Check Round 4 P2 #2: Retain uncommitted failure ONLY for transient
                        // busy/disconnected errors (never permanent contract refusals) and schedule bounded recovery.
                        if Self.isRetainableTransientCommitError(error) {
                            let stoppedByOwner = (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                                || haltedAttempts.contains(key)
                            retainPendingTerminalCommit(PendingTerminalCommit(
                                roomId: plan.roomId,
                                deliveryRequestId: plan.deliveryRequestId,
                                messageSeq: plan.messageSeq,
                                seat: plan.seat,
                                attempt: plan.attempt,
                                startStopEpoch: startStopEpoch,
                                startTeardownEpoch: startTeardownEpoch,
                                stopRequested: stoppedByOwner,
                                payload: .unknown(error: errorCode, haltTurn: false)
                            ))
                        }
                        clearActiveIfMatching(plan)
                        return nil
                    }
                }
            }

            func recordDeliveredWithBusyRetry(body: String) async -> EngineHelperRoomDeliveryPlan? {
                let backoffs: [Duration] = [.milliseconds(40), .milliseconds(80), .milliseconds(160), .milliseconds(320)]
                var attemptIdx = 0
                while true {
                    do {
                        let delivered = try await helper.recordRoomDeliveryDelivered(
                            roomId: plan.roomId,
                            deliveryRequestId: plan.deliveryRequestId,
                            messageSeq: plan.messageSeq,
                            seat: plan.seat,
                            body: body,
                            attempt: plan.attempt
                        )
                        pendingTerminalCommits.removeValue(forKey: plan.roomId)
                        if delivered.recorded {
                            retireCommittedActiveSeat()
                        } else {
                            clearActiveIfMatching(plan)
                        }
                        let stoppedByOwner = (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                            || haltedAttempts.contains(key)
                        if stoppedByOwner {
                            if delivered.recorded {
                                if !supersededAttempts.contains(key),
                                   teardownEpoch == startTeardownEpoch,
                                   let nextPlan = delivered.nextDeliveryPlan {
                                    let haltSaved = await persistDurableHaltForUnstartedPlan(nextPlan)
                                    terminalWriteStopHaltSaved[key] = haltSaved
                                } else {
                                    terminalWriteStopHaltSaved[key] = true
                                }
                            }
                            return nil
                        }
                        if teardownEpoch != startTeardownEpoch || supersededAttempts.contains(key) {
                            return nil
                        }
                        return delivered.recorded ? delivered.nextDeliveryPlan : nil
                    } catch let v4Err as EngineHelperV4Error {
                        if case .refused(let reason, _) = v4Err, reason == "reply-too-long" {
                            return await recordNonHaltingUnknown(errorCode: "reply-too-long")
                        }
                        if isTransientBusyError(v4Err), attemptIdx < backoffs.count {
                            try? await Task.sleep(for: backoffs[attemptIdx])
                            attemptIdx += 1
                            continue
                        }
                        // F7 + P2 #2: Retain completed reply ONLY for transient busy/disconnected errors and schedule bounded recovery.
                        if Self.isRetainableTransientCommitError(v4Err) {
                            let stoppedByOwner = (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                                || haltedAttempts.contains(key)
                            retainPendingTerminalCommit(PendingTerminalCommit(
                                roomId: plan.roomId,
                                deliveryRequestId: plan.deliveryRequestId,
                                messageSeq: plan.messageSeq,
                                seat: plan.seat,
                                attempt: plan.attempt,
                                startStopEpoch: startStopEpoch,
                                startTeardownEpoch: startTeardownEpoch,
                                stopRequested: stoppedByOwner,
                                payload: .delivered(body: body)
                            ))
                        }
                        clearActiveIfMatching(plan)
                        return nil
                    } catch let helperErr as EngineHelperError {
                        if case .refused(let reason) = helperErr, reason == "reply-too-long" {
                            return await recordNonHaltingUnknown(errorCode: "reply-too-long")
                        }
                        if isTransientBusyError(helperErr), attemptIdx < backoffs.count {
                            try? await Task.sleep(for: backoffs[attemptIdx])
                            attemptIdx += 1
                            continue
                        }
                        if Self.isRetainableTransientCommitError(helperErr) {
                            let stoppedByOwner = (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                                || haltedAttempts.contains(key)
                            retainPendingTerminalCommit(PendingTerminalCommit(
                                roomId: plan.roomId,
                                deliveryRequestId: plan.deliveryRequestId,
                                messageSeq: plan.messageSeq,
                                seat: plan.seat,
                                attempt: plan.attempt,
                                startStopEpoch: startStopEpoch,
                                startTeardownEpoch: startTeardownEpoch,
                                stopRequested: stoppedByOwner,
                                payload: .delivered(body: body)
                            ))
                        }
                        clearActiveIfMatching(plan)
                        return nil
                    } catch {
                        clearActiveIfMatching(plan)
                        return nil
                    }
                }
            }

            // 5. Report attempt-bound terminal outcome (`delivered` or `unknown`).
            switch outcome {
            case .replied(let body):
                let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    currentPlan = await recordNonHaltingUnknown(errorCode: "empty-reply")
                    currentLocalRunId = UUID().uuidString.lowercased()
                    currentIsRetry = false
                } else if trimmed.utf16.count > EngineHelperContractV4.maxBodyChars {
                    // F8: Match Node helper's UTF-16 code-unit length check (`string.length`).
                    currentPlan = await recordNonHaltingUnknown(errorCode: "reply-too-long")
                    currentLocalRunId = UUID().uuidString.lowercased()
                    currentIsRetry = false
                } else {
                    currentPlan = await recordDeliveredWithBusyRetry(body: trimmed)
                    currentLocalRunId = UUID().uuidString.lowercased()
                    currentIsRetry = false
                }

            case .replyTooLong:
                currentPlan = await recordNonHaltingUnknown(errorCode: "reply-too-long")
                currentLocalRunId = UUID().uuidString.lowercased()
                currentIsRetry = false

            case .stopped:
                clearActiveIfMatching(plan)
                currentPlan = nil

            case .failed(let reason):
                currentPlan = await recordNonHaltingUnknown(errorCode: reason)
                currentLocalRunId = UUID().uuidString.lowercased()
                currentIsRetry = false
            }
        }
    }

    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.withLock { flag = true } }
        func get() -> Bool { lock.withLock { flag } }
    }

    private enum ExecutionOutcome {
        case replied(String)
        case replyTooLong
        case stopped
        case failed(String)
    }

    private func executePlan(_ plan: EngineHelperRoomDeliveryPlan, localRunId: String) async -> ExecutionOutcome {
        switch plan.fencePlan.transport {
        case .localOllama:
            return await executeLocalOllama(plan, localRunId: localRunId)
        case .fencedCLI:
            return await executeFencedCLI(plan)
        }
    }

    private func executeLocalOllama(_ plan: EngineHelperRoomDeliveryPlan, localRunId: String) async -> ExecutionOutcome {
        guard let runner = localModelRunner else {
            return .failed("local-model-unavailable")
        }
        let timedOut = LockedFlag()
        let timeout = self.turnTimeout
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
                timedOut.set()
                await runner.cancel(runId: localRunId)
            } catch {}
        }
        defer { timeoutTask.cancel() }
        let result = await runner.runTurn(
            runId: localRunId,
            sessionId: plan.roomId,
            requestedModel: plan.model,
            prompt: plan.prompt
        )
        timeoutTask.cancel()
        if timedOut.get() {
            return .failed("turn-timeout")
        }
        switch result {
        case .replied(let body):
            return body.utf16.count > EngineHelperContractV4.maxBodyChars ? .replyTooLong : .replied(body)
        case .replyTooLong:
            return .replyTooLong
        case .stopped:
            return .stopped
        case .refused(let reason):
            return .failed(reason)
        case .failed(let reason):
            return .failed(reason)
        }
    }

    private func executeFencedCLI(_ plan: EngineHelperRoomDeliveryPlan) async -> ExecutionOutcome {
        guard let launcher = await fencedLauncherProvider() else {
            return .failed("fenced-launcher-unavailable")
        }
        // 1. Require a verified no-history, consultation-only CLI launch spec BEFORE touching disk or spawning (F4 & F12).
        guard let spec = cliPolicy.verifiedSpec(for: plan.lane) else {
            return .failed("unsupported-no-history-lane")
        }

        // 2. Provision per-job private 0700 scratch workDir, ephemeral toolHome, and (for folderless rooms)
        //    an isolated empty 0700 read-only directory. Always wipe them on teardown after the worker exits.
        let jobScratchRoot = scratchParent.appendingPathComponent("room-job-\(UUID().uuidString.lowercased())", isDirectory: true)
        let workDirURL = jobScratchRoot.appendingPathComponent("work", isDirectory: true)
        let toolHomeURL = jobScratchRoot.appendingPathComponent("tool-home", isDirectory: true)
        let isolatedReadOnlyURL = jobScratchRoot.appendingPathComponent("empty-ro", isDirectory: true)

        do {
            try Self.createPrivateDirectory(scratchParent)
            try Self.createPrivateDirectory(jobScratchRoot)
            try Self.createPrivateDirectory(workDirURL)
            try Self.createPrivateDirectory(toolHomeURL)
            if plan.fencePlan.needsIsolatedReadOnlyDir {
                try Self.createPrivateDirectory(isolatedReadOnlyURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: jobScratchRoot)
            return .failed("scratch-setup-failed")
        }

        defer {
            try? FileManager.default.removeItem(at: jobScratchRoot)
        }

        let readOnlyDirs: [String]
        if plan.fencePlan.needsIsolatedReadOnlyDir {
            readOnlyDirs = [isolatedReadOnlyURL.path]
        } else {
            readOnlyDirs = plan.fencePlan.readOnly
        }

        // 3. When network == .proxy, spin up a per-job numeric-loopback proxy & broker sidecar targeting
        //    strictly `strictProxyTargets` with mandatory single-use upload gatekeeping (F1, F2, F3).
        var proxyPorts: [Int] = []
        var baseURLOverrides: [String: String] = [:]
        var placeholderBindings: [String: String] = [:]
        var sidecar: LoopbackRoomProxySidecar?
        if plan.fencePlan.network == .proxy {
            do {
                let started = try LoopbackRoomProxySidecar(
                    strictAllowedTargets: strictProxyTargets,
                    defaultBrokerTarget: strictProxyTargets.first,
                    jobId: plan.jobId,
                    uploadGatekeeper: uploadGatekeeper
                )
                sidecar = started
                activeSidecars[plan.jobId] = started
                proxyPorts = [started.port]
                // F3: Point provider CLIs directly at the per-job loopback broker endpoint in the sanitized env.
                if let baseURLEnv = spec.baseURLEnvName, !baseURLEnv.isEmpty {
                    baseURLOverrides[baseURLEnv] = "http://127.0.0.1:\(started.port)"
                }
                if let keyEnv = spec.placeholderKeyEnvName, !keyEnv.isEmpty {
                    placeholderBindings[keyEnv] = "\(FencedAgentEnvironmentRule.placeholderPrefix)\(plan.jobId)"
                }
            } catch {
                return .failed("proxy-sidecar-failed")
            }
        }
        defer {
            activeSidecars.removeValue(forKey: plan.jobId)?.stop()
            sidecar?.stop()
        }

        // 4. Build strict read-only `FencedAgentJobRequest` with unique per-attempt `plan.jobId`,
        //    streaming UTF-16 reply cap + byte cap (F8 & F9), local broker env (F3), and stateless stdin prompt.
        let workerKind: FencedAgentWorkerKind = .realProvider(id: plan.fencePlan.tool.rawValue)
        let providerHost = plan.fencePlan.requiresProviderHostApproval ? spec.providerHost : nil
        let meteredRoute = plan.fencePlan.requiresMeteredSpendConfirmation
            ? (spec.meteredChargeableRoute ?? "\(plan.lane)-metered")
            : nil

        let request = FencedAgentJobRequest(
            jobId: plan.jobId,
            workerKind: workerKind,
            workerBinary: spec.binaryPath,
            workerArguments: spec.arguments(forModel: plan.model),
            workDir: workDirURL.path,
            readOnly: readOnlyDirs,
            toolHome: toolHomeURL.path,
            providerHost: providerHost,
            meteredChargeableRoute: meteredRoute,
            isAutomaticFallback: false,
            network: plan.fencePlan.network.rawValue,
            proxyPorts: proxyPorts,
            denySubprocessExec: plan.fencePlan.denySubprocessExec,
            allowedExecBinary: plan.fencePlan.denySubprocessExec ? spec.binaryPath : nil,
            unfencedOverride: nil,
            writable: false,
            stdinData: Data(plan.prompt.utf8),
            maxCapturedStdoutBytes: Self.roomWorkerStdoutLimitBytes,
            maxCapturedStdoutUTF16Units: EngineHelperContractV4.maxBodyChars,
            baseURLOverrides: baseURLOverrides,
            placeholderBindings: placeholderBindings
        )

        // F10 + Proof Check Round 4 P2 #1: Enforce a bounded execution deadline cancelling both
        // any active fenced worker AND any in-flight native gate approval wait immediately!
        let timedOut = LockedFlag()
        let timeout = self.turnTimeout
        let jobId = plan.jobId
        let timeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: timeout)
                timedOut.set()
                await self?.cancelGateWait(forJobId: jobId)
                _ = await launcher.cancelJob(jobId: jobId)
            } catch {}
        }
        defer {
            timeoutTask.cancel()
            activeGateTasks.removeValue(forKey: jobId)?.cancel()
        }

        // F3: Allow at most two native gate-approval prompts (provider host + metered spend) wired to
        // the native Decision Inbox so a fresh Test setup can approve and launch without dead-ending.
        var gatePromptsUsed = 0
        while true {
            do {
                let outcome = try await launcher.run(request)
                timeoutTask.cancel()
                if timedOut.get() {
                    return .failed("turn-timeout")
                }
                if outcome.interruptedBySleep {
                    return .failed("interrupted-by-sleep")
                }
                if outcome.stdoutLimitReached {
                    return .replyTooLong
                }
                guard outcome.snapshotStatus == "completed" else {
                    return .failed("worker-interrupted")
                }
                guard let text = String(data: outcome.stdout, encoding: .utf8) else {
                    return .failed("worker-invalid-utf8")
                }
                if text.utf16.count > EngineHelperContractV4.maxBodyChars {
                    return .replyTooLong
                }
                return .replied(text)
            } catch let launchErr as FencedAgentLaunchError {
                if timedOut.get() {
                    timeoutTask.cancel()
                    return .failed("turn-timeout")
                }
                switch launchErr {
                case .providerHostNotApproved(let providerId, let host):
                    if gatePromptsUsed < 2, let handler = nativeGateApprovalHandler, !host.isEmpty {
                        gatePromptsUsed += 1
                        let approved = await runCancellableGateApproval(
                            jobId: plan.jobId,
                            request: .providerHost(providerId: providerId, host: host, jobId: plan.jobId),
                            handler: handler
                        )
                        if approved, !timedOut.get() {
                            continue
                        }
                    }
                    timeoutTask.cancel()
                    return .failed(timedOut.get() ? "turn-timeout" : "provider-host-not-approved")
                case .meteredSpendNotConfirmed(let providerId, let route):
                    if gatePromptsUsed < 2, let handler = nativeGateApprovalHandler, !route.isEmpty {
                        gatePromptsUsed += 1
                        let approved = await runCancellableGateApproval(
                            jobId: plan.jobId,
                            request: .meteredSpend(providerId: providerId, chargeableRoute: route, jobId: plan.jobId),
                            handler: handler
                        )
                        if approved, !timedOut.get() {
                            continue
                        }
                    }
                    timeoutTask.cancel()
                    return .failed(timedOut.get() ? "turn-timeout" : "metered-spend-not-confirmed")
                case .automaticFallbackSpendRefused:
                    timeoutTask.cancel()
                    return .failed("automatic-fallback-refused")
                default:
                    timeoutTask.cancel()
                    return .failed("fenced-launch-failed")
                }
            } catch {
                timeoutTask.cancel()
                if timedOut.get() {
                    return .failed("turn-timeout")
                }
                return .failed("fenced-launch-failed")
            }
        }
    }

    private func cancelGateWait(forJobId jobId: String) {
        activeGateTasks.removeValue(forKey: jobId)?.cancel()
    }

    private func runCancellableGateApproval(jobId: String,
                                            request: RoomNativeGateRequest,
                                            handler: @escaping @Sendable (RoomNativeGateRequest) async -> Bool) async -> Bool {
        let task = Task<Bool, Never> {
            await handler(request)
        }
        activeGateTasks[jobId] = task
        let approved = await task.value
        activeGateTasks.removeValue(forKey: jobId)
        return approved && !task.isCancelled
    }

    // MARK: Cancellation Helpers

    private func cancelSupersededLocalDelivery(_ existing: ActiveDelivery) async {
        let key = Self.attemptKey(deliveryRequestId: existing.deliveryRequestId, attempt: existing.attempt)
        supersededAttempts.insert(key)
        activeGateTasks.removeValue(forKey: existing.jobId)?.cancel()
        if existing.isPendingRetryApproval {
            invalidatedRetryApprovals.insert(existing.deliveryRequestId)
        } else {
            await stopLocalExecution(for: existing)
        }
        activeSidecars.removeValue(forKey: existing.jobId)?.stop()
        if activeDeliveries[existing.roomId]?.deliveryRequestId == existing.deliveryRequestId,
           activeDeliveries[existing.roomId]?.attempt == existing.attempt {
            activeDeliveries.removeValue(forKey: existing.roomId)
        }
    }

    private func stopLocalExecution(for active: ActiveDelivery) async {
        switch active.transport {
        case .fencedCLI:
            if let launcher = await fencedLauncherProvider() {
                _ = await launcher.cancelJob(jobId: active.jobId)
            }
        case .localOllama:
            await localModelRunner?.cancel(runId: active.localRunId)
        }
    }

    private func clearActiveIfMatching(_ plan: EngineHelperRoomDeliveryPlan) {
        if let current = activeDeliveries[plan.roomId],
           current.deliveryRequestId == plan.deliveryRequestId,
           current.attempt == plan.attempt,
           !current.pendingHaltSave {
            activeDeliveries.removeValue(forKey: plan.roomId)
        }
    }

    private static func attemptKey(deliveryRequestId: String, attempt: Int) -> String {
        "\(deliveryRequestId)#\(attempt)"
    }

    private static func createPrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        _ = chmod(url.path, 0o700)
    }
}
