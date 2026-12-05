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
public final class EngineHelperDeskControls: DeskEngineStatusControlling, DeskEngineRunsProviding {
    public private(set) var state: DeskEngineState = .notStarted
    public private(set) var isRetrying = false
    public var onChange: (@MainActor () -> Void)?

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
                self.show(Self.state(status))
            }
        }
    }

    deinit {
        watching?.cancel()
    }

    /// The one start made without the owner asking: when the app opens the
    /// Desk in True Convo Test.
    public func start() async {
        show(Self.state(await connection.start()))
    }

    public func retry() async {
        guard !isRetrying else { return }
        isRetrying = true
        onChange?()
        let status = await connection.start()
        isRetrying = false
        state = Self.state(status)
        onChange?()
    }

    /// Quit and window close: says goodbye and leaves no process behind.
    public func shutDown() async {
        await connection.stop()
        show(Self.state(await connection.status))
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

    private func show(_ new: DeskEngineState) {
        guard new != state else { return }
        state = new
        onChange?()
    }

    nonisolated static func state(_ status: EngineHelperStatus) -> DeskEngineState {
        switch status {
        case .notStarted: return .notStarted
        case .notSet: return .notSet
        case .notFound(let path): return .notFound(path: path)
        case .starting: return .starting
        case .running(let version): return .running(version: version)
        case .versionMismatch(let seen): return .versionMismatch(seen: seen, expected: EngineHelperContract.version)
        case .stopped: return .stopped
        }
    }
}
