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
public final class EngineHelperDeskControls: DeskEngineStatusControlling {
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
