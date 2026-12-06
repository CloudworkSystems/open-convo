import Darwin
import DeskHost
import Foundation
import ParticipantProcess
import ParticipantSupervisorCore

/// Where True Convo Test finds the first-run helper and its test folders, as
/// the owner set them.
public struct FirstRunHelperSettings: Equatable, Sendable {
    public var nodePath: String
    public var helperPath: String
    /// The test first-run folder (`--dir`), never the engine's real one.
    public var dirPath: String
    /// The test memory folder (`--vault`), never the engine's real one.
    public var vaultPath: String

    public init(nodePath: String, helperPath: String, dirPath: String, vaultPath: String) {
        self.nodePath = nodePath
        self.helperPath = helperPath
        self.dirPath = dirPath
        self.vaultPath = vaultPath
    }

    /// The engine's real first-run folder, which Test never uses.
    public static var realDirPath: String { NSHomeDirectory() + "/.tca/first-run" }
    /// The engine's real memory folder, which Test never uses.
    public static var realVaultPath: String { NSHomeDirectory() + "/.tca/memory-vault" }

    /// `path` with links resolved: the item itself if it exists, else its
    /// nearest existing folder with the rest added. Nil for a path that isn't
    /// absolute.
    static func resolved(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        var url = URL(fileURLWithPath: path).standardizedFileURL
        var rest: [String] = []
        while true {
            if let pointer = realpath(url.path, nil) {
                defer { free(pointer) }
                return ([String(cString: pointer)] + rest.reversed()).joined(separator: "/")
                    .replacingOccurrences(of: "//", with: "/")
            }
            guard url.path != "/" else { return path }
            rest.append(url.lastPathComponent)
            url.deleteLastPathComponent()
        }
    }

    /// True when `path` resolves to `real` or to something inside it.
    static func isWithin(_ path: String, _ real: String) -> Bool {
        guard let mine = resolved(path), let theirs = resolved(real) else { return false }
        return mine == theirs || mine.hasPrefix(theirs + "/")
    }

    /// True when the helper may be started with these settings: every path
    /// set, absolute and valid on the pinned command line; Node executable;
    /// the helper a `.js` or `.mjs` file that exists; and neither folder,
    /// with links resolved, the engine's real first-run or memory folder,
    /// anything inside them, or a folder that holds one of them.
    public func isAllowed(realDir: String = FirstRunHelperSettings.realDirPath,
                          realVault: String = FirstRunHelperSettings.realVaultPath,
                          fileManager: FileManager = .default) -> Bool {
        let paths = [nodePath, helperPath, dirPath, vaultPath]
        guard paths.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty && EngineHelperCommandLineRule.isValidPath($0) })
        else { return false }
        // Neither inside a real folder nor around one: the helper keeps its
        // records beside the first-run folder's own files, so a folder that
        // holds a real one (`~/.tca`, the home folder) would reach real data.
        for folder in [dirPath, vaultPath] {
            for real in [realDir, realVault] where Self.isWithin(folder, real) || Self.isWithin(real, folder) {
                return false
            }
        }
        guard fileManager.isExecutableFile(atPath: nodePath),
              helperPath.hasSuffix(".js") || helperPath.hasSuffix(".mjs"), fileManager.fileExists(atPath: helperPath) else {
            return false
        }
        return FirstRunHelperCommandLineRule.isPinned(binary: nodePath, arguments: FirstRunHelperCommandLineRule.arguments(
            helperPath: helperPath, dirPath: dirPath, vaultPath: vaultPath))
    }
}

/// The first-run helper: started on the first request, asked one request at
/// a time, ended on any failure, and never restarted by itself (a later
/// request from the person starts it again). Stopped with `bye` at quit.
public actor FirstRunHelperConnection: FirstRunAsking {
    /// Why a request got no reply.
    enum Failure: Error {
        case timeout
        case stopped
    }

    /// The process the app's quit reaches without waiting on this actor.
    final class Live: @unchecked Sendable {
        private let lock = NSLock()
        private var process: SpawnedParticipant?
        private var quitting = false

        func set(_ process: SpawnedParticipant?) { lock.withLock { self.process = process } }
        var isQuitting: Bool { lock.withLock { quitting } }

        /// Marks the quit and returns the process, if any.
        func quit() -> SpawnedParticipant? {
            lock.withLock {
                quitting = true
                return process
            }
        }
    }

    private let settings: FirstRunHelperSettings
    private let supervisorPath: String
    private let workParent: URL
    private let waits: FirstRunHelperWaits
    private let allowed: Bool
    /// Nil: this process's own environment, read at each start.
    private let environment: [String: String]?
    nonisolated let live = Live()

    private var process: SpawnedParticipant?
    private var folder: ParticipantWorkingFolder?
    private var generation = 0
    /// One request (or a start) at a time; another is refused `first-run-busy`.
    private var busy = false
    /// Whether this helper process has answered a `setup.check`. Each helper
    /// process detects the AI tools afresh, so a request that asks an AI is
    /// taken only after the page has read that process's own setup report
    /// (and so names the tool and billing that are true now).
    private var setupChecked = false
    private var pending: (id: String, continuation: CheckedContinuation<Data, any Error>)?
    private var groupCleared = false
    private var clearedWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// A participant run's output allowance counts every byte over the
    /// process's life; a helper lives for many replies, so here it counts the
    /// output since the last request was written: room for one reply (the
    /// limit plus its newline) per request, as for the engine helper.
    /// Anything more, one endless line or endless short ones, is cut off in
    /// the spawner's reader before it is queued in memory, and reported as
    /// the limit reached, which ends the helper.
    static var limits: ParticipantProcessLimits {
        var limits = ParticipantProcessLimits()
        limits.stdoutBytes = FirstRunHelperContract.maxReplyBytes + 1
        limits.stdoutBytesPerInput = true
        return limits
    }

    /// `realDir` and `realVault` are the engine's real folders (tests give
    /// invented ones). `environment` nil passes this process's own.
    public init(settings: FirstRunHelperSettings, supervisorPath: String, workParent: URL,
                waits: FirstRunHelperWaits = FirstRunHelperWaits(),
                realDir: String = FirstRunHelperSettings.realDirPath, realVault: String = FirstRunHelperSettings.realVaultPath,
                environment: [String: String]? = nil) {
        self.settings = settings
        self.supervisorPath = supervisorPath
        self.workParent = workParent
        self.waits = waits
        self.environment = environment
        allowed = settings.isAllowed(realDir: realDir, realVault: realVault)
    }

    /// Whether the settings were accepted; when false every request is
    /// refused `first-run-off` and nothing is started.
    public nonisolated var isOn: Bool { allowed }

    // MARK: Requests

    public func ask(_ request: FirstRunRequest, body: [String: JSONValue]) async -> FirstRunAnswer {
        guard allowed else { return .refused(.off) }
        guard !live.isQuitting else { return .refused(.stopped) }
        guard !busy else { return .refused(.busy) }
        busy = true
        defer { busy = false }
        let asksAI = request == .interviewAnswer || request == .laterAnswer || request == .roomAsk
        // No helper, or one whose setup report the page hasn't read: nothing
        // is sent and nothing is started. The page's next `setup.check`
        // starts the helper and shows what it found.
        if asksAI, process == nil || !setupChecked { return .refused(.stopped) }
        if process == nil {
            switch await start() {
            case .ready: break
            case .tookTooLong: return .refused(.timeout)
            case .stopped: return .refused(.stopped)
            }
        }
        let id = UUID().uuidString.lowercased()
        let line = FirstRunHelperCodec.requestLine(id: id, operation: request.rawValue, payload: body)
        guard line.count <= FirstRunHelperContract.maxRequestBytes else { return .refused("payload-too-large") }
        do {
            let reply = try await send(line, id: id, wait: waits.wait(for: request))
            switch FirstRunHelperCodec.read(reply, id: id, operation: request.rawValue) {
            case .ok(let fields):
                if request == .setupCheck { setupChecked = true }
                return .reply(fields)
            case .refused(let reason): return .refused(reason)
            case .bad:
                await endProcess()
                return .refused(.stopped)
            }
        } catch Failure.timeout {
            return .refused(.timeout)
        } catch {
            return .refused(.stopped)
        }
    }

    /// How a start ended.
    private enum Started {
        case ready
        /// No answer to `hello` within the short wait.
        case tookTooLong
        case stopped
    }

    /// Starts the helper and says hello; `ready` when it answered as contract
    /// version 2 with every operation the app sends. Anything else leaves no
    /// process behind.
    private func start() async -> Started {
        let spawned: SpawnedParticipant
        do {
            let made = try ParticipantWorkingFolder.create(under: workParent)
            folder = made
            let entries = (environment ?? ProcessInfo.processInfo.environment).map { "\($0.key)=\($0.value)" }
            spawned = try ParticipantProcessSpawner(limits: Self.limits).spawn(FirstRunHelperProcessLaunch(
                supervisorPath: supervisorPath, nodePath: settings.nodePath, helperPath: settings.helperPath,
                dirPath: settings.dirPath, vaultPath: settings.vaultPath, environment: entries, workingFolder: made))
        } catch {
            _ = folder?.remove()
            folder = nil
            return .stopped
        }
        generation += 1
        process = spawned
        setupChecked = false
        live.set(spawned)
        groupCleared = false
        let mine = generation
        Task.detached { [weak self] in
            var buffer = Data()
            reading: for await event in spawned.events {
                switch event {
                case .stdout(let data):
                    buffer.append(data)
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer[buffer.startIndex..<newline])
                        buffer.removeSubrange(buffer.startIndex...newline)
                        guard line.count <= FirstRunHelperContract.maxReplyBytes else {
                            buffer.removeAll()
                            await self?.failed(generation: mine)
                            continue reading
                        }
                        await self?.received(line, generation: mine)
                    }
                    if buffer.count > FirstRunHelperContract.maxReplyBytes {
                        buffer.removeAll()
                        await self?.failed(generation: mine)
                    }
                case .stdoutLimitReached, .control(.exit), .control(.spawnFailed), .stdoutClosed, .stdoutReadFailed:
                    await self?.failed(generation: mine)
                case .control(.cleared):
                    await self?.cleared(generation: mine)
                default:
                    break
                }
            }
            await self?.failed(generation: mine)
            await self?.cleared(generation: mine)
        }

        let id = UUID().uuidString.lowercased()
        do {
            let reply = try await send(FirstRunHelperCodec.requestLine(id: id, operation: "hello", payload: [:]),
                                       id: id, wait: waits.short)
            if case .ok(let fields) = FirstRunHelperCodec.read(reply, id: id, operation: "hello"),
               fields["contractVersion"]?.safeIntegerValue == FirstRunHelperContract.version,
               FirstRunHelperContract.offersEveryOperation(fields["operations"]) {
                return .ready
            }
        } catch Failure.timeout {
            // `send` already ended the process. The person is told it took
            // too long, as for any later request.
            return .tookTooLong
        } catch {}
        // A refusal, another version, a missing operation, a bad reply, a
        // crash or no reply: the
        // helper doesn't stay behind.
        await endProcess()
        return .stopped
    }

    /// Writes one request line and waits up to `wait` for its line. A
    /// request past its time ends the process group.
    private func send(_ line: Data, id: String, wait: Duration) async throws -> Data {
        guard pending == nil, let process else { throw Failure.stopped }
        let mine = generation
        do {
            return try await withCheckedThrowingContinuation { continuation in
                pending = (id, continuation)
                guard process.writeInput(line) else {
                    fail(Failure.stopped)
                    return
                }
                Task { [weak self] in
                    try? await Task.sleep(for: wait)
                    await self?.timedOut(id: id, generation: mine)
                }
            }
        } catch Failure.timeout {
            await endProcess(onlyGeneration: mine)
            throw Failure.timeout
        } catch {
            await endProcess(onlyGeneration: mine)
            throw error
        }
    }

    private func received(_ line: Data, generation: Int) {
        guard generation == self.generation else { return }
        guard let (_, continuation) = pending else {
            // A line nobody asked for is not the contract.
            Task { await self.endProcess(onlyGeneration: generation) }
            return
        }
        pending = nil
        continuation.resume(returning: line)
    }

    private func timedOut(id: String, generation: Int) {
        guard generation == self.generation, pending?.id == id else { return }
        fail(Failure.timeout)
    }

    /// The process ended or broke the line limit: a waiting request fails,
    /// and the process is ended (not awaited here: this runs on the reader's
    /// task, which delivers the clearing `endProcess` waits for).
    private func failed(generation: Int) {
        guard generation == self.generation else { return }
        let hadWaiter = pending != nil
        fail(Failure.stopped)
        if !hadWaiter, process != nil { Task { await self.endProcess(onlyGeneration: generation) } }
    }

    private func fail(_ failure: Failure) {
        if let (_, continuation) = pending {
            pending = nil
            continuation.resume(throwing: failure)
        }
    }

    private func cleared(generation: Int) {
        guard generation == self.generation else { return }
        groupCleared = true
        let waiters = clearedWaiters.values
        clearedWaiters = [:]
        waiters.forEach { $0.resume() }
    }

    // MARK: Stopping

    /// The app's quit, from the main thread without waiting: no request is
    /// taken from here, and the helper is sent `bye` and its input closed,
    /// so it saves and exits by itself. The supervisor ends whatever is left
    /// once the app is gone.
    public nonisolated func sayByeAtQuit() {
        guard let process = live.quit() else { return }
        process.writeInput(FirstRunHelperCodec.requestLine(id: UUID().uuidString.lowercased(), operation: "bye", payload: [:]))
        process.closeInput()
    }

    /// The same, waited for: `bye`, then up to the short wait for the group
    /// to clear, then the supervisor's stop. Returns once no process is left.
    public func stop() async {
        _ = live.quit()
        fail(Failure.stopped)
        if let process {
            let bye = FirstRunHelperCodec.requestLine(id: UUID().uuidString.lowercased(), operation: "bye", payload: [:])
            if process.writeInput(bye) { _ = await waitCleared(for: waits.short) }
        }
        await endProcess()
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

    /// Ends the current process for good: input closed, the supervisor's
    /// stop (it ends the helper's whole process group), then a wait for the
    /// group to clear, bounded by the supervisor's own stop sequence.
    private func endProcess(onlyGeneration: Int? = nil) async {
        if let onlyGeneration, onlyGeneration != generation { return }
        fail(Failure.stopped)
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
            live.set(nil)
            _ = folder?.remove()
            folder = nil
        }
    }
}
