import Foundation
import LocalModelRoute
import TrueConvoIdentity

/// Bridges OPEN-CONVO's local-only `LocalOllamaRoomDriver` into `EngineJoin` for
/// True Convo Test only (returns `nil` for the real shipping app), keeping
/// `EngineHelperClient` and `EngineHelperAppWiring` free of any `LocalModelRoute`
/// link dependency so `mac-manifest.test.mjs` and `ProcessLauncherTests` stay untouched.
public struct ParticipantRoomLocalRunner: Sendable {
    public enum Result: Equatable, Sendable {
        case replied(String)
        case replyTooLong
        case stopped
        case refused(String)
        case failed(String)
    }

    private let driver: LocalOllamaRoomDriver

    init(driver: LocalOllamaRoomDriver) {
        self.driver = driver
    }

    public func runTurn(runId: String,
                        sessionId: String,
                        requestedModel: String?,
                        prompt: String) async -> Result {
        switch await driver.runTurn(runId: runId, sessionId: sessionId, requestedModel: requestedModel, prompt: prompt) {
        case .replied(let body): return .replied(body)
        case .replyTooLong: return .replyTooLong
        case .stopped: return .stopped
        case .refused(let reason): return .refused(reason)
        case .failed(let reason): return .failed(reason)
        }
    }

    public func cancel(runId: String) async {
        await driver.cancel(runId: runId)
    }

    public func cancelAll() async {
        await driver.cancelAll()
    }
}

public enum ParticipantRoomBridge {
    /// Returns a pinned `127.0.0.1:11434` local-only Ollama room runner in True Convo Test only;
    /// returns `nil` in the real shipping app.
    public static func makeLocalRunner(for identity: AppIdentity,
                                       pinnedDigestsFileURL: URL? = nil) -> ParticipantRoomLocalRunner? {
        guard identity.kind == .test, identity.bundleIdentifier == AppIdentity.testBundleIdentifier else {
            return nil
        }
        return ParticipantRoomLocalRunner(driver: LocalOllamaRoomDriver(pinnedDigestsFileURL: pinnedDigestsFileURL))
    }
}
