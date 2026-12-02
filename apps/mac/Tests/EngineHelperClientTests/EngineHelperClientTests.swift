import Darwin
import Foundation
@testable import EngineHelperClient
import Testing

// The engine helper's client (docs/plans/engine-join-runs.md, pull request 3),
// against a fake helper that answers from the shared invented cases
// (docs/engine-helper-v1.json), under the real participant supervisor.
// Never the engine's helper, never a real logbook.

final class ProductsMarker {}

enum Built {
    static let directory = Bundle(for: ProductsMarker.self).bundleURL.deletingLastPathComponent()
    static var supervisor: String { directory.appendingPathComponent("ParticipantSupervisor").path }
    static var testHost: String { directory.appendingPathComponent("EngineHelperTestHost").path }
}

enum Node {
    static let path: String? = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

enum Cases {
    static let url = Bundle.module.url(forResource: "engine-helper-v1", withExtension: "json")!
    static var data: Data { try! Data(contentsOf: url) }
    static var all: [[String: Any]] {
        let root = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        return root["cases"] as! [[String: Any]]
    }
    static func reply(_ name: String) -> Data {
        let found = all.first { $0["name"] as? String == name }!
        return try! JSONSerialization.data(withJSONObject: found["reply"]!)
    }
    static func requestId(_ name: String) -> String {
        let found = all.first { $0["name"] as? String == name }!
        return ((found["request"] as? [String: Any])?["requestId"] as? String) ?? ""
    }
}

/// A fake helper: answers each request with the shared case for the same
/// operation and payload, with the request's own id. The logbook path picks
/// the behavior: a name containing `missing` uses the no-logbook cases,
/// `wrong-version` answers hello with contract version 2, `garbage` answers
/// with a line that isn't JSON, `crash` exits after hello. `runs.get` for
/// `invented-hang` is never answered.
enum FakeHelper {
    static let source = #"""
    import { readFileSync } from "node:fs";
    import { createInterface } from "node:readline";
    const args = process.argv.slice(2);
    const db = args[args.indexOf("--db") + 1] ?? "";
    const quiet = args.includes("--test-stop-answering");
    const doc = JSON.parse(readFileSync(new URL("./engine-helper-v1.json", import.meta.url), "utf8"));
    const logbook = db.includes("missing") ? "missing" : "sample";
    const slowBye = db.includes("slow-bye");
    const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
    const rl = createInterface({ input: process.stdin });
    let hellos = 0;
    rl.on("line", (line) => {
      if (quiet) return;
      const req = JSON.parse(line);
      if (req.operation === "runs.get" && req.payload.runId === "invented-hang") return;
      if (req.operation === "hello" && db.includes("refuse-hello")) {
        process.stdout.write(JSON.stringify({ v: 1, requestId: req.requestId, operation: "hello", outcome: "refused", reason: "unsupported-version" }) + "\n");
        return;
      }
      if (db.includes("garbage") && req.operation !== "hello") { process.stdout.write("not json\n"); return; }
      if (db.includes("tiny-lines") && req.operation === "runs.list") {
        // A valid reply, then a million one-byte lines nobody asked for.
        const found = doc.cases.find((c) => c.name === "runs.list, sample logbook");
        process.stdout.write(JSON.stringify({ ...found.reply, requestId: req.requestId }) + "\n" + "x\n".repeat(500000));
        return;
      }
      if (db.includes("flood") && req.operation === "runs.list") {
        // 64 MiB of short, newline-terminated lines nobody asked for.
        const block = ("x".repeat(63) + "\n").repeat(16384);
        let sent = 0;
        const more = () => { while (sent < 64) { sent += 1; if (!process.stdout.write(block)) return process.stdout.once("drain", more); } };
        more();
        return;
      }
      if (db.includes("endless") && req.operation === "runs.list") {
        // 64 MiB with no newline: far past the per-line allowance.
        const block = "x".repeat(1048576);
        let sent = 0;
        const more = () => { while (sent < 64) { sent += 1; if (!process.stdout.write(block)) return process.stdout.once("drain", more); } };
        more();
        return;
      }
      if (db.includes("oversize") && req.operation === "runs.list") {
        process.stdout.write(JSON.stringify({ v: 1, requestId: req.requestId, operation: "runs.list", outcome: "ok", logbook: "ready", runs: [], filler: "x".repeat(1048576 + 65536) }) + "\n");
        return;
      }
      const payload = req.operation === "runs.list" && req.payload.limit === undefined ? { limit: 50 } : req.payload;
      const found = doc.cases.find((c) => c.logbook === logbook && c.request && c.request.v === 1
        && c.request.operation === req.operation && same(c.request.payload, payload))
        ?? doc.cases.find((c) => c.logbook === logbook && c.request && c.request.operation === req.operation);
      const reply = { ...found.reply, requestId: req.requestId };
      if (req.operation === "hello" && db.includes("wrong-version")) reply.contractVersion = 2;
      if (req.operation === "hello" && db.includes("short-operations")) reply.operations = ["hello", "runs.list", "bye"];
      process.stdout.write(JSON.stringify(reply) + "\n");
      if (req.operation === "hello") hellos += 1;
      if (req.operation === "hello" && db.includes("crash")) process.exit(3);
      if (req.operation === "bye") { if (slowBye) setTimeout(() => process.exit(0), 30000); else process.exit(0); }
    });
    rl.on("close", () => { if (slowBye) setTimeout(() => process.exit(0), 30000); else process.exit(0); });
    """#

    /// A folder with the fake helper and the cases beside it, plus a private
    /// work parent. The folder name is unique, so processes can be found by it.
    struct Setup {
        let root: URL
        let helper: String
        let work: URL
        let token: String

        func logbook(_ name: String) -> String { root.appendingPathComponent(name).path }

        func settings(_ logbook: String, stopAnswering: Bool = false) -> EngineHelperSettings {
            EngineHelperSettings(nodePath: Node.path ?? "/invented/node", helperPath: helper,
                                 logbookPath: self.logbook(logbook), stopAnswering: stopAnswering)
        }

        func connection(_ logbook: String, timeout: Duration = .seconds(5), stopAnswering: Bool = false) -> EngineHelperConnection {
            EngineHelperConnection(settings: settings(logbook, stopAnswering: stopAnswering), supervisorPath: Built.supervisor,
                                   workParent: work, timeout: timeout, realLogbook: "/invented/not-the-real/trace.db")
        }

        /// Processes whose command line names this setup's folder.
        func processes() -> [String] {
            let pipe = Pipe()
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            task.arguments = ["-f", token]
            task.standardOutput = pipe
            try? task.run()
            task.waitUntilExit()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return text.split(separator: "\n").map(String.init)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    static func setUp() throws -> Setup {
        let token = "invented-engine-\(UUID().uuidString.lowercased())"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(token)
        let work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        _ = chmod(root.path, 0o700)
        _ = chmod(work.path, 0o700)
        let helper = root.appendingPathComponent("fake-helper.mjs")
        try source.write(to: helper, atomically: true, encoding: .utf8)
        try Cases.data.write(to: root.appendingPathComponent("engine-helper-v1.json"))
        return Setup(root: root, helper: helper.path, work: work, token: token)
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

@Suite("Engine helper client: contract types and the shared cases")
struct EngineHelperContractTests {
    @Test("The cases file is a byte copy of docs/engine-helper-v1.json")
    func byteCopy() throws {
        let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../docs/engine-helper-v1.json").standardizedFileURL
        #expect(try Data(contentsOf: docs) == Cases.data)
    }

    @Test("Every ok case reads into the contract's types; every refused case reads as its reason")
    func everyCaseDecodes() throws {
        typealias C = EngineHelperCodec
        func check<T: Decodable>(_ name: String, _ type: T.Type, _ operation: String) throws -> T {
            try C.decode(type, Cases.reply(name), id: Cases.requestId(name), operation: operation).get()
        }
        let hello = try check("hello, sample logbook", EngineHelperHello.self, "hello")
        #expect(hello.contractVersion == 1 && hello.logbook == "ready" && hello.operations == EngineHelperContract.operations)
        #expect(try check("hello, no logbook yet", EngineHelperHello.self, "hello").logbook == "missing")
        let list = try check("runs.list, sample logbook", EngineHelperRunList.self, "runs.list")
        #expect(list.runs.map(\.runId) == ["invented-run-2", "invented-run-1", "invented-run-big"])
        #expect(list.runs[1].steps == EngineHelperStepCount(total: 2, passed: 1, failed: 1))
        #expect(!list.truncated)
        let limited = try check("runs.list, limit 1", EngineHelperRunList.self, "runs.list")
        #expect(limited.runs.count == 1 && limited.truncated, "older runs beyond the limit are reported")
        let wide = try check("runs.list, long lanes clipped and an unopenable run left out", EngineHelperRunList.self, "runs.list")
        #expect(wide.truncated && wide.runs.count == 4 && wide.runs[0].lanes.count == 8)
        #expect(wide.runs[0].lanes.values.allSatisfy { $0.count <= 80 })
        #expect(try check("runs.list, no logbook yet", EngineHelperRunList.self, "runs.list").runs.isEmpty)
        let failed = try check("runs.get, a failed run", EngineHelperRunDetail.self, "runs.get")
        #expect(failed.steps.map { $0.status } == ["pass", "fail"])
        #expect(failed.steps[1].checks.first?.items.first?.note == "missing on disk")
        #expect(failed.events.map { $0.type } == ["agent_call", "agent_reply"])
        #expect(!failed.truncated)
        let big = try check("runs.get, a run past the limits", EngineHelperRunDetail.self, "runs.get")
        #expect(big.truncated && big.steps.count == 200 && big.events.count == 500)
        #expect(big.steps[0].checks.count == 10 && big.steps[0].checks[0].items.count == 20)
        for (name, operation, reason) in [("runs.get, unknown run", "runs.get", "run-not-found"),
                                          ("runs.get, no logbook yet", "runs.get", "logbook-missing"),
                                          ("refused: unknown operation", "runs.start", "unknown-operation")] {
            #expect(C.head(Cases.reply(name), id: Cases.requestId(name), operation: operation).failureValue == .refused(reason), "\(name)")
        }
        for entry in Cases.all {
            let reply = try JSONSerialization.data(withJSONObject: entry["reply"]!)
            #expect(!String(decoding: reply, as: UTF8.self).contains("MUST-NOT-APPEAR"), "\(entry["name"]!)")
        }
    }

    @Test("A reply for another request, another operation or another version is a bad reply")
    func mismatchedReplies() {
        let reply = Cases.reply("hello, sample logbook")
        let id = Cases.requestId("hello, sample logbook")
        #expect(EngineHelperCodec.head(reply, id: "another-id", operation: "hello").failureValue == .badReply)
        #expect(EngineHelperCodec.head(reply, id: id, operation: "runs.list").failureValue == .badReply)
        #expect(EngineHelperCodec.head(Data("not json".utf8), id: id, operation: "hello").failureValue == .badReply)
        #expect(EngineHelperCodec.decode(EngineHelperRunList.self, reply, id: id, operation: "hello").failureValue == .badReply)
    }
}

@Suite("Engine helper client: settings refuse before anything starts")
struct EngineHelperSettingsTests {
    @Test("An empty or relative logbook, or the engine's real one (also through a link), is not set")
    func logbookRefusals() throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let real = setup.logbook("real/trace.db")
        try FileManager.default.createDirectory(atPath: setup.logbook("real"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: real, contents: Data())
        try FileManager.default.createSymbolicLink(atPath: setup.logbook("link.db"), withDestinationPath: real)
        let node = Node.path ?? "/bin/sh"
        func settings(_ logbook: String) -> EngineHelperSettings {
            EngineHelperSettings(nodePath: node, helperPath: setup.helper, logbookPath: logbook)
        }
        #expect(settings("").refusal(realLogbook: real) == .notSet)
        #expect(settings("  ").refusal(realLogbook: real) == .notSet)
        #expect(settings("invented/trace.db").refusal(realLogbook: real) == .notSet)
        #expect(settings(real).refusal(realLogbook: real) == .notSet)
        #expect(settings(setup.logbook("link.db")).refusal(realLogbook: real) == .notSet)
        #expect(settings(setup.logbook("real/../real/trace.db")).refusal(realLogbook: real) == .notSet)
        #expect(settings(setup.logbook("invented-test.db")).refusal(realLogbook: real) == nil)
        #expect(EngineHelperStatus.notSet.line == "Engine: not started, set a test logbook")
    }

    @Test("A missing Node or helper is not found, with the path tried")
    func notFound() throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let logbook = setup.logbook("invented-test.db")
        let noNode = EngineHelperSettings(nodePath: "/invented/no/node", helperPath: setup.helper, logbookPath: logbook)
        #expect(noNode.refusal() == .notFound(path: "/invented/no/node"))
        let noHelper = EngineHelperSettings(nodePath: Node.path ?? "/bin/sh", helperPath: "/invented/no/helper.js", logbookPath: logbook)
        #expect(noHelper.refusal() == .notFound(path: "/invented/no/helper.js"))
        #expect(EngineHelperStatus.notFound(path: "/invented/no/node").line == "Engine: not found (tried /invented/no/node)")
    }
}

@Suite("Engine helper client: live, under the real supervisor", .enabled(if: Node.path != nil), .serialized)
struct EngineHelperLiveTests {
    @Test("Start, list, get, a refusal, then stop: running with the helper's version, and no process left")
    func happyPath() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-sample.db")
        #expect(await connection.start() == .running(version: "0.1.0"))
        #expect(await connection.status.line == "Engine: running (0.1.0)")
        let list = try await connection.listRuns()
        #expect(list.logbook == "ready" && list.runs.count == 3)
        let detail = try await connection.run(id: "invented-run-1")
        #expect(detail.run.status == "failed" && detail.steps.count == 2)
        await #expect(throws: EngineHelperError.refused("run-not-found")) { try await connection.run(id: "invented-run-404") }
        #expect(await connection.status == .running(version: "0.1.0"), "a refusal keeps the helper running")
        await connection.stop()
        #expect(await connection.status == .stopped)
        #expect(await waitUntil(seconds: 5) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("A reply line over 1 MiB plus 64 KiB, even complete in one read: a bad reply, the helper is ended")
    func oversize() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-oversize.db")
        #expect(await connection.start() == .running(version: "0.1.0"))
        await #expect(throws: EngineHelperError.badReply) { try await connection.listRuns() }
        #expect(await connection.status == .stopped)
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("Retries fired while the old helper is still being cleaned up start one helper, and stop leaves none")
    func retriesDuringCleanup() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        for _ in 0..<5 {
            let connection = setup.connection("invented-crash.db")
            _ = await connection.start()
            // The helper exits right after hello; its exit events race these retries.
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<6 { group.addTask { _ = await connection.start() } }
            }
            await connection.stop()
            #expect(await waitUntil(seconds: 20) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
        }
    }

    @Test("A Stop while a Retry waits cancels the Retry: nothing runs after Stop")
    func stopCancelsWaitingRetry() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        for _ in 0..<5 {
            let connection = setup.connection("invented-sample.db", timeout: .seconds(1), stopAnswering: true)
            #expect(await connection.start() == .stopped)
            let retry = Task { await connection.start() }
            try await Task.sleep(for: .milliseconds(20))
            await connection.stop()
            let retried = await retry.value
            if case .running = retried { Issue.record("the retry ran after Stop") }
            await connection.stop()
            #expect(await waitUntil(seconds: 20) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
            #expect(await connection.status == .stopped)
        }
    }

    @Test("A reply that never ends is cut off at the reader: a bad reply, the helper is ended, and memory stays bounded")
    func endless() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-endless.db")
        #expect(await connection.start() == .running(version: "0.1.0"))
        let before = residentBytes()
        await #expect(throws: EngineHelperError.badReply) { try await connection.listRuns() }
        #expect(await connection.status == .stopped)
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
        let grown = residentBytes() - before
        #expect(grown < 16 * 1_048_576, "memory grew by \(grown) bytes for a 64 MiB endless line")
    }

    @Test("Starts and stops fired together in any order: when every Stop has returned and no later start was made, nothing runs")
    func startStopStorm() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        for round in 0..<6 {
            let connection = setup.connection(round % 2 == 0 ? "invented-sample.db" : "invented-crash.db")
            if round % 3 != 0 { _ = await connection.start() }
            await withTaskGroup(of: Void.self) { group in
                for i in 0..<12 {
                    group.addTask {
                        try? await Task.sleep(for: .milliseconds(Int.random(in: 0...30)))
                        if i % 3 == 0 { await connection.stop() } else { _ = await connection.start() }
                    }
                }
            }
            // The storm may end on a start; one last Stop settles it.
            await connection.stop()
            #expect(await connection.status == .stopped)
            #expect(await waitUntil(seconds: 20) { setup.processes().isEmpty }, "round \(round): no process left: \(setup.processes())")
            // And nothing comes up afterwards by itself.
            try await Task.sleep(for: .milliseconds(300))
            #expect(setup.processes().isEmpty, "round \(round): a helper came up after Stop")
        }
    }

    @Test("A start made while a Stop is in progress is not taken")
    func noStartDuringStop() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        // This helper won't leave by itself after bye, so Stop is in progress for at least the two
        // seconds it waits before ending the group.
        let connection = setup.connection("invented-slow-bye.db")
        #expect(await connection.start() == .running(version: "0.1.0"))
        let began = Date()
        async let stopped: Void = connection.stop()
        // Starts are made only inside Stop's first 1.5 seconds; on a slow machine fewer are made.
        try await Task.sleep(for: .milliseconds(100))
        var made = 0
        while Date().timeIntervalSince(began) < 1.5, made < 20 {
            _ = await connection.start()
            made += 1
            try await Task.sleep(for: .milliseconds(20))
        }
        await stopped
        #expect(await connection.status == .stopped)
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
        try await Task.sleep(for: .milliseconds(300))
        #expect(setup.processes().isEmpty, "a start made during Stop came up afterwards")
        #expect(await connection.start() == .running(version: "0.1.0"), "a start after Stop returned works")
        await connection.stop()
    }

    @Test("A flood of short lines is cut off at the reader too: the helper is ended, and memory stays bounded")
    func flood() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-flood.db")
        #expect(await connection.start() == .running(version: "0.1.0"))
        let before = residentBytes()
        await #expect(throws: EngineHelperError.badReply) { try await connection.listRuns() }
        #expect(await waitUntil(seconds: 10) { await connection.status == .stopped })
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
        let grown = residentBytes() - before
        #expect(grown < 16 * 1_048_576, "memory grew by \(grown) bytes for a 64 MiB flood of lines")
    }

    @Test("A valid reply followed by half a million one-byte lines: the reply is kept, the helper is ended once, and memory stays bounded")
    func tinyLines() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-tiny-lines.db")
        #expect(await connection.start() == .running(version: "0.1.0"))
        let before = residentBytes()
        let list = try await connection.listRuns()
        #expect(list.runs.count == 3)
        #expect(await waitUntil(seconds: 10) { await connection.status == .stopped }, "the unasked-for lines end the helper")
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
        let grown = residentBytes() - before
        #expect(grown < 32 * 1_048_576, "memory grew by \(grown) bytes for 500,000 one-byte lines")
    }

    @Test("Overlapping retries start one helper, and stop leaves none")
    func overlappingRetries() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-sample.db", timeout: .seconds(1), stopAnswering: true)
        #expect(await connection.start() == .stopped)
        async let a = connection.start()
        async let b = connection.start()
        async let c = connection.start()
        _ = await (a, b, c)
        await connection.stop()
        #expect(await waitUntil(seconds: 20) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("A hello that leaves out a required operation: stopped, never running, and the helper doesn't stay behind")
    func missingOperation() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-short-operations.db")
        #expect(await connection.start() == .stopped)
        await #expect(throws: EngineHelperError.notRunning) { try await connection.listRuns() }
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("A refused hello: stopped, and the helper doesn't stay behind")
    func refusedHello() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-refuse-hello.db")
        #expect(await connection.start() == .stopped)
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("Stop while a request waits: the request fails as stopped, nothing new is taken, and Retry works")
    func stopWhilePending() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-sample.db", timeout: .seconds(60))
        #expect(await connection.start() == .running(version: "0.1.0"))
        let waiting = Task { try await connection.run(id: "invented-hang") }
        try await Task.sleep(for: .milliseconds(200))
        await connection.stop()
        await #expect(throws: EngineHelperError.stopped) { try await waiting.value }
        await #expect(throws: EngineHelperError.notRunning) { try await connection.listRuns() }
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
        #expect(await connection.start() == .running(version: "0.1.0"), "Retry after a stop")
        #expect(try await connection.listRuns().runs.count == 3)
        await connection.stop()
    }

    @Test("Many replies over a long life don't use up an output allowance: the limit is per line")
    func longLife() async throws {
        #expect(EngineHelperConnection.limits.stdoutBytesPerInput)
        #expect(EngineHelperConnection.limits.stdoutBytes == EngineHelperContract.maxReplyBytes + 1)
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-sample.db")
        #expect(await connection.start() == .running(version: "0.1.0"))
        // The past-the-limits run is about 200 KB a reply; 200 of them pass the old 32 MiB allowance.
        for _ in 0..<200 { _ = try await connection.run(id: "invented-run-big") }
        #expect(await connection.status == .running(version: "0.1.0"))
        await connection.stop()
    }

    @Test("No logbook yet: an empty list, not an error")
    func firstRun() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-missing.db")
        #expect(await connection.start() == .running(version: "0.1.0"))
        let list = try await connection.listRuns()
        #expect(list.logbook == "missing" && list.runs.isEmpty)
        await connection.stop()
    }

    @Test("Another contract version: the mismatch is shown, nothing else is asked, and the helper is ended")
    func versionMismatch() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-wrong-version.db")
        #expect(await connection.start() == .versionMismatch(seen: 2))
        await #expect(throws: EngineHelperError.notRunning) { try await connection.listRuns() }
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("A helper that never answers is stuck after the time limit, ended, and no process is left")
    func stuck() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-sample.db", timeout: .seconds(1), stopAnswering: true)
        let start = Date()
        #expect(await connection.start() == .stopped)
        #expect(Date().timeIntervalSince(start) < 15)
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("A helper that crashes: the next request fails as stopped, and Retry starts it again")
    func crashAndRetry() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-crash.db")
        // The helper dies right after hello: the start may see it running, or already gone.
        let first = await connection.start()
        #expect(first == .running(version: "0.1.0") || first == .stopped)
        _ = await waitUntil(seconds: 5) { setup.processes().isEmpty }
        do {
            _ = try await connection.listRuns()
            Issue.record("a crashed helper answered")
        } catch let error as EngineHelperError {
            #expect(error == .stopped || error == .notRunning)
        }
        #expect(await connection.status == .stopped)
        let retried = await connection.start()
        #expect(retried == .running(version: "0.1.0") || retried == .stopped, "Retry starts a fresh helper, which dies again")
        await connection.stop()
    }

    @Test("A helper that dies right after hello never leaves the status at running with nothing running")
    func deadHelperIsNeverRunning() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        for _ in 0..<25 {
            let connection = setup.connection("invented-crash.db")
            _ = await connection.start()
            #expect(await waitUntil(seconds: 10) { setup.processes().isEmpty })
            let settled = await waitUntil(seconds: 5) { await connection.status == .stopped }
            #expect(settled, "the status didn't settle at stopped with no helper")
            try await Task.sleep(for: .milliseconds(100))
            #expect(await connection.status == .stopped, "the status went back to running after the helper was gone")
            await connection.stop()
        }
    }

    @Test("A reply that isn't JSON: a bad reply, the helper is ended")
    func garbage() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("invented-garbage.db")
        #expect(await connection.start() == .running(version: "0.1.0"))
        await #expect(throws: EngineHelperError.badReply) { try await connection.listRuns() }
        #expect(await connection.status == .stopped)
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }
}

@Suite("Engine helper kill proof: the app is killed, and no helper is left", .enabled(if: Node.path != nil), .serialized)
struct EngineHelperKillProofTests {
    func killed(mode: String) async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let host = Process()
        host.executableURL = URL(fileURLWithPath: Built.testHost)
        host.arguments = [Built.supervisor, Node.path!, setup.helper, setup.logbook("invented-sample.db"), setup.work.path, mode]
        let out = Pipe()
        host.standardOutput = out
        try host.run()
        let seen = Seen()
        out.fileHandleForReading.readabilityHandler = { handle in seen.append(handle.availableData) }
        defer { out.fileHandleForReading.readabilityHandler = nil }
        let wanted = mode == "pending" ? "asking" : "running"
        let ready = await waitUntil(seconds: 10) { seen.text.contains(wanted) }
        #expect(ready, "the host started the helper: \(seen.text)")
        #expect(!setup.processes().isEmpty, "the helper is running before the kill")
        kill(host.processIdentifier, SIGKILL)
        // Polled, not waitUntilExit: that wait needs a run loop this task may not be on.
        #expect(await waitUntil(seconds: 10) { !host.isRunning }, "the host is gone")
        // The supervisor ends the group within about 6 s of the app's death.
        #expect(await waitUntil(seconds: 12) { setup.processes().isEmpty }, "no process left: \(setup.processes())")
    }

    @Test("Killed while the helper is idle")
    func killedIdle() async throws { try await killed(mode: "idle") }

    @Test("Killed while a request waits for an answer")
    func killedPending() async throws { try await killed(mode: "pending") }
}

func residentBytes() -> Int {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.resident_size) : 0
}

final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ more: Data) { lock.withLock { data.append(more) } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

extension Result {
    var failureValue: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
