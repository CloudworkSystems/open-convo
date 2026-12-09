import DeskWindowKit
import EngineHelperClient
@testable import EngineHelperDeskControls
import Foundation
import Testing

// The engine helper behind the status line, against the real connection.
// These cases need no helper process: the settings refuse before any start.
// The live path (a fake helper under the real supervisor) is covered by
// EngineHelperClientTests; the line's own drawing by DeskWindowKitTests.

@MainActor
@Suite("Engine helper behind the Desk window's status line")
struct EngineHelperDeskControlsTests {
    func connection(node: String, helper: String, logbook: String) -> EngineHelperConnection {
        EngineHelperConnection(settings: EngineHelperSettings(nodePath: node, helperPath: helper, logbookPath: logbook),
                               supervisorPath: "/invented/supervisor",
                               workParent: FileManager.default.temporaryDirectory, timeout: .seconds(1),
                               realLogbook: "/invented/not-the-real/trace.db")
    }

    @Test("Every connection status maps to one window state")
    func mapping() {
        typealias C = EngineHelperDeskControls
        #expect(C.state(.notStarted) == .notStarted)
        #expect(C.state(.notSet) == .notSet)
        #expect(C.state(.notFound(path: "/invented/node")) == .notFound(path: "/invented/node"))
        #expect(C.state(.starting) == .starting)
        #expect(C.state(.running(version: "0.1.0")) == .running(version: "0.1.0"))
        #expect(C.state(.versionMismatch(seen: 2)) == .versionMismatch(seen: 2, expected: 1))
        #expect(C.state(.stopped) == .stopped)
    }

    @Test("Nothing starts until start() or Retry; an empty logbook setting shows 'set a test logbook'")
    func notSet() async {
        let controls = EngineHelperDeskControls(connection: connection(node: "/bin/sh", helper: "/invented/helper.js", logbook: ""))
        var changes = 0
        controls.onChange = { changes += 1 }
        #expect(controls.state == .notStarted)
        await controls.start()
        #expect(controls.state == .notSet)
        #expect(DeskEngineStatusWording.line(controls.state) == "Engine: not started, set a test logbook")
        #expect(changes >= 1)
    }

    @Test("A missing Node shows 'not found' with the path tried; Retry tries once more and says the same")
    func notFoundThenRetry() async {
        let controls = EngineHelperDeskControls(connection: connection(node: "/invented/no/node", helper: "/invented/helper.js",
                                                                       logbook: "/invented/test/trace.db"))
        await controls.start()
        #expect(controls.state == .notFound(path: "/invented/no/node"))
        var sawRetrying = false
        controls.onChange = { if controls.isRetrying { sawRetrying = true } }
        await controls.retry()
        #expect(sawRetrying, "the line can disable Retry while one is under way")
        #expect(!controls.isRetrying)
        #expect(controls.state == .notFound(path: "/invented/no/node"))
    }

    @Test("Retry reads the settings again: a corrected setting is used without rebuilding anything")
    func retryReadsCorrectedSettings() async {
        let box = SettingsBox(EngineHelperSettings(nodePath: "/bin/sh", helperPath: "/invented/helper.js", logbookPath: ""))
        let live = EngineHelperConnection(currentSettings: { box.value }, supervisorPath: "/invented/supervisor",
                                          workParent: FileManager.default.temporaryDirectory, timeout: .seconds(1),
                                          realLogbook: "/invented/not-the-real/trace.db")
        let controls = EngineHelperDeskControls(connection: live)
        await controls.start()
        #expect(controls.state == .notSet)
        // The owner sets a test logbook; the helper path is still wrong.
        box.value = EngineHelperSettings(nodePath: "/bin/sh", helperPath: "/invented/no/helper.js", logbookPath: "/invented/test/trace.db")
        await controls.retry()
        #expect(controls.state == .notFound(path: "/invented/no/helper.js"), "the corrected logbook was read; the next problem shows")
        box.value = EngineHelperSettings(nodePath: "/invented/no/node", helperPath: "/invented/no/helper.js", logbookPath: "/invented/test/trace.db")
        await controls.retry()
        #expect(controls.state == .notFound(path: "/invented/no/node"))
    }

    @Test("The shared cases map onto the Runs screen's plain values: titles, counts, steps and checks, never a payload")
    func sharedCasesMap() throws {
        typealias C = EngineHelperDeskControls
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../docs/engine-helper-v1.json").standardizedFileURL
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try #require(root["cases"] as? [[String: Any]])
        func reply(_ name: String) throws -> Data {
            let found = try #require(cases.first { $0["name"] as? String == name })
            return try JSONSerialization.data(withJSONObject: try #require(found["reply"]))
        }
        let list = try JSONDecoder().decode(EngineHelperRunList.self, from: reply("runs.list, sample logbook"))
        let runs = list.runs.map(C.run)
        #expect(runs.map(\.id) == ["invented-run-2", "invented-run-1", "invented-run-big"])
        #expect(runs[1].title == "Write an invented greeting file")
        #expect(runs[1].stepsTotal == 2 && runs[1].stepsPassed == 1 && runs[1].stepsFailed == 1)
        #expect(runs[1].startedAt == Date(timeIntervalSince1970: 1_767_261_600), "2026-01-01T10:00:00.000Z")

        let detail = try JSONDecoder().decode(EngineHelperRunDetail.self, from: reply("runs.get, a failed run"))
        let steps = detail.steps.map(C.step)
        #expect(steps.map(\.name) == ["plan", "build"])
        #expect(steps[1].error == "corrections exhausted")
        #expect(steps[1].checks == [DeskEngineCheckItem(item: "greeting.txt", ok: false, note: "missing on disk")])
        let shown = DeskEngineRunsWording.detail(DeskEngineRunDetail(run: C.run(detail.run), steps: steps, truncated: detail.truncated),
                                                 time: { _ in "" })
        #expect(!shown.contains("MUST-NOT-APPEAR"))
        #expect(shown.contains("2. build: failed"))
        #expect(!shown.contains("corrections exhausted") && !shown.contains("missing on disk"), "the engine's free text isn't shown")
    }

    @Test("Each way the engine gives no answer maps to what the screen says")
    func runsErrors() {
        typealias C = EngineHelperDeskControls
        #expect(C.runsError(EngineHelperError.refused("run-not-found")) == .runGone)
        #expect(C.runsError(EngineHelperError.refused("logbook-unreadable")) == .couldNotAnswer)
        for error in [EngineHelperError.notRunning, .stuck, .stopped, .badReply] {
            #expect(C.runsError(error) == .engineNotRunning)
        }
    }

    @Test("The Runs screen's requests wait their turn: a list and a job asked together both get an answer")
    func requestsInTurn() async {
        let controls = EngineHelperDeskControls(connection: connection(node: "/invented/no/node", helper: "/invented/helper.js",
                                                                       logbook: "/invented/test/trace.db"))
        async let list = controls.listRuns()
        async let one = controls.run(id: "invented-run-1")
        let (a, b) = await (list, one)
        #expect(a == .failure(.engineNotRunning))
        #expect(b == .failure(.engineNotRunning))
    }

    @Test("Shut down leaves the line at a settled state and starts nothing")
    func shutDown() async {
        let controls = EngineHelperDeskControls(connection: connection(node: "/invented/no/node", helper: "/invented/helper.js",
                                                                       logbook: "/invented/test/trace.db"))
        await controls.start()
        await controls.shutDown()
        #expect(controls.state == .notFound(path: "/invented/no/node"))
    }

    @Test("Memory error mapping translates vault-busy, refusal reasons, notSet, and v2 version mismatch")
    func memoryErrorMappingAndExpectedVersion() {
        typealias C = EngineHelperDeskControls
        #expect(C.memoryError(EngineHelperError.refused("memory-not-set"), status: .running(version: "1.0.0"), expectedVersion: 1) == .notSet)
        #expect(C.memoryError(EngineHelperError.refused("vault-missing"), status: .running(version: "2.0.0"), expectedVersion: 2) == .vaultMissing)
        #expect(C.memoryError(EngineHelperError.refused("vault-locked"), status: .running(version: "2.0.0"), expectedVersion: 2) == .vaultLocked)
        #expect(C.memoryError(EngineHelperError.refused("vault-unreadable"), status: .running(version: "2.0.0"), expectedVersion: 2) == .vaultUnreadable)
        #expect(C.memoryError(EngineHelperError.refused("revision-conflict"), status: .running(version: "2.0.0"), expectedVersion: 2) == .revisionConflict)
        #expect(C.memoryError(EngineHelperError.refused("vault-busy"), status: .running(version: "2.0.0"), expectedVersion: 2) == .revisionConflict)
        #expect(C.memoryError(EngineHelperError.refused("proposal-not-found"), status: .running(version: "2.0.0"), expectedVersion: 2) == .proposalNotFound)
        #expect(C.memoryError(EngineHelperError.refused("memory-not-found"), status: .running(version: "2.0.0"), expectedVersion: 2) == .memoryNotFound)
        #expect(C.memoryError(EngineHelperError.refused("sensitive-requires-save"), status: .running(version: "2.0.0"), expectedVersion: 2) == .sensitiveRequiresSave)
        #expect(C.memoryError(EngineHelperError.refused("rule-refused"), status: .running(version: "2.0.0"), expectedVersion: 2) == .ruleRefused)
        #expect(C.memoryError(EngineHelperError.refused("invalid-payload"), status: .running(version: "2.0.0"), expectedVersion: 2) == .couldNotAnswer)
        #expect(C.memoryError(EngineHelperError.notRunning, status: .notSet, expectedVersion: 1) == .notSet)
        #expect(C.memoryError(EngineHelperError.notRunning, status: .memoryRefused(.refusedRealVault), expectedVersion: 1) == .settingsRefused(.realVault))
        #expect(C.memoryError(EngineHelperError.notRunning, status: .memoryRefused(.refusedRealMemoryDb), expectedVersion: 1) == .settingsRefused(.realMemoryDb))
        #expect(C.memoryError(EngineHelperError.notRunning, status: .memoryRefused(.refusedRealKeychain), expectedVersion: 1) == .settingsRefused(.realKeychain))
        #expect(C.memoryError(EngineHelperError.notRunning, status: .memoryRefused(.invalidPath), expectedVersion: 1) == .settingsRefused(.invalidPath))
        #expect(C.memoryError(EngineHelperError.notRunning, status: .versionMismatch(seen: 1), expectedVersion: 2) == .versionMismatch(seen: 1, expected: 2))
        #expect(C.memoryError(EngineHelperError.stopped, status: .stopped, expectedVersion: 2) == .engineNotRunning)
        #expect(C.state(.versionMismatch(seen: 1), expectedVersion: 2) == .versionMismatch(seen: 1, expected: 2))
        #expect(C.state(.memoryRefused(.refusedRealVault)) == .memorySettingsRefused(.realVault))
        #expect(C.state(.memoryRefused(.refusedRealMemoryDb)) == .memorySettingsRefused(.realMemoryDb))
        #expect(C.state(.memoryRefused(.refusedRealKeychain)) == .memorySettingsRefused(.realKeychain))
        #expect(C.state(.memoryRefused(.invalidPath)) == .memorySettingsRefused(.invalidPath))
    }

    @Test("Memory settings refusal propagates from EngineHelperConnection through DeskControls to Memory overview")
    func memorySettingsRefusalEndToEnd() async {
        let settings = EngineHelperSettings(
            nodePath: "/bin/sh",
            helperPath: "/invented/helper.js",
            logbookPath: "/invented/test/trace.db",
            memory: EngineHelperMemorySettings(
                vaultDir: "/invented/real/memory-vault",
                memoryDbPath: "/invented/test/memory.db",
                keysMode: .testKeychain
            )
        )
        let conn = EngineHelperConnection(
            settings: settings,
            supervisorPath: "/invented/supervisor",
            workParent: FileManager.default.temporaryDirectory,
            timeout: .seconds(1),
            realLogbook: "/invented/real/trace.db",
            realVaultDir: "/invented/real/memory-vault",
            realMemoryDbPath: "/invented/real/memory.db"
        )
        let controls = EngineHelperDeskControls(connection: conn)
        await controls.start()
        #expect(controls.state == .memorySettingsRefused(.realVault))
        #expect(await controls.overview() == .failure(.settingsRefused(.realVault)))
        await controls.shutDown()
        #expect(controls.state == .memorySettingsRefused(.realVault))
    }

    @Test("Decision Inbox error mapping preserves undoConflict details, refusal reasons, and connection states")
    func decisionErrorMappingAndCardConversion() throws {
        typealias C = EngineHelperDeskControls
        let hash = String(repeating: "a", count: 64)
        let conflictJSON = Data("""
        {
          "jobId": "job-42",
          "conflictStateHash": "\(hash)",
          "conflictStateChanged": true,
          "jobInterrupted": true,
          "undoInterrupted": false,
          "conflicts": [{"path": "notes.md", "change": "modified"}],
          "warning": "Files changed while reviewing.",
          "truncated": false
        }
        """.utf8)
        let conflict = try JSONDecoder().decode(EngineHelperUndoConflictDetails.self, from: conflictJSON)
        #expect(
            C.decisionError(EngineHelperV3Error.undoConflict(conflict), status: .running(version: "0.3.0"), expectedVersion: 3)
            == .undoConflict(DeskFenceUndoConflict(
                jobId: "job-42",
                conflictStateHash: hash,
                conflictStateChanged: true,
                jobInterrupted: true,
                undoInterrupted: false,
                conflicts: [DeskFenceFileChange(path: "notes.md", change: "modified")],
                warning: "Files changed while reviewing.",
                truncated: false
            ))
        )
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("fence-not-set")), status: .running(version: "0.2.0"), expectedVersion: 2) == .notSetUp)
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("decisions-busy")), status: .running(version: "0.3.0"), expectedVersion: 3) == .decisionsBusy)
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("decisions-unreadable")), status: .running(version: "0.3.0"), expectedVersion: 3) == .decisionsUnreadable)
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("decision-not-found")), status: .running(version: "0.3.0"), expectedVersion: 3) == .decisionNotFound)
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("decision-conflict")), status: .running(version: "0.3.0"), expectedVersion: 3) == .decisionConflict)
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("snapshots-unreadable")), status: .running(version: "0.3.0"), expectedVersion: 3) == .snapshotsUnreadable)
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("snapshot-not-found")), status: .running(version: "0.3.0"), expectedVersion: 3) == .snapshotNotFound)
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("workspace-busy")), status: .running(version: "0.3.0"), expectedVersion: 3) == .workspaceBusy)
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("rule-refused")), status: .running(version: "0.3.0"), expectedVersion: 3) == .ruleRefused)
        #expect(C.decisionError(EngineHelperV3Error.helper(.refused("unknown-field")), status: .running(version: "0.3.0"), expectedVersion: 3) == .couldNotAnswer)
        #expect(C.decisionError(EngineHelperV3Error.helper(.notRunning), status: .notSet, expectedVersion: 1) == .notSetUp)
        #expect(C.decisionError(EngineHelperV3Error.helper(.notRunning), status: .fenceRefused(.refusedRealTcaPath), expectedVersion: 3) == .notSetUp)
        #expect(C.decisionError(EngineHelperV3Error.helper(.notRunning), status: .versionMismatch(seen: 2), expectedVersion: 3) == .versionMismatch(expected: 3, seen: 2))
        #expect(C.decisionError(EngineHelperV3Error.helper(.notRunning), status: .stopped, expectedVersion: 3) == .engineStopped)
        #expect(C.decisionError(EngineHelperV3Error.helper(.stopped), status: .running(version: "0.3.0"), expectedVersion: 3) == .engineStopped)
        #expect(C.decisionError(EngineHelperV3Error.helper(.notRunning), status: .notFound(path: "/invented/node"), expectedVersion: 3) == .engineNotConnected)

        let cardJSON = Data("""
        {
          "decisionId": "dec-1",
          "actionId": "fence.upload:job-1",
          "kind": "upload",
          "fenceKind": "upload",
          "actionTarget": "POST mock-vendor.example.invalid:8443/upload",
          "digest": "\(hash)",
          "description": "Upload summary to mock vendor",
          "askedAt": "2026-12-09T00:00:00Z",
          "state": "pending"
        }
        """.utf8)
        let wireCard = try JSONDecoder().decode(EngineHelperDecisionCard.self, from: cardJSON)
        let deskCard = C.decisionCard(wireCard)
        #expect(deskCard.decisionId == "dec-1")
        #expect(deskCard.fenceKind == .upload)
        #expect(deskCard.actionTarget == "POST mock-vendor.example.invalid:8443/upload")
        #expect(C.storeStatus(.ready) == .ready)
        #expect(C.storeStatus(.missing) == .missing)
        #expect(C.storeStatus(.unreadable) == .unreadable)
    }

    @Test("Fence settings refusal propagates from EngineHelperConnection through DeskControls to Decision Inbox")
    func fenceSettingsRefusalEndToEnd() async {
        let fakeHome = "/invented/home"
        let settings = EngineHelperSettings(
            nodePath: "/bin/sh",
            helperPath: "/invented/helper.js",
            logbookPath: "/invented/test/trace.db",
            memory: EngineHelperMemorySettings(
                vaultDir: "/invented/test/vault",
                memoryDbPath: "/invented/test/memory.db",
                keysMode: .testKeychain
            ),
            fence: EngineHelperFenceSettings(
                decisionsDir: "\(fakeHome)/.tca/decisions",
                decisionsStorePath: "/invented/test/store/ledger.json",
                snapshotsDir: "/invented/test/snapshots",
                keysMode: .testKeychain
            )
        )
        let conn = EngineHelperConnection(
            settings: settings,
            supervisorPath: "/invented/supervisor",
            workParent: FileManager.default.temporaryDirectory,
            timeout: .seconds(1),
            realLogbook: "/invented/real/trace.db",
            realVaultDir: "/invented/real/memory-vault",
            realMemoryDbPath: "/invented/real/memory.db",
            home: fakeHome
        )
        let controls = EngineHelperDeskControls(connection: conn)
        await controls.start()
        if case .fenceSettingsRefused = controls.state {
            // expected
        } else {
            Issue.record("expected fenceSettingsRefused state, got \(controls.state)")
        }
        #expect(await controls.decisionsInbox(afterCursor: nil) == .failure(.notSetUp))
        await controls.shutDown()
    }
}

final class SettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: EngineHelperSettings
    init(_ value: EngineHelperSettings) { stored = value }
    var value: EngineHelperSettings {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
