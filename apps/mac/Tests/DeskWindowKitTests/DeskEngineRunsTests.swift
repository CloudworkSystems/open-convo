import AppKit
@testable import DeskWindowKit
import Foundation
import XCTest

/// The engine's jobs as a plain fake: scripted answers, and a record of asks.
@MainActor
final class FakeEngineRuns: DeskEngineRunsProviding {
    var list: Result<DeskEngineRunList, DeskEngineRunsError> = .success(DeskEngineRunList(runs: []))
    var details: [String: Result<DeskEngineRunDetail, DeskEngineRunsError>] = [:]
    private(set) var listAsks = 0
    private(set) var detailAsks: [String] = []

    func listRuns() async -> Result<DeskEngineRunList, DeskEngineRunsError> {
        listAsks += 1
        return list
    }

    func run(id: String) async -> Result<DeskEngineRunDetail, DeskEngineRunsError> {
        detailAsks.append(id)
        return details[id] ?? .failure(.runGone)
    }
}

enum InventedRuns {
    static let failed = DeskEngineRun(id: "invented-run-1", title: "Write an invented greeting file", kind: "plan-build",
                                      status: "failed", failure: "build gate failed",
                                      startedAt: Date(timeIntervalSince1970: 1_767_261_600), stepsTotal: 2, stepsPassed: 1, stepsFailed: 1)
    static let finished = DeskEngineRun(id: "invented-run-2", title: "Make the invented test pass", kind: "fix-test",
                                        status: "shipped", stepsTotal: 1, stepsPassed: 1)
    static let failedDetail = DeskEngineRunDetail(run: failed, steps: [
        DeskEngineStep(name: "plan", status: "pass", checks: [DeskEngineCheckItem(item: "steps", ok: true, note: "1 step")]),
        DeskEngineStep(name: "build", status: "fail", error: "corrections exhausted",
                       checks: [DeskEngineCheckItem(item: "greeting.txt", ok: false, note: "missing on disk")])
    ])
}

/// The Runs screen (docs/plans/engine-join-runs.md, pull request 5): its
/// rules without a window, then its window offscreen. Invented data only.
@MainActor
final class DeskEngineRunsTests: XCTestCase {
    func testEmptyOrFirstRunSaysSoWithOneSentenceOnWhatAJobIs() async {
        let runs = FakeEngineRuns()
        let model = DeskEngineRunsModel(provider: runs)
        XCTAssertFalse(model.showsEmpty, "nothing is claimed before the engine has answered")
        await model.refresh()
        XCTAssertTrue(model.showsEmpty)
        XCTAssertNil(model.listNotice)
        XCTAssertEqual(DeskEngineRunsWording.emptyTitle, "No jobs have run yet")
        XCTAssertTrue(DeskEngineRunsWording.emptyDetail.contains("A job is"))
    }

    func testAListThenOneJobsStepsAndTheirPassOrFail() async {
        let runs = FakeEngineRuns()
        runs.list = .success(DeskEngineRunList(runs: [InventedRuns.finished, InventedRuns.failed]))
        runs.details["invented-run-1"] = .success(InventedRuns.failedDetail)
        let model = DeskEngineRunsModel(provider: runs)
        await model.refresh()
        XCTAssertEqual(model.runs.map(\.id), ["invented-run-2", "invented-run-1"])
        XCTAssertFalse(model.showsEmpty)
        await model.select("invented-run-1")
        let text = DeskEngineRunsWording.detail(try! XCTUnwrap(model.detail), time: { _ in "3:42 PM" })
        XCTAssertEqual(text, """
            Write an invented greeting file
            failed · started 3:42 PM

            1. plan: passed
                ok: steps
            2. build: failed
                not ok: greeting.txt

            This screen shows which steps passed, not why one failed. For the reason, read the job with the engine's own trace command.
            """)
        XCTAssertEqual(DeskEngineRunsWording.row(InventedRuns.failed, time: { _ in "3:42 PM" }),
                       "Write an invented greeting file\nfailed · 1 of 2 steps passed, 1 failed · 3:42 PM")
        XCTAssertEqual(DeskEngineRunsWording.row(InventedRuns.finished, time: { _ in "" }),
                       "Make the invented test pass\nfinished · 1 of 1 steps passed")
    }

    func testWhenTheEngineStopsTheListStaysAndIsMarkedOld() async {
        let runs = FakeEngineRuns()
        runs.list = .success(DeskEngineRunList(runs: [InventedRuns.failed]))
        runs.details["invented-run-1"] = .success(InventedRuns.failedDetail)
        let model = DeskEngineRunsModel(provider: runs)
        await model.refresh()
        await model.select("invented-run-1")

        runs.list = .failure(.engineNotRunning)
        runs.details["invented-run-1"] = .failure(.engineNotRunning)
        await model.refresh()
        XCTAssertEqual(model.runs.map(\.id), ["invented-run-1"], "the list keeps what it had")
        XCTAssertTrue(model.isStale)
        XCTAssertEqual(model.listNotice, DeskEngineRunsWording.staleLine)
        XCTAssertNotNil(model.detail, "the picked job's steps stay too")
        XCTAssertEqual(model.detailNotice, DeskEngineRunsWording.staleDetailNotRunning, "and are marked as old")
        XCTAssertFalse(model.showsEmpty)

        // After the owner's Retry the engine answers again, and the mark goes.
        runs.list = .success(DeskEngineRunList(runs: [InventedRuns.finished, InventedRuns.failed]))
        runs.details["invented-run-1"] = .success(InventedRuns.failedDetail)
        await model.refresh()
        XCTAssertFalse(model.isStale)
        XCTAssertNil(model.listNotice)
        XCTAssertEqual(model.runs.count, 2)
        XCTAssertNil(model.detailNotice, "fresh steps lose the old mark")
    }

    func testStepsKeptWhenOneJobsRequestIsRefusedAreMarkedOldToo() async throws {
        _ = NSApplication.shared
        let runs = FakeEngineRuns()
        runs.list = .success(DeskEngineRunList(runs: [InventedRuns.failed]))
        runs.details["invented-run-1"] = .success(InventedRuns.failedDetail)
        let window = DeskEngineRunsWindowController(provider: runs)
        defer { window.shutDown() }
        await window.model.refresh()
        await window.model.select("invented-run-1")
        XCTAssertTrue(window.detailText.string.hasPrefix("Write an invented greeting file"))

        // The list still answers, but this job's steps can't be read just now.
        runs.details["invented-run-1"] = .failure(.couldNotAnswer)
        await window.model.refresh()
        XCTAssertNotNil(window.model.detail)
        XCTAssertEqual(window.model.detailNotice, DeskEngineRunsWording.staleDetailNoAnswer)
        XCTAssertTrue(window.detailText.string.hasPrefix("These steps are from earlier: the engine couldn't answer just now. Press Refresh to ask again."),
                      "the window says so above the kept steps")
        XCTAssertTrue(window.detailText.string.contains("2. build: failed"))

        runs.details["invented-run-1"] = .success(InventedRuns.failedDetail)
        await window.model.refresh()
        XCTAssertTrue(window.detailText.string.hasPrefix("Write an invented greeting file"))
    }

    func testAnEngineThatNeverAnsweredShowsNoEmptyClaim() async {
        let runs = FakeEngineRuns()
        runs.list = .failure(.engineNotRunning)
        let model = DeskEngineRunsModel(provider: runs)
        await model.refresh()
        XCTAssertFalse(model.showsEmpty, "'No jobs have run yet' would be a guess")
        XCTAssertFalse(model.isStale)
        XCTAssertEqual(model.listNotice, DeskEngineRunsWording.notRunningEmpty)
    }

    func testCutShortListsAndJobsSaySo() async {
        let runs = FakeEngineRuns()
        runs.list = .success(DeskEngineRunList(runs: [InventedRuns.failed], truncated: true))
        var cut = InventedRuns.failedDetail
        cut.truncated = true
        runs.details["invented-run-1"] = .success(cut)
        let model = DeskEngineRunsModel(provider: runs)
        await model.refresh()
        XCTAssertEqual(model.listNotice, "Some jobs aren't shown.")
        await model.select("invented-run-1")
        XCTAssertTrue(DeskEngineRunsWording.detail(try! XCTUnwrap(model.detail), time: { _ in "" })
            .hasSuffix("Some steps of this job aren't shown."))
    }

    func testAJobThatIsGoneAndARefusalAreSaidPlainly() async {
        let runs = FakeEngineRuns()
        runs.list = .success(DeskEngineRunList(runs: [InventedRuns.failed, InventedRuns.finished]))
        runs.details["invented-run-2"] = .failure(.couldNotAnswer)
        let model = DeskEngineRunsModel(provider: runs)
        await model.refresh()
        await model.select("invented-run-1")
        XCTAssertNil(model.detail)
        XCTAssertEqual(model.detailNotice, DeskEngineRunsWording.runGone)
        await model.select("invented-run-2")
        XCTAssertEqual(model.detailNotice, DeskEngineRunsWording.couldNotAnswer)

        // A refresh in which the picked job has left the list clears the pick.
        runs.list = .success(DeskEngineRunList(runs: [InventedRuns.failed]))
        await model.refresh()
        XCTAssertNil(model.selectedID)
    }

    func testTheEnginesFreeTextAboutAFailureIsNeverShown() {
        // Raw tool errors and command output, wherever the engine might put them.
        let raw = "SQLITE_CANTOPEN: unable to open database file\n    at node:internal/process:42\nENOENT npm ERR! code 1"
        let run = DeskEngineRun(id: "invented-raw", title: "An invented job\n\(raw)", kind: raw, status: raw, failure: raw,
                                stepsTotal: 1, stepsFailed: 1)
        let detail = DeskEngineRunDetail(run: run, steps: [
            DeskEngineStep(name: "test\n\(raw)", status: "fail", error: raw,
                           checks: [DeskEngineCheckItem(item: "npm test\n\(raw)", ok: false, note: raw)])
        ])
        let shown = DeskEngineRunsWording.detail(detail, time: { _ in "" }) + "\n" + DeskEngineRunsWording.row(run, time: { _ in "" })
        for word in ["SQLITE", "ENOENT", "node:internal", "npm ERR"] {
            XCTAssertFalse(shown.contains(word), "\(word) reached the screen: \(shown)")
        }
        XCTAssertTrue(shown.contains("1. test: failed"))
        XCTAssertTrue(shown.contains("not ok: npm test"))
        XCTAssertTrue(shown.contains("unknown"), "an unknown status word is not passed through")
        XCTAssertTrue(shown.contains(DeskEngineRunsWording.whyNote))
        XCTAssertEqual(DeskEngineRunsWording.name(String(repeating: "n", count: 200), or: "step").count, 80)
    }

    func testTheWordsArePlain() {
        let fixed = [DeskEngineRunsWording.emptyTitle, DeskEngineRunsWording.emptyDetail, DeskEngineRunsWording.inventedCaveat,
                     DeskEngineRunsWording.staleLine, DeskEngineRunsWording.notRunningEmpty, DeskEngineRunsWording.couldNotAnswer,
                     DeskEngineRunsWording.listTruncated, DeskEngineRunsWording.detailTruncated, DeskEngineRunsWording.runGone,
                     DeskEngineRunsWording.pickAJob, DeskEngineRunsWording.staleDetailNotRunning,
                     DeskEngineRunsWording.staleDetailNoAnswer, DeskEngineRunsWording.whyNote]
        for text in fixed {
            for word in ["SQLite", "ENOENT", "errno", "stdout", "JSON", "supervisor", "process", "nil", "helper", "payload"] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\(word) in: \(text)")
            }
        }
        XCTAssertTrue(DeskEngineRunsWording.inventedCaveat.contains("invented"), "the screen says the logbook is for invented data")
    }

    // MARK: The window, offscreen

    func testTheWindowShowsTheListTheStepsAndTheCaveatAndCannotChangeAnything() async throws {
        _ = NSApplication.shared
        let runs = FakeEngineRuns()
        runs.list = .success(DeskEngineRunList(runs: [InventedRuns.finished, InventedRuns.failed]))
        runs.details["invented-run-1"] = .success(InventedRuns.failedDetail)
        let window = DeskEngineRunsWindowController(provider: runs)
        window.formatTime = { _ in "3:42 PM" }
        defer { window.shutDown() }
        await window.model.refresh()
        XCTAssertEqual(window.table.numberOfRows, 2)
        XCTAssertEqual(window.caveatLabel.stringValue, DeskEngineRunsWording.inventedCaveat)
        XCTAssertTrue(window.emptyTitle.isHidden)
        XCTAssertEqual(window.detailText.string, "Pick a job to see its steps.")

        await window.model.select("invented-run-1")
        XCTAssertEqual(window.table.selectedRow, 1)
        XCTAssertTrue(window.detailText.string.contains("2. build: failed"))
        XCTAssertFalse(window.detailText.isEditable)

        // A refresh that changes nothing keeps what the owner highlighted.
        window.detailText.setSelectedRange(NSRange(location: 0, length: 5))
        await window.model.refresh()
        XCTAssertEqual(window.detailText.selectedRange(), NSRange(location: 0, length: 5))
        XCTAssertEqual(window.table.selectedRow, 1)

        // Read-only: the only buttons in the window are Refresh and the title bar's own.
        var buttons: [NSButton] = []
        func walk(_ view: NSView) {
            if let button = view as? NSButton { buttons.append(button) }
            view.subviews.forEach(walk)
        }
        walk(try XCTUnwrap(window.window?.contentView))
        XCTAssertEqual(buttons.map(\.title), ["Refresh"])
    }

    func testTheWindowsEmptyAndOldStates() async throws {
        _ = NSApplication.shared
        let runs = FakeEngineRuns()
        let window = DeskEngineRunsWindowController(provider: runs)
        defer { window.shutDown() }
        XCTAssertTrue(window.emptyTitle.isHidden, "nothing is claimed before the first answer")
        await window.model.refresh()
        XCTAssertFalse(window.emptyTitle.isHidden)
        XCTAssertEqual(window.emptyTitle.stringValue, "No jobs have run yet")
        XCTAssertTrue(window.noticeLabel.isHidden)

        runs.list = .success(DeskEngineRunList(runs: [InventedRuns.failed]))
        await window.model.refresh()
        runs.list = .failure(.engineNotRunning)
        await window.model.refresh()
        XCTAssertEqual(window.table.numberOfRows, 1)
        XCTAssertFalse(window.noticeLabel.isHidden)
        XCTAssertEqual(window.noticeLabel.stringValue, DeskEngineRunsWording.staleLine)
    }
}
