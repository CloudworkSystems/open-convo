import Darwin
import Foundation
import ParticipantProcess
import ParticipantSupervisorCore

/// Where True Convo Test finds the helper, as the owner set it.
public struct EngineHelperSettings: Equatable, Sendable {
    public var nodePath: String
    public var helperPath: String
    /// A separate logbook of invented jobs, never the engine's real one.
    public var logbookPath: String
    /// Owner trial only: start the helper so it never answers.
    public var stopAnswering: Bool

    public init(nodePath: String, helperPath: String, logbookPath: String, stopAnswering: Bool = false) {
        self.nodePath = nodePath
        self.helperPath = helperPath
        self.logbookPath = logbookPath
        self.stopAnswering = stopAnswering
    }

    /// The engine's real logbook, which Test never reads.
    public static var realLogbookPath: String { NSHomeDirectory() + "/.tca/trace.db" }

    /// `path` with links resolved: the file itself if it exists, else its
    /// folder with the name added. Nil for a path that isn't absolute.
    static func resolved(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        func real(_ p: String) -> String? {
            guard let pointer = realpath(p, nil) else { return nil }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        if let full = real(path) { return full }
        let url = URL(fileURLWithPath: path)
        guard let folder = real(url.deletingLastPathComponent().path) else { return url.standardizedFileURL.path }
        return folder + "/" + url.lastPathComponent
    }

    /// Nil when the helper may be started; otherwise the status to show.
    public func refusal(realLogbook: String = EngineHelperSettings.realLogbookPath,
                        fileManager: FileManager = .default) -> EngineHelperStatus? {
        let logbook = logbookPath.trimmingCharacters(in: .whitespaces)
        guard !logbook.isEmpty, let mine = Self.resolved(logbook),
              EngineHelperCommandLineRule.isValidPath(logbook) else { return .notSet }
        if let real = Self.resolved(realLogbook), real == mine { return .notSet }
        guard EngineHelperCommandLineRule.isValidPath(nodePath), fileManager.isExecutableFile(atPath: nodePath) else {
            return .notFound(path: nodePath)
        }
        guard EngineHelperCommandLineRule.isValidPath(helperPath),
              helperPath.hasSuffix(".js") || helperPath.hasSuffix(".mjs"),
              fileManager.fileExists(atPath: helperPath) else { return .notFound(path: helperPath) }
        return nil
    }
}

/// Where the helper's process pieces live on disk, so the app's wiring needs
/// nothing of the participant modules.
public enum EngineHelperPlaces {
    /// The supervisor bundled beside the app's `executable`.
    public static func supervisorPath(besides executable: URL) -> String {
        ParticipantSupervisorLocation.besides(executable: executable)
    }

    /// A private folder named `engine-helper` inside `base`, made if absent:
    /// a real directory (not a link), owned by this user, mode 0700. Each
    /// helper start gets its own new, empty folder under it. Nil when it
    /// can't be made or isn't private.
    public static func prepareWorkParent(in base: URL) -> URL? {
        let url = base.appendingPathComponent("engine-helper", isDirectory: true)
        if mkdir(url.path, 0o700) != 0, errno != EEXIST { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return nil }
        if (info.st_mode & 0o7777) != 0o700 {
            guard chmod(url.path, 0o700) == 0, lstat(url.path, &info) == 0, (info.st_mode & 0o7777) == 0o700 else { return nil }
        }
        return url
    }
}

/// The status line's states (docs/plans/engine-join-runs.md, "When It Goes Wrong").
public enum EngineHelperStatus: Equatable, Sendable {
    case notStarted
    /// The logbook setting is empty or names the real logbook.
    case notSet
    /// Node or the helper isn't at the path set.
    case notFound(path: String)
    case starting
    case running(version: String)
    /// The helper speaks another contract version; nothing is asked.
    case versionMismatch(seen: Int)
    /// Crashed, killed, stuck or sent a bad reply.
    case stopped

    public var line: String {
        switch self {
        case .notStarted: return "Engine: not started"
        case .notSet: return "Engine: not started, set a test logbook"
        case .notFound(let path): return "Engine: not found (tried \(path))"
        case .starting: return "Engine: starting"
        case .running(let version): return "Engine: running (\(version))"
        case .versionMismatch(let seen):
            return "Engine: version \(seen) doesn't match this app's version \(EngineHelperContract.version)"
        case .stopped: return "Engine: stopped"
        }
    }
}

/// One helper process: started, asked one request at a time, stopped. Every
/// failure ends the process and reads as `stopped`; nothing restarts by itself.
public actor EngineHelperConnection {
    public private(set) var status: EngineHelperStatus = .notStarted {
        didSet { if status != oldValue { statusContinuation.yield(status) } }
    }

    /// Every change of `status`, in order, for the one reader that shows it
    /// (the Desk window's status line). Only the newest few are kept.
    public nonisolated let statusChanges: AsyncStream<EngineHelperStatus>
    private nonisolated let statusContinuation: AsyncStream<EngineHelperStatus>.Continuation

    /// Read afresh at every start, so a setting the owner corrects is used
    /// by the next Retry.
    private let currentSettings: @Sendable () -> EngineHelperSettings
    private let supervisorPath: String
    private let workParent: URL
    private let timeout: Duration
    private let realLogbook: String

    private var process: SpawnedParticipant?
    private var folder: ParticipantWorkingFolder?
    private var generation = 0
    private var pending: (id: String, continuation: CheckedContinuation<Data, any Error>)?
    private var groupCleared = false
    // Lifecycle rules, so start and stop can't interleave whatever the callers do:
    // 1. Starts and stops run one at a time, in order (`lifecycleTail`).
    // 2. Starts asked for while one is waiting or running share its result.
    // 3. No start is taken while any Stop is in progress.
    // 4. A Stop cancels the start it found waiting or running (`stopEpoch`),
    //    then runs after it and ends whatever is left.
    /// The last start or stop queued; the next one waits for it.
    private var lifecycleTail: Task<Void, Never>?
    /// The start now waiting or running, shared by every caller meanwhile.
    private var startTask: Task<EngineHelperStatus, Never>?
    /// Stops between their first line and their return.
    private var stopsInProgress = 0
    /// Counts Stops, so a start that was waiting when one arrived gives up.
    private var stopEpoch = 0
    /// True while any Stop is in progress: no request is taken, and the
    /// helper's last lines and its end are expected.
    private var stopping: Bool { stopsInProgress > 0 }
    private var clearedWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// A participant run's stdout allowance counts every byte over the
    /// process's life; a helper lives for many replies, so here it counts the
    /// output since the last request was written: room for one reply (the
    /// limit plus its newline) per request. Anything more, one endless line
    /// or endless short ones, is cut off in the spawner's reader before it is
    /// queued in memory, and reported as the limit reached, which ends the
    /// helper as a bad reply.
    static var limits: ParticipantProcessLimits {
        var limits = ParticipantProcessLimits()
        limits.stdoutBytes = EngineHelperContract.maxReplyBytes + 1
        limits.stdoutBytesPerInput = true
        return limits
    }

    /// `timeout` is how long one reply may take (five seconds in the app).
    public init(settings: EngineHelperSettings, supervisorPath: String, workParent: URL,
                timeout: Duration = .seconds(5), realLogbook: String = EngineHelperSettings.realLogbookPath) {
        self.init(currentSettings: { settings }, supervisorPath: supervisorPath, workParent: workParent,
                  timeout: timeout, realLogbook: realLogbook)
    }

    /// `currentSettings` is asked at every start (the app reads True Convo
    /// Test's settings there); `timeout` is how long one reply may take.
    public init(currentSettings: @escaping @Sendable () -> EngineHelperSettings, supervisorPath: String, workParent: URL,
                timeout: Duration = .seconds(5), realLogbook: String = EngineHelperSettings.realLogbookPath) {
        self.currentSettings = currentSettings
        self.supervisorPath = supervisorPath
        self.workParent = workParent
        self.timeout = timeout
        self.realLogbook = realLogbook
        (statusChanges, statusContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16))
    }

    /// Starts the helper and says hello. Returns the status it ends in.
    @discardableResult
    public func start() async -> EngineHelperStatus {
        // Rule 3: nothing starts while a Stop is in progress.
        if stopping { return status }
        // Rule 2: join the start already waiting or running.
        if let startTask { return await startTask.value }
        if case .running = status { return status }
        let epoch = stopEpoch
        let previous = lifecycleTail
        let task = Task { [weak self] () -> EngineHelperStatus in
            await previous?.value
            guard let self else { return .stopped }
            return await self.startInOrder(epoch: epoch)
        }
        startTask = task
        lifecycleTail = Task { _ = await task.value }
        let result = await task.value
        if startTask == task { startTask = nil }
        return result
    }

    /// One start, run in its turn. `epoch` is the Stop count when it was asked for.
    private func startInOrder(epoch: Int) async -> EngineHelperStatus {
        // Rule 4: a Stop arrived while this start waited its turn.
        guard epoch == stopEpoch else { return status }
        if case .running = status { return status }
        status = .starting
        await endProcess()
        guard epoch == stopEpoch else {
            status = .stopped
            return status
        }
        let settings = currentSettings()
        if let refusal = settings.refusal(realLogbook: realLogbook) {
            status = refusal
            return status
        }
        status = .starting
        let spawned: SpawnedParticipant
        do {
            let made = try ParticipantWorkingFolder.create(under: workParent)
            folder = made
            spawned = try ParticipantProcessSpawner(limits: Self.limits).spawn(EngineHelperProcessLaunch(
                supervisorPath: supervisorPath, nodePath: settings.nodePath, helperPath: settings.helperPath,
                logbookPath: settings.logbookPath, stopAnswering: settings.stopAnswering,
                environment: ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" },
                workingFolder: made))
        } catch {
            _ = folder?.remove()
            folder = nil
            status = .stopped
            return status
        }
        generation += 1
        process = spawned
        groupCleared = false
        let mine = generation
        Task.detached { [weak self] in
            var buffer = Data()
            // After the first line that breaks the contract, nothing more of
            // this helper's output is parsed: the rest is read and dropped, so
            // a flood of lines costs one failure, not one per line.
            var reading = true
            for await event in spawned.events {
                switch event {
                case .stdout(let data):
                    guard reading else { continue }
                    buffer.append(data)
                    while reading, let newline = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer[buffer.startIndex..<newline])
                        buffer.removeSubrange(buffer.startIndex...newline)
                        if line.count > EngineHelperContract.maxReplyBytes {
                            reading = false
                            await self?.failed(.badReply, generation: mine)
                        } else if await self?.received(line, generation: mine) != true {
                            reading = false
                        }
                    }
                    if reading, buffer.count > EngineHelperContract.maxReplyBytes {
                        reading = false
                        await self?.failed(.badReply, generation: mine)
                    }
                    if !reading { buffer = Data() }
                case .stdoutLimitReached:
                    reading = false
                    buffer = Data()
                    await self?.failed(.badReply, generation: mine)
                case .control(.exit), .control(.spawnFailed), .stdoutClosed, .stdoutReadFailed:
                    await self?.failed(.stopped, generation: mine)
                case .control(.cleared):
                    await self?.cleared(generation: mine)
                default:
                    break
                }
            }
            await self?.failed(.stopped, generation: mine)
            await self?.cleared(generation: mine)
        }

        do {
            let hello = try await ask(EngineHelperHello.self, "hello", [:])
            guard hello.contractVersion == EngineHelperContract.version else {
                status = .versionMismatch(seen: hello.contractVersion)
                await endProcess()
                status = .versionMismatch(seen: hello.contractVersion)
                return status
            }
            guard epoch == stopEpoch else {
                await endProcess()
                status = .stopped
                return status
            }
            // The helper may have died right after its hello: its end can be
            // handled before this line runs, and a dead helper is never running.
            guard process === spawned, case .starting = status else {
                await endProcess(onlyGeneration: mine)
                status = .stopped
                return status
            }
            // Version 1 means all four operations; a helper that says
            // otherwise can't be asked what the app needs.
            guard Set(EngineHelperContract.operations).isSubset(of: Set(hello.operations)) else {
                throw EngineHelperError.badReply
            }
            status = .running(version: hello.helperVersion)
        } catch {
            // Whatever ended the handshake (a refusal included), the helper
            // doesn't stay behind.
            await endProcess()
            status = .stopped
        }
        return status
    }

    /// The newest runs, at most `limit` (1 to 200).
    public func listRuns(limit: Int = 50) async throws -> EngineHelperRunList {
        guard case .running = status else { throw EngineHelperError.notRunning }
        return try await ask(EngineHelperRunList.self, "runs.list", ["limit": max(1, min(200, limit))])
    }

    /// One run with its steps and checks.
    public func run(id runId: String) async throws -> EngineHelperRunDetail {
        guard case .running = status else { throw EngineHelperError.notRunning }
        return try await ask(EngineHelperRunDetail.self, "runs.get", ["runId": runId])
    }

    /// Says goodbye and makes sure no process is left: `bye`, then closing
    /// its input, then the supervisor's stop. Returns once the group is
    /// cleared or the supervisor is gone.
    public func stop() async {
        // From here no new request or start is taken, a waiting request
        // fails, and a start in its turn gives up.
        stopsInProgress += 1
        stopEpoch += 1
        fail(.stopped)
        let previous = lifecycleTail
        let task = Task { [weak self] in
            await previous?.value
            await self?.stopInOrder()
        }
        lifecycleTail = task
        await task.value
        stopsInProgress -= 1
    }

    /// One stop, run in its turn, after any start that was ahead of it.
    private func stopInOrder() async {
        if let process,
           let line = EngineHelperCodec.requestLine(id: UUID().uuidString.lowercased(), operation: "bye", payload: [:]) {
            // The bye reply is not waited for: the helper exits after it, and
            // the group clearing is what counts.
            if process.writeInput(line) { _ = await waitCleared(for: .seconds(2)) }
        }
        await endProcess()
        if status != .notSet, !isNotFound { status = .stopped }
    }

    private var isNotFound: Bool {
        if case .notFound = status { return true }
        return false
    }

    // MARK: Requests

    private func ask<T: Decodable>(_ type: T.Type, _ operation: String, _ payload: [String: Any]) async throws -> T {
        guard pending == nil, !stopping, let process else { throw EngineHelperError.notRunning }
        let id = UUID().uuidString.lowercased()
        guard let line = EngineHelperCodec.requestLine(id: id, operation: operation, payload: payload) else {
            throw EngineHelperError.badReply
        }
        let mine = generation
        let limit = timeout
        let reply: Data = try await withCheckedThrowingContinuation { continuation in
            pending = (id, continuation)
            guard process.writeInput(line) else {
                fail(.stopped)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                await self?.timedOut(id: id, generation: mine)
            }
        }
        switch EngineHelperCodec.decode(type, reply, id: id, operation: operation) {
        case .success(let value): return value
        case .failure(.refused(let reason)): throw EngineHelperError.refused(reason)
        case .failure(let error):
            fail(error)
            await endProcess()
            throw error
        }
    }

    /// Hands a reply line to the request waiting for it. False when the
    /// reader should stop parsing this helper's output: the line answered
    /// nothing (which ends the helper), or the helper is already replaced or
    /// being stopped.
    private func received(_ line: Data, generation: Int) -> Bool {
        guard generation == self.generation, !stopping else { return false }
        guard let (_, continuation) = pending else {
            // A line nobody asked for is not the contract.
            fail(.badReply)
            Task { await self.endProcess(onlyGeneration: generation) }
            return false
        }
        pending = nil
        continuation.resume(returning: line)
        return true
    }

    private func timedOut(id: String, generation: Int) async {
        guard generation == self.generation, pending?.id == id else { return }
        fail(.stuck)
        await endProcess(onlyGeneration: generation)
    }

    private func failed(_ error: EngineHelperError, generation: Int) async {
        guard generation == self.generation, !stopping else { return }
        let wasLive = process != nil
        fail(error)
        // Not awaited here: this runs on the output reader's task, which is
        // the one that delivers the clearing endProcess waits for.
        if wasLive { Task { await self.endProcess(onlyGeneration: generation) } }
    }

    /// Fails the waiting request, if any, and marks the helper stopped.
    private func fail(_ error: EngineHelperError) {
        if let (_, continuation) = pending {
            pending = nil
            continuation.resume(throwing: error)
        }
        switch status {
        case .running, .starting: status = .stopped
        default: break
        }
    }

    private func cleared(generation: Int) {
        guard generation == self.generation else { return }
        groupCleared = true
        let waiters = clearedWaiters.values
        clearedWaiters = [:]
        waiters.forEach { $0.resume() }
    }

    /// Waits up to `limit` for the group to clear; true when it did.
    private func waitCleared(for limit: Duration) async -> Bool {
        if groupCleared { return true }
        let key = UUID()
        await withCheckedContinuation { continuation in
            clearedWaiters[key] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                await self?.giveUpWaiting(key)
            }
        }
        return groupCleared
    }

    private func giveUpWaiting(_ key: UUID) {
        clearedWaiters.removeValue(forKey: key)?.resume()
    }

    /// Ends the current process for good: input closed, then the
    /// supervisor's stop, then a wait for the group to clear (bounded by the
    /// supervisor's own stop sequence, about 12 seconds).
    private func endProcess(onlyGeneration: Int? = nil) async {
        // A late cleanup for a process already replaced does nothing.
        if let onlyGeneration, onlyGeneration != generation { return }
        // A request still waiting can't be answered any more.
        if let (_, continuation) = pending {
            pending = nil
            continuation.resume(throwing: EngineHelperError.stopped)
        }
        guard let process else { return }
        process.closeInput()
        process.sendStop()
        if !groupCleared {
            await withCheckedContinuation { continuation in
                if groupCleared { continuation.resume() } else { clearedWaiters[UUID()] = continuation }
            }
        }
        if self.process === process {
            self.process = nil
            _ = folder?.remove()
            folder = nil
        }
    }
}
