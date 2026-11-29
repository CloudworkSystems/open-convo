import Darwin
import Foundation
@testable import ParticipantProcess
@testable import ParticipantSupervisorCore
import Testing

// The engine helper's launch (docs/plans/engine-join-runs.md, "Revision,
// November 29"): the supervisor's second pinned command line, under the
// network block, with standard input left open. Invented data only: the
// "helper" here is a tiny echo script, never the engine's helper, and the
// logbook path names nothing.

enum InventedHelper {
    /// Node on this Mac, if there is one at a usual place; the live tests
    /// skip without it.
    static let node: String? = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    /// Echoes each line back, says "network-denied" or "network-allowed" for
    /// a line `net`, and ends when standard input closes. Never answers once
    /// started with `--test-stop-answering`.
    static let source = """
    import { createInterface } from "node:readline";
    import { connect } from "node:net";
    const quiet = process.argv.includes("--test-stop-answering");
    const rl = createInterface({ input: process.stdin });
    rl.on("line", (line) => {
      if (quiet) return;
      if (line === "net") {
        const s = connect({ host: "127.0.0.1", port: 9 });
        s.on("error", (e) => process.stdout.write((e.code === "EPERM" || e.code === "EACCES") ? "network-denied\\n" : "network-allowed\\n"));
        s.on("connect", () => { process.stdout.write("network-allowed\\n"); s.destroy(); });
        return;
      }
      process.stdout.write(line + "\\n");
    });
    rl.on("close", () => process.exit(0));
    """

    static func write(in folder: URL) throws -> String {
        let url = folder.appendingPathComponent("invented-helper.mjs")
        try source.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }
}

@Suite("Engine helper launch: the supervisor's second pinned command line")
struct EngineHelperLaunchTests {
    static let profile = NetworkBlockRule.profile
    static let pinned = ["-p", profile, "/invented/node", "/invented/helper.js", "--db", "/invented/test/trace.db"]

    @Test("The pinned list, exactly, with and without the test switch")
    func pinnedArguments() {
        #expect(EngineHelperCommandLineRule.arguments(nodePath: "/invented/node", helperPath: "/invented/helper.js",
                                                      logbookPath: "/invented/test/trace.db") == Self.pinned)
        #expect(EngineHelperCommandLineRule.isPinned(binary: "/usr/bin/sandbox-exec", arguments: Self.pinned))
        #expect(EngineHelperCommandLineRule.isPinned(binary: "/usr/bin/sandbox-exec",
                                                     arguments: Self.pinned + ["--test-stop-answering"]))
    }

    @Test("Anything else is not pinned: another binary, a relative or dotted path, a missing --db, an extra or reordered argument")
    func refusals() {
        let tool = "/usr/bin/sandbox-exec"
        var cases: [(String, [String])] = [
            ("/invented/sandbox-exec", Self.pinned),
            (tool, Array(Self.pinned.dropLast())),
            (tool, Self.pinned + ["--extra"]),
            (tool, Self.pinned + ["--test-stop-answering", "--test-stop-answering"]),
            (tool, ["-p", "(version 1)(allow default)"] + Array(Self.pinned.dropFirst(2))),
        ]
        for (index, bad) in ["invented/node", "/invented/../node", "/invented/no\u{7}de", "-node"].enumerated() {
            var arguments = Self.pinned
            arguments[2] = bad
            cases.append((tool, arguments))
            if index == 0 {
                arguments = Self.pinned
                arguments[5] = "invented/trace.db"
                cases.append((tool, arguments))
            }
        }
        var arguments = Self.pinned
        arguments[3] = "/invented/helper.sh"
        cases.append((tool, arguments))
        arguments = Self.pinned
        arguments[4] = "--database"
        cases.append((tool, arguments))
        arguments = Self.pinned
        arguments.swapAt(2, 3)
        cases.append((tool, arguments))
        for (binary, arguments) in cases {
            #expect(!EngineHelperCommandLineRule.isPinned(binary: binary, arguments: arguments), "\(binary) \(arguments)")
        }
        #expect(!CLICommandLineRule.isPinned(Self.pinned), "the helper's list is not Claude's")
    }

    @Test("The network block's profile is the Claude sign-in check's own text")
    func sameProfile() {
        #expect(ClaudeNetworkBlock.profile == NetworkBlockRule.profile)
        #expect(ClaudeNetworkBlock.system.toolPath == NetworkBlockRule.toolPath)
    }

    @Test("The spawner refuses a helper launch the rule does not pin, before making any process")
    func spawnerRefuses() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("engine-helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let folder = try ParticipantWorkingFolder.create(under: parent)
        defer { _ = folder.remove() }
        let launch = EngineHelperProcessLaunch(supervisorPath: "/invented/supervisor", nodePath: "relative/node",
                                               helperPath: "/invented/helper.js", logbookPath: "/invented/trace.db",
                                               environment: [], workingFolder: folder)
        #expect(throws: ParticipantSpawnError.invalidLaunch) { try ParticipantProcessSpawner().spawn(launch) }
    }

    /// Spawns the invented helper through the built supervisor.
    static func spawnLive(stopAnswering: Bool = false) throws -> (SpawnedParticipant, ParticipantWorkingFolder, URL) {
        try Products.require()
        let node = try #require(InventedHelper.node)
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("engine-helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let scripts = parent.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        let helper = try InventedHelper.write(in: scripts)
        let folder = try ParticipantWorkingFolder.create(under: parent)
        let launch = EngineHelperProcessLaunch(supervisorPath: Products.supervisor, nodePath: node, helperPath: helper,
                                               logbookPath: parent.appendingPathComponent("invented-trace.db").path,
                                               stopAnswering: stopAnswering,
                                               environment: ["HOME=\(NSHomeDirectory())"], workingFolder: folder)
        return (try ParticipantProcessSpawner().spawn(launch), folder, parent)
    }

    /// Collects stdout lines and the control messages until `until` holds or
    /// the stream ends.
    final class Collected: @unchecked Sendable {
        let lock = NSLock()
        var stdout = Data()
        var control: [SupervisorMessage] = []
        var stdinClosed = 0
        var ended = false

        var lines: [String] {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: stdout, as: UTF8.self).split(separator: "\n").map(String.init)
        }
        var messages: [SupervisorMessage] {
            lock.lock(); defer { lock.unlock() }
            return control
        }
    }

    static func collect(_ spawned: SpawnedParticipant) -> Collected {
        let collected = Collected()
        Task.detached {
            for await event in spawned.events {
                collected.lock.lock()
                switch event {
                case .stdout(let data): collected.stdout += data
                case .control(let message): collected.control.append(message)
                case .stdinClosed: collected.stdinClosed += 1
                default: break
                }
                collected.lock.unlock()
            }
            collected.lock.lock(); collected.ended = true; collected.lock.unlock()
        }
        return collected
    }

    @Test("Live: standard input stays open for many lines; closing it ends the helper and clears its group", .enabled(if: InventedHelper.node != nil))
    func liveLineByLine() async throws {
        let (spawned, folder, parent) = try Self.spawnLive()
        defer { _ = folder.remove(); try? FileManager.default.removeItem(at: parent) }
        let collected = Self.collect(spawned)
        for n in 1...3 {
            #expect(spawned.writeInput(Data("invented-\(n)\n".utf8)))
            let seen = await Processes.waitUntil(seconds: 5) { collected.lines.count >= n }
            #expect(seen != nil, "line \(n) answered")
        }
        #expect(collected.lines == ["invented-1", "invented-2", "invented-3"])
        #expect(spawned.writeInput(Data("net\n".utf8)))
        _ = await Processes.waitUntil(seconds: 5) { collected.lines.count >= 4 }
        #expect(collected.lines.last == "network-denied", "the helper runs under the network block")

        spawned.closeInput()
        spawned.closeInput()
        let cleared = await Processes.waitUntil(seconds: 10) { collected.messages.contains(.cleared) }
        #expect(cleared != nil, "closing input ends the helper and the group clears")
        #expect(collected.messages.first == .spawned)
        #expect(!spawned.writeInput(Data("late\n".utf8)), "no writes after close")
        let ended = await Processes.waitUntil(seconds: 10) { collected.lock.withLock { collected.ended } }
        #expect(ended != nil, "the event stream finishes")
        #expect(collected.lock.withLock { collected.stdinClosed } == 1, "stdinClosed reported once")
    }

    @Test("Live: a helper that never answers is still stopped, and its group cleared", .enabled(if: InventedHelper.node != nil))
    func liveStopsAStuckHelper() async throws {
        let (spawned, folder, parent) = try Self.spawnLive(stopAnswering: true)
        defer { _ = folder.remove(); try? FileManager.default.removeItem(at: parent) }
        let collected = Self.collect(spawned)
        #expect(spawned.writeInput(Data("invented\n".utf8)))
        _ = await Processes.waitUntil(seconds: 1) { !collected.lines.isEmpty }
        #expect(collected.lines.isEmpty, "the test switch never answers")
        #expect(spawned.sendStop())
        let cleared = await Processes.waitUntil(seconds: 15) { collected.messages.contains(.cleared) }
        #expect(cleared != nil, "stop clears the group")
        let ended = await Processes.waitUntil(seconds: 10) { collected.lock.withLock { collected.ended } }
        #expect(ended != nil, "the stream finishes once the supervisor is gone, though input was never closed by the client")
    }
}
