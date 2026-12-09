import DeskWindowKit
import EngineHelperClient
import Foundation

/// The engine helper as the Desk window's status line sees it
/// (docs/plans/engine-join-runs.md, pull request 4): one
/// `EngineHelperConnection` behind plain values. INACTIVE: nothing in the app
/// constructs it before the plan's pull request 6, in True Convo Test only.
///
/// It starts the helper once, when told to (`start()`), and after that only
/// when the owner presses Retry. Nothing here restarts by itself.
@MainActor
public final class EngineHelperDeskControls: DeskEngineStatusControlling, DeskEngineRunsProviding, DeskEngineMemoryProviding {
    public private(set) var state: DeskEngineState = .notStarted
    public private(set) var isRetrying = false
    public var onChange: (@MainActor () -> Void)?
    /// Invoked whenever the helper transitions into `.running` (initial start or Retry).
    public var onRunning: (@MainActor () -> Void)?

    private let connection: EngineHelperConnection
    private var watching: Task<Void, Never>?

    public init(connection: EngineHelperConnection) {
        self.connection = connection
        // Every status change reaches the line, whoever caused it: a start, a
        // crash, a stuck request, a stop.
        let changes = connection.statusChanges
        watching = Task { [weak self] in
            for await status in changes {
                guard let self else { return }
                let expected = await connection.expectedContractVersion
                self.show(Self.state(status, expectedVersion: expected))
            }
        }
    }

    deinit {
        watching?.cancel()
    }

    /// The one start made without the owner asking: when the app opens the
    /// Desk in True Convo Test.
    public func start() async {
        let status = await connection.start()
        let expected = await connection.expectedContractVersion
        show(Self.state(status, expectedVersion: expected))
    }

    public func retry() async {
        guard !isRetrying else { return }
        isRetrying = true
        onChange?()
        let status = await connection.start()
        let expected = await connection.expectedContractVersion
        let newState = Self.state(status, expectedVersion: expected)
        let transitionedToRunning: Bool
        if case .running = newState, state != newState {
            transitionedToRunning = true
        } else {
            transitionedToRunning = false
        }
        isRetrying = false
        state = newState
        onChange?()
        if transitionedToRunning {
            onRunning?()
        }
    }

    /// Quit and window close: says goodbye and leaves no process behind.
    public func shutDown() async {
        await connection.stop()
        let status = await connection.status
        let expected = await connection.expectedContractVersion
        show(Self.state(status, expectedVersion: expected))
    }

    // MARK: Runs (pull request 5)

    /// The connection takes one request at a time, so the Runs screen's
    /// requests wait their turn here.
    private var lastRequest: Task<Void, Never>?

    private func inTurn<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        let previous = lastRequest
        let task = Task { () -> T in
            await previous?.value
            return await work()
        }
        lastRequest = Task { _ = await task.value }
        return await task.value
    }

    public func listRuns() async -> Result<DeskEngineRunList, DeskEngineRunsError> {
        let connection = self.connection
        return await inTurn {
            do {
                let list = try await connection.listRuns()
                return .success(DeskEngineRunList(runs: list.runs.map(Self.run), truncated: list.truncated))
            } catch {
                return .failure(Self.runsError(error))
            }
        }
    }

    public func run(id: String) async -> Result<DeskEngineRunDetail, DeskEngineRunsError> {
        let connection = self.connection
        return await inTurn {
            do {
                let detail = try await connection.run(id: id)
                return .success(DeskEngineRunDetail(run: Self.run(detail.run), steps: detail.steps.map(Self.step),
                                                    truncated: detail.truncated))
            } catch {
                return .failure(Self.runsError(error))
            }
        }
    }

    nonisolated static func runsError(_ error: Error) -> DeskEngineRunsError {
        switch error as? EngineHelperError {
        case .refused("run-not-found")?: return .runGone
        case .refused?: return .couldNotAnswer
        case .notRunning?, .stuck?, .stopped?, .badReply?, nil: return .engineNotRunning
        }
    }

    nonisolated static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    nonisolated static func run(_ run: EngineHelperRunSummary) -> DeskEngineRun {
        DeskEngineRun(id: run.runId, title: run.task, kind: run.kind, status: run.status, failure: run.failure,
                      startedAt: date(run.startedAt), endedAt: date(run.endedAt), stepsTotal: run.steps.total,
                      stepsPassed: run.steps.passed, stepsFailed: run.steps.failed)
    }

    nonisolated static func step(_ step: EngineHelperStep) -> DeskEngineStep {
        DeskEngineStep(name: step.name, status: step.status, error: step.error,
                       checks: step.checks.flatMap { check in
                           check.items.map { DeskEngineCheckItem(item: $0.item, ok: $0.ok, note: $0.note) }
                       })
    }

    // MARK: Memory (Join Slice 3, PR 2b/4)

    public func overview() async -> Result<DeskEngineMemoryOverview, DeskEngineMemoryError> {
        await runMemory { conn in
            let ov = try await conn.memoryOverview()
            return DeskEngineMemoryOverview(
                vaultState: Self.vaultState(ov.vaultStatus),
                vaultRevision: ov.vaultRevision,
                spaces: ov.spaces.map { DeskEngineMemorySpace(id: $0.id, name: $0.name, kind: $0.kind.rawValue) },
                counts: DeskEngineMemoryCounts(memories: ov.counts.memories, inbox: ov.counts.inbox,
                                               trash: ov.counts.trash, records: ov.counts.records)
            )
        }
    }

    public func listMemories(space: String?) async -> Result<DeskEngineMemoryList, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryList(space: space)
            return DeskEngineMemoryList(
                vaultState: Self.vaultState(res.vaultStatus),
                vaultRevision: res.vaultRevision,
                memories: res.memories.map(Self.memoryItem),
                truncated: res.truncated
            )
        }
    }

    public func memoryDetail(id: String) async -> Result<DeskEngineMemoryDetail, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryGet(id: id)
            let card = res.memory
            let item = DeskEngineMemoryItem(
                id: card.id, text: card.text, space: card.space, subject: card.subject,
                shares: card.shares, cloud: card.cloud, sensitive: card.sensitive,
                labelKind: card.label.kind, labelDate: card.label.date, quote: card.quote,
                keptAt: card.keptAt, pinned: card.pinned, historyCount: card.historyCount,
                latestUndoableOpId: card.latestUndoableOpId
            )
            return DeskEngineMemoryDetail(
                vaultRevision: res.vaultRevision,
                item: item,
                history: card.history.map { DeskEngineMemoryHistoryItem(text: $0.text, actor: $0.actor, at: $0.at) },
                recentUndoableOps: card.recentUndoableOps.map { DeskEngineMemoryUndoOp(opId: $0.opId, type: $0.type, at: $0.at) },
                truncated: res.truncated
            )
        }
    }

    public func inbox() async -> Result<DeskEngineMemoryInbox, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryInbox()
            return DeskEngineMemoryInbox(
                vaultState: Self.vaultState(res.vaultStatus),
                vaultRevision: res.vaultRevision,
                proposals: res.proposals.map { p in
                    DeskEngineMemoryProposal(
                        id: p.id, kind: p.kind.rawValue, text: p.text, targets: p.targets,
                        space: p.space, subject: p.subject, sensitive: p.sensitive,
                        proposedBy: p.proposedBy, quote: p.quote, source: p.source,
                        sourceId: p.sourceId, line: p.line, sourceAt: p.sourceAt, createdAt: p.createdAt
                    )
                },
                truncated: res.truncated
            )
        }
    }

    public func trash() async -> Result<DeskEngineMemoryTrash, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryTrash()
            return DeskEngineMemoryTrash(
                vaultState: Self.vaultState(res.vaultStatus),
                vaultRevision: res.vaultRevision,
                items: res.items.map {
                    DeskEngineMemoryTrashItem(id: $0.id, text: $0.text, forgottenAt: $0.forgottenAt,
                                              daysRemaining: $0.daysRemaining, forgetOpId: $0.forgetOpId)
                },
                truncated: res.truncated
            )
        }
    }

    public func search(query: String, space: String?) async -> Result<DeskEngineMemorySearchResult, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memorySearch(query: query, space: space)
            return DeskEngineMemorySearchResult(
                vaultState: Self.vaultState(res.vaultStatus),
                vaultRevision: res.vaultRevision,
                abstained: res.abstained,
                hits: res.hits.map {
                    DeskEngineMemorySearchHit(id: $0.id, text: $0.text, quote: $0.quote,
                                              source: $0.source, sourceId: $0.sourceId, line: $0.line,
                                              at: $0.at, space: $0.space, confirmed: $0.confirmed, cloud: $0.cloud)
                },
                truncated: res.truncated
            )
        }
    }

    public func decide(expectedRevision: Int,
                       proposalId: String,
                       action: DeskEngineMemoryDecideAction,
                       text: String?,
                       space: String?,
                       subject: String?,
                       save: Bool) async -> Result<DeskEngineMemoryDecideOutcome, DeskEngineMemoryError> {
        let mappedAction: EngineHelperDecideAction
        switch action {
        case .keep: mappedAction = .keep
        case .edit: mappedAction = .edit
        case .drop: mappedAction = .drop
        }
        return await runMemory { conn in
            let res = try await conn.memoryDecide(expectedRevision: expectedRevision, proposalId: proposalId,
                                                  action: mappedAction, text: text, space: space,
                                                  subject: subject, save: save)
            return DeskEngineMemoryDecideOutcome(vaultRevision: res.vaultRevision,
                                                 undoableOpIds: res.undoableOpIds,
                                                 memory: res.memory.map(Self.memoryItem))
        }
    }

    public func correct(expectedRevision: Int, memoryId: String, text: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryCorrect(expectedRevision: expectedRevision, memoryId: memoryId, text: text)
            return DeskEngineMemoryWriteOutcome(vaultRevision: res.vaultRevision, undoableOpIds: res.undoableOpIds,
                                                memory: Self.memoryItem(res.memory))
        }
    }

    public func forget(expectedRevision: Int, memoryId: String) async -> Result<DeskEngineMemoryForgetOutcome, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryForget(expectedRevision: expectedRevision, memoryId: memoryId)
            return DeskEngineMemoryForgetOutcome(vaultRevision: res.vaultRevision, undoableOpIds: res.undoableOpIds)
        }
    }

    public func restore(expectedRevision: Int, memoryId: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryRestore(expectedRevision: expectedRevision, memoryId: memoryId)
            return DeskEngineMemoryWriteOutcome(vaultRevision: res.vaultRevision, undoableOpIds: res.undoableOpIds,
                                                memory: Self.memoryItem(res.memory))
        }
    }

    public func undo(expectedRevision: Int, opId: String) async -> Result<DeskEngineMemoryUndoOutcome, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryUndo(expectedRevision: expectedRevision, opId: opId)
            return DeskEngineMemoryUndoOutcome(vaultRevision: res.vaultRevision, undoneOpId: res.undoneOpId)
        }
    }

    public func allowCloud(expectedRevision: Int, memoryId: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryAllowCloud(expectedRevision: expectedRevision, memoryId: memoryId)
            return DeskEngineMemoryWriteOutcome(vaultRevision: res.vaultRevision, undoableOpIds: res.undoableOpIds,
                                                memory: Self.memoryItem(res.memory))
        }
    }

    public func share(expectedRevision: Int, memoryId: String, spaceId: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryShare(expectedRevision: expectedRevision, memoryId: memoryId, spaceId: spaceId)
            return DeskEngineMemoryWriteOutcome(vaultRevision: res.vaultRevision, undoableOpIds: res.undoableOpIds,
                                                memory: Self.memoryItem(res.memory))
        }
    }

    public func move(expectedRevision: Int, memoryId: String, spaceId: String, subject: String?) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryMove(expectedRevision: expectedRevision, memoryId: memoryId,
                                                spaceId: spaceId, subject: subject)
            return DeskEngineMemoryWriteOutcome(vaultRevision: res.vaultRevision, undoableOpIds: res.undoableOpIds,
                                                memory: Self.memoryItem(res.memory))
        }
    }

    public func pin(expectedRevision: Int, memoryId: String, pinned: Bool) async -> Result<DeskEngineMemoryPinOutcome, DeskEngineMemoryError> {
        await runMemory { conn in
            let res = try await conn.memoryPin(expectedRevision: expectedRevision, memoryId: memoryId, pinned: pinned)
            return DeskEngineMemoryPinOutcome(vaultRevision: res.vaultRevision, memory: Self.memoryItem(res.memory))
        }
    }

    public func retryEngine() async {
        await retry()
    }

    private func runMemory<T: Sendable>(_ work: @escaping @Sendable (EngineHelperConnection) async throws -> T) async -> Result<T, DeskEngineMemoryError> {
        let connection = self.connection
        return await inTurn {
            do {
                return .success(try await work(connection))
            } catch {
                let status = await connection.status
                let expected = await connection.expectedContractVersion
                return .failure(Self.memoryError(error, status: status, expectedVersion: expected))
            }
        }
    }

    nonisolated static func memoryError(_ error: Error, status: EngineHelperStatus, expectedVersion: Int) -> DeskEngineMemoryError {
        switch error as? EngineHelperError {
        case .refused("memory-not-set")?: return .notSet
        case .refused("vault-missing")?: return .vaultMissing
        case .refused("vault-locked")?: return .vaultLocked
        case .refused("vault-unreadable")?: return .vaultUnreadable
        case .refused("revision-conflict")?, .refused("vault-busy")?: return .revisionConflict
        case .refused("proposal-not-found")?: return .proposalNotFound
        case .refused("memory-not-found")?: return .memoryNotFound
        case .refused("sensitive-requires-save")?: return .sensitiveRequiresSave
        case .refused("rule-refused")?: return .ruleRefused
        case .refused?: return .couldNotAnswer
        case .notRunning?, .stuck?, .stopped?, .badReply?, nil:
            switch status {
            case .notSet: return .notSet
            case .memoryRefused(let reason):
                if let mapped = Self.memorySettingsRefusal(reason) {
                    return .settingsRefused(mapped)
                }
                return .notSet
            case .versionMismatch(let seen): return .versionMismatch(seen: seen, expected: expectedVersion)
            default: return .engineNotRunning
            }
        }
    }

    nonisolated static func vaultState(_ status: EngineHelperVaultStatus) -> DeskEngineMemoryVaultState {
        switch status {
        case .ready: return .ready
        case .missing: return .missing
        case .locked: return .locked
        case .unreadable: return .unreadable
        }
    }

    nonisolated static func memoryItem(_ card: EngineHelperMemoryCard) -> DeskEngineMemoryItem {
        DeskEngineMemoryItem(
            id: card.id, text: card.text, space: card.space, subject: card.subject,
            shares: card.shares, cloud: card.cloud, sensitive: card.sensitive,
            labelKind: card.label.kind, labelDate: card.label.date, quote: card.quote,
            keptAt: card.keptAt, pinned: card.pinned, historyCount: card.historyCount,
            latestUndoableOpId: card.latestUndoableOpId
        )
    }

    private func show(_ new: DeskEngineState) {
        guard new != state else { return }
        state = new
        onChange?()
        if case .running = new {
            onRunning?()
        }
    }

    nonisolated static func memorySettingsRefusal(_ reason: EngineHelperMemorySettingsRefusal) -> DeskEngineMemorySettingsRefusal? {
        switch reason {
        case .notSet: return nil
        case .invalidPath: return .invalidPath
        case .refusedRealVault: return .realVault
        case .refusedRealMemoryDb: return .realMemoryDb
        case .refusedRealKeychain: return .realKeychain
        }
    }

    nonisolated static func state(_ status: EngineHelperStatus, expectedVersion: Int = EngineHelperContract.version) -> DeskEngineState {
        switch status {
        case .notStarted: return .notStarted
        case .notSet: return .notSet
        case .memoryRefused(let reason):
            if let mapped = Self.memorySettingsRefusal(reason) {
                return .memorySettingsRefused(mapped)
            }
            return .notSet
        case .fenceRefused(let reason):
            return .fenceSettingsRefused(reason.plainWords)
        case .notFound(let path): return .notFound(path: path)
        case .starting: return .starting
        case .running(let version): return .running(version: version)
        case .versionMismatch(let seen): return .versionMismatch(seen: seen, expected: expectedVersion)
        case .stopped: return .stopped
        }
    }
}
