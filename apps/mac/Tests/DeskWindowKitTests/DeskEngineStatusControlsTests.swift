import AppKit
@testable import DeskWindowKit
import Foundation
import XCTest

/// The engine helper as a plain fake: a state, and a count of retries.
@MainActor
final class FakeEngineStatusControls: DeskEngineStatusControlling {
    var state: DeskEngineState = .notStarted
    var isRetrying = false
    var onChange: (@MainActor () -> Void)?
    var afterRetry: DeskEngineState = .running(version: "0.1.0")
    private(set) var retries = 0

    func retry() async {
        retries += 1
        isRetrying = true
        onChange?()
        await Task.yield()
        isRetrying = false
        state = afterRetry
        onChange?()
    }
}

@MainActor
private class FakeDeskDecisionsProvider: DeskDecisionInboxProviding {
    func decisionsInbox(afterCursor: String?) async -> Result<DeskDecisionInboxPage, DeskDecisionInboxError> {
        .success(DeskDecisionInboxPage(status: .ready))
    }
    func decisionsHistory() async -> Result<DeskDecisionHistoryPage, DeskDecisionInboxError> {
        .success(DeskDecisionHistoryPage(status: .ready))
    }
    func decide(decisionId: String, action: DeskDecisionAction) async -> Result<DeskDecisionActionOutcome, DeskDecisionInboxError> {
        .success(DeskDecisionActionOutcome(decisionId: decisionId, decision: "approve", state: "decided"))
    }
    func listSnapshots(afterCursor: String?) async -> Result<DeskFenceSnapshotListPage, DeskDecisionInboxError> {
        .success(DeskFenceSnapshotListPage(status: .ready))
    }
    func inspectSnapshot(jobId: String, afterPath: String?, expectedConflictStateHash: String?) async -> Result<DeskFenceSnapshotInspection, DeskDecisionInboxError> {
        .success(DeskFenceSnapshotInspection(jobId: jobId, status: "completed", conflictStateHash: String(repeating: "a", count: 64)))
    }
    func undoSnapshot(jobId: String, confirmConflictOverwrite: Bool, expectedConflictStateHash: String?) async -> Result<DeskFenceUndoOutcome, DeskDecisionInboxError> {
        .success(DeskFenceUndoOutcome(jobId: jobId, restoredCount: 0, removedCount: 0, verifiedByteForByte: true))
    }
    func listJobKeys(jobId: String) async -> Result<DeskFenceJobKeysList, DeskDecisionInboxError> {
        .success(DeskFenceJobKeysList(jobId: jobId))
    }
    func toggleJobKey(jobId: String, keyName: String, enabled: Bool) async -> Result<DeskFenceJobKeySwitch, DeskDecisionInboxError> {
        .success(DeskFenceJobKeySwitch(keyName: keyName, enabled: enabled))
    }
    func retryConnection() async {}
}

@MainActor
private final class FakeCombinedEngineStatusAndDecisions: FakeDeskDecisionsProvider, DeskEngineStatusControlling {
    var state: DeskEngineState = .running(version: "0.3.0")
    var isRetrying = false
    var onChange: (@MainActor () -> Void)?
    func retry() async {}
}

/// The Desk window's engine status line (docs/plans/engine-join-runs.md, pull
/// request 4), offscreen and never shown: nothing new without it; with it,
/// its own row, one line per state in plain words, and Retry only where a
/// new start could help and only when pressed. Invented data only.
@MainActor
final class DeskEngineStatusControlsTests: XCTestCase {
    private var folder: DeskTestFolder!
    private var controller: DeskWindowController?

    override func setUp() async throws {
        _ = NSApplication.shared
        folder = try DeskTestFolder()
    }

    override func tearDown() async throws {
        if let controller {
            await controller.session.close()
            controller.window?.delegate = nil
        }
        controller = nil
        folder.clean()
    }

    private func make(_ engine: FakeEngineStatusControls?) throws -> DeskWindowController {
        let session = makeSession(folder, bundle: try anyDeskBundle(folder))
        session.unsavedWorkCheck = { nil }
        let made = DeskWindowController(session: session, verifier: StubUnlockVerifier(.verified), prompt: FakePrompt(),
                                        engineStatus: engine)
        made.renderEngineStatus()
        controller = made
        return made
    }

    func testWithoutItTheWindowShowsNothingNew() throws {
        let made = try make(nil)
        XCTAssertNil(made.engineStatus)
        XCTAssertNil(made.engineStatusRow)
        XCTAssertNil(made.engineStatusLine.superview)
        XCTAssertNil(made.engineRetryButton.superview)
        let column = try XCTUnwrap(made.window?.contentView?.subviews.first as? NSStackView)
        XCTAssertEqual(column.arrangedSubviews.count, 5)
    }

    func testItsOwnRowWithOneLinePerState() throws {
        let engine = FakeEngineStatusControls()
        let made = try make(engine)
        let column = try XCTUnwrap(made.window?.contentView?.subviews.first as? NSStackView)
        XCTAssertEqual(column.arrangedSubviews.count, 6)
        XCTAssertTrue(try XCTUnwrap(made.engineStatusRow).superview === column)

        let cases: [(DeskEngineState, String, retry: Bool, detail: Bool)] = [
            (.notStarted, "Engine: not started", true, false),
            (.notSet, "Engine: not started, set a test logbook", true, true),
            (.memorySettingsRefused(.realVault), "Engine: not started, check test memory settings", true, true),
            (.notFound(path: "/invented/node"), "Engine: not found (tried /invented/node)", true, true),
            (.starting, "Engine: starting", false, false),
            (.running(version: "0.1.0"), "Engine: running (0.1.0)", false, false),
            (.versionMismatch(seen: 2, expected: 1), "Engine: its version 2 doesn't match this app's version 1", true, true),
            (.stopped, "Engine: stopped", true, true),
        ]
        for (state, line, retry, detail) in cases {
            engine.state = state
            engine.onChange?()
            XCTAssertEqual(made.engineStatusLine.stringValue, line)
            XCTAssertEqual(made.engineRetryButton.isHidden, !retry, line)
            XCTAssertEqual(made.engineStatusDetail.isHidden, !detail, line)
        }
    }

    func testTheLineShowsWhateverTheLockState() async throws {
        let engine = FakeEngineStatusControls()
        engine.state = .running(version: "0.1.0")
        let made = try make(engine)
        XCTAssertNotEqual(made.session.state, .open)
        XCTAssertEqual(made.engineStatusLine.stringValue, "Engine: running (0.1.0)")
        await made.session.unlock(verifier: StubUnlockVerifier(.verified))
        XCTAssertEqual(made.engineStatusLine.stringValue, "Engine: running (0.1.0)")
    }

    func testRetryOnlyWhenPressedAndOnlyWhereItCanHelp() async throws {
        let engine = FakeEngineStatusControls()
        engine.state = .stopped
        let made = try make(engine)
        XCTAssertEqual(engine.retries, 0, "nothing restarts by itself")
        XCTAssertFalse(made.engineRetryButton.isHidden)

        let asked = await made.retryEngine()
        XCTAssertTrue(asked)
        XCTAssertEqual(engine.retries, 1)
        XCTAssertEqual(made.engineStatusLine.stringValue, "Engine: running (0.1.0)")
        XCTAssertTrue(made.engineRetryButton.isHidden)

        let again = await made.retryEngine()
        XCTAssertFalse(again, "a running engine isn't started again")
        XCTAssertEqual(engine.retries, 1)

        engine.state = .stopped
        engine.isRetrying = true
        engine.onChange?()
        XCTAssertFalse(made.engineRetryButton.isEnabled, "one retry at a time")
        let during = await made.retryEngine()
        XCTAssertFalse(during)
        XCTAssertEqual(engine.retries, 1)
    }

    func testRunsOpensFromTheStatusLineOnlyWhenGivenAndClosesWithTheDesk() async throws {
        let engine = FakeEngineStatusControls()
        let plain = try make(engine)
        XCTAssertNil(plain.engineRuns)
        XCTAssertNil(plain.engineRunsButton.superview, "no Runs button without the jobs' provider")
        XCTAssertNil(plain.openEngineRuns())
        await plain.session.close()
        plain.window?.delegate = nil

        let session = makeSession(folder, bundle: try anyDeskBundle(folder))
        session.unsavedWorkCheck = { nil }
        let runs = FakeEngineRuns()
        let made = DeskWindowController(session: session, verifier: StubUnlockVerifier(.verified), prompt: FakePrompt(),
                                        engineStatus: engine, engineRuns: runs)
        controller = made
        XCTAssertTrue(made.engineRunsButton.superview === made.engineStatusRow)
        XCTAssertEqual(made.engineRunsButton.title, "Runs…")
        let window = try XCTUnwrap(made.openEngineRuns())
        XCTAssertTrue(made.openEngineRuns() === window, "one Runs window per Desk window")
        await made.closeAfterAsking()
        XCTAssertNil(made.engineRunsWindow, "the Runs window goes with the Desk window")

        // Without a status line there is nothing to open it from.
        let bare = DeskWindowController(session: makeSession(folder, bundle: try anyDeskBundle(folder)),
                                        verifier: StubUnlockVerifier(.verified), prompt: FakePrompt(), engineRuns: runs)
        XCTAssertNil(bare.engineRuns)
        await bare.session.close()
        bare.window?.delegate = nil
    }

    func testDecisionsOpensOnlyWhenUnlockedClosesOnLockAndStaysOffWithoutEngineStatus() async throws {
        // Real app path: no engineStatus means no Decisions button and no provider.
        let fakeDecisions = FakeDeskDecisionsProvider()
        let bare = DeskWindowController(session: makeSession(folder, bundle: try anyDeskBundle(folder)),
                                        verifier: StubUnlockVerifier(.verified), prompt: FakePrompt(),
                                        engineDecisions: fakeDecisions)
        XCTAssertNil(bare.engineDecisions)
        XCTAssertNil(bare.engineDecisionsButton.superview, "no Decisions button in the real app (engineStatus == nil)")
        XCTAssertNil(bare.openEngineDecisions())
        await bare.session.close()
        bare.window?.delegate = nil

        // True Convo Test path: auto-discovers DeskDecisionInboxProviding from engineStatus (just like EngineHelperDeskControls).
        let combined = FakeCombinedEngineStatusAndDecisions()
        let session = makeSession(folder, bundle: try anyDeskBundle(folder))
        session.unsavedWorkCheck = { nil }
        let made = DeskWindowController(session: session, verifier: StubUnlockVerifier(.verified), prompt: FakePrompt(),
                                        engineStatus: combined)
        controller = made
        XCTAssertTrue(made.engineDecisions === combined)
        XCTAssertTrue(made.engineDecisionsButton.superview === made.engineStatusRow)
        XCTAssertEqual(made.engineDecisionsButton.title, "Decisions…")

        // Locked/closed Desk MUST disable the button and refuse opening Decision Inbox.
        XCTAssertFalse(made.engineDecisionsButton.isEnabled, "Decisions button stays disabled until Desk is unlocked")
        XCTAssertNil(made.openEngineDecisions(), "cannot open Decision Inbox over a locked/closed Desk")

        // Unlocking enables the button and opens one singleton Decision Inbox window.
        await session.unlock(verifier: StubUnlockVerifier(.verified))
        XCTAssertEqual(session.state, .open)
        XCTAssertTrue(made.engineDecisionsButton.isEnabled)
        let inboxWindow = try XCTUnwrap(made.openEngineDecisions())
        XCTAssertTrue(made.openEngineDecisions() === inboxWindow, "one Decision Inbox window per Desk window")

        // Locking the Desk closes any open Decision Inbox immediately and disables the button.
        await session.lock(reason: .lockButton)
        XCTAssertNil(made.engineDecisionsWindow, "locking the Desk closes Decision Inbox")
        XCTAssertFalse(made.engineDecisionsButton.isEnabled)

        // Unlock, reopen, then close the Desk window -> Decision Inbox closes with it.
        await session.unlock(verifier: StubUnlockVerifier(.verified))
        _ = try XCTUnwrap(made.openEngineDecisions())
        await made.closeAfterAsking()
        XCTAssertNil(made.engineDecisionsWindow, "closing the Desk closes Decision Inbox")
    }

    func testTheWordsArePlain() {
        let states: [DeskEngineState] = [.notStarted, .notSet,
                                         .memorySettingsRefused(.realVault), .memorySettingsRefused(.realMemoryDb),
                                         .memorySettingsRefused(.realKeychain), .memorySettingsRefused(.invalidPath),
                                         .notFound(path: "/invented/helper.js"), .starting,
                                         .running(version: "0.1.0"), .versionMismatch(seen: 2, expected: 1), .stopped]
        for state in states {
            let text = DeskEngineStatusWording.line(state) + " " + (DeskEngineStatusWording.detail(state) ?? "")
            for word in ["SQLite", "ENOENT", "errno", "stderr", "stdout", "exit code", "JSON", "supervisor", "process group", "nil"] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\(word) in: \(text)")
            }
        }
    }
}
