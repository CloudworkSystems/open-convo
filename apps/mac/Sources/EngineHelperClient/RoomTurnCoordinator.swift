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

/// Concrete production `RoomCoordinatorHelperBridging` backed by `EngineHelperConnection` (`--contract 4`).
public final class EngineHelperConnectionRoomsBridge: RoomCoordinatorHelperBridging, Sendable {
    private let connection: EngineHelperConnection

    public init(connection: EngineHelperConnection) {
        self.connection = connection
    }

    public func listRooms(domain: String? = nil,
                          parent: String?? = nil,
                          cursor: String? = nil,
                          limit: Int? = nil) async throws -> EngineHelperRoomsListReply {
        try await connection.runRooms { try await $0.listRooms(domain: domain, parent: parent, cursor: cursor, limit: limit) }
    }

    public func getRoom(roomId: String, afterSeq: Int? = nil, limit: Int? = nil) async throws -> EngineHelperRoomGetReply {
        try await connection.runRooms { try await $0.getRoom(roomId: roomId, afterSeq: afterSeq, limit: limit) }
    }

    public func sayInRoom(roomId: String, body: String, expectedRevision: Int) async throws -> EngineHelperRoomSayReply {
        try await connection.runRooms { try await $0.sayInRoom(roomId: roomId, body: body, expectedRevision: expectedRevision) }
    }

    public func removeRoomMember(roomId: String, expectedRevision: Int, name: String) async throws -> EngineHelperRoomMemberRemoveReply {
        try await connection.runRooms { try await $0.removeRoomMember(roomId: roomId, expectedRevision: expectedRevision, name: name) }
    }

    public func retryRoomDelivery(roomId: String,
                                  deliveryRequestId: String,
                                  expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply {
        try await connection.runRooms {
            try await $0.retryRoomDelivery(roomId: roomId, deliveryRequestId: deliveryRequestId, expectedRevision: expectedRevision)
        }
    }

    public func recordRoomDeliverySent(roomId: String,
                                       deliveryRequestId: String,
                                       messageSeq: Int,
                                       seat: String,
                                       planRevision: Int,
                                       attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
        try await connection.runRooms {
            try await $0.recordRoomDeliverySent(
                roomId: roomId,
                deliveryRequestId: deliveryRequestId,
                messageSeq: messageSeq,
                seat: seat,
                planRevision: planRevision,
                attempt: attempt
            )
        }
    }

    public func recordRoomDeliveryDelivered(roomId: String,
                                            deliveryRequestId: String,
                                            messageSeq: Int,
                                            seat: String,
                                            body: String,
                                            attempt: Int) async throws -> EngineHelperRoomDeliveryRecordReply {
        try await connection.runRooms {
            try await $0.recordRoomDeliveryDelivered(
                roomId: roomId,
                deliveryRequestId: deliveryRequestId,
                messageSeq: messageSeq,
                seat: seat,
                body: body,
                attempt: attempt
            )
        }
    }

    public func recordRoomDeliveryUnknown(roomId: String,
                                          deliveryRequestId: String,
                                          messageSeq: Int,
                                          seat: String,
                                          attempt: Int,
                                          error: String? = nil,
                                          haltTurn: Bool? = nil) async throws -> EngineHelperRoomDeliveryRecordReply {
        try await connection.runRooms {
            try await $0.recordRoomDeliveryUnknown(
                roomId: roomId,
                deliveryRequestId: deliveryRequestId,
                messageSeq: messageSeq,
                seat: seat,
                attempt: attempt,
                error: error,
                haltTurn: haltTurn
            )
        }
    }

    public func resumeRooms(roomId: String? = nil,
                            activeDeliveryRequestIds: [String]? = nil) async throws -> EngineHelperRoomResumeReply {
        try await connection.runRooms {
            try await $0.resumeRooms(roomId: roomId, activeDeliveryRequestIds: activeDeliveryRequestIds)
        }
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

/// Single-use upload gatekeeper enforced by `LoopbackRoomProxySidecar` before forwarding any upload (F2).
public protocol RoomProxyUploadGatekeeping: Sendable {
    func authorizeUpload(_ request: RoomProxyUploadRequest) async -> RoomProxyUploadAuthorization
    func finishUpload(decisionId: String, claimId: String, succeeded: Bool) async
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
/// Fails closed (`403 Forbidden`) until an owner-approved single-use `upload` decision exists and is
/// claimed for this exact `(host, port, method)`. Any second upload requires a fresh approval (F2).
public actor EngineHelperRoomUploadGatekeeper: RoomProxyUploadGatekeeping {
    private let bridge: any RoomUploadDecisionBridging
    /// Candidate decision IDs keyed by `jobId|host:port|method` (from prior `decisions.ask` or test/UI registration).
    private var decisionIdsByKey: [String: [String]] = [:]

    public init(bridge: any RoomUploadDecisionBridging) {
        self.bridge = bridge
    }

    /// Registers an upload decision ID (e.g. just approved in the native Decision Inbox) for claiming.
    public func registerUploadDecision(decisionId: String,
                                       jobId: String,
                                       host: String,
                                       port: Int,
                                       method: String) {
        let key = Self.key(jobId: jobId, host: host, port: port, method: method)
        var list = decisionIdsByKey[key] ?? []
        if !list.contains(decisionId) {
            list.append(decisionId)
            decisionIdsByKey[key] = list
        }
    }

    public func authorizeUpload(_ request: RoomProxyUploadRequest) async -> RoomProxyUploadAuthorization {
        guard let uploadMethod = EngineHelperUploadMethod(rawValue: request.method.uppercased()) else {
            return .denied(reason: "upload-method-refused")
        }
        let exactKey = Self.key(jobId: request.jobId, host: request.host, port: request.port, method: uploadMethod.rawValue)
        let wildcardJobKey = Self.key(jobId: "*", host: request.host, port: request.port, method: uploadMethod.rawValue)
        let candidates = (decisionIdsByKey[exactKey] ?? []) + (decisionIdsByKey[wildcardJobKey] ?? [])

        for decisionId in candidates {
            guard let status = try? await bridge.decisionStatus(decisionId: decisionId) else { continue }
            let card = status.decision
            guard card.fenceKind == .upload,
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
                // Single-use claim consumed: remove from candidate list so a second upload cannot reuse it.
                decisionIdsByKey[exactKey]?.removeAll { $0 == decisionId }
                decisionIdsByKey[wildcardJobKey]?.removeAll { $0 == decisionId }
                return .approved(decisionId: card.decisionId, claimId: claimId)
            }
        }

        // No approved unclaimed single-use decision exists yet: post one pending card (if none pending)
        // in the native Decision Inbox and fail closed (`403 Forbidden`).
        let existingPending = await hasPendingDecision(ids: candidates)
        if !existingPending {
            let newDecisionId = "upload-\(UUID().uuidString.lowercased())"
            let newActionId = "act-\(UUID().uuidString.lowercased())"
            if let asked = try? await bridge.askDecision(
                decisionId: newDecisionId,
                actionId: newActionId,
                description: "Allow one \(uploadMethod.rawValue) upload to \(request.host):\(request.port)",
                details: .upload(
                    host: request.host,
                    port: request.port,
                    method: uploadMethod,
                    path: request.path,
                    jobId: request.jobId.isEmpty ? nil : request.jobId
                )
            ) {
                var list = decisionIdsByKey[exactKey] ?? []
                list.append(asked.decisionId)
                decisionIdsByKey[exactKey] = list
            }
        }
        return .denied(reason: "upload-approval-required")
    }

    public func finishUpload(decisionId: String, claimId: String, succeeded: Bool) async {
        _ = try? await bridge.finishDecision(
            decisionId: decisionId,
            claimId: claimId,
            outcome: succeeded ? "done" : "failed"
        )
    }

    private func hasPendingDecision(ids: [String]) async -> Bool {
        for decisionId in ids {
            if let status = try? await bridge.decisionStatus(decisionId: decisionId),
               status.decision.state == "pending" {
                return true
            }
        }
        return false
    }

    private static func key(jobId: String, host: String, port: Int, method: String) -> String {
        "\(jobId)|\(host.lowercased()):\(port)|\(method.uppercased())"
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
    private let listenFd: Int32
    private let stateLock = NSLock()
    private var stopped = false
    private var activeClientFds: Set<Int32> = []
    private var activeUpstreamFds: Set<Int32> = []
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
                uploadGatekeeper: (any RoomProxyUploadGatekeeping)? = nil) throws {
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
        let source: DispatchSourceRead? = stateLock.withLock {
            if stopped { return nil }
            stopped = true
            let s = acceptSource
            acceptSource = nil
            // Call `shutdown()` on BOTH client and upstream FDs while holding `stateLock`,
            // synchronized with each handler's `defer` which removes the FD under `stateLock`
            // BEFORE `Darwin.close(fd)`. This guarantees zero FD-reuse race (F16).
            for cfd in activeClientFds {
                _ = Darwin.shutdown(cfd, SHUT_RDWR)
            }
            for ufd in activeUpstreamFds {
                _ = Darwin.shutdown(ufd, SHUT_RDWR)
            }
            return s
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
            let auth = Self.awaitUploadAuthorization(gatekeeper: gatekeeper, request: uploadReq)
            switch auth {
            case .approved(let decisionId, let claimId):
                claimedUpload = (decisionId, claimId)
            case .denied:
                stateLock.withLock { _rejectedCount += 1 }
                Self.writeAll(clientFd, Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
                return
            }
        }

        var upstreamSucceeded = false
        defer {
            if let claimedUpload, let gatekeeper = uploadGatekeeper {
                let succeeded = upstreamSucceeded
                Self.awaitUploadFinish(
                    gatekeeper: gatekeeper,
                    decisionId: claimedUpload.decisionId,
                    claimId: claimedUpload.claimId,
                    succeeded: succeeded
                )
            }
        }

        guard let upstreamFd = Self.connectUpstreamLoopback(host: target.host, port: target.port) else {
            Self.writeAll(clientFd, Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            return
        }
        let stoppedBeforeRegister: Bool = stateLock.withLock {
            if stopped { return true }
            _ = activeUpstreamFds.insert(upstreamFd)
            return false
        }
        if stoppedBeforeRegister {
            _ = Darwin.close(upstreamFd)
            return
        }
        defer {
            stateLock.withLock { _ = activeUpstreamFds.remove(upstreamFd) }
            _ = Darwin.close(upstreamFd)
        }
        stateLock.withLock { _forwardedCount += 1 }

        // Rewrite absolute-form request target (`http://host:port/path`) to origin-form (`/path`),
        // pin `Host:` to the strictly verified numeric loopback target, and force `Connection: close`.
        let rewritten = Self.rewriteProxyRequest(
            headerData: readReq.headerData,
            bodyData: readReq.tailData,
            originPath: parsed.originPath,
            canonicalHostHeader: Self.formatHostHeader(host: target.host, port: target.port)
        )
        Self.writeAll(upstreamFd, rewritten)
        var buf = [UInt8](repeating: 0, count: 16_384)
        var receivedAnyBytes = false
        while true {
            let n = Darwin.read(upstreamFd, &buf, buf.count)
            if n > 0 {
                receivedAnyBytes = true
                Self.writeAll(clientFd, Data(buf[0..<n]))
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        upstreamSucceeded = receivedAnyBytes
    }

    private static func awaitUploadAuthorization(gatekeeper: any RoomProxyUploadGatekeeping,
                                                 request: RoomProxyUploadRequest) -> RoomProxyUploadAuthorization {
        final class Box: @unchecked Sendable {
            var value: RoomProxyUploadAuthorization = .denied(reason: "upload-gate-timeout")
        }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await gatekeeper.authorizeUpload(request)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 10)
        return box.value
    }

    private static func awaitUploadFinish(gatekeeper: any RoomProxyUploadGatekeeping,
                                          decisionId: String,
                                          claimId: String,
                                          succeeded: Bool) {
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            await gatekeeper.finishUpload(decisionId: decisionId, claimId: claimId, succeeded: succeeded)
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
        let attempt: Int
        let jobId: String
        let transport: EngineHelperRoomSeatTransport
        let isRetry: Bool
        var isPendingRetryApproval: Bool
        var sentRecorded: Bool
        /// True when a local Stop tore down the worker but saving `unknown(haltTurn: true)` to the
        /// helper failed; kept in `activeDeliveries` so repeating Stop retries saving the halt (F7).
        var pendingHaltSave: Bool = false
    }

    private static let roomWorkerStdoutLimitBytes = 256 * 1024
    public static let defaultTurnTimeout: Duration = .seconds(120)

    private let helper: any RoomCoordinatorHelperBridging
    private let fencedLauncherProvider: @Sendable () async -> FencedAgentLauncher?
    private let localModelRunner: (any RoomLocalModelDispatching)?
    private var cliPolicy: RoomCLILanePolicy
    private let scratchParent: URL
    private var strictProxyTargets: [RoomAllowedProxyTarget]
    private var uploadGatekeeper: (any RoomProxyUploadGatekeeping)?
    private let turnTimeout: Duration
    private let retryApprovalGate: (@Sendable (EngineHelperRoomDeliveryPlan) async -> Bool)?
    private let workspaceCenter: NotificationCenter?
    private let log: @Sendable (_ event: String, _ detail: String) -> Void

    private var activeDeliveries: [String: ActiveDelivery] = [:]
    private var roomTasks: [String: Task<Void, Never>] = [:]
    private var roomStopEpoch: [String: UInt64] = [:]
    /// Monotonic lifecycle counter bumped at the start of `tearDownAllWorkers` so any in-flight
    /// `say` or `retryDelivery` awaiting the helper never dispatches a worker after teardown (F5).
    private var teardownEpoch: UInt64 = 0
    private var haltedAttempts: Set<String> = []
    private var supersededAttempts: Set<String> = []
    private var invalidatedRetryApprovals: Set<String> = []
    private var sleepObserver: NSObjectProtocol?
    private var activeSidecars: [String: LoopbackRoomProxySidecar] = [:]

    public init(helper: any RoomCoordinatorHelperBridging,
                fencedLauncher: FencedAgentLauncher? = nil,
                fencedLauncherProvider: (@Sendable () async -> FencedAgentLauncher?)? = nil,
                localModelRunner: (any RoomLocalModelDispatching)? = nil,
                cliPolicy: RoomCLILanePolicy = RoomCLILanePolicy(),
                scratchParent: URL,
                strictProxyTargets: [RoomAllowedProxyTarget] = [],
                uploadGatekeeper: (any RoomProxyUploadGatekeeping)? = nil,
                turnTimeout: Duration = RoomTurnCoordinator.defaultTurnTimeout,
                retryApprovalGate: (@Sendable (EngineHelperRoomDeliveryPlan) async -> Bool)? = nil,
                workspaceCenter: NotificationCenter? = nil,
                log: @escaping @Sendable (_ event: String, _ detail: String) -> Void = { _, _ in }) {
        self.helper = helper
        self.fencedLauncherProvider = fencedLauncherProvider ?? { fencedLauncher }
        self.localModelRunner = localModelRunner
        self.cliPolicy = cliPolicy
        self.scratchParent = scratchParent
        self.strictProxyTargets = strictProxyTargets
        self.uploadGatekeeper = uploadGatekeeper
        self.turnTimeout = turnTimeout
        self.retryApprovalGate = retryApprovalGate
        self.workspaceCenter = workspaceCenter
        self.log = log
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
    /// (independent of `engine-helper`'s PID).
    public func activeDeliveryRequestIds() -> [String] {
        activeDeliveries.values
            .filter { $0.sentRecorded && !$0.isPendingRetryApproval }
            .map(\.deliveryRequestId)
            .sorted()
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
    ///   so supervised workers still running in this process remain active and non-retryable.
    @discardableResult
    public func reconcileOnHelperStart(roomId: String? = nil,
                                       isHelperRestart: Bool = false) async throws -> EngineHelperRoomResumeReply {
        let liveIds: [String]? = isHelperRestart ? activeDeliveryRequestIds() : nil
        return try await helper.resumeRooms(roomId: roomId, activeDeliveryRequestIds: liveIds)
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
    /// Only if `engine-helper` returns `outcome: "ok"` (and no teardown occurred meanwhile, F5)
    /// does this coordinator stop a superseded local worker in `roomId` and begin executing `reply.nextDeliveryPlan`.
    public func say(roomId: String, body: String, expectedRevision: Int) async throws -> EngineHelperRoomSayReply {
        let startTeardownEpoch = teardownEpoch
        let reply = try await helper.sayInRoom(roomId: roomId, body: body, expectedRevision: expectedRevision)
        // `outcome: "ok"` confirmed! Stop any local superseded worker in this room before starting the next plan.
        if let existing = activeDeliveries[roomId] {
            await cancelSupersededLocalDelivery(existing)
        }
        guard teardownEpoch == startTeardownEpoch else {
            // Window closed / locked / sleep / quit happened while `say` was in flight (F5): do not dispatch.
            return reply
        }
        if let nextPlan = reply.nextDeliveryPlan {
            schedulePlanLoop(nextPlan, isRetry: false, startTeardownEpoch: startTeardownEpoch)
        }
        return reply
    }

    /// Removes a seat against `expectedRevision` FIRST.
    /// Only if `engine-helper` returns `outcome: "ok"` does this coordinator stop an active local
    /// worker belonging to the removed seat (leaving unrelated or stale-revision turns untouched).
    public func removeMember(roomId: String,
                             expectedRevision: Int,
                             name: String) async throws -> EngineHelperRoomMemberRemoveReply {
        let reply = try await helper.removeRoomMember(roomId: roomId, expectedRevision: expectedRevision, name: name)
        if let existing = activeDeliveries[roomId], existing.seat == name {
            await cancelSupersededLocalDelivery(existing)
        }
        return reply
    }

    /// Requests an explicit owner retry of an interrupted delivery (`rooms.delivery.retry`).
    public func retryDelivery(roomId: String,
                              deliveryRequestId: String,
                              expectedRevision: Int) async throws -> EngineHelperRoomDeliveryRetryReply {
        let startTeardownEpoch = teardownEpoch
        let reply = try await helper.retryRoomDelivery(
            roomId: roomId,
            deliveryRequestId: deliveryRequestId,
            expectedRevision: expectedRevision
        )
        guard teardownEpoch == startTeardownEpoch else {
            // Teardown occurred while `retryDelivery` was awaiting the helper (F5): close the newly
            // accepted `retry-pending` attempt cleanly without dispatching a worker.
            let plan = reply.nextDeliveryPlan
            _ = try? await helper.recordRoomDeliveryUnknown(
                roomId: plan.roomId,
                deliveryRequestId: plan.deliveryRequestId,
                messageSeq: plan.messageSeq,
                seat: plan.seat,
                attempt: plan.attempt,
                error: "interrupted-by-teardown",
                haltTurn: false
            )
            return reply
        }
        schedulePlanLoop(reply.nextDeliveryPlan, isRetry: true, startTeardownEpoch: startTeardownEpoch)
        return reply
    }

    /// Stops an active turn OR a queued/pre-dispatch retry waiting on approval in `roomId`,
    /// tearing down the local worker/proxy and durably recording `unknown` with `haltTurn: true`
    /// so any remaining addressed seats stay paused across relaunch.
    /// Returns `true` ONLY when an active turn was stopped AND its durable halt was confirmed saved (F7).
    @discardableResult
    public func stopRoom(_ roomId: String) async -> Bool {
        let result = await stopRoomWithStatus(roomId)
        return result.hadActiveTurn && result.saved
    }

    /// Detailed Stop outcome distinguishing local worker teardown from durable helper confirmation (F7).
    /// If saving the halt to `engine-helper` fails (store busy / disconnected), the pending halt stays
    /// tracked in `activeDeliveries[roomId]` (`pendingHaltSave = true`) so repeating Stop retries saving it.
    public func stopRoomWithStatus(_ roomId: String) async -> RoomStopResult {
        roomStopEpoch[roomId] = (roomStopEpoch[roomId] ?? 0) &+ 1
        guard let active = activeDeliveries[roomId] else {
            return RoomStopResult(hadActiveTurn: false, localStopped: false, saved: true)
        }
        let key = Self.attemptKey(deliveryRequestId: active.deliveryRequestId, attempt: active.attempt)
        haltedAttempts.insert(key)
        if active.isPendingRetryApproval {
            invalidatedRetryApprovals.insert(active.deliveryRequestId)
        }
        let needsDurableHalt = active.sentRecorded || active.isPendingRetryApproval || active.isRetry || active.pendingHaltSave
        if needsDurableHalt {
            // Mark `pendingHaltSave = true` BEFORE stopping the local worker so `runPlanLoop` waking on `.stopped`
            // cannot clear `activeDeliveries[roomId]` while `recordRoomDeliveryUnknown` is still in-flight (F7).
            activeDeliveries[roomId]?.pendingHaltSave = true
        }

        // Cancel the local worker or proxy sidecar before recording terminal unknown.
        if !active.isPendingRetryApproval {
            await stopLocalExecution(for: active)
        }
        activeSidecars.removeValue(forKey: active.jobId)?.stop()

        // If `sent` is already recorded on the helper, or this is a pre-dispatch `retry-pending`,
        // or a prior Stop failed to save its durable halt (`pendingHaltSave`), record `unknown(haltTurn: true)`
        // and verify helper confirmation BEFORE removing the local pending halt (F7).
        if needsDurableHalt {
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
                return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: reply.recorded)
            } catch {
                // Preserve pending halt so repeating Stop can retry saving once the helper is reachable.
                var preserved = activeDeliveries[roomId] ?? active
                preserved.pendingHaltSave = true
                if preserved.deliveryRequestId == active.deliveryRequestId,
                   preserved.attempt == active.attempt {
                    activeDeliveries[roomId] = preserved
                }
                return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: false)
            }
        }

        // `recordRoomDeliverySent` was still in-flight (not yet `sentRecorded`). Wait for the room task
        // to finish its pre-dispatch check (which either aborts before sending OR records `unknown(haltTurn: true)`
        // and preserves `pendingHaltSave = true` if saving that halt failed).
        if let task = roomTasks[roomId] {
            await task.value
        }
        if let remaining = activeDeliveries[roomId],
           remaining.deliveryRequestId == active.deliveryRequestId,
           remaining.attempt == active.attempt,
           remaining.pendingHaltSave {
            return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: false)
        }
        return RoomStopResult(hadActiveTurn: true, localStopped: true, saved: true)
    }

    /// Tears down all active workers and pending retry approvals across every room
    /// (called on window close, `NSWorkspace.willSleepNotification`, and app quit).
    public func tearDownAllWorkers(reason: String = "app-shutdown") async {
        teardownEpoch &+= 1
        let snapshot = Array(activeDeliveries.values)
        for active in snapshot {
            roomStopEpoch[active.roomId] = (roomStopEpoch[active.roomId] ?? 0) &+ 1
            let key = Self.attemptKey(deliveryRequestId: active.deliveryRequestId, attempt: active.attempt)
            haltedAttempts.insert(key)
            if active.isPendingRetryApproval {
                invalidatedRetryApprovals.insert(active.deliveryRequestId)
            } else {
                await stopLocalExecution(for: active)
            }
            activeSidecars.removeValue(forKey: active.jobId)?.stop()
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
        await localModelRunner?.cancelAll()
    }

    // MARK: Turn Execution Loop

    private func schedulePlanLoop(_ plan: EngineHelperRoomDeliveryPlan,
                                  isRetry: Bool,
                                  startTeardownEpoch: UInt64) {
        let roomId = plan.roomId
        let startStopEpoch = roomStopEpoch[roomId] ?? 0
        let localRunId = UUID().uuidString.lowercased()
        // Synchronously register the queued delivery BEFORE returning from `say`/`retryDelivery`
        // so an immediate `stopRoom(roomId)` always sees it and never misses the turn.
        activeDeliveries[roomId] = ActiveDelivery(
            roomId: plan.roomId,
            deliveryRequestId: plan.deliveryRequestId,
            localRunId: localRunId,
            messageSeq: plan.messageSeq,
            seat: plan.seat,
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
                        clearActiveIfMatching(plan)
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

            func recordNonHaltingUnknown(errorCode: String) async -> EngineHelperRoomDeliveryPlan? {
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
                    clearActiveIfMatching(plan)
                    // F14: Honor the helper's `nextDeliveryPlan` after a non-halting failure (e.g. Seat 2
                    // in a two-seat room) using the exact same Stop/teardown/replacement guards!
                    if (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                        || teardownEpoch != startTeardownEpoch
                        || haltedAttempts.contains(key)
                        || supersededAttempts.contains(key) {
                        return nil
                    }
                    return reply.recorded ? reply.nextDeliveryPlan : nil
                } catch {
                    clearActiveIfMatching(plan)
                    return nil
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
                    do {
                        let delivered = try await helper.recordRoomDeliveryDelivered(
                            roomId: plan.roomId,
                            deliveryRequestId: plan.deliveryRequestId,
                            messageSeq: plan.messageSeq,
                            seat: plan.seat,
                            body: trimmed,
                            attempt: plan.attempt
                        )
                        clearActiveIfMatching(plan)
                        // Close the in-flight `delivered` stop/teardown race: never advance to Seat 2 if Stop arrived!
                        if (roomStopEpoch[plan.roomId] ?? 0) != startStopEpoch
                            || teardownEpoch != startTeardownEpoch
                            || haltedAttempts.contains(key)
                            || supersededAttempts.contains(key) {
                            currentPlan = nil
                        } else {
                            currentPlan = delivered.nextDeliveryPlan
                            currentLocalRunId = UUID().uuidString.lowercased()
                            currentIsRetry = false
                        }
                    } catch let v4Err as EngineHelperV4Error {
                        // F8: If the helper still refuses `delivered` as `reply-too-long` (or invalid payload),
                        // record `unknown` instead of leaving the delivery stranded in `"sent"`.
                        if case .refused(let reason, _) = v4Err, reason == "reply-too-long" {
                            currentPlan = await recordNonHaltingUnknown(errorCode: "reply-too-long")
                            currentLocalRunId = UUID().uuidString.lowercased()
                            currentIsRetry = false
                        } else {
                            clearActiveIfMatching(plan)
                            currentPlan = nil
                        }
                    } catch let helperErr as EngineHelperError {
                        if case .refused(let reason) = helperErr, reason == "reply-too-long" {
                            currentPlan = await recordNonHaltingUnknown(errorCode: "reply-too-long")
                            currentLocalRunId = UUID().uuidString.lowercased()
                            currentIsRetry = false
                        } else {
                            clearActiveIfMatching(plan)
                            currentPlan = nil
                        }
                    } catch {
                        clearActiveIfMatching(plan)
                        currentPlan = nil
                    }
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

        // F10: Enforce a bounded execution deadline so a silent/wedged worker cannot hold the room forever.
        let timedOut = LockedFlag()
        let timeout = self.turnTimeout
        let jobId = plan.jobId
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
                timedOut.set()
                _ = await launcher.cancelJob(jobId: jobId)
            } catch {}
        }
        defer { timeoutTask.cancel() }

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
            timeoutTask.cancel()
            if timedOut.get() {
                return .failed("turn-timeout")
            }
            switch launchErr {
            case .providerHostNotApproved:
                return .failed("provider-host-not-approved")
            case .meteredSpendNotConfirmed:
                return .failed("metered-spend-not-confirmed")
            case .automaticFallbackSpendRefused:
                return .failed("automatic-fallback-refused")
            default:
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

    // MARK: Cancellation Helpers

    private func cancelSupersededLocalDelivery(_ existing: ActiveDelivery) async {
        let key = Self.attemptKey(deliveryRequestId: existing.deliveryRequestId, attempt: existing.attempt)
        supersededAttempts.insert(key)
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
