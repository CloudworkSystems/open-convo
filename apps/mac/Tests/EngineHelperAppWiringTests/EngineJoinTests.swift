import DeskWindowKit
@testable import EngineHelperAppWiring
import EngineHelperClient
import Foundation
import Testing
import TrueConvoIdentity

// The engine join's wiring (docs/plans/engine-join-runs.md, pull request 6):
// on for True Convo Test only, settings read from its defaults at every
// start, the real logbook never read, and quit leaving no helper. Invented
// data only: the "helper" is a tiny script that says hello, never the
// engine's own, and the logbook path names nothing.

final class ProductsMarker {}

enum Built {
    static let directory = Bundle(for: ProductsMarker.self).bundleURL.deletingLastPathComponent()
    /// The wiring finds the supervisor beside the app's executable; here, beside this stand-in.
    static var executable: URL { directory.appendingPathComponent("invented-app-executable") }
}

enum Node {
    static let path: String? = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

struct World {
    let root: URL
    let token: String
    let defaults: UserDefaults
    let suite: String
    let paths: DeskPaths

    init() throws {
        token = "invented-join-\(UUID().uuidString.lowercased())"
        root = FileManager.default.temporaryDirectory.appendingPathComponent(token)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "invented.engine-join.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        paths = DeskPaths(applicationSupport: root.appendingPathComponent("support"), identity: .test)
    }

    /// Says hello with contract version 1 and all four operations; leaves on bye or when input closes.
    func writeHelper() throws -> String {
        let url = root.appendingPathComponent("invented-helper.mjs")
        try #"""
        import { createInterface } from "node:readline";
        const rl = createInterface({ input: process.stdin });
        rl.on("line", (line) => {
          const req = JSON.parse(line);
          const reply = { v: 1, requestId: req.requestId, operation: req.operation, outcome: "ok" };
          if (req.operation === "hello") Object.assign(reply, { name: "invented helper", helperVersion: "9.9.9", contractVersion: 1,
            operations: ["hello", "runs.list", "runs.get", "bye"], logbook: "missing" });
          if (req.operation === "runs.list") Object.assign(reply, { logbook: "missing", runs: [], truncated: false });
          process.stdout.write(JSON.stringify(reply) + "\n");
          if (req.operation === "bye") process.exit(0);
        });
        rl.on("close", () => process.exit(0));
        """#.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    func processes() -> [String] {
        let pipe = Pipe()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        task.arguments = ["-f", token]
        task.standardOutput = pipe
        try? task.run()
        task.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
    }

    func clean() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

func waitUntil(seconds: Double, _ condition: () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
}

@MainActor
@Suite("Engine join wiring: True Convo Test only", .serialized)
struct EngineJoinTests {
    @Test("The real app gets nothing; only the test copy's exact identity turns it on")
    func testOnly() throws {
        let world = try World()
        defer { world.clean() }
        #expect(EngineJoin.make(for: .release, paths: world.paths, executable: Built.executable, defaults: world.defaults,
                                log: { _, _ in }) == nil)
        #expect(!EngineJoin.turnsOn(for: .release))
        #expect(EngineJoin.turnsOn(for: .test))
        #expect(EngineJoin.make(for: .test, paths: world.paths, executable: nil, defaults: world.defaults, log: { _, _ in }) == nil,
                "no executable, no supervisor beside it, no join")
        #expect(EngineJoin.make(for: .test, paths: world.paths, executable: Built.executable, defaults: world.defaults,
                                log: { _, _ in }) != nil)
    }

    @Test("The helper's work folder is private: made 0700 under the Desk's folder, and a link in its place turns the join off")
    func workFolder() throws {
        let world = try World()
        defer { world.clean() }
        let base = try world.paths.prepareBase()
        let made = try #require(EngineHelperPlaces.prepareWorkParent(in: base))
        var info = stat()
        #expect(lstat(made.path, &info) == 0 && (info.st_mode & 0o7777) == 0o700 && info.st_uid == getuid())
        #expect(EngineHelperPlaces.prepareWorkParent(in: base) == made, "reused when already private")
        #expect(chmod(made.path, 0o755) == 0)
        #expect(EngineHelperPlaces.prepareWorkParent(in: base) == made, "a widened mode is set back")
        #expect(lstat(made.path, &info) == 0 && (info.st_mode & 0o7777) == 0o700)

        try FileManager.default.removeItem(at: made)
        try FileManager.default.createSymbolicLink(at: made, withDestinationURL: world.root)
        #expect(EngineHelperPlaces.prepareWorkParent(in: base) == nil, "a link is refused")
        #expect(EngineJoin.make(for: .test, paths: world.paths, executable: Built.executable, defaults: world.defaults,
                                log: { _, _ in }) == nil)
    }

    @Test("Settings come from the test copy's defaults, trimmed, and unset means not set")
    func settingsFromDefaults() throws {
        let world = try World()
        defer { world.clean() }
        #expect(EngineJoin.settings(from: world.defaults) == EngineHelperSettings(nodePath: "", helperPath: "", logbookPath: ""))
        world.defaults.set("  /invented/node \n", forKey: "EngineHelperNode")
        world.defaults.set("/invented/helper.js", forKey: "EngineHelperScript")
        world.defaults.set("/invented/test/trace.db", forKey: "EngineHelperLogbook")
        world.defaults.set(true, forKey: "EngineHelperStopAnswering")
        #expect(EngineJoin.settings(from: world.defaults) == EngineHelperSettings(nodePath: "/invented/node", helperPath: "/invented/helper.js",
                                                                                 logbookPath: "/invented/test/trace.db", stopAnswering: true))
    }

    @Test("With nothing set the line says to set a test logbook, and nothing is started; the real logbook is refused the same way")
    func unsetAndRealLogbook() async throws {
        let world = try World()
        defer { world.clean() }
        let join = try #require(EngineJoin.make(for: .test, paths: world.paths, executable: Built.executable, defaults: world.defaults,
                                                log: { _, _ in }))
        await join.controls.start()
        #expect(join.controls.state == .notSet)
        #expect(world.processes().isEmpty)

        world.defaults.set(Node.path ?? "/bin/sh", forKey: "EngineHelperNode")
        world.defaults.set("/invented/helper.js", forKey: "EngineHelperScript")
        world.defaults.set(EngineHelperSettings.realLogbookPath, forKey: "EngineHelperLogbook")
        await join.controls.retry()
        #expect(join.controls.state == .notSet, "the engine's real logbook is never read by Test")
        #expect(world.processes().isEmpty)
    }

    @Test("Live: set the paths, Retry, and the line reads running; quit says goodbye and leaves no process",
          .enabled(if: Node.path != nil && FileManager.default.isExecutableFile(atPath: Built.directory.appendingPathComponent("ParticipantSupervisor").path)))
    func liveStartAndQuit() async throws {
        let world = try World()
        defer { world.clean() }
        let logged = Logged()
        let join = try #require(EngineJoin.make(for: .test, paths: world.paths, executable: Built.executable, defaults: world.defaults,
                                                log: { event, detail in logged.add("\(event) \(detail)") }))
        await join.controls.start()
        #expect(join.controls.state == .notSet)

        // The owner sets the three paths; the next Retry reads them.
        world.defaults.set(try #require(Node.path), forKey: "EngineHelperNode")
        world.defaults.set(try world.writeHelper(), forKey: "EngineHelperScript")
        world.defaults.set(world.root.appendingPathComponent("invented-trace.db").path, forKey: "EngineHelperLogbook")
        await join.controls.retry()
        #expect(join.controls.state == .running(version: "9.9.9"))
        #expect(DeskEngineStatusWording.line(join.controls.state) == "Engine: running (9.9.9)")
        #expect(!world.processes().isEmpty)
        #expect(await join.controls.listRuns() == .success(DeskEngineRunList(runs: [])))

        let began = Date()
        join.sayGoodbyeAtQuit()
        #expect(Date().timeIntervalSince(began) < 3.5, "quit never waits long")
        #expect(await waitUntil(seconds: 8) { world.processes().isEmpty }, "no process left: \(world.processes())")
        #expect(logged.all.contains { $0.hasPrefix("engine.wiring.on") })
        #expect(!logged.all.contains { $0.contains(world.token) }, "no path reaches the log")
    }

    @Test("The log names a state with a fixed word, never a path or a version")
    func logNames() {
        #expect(EngineJoin.logName(.notFound(path: "/invented/secret/path")) == "not-found")
        #expect(EngineJoin.logName(.memorySettingsRefused(.realVault)) == "memory-settings-refused")
        #expect(EngineJoin.logName(.running(version: "9.9.9")) == "running")
        #expect(EngineJoin.logName(.versionMismatch(seen: 2, expected: 1)) == "version-mismatch")
    }
}

final class Logged: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
