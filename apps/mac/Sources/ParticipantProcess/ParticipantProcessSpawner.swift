import Darwin
import Foundation
import ParticipantSupervisorCore

/// One run's process, before it starts. The command line is not free-form:
/// the spawner builds the pinned one (`ParticipantCommandLine`) around
/// `model`, and the folder is one `ParticipantWorkingFolder.create` made.
public struct ParticipantProcessLaunch: Sendable {
    /// The bundled supervisor (`ParticipantSupervisorLocation`).
    public var supervisorPath: String
    /// The CLI binary. Always injected; nothing here resolves it.
    public var cliPath: String
    /// The build's pinned model, the only variable part of the command line.
    public var model: String
    /// `NAME=value` entries (`ParticipantEnvironment.build`).
    public var environment: [String]
    /// The run's empty 0700 folder.
    public var workingFolder: ParticipantWorkingFolder
    /// Written to the CLI's stdin, which is then closed.
    public var input: Data

    public init(supervisorPath: String, cliPath: String, model: String,
                environment: [String], workingFolder: ParticipantWorkingFolder, input: Data) {
        self.supervisorPath = supervisorPath
        self.cliPath = cliPath
        self.model = model
        self.environment = environment
        self.workingFolder = workingFolder
        self.input = input
    }

    /// Exactly what the supervisor is asked to run after the binary path.
    public var arguments: [String] { ParticipantCommandLine.arguments(model: model) }
}

/// The engine helper's process, before it starts (docs/plans/engine-join-runs.md,
/// "Revision, November 29"). The supervisor runs the system's network block,
/// which runs `node <helper> --db <logbook>`; nothing else varies. Unlike a
/// participant launch, standard input stays open: the client writes one
/// request line at a time (`SpawnedParticipant.writeInput`) and closes it
/// with `closeInput`.
/// Isolated Contract v2 memory arguments passed to `engine-helper` in True Convo Test
/// (docs/plans/engine-join-memory.md). Nil means Contract v1 (Runs only).
public struct EngineHelperMemoryLaunch: Equatable, Sendable {
    public var vaultDir: String
    public var memoryDbPath: String
    public var keysMode: String

    public init(vaultDir: String, memoryDbPath: String, keysMode: String = "test-keychain") {
        self.vaultDir = vaultDir
        self.memoryDbPath = memoryDbPath
        self.keysMode = keysMode
    }
}

/// Isolated Contract v4 meeting rooms arguments passed to `engine-helper` in True Convo Test
/// (docs/plans/engine-join-rooms.md). Nil preserves Contract v1, v2, or v3 startup.
public struct EngineHelperRoomsLaunch: Equatable, Sendable {
    public var roomsDir: String
    public var keysMode: String

    public init(roomsDir: String, keysMode: String = "test-keychain") {
        self.roomsDir = roomsDir
        self.keysMode = keysMode
    }
}

/// Isolated Contract v5 build store arguments passed to `engine-helper` in True Convo Test
/// (docs/plans/engine-join-factory.md). Nil preserves Contract v1, v2, v3, or v4 startup.
public struct EngineHelperFactoryLaunch: Equatable, Sendable {
    public var factoryDir: String
    public var keysMode: String

    public init(factoryDir: String, keysMode: String = "test-keychain") {
        self.factoryDir = factoryDir
        self.keysMode = keysMode
    }
}

public struct EngineHelperProcessLaunch: Sendable {
    /// The bundled supervisor (`ParticipantSupervisorLocation`).
    public var supervisorPath: String
    /// Node, at the absolute path the owner set. Nothing here resolves it.
    public var nodePath: String
    /// The helper's entry file, at the absolute path the owner set.
    public var helperPath: String
    /// The test logbook, always passed: the helper's own default is never used.
    public var logbookPath: String
    /// Optional Contract v2 memory paths + key mode; nil starts Contract v1.
    public var memory: EngineHelperMemoryLaunch?
    /// Optional Contract v3 fence paths + key mode; when set alongside `memory`, starts Contract v3.
    public var fence: EngineHelperFenceLaunch?
    /// Optional Contract v4 meeting rooms path + key mode; when set alongside `memory` and `fence`, starts Contract v4.
    public var rooms: EngineHelperRoomsLaunch?
    /// Optional Contract v5 build store path + key mode; when set alongside `memory`, `fence`, and `rooms`, starts Contract v5.
    public var factory: EngineHelperFactoryLaunch?
    /// Owner trial only: the helper reads and never answers.
    public var stopAnswering: Bool
    /// `NAME=value` entries; the supervisor's environment rule applies.
    public var environment: [String]
    /// An empty 0700 folder.
    public var workingFolder: ParticipantWorkingFolder

    public init(supervisorPath: String, nodePath: String, helperPath: String, logbookPath: String,
                memory: EngineHelperMemoryLaunch? = nil,
                fence: EngineHelperFenceLaunch? = nil,
                rooms: EngineHelperRoomsLaunch? = nil,
                factory: EngineHelperFactoryLaunch? = nil,
                stopAnswering: Bool = false, environment: [String], workingFolder: ParticipantWorkingFolder) {
        self.supervisorPath = supervisorPath
        self.nodePath = nodePath
        self.helperPath = helperPath
        self.logbookPath = logbookPath
        self.memory = memory
        self.fence = fence
        self.rooms = rooms
        self.factory = factory
        self.stopAnswering = stopAnswering
        self.environment = environment
        self.workingFolder = workingFolder
    }

    /// The binary the supervisor spawns.
    public var binary: String { NetworkBlockRule.toolPath }
    /// Exactly what the supervisor is asked to run after the binary path.
    public var arguments: [String] {
        if let memory, let fence, let rooms, let factory {
            return EngineHelperCommandLineRule.argumentsV5(
                nodePath: nodePath, helperPath: helperPath, logbookPath: logbookPath,
                vaultDir: memory.vaultDir, memoryDbPath: memory.memoryDbPath,
                decisionsDir: fence.decisionsDir, decisionsStorePath: fence.decisionsStorePath,
                snapshotsDir: fence.snapshotsDir, roomsDir: rooms.roomsDir,
                factoryDir: factory.factoryDir, keysMode: factory.keysMode,
                stopAnswering: stopAnswering)
        }
        if let memory, let fence, let rooms {
            return EngineHelperCommandLineRule.argumentsV4(
                nodePath: nodePath, helperPath: helperPath, logbookPath: logbookPath,
                vaultDir: memory.vaultDir, memoryDbPath: memory.memoryDbPath,
                decisionsDir: fence.decisionsDir, decisionsStorePath: fence.decisionsStorePath,
                snapshotsDir: fence.snapshotsDir, roomsDir: rooms.roomsDir,
                keysMode: rooms.keysMode, stopAnswering: stopAnswering)
        }
        if let memory, let fence {
            return EngineHelperCommandLineRule.argumentsV3(
                nodePath: nodePath, helperPath: helperPath, logbookPath: logbookPath,
                vaultDir: memory.vaultDir, memoryDbPath: memory.memoryDbPath,
                decisionsDir: fence.decisionsDir, decisionsStorePath: fence.decisionsStorePath,
                snapshotsDir: fence.snapshotsDir, keysMode: fence.keysMode,
                stopAnswering: stopAnswering)
        }
        if let memory {
            return EngineHelperCommandLineRule.argumentsV2(
                nodePath: nodePath, helperPath: helperPath, logbookPath: logbookPath,
                vaultDir: memory.vaultDir, memoryDbPath: memory.memoryDbPath, keysMode: memory.keysMode,
                stopAnswering: stopAnswering)
        }
        return EngineHelperCommandLineRule.arguments(nodePath: nodePath, helperPath: helperPath,
                                                     logbookPath: logbookPath, stopAnswering: stopAnswering)
    }
}

/// What the spawner does with the process's standard input.
enum ParticipantInput: Sendable {
    /// Write these bytes, then close it (every participant run).
    case once(Data)
    /// Keep it open for `writeInput`, until `closeInput` or the supervisor exits.
    case open
}

/// How much output is kept in memory. Bytes past a bound are read and
/// dropped, so a runaway CLI can neither grow memory nor block on a full pipe.
public struct ParticipantProcessLimits: Equatable, Sendable {
    public var stdoutBytes = 32 * 1_048_576
    /// False (every participant run): `stdoutBytes` counts the whole run.
    /// True (the engine helper, which lives for many replies): it counts the
    /// output since the last `writeInput`, so each request buys room for one
    /// reply and no more. Output past it, one endless line or endless short
    /// ones, is cut off in the reader, before anything is queued for the
    /// reader of `events`.
    public var stdoutBytesPerInput = false
    public var stderrBytes = 65_536
    public var readChunk = 65_536

    public init() {}
}

/// What the spawned process reports, in arrival order per source. Sources
/// are independent: a control message can overtake stdout bytes written
/// earlier, which is why the reader waits for stdout EOF before trusting an
/// exit.
///
/// Each output pipe's reading ends exactly once: with `…Closed` at a real
/// EOF (`read` returned 0, so no process holds a write end any more), or
/// with `…ReadFailed` when `read` failed with anything but EINTR. A failed
/// read is never EOF: the app closes its read end, which proves nothing
/// about the writers, and bytes may still be in the pipe unread.
public enum ParticipantProcessEvent: Equatable, Sendable {
    case control(SupervisorMessage)
    /// The control socket reached EOF: the supervisor exited or was lost.
    case controlClosed
    case stdout(Data)
    /// Bytes past `ParticipantProcessLimits.stdoutBytes` are being dropped.
    case stdoutLimitReached
    /// stdout reached EOF.
    case stdoutClosed(totalBytes: Int)
    /// Reading stdout failed before EOF; only a fixed class of the errno is kept.
    case stdoutReadFailed(totalBytes: Int, failure: ParticipantReadFailure)
    /// At most `ParticipantProcessLimits.stderrBytes` in total.
    case stderr(Data)
    /// stderr reached EOF.
    case stderrClosed(totalBytes: Int)
    /// Reading stderr failed before EOF; only a fixed class of the errno is kept.
    case stderrReadFailed(totalBytes: Int, failure: ParticipantReadFailure)
    case stdinClosed(writtenBytes: Int, complete: Bool)
    /// The supervisor's own wait status, after the app reaped it.
    case supervisorExited(status: Int32)
}

/// A fixed class for the errno of a failed pipe read. Only this reaches a
/// log: never the errno's text.
public enum ParticipantReadFailure: String, Equatable, Sendable, CaseIterable {
    case badDescriptor = "bad-descriptor"
    case io = "io-error"
    case wouldBlock = "would-block"
    case invalid
    case other

    public init(errno code: Int32) {
        switch code {
        case EBADF: self = .badDescriptor
        case EIO: self = .io
        case EAGAIN: self = .wouldBlock
        case EINVAL: self = .invalid
        default: self = .other
        }
    }
}

/// One of the CLI's two output pipes, as the spawner's readers drain them.
enum ParticipantOutputPipe: Sendable {
    case stdout
    case stderr
}

/// How the stdout and stderr readers call `read(2)`. Production always uses
/// `.system`; only a test (internal, through `@testable`) replaces it, to
/// inject a failure that then goes through the reader thread and the
/// process events exactly as a real one would.
struct ParticipantPipeRead: Sendable {
    /// Reads into `buffer`: the bytes read (above 0), 0 at EOF, or -1 with
    /// the errno.
    let read: @Sendable (ParticipantOutputPipe, Int32, UnsafeMutableRawBufferPointer) -> (count: Int, error: Int32)

    static let system = ParticipantPipeRead { _, descriptor, buffer in
        let count = Darwin.read(descriptor, buffer.baseAddress, buffer.count)
        return (count, count < 0 ? errno : 0)
    }
}

public enum ParticipantSpawnError: Error, Equatable {
    case invalidLaunch
    /// The working folder is no longer an empty folder of this user's with
    /// mode 0700 at its path (renamed, replaced, linked or written to).
    case workingFolderNotPrivate
    case descriptors(Int32)
    case spawn(Int32)
}

/// Starts a run's supervisor, which starts the CLI (contract section 11).
///
/// The app makes the CLI's three pipes, a lifeline pipe and a control
/// socketpair, and spawns the supervisor in its own process group with
/// `POSIX_SPAWN_CLOEXEC_DEFAULT` and exactly five descriptors: the CLI's
/// stdin read end, stdout and stderr write ends, the lifeline's read end and
/// the control socket. It keeps the lifeline's write end, close-on-exec, so
/// it closes when the app process ends, and closes its copies of the CLI's
/// pipe ends once the supervisor is spawned, so EOF on its read ends means no
/// process holds a write end. A failed read is reported apart from EOF and
/// means no such thing.
public struct ParticipantProcessSpawner: Sendable {
    public var limits: ParticipantProcessLimits
    /// Test seam: the readers' `read` call. Always `.system` outside tests.
    var pipeRead = ParticipantPipeRead.system

    public init(limits: ParticipantProcessLimits = ParticipantProcessLimits()) {
        self.limits = limits
    }

    public func spawn(_ launch: ParticipantProcessLaunch) throws -> SpawnedParticipant {
        guard CLICommandLineRule.isPinned(launch.arguments) else { throw ParticipantSpawnError.invalidLaunch }
        return try spawnPinned(supervisorPath: launch.supervisorPath, binary: launch.cliPath, arguments: launch.arguments,
                               environment: launch.environment, workingFolder: launch.workingFolder,
                               input: .once(launch.input))
    }

    /// The engine helper, under the same supervisor and the same checks, with
    /// standard input left open.
    public func spawn(_ launch: EngineHelperProcessLaunch) throws -> SpawnedParticipant {
        guard EngineHelperCommandLineRule.isPinned(binary: launch.binary, arguments: launch.arguments) else {
            throw ParticipantSpawnError.invalidLaunch
        }
        return try spawnPinned(supervisorPath: launch.supervisorPath, binary: launch.binary, arguments: launch.arguments,
                               environment: launch.environment, workingFolder: launch.workingFolder, input: .open)
    }

    /// A fenced worker process, under `ParticipantSupervisor`, validated against
    /// `FencedAgentCommandLineRule`, `FencedWorkingFolderRule`, and `FencedAgentEnvironmentRule`.
    public func spawn(_ spec: FencedAgentSpawnSpec,
                      supervisorPath: String,
                      home: String = NSHomeDirectory()) throws -> SpawnedParticipant {
        guard spec.fenced,
              FencedAgentCommandLineRule.isPinned(binary: spec.binary, arguments: spec.arguments, realHome: home) else {
            throw ParticipantSpawnError.invalidLaunch
        }
        guard supervisorPath.hasPrefix("/"), spec.binary.hasPrefix("/"),
              !([supervisorPath, spec.binary, spec.workDir] + spec.arguments + spec.environment)
                .contains(where: { $0.utf8.contains(0) }) else {
            throw ParticipantSpawnError.invalidLaunch
        }

        let folder = open(spec.workDir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw ParticipantSpawnError.workingFolderNotPrivate }
        defer { _ = close(folder) }
        guard FencedWorkingFolderRule.isOwnedProjectDirectory(folder, home: home) else {
            throw ParticipantSpawnError.workingFolderNotPrivate
        }

        var opened: [Int32] = []
        func closeAll() { opened.forEach { _ = close($0) } }
        let cliStdin: DescriptorPipe, cliStdout: DescriptorPipe, cliStderr: DescriptorPipe, lifeline: DescriptorPipe
        let control: (app: Int32, supervisor: Int32)
        do {
            cliStdin = try DescriptorPipe.make(); opened += [cliStdin.read, cliStdin.write]
            cliStdout = try DescriptorPipe.make(); opened += [cliStdout.read, cliStdout.write]
            cliStderr = try DescriptorPipe.make(); opened += [cliStderr.read, cliStderr.write]
            lifeline = try DescriptorPipe.make(); opened += [lifeline.read, lifeline.write]
            control = try makeControlPair(); opened += [control.app, control.supervisor]
        } catch {
            closeAll()
            throw error
        }

        var on: Int32 = 1
        _ = setsockopt(control.app, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(control.app, F_GETFL)
        _ = fcntl(control.app, F_SETFL, flags | O_NONBLOCK)

        let childEnds: [(source: Int32, target: Int32)] = [
            (cliStdin.read, SupervisorDescriptor.cliStdin),
            (cliStdout.write, SupervisorDescriptor.cliStdout),
            (cliStderr.write, SupervisorDescriptor.cliStderr),
            (lifeline.read, SupervisorDescriptor.lifeline),
            (control.supervisor, SupervisorDescriptor.control),
        ]
        let supervisorArguments = [supervisorPath, String(getpid()), spec.binary] + spec.arguments
        let sanitizedEnv = FencedAgentEnvironmentRule.sanitizeSupervisorEnvironment(spec.environment, realHome: home)
        let pid: pid_t
        do {
            pid = try spawnSupervisor(path: supervisorPath, arguments: supervisorArguments,
                                      environment: sanitizedEnv, workingFolder: folder, descriptors: childEnds)
        } catch {
            closeAll()
            throw error
        }
        for end in childEnds { _ = close(end.source) }

        return SpawnedParticipant(
            supervisorProcessID: pid,
            stdinWrite: cliStdin.write, stdoutRead: cliStdout.read, stderrRead: cliStderr.read,
            lifelineWrite: lifeline.write, control: control.app,
            input: .once(spec.stdinData), limits: limits, pipeRead: pipeRead)
    }

    private func spawnPinned(supervisorPath: String, binary: String, arguments: [String], environment: [String],
                             workingFolder: ParticipantWorkingFolder, input: ParticipantInput) throws -> SpawnedParticipant {
        guard supervisorPath.hasPrefix("/"), binary.hasPrefix("/"),
              !([supervisorPath, binary, workingFolder.path] + arguments + environment)
                .contains(where: { $0.utf8.contains(0) }) else {
            throw ParticipantSpawnError.invalidLaunch
        }

        // The folder is checked on the descriptor the supervisor will start
        // in, not by path, so nothing put at the path after the check counts.
        let folder = open(workingFolder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw ParticipantSpawnError.workingFolderNotPrivate }
        defer { _ = close(folder) }
        guard WorkingFolderRule.isPrivateEmptyDirectory(folder) else {
            throw ParticipantSpawnError.workingFolderNotPrivate
        }

        var opened: [Int32] = []
        func closeAll() { opened.forEach { _ = close($0) } }
        let cliStdin: DescriptorPipe, cliStdout: DescriptorPipe, cliStderr: DescriptorPipe, lifeline: DescriptorPipe
        let control: (app: Int32, supervisor: Int32)
        do {
            cliStdin = try DescriptorPipe.make(); opened += [cliStdin.read, cliStdin.write]
            cliStdout = try DescriptorPipe.make(); opened += [cliStdout.read, cliStdout.write]
            cliStderr = try DescriptorPipe.make(); opened += [cliStderr.read, cliStderr.write]
            lifeline = try DescriptorPipe.make(); opened += [lifeline.read, lifeline.write]
            control = try makeControlPair(); opened += [control.app, control.supervisor]
        } catch {
            closeAll()
            throw error
        }

        var on: Int32 = 1
        _ = setsockopt(control.app, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(control.app, F_GETFL)
        _ = fcntl(control.app, F_SETFL, flags | O_NONBLOCK)

        let childEnds: [(source: Int32, target: Int32)] = [
            (cliStdin.read, SupervisorDescriptor.cliStdin),
            (cliStdout.write, SupervisorDescriptor.cliStdout),
            (cliStderr.write, SupervisorDescriptor.cliStderr),
            (lifeline.read, SupervisorDescriptor.lifeline),
            (control.supervisor, SupervisorDescriptor.control)
        ]
        let supervisorArguments = [supervisorPath, String(getpid()), binary] + arguments
        let pid: pid_t
        do {
            // The allow-list applies here, at the supervisor's own spawn, and
            // not only when the supervisor later spawns the CLI: a loader or
            // runtime variable in `launch.environment` would otherwise reach
            // the supervisor process itself (Codex review of ec294dc, P2).
            pid = try spawnSupervisor(path: supervisorPath, arguments: supervisorArguments,
                                      environment: CLIEnvironmentRule.apply(to: environment),
                                      workingFolder: folder, descriptors: childEnds)
        } catch {
            closeAll()
            throw error
        }
        // The supervisor holds the child ends now; the app keeps only its own.
        for end in childEnds { _ = close(end.source) }

        return SpawnedParticipant(
            supervisorProcessID: pid,
            stdinWrite: cliStdin.write, stdoutRead: cliStdout.read, stderrRead: cliStderr.read,
            lifelineWrite: lifeline.write, control: control.app,
            input: input, limits: limits, pipeRead: pipeRead)
    }

    private func spawnSupervisor(path: String, arguments: [String], environment: [String],
                                 workingFolder: Int32,
                                 descriptors: [(source: Int32, target: Int32)]) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw ParticipantSpawnError.spawn(errno) }
        defer { posix_spawnattr_destroy(&attributes) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw ParticipantSpawnError.spawn(errno) }
        defer { posix_spawn_file_actions_destroy(&actions) }

        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        var defaults = sigset_t()
        for signalNumber in 1..<Int32(NSIG) where signalNumber != SIGKILL && signalNumber != SIGSTOP {
            defaults |= sigset_t(1) << sigset_t(signalNumber - 1)
        }
        var mask = sigset_t()
        guard posix_spawnattr_setflags(&attributes, Int16(flags)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaults) == 0,
              posix_spawnattr_setsigmask(&attributes, &mask) == 0 else {
            throw ParticipantSpawnError.spawn(EINVAL)
        }
        // Into the checked folder first, before any dup2 below could reuse its
        // number. Every source is at 5 or above (`DescriptorPipe.make`), so no
        // dup2 overwrites a source a later one still needs.
        guard posix_spawn_file_actions_addfchdir_np(&actions, workingFolder) == 0 else {
            throw ParticipantSpawnError.spawn(EINVAL)
        }
        for end in descriptors {
            guard posix_spawn_file_actions_adddup2(&actions, end.source, end.target) == 0 else {
                throw ParticipantSpawnError.spawn(EINVAL)
            }
        }

        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
        guard result == 0, pid > 0 else { throw ParticipantSpawnError.spawn(result) }
        return pid
    }

    private func makeControlPair() throws -> (app: Int32, supervisor: Int32) {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw ParticipantSpawnError.descriptors(errno) }
        // `lift` closes its own descriptor when it fails.
        let app: Int32
        do {
            app = try DescriptorPipe.lift(pair[0])
        } catch {
            _ = close(pair[1])
            throw error
        }
        do {
            return (app, try DescriptorPipe.lift(pair[1]))
        } catch {
            _ = close(app)
            throw error
        }
    }
}

/// A pipe whose ends are close-on-exec and numbered 5 or above, clear of the
/// five targets the supervisor's descriptors are moved to.
struct DescriptorPipe {
    static let lowestDescriptor: Int32 = 5

    let read: Int32
    let write: Int32

    static func make() throws -> DescriptorPipe {
        var ends: [Int32] = [-1, -1]
        guard Darwin.pipe(&ends) == 0 else { throw ParticipantSpawnError.descriptors(errno) }
        let readEnd: Int32
        do {
            readEnd = try lift(ends[0])
        } catch {
            _ = close(ends[1])
            throw error
        }
        do {
            return DescriptorPipe(read: readEnd, write: try lift(ends[1]))
        } catch {
            _ = close(readEnd)
            throw error
        }
    }

    /// Marks `descriptor` close-on-exec, first moving it to 5 or above.
    static func lift(_ descriptor: Int32) throws -> Int32 {
        if descriptor >= lowestDescriptor {
            guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
                let error = errno
                _ = close(descriptor)
                throw ParticipantSpawnError.descriptors(error)
            }
            return descriptor
        }
        let moved = fcntl(descriptor, F_DUPFD_CLOEXEC, lowestDescriptor)
        let error = errno
        _ = close(descriptor)
        guard moved >= 0 else { throw ParticipantSpawnError.descriptors(error) }
        return moved
    }
}

/// A descriptor several threads may use and one closes, so a closed number
/// that the system hands out again is never written to.
final class GuardedDescriptor: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    /// Runs `body` with the open descriptor, or returns nil once closed.
    func with<T>(_ body: (Int32) -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { return nil }
        return body(descriptor)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { return }
        _ = Darwin.close(descriptor)
        descriptor = -1
    }
}

/// A running supervisor and the app's ends of its descriptors.
public final class SpawnedParticipant: @unchecked Sendable {
    /// Kept in memory only, for the app's own bookkeeping and tests.
    public let supervisorProcessID: pid_t
    /// Every report from the process. Finishes once stdout, stderr, stdin,
    /// control and the supervisor's exit have all ended.
    public let events: AsyncStream<ParticipantProcessEvent>

    private let control: GuardedDescriptor
    private let lifeline: GuardedDescriptor
    /// Standard input, for a launch that keeps it open; nil otherwise.
    private let openInput: OpenInput?
    /// Counts stdout since the last `writeInput` (`stdoutBytesPerInput`).
    private let outputAllowance = OutputAllowance()
    private let continuation: AsyncStream<ParticipantProcessEvent>.Continuation
    private let remainingSources = SourceCounter(count: 5)

    init(supervisorProcessID: pid_t, stdinWrite: Int32, stdoutRead: Int32, stderrRead: Int32,
         lifelineWrite: Int32, control controlDescriptor: Int32, input: ParticipantInput, limits: ParticipantProcessLimits,
         pipeRead: ParticipantPipeRead = .system) {
        self.supervisorProcessID = supervisorProcessID
        self.control = GuardedDescriptor(controlDescriptor)
        self.lifeline = GuardedDescriptor(lifelineWrite)
        var continuation: AsyncStream<ParticipantProcessEvent>.Continuation!
        self.events = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        self.continuation = continuation

        let yield: @Sendable (ParticipantProcessEvent) -> Void = { [continuation] event in
            continuation!.yield(event)
        }
        let done: @Sendable () -> Void = { [remainingSources, continuation] in
            if remainingSources.finishOne() { continuation!.finish() }
        }

        Self.startReader(.stdout, name: "participant-stdout", descriptor: stdoutRead, keep: limits.stdoutBytes,
                         allowance: limits.stdoutBytesPerInput ? outputAllowance : nil, chunk: limits.readChunk, read: pipeRead, yield: yield, done: done,
                         data: { .stdout($0) }, limit: .stdoutLimitReached,
                         closed: { .stdoutClosed(totalBytes: $0) },
                         failed: { .stdoutReadFailed(totalBytes: $0, failure: $1) })
        Self.startReader(.stderr, name: "participant-stderr", descriptor: stderrRead, keep: limits.stderrBytes,
                         allowance: nil, chunk: limits.readChunk, read: pipeRead, yield: yield, done: done,
                         data: { .stderr($0) }, limit: nil,
                         closed: { .stderrClosed(totalBytes: $0) },
                         failed: { .stderrReadFailed(totalBytes: $0, failure: $1) })
        Self.startControlReader(control: control, yield: yield, done: done)
        switch input {
        case .once(let data):
            openInput = nil
            Self.startStdinWriter(descriptor: stdinWrite, input: data, yield: yield, done: done)
        case .open:
            let held = OpenInput(stdinWrite, yield: yield, done: done)
            openInput = held
        }
        Self.startReaper(pid: supervisorProcessID, lifeline: lifeline, input: openInput, yield: yield, done: done)
    }

    /// Writes `bytes` to standard input of a launch that keeps it open, all
    /// of them or none counted: false when the input is closed, the launch
    /// never kept it open, or the write failed (the process is gone). A
    /// failed write closes the input. Blocks only while the pipe is full.
    @discardableResult
    public func writeInput(_ bytes: Data) -> Bool {
        outputAllowance.startAgain()
        return openInput?.write(bytes) ?? false
    }

    /// Closes standard input of a launch that keeps it open (the helper then
    /// ends by itself). Safe to call more than once.
    public func closeInput() {
        openInput?.close()
    }

    /// Writes `stop` to the supervisor. Memory only: no store access, no
    /// waiting. False once the supervisor's socket is gone.
    @discardableResult
    public func sendStop() -> Bool {
        let bytes = SupervisorCommand.stop.wireBytes
        return control.with { descriptor -> Bool in
            var written = 0
            while written < bytes.count {
                let result = bytes.withUnsafeBytes { buffer in
                    write(descriptor, buffer.baseAddress! + written, buffer.count - written)
                }
                if result > 0 {
                    written += result
                } else if result < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        } ?? false
    }

    /// Test seam: closes the lifeline's write end while the app lives.
    @_spi(ParticipantTesting)
    public func closeLifelineForTesting() {
        lifeline.close()
    }

    /// Test seam: runs `body` with the lifeline's write end (to leak it to
    /// another process), or returns nil once it is closed.
    @_spi(ParticipantTesting)
    public func withLifelineDescriptorForTesting<T>(_ body: (Int32) -> T) -> T? {
        lifeline.with(body)
    }

    /// Test seam: runs `body` with the app's end of the control socket (to
    /// leak it with the lifeline, so only `NOTE_EXIT` can report the app's
    /// death), or returns nil once it is closed.
    @_spi(ParticipantTesting)
    public func withControlDescriptorForTesting<T>(_ body: (Int32) -> T) -> T? {
        control.with(body)
    }

    // MARK: Threads

    /// Drains one output pipe until EOF (`closed`) or a failed read
    /// (`failed`, with the errno's fixed class); EINTR is retried.
    private static func startReader(_ pipe: ParticipantOutputPipe, name: String, descriptor: Int32, keep: Int,
                                    allowance: OutputAllowance?, chunk: Int, read: ParticipantPipeRead,
                                    yield: @escaping @Sendable (ParticipantProcessEvent) -> Void,
                                    done: @escaping @Sendable () -> Void,
                                    data: @escaping @Sendable (Data) -> ParticipantProcessEvent,
                                    limit: ParticipantProcessEvent?,
                                    closed: @escaping @Sendable (Int) -> ParticipantProcessEvent,
                                    failed: @escaping @Sendable (Int, ParticipantReadFailure) -> ParticipantProcessEvent) {
        let thread = Thread {
            var buffer = [UInt8](repeating: 0, count: chunk)
            var total = 0
            var kept = 0
            var limitReported = false
            var failure: ParticipantReadFailure?
            while true {
                let result = buffer.withUnsafeMutableBytes { read.read(pipe, descriptor, $0) }
                if result.count > 0 {
                    let count = min(result.count, buffer.count)
                    total += count
                    if let allowance {
                        // The allowance is per request: `writeInput` starts it
                        // again. Past it, reading goes on and the bytes are dropped.
                        let taken = limitReported ? 0 : allowance.take(count, of: keep)
                        if taken > 0 { yield(data(Data(buffer[0..<taken]))) }
                        if taken < count, !limitReported, let limit {
                            limitReported = true
                            yield(limit)
                        }
                        continue
                    }
                    let room = max(0, keep - kept)
                    if room > 0 {
                        let taken = min(room, count)
                        kept += taken
                        yield(data(Data(buffer[0..<taken])))
                    }
                    if count > room, !limitReported, let limit {
                        limitReported = true
                        yield(limit)
                    }
                    continue
                }
                if result.count == 0 { break }   // EOF: no process holds a write end
                if result.error == EINTR { continue }
                // Not EOF: reading stops here, and nothing is known of the writers.
                failure = ParticipantReadFailure(errno: result.error)
                break
            }
            _ = close(descriptor)
            yield(failure.map { failed(total, $0) } ?? closed(total))
            done()
        }
        thread.name = name
        thread.start()
    }

    private static func startControlReader(control: GuardedDescriptor,
                                           yield: @escaping @Sendable (ParticipantProcessEvent) -> Void,
                                           done: @escaping @Sendable () -> Void) {
        guard let descriptor = control.with({ $0 }) else {
            yield(.controlClosed)
            done()
            return
        }
        let thread = Thread {
            var splitter = ControlLineSplitter()
            var buffer = [UInt8](repeating: 0, count: 256)
            reading: while true {
                var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                let ready = poll(&poller, 1, -1)
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }
                while true {
                    let count = read(descriptor, &buffer, buffer.count)
                    if count > 0 {
                        for line in splitter.append(buffer.prefix(count)) {
                            if let message = SupervisorMessage(line: line) { yield(.control(message)) }
                        }
                        continue
                    }
                    if count < 0, errno == EINTR { continue }
                    if count < 0, errno == EAGAIN { continue reading }
                    break reading
                }
            }
            control.close()
            yield(.controlClosed)
            done()
        }
        thread.name = "participant-control"
        thread.start()
    }

    private static func startStdinWriter(descriptor: Int32, input: Data,
                                         yield: @escaping @Sendable (ParticipantProcessEvent) -> Void,
                                         done: @escaping @Sendable () -> Void) {
        DispatchQueue.global(qos: .utility).async {
            // A CLI that exits early must give EPIPE here, not kill the app.
            _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
            let bytes = [UInt8](input)
            var written = 0
            while written < bytes.count {
                let result = bytes.withUnsafeBytes { buffer in
                    write(descriptor, buffer.baseAddress! + written, buffer.count - written)
                }
                if result > 0 {
                    written += result
                } else if result < 0, errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            _ = close(descriptor)
            yield(.stdinClosed(writtenBytes: written, complete: written == bytes.count))
            done()
        }
    }

    private static func startReaper(pid: pid_t, lifeline: GuardedDescriptor, input: OpenInput?,
                                    yield: @escaping @Sendable (ParticipantProcessEvent) -> Void,
                                    done: @escaping @Sendable () -> Void) {
        let thread = Thread {
            var status: Int32 = 0
            var result: pid_t
            repeat {
                result = waitpid(pid, &status, 0)
            } while result == -1 && errno == EINTR
            // The supervisor is gone, so nothing reads the lifeline any more,
            // and an open standard input has no reader left either.
            lifeline.close()
            input?.close()
            yield(.supervisorExited(status: result == pid ? status : -1))
            done()
        }
        thread.name = "participant-reaper"
        thread.start()
    }
}

/// How much stdout has been passed on since the last request was written.
final class OutputAllowance: @unchecked Sendable {
    private let lock = NSLock()
    private var used = 0

    func startAgain() {
        lock.lock()
        used = 0
        lock.unlock()
    }

    /// How many of `count` bytes still fit under `limit`; counts them as used.
    func take(_ count: Int, of limit: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let taken = min(max(0, limit - used), count)
        used += taken
        return taken
    }
}

/// Standard input kept open for line-at-a-time writes. Closing reports
/// `stdinClosed` and finishes the stdin source exactly once, whoever closes it.
final class OpenInput: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32
    private var written = 0
    private let yield: @Sendable (ParticipantProcessEvent) -> Void
    private let done: @Sendable () -> Void

    init(_ descriptor: Int32, yield: @escaping @Sendable (ParticipantProcessEvent) -> Void,
         done: @escaping @Sendable () -> Void) {
        // A process that exits early must give EPIPE here, not kill the app.
        _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
        self.descriptor = descriptor
        self.yield = yield
        self.done = done
    }

    func write(_ data: Data) -> Bool {
        lock.lock()
        guard descriptor >= 0 else {
            lock.unlock()
            return false
        }
        let bytes = [UInt8](data)
        var sent = 0
        while sent < bytes.count {
            let result = bytes.withUnsafeBytes { buffer in
                Darwin.write(descriptor, buffer.baseAddress! + sent, buffer.count - sent)
            }
            if result > 0 {
                sent += result
            } else if result < 0, errno == EINTR {
                continue
            } else {
                break
            }
        }
        written += sent
        let complete = sent == bytes.count
        lock.unlock()
        if !complete { close() }
        return complete
    }

    func close() {
        lock.lock()
        guard descriptor >= 0 else {
            lock.unlock()
            return
        }
        _ = Darwin.close(descriptor)
        descriptor = -1
        let total = written
        lock.unlock()
        yield(.stdinClosed(writtenBytes: total, complete: true))
        done()
    }
}

/// Counts down the sources still open.
final class SourceCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int

    init(count: Int) {
        remaining = count
    }

    /// True for the call that closes the last source.
    func finishOne() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        remaining -= 1
        return remaining == 0
    }
}
