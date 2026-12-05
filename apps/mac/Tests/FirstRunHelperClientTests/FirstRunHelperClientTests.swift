import CryptoKit
import Darwin
@testable import DeskHost
import Foundation
@testable import FirstRunHelperClient
import ParticipantProcess
import ParticipantSupervisorCore
import Testing
import TrueConvoIdentity

// The first-run helper's client (docs/engine-helper-contract-v2.md), against
// a fake helper that answers invented replies, under the real participant
// supervisor. The shared cases file (docs/engine-helper-v2.json) doesn't
// exist yet, so the replies here are this file's own invention. Never the
// engine's helper, never a real folder, no AI tool and no network.

final class ProductsMarker {}

/// Log details, collected for a test.
final class Recorded: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.withLock { items.append(item) } }
    var all: [String] { lock.withLock { items } }
}

enum Built {
    static let directory = Bundle(for: ProductsMarker.self).bundleURL.deletingLastPathComponent()
    static var supervisor: String { directory.appendingPathComponent("ParticipantSupervisor").path }
}

enum Node {
    static let path: String? = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// The fake helper. It answers each request from the engine's shared cases
/// (docs/engine-helper-v2.json, copied beside it): the first case reply for
/// the same operation and payload, else the first for the same operation,
/// with the request's own id. The `--dir` folder's name picks a failure:
/// `silent-hello` never answers hello, `wrong-version` says contract 1 at hello, `missing-operation` leaves
/// `room.ask` out of hello's operations, `no-operations` leaves the list
/// out, `refuse-hello` refuses hello,
/// `crash` exits right after hello, `fault` exits with code 1 and prints
/// nothing on the first request after hello (the engine's unexpected
/// fault), `garbage` answers with a line that isn't JSON, `odd-reason`
/// refuses with a reason the contract doesn't have, `wrong-id` echoes
/// another request id, and `hang` starts a child in its group and never
/// answers after hello. `slow` takes one second over `room.ask`, and
/// `environment` adds what it sees of the environment to `setup.check`'s
/// reply (a field of this test's own, not in the cases).
enum FakeHelper {
    static let source = #"""
    import { spawn } from "node:child_process";
    import { readFileSync } from "node:fs";
    import { createInterface } from "node:readline";
    const args = process.argv.slice(2);
    const dir = args[args.indexOf("--dir") + 1] ?? "";
    const has = (word) => dir.includes(word);
    const doc = JSON.parse(readFileSync(new URL("./engine-helper-v2.json", import.meta.url), "utf8"));
    const pairs = doc.cases.flatMap((c) => c.requests.map((r, i) => ({ request: r.request, reply: c.replies[i] })))
      .filter((p) => p.request && p.reply && p.reply.requestId === p.request.requestId);
    const sorted = (v) => Array.isArray(v) ? v.map(sorted) : v && typeof v === "object"
      ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sorted(v[k])])) : v;
    const same = (a, b) => JSON.stringify(sorted(a)) === JSON.stringify(sorted(b));
    const write = (o) => process.stdout.write(JSON.stringify(o) + "\n");
    const rl = createInterface({ input: process.stdin });
    rl.on("line", (line) => {
      const req = JSON.parse(line);
      const head = { v: 2, requestId: req.requestId, operation: req.operation };
      if (req.operation === "hello" && has("silent-hello")) return;
      if (req.operation === "hello" && has("refuse-hello")) return write({ ...head, outcome: "refused", reason: "unsupported-version" });
      if (req.operation !== "hello" && req.operation !== "bye") {
        if (has("hang")) return;
        if (has("fault")) process.exit(1);
        if (has("garbage")) return process.stdout.write("not json\n");
        if (has("odd-reason")) return write({ ...head, outcome: "refused", reason: "invented-reason" });
        if (has("wrong-id")) return write({ ...head, requestId: "another", outcome: "ok" });
      }
      const found = pairs.find((p) => p.request.operation === req.operation && same(p.request.payload, req.payload))
        ?? pairs.find((p) => p.request.operation === req.operation && p.reply.outcome === "ok");
      const reply = { ...found.reply, requestId: req.requestId };
      if (req.operation === "hello" && has("wrong-version")) reply.contractVersion = 1;
      if (req.operation === "hello" && has("missing-operation")) reply.operations = reply.operations.filter((name) => name !== "room.ask");
      if (req.operation === "hello" && has("no-operations")) delete reply.operations;
      if (req.operation === "setup.check" && has("environment")) {
        reply.seenEnvironment = { key: process.env.ANTHROPIC_API_KEY ?? null, path: process.env.PATH ?? null, home: process.env.HOME ?? null };
      }
      if (req.operation === "room.ask" && has("slow")) setTimeout(() => write(reply), 1000); else write(reply);
      if (req.operation === "hello" && has("crash")) process.exit(3);
      if (req.operation === "hello" && has("hang")) spawn(process.execPath, ["-e", "setInterval(() => {}, 1000)", dir], { stdio: "ignore" });
      if (req.operation === "bye") process.exit(0);
    });
    rl.on("close", () => process.exit(0));
    """#

    struct Setup {
        let root: URL
        let helper: String
        let work: URL
        let token: String
        let realDir: String
        let realVault: String

        func dir(_ name: String) -> String { root.appendingPathComponent("dir-\(name)").path }
        var vault: String { root.appendingPathComponent("vault").path }

        func settings(_ name: String) -> FirstRunHelperSettings {
            FirstRunHelperSettings(nodePath: Node.path ?? "/invented/node", helperPath: helper, dirPath: dir(name), vaultPath: vault)
        }

        func connection(_ name: String, waits: FirstRunHelperWaits = FirstRunHelperWaits(short: .seconds(5)),
                        environment: [String: String]? = nil) -> FirstRunHelperConnection {
            connection(settings(name), waits: waits, environment: environment)
        }

        func connection(_ settings: FirstRunHelperSettings, waits: FirstRunHelperWaits = FirstRunHelperWaits(short: .seconds(5)),
                        environment: [String: String]? = nil) -> FirstRunHelperConnection {
            FirstRunHelperConnection(settings: settings, supervisorPath: Built.supervisor, workParent: work, waits: waits,
                                     realDir: realDir, realVault: realVault,
                                     environment: environment ?? ["HOME": NSHomeDirectory(), "PATH": "/invented/bin:/usr/bin"])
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
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(separator: "\n").map(String.init)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    static func setUp() throws -> Setup {
        let token = "invented-first-run-\(UUID().uuidString.lowercased())"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(token)
        let work = root.appendingPathComponent("work")
        let real = root.appendingPathComponent("pretend-home/.tca")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: real.appendingPathComponent("first-run"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: real.appendingPathComponent("memory-vault"), withIntermediateDirectories: true)
        _ = chmod(root.path, 0o700)
        _ = chmod(work.path, 0o700)
        let helper = root.appendingPathComponent("fake-first-run-helper.mjs")
        try source.write(to: helper, atomically: true, encoding: .utf8)
        try Cases.data.write(to: root.appendingPathComponent("engine-helper-v2.json"))
        return Setup(root: root, helper: helper.path, work: work, token: token,
                     realDir: real.appendingPathComponent("first-run").path, realVault: real.appendingPathComponent("memory-vault").path)
    }
}

/// The engine's shared v2 cases (a byte copy of docs/engine-helper-v2.json
/// from the first-run screens branch).
enum Cases {
    static let sha256 = "2c23f8e2e9139e8f389402216d824acfc9906b5ee59d5d75079c943b107c022f"
    static let url = Bundle.module.url(forResource: "engine-helper-v2", withExtension: "json")!
    static var data: Data { try! Data(contentsOf: url) }

    /// Every request with its reply, in file order.
    static var pairs: [(request: JSONValue, reply: JSONValue)] {
        guard case .array(let cases)? = (try? JSONValue.decode(data))?.objectValue?["cases"] else { return [] }
        return cases.flatMap { entry -> [(request: JSONValue, reply: JSONValue)] in
            guard let object = entry.objectValue, case .array(let requests)? = object["requests"],
                  case .array(let replies)? = object["replies"] else { return [] }
            return zip(requests, replies).map { ($0.objectValue?["request"] ?? $0.objectValue?["requestLine"] ?? .null, $1) }
        }
    }

    /// The first ok reply for `operation` and `payload`, without its envelope.
    static func okFields(_ operation: String, _ payload: [String: JSONValue]) -> [String: JSONValue]? {
        let match = pairs.first {
            $0.request.objectValue?["operation"] == .string(operation) && $0.request.objectValue?["payload"] == .object(payload)
        }
        guard var reply = match?.reply.objectValue, reply["outcome"] == .string("ok") else { return nil }
        for key in ["v", "requestId", "operation", "outcome"] { reply.removeValue(forKey: key) }
        return reply
    }
}

extension Data {
    var sha256Hex: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

extension JSONValue {
    var items: [JSONValue]? {
        if case .array(let items) = self { return items }
        return nil
    }
}

func waitUntil(seconds: Double, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}

@Suite("First-run helper launch: the supervisor's third pinned command line")
struct FirstRunHelperLaunchRuleTests {
    static let pinned = ["/invented/helper.mjs", "--dir", "/invented/test/first-run", "--vault", "/invented/test/memory-vault"]

    @Test("The pinned list, exactly, with Node as the binary and no network block")
    func pinnedArguments() {
        #expect(FirstRunHelperCommandLineRule.arguments(helperPath: "/invented/helper.mjs", dirPath: "/invented/test/first-run",
                                                        vaultPath: "/invented/test/memory-vault") == Self.pinned)
        #expect(FirstRunHelperCommandLineRule.isPinned(binary: "/invented/node", arguments: Self.pinned))
        var js = Self.pinned
        js[0] = "/invented/helper.js"
        #expect(FirstRunHelperCommandLineRule.isPinned(binary: "/invented/node", arguments: js))
        #expect(!Self.pinned.contains(NetworkBlockRule.profile))
    }

    @Test("Anything else is not pinned, and the other two launches' lists are not this one")
    func refusals() {
        var cases: [(String, [String])] = [
            ("invented/node", Self.pinned),
            ("/invented/../node", Self.pinned),
            ("", Self.pinned),
            ("/invented/node", Array(Self.pinned.dropLast())),
            ("/invented/node", Self.pinned + ["--extra"]),
            ("/invented/node", [])
        ]
        for (index, bad) in [(0, "/invented/helper.sh"), (0, "invented/helper.mjs"), (1, "--directory"), (2, "invented/dir"),
                             (2, "/invented/../dir"), (3, "--memory"), (4, "/invented/va\u{7}ult"), (4, "")] {
            var arguments = Self.pinned
            arguments[index] = bad
            cases.append(("/invented/node", arguments))
        }
        var swapped = Self.pinned
        swapped.swapAt(1, 3)
        cases.append(("/invented/node", swapped))
        for (binary, arguments) in cases {
            #expect(!FirstRunHelperCommandLineRule.isPinned(binary: binary, arguments: arguments), "\(binary) \(arguments)")
        }
        #expect(!CLICommandLineRule.isPinned(Self.pinned))
        #expect(!EngineHelperCommandLineRule.isPinned(binary: "/invented/node", arguments: Self.pinned))
        let engine = EngineHelperCommandLineRule.arguments(nodePath: "/invented/node", helperPath: "/invented/helper.js",
                                                           logbookPath: "/invented/trace.db")
        #expect(!FirstRunHelperCommandLineRule.isPinned(binary: NetworkBlockRule.toolPath, arguments: engine))
        #expect(!FirstRunHelperCommandLineRule.isPinned(binary: "/invented/claude", arguments: CLICommandLineRule.arguments(model: "invented")))
    }

    @Test("The spawner refuses a first-run launch the rule does not pin, before making any process")
    func spawnerRefuses() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("first-run-launch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let folder = try ParticipantWorkingFolder.create(under: parent)
        defer { _ = folder.remove() }
        let launch = FirstRunHelperProcessLaunch(supervisorPath: "/invented/supervisor", nodePath: "/invented/node",
                                                 helperPath: "/invented/helper.sh", dirPath: "/invented/dir",
                                                 vaultPath: "/invented/vault", environment: [], workingFolder: folder)
        #expect(throws: ParticipantSpawnError.invalidLaunch) { try ParticipantProcessSpawner().spawn(launch) }
    }
}

@Suite("First-run helper settings")
struct FirstRunHelperSettingsTests {
    @Test("Empty, relative or dotted paths, a missing Node or helper, and a helper that isn't .js or .mjs are refused")
    func refusedSettings() throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        // Only "is this file executable" is checked here, so any executable does.
        let node = Node.path ?? "/bin/sh"
        let good = FirstRunHelperSettings(nodePath: node, helperPath: setup.helper, dirPath: setup.dir("fine"), vaultPath: setup.vault)
        #expect(good.isAllowed(realDir: setup.realDir, realVault: setup.realVault))
        var bad: [FirstRunHelperSettings] = []
        for keyPath in [\FirstRunHelperSettings.nodePath, \.helperPath, \.dirPath, \.vaultPath] {
            for value in ["", "   ", "relative/path", "/invented/../escape"] {
                var settings = good
                settings[keyPath: keyPath] = value
                bad.append(settings)
            }
        }
        var settings = good
        settings.nodePath = setup.root.appendingPathComponent("no-node").path
        bad.append(settings)
        settings = good
        settings.helperPath = setup.root.appendingPathComponent("missing.mjs").path
        bad.append(settings)
        settings = good
        settings.helperPath = setup.root.path
        bad.append(settings)
        for each in bad {
            #expect(!each.isAllowed(realDir: setup.realDir, realVault: setup.realVault), "\(each)")
        }
    }

    @Test("The engine's real first-run and memory folders are refused, through links and inside them, for either setting")
    func realFolderRefused() throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        // Only "is this file executable" is checked here, so any executable does.
        let node = Node.path ?? "/bin/sh"
        let link = setup.root.appendingPathComponent("link-to-real")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: setup.realDir)
        let vaultLink = setup.root.appendingPathComponent("link-to-vault")
        try FileManager.default.createSymbolicLink(atPath: vaultLink.path, withDestinationPath: setup.realVault)
        // The last three hold a real folder: the engine's own folder, the home above it, and a link to it.
        let engineFolder = URL(fileURLWithPath: setup.realDir).deletingLastPathComponent()
        let engineLink = setup.root.appendingPathComponent("link-to-engine-folder")
        try FileManager.default.createSymbolicLink(atPath: engineLink.path, withDestinationPath: engineFolder.path)
        for folder in [setup.realDir, setup.realVault, link.path, vaultLink.path, setup.realDir + "/inside",
                       link.path + "/not-yet-made", setup.realDir + "/",
                       engineFolder.path, engineFolder.deletingLastPathComponent().path, engineLink.path] {
            let asDir = FirstRunHelperSettings(nodePath: node, helperPath: setup.helper, dirPath: folder, vaultPath: setup.vault)
            let asVault = FirstRunHelperSettings(nodePath: node, helperPath: setup.helper, dirPath: setup.dir("fine"), vaultPath: folder)
            #expect(!asDir.isAllowed(realDir: setup.realDir, realVault: setup.realVault), "\(folder)")
            #expect(!asVault.isAllowed(realDir: setup.realDir, realVault: setup.realVault), "\(folder)")
        }
        // The real folders themselves name the home folder's .tca.
        #expect(FirstRunHelperSettings.realDirPath == NSHomeDirectory() + "/.tca/first-run")
        #expect(FirstRunHelperSettings.realVaultPath == NSHomeDirectory() + "/.tca/memory-vault")
    }

    @Test("Refused settings: every request is first-run-off and nothing starts")
    func offStartsNothing() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let node = Node.path ?? "/invented/node"
        let connection = setup.connection(FirstRunHelperSettings(nodePath: node, helperPath: setup.helper, dirPath: setup.realDir,
                                                                 vaultPath: setup.vault))
        #expect(!connection.isOn)
        for request in FirstRunRequest.allCases {
            #expect(await connection.ask(request, body: [:]) == .refused(.off))
        }
        #expect(setup.processes().isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: setup.work.path))?.isEmpty == true)
    }

    @Test("The four settings come from the Test app's defaults, and only True Convo Test makes a connection")
    func testOnly() throws {
        let suite = "invented.first-run.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/invented/node", forKey: "FirstRunHelperNode")
        defaults.set("/invented/helper.mjs", forKey: "FirstRunHelperScript")
        defaults.set("/invented/dir", forKey: "FirstRunHelperDir")
        defaults.set("/invented/vault", forKey: "FirstRunHelperVault")
        #expect(FirstRunTestSetup.settings(from: defaults)
                == FirstRunHelperSettings(nodePath: "/invented/node", helperPath: "/invented/helper.mjs", dirPath: "/invented/dir",
                                          vaultPath: "/invented/vault"))
        let executable = URL(fileURLWithPath: "/invented/True Convo Test.app/Contents/MacOS/True Convo Test")
        #expect(FirstRunTestSetup.make(for: .release, defaults: defaults, executable: executable, log: { _, _ in }) == nil)
        #expect(FirstRunTestSetup.make(for: .test, defaults: defaults, executable: nil, log: { _, _ in }) == nil)
        // The invented paths don't exist, so the settings are refused and
        // no connection is made: the Desk isn't offered `firstRun.ask` and
        // runs the sample setup.
        let states = Recorded()
        #expect(FirstRunTestSetup.make(for: .test, defaults: defaults, executable: executable, log: { states.add($1) }) == nil)
        #expect(states.all == ["state=off"])
        // With four settings that are accepted, Test gets its connection.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("invented-first-run-settings-\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appendingPathComponent("helper.mjs")
        try Data().write(to: helper)
        defaults.set("/bin/sh", forKey: "FirstRunHelperNode")
        defaults.set(helper.path, forKey: "FirstRunHelperScript")
        defaults.set(root.appendingPathComponent("dir").path, forKey: "FirstRunHelperDir")
        defaults.set(root.appendingPathComponent("vault").path, forKey: "FirstRunHelperVault")
        let made = FirstRunTestSetup.make(for: .test, defaults: defaults, executable: executable, log: { states.add($1) })
        #expect(made?.isOn == true)
        #expect(states.all == ["state=off", "state=on"])
        #expect(FirstRunTestSetup.settings(from: UserDefaults(suiteName: "invented.empty.\(UUID().uuidString)")!)
                == FirstRunHelperSettings(nodePath: "", helperPath: "", dirPath: "", vaultPath: ""))
    }
}

@Suite("The engine's shared v2 cases")
struct FirstRunSharedCaseTests {
    @Test("The copy is the engine's final file, by its SHA-256")
    func pinned() {
        let digest = Data(Cases.data).sha256Hex
        #expect(digest == Cases.sha256)
        #expect(Cases.pairs.count >= 35)
    }

    @Test("Every reply to a request the app sends reads as the contract says: ok fields handed through, refusals with the helper's reason")
    func everyReplyReads() throws {
        var read = 0
        for (request, reply) in Cases.pairs {
            guard let fields = request.objectValue, let id = fields["requestId"]?.stringValue,
                  let operation = fields["operation"]?.stringValue,
                  operation == "hello" || operation == "bye" || FirstRunRequest(rawValue: operation) != nil else { continue }
            let replyObject = try #require(reply.objectValue)
            // A reply to an envelope the helper couldn't read echoes null;
            // the app never sends such a line.
            guard replyObject["operation"]?.stringValue == operation else { continue }
            let line = reply.canonicalData()
            switch replyObject["outcome"]?.stringValue {
            case "ok":
                var expected = replyObject
                for key in ["v", "requestId", "operation", "outcome"] { expected.removeValue(forKey: key) }
                #expect(FirstRunHelperCodec.read(line, id: id, operation: operation) == .ok(expected), "\(operation)")
                if operation == "hello" { #expect(expected["contractVersion"] == .number(2)) }
            default:
                let reason = try #require(replyObject["reason"]?.stringValue)
                #expect(FirstRunHelperContract.refusalReasons.contains(reason))
                // A request the app would never send (a bad version, an
                // unknown field) may still be refused; the reply reads the same.
                #expect(FirstRunHelperCodec.read(line, id: id, operation: operation) == .refused(reason), "\(operation) \(reason)")
            }
            #expect(FirstRunHelperCodec.read(line, id: "another", operation: operation) == .bad, "another id is a bad reply")
            read += 1
        }
        #expect(read >= 50)
    }
}

@Suite("First-run helper connection", .serialized, .enabled(if: Node.path != nil))
struct FirstRunHelperConnectionTests {
    @Test("Started by the first request: hello, then each reply handed through without its envelope; a helper refusal leaves it running")
    func startAndRoundTrip() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("plain")
        #expect(setup.processes().isEmpty, "nothing starts before the first request")
        let launch: [String: JSONValue] = ["launch": .bool(true)]
        let next = await connection.ask(.interviewNext, body: launch)
        #expect(next == .reply(try #require(Cases.okFields("interview.next", launch))))
        #expect(!setup.processes().isEmpty, "the helper runs")
        let empty: [String: JSONValue] = ["questionId": .string("name"), "answer": .string("   ")]
        // A request that asks an AI is taken only after this helper process's own setup report was read.
        #expect(await connection.ask(.interviewAnswer, body: empty) == .refused(.stopped), "no setup.check yet: nothing is sent")
        #expect(await connection.ask(.setupCheck, body: [:]) == .reply(try #require(Cases.okFields("setup.check", [:]))))
        #expect(await connection.ask(.interviewAnswer, body: empty) == .refused("invalid-payload"))
        let answer: [String: JSONValue] = ["questionId": .string("name"), "answer": .string("I'm Sam Invented, short and direct please")]
        #expect(await connection.ask(.interviewAnswer, body: answer) == .reply(try #require(Cases.okFields("interview.answer", answer))),
                "a refusal leaves the helper running")
        #expect(await connection.ask(.setupCheck, body: [:]) == .reply(try #require(Cases.okFields("setup.check", [:]))))
        await connection.stop()
        #expect(await waitUntil(seconds: 10) { setup.processes().isEmpty }, "bye ends it")
        #expect(await connection.ask(.interviewNext, body: [:]) == .refused(.stopped), "nothing after stop")
        #expect(setup.processes().isEmpty)
    }

    @Test("An API key in the app's environment reaches the helper unchanged, with the rest of the environment")
    func environmentPassesThrough() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let environment = ["HOME": "/invented/home", "PATH": "/invented/bin:/usr/bin", "ANTHROPIC_API_KEY": "invented-not-a-key"]
        let connection = setup.connection("environment", environment: environment)
        guard case .reply(let reply) = await connection.ask(.setupCheck, body: ["again": .bool(true)]) else {
            Issue.record("setup.check answered")
            return
        }
        #expect(reply["seenEnvironment"] == .object(["key": .string("invented-not-a-key"), "path": .string("/invented/bin:/usr/bin"),
                                                     "home": .string("/invented/home")]))
        var withoutSeen = reply
        withoutSeen.removeValue(forKey: "seenEnvironment")
        #expect(withoutSeen == Cases.okFields("setup.check", ["again": .bool(true)]) ?? Cases.okFields("setup.check", [:]))
        await connection.stop()
    }

    @Test("Another contract version, a hello that leaves out an operation or the whole list, a refused hello, a crash and an engine fault (exit 1, nothing printed) are first-run-stopped and leave no process")
    func stoppedStarts() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        for name in ["wrong-version", "missing-operation", "no-operations", "refuse-hello", "crash", "fault"] {
            let connection = setup.connection(name)
            #expect(await connection.ask(.interviewNext, body: [:]) == .refused(.stopped), "\(name)")
            #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "\(name) leaves nothing")
            await connection.stop()
        }
    }

    @Test("A bad reply (not JSON, an unknown reason, another request id) ends the helper; it doesn't restart by itself")
    func badReplies() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        for name in ["garbage", "odd-reason", "wrong-id"] {
            let connection = setup.connection(name)
            #expect(await connection.ask(.interviewNext, body: [:]) == .refused(.stopped), "\(name)")
            #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "\(name) ended")
            try? await Task.sleep(for: .milliseconds(500))
            #expect(setup.processes().isEmpty, "\(name) not restarted by itself")
            await connection.stop()
        }
    }

    @Test("A request past its waiting time is first-run-timeout and ends the whole process group")
    func timeoutEndsTheGroup() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("hang", waits: FirstRunHelperWaits(short: .seconds(2), setup: .seconds(2), asksAI: .seconds(2)))
        let started = Date()
        #expect(await connection.ask(.interviewNext, body: [:]) == .refused(.timeout))
        #expect(Date().timeIntervalSince(started) >= 2)
        #expect(setup.processes().isEmpty, "the helper and the child it started are gone when the refusal comes back")
        await connection.stop()
    }

    @Test("A helper that never answers hello is first-run-timeout, like any request past its time, and leaves no process")
    func silentHello() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("silent-hello", waits: FirstRunHelperWaits(short: .seconds(2), setup: .seconds(2), asksAI: .seconds(2)))
        #expect(await connection.ask(.interviewNext, body: [:]) == .refused(.timeout))
        #expect(await waitUntil(seconds: 15) { setup.processes().isEmpty }, "nothing left")
        await connection.stop()
    }

    @Test("Each request buys room for one reply and no more: output past it is cut off in the reader, before it is queued")
    func outputAllowance() {
        #expect(FirstRunHelperConnection.limits.stdoutBytesPerInput)
        #expect(FirstRunHelperConnection.limits.stdoutBytes == FirstRunHelperContract.maxReplyBytes + 1)
    }

    @Test("A second request while one runs is first-run-busy")
    func busy() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("busy-slow")
        #expect(await connection.ask(.interviewNext, body: [:]) != .refused(.stopped))
        guard case .reply = await connection.ask(.setupCheck, body: [:]) else {
            Issue.record("setup.check didn't answer")
            return
        }
        let slow = Task { await connection.ask(.roomAsk, body: ["question": .string("Where do I start?")]) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await connection.ask(.interviewNext, body: [:]) == .refused(.busy))
        guard case .reply(let room) = await slow.value else {
            Issue.record("the slow request still answers")
            return
        }
        #expect(room == Cases.okFields("room.ask", ["question": .string("Where do I start?")]))
        #expect(await connection.ask(.interviewNext, body: [:]) != .refused(.busy), "free again")
        await connection.stop()
    }

    @Test("Quit: bye without waiting, and later requests refused")
    func sayByeAtQuit() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("quit")
        _ = await connection.ask(.interviewNext, body: [:])
        #expect(!setup.processes().isEmpty)
        connection.sayByeAtQuit()
        #expect(await waitUntil(seconds: 10) { setup.processes().isEmpty }, "the helper ends after bye")
        #expect(await connection.ask(.interviewNext, body: [:]) == .refused(.stopped))
        await connection.stop()
    }

    @Test("firstRun.ask through DeskHostProtocol reaches the real helper and comes back")
    func throughTheDeskHost() async throws {
        let setup = try FakeHelper.setUp()
        defer { setup.remove() }
        let connection = setup.connection("desk")
        let store = try ProofStore(directory: setup.root.appendingPathComponent("desk-store"), keys: InventedInMemoryKeyProvider(),
                                   seed: .inventedRevisionZero())
        defer { store.close() }
        let host = DeskHostProtocol(store: store, connections: ConnectionRegistry(), drafts: DraftBindingRegistry(),
                                    info: HostInfo(appVersion: "0.0-test", hostBuild: "test-build").withFirstRun(connection))
        let issued = await host.issueConnection()
        let id = UUID().canonicalString
        let envelope = """
        {"v":1,"requestId":"\(id)","connectionId":"\(issued.id)","generation":\(issued.generation),"operation":"firstRun.ask",\
        "payload":{"request":"interview.next","body":{}}}
        """
        let reply = await host.handle(data: Data(envelope.utf8))
        #expect(reply.outcome == .ok && reply.requestId == id && reply.operation == "firstRun.ask")
        #expect(reply.fields["reply"] == .object(try #require(Cases.okFields("interview.next", [:]))))
        #expect(reply.fields["reply"]?.objectValue?["requestId"] == nil, "the helper's envelope is removed")
        let capabilities = await host.handle(HostRequest(requestId: UUID(), connectionId: issued.id, generation: issued.generation,
                                                          operation: .capabilities, payload: [:]))
        #expect(capabilities.capabilities?["operations"]?.items?.last == .string("firstRun.ask"))
        await connection.stop()
        await host.close()
    }
}
