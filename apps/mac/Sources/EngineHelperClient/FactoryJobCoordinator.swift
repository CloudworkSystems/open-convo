import Foundation
import ParticipantProcess
import ParticipantSupervisorCore

// Native build-job execution coordinator for Contract v5 (docs/plans/engine-join-factory.md).
// Enforces one active build at a time on this Mac, uses a dedicated writable builder CLI policy
// separate from consultation-only `RoomCLILanePolicy`, runs registered offline test runners
// strictly under `network: "none"`, binds every phase launch to a single-attempt
// `FactoryPhaseSpendAuthorization`, terminates workers locally on Stop Build without blocking on
// serialized helper stdio, and settles two-stage atomic exports across all three engine outcomes.

public enum FactoryBuilderLaneError: Error, Equatable, Sendable {
    case localOllamaUnsupported
    case unsupportedLane(String)
    case missingBinary(String)
    case forbiddenBypassFlag(String)
    case missingNoHistoryFlag(String)
}

/// Separate builder/checker CLI policy for Join Slice 6 builds (never weakens consultation-only
/// `RoomCLILanePolicy`). Excludes `local-ollama` seats because they have no file tools in V1.
public struct FactoryBuilderCLILaneSpec: Equatable, Sendable {
    public let lane: String
    public let binaryPath: String
    public let builderArguments: [String]
    public let checkerArguments: [String]
    public let modelFlag: String?
    public let providerHost: String
    public let meteredChargeableRoute: String?
    public let baseURLEnvName: String?
    public let placeholderKeyEnvName: String?

    public init(lane: String,
                binaryPath: String,
                builderArguments: [String],
                checkerArguments: [String],
                modelFlag: String?,
                providerHost: String,
                meteredChargeableRoute: String? = nil,
                baseURLEnvName: String? = nil,
                placeholderKeyEnvName: String? = nil) {
        self.lane = lane
        self.binaryPath = binaryPath
        self.builderArguments = builderArguments
        self.checkerArguments = checkerArguments
        self.modelFlag = modelFlag
        self.providerHost = providerHost
        self.meteredChargeableRoute = meteredChargeableRoute
        self.baseURLEnvName = baseURLEnvName
        self.placeholderKeyEnvName = placeholderKeyEnvName
    }

    public func arguments(writable: Bool, model: String?) -> [String] {
        var args = writable ? builderArguments : checkerArguments
        if let flag = modelFlag, let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            args.append(contentsOf: [flag, trimmed])
        }
        return args
    }
}

public struct FactoryBuilderCLILanePolicy: Equatable, Sendable {
    public static let requiredNoHistoryFlags: [String: String] = [
        "claude": "--no-session-persistence",
        "codex": "--ephemeral",
    ]
    public static let forbiddenBypassFlags: Set<String> = [
        "--dangerously-skip-permissions",
        "--allow-dangerously-skip-permissions",
        "--dangerously-bypass-approvals-and-sandbox",
    ]

    public var specs: [String: FactoryBuilderCLILaneSpec]

    public init(specs: [String: FactoryBuilderCLILaneSpec] = [:]) {
        self.specs = specs
    }

    public static func defaultVerified(claudeBinary: String?,
                                       codexBinary: String?,
                                       providerHostOverride: String? = nil) -> FactoryBuilderCLILanePolicy {
        var specs: [String: FactoryBuilderCLILaneSpec] = [:]
        if let claudeBinary, !claudeBinary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            specs["claude"] = FactoryBuilderCLILaneSpec(
                lane: "claude",
                binaryPath: claudeBinary.trimmingCharacters(in: .whitespacesAndNewlines),
                builderArguments: ["-p", "--no-session-persistence", "--output-format", "text",
                                   "--tools", "Read,Glob,Grep,Edit,Write", "--permission-mode", "acceptEdits"],
                checkerArguments: ["-p", "--no-session-persistence", "--output-format", "text",
                                   "--tools", "Read,Glob,Grep", "--permission-mode", "dontAsk"],
                modelFlag: "--model",
                providerHost: providerHostOverride ?? "api.anthropic.com",
                meteredChargeableRoute: nil,
                baseURLEnvName: "ANTHROPIC_BASE_URL",
                placeholderKeyEnvName: "ANTHROPIC_API_KEY"
            )
        }
        if let codexBinary, !codexBinary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            specs["codex"] = FactoryBuilderCLILaneSpec(
                lane: "codex",
                binaryPath: codexBinary.trimmingCharacters(in: .whitespacesAndNewlines),
                builderArguments: ["exec", "--ephemeral", "--skip-git-repo-check", "-s", "workspace-write", "-"],
                checkerArguments: ["exec", "--ephemeral", "--skip-git-repo-check", "-s", "read-only", "--disable", "shell_tool", "-"],
                modelFlag: "-m",
                providerHost: providerHostOverride ?? "api.openai.com",
                meteredChargeableRoute: nil,
                baseURLEnvName: "OPENAI_BASE_URL",
                placeholderKeyEnvName: "OPENAI_API_KEY"
            )
        }
        return FactoryBuilderCLILanePolicy(specs: specs)
    }

    public func verifiedSpec(for lane: String) throws -> FactoryBuilderCLILaneSpec {
        let lower = lane.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "ollama" || lower == "local-ollama" {
            throw FactoryBuilderLaneError.localOllamaUnsupported
        }
        guard let spec = specs[lower] else {
            throw FactoryBuilderLaneError.unsupportedLane(lower)
        }
        guard spec.binaryPath.hasPrefix("/") else {
            throw FactoryBuilderLaneError.missingBinary(spec.binaryPath)
        }
        for flag in spec.builderArguments + spec.checkerArguments {
            if Self.forbiddenBypassFlags.contains(flag) {
                throw FactoryBuilderLaneError.forbiddenBypassFlag(flag)
            }
        }
        if let required = Self.requiredNoHistoryFlags[lower] {
            if !spec.builderArguments.contains(required) || !spec.checkerArguments.contains(required) {
                throw FactoryBuilderLaneError.missingNoHistoryFlag(required)
            }
        }
        return spec
    }
}

/// Closed offline non-shell test runner allowlist (`swift-test`, `node-test`, `pytest`).
public enum FactoryRegisteredTestRunnerPolicy {
    public static func resolvedBinary(for runnerId: EngineHelperFactoryRunnerId,
                                      overrides: [EngineHelperFactoryRunnerId: String] = [:]) -> String? {
        if let explicit = overrides[runnerId], explicit.hasPrefix("/") {
            return explicit
        }
        let candidates: [String]
        switch runnerId {
        case .swiftTest:
            candidates = ["/usr/bin/swift", "/Library/Developer/CommandLineTools/usr/bin/swift"]
        case .nodeTest:
            candidates = ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
        case .pytest:
            candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Parses exact `(testsRun, testsPassed)` counts from runner stdout/stderr so zero-test suites
    /// fail closed with `zero-tests-ran`.
    public static func parseCounts(runnerId: EngineHelperFactoryRunnerId, output: String) -> (run: Int, passed: Int)? {
        switch runnerId {
        case .nodeTest:
            guard let total = firstInt(pattern: #"(?m)^(?:ℹ|#)\s*tests\s+(\d+)\b"#, in: output),
                  let passed = firstInt(pattern: #"(?m)^(?:ℹ|#)\s*pass\s+(\d+)\b"#, in: output) else {
                return nil
            }
            return (run: total, passed: passed)
        case .swiftTest:
            if let total = firstInt(pattern: #"Test run with\s+(\d+)\s+tests?.*passed"#, in: output) {
                return (run: total, passed: total)
            }
            if let total = firstInt(pattern: #"Executed\s+(\d+)\s+tests?,\s+with\s+(\d+)\s+failure"#, in: output) {
                let failed = secondInt(pattern: #"Executed\s+(\d+)\s+tests?,\s+with\s+(\d+)\s+failure"#, in: output) ?? 0
                return (run: total, passed: max(0, total - failed))
            }
            return nil
        case .pytest:
            let passed = firstInt(pattern: #"(\d+)\s+passed\b"#, in: output) ?? 0
            let failed = firstInt(pattern: #"(\d+)\s+failed\b"#, in: output) ?? 0
            let errors = firstInt(pattern: #"(\d+)\s+error"#, in: output) ?? 0
            let total = passed + failed + errors
            guard total > 0 || output.contains("no tests ran") else { return nil }
            return (run: total, passed: passed)
        }
    }

    private static func firstInt(pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[range])
    }

    private static func secondInt(pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 2), in: text) else {
            return nil
        }
        return Int(text[range])
    }
}

public protocol FactoryJobHelperBridging: Sendable {
    func startJob(jobId: String, expectedRevision: Int, workOrderDigest: String, stagingRoot: String) async throws -> EngineHelperFactoryStartReply
    func nextStep(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryNextReply
    func claimPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int) async throws -> EngineHelperFactoryPhaseClaimReply
    func registerWorkers(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int, workerPids: [Int]) async throws -> EngineHelperFactoryPhaseClaimReply
    func recordPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, status: EngineHelperFactoryPhaseRecordStatus, failureCode: String?, findings: [EngineHelperFactoryFinding]?, disputes: [EngineHelperFactoryDispute]?, testsRun: Int?, testsPassed: Int?, summary: String?) async throws -> EngineHelperFactoryPhaseRecordReply
    func stopJob(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryTransition
    func reconcile() async throws -> EngineHelperFactoryReconcileReply
    func beginExport(jobId: String, expectedRevision: Int, decisionId: String) async throws -> EngineHelperFactoryExportBeginReply
    func getExportFiles(jobId: String, afterCursor: String?, limit: Int?) async throws -> EngineHelperFactoryExportFilesReply
    func finishExport(jobId: String, expectedRevision: Int, exportAttemptId: String, claimId: String, outcome: EngineHelperFactoryExportOutcome, destinationManifestDigest: String?) async throws -> EngineHelperFactoryExportFinishReply
}

public final class EngineHelperConnectionFactoryBridge: FactoryJobHelperBridging, Sendable {
    private let connection: EngineHelperConnection

    public init(connection: EngineHelperConnection) {
        self.connection = connection
    }

    public func startJob(jobId: String, expectedRevision: Int, workOrderDigest: String, stagingRoot: String) async throws -> EngineHelperFactoryStartReply {
        try await connection.runFactory { try await $0.startJob(jobId: jobId, expectedRevision: expectedRevision, workOrderDigest: workOrderDigest, stagingRoot: stagingRoot) }
    }

    public func nextStep(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryNextReply {
        try await connection.runFactory { try await $0.nextStep(jobId: jobId, expectedRevision: expectedRevision) }
    }

    public func claimPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int) async throws -> EngineHelperFactoryPhaseClaimReply {
        try await connection.runFactory { try await $0.claimPhase(jobId: jobId, expectedRevision: expectedRevision, phase: phase, attempt: attempt, planRevision: planRevision, coordinatorPid: coordinatorPid) }
    }

    public func registerWorkers(jobId: String, expectedRevision: Int, phase: String, attempt: Int, planRevision: Int, coordinatorPid: Int, workerPids: [Int]) async throws -> EngineHelperFactoryPhaseClaimReply {
        try await connection.runFactory { try await $0.registerWorkers(jobId: jobId, expectedRevision: expectedRevision, phase: phase, attempt: attempt, planRevision: planRevision, coordinatorPid: coordinatorPid, workerPids: workerPids) }
    }

    public func recordPhase(jobId: String, expectedRevision: Int, phase: String, attempt: Int, status: EngineHelperFactoryPhaseRecordStatus, failureCode: String?, findings: [EngineHelperFactoryFinding]?, disputes: [EngineHelperFactoryDispute]?, testsRun: Int?, testsPassed: Int?, summary: String?) async throws -> EngineHelperFactoryPhaseRecordReply {
        try await connection.runFactory {
            try await $0.recordPhase(jobId: jobId, expectedRevision: expectedRevision, phase: phase, attempt: attempt, status: status, failureCode: failureCode, findings: findings, disputes: disputes, testsRun: testsRun, testsPassed: testsPassed, summary: summary)
        }
    }

    public func stopJob(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryTransition {
        try await connection.runFactory { try await $0.stopJob(jobId: jobId, expectedRevision: expectedRevision) }
    }

    public func reconcile() async throws -> EngineHelperFactoryReconcileReply {
        try await connection.runFactory { try await $0.reconcile() }
    }

    public func beginExport(jobId: String, expectedRevision: Int, decisionId: String) async throws -> EngineHelperFactoryExportBeginReply {
        try await connection.runFactory { try await $0.beginExport(jobId: jobId, expectedRevision: expectedRevision, decisionId: decisionId) }
    }

    public func getExportFiles(jobId: String, afterCursor: String?, limit: Int?) async throws -> EngineHelperFactoryExportFilesReply {
        try await connection.runFactory { try await $0.getExportFiles(jobId: jobId, afterCursor: afterCursor, limit: limit) }
    }

    public func finishExport(jobId: String, expectedRevision: Int, exportAttemptId: String, claimId: String, outcome: EngineHelperFactoryExportOutcome, destinationManifestDigest: String?) async throws -> EngineHelperFactoryExportFinishReply {
        try await connection.runFactory { try await $0.finishExport(jobId: jobId, expectedRevision: expectedRevision, exportAttemptId: exportAttemptId, claimId: claimId, outcome: outcome, destinationManifestDigest: destinationManifestDigest) }
    }
}

public enum FactoryCoordinatorError: Error, Equatable, Sendable {
    case jobAlreadyActive(String)
    case launcherUnavailable
    case missingPlan
    case exportSettlementFailed(String)
    case cancelledBeforeLaunch
    case workerRegistrationRefused
    case deadlineExceeded
    case invalidClaimReply(String)
    case outputTruncated
}

private final class CoordinatorLockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.withLock { flag = true }
    }

    var isSet: Bool {
        lock.withLock { flag }
    }
}

private final class CoordinatorRegistrationTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var failed = false
    private var tasks: [Task<Void, Never>] = []

    func add(_ task: Task<Void, Never>) {
        lock.withLock { tasks.append(task) }
    }

    func markFailed() {
        lock.withLock { failed = true }
    }

    var hasFailed: Bool {
        lock.withLock { failed }
    }

    func waitAll() async {
        while true {
            let batch: [Task<Void, Never>] = lock.withLock {
                let current = tasks
                tasks.removeAll()
                return current
            }
            if batch.isEmpty { return }
            for task in batch {
                await task.value
            }
        }
    }
}

public enum FactoryExportSettlement: Equatable, Sendable {
    case exported(EngineHelperFactoryExportFinishReply)
    case waitingApproval(EngineHelperFactoryExportFinishReply)
    case unknown(EngineHelperFactoryExportFinishReply)
}

public actor FactoryJobCoordinator {
    public static let agentPhaseStdoutLimitBytes = 256 * 1024
    public static let testRunnerStdoutLimitBytes = 512 * 1024

    private let helper: any FactoryJobHelperBridging
    private let spendRegistry: FactoryPhaseSpendRegistry
    private let fencedLauncherProvider: @Sendable () async -> FencedAgentLauncher?
    private var cliPolicy: FactoryBuilderCLILanePolicy
    private let runnerOverrides: [EngineHelperFactoryRunnerId: String]
    private var strictProxyTargets: [RoomAllowedProxyTarget]
    private let uploadGatekeeper: (any RoomProxyUploadGatekeeping)?
    private let stagingRoot: String
    private let scratchParent: URL
    private let workspaceCenter: NotificationCenter
    private let exportPublisher: @Sendable (_ tempPath: String, _ destinationPath: String, _ expectedManifestDigest: String, _ expectedFiles: [EngineHelperFactoryExportFile]) throws -> FactoryReleaseInventory
    private let coordinatorPid: Int
    private let now: @Sendable () -> Date

    private var activeJobId: String?
    private var activeSnapshotJobId: String?
    private var activeRevision: Int?
    private var activeSidecar: LoopbackRoomProxySidecar?
    private var teardownEpoch: UInt64 = 0
    private var stopEpochs: [String: UInt64] = [:]
    private var inFlightPhaseExecutions: [String: Int] = [:]
    private var pendingStopContinuations: [String: [CheckedContinuation<EngineHelperFactoryTransition?, Never>]] = [:]
    private var recentStopSettlements: [String: (epoch: UInt64, transition: EngineHelperFactoryTransition)] = [:]
    private var sleepObserver: NSObjectProtocol?

    public init(helper: any FactoryJobHelperBridging,
                spendRegistry: FactoryPhaseSpendRegistry,
                fencedLauncherProvider: @escaping @Sendable () async -> FencedAgentLauncher?,
                cliPolicy: FactoryBuilderCLILanePolicy = .init(),
                runnerOverrides: [EngineHelperFactoryRunnerId: String] = [:],
                strictProxyTargets: [RoomAllowedProxyTarget] = [],
                uploadGatekeeper: (any RoomProxyUploadGatekeeping)? = nil,
                stagingRoot: String,
                scratchParent: URL,
                workspaceCenter: NotificationCenter,
                coordinatorPid: Int = Int(getpid()),
                now: @escaping @Sendable () -> Date = Date.init,
                exportPublisher: @escaping @Sendable (String, String, String, [EngineHelperFactoryExportFile]) throws -> FactoryReleaseInventory = { tempPath, destPath, digest, files in
                    try FactoryExportVerifier.publishAtomicRelease(
                        tempPath: tempPath,
                        destinationPath: destPath,
                        expectedManifestDigest: digest,
                        expectedFiles: files
                    )
                }) {
        self.helper = helper
        self.spendRegistry = spendRegistry
        self.fencedLauncherProvider = fencedLauncherProvider
        self.cliPolicy = cliPolicy
        self.runnerOverrides = runnerOverrides
        self.strictProxyTargets = strictProxyTargets
        self.uploadGatekeeper = uploadGatekeeper
        self.stagingRoot = stagingRoot
        self.scratchParent = scratchParent
        self.workspaceCenter = workspaceCenter
        self.coordinatorPid = coordinatorPid
        self.now = now
        self.exportPublisher = exportPublisher
    }

    /// Decodes bounded stdout from a completed build/check/test phase, failing closed on truncation
    /// or invalid UTF-8 so incomplete reports are never treated as valid evidence.
    public static func decodeCapturedOutput(_ outcome: FencedAgentRunOutcome) throws -> String {
        guard !outcome.stdoutLimitReached else {
            throw FactoryCoordinatorError.outputTruncated
        }
        guard let text = String(data: outcome.stdout, encoding: .utf8) else {
            throw FactoryCoordinatorError.invalidClaimReply("worker output was not valid UTF-8")
        }
        return text
    }

    private static func parseDeadline(_ raw: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: raw) {
            return date
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private func stopSidecarIfCurrent(_ sidecar: LoopbackRoomProxySidecar?) {
        guard let sidecar else { return }
        sidecar.stop()
        if activeSidecar === sidecar {
            activeSidecar = nil
        }
    }

    public func configureCLI(policy: FactoryBuilderCLILanePolicy) {
        cliPolicy = policy
    }

    public func configureStrictProxyTargets(_ targets: [RoomAllowedProxyTarget]) {
        strictProxyTargets = targets
    }

    public var currentActiveJobId: String? { activeJobId }

    public func startSleepObserver() {
        guard sleepObserver == nil else { return }
        sleepObserver = workspaceCenter.addObserver(
            forName: PaidUsageEndSignals.willSleep,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.tearDownActiveBuild(reason: "system-sleep") }
        }
    }

    public func stopSleepObserver() {
        if let token = sleepObserver {
            workspaceCenter.removeObserver(token)
            sleepObserver = nil
        }
    }

    /// Reconciles interrupted builds and exports on startup without auto-resending or auto-exporting.
    @discardableResult
    public func reconcileOnHelperStart() async throws -> EngineHelperFactoryReconcileReply {
        startSleepObserver()
        return try await helper.reconcile()
    }

    private static func isRevisionConflict(_ error: Error) -> Bool {
        switch error {
        case let EngineHelperV5Error.refused(reason, _, _):
            return reason == "revision-conflict"
        case let EngineHelperError.refused(reason):
            return reason == "revision-conflict"
        default:
            return false
        }
    }

    /// Immediately terminates any active worker/test process group locally BEFORE awaiting
    /// `factory.stop` on the helper's serialized stdio pipe. Scopes revocation strictly to `jobId`.
    @discardableResult
    public func stopBuild(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryTransition {
        let targetEpoch = stopEpochs[jobId, default: 0] &+ 1
        stopEpochs[jobId] = targetEpoch
        defer { releaseActiveJob(jobId: jobId) }
        await spendRegistry.revoke(jobId: jobId)
        if activeJobId == jobId {
            activeSidecar?.stop()
            activeSidecar = nil
        }
        if let snapId = activeSnapshotJobId, activeJobId == jobId {
            if let launcher = await fencedLauncherProvider() {
                _ = await launcher.cancelJob(jobId: snapId)
            }
        }
        let hadInFlightExecution = (inFlightPhaseExecutions[jobId, default: 0] > 0)
        do {
            return try await helper.stopJob(jobId: jobId, expectedRevision: expectedRevision)
        } catch {
            if Self.isRevisionConflict(error),
               (hadInFlightExecution || inFlightPhaseExecutions[jobId, default: 0] > 0) {
                if let settled = recentStopSettlements[jobId], settled.epoch == targetEpoch {
                    recentStopSettlements.removeValue(forKey: jobId)
                    return settled.transition
                }
                if inFlightPhaseExecutions[jobId, default: 0] > 0 {
                    let awaited = await withCheckedContinuation { (cont: CheckedContinuation<EngineHelperFactoryTransition?, Never>) in
                        pendingStopContinuations[jobId, default: []].append(cont)
                    }
                    if let awaited {
                        recentStopSettlements.removeValue(forKey: jobId)
                        return awaited
                    }
                }
                if let settled = recentStopSettlements[jobId], settled.epoch == targetEpoch {
                    recentStopSettlements.removeValue(forKey: jobId)
                    return settled.transition
                }
            }
            throw error
        }
    }

    /// Terminates active build workers and revokes pending spend authorizations on quit/sleep/lock.
    public func tearDownActiveBuild(reason: String) async {
        _ = reason
        teardownEpoch &+= 1
        await spendRegistry.revokeAll()
        activeSidecar?.stop()
        activeSidecar = nil
        if let snapId = activeSnapshotJobId, let launcher = await fencedLauncherProvider() {
            _ = await launcher.cancelJob(jobId: snapId)
        }
        activeJobId = nil
        activeSnapshotJobId = nil
        activeRevision = nil
    }

    /// Releases the coordinator's single-active-job slot when a build is no longer running.
    public func releaseActiveJob(jobId: String) {
        guard activeJobId == jobId else { return }
        activeSidecar?.stop()
        activeSidecar = nil
        activeJobId = nil
        activeSnapshotJobId = nil
        activeRevision = nil
    }

    /// Fetches the next step for a build job, clearing the active slot if the build has ended.
    public func nextStep(jobId: String, expectedRevision: Int) async throws -> EngineHelperFactoryNextReply {
        let reply = try await helper.nextStep(jobId: jobId, expectedRevision: expectedRevision)
        switch reply {
        case .ended:
            releaseActiveJob(jobId: jobId)
        case .phase(_, let rev, _), .inProgress(_, let rev, _, _):
            if activeJobId == jobId {
                activeRevision = rev
            }
        }
        return reply
    }

    /// Records the outcome of a claimed phase attempt, clearing the active slot when the job leaves `.running`.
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
        let reply = try await helper.recordPhase(
            jobId: jobId,
            expectedRevision: expectedRevision,
            phase: phase,
            attempt: attempt,
            status: status,
            failureCode: failureCode,
            findings: findings,
            disputes: disputes,
            testsRun: testsRun,
            testsPassed: testsPassed,
            summary: summary
        )
        if reply.status != .running {
            releaseActiveJob(jobId: jobId)
        } else if activeJobId == jobId {
            activeRevision = reply.jobRevision
        }
        return reply
    }

    /// Begins a single active build and executes the current claimed step once (never looping across
    /// unconfirmed steps without checking `factory.next`).
    public func startAndRunSinglePhase(jobId: String,
                                       expectedRevision: Int,
                                       workOrderDigest: String) async throws -> EngineHelperFactoryStartReply {
        if let current = activeJobId, current != jobId {
            throw FactoryCoordinatorError.jobAlreadyActive(current)
        }
        let startTeardown = teardownEpoch
        let startStop = stopEpochs[jobId, default: 0]
        let startReply = try await helper.startJob(
            jobId: jobId,
            expectedRevision: expectedRevision,
            workOrderDigest: workOrderDigest,
            stagingRoot: stagingRoot
        )
        if teardownEpoch != startTeardown || stopEpochs[jobId, default: 0] != startStop {
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        activeJobId = jobId
        activeRevision = startReply.jobRevision
        return startReply
    }

    /// Claims and executes one phase attempt with a fresh `fc-*` snapshot ID and single-attempt
    /// `FactoryPhaseSpendAuthorization`, validating full claim/snapshot/spend identity, enforcing
    /// Stop/lock/sleep epochs and `deadlineAt`, capturing bounded stdout, setting `allowedExecBinary`,
    /// and terminating the worker immediately if worker PID registration is refused.
    public func claimAndExecutePhase(jobId: String,
                                     expectedRevision: Int,
                                     phase: String,
                                     attempt: Int,
                                     planRevision: Int) async throws -> FencedAgentRunOutcome {
        if let current = activeJobId, current != jobId {
            throw FactoryCoordinatorError.jobAlreadyActive(current)
        }
        inFlightPhaseExecutions[jobId, default: 0] += 1
        defer {
            let remaining = inFlightPhaseExecutions[jobId, default: 1] - 1
            if remaining <= 0 {
                inFlightPhaseExecutions.removeValue(forKey: jobId)
                let waiters = pendingStopContinuations.removeValue(forKey: jobId) ?? []
                for waiter in waiters {
                    waiter.resume(returning: nil)
                }
            } else {
                inFlightPhaseExecutions[jobId] = remaining
            }
        }
        let startTeardown = teardownEpoch
        let startStop = stopEpochs[jobId, default: 0]
        func isCancelled() -> Bool {
            teardownEpoch != startTeardown || stopEpochs[jobId, default: 0] != startStop
        }
        func settleInterrupted(revision: Int) async {
            // `planner.ts:2395` requires `failureCode` to be omitted when `status` is `unknown`;
            // the engine assigns `interrupted` itself.
            _ = try? await helper.recordPhase(
                jobId: jobId,
                expectedRevision: revision,
                phase: phase,
                attempt: attempt,
                status: .unknown,
                failureCode: nil,
                findings: nil,
                disputes: nil,
                testsRun: nil,
                testsPassed: nil,
                summary: nil
            )
        }
        func settleCancelled(revision: Int) async {
            if stopEpochs[jobId, default: 0] != startStop {
                let settledEpoch = stopEpochs[jobId, default: 0]
                if let transition = try? await helper.stopJob(jobId: jobId, expectedRevision: revision) {
                    recentStopSettlements[jobId] = (epoch: settledEpoch, transition: transition)
                    let waiters = pendingStopContinuations.removeValue(forKey: jobId) ?? []
                    for waiter in waiters {
                        waiter.resume(returning: transition)
                    }
                }
            } else {
                await settleInterrupted(revision: revision)
            }
        }
        func settleBudgetExceeded(revision: Int) async {
            _ = try? await helper.recordPhase(
                jobId: jobId,
                expectedRevision: revision,
                phase: phase,
                attempt: attempt,
                status: .fail,
                failureCode: EngineHelperFactoryFailureCode.budgetExceeded.rawValue,
                findings: nil,
                disputes: nil,
                testsRun: nil,
                testsPassed: nil,
                summary: nil
            )
        }

        guard let launcher = await fencedLauncherProvider() else {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.launcherUnavailable
        }
        if isCancelled() {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        let claim: EngineHelperFactoryPhaseClaimReply
        do {
            claim = try await helper.claimPhase(
                jobId: jobId,
                expectedRevision: expectedRevision,
                phase: phase,
                attempt: attempt,
                planRevision: planRevision,
                coordinatorPid: coordinatorPid
            )
        } catch {
            releaseActiveJob(jobId: jobId)
            if isCancelled() {
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            throw error
        }
        if isCancelled() {
            releaseActiveJob(jobId: jobId)
            await settleCancelled(revision: claim.jobRevision)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        guard let plan = claim.plan else {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.missingPlan
        }
        guard plan.jobId == jobId, plan.phase == phase, plan.attempt == attempt else {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.invalidClaimReply("plan identity mismatch")
        }
        let expectedSnapshotId = FencedAgentLauncher.factorySnapshotId(jobId: jobId, phase: phase, attempt: attempt)
        let snapshotId = plan.fencePlan.snapshotId
        guard snapshotId == expectedSnapshotId else {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.invalidClaimReply("snapshotId mismatch")
        }
        guard let deadlineDate = Self.parseDeadline(plan.deadlineAt) else {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.invalidClaimReply("invalid deadlineAt")
        }
        if deadlineDate.timeIntervalSince(now()) <= 0 {
            releaseActiveJob(jobId: jobId)
            await settleBudgetExceeded(revision: claim.jobRevision)
            throw FactoryCoordinatorError.deadlineExceeded
        }

        activeJobId = jobId
        activeSnapshotJobId = snapshotId
        activeRevision = claim.jobRevision
        defer {
            if activeSnapshotJobId == snapshotId {
                activeSnapshotJobId = nil
            }
        }

        let jobScratch = scratchParent.appendingPathComponent("factory-\(snapshotId)", isDirectory: true)
        let workDir = jobScratch.appendingPathComponent("work", isDirectory: true)
        let toolHome = jobScratch.appendingPathComponent("tool-home", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: toolHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            releaseActiveJob(jobId: jobId)
            throw error
        }
        defer { try? FileManager.default.removeItem(at: jobScratch) }

        let helperBridge = helper
        let coordPid = coordinatorPid
        let registrationTracker = CoordinatorRegistrationTracker()
        let timedOutFlag = CoordinatorLockedFlag()
        var startedSidecar: LoopbackRoomProxySidecar?
        defer {
            if let sidecar = startedSidecar {
                sidecar.stop()
                if activeSidecar === sidecar {
                    activeSidecar = nil
                }
            }
        }

        func makePgidCallback(sidecar: LoopbackRoomProxySidecar?) -> @Sendable (Int32) async -> Void {
            { pgid in
                let regTask = Task {
                    do {
                        _ = try await helperBridge.registerWorkers(
                            jobId: jobId,
                            expectedRevision: claim.jobRevision,
                            phase: phase,
                            attempt: attempt,
                            planRevision: claim.jobRevision,
                            coordinatorPid: coordPid,
                            workerPids: [Int(pgid)]
                        )
                    } catch {
                        registrationTracker.markFailed()
                        _ = await launcher.cancelJob(jobId: snapshotId)
                        sidecar?.stop()
                    }
                }
                registrationTracker.add(regTask)
                await regTask.value
            }
        }

        func startDeadlineTask(sidecar: LoopbackRoomProxySidecar?) -> Task<Void, Never>? {
            let remaining = deadlineDate.timeIntervalSince(now())
            guard remaining > 0 else { return nil }
            return Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(remaining))
                    timedOutFlag.set()
                    _ = await launcher.cancelJob(jobId: snapshotId)
                    await self?.stopSidecarIfCurrent(sidecar)
                } catch {}
            }
        }

        if let testPlan = plan.test {
            guard let binary = FactoryRegisteredTestRunnerPolicy.resolvedBinary(for: testPlan.runnerId, overrides: runnerOverrides) else {
                releaseActiveJob(jobId: jobId)
                throw FencedAgentLaunchError.unsupportedTestRunner(id: testPlan.runnerId.rawValue)
            }
            if isCancelled() {
                releaseActiveJob(jobId: jobId)
                await settleCancelled(revision: claim.jobRevision)
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            if deadlineDate.timeIntervalSince(now()) <= 0 {
                releaseActiveJob(jobId: jobId)
                await settleBudgetExceeded(revision: claim.jobRevision)
                throw FactoryCoordinatorError.deadlineExceeded
            }
            let req = FencedAgentJobRequest(
                jobId: snapshotId,
                workerKind: .registeredTestRunner(id: testPlan.runnerId.rawValue),
                workerBinary: binary,
                workerArguments: testPlan.args,
                workDir: plan.fencePlan.workDir ?? workDir.path,
                readOnly: plan.fencePlan.readOnly,
                toolHome: toolHome.path,
                providerHost: nil,
                meteredChargeableRoute: nil,
                network: "none",
                proxyPorts: [],
                denySubprocessExec: plan.fencePlan.denySubprocessExec,
                allowedExecBinary: plan.fencePlan.denySubprocessExec ? binary : nil,
                writable: plan.fencePlan.writable,
                maxCapturedStdoutBytes: Self.testRunnerStdoutLimitBytes,
                runnerEnvironment: testPlan.env,
                onWorkerPgidDiscovered: makePgidCallback(sidecar: nil)
            )
            guard let deadlineTask = startDeadlineTask(sidecar: nil) else {
                releaseActiveJob(jobId: jobId)
                await settleBudgetExceeded(revision: claim.jobRevision)
                throw FactoryCoordinatorError.deadlineExceeded
            }
            defer { deadlineTask.cancel() }
            let outcome: FencedAgentRunOutcome
            do {
                outcome = try await launcher.run(req)
            } catch {
                await registrationTracker.waitAll()
                releaseActiveJob(jobId: jobId)
                if isCancelled() {
                    await settleCancelled(revision: claim.jobRevision)
                    throw FactoryCoordinatorError.cancelledBeforeLaunch
                }
                if registrationTracker.hasFailed {
                    await settleInterrupted(revision: claim.jobRevision)
                    throw FactoryCoordinatorError.workerRegistrationRefused
                }
                if timedOutFlag.isSet {
                    await settleBudgetExceeded(revision: claim.jobRevision)
                    throw FactoryCoordinatorError.deadlineExceeded
                }
                await settleInterrupted(revision: claim.jobRevision)
                throw error
            }
            await registrationTracker.waitAll()
            if isCancelled() || outcome.interruptedBySleep {
                releaseActiveJob(jobId: jobId)
                await settleCancelled(revision: claim.jobRevision)
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            if registrationTracker.hasFailed {
                releaseActiveJob(jobId: jobId)
                await settleInterrupted(revision: claim.jobRevision)
                throw FactoryCoordinatorError.workerRegistrationRefused
            }
            if timedOutFlag.isSet {
                releaseActiveJob(jobId: jobId)
                await settleBudgetExceeded(revision: claim.jobRevision)
                throw FactoryCoordinatorError.deadlineExceeded
            }
            return outcome
        }

        guard let seat = plan.seat else {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.missingPlan
        }
        guard let auth = claim.authorization else {
            releaseActiveJob(jobId: jobId)
            throw FencedAgentLaunchError.factoryPhaseSpendNotAuthorized
        }
        let seatProviderNorm = seat.providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let authProviderNorm = auth.providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard auth.jobId == jobId,
              auth.phase == phase,
              auth.attempt == attempt,
              authProviderNorm == seatProviderNorm,
              auth.callCeiling >= 1 else {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.invalidClaimReply("authorization identity mismatch")
        }
        guard let spend = plan.spend else {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.invalidClaimReply("missing spend descriptor")
        }
        let spendProviderNorm = spend.providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard authProviderNorm == spendProviderNorm,
              auth.chargeableRoute == spend.chargeableRoute,
              auth.callCeiling == spend.callCeiling else {
            releaseActiveJob(jobId: jobId)
            throw FactoryCoordinatorError.invalidClaimReply("authorization spend mismatch")
        }
        let spec: FactoryBuilderCLILaneSpec
        do {
            spec = try cliPolicy.verifiedSpec(for: seat.providerId)
        } catch {
            releaseActiveJob(jobId: jobId)
            throw error
        }

        var proxyPorts: [Int] = []
        var baseURLOverrides: [String: String] = [:]
        var placeholderBindings: [String: String] = [:]
        if plan.fencePlan.network == .proxy {
            let sidecar: LoopbackRoomProxySidecar
            do {
                sidecar = try LoopbackRoomProxySidecar(
                    strictAllowedTargets: strictProxyTargets,
                    defaultBrokerTarget: strictProxyTargets.first,
                    jobId: snapshotId,
                    uploadGatekeeper: uploadGatekeeper
                )
            } catch {
                releaseActiveJob(jobId: jobId)
                throw error
            }
            startedSidecar = sidecar
            activeSidecar = sidecar
            proxyPorts = [sidecar.port]
            if let baseURLEnv = spec.baseURLEnvName, !baseURLEnv.isEmpty {
                baseURLOverrides[baseURLEnv] = "http://127.0.0.1:\(sidecar.port)"
            }
            if let keyEnv = spec.placeholderKeyEnvName, !keyEnv.isEmpty {
                placeholderBindings[keyEnv] = "\(FencedAgentEnvironmentRule.placeholderPrefix)\(snapshotId)"
            }
        }
        if isCancelled() {
            releaseActiveJob(jobId: jobId)
            await settleCancelled(revision: claim.jobRevision)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }

        let singleUse = FactoryPhaseSpendAuthorization(
            authorizationId: auth.authorizationId,
            jobId: auth.jobId,
            phase: auth.phase,
            attempt: auth.attempt,
            providerId: auth.providerId,
            chargeableRoute: auth.chargeableRoute.rawValue,
            callCeiling: auth.callCeiling
        )
        guard await spendRegistry.register(singleUse) else {
            releaseActiveJob(jobId: jobId)
            throw FencedAgentLaunchError.factoryPhaseSpendNotAuthorized
        }
        if isCancelled() {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJob(jobId: jobId)
            await settleCancelled(revision: claim.jobRevision)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        if deadlineDate.timeIntervalSince(now()) <= 0 {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJob(jobId: jobId)
            await settleBudgetExceeded(revision: claim.jobRevision)
            throw FactoryCoordinatorError.deadlineExceeded
        }

        let effectiveRoute = auth.chargeableRoute
        let meteredRoute: String? = (effectiveRoute == .metered)
            ? (spec.meteredChargeableRoute ?? "\(seat.providerId)-metered")
            : nil
        let req = FencedAgentJobRequest(
            jobId: snapshotId,
            workerKind: .realProvider(id: seat.providerId),
            workerBinary: spec.binaryPath,
            workerArguments: spec.arguments(writable: plan.fencePlan.writable, model: seat.modelId),
            workDir: plan.fencePlan.workDir ?? workDir.path,
            readOnly: plan.fencePlan.readOnly,
            toolHome: toolHome.path,
            providerHost: spec.providerHost,
            meteredChargeableRoute: meteredRoute,
            network: plan.fencePlan.network.rawValue,
            proxyPorts: proxyPorts,
            denySubprocessExec: plan.fencePlan.denySubprocessExec,
            allowedExecBinary: plan.fencePlan.denySubprocessExec ? spec.binaryPath : nil,
            writable: plan.fencePlan.writable,
            stdinData: Data((plan.prompt ?? "").utf8),
            maxCapturedStdoutBytes: Self.agentPhaseStdoutLimitBytes,
            baseURLOverrides: baseURLOverrides,
            placeholderBindings: placeholderBindings,
            factoryPhaseSpend: singleUse,
            onWorkerPgidDiscovered: makePgidCallback(sidecar: startedSidecar)
        )
        guard let deadlineTask = startDeadlineTask(sidecar: startedSidecar) else {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJob(jobId: jobId)
            await settleBudgetExceeded(revision: claim.jobRevision)
            throw FactoryCoordinatorError.deadlineExceeded
        }
        defer { deadlineTask.cancel() }
        let outcome: FencedAgentRunOutcome
        do {
            outcome = try await launcher.run(req)
        } catch {
            await registrationTracker.waitAll()
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJob(jobId: jobId)
            if isCancelled() {
                await settleCancelled(revision: claim.jobRevision)
                throw FactoryCoordinatorError.cancelledBeforeLaunch
            }
            if registrationTracker.hasFailed {
                await settleInterrupted(revision: claim.jobRevision)
                throw FactoryCoordinatorError.workerRegistrationRefused
            }
            if timedOutFlag.isSet {
                await settleBudgetExceeded(revision: claim.jobRevision)
                throw FactoryCoordinatorError.deadlineExceeded
            }
            await settleInterrupted(revision: claim.jobRevision)
            throw error
        }
        await registrationTracker.waitAll()
        if isCancelled() || outcome.interruptedBySleep {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJob(jobId: jobId)
            await settleCancelled(revision: claim.jobRevision)
            throw FactoryCoordinatorError.cancelledBeforeLaunch
        }
        if registrationTracker.hasFailed {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJob(jobId: jobId)
            await settleInterrupted(revision: claim.jobRevision)
            throw FactoryCoordinatorError.workerRegistrationRefused
        }
        if timedOutFlag.isSet {
            await spendRegistry.revoke(jobId: jobId)
            releaseActiveJob(jobId: jobId)
            await settleBudgetExceeded(revision: claim.jobRevision)
            throw FactoryCoordinatorError.deadlineExceeded
        }
        return outcome
    }

    /// Two-stage atomic export: calls `factory.export.begin`, paginates `export-files`, verifies
    /// `tempPath`, publishes via `renameatx_np(..., RENAME_EXCL)` with post-rename re-hash, and
    /// ALWAYS settles via `factory.export.finish` on any post-begin failure, returning all three
    /// possible engine-settled outcomes (`exported`, `waitingApproval`, `unknown`).
    public func exportRelease(jobId: String,
                              expectedRevision: Int,
                              decisionId: String) async throws -> FactoryExportSettlement {
        let beginReply = try await helper.beginExport(
            jobId: jobId,
            expectedRevision: expectedRevision,
            decisionId: decisionId
        )
        var allFiles = beginReply.files
        var cursor = beginReply.filesTruncated ? beginReply.nextFileCursor : nil
        var seenCursors = Set<String>()
        var pages = 0

        let finishOutcome: EngineHelperFactoryExportOutcome
        let destinationDigest: String?
        do {
            while let activeCursor = cursor {
                guard pages < 25_000 else {
                    throw FactoryCoordinatorError.exportSettlementFailed("Export file pagination exceeded maximum page limit.")
                }
                guard seenCursors.insert(activeCursor).inserted else {
                    throw FactoryCoordinatorError.exportSettlementFailed("Export file pagination returned a duplicate cursor.")
                }
                let page = try await helper.getExportFiles(jobId: jobId, afterCursor: activeCursor, limit: 200)
                allFiles.append(contentsOf: page.files)
                cursor = page.filesTruncated ? page.nextFileCursor : nil
                pages += 1
            }
            guard allFiles.count == beginReply.fileCount else {
                throw FactoryCoordinatorError.exportSettlementFailed("Export file list count did not match expected fileCount.")
            }
            let published = try exportPublisher(
                beginReply.tempPath,
                beginReply.destinationPath,
                beginReply.manifestDigest,
                allFiles
            )
            finishOutcome = .done
            destinationDigest = published.manifestDigest
        } catch {
            // Post-begin failure MUST settle the open export first before offering recovery.
            finishOutcome = .failed
            destinationDigest = nil
        }

        let settled = try await helper.finishExport(
            jobId: jobId,
            expectedRevision: beginReply.jobRevision,
            exportAttemptId: beginReply.exportAttemptId,
            claimId: beginReply.claimId,
            outcome: finishOutcome,
            destinationManifestDigest: destinationDigest
        )
        switch settled.status {
        case .exported:
            releaseActiveJob(jobId: jobId)
            return .exported(settled)
        case .waitingApproval:
            return .waitingApproval(settled)
        default:
            releaseActiveJob(jobId: jobId)
            return .unknown(settled)
        }
    }
}
