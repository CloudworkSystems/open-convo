import CryptoKit
import Darwin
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
    private let pinnedDigestsFileURL: URL?
    /// In-memory approved local model digests keyed by opaque SHA-256 of `(sessionId, modelName)`
    /// (used when `pinnedDigestsFileURL == nil`, and synchronized transactionally when persisted — F9 & F10).
    private var approvedDigests: [String: String] = [:]
    private var activeRuns: [String: LocalChatRun] = [:]
    private var cancelledRunIds: Set<String> = []
    private var cancelAllEpoch: UInt64 = 0

    /// Production initializer: permanently pinned to `OllamaEndpoint.fixed` (`http://127.0.0.1:11434`).
    public init(limits: LocalChatLimits = .contract,
                reservedOutputBytes: Int = LocalOllamaRoomDriver.defaultReservedOutputBytes,
                pinnedDigestsFileURL: URL? = nil) {
        self.client = OllamaClient()
        self.limits = limits
        self.reservedOutputBytes = max(1_024, min(reservedOutputBytes, limits.maxContextInputOutputBytes - 1_024))
        self.pinnedDigestsFileURL = pinnedDigestsFileURL
    }

    /// Internal test initializer for hitting a local fake Ollama HTTP server on a loopback port.
    init(endpoint: OllamaEndpoint,
         requestTimeout: TimeInterval = 5,
         limits: LocalChatLimits = .contract,
         reservedOutputBytes: Int = LocalOllamaRoomDriver.defaultReservedOutputBytes,
         pinnedDigestsFileURL: URL? = nil) {
        self.client = OllamaClient(endpoint: endpoint, requestTimeout: requestTimeout)
        self.limits = limits
        self.reservedOutputBytes = max(1_024, min(reservedOutputBytes, limits.maxContextInputOutputBytes - 1_024))
        self.pinnedDigestsFileURL = pinnedDigestsFileURL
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
        // Requirement #6 (F9 & F10): Hash `(sessionId, targetName)` to an opaque SHA-256 key so
        // no plaintext room ID or model name is ever written outside the encrypted room store, and
        // verify/persist pins transactionally under an exclusive file lock (failing closed on unreadable
        // or unwritable pin stores so a changed model is never silently accepted after restart).
        let opaqueKey = Self.opaquePinKey(sessionId: sessionId, modelName: targetName)
        if let pinError = verifyAndPersistPin(opaqueKey: opaqueKey, digest: entry.digest) {
            return .refused(reason: pinError)
        }

        if isCancelled() {
            return .stopped
        }

        // 3. Register live room runId BEFORE `bind` so single-chat `ParticipantCoordinator.sweepAliases`
        //    never deletes our freshly copied alias mid-turn (F13).
        OllamaLiveRoomAliases.register(runId)
        let alias: String
        switch await client.bind(entry: entry, runId: runId) {
        case .bound(let boundAlias):
            alias = boundAlias
        case .changed:
            OllamaLiveRoomAliases.unregister(runId)
            return .refused(reason: "local-model-changed")
        case .unavailable(let reason):
            OllamaLiveRoomAliases.unregister(runId)
            return .refused(reason: reason.rawValue)
        }

        func finishDeletingAlias(_ outcome: LocalOllamaRoomOutcome) async -> LocalOllamaRoomOutcome {
            _ = await client.deleteAlias(alias)
            OllamaLiveRoomAliases.unregister(runId)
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
                        if collected.utf16.count + chunk.utf16.count > Self.maxRoomReplyChars {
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

    /// Returns an opaque 64-hex SHA-256 key so plaintext room IDs and model names never enter the pin file (F10).
    static func opaquePinKey(sessionId: String, modelName: String) -> String {
        let digest = SHA256.hash(data: Data("v1|\(sessionId)|\(modelName)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Transactional read-check-merge-write pin verification (F9).
    /// Returns `nil` when verified/pinned, or a fixed refusal reason when changed, unreadable, or unsaved.
    private func verifyAndPersistPin(opaqueKey: String, digest: String) -> String? {
        guard let url = pinnedDigestsFileURL else {
            if let existing = approvedDigests[opaqueKey] {
                return existing == digest ? nil : "local-model-changed"
            }
            approvedDigests[opaqueKey] = digest
            return nil
        }

        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        } catch {
            return "local-model-pin-save-failed"
        }

        // Exclusive lock file prevents concurrent processes from overwriting each other's pins (F9).
        let lockURL = dir.appendingPathComponent(".\(url.lastPathComponent).lock")
        let lockFd = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFd >= 0 else { return "local-model-pin-store-unreadable" }
        defer {
            _ = flock(lockFd, LOCK_UN)
            _ = close(lockFd)
        }
        while flock(lockFd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            return "local-model-pin-store-unreadable"
        }

        // Read existing store strictly: ENOENT is a clean first run, ANY other error or malformed JSON fails closed!
        var onDisk: [String: String]
        var st = stat()
        if lstat(url.path, &st) != 0 {
            guard errno == ENOENT else { return "local-model-pin-store-unreadable" }
            onDisk = [:]
        } else {
            guard (st.st_mode & S_IFMT) == S_IFREG else { return "local-model-pin-store-unreadable" }
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return "local-model-pin-store-unreadable" }
            defer { _ = close(fd) }
            var raw = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(fd, &buf, buf.count)
                if n > 0 {
                    raw.append(contentsOf: buf[0..<n])
                    if raw.count > 1_048_576 { return "local-model-pin-store-unreadable" }
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n < 0 {
                    return "local-model-pin-store-unreadable"
                } else {
                    break
                }
            }
            guard let decoded = try? JSONDecoder().decode([String: String].self, from: raw) else {
                return "local-model-pin-store-unreadable"
            }
            onDisk = decoded
        }

        if let existing = onDisk[opaqueKey] ?? approvedDigests[opaqueKey] {
            guard existing == digest else { return "local-model-changed" }
            approvedDigests[opaqueKey] = existing
            return nil
        }

        onDisk[opaqueKey] = digest
        guard let encoded = try? JSONEncoder().encode(onDisk) else {
            return "local-model-pin-save-failed"
        }
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let wfd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard wfd >= 0 else { return "local-model-pin-save-failed" }
        let wrote = encoded.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let n = write(wfd, base.advanced(by: offset), raw.count - offset)
                if n > 0 { offset += n } else if n < 0, errno == EINTR { continue } else { return false }
            }
            return fsync(wfd) == 0
        }
        _ = close(wfd)
        guard wrote, rename(tmp.path, url.path) == 0 else {
            _ = unlink(tmp.path)
            return "local-model-pin-save-failed"
        }
        approvedDigests[opaqueKey] = digest
        return nil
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
