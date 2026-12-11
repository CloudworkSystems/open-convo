import Foundation
import ParticipantProcess

/// Outcome of one toolless local Ollama room-seat turn (`transport: "local-ollama"`).
public enum LocalOllamaRoomOutcome: Equatable, Sendable {
    case replied(String)
    case replyTooLong
    case stopped
    case refused(reason: String)
    case failed(reason: String)
}

/// Runs a single room seat turn against OPEN-CONVO's pinned local-only `OllamaClient`
/// (`http://127.0.0.1:11434`, zero redirects, zero proxies, zero tools).
///
/// Enforces Requirement #4 & #6 on every dispatch and retry:
/// 1. Reads `/api/tags` afresh via `OllamaCatalog.parse` and refuses any `:cloud`,
///    `remote_host`, or `remote_model` entry, or any model whose digest changed from
///    a pinned `<name>@<64-hex-digest>` reference, BEFORE sending any prompt.
/// 2. Binds the exact verified local digest to a per-run alias via `OllamaClient.bind`
///    before sending `/api/chat`, and always deletes that alias on teardown.
/// 3. Enforces a prompt budget strictly inside `LocalChatCore`'s 262,144-byte combined
///    input+output limit, reserving explicit output headroom while preserving the
///    addressed message tail when older room history must be trimmed.
/// 4. Caps replies at 20,000 characters (`replyTooLong`) and supports immediate
///    cancellation via `cancel(runId:)` for Stop, sleep, window close, and quit.
public actor LocalOllamaRoomDriver {
    public static let maxRoomReplyChars = 20_000
    public static let defaultReservedOutputBytes = 65_536
    public static let truncationNotice = "[Earlier room history trimmed to fit local model budget]\n"

    private let client: OllamaClient
    private let limits: LocalChatLimits
    private let reservedOutputBytes: Int
    private var activeRuns: [String: LocalChatRun] = [:]
    private var cancelledRunIds: Set<String> = []
    private var cancelAllEpoch: UInt64 = 0

    /// Production initializer: permanently pinned to `OllamaEndpoint.fixed` (`http://127.0.0.1:11434`).
    public init(limits: LocalChatLimits = .contract,
                reservedOutputBytes: Int = LocalOllamaRoomDriver.defaultReservedOutputBytes) {
        self.client = OllamaClient()
        self.limits = limits
        self.reservedOutputBytes = max(1_024, min(reservedOutputBytes, limits.maxContextInputOutputBytes - 1_024))
    }

    /// Internal test initializer for hitting a local fake Ollama HTTP server on a loopback port.
    init(endpoint: OllamaEndpoint,
         requestTimeout: TimeInterval = 5,
         limits: LocalChatLimits = .contract,
         reservedOutputBytes: Int = LocalOllamaRoomDriver.defaultReservedOutputBytes) {
        self.client = OllamaClient(endpoint: endpoint, requestTimeout: requestTimeout)
        self.limits = limits
        self.reservedOutputBytes = max(1_024, min(reservedOutputBytes, limits.maxContextInputOutputBytes - 1_024))
    }

    /// Cancels an active local Ollama turn immediately (Stop / window close / sleep / quit).
    public func cancel(runId: String) {
        cancelledRunIds.insert(runId)
        activeRuns[runId]?.stop()
    }

    /// Cancels every currently running or pre-stream (`catalog()`/`bind()`) local Ollama turn.
    public func cancelAll() {
        cancelAllEpoch &+= 1
        for (runId, run) in activeRuns {
            cancelledRunIds.insert(runId)
            run.stop()
        }
    }

    /// Trims `prompt` to fit strictly within `maxPromptBytes` UTF-8 bytes while preserving
    /// the tail (which carries the addressed message and reply instructions).
    public static func fitPromptWithinBudget(_ prompt: String, maxPromptBytes: Int) -> String {
        guard maxPromptBytes > 0 else { return "" }
        if prompt.utf8.count <= maxPromptBytes {
            return prompt
        }
        let notice = truncationNotice
        let noticeBytes = notice.utf8.count
        let tailBudget = max(0, maxPromptBytes - noticeBytes)
        if tailBudget == 0 {
            return prefixUTF8(prompt, maxBytes: maxPromptBytes)
        }
        let tail = suffixUTF8(prompt, maxBytes: tailBudget)
        return notice + tail
    }

    /// Runs one verified local-only Ollama seat turn.
    /// `runId` must be a lowercase UUIDv4 string (used for the per-run `OllamaAlias`).
    public func runTurn(runId: String,
                        sessionId: String,
                        requestedModel: String?,
                        prompt: String) async -> LocalOllamaRoomOutcome {
        let startEpoch = cancelAllEpoch
        defer {
            activeRuns.removeValue(forKey: runId)
            cancelledRunIds.remove(runId)
        }

        func isCancelled() -> Bool {
            cancelledRunIds.contains(runId) || cancelAllEpoch != startEpoch
        }

        if isCancelled() {
            return .stopped
        }

        // 1. Validate requested model string (required for local-ollama seat).
        let trimmedModel = (requestedModel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            return .refused(reason: "local-model-missing")
        }
        let (targetName, pinnedDigest) = Self.parseModelSpec(trimmedModel)
        guard !targetName.isEmpty else {
            return .refused(reason: "local-model-missing")
        }
        if targetName.lowercased().hasSuffix(":cloud") {
            return .refused(reason: "local-model-cloud-refused")
        }

        // 2. Read `/api/tags` afresh via OllamaCatalog and verify the model is genuinely local.
        let catalog = await client.catalog()
        if isCancelled() {
            return .stopped
        }
        let entries: [LocalModelEntry]
        switch catalog {
        case .ready(let list):
            entries = list
        case .unavailable(let reason):
            return .refused(reason: reason.rawValue)
        }

        guard let entry = entries.first(where: { $0.name == targetName }) else {
            return .refused(reason: "local-model-not-found")
        }
        guard entry.isLocal else {
            return .refused(reason: "local-model-cloud-refused")
        }
        if let pinnedDigest, entry.digest != pinnedDigest {
            return .refused(reason: "local-model-changed")
        }

        if isCancelled() {
            return .stopped
        }

        // 3. Bind the exact digest to a per-run alias so the model cannot swap mid-flight.
        let alias: String
        switch await client.bind(entry: entry, runId: runId) {
        case .bound(let boundAlias):
            alias = boundAlias
        case .changed:
            return .refused(reason: "local-model-changed")
        case .unavailable(let reason):
            return .refused(reason: reason.rawValue)
        }

        func finishDeletingAlias(_ outcome: LocalOllamaRoomOutcome) async -> LocalOllamaRoomOutcome {
            _ = await client.deleteAlias(alias)
            return outcome
        }

        if isCancelled() {
            return await finishDeletingAlias(.stopped)
        }

        // 4. Enforce prompt budget inside LocalChatCore's 262,144-byte combined budget,
        //    reserving explicit output headroom while preserving the addressed message.
        let maxPromptBytes = max(1_024, limits.maxContextInputOutputBytes - reservedOutputBytes)
        let boundedPrompt = Self.fitPromptWithinBudget(prompt, maxPromptBytes: maxPromptBytes)
        let inputBytes = boundedPrompt.utf8.count
        let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let identity = ParticipantRunIdentity(runId: runId, sessionId: sessionId, createdAtMillis: nowMillis)
        let request = LocalChatRequest(
            identity: identity,
            alias: alias,
            context: [],
            inputChunks: [boundedPrompt],
            contextBytes: 0,
            inputBytes: inputBytes,
            preparedBytes: inputBytes + 512
        )

        let run = LocalChatRun.start(request, endpoint: client.endpoint, clock: SystemParticipantClock(), limits: limits)
        activeRuns[runId] = run
        if isCancelled() {
            run.stop()
        }

        var collected = ""
        var exceededRoomCharCap = false
        var terminal: ParticipantEvent?

        for await update in run.updates {
            switch update {
            case .event(let event):
                if event.type == .text, let chunk = event.text {
                    if !exceededRoomCharCap {
                        if collected.count + chunk.count > Self.maxRoomReplyChars {
                            exceededRoomCharCap = true
                            run.stop()
                        } else {
                            collected.append(chunk)
                        }
                    }
                }
            case .terminal(let event, _):
                terminal = event
            case .cleanupReleased, .groupCleared, .cleanupRetryUncleared, .overflowObserved:
                break
            }
        }

        if exceededRoomCharCap {
            return await finishDeletingAlias(.replyTooLong)
        }
        guard let terminal else {
            return await finishDeletingAlias(isCancelled() ? .stopped : .failed(reason: "local-chat-incomplete"))
        }
        switch terminal.type {
        case .completed:
            return await finishDeletingAlias(.replied(collected))
        case .stopped:
            return await finishDeletingAlias(.stopped)
        case .failed:
            if terminal.reason == "reply-too-long" {
                return await finishDeletingAlias(.replyTooLong)
            }
            return await finishDeletingAlias(.failed(reason: terminal.reason ?? "local-chat-failed"))
        default:
            return await finishDeletingAlias(.failed(reason: "local-chat-unexpected-terminal"))
        }
    }

    private static func parseModelSpec(_ raw: String) -> (name: String, digest: String?) {
        if let at = raw.lastIndex(of: "@") {
            let name = String(raw[..<at])
            let digest = String(raw[raw.index(after: at)...])
            if digest.utf8.count == 64,
               digest.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) {
                return (name, digest)
            }
        }
        return (raw, nil)
    }

    private static func prefixUTF8(_ text: String, maxBytes: Int) -> String {
        var result = ""
        var used = 0
        for scalar in text.unicodeScalars {
            let width = UTF8.width(scalar)
            if used + width > maxBytes { break }
            result.unicodeScalars.append(scalar)
            used += width
        }
        return result
    }

    private static func suffixUTF8(_ text: String, maxBytes: Int) -> String {
        var scalars: [UnicodeScalar] = []
        var used = 0
        for scalar in text.unicodeScalars.reversed() {
            let width = UTF8.width(scalar)
            if used + width > maxBytes { break }
            scalars.append(scalar)
            used += width
        }
        scalars.reverse()
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars)
        return String(out)
    }
}
