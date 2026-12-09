import AppKit
@testable import DeskWindowKit
import Foundation
import XCTest

/// Scripted fake provider for testing `DeskEngineMemoryModel` and
/// `DeskEngineMemoryWindowController` across every happy and failure path
/// (docs/plans/engine-join-memory.md, "When It Goes Wrong" & "Owner Trial Outline").
/// Invented data only.
@MainActor
private final class FakeEngineMemory: DeskEngineMemoryProviding {
    var overviewResult: Result<DeskEngineMemoryOverview, DeskEngineMemoryError>
    var listResult: Result<DeskEngineMemoryList, DeskEngineMemoryError>
    var details: [String: Result<DeskEngineMemoryDetail, DeskEngineMemoryError>] = [:]
    var detailAsyncHandler: ((String) async -> Result<DeskEngineMemoryDetail, DeskEngineMemoryError>)?
    var inboxResult: Result<DeskEngineMemoryInbox, DeskEngineMemoryError>
    var trashResult: Result<DeskEngineMemoryTrash, DeskEngineMemoryError>
    var searchResult: Result<DeskEngineMemorySearchResult, DeskEngineMemoryError>

    var decideHandler: ((Int, String, DeskEngineMemoryDecideAction, String?, String?, String?, Bool) -> Result<DeskEngineMemoryDecideOutcome, DeskEngineMemoryError>)?
    var correctHandler: ((Int, String, String) -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>)?
    var forgetHandler: ((Int, String) -> Result<DeskEngineMemoryForgetOutcome, DeskEngineMemoryError>)?
    var restoreHandler: ((Int, String) -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>)?
    var undoHandler: ((Int, String) -> Result<DeskEngineMemoryUndoOutcome, DeskEngineMemoryError>)?
    var allowCloudHandler: ((Int, String) -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>)?
    var shareHandler: ((Int, String, String) -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>)?
    var moveHandler: ((Int, String, String, String?) -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>)?
    var pinHandler: ((Int, String, Bool) -> Result<DeskEngineMemoryPinOutcome, DeskEngineMemoryError>)?
    var onRetry: (() -> Void)?

    private(set) var retryCalls = 0
    private(set) var undoneOps: [String] = []
    private(set) var lastDecideSaveFlag: Bool?

    static let spaces = [
        DeskEngineMemorySpace(id: "personal", name: "Personal", kind: "personal"),
        DeskEngineMemorySpace(id: "studio", name: "Invented Studio", kind: "business"),
        DeskEngineMemorySpace(id: "workshop", name: "Invented Workshop", kind: "business"),
    ]

    static let sampleMemory = DeskEngineMemoryItem(
        id: "m-1",
        text: "Invented Studio ships every Tuesday at 9am.",
        space: "studio",
        subject: "releases",
        cloud: false,
        sensitive: false,
        labelKind: "owner said",
        labelDate: "2026-01-04",
        quote: "Invented Studio ships every Tuesday morning.",
        keptAt: "2026-01-05T10:00:05Z",
        pinned: false,
        historyCount: 1,
        latestUndoableOpId: "op-3"
    )

    static let sampleSensitiveProposal = DeskEngineMemoryProposal(
        id: "p-sens",
        kind: "new",
        text: "Invented medical allergy: peanuts.",
        space: "personal",
        subject: "health",
        sensitive: true,
        proposedBy: "invented-agent",
        quote: "Invented medical allergy: peanuts.",
        source: "room",
        sourceId: "invented-room-1",
        line: 4,
        sourceAt: "2026-01-04T09:15:00Z",
        createdAt: "2026-01-05T10:00:14Z"
    )

    static let sampleRegularProposal = DeskEngineMemoryProposal(
        id: "p-reg",
        kind: "new",
        text: "Invented Studio uses slate headers.",
        space: "studio",
        subject: "design",
        sensitive: false,
        proposedBy: "invented-agent",
        quote: "Invented Studio uses slate headers.",
        source: "room",
        sourceId: "invented-room-1",
        line: 5,
        sourceAt: "2026-01-04T09:20:00Z",
        createdAt: "2026-01-05T10:00:16Z"
    )

    static let sampleTrash = DeskEngineMemoryTrashItem(
        id: "m-trash",
        text: "Old invented fax number 555-0100.",
        forgottenAt: "2026-01-05T10:00:13Z",
        daysRemaining: 25,
        forgetOpId: "op-8"
    )

    init() {
        overviewResult = .success(DeskEngineMemoryOverview(
            vaultState: .ready,
            vaultRevision: 15,
            spaces: Self.spaces,
            counts: DeskEngineMemoryCounts(memories: 1, inbox: 2, trash: 1, records: 7)
        ))
        listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 15, memories: [Self.sampleMemory]))
        details["m-1"] = .success(DeskEngineMemoryDetail(
            vaultRevision: 15,
            item: Self.sampleMemory,
            history: [DeskEngineMemoryHistoryItem(text: "Invented Studio ships every Tuesday morning.", actor: "person", at: "2026-01-05T10:00:06Z")],
            recentUndoableOps: [DeskEngineMemoryUndoOp(opId: "op-3", type: "correct", at: "2026-01-05T10:00:06Z")]
        ))
        inboxResult = .success(DeskEngineMemoryInbox(vaultState: .ready, vaultRevision: 15, proposals: [Self.sampleSensitiveProposal, Self.sampleRegularProposal]))
        trashResult = .success(DeskEngineMemoryTrash(vaultState: .ready, vaultRevision: 15, items: [Self.sampleTrash]))
        searchResult = .success(DeskEngineMemorySearchResult(
            vaultState: .ready,
            vaultRevision: 15,
            abstained: false,
            hits: [
                DeskEngineMemorySearchHit(id: "m-1", text: Self.sampleMemory.text, quote: Self.sampleMemory.quote,
                                          source: "room", sourceId: "invented-room-1", line: 1, at: "2026-01-04T09:00:00Z",
                                          space: "studio", confirmed: true, cloud: false)
            ]
        ))
    }

    func overview() async -> Result<DeskEngineMemoryOverview, DeskEngineMemoryError> { overviewResult }
    func listMemories(space: String?) async -> Result<DeskEngineMemoryList, DeskEngineMemoryError> { listResult }
    func memoryDetail(id: String) async -> Result<DeskEngineMemoryDetail, DeskEngineMemoryError> {
        if let detailAsyncHandler {
            return await detailAsyncHandler(id)
        }
        return details[id] ?? .failure(.memoryNotFound)
    }
    func inbox() async -> Result<DeskEngineMemoryInbox, DeskEngineMemoryError> { inboxResult }
    func trash() async -> Result<DeskEngineMemoryTrash, DeskEngineMemoryError> { trashResult }
    func search(query: String, space: String?) async -> Result<DeskEngineMemorySearchResult, DeskEngineMemoryError> { searchResult }

    func decide(expectedRevision: Int, proposalId: String, action: DeskEngineMemoryDecideAction, text: String?, space: String?, subject: String?, save: Bool) async -> Result<DeskEngineMemoryDecideOutcome, DeskEngineMemoryError> {
        lastDecideSaveFlag = save
        if let decideHandler { return decideHandler(expectedRevision, proposalId, action, text, space, subject, save) }
        return .success(DeskEngineMemoryDecideOutcome(vaultRevision: expectedRevision + 1, undoableOpIds: action == .drop ? [] : ["op-keep"]))
    }

    func correct(expectedRevision: Int, memoryId: String, text: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        if let correctHandler { return correctHandler(expectedRevision, memoryId, text) }
        var updated = Self.sampleMemory
        updated.text = text
        return .success(DeskEngineMemoryWriteOutcome(vaultRevision: expectedRevision + 1, undoableOpIds: ["op-corr"], memory: updated))
    }

    func forget(expectedRevision: Int, memoryId: String) async -> Result<DeskEngineMemoryForgetOutcome, DeskEngineMemoryError> {
        if let forgetHandler { return forgetHandler(expectedRevision, memoryId) }
        return .success(DeskEngineMemoryForgetOutcome(vaultRevision: expectedRevision + 1, undoableOpIds: ["op-forget"]))
    }

    func restore(expectedRevision: Int, memoryId: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        if let restoreHandler { return restoreHandler(expectedRevision, memoryId) }
        return .success(DeskEngineMemoryWriteOutcome(vaultRevision: expectedRevision + 1, undoableOpIds: [], memory: Self.sampleMemory))
    }

    func undo(expectedRevision: Int, opId: String) async -> Result<DeskEngineMemoryUndoOutcome, DeskEngineMemoryError> {
        undoneOps.append(opId)
        if let undoHandler { return undoHandler(expectedRevision, opId) }
        return .success(DeskEngineMemoryUndoOutcome(vaultRevision: expectedRevision + 1, undoneOpId: opId))
    }

    func allowCloud(expectedRevision: Int, memoryId: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        if let allowCloudHandler { return allowCloudHandler(expectedRevision, memoryId) }
        var updated = Self.sampleMemory
        updated.cloud = true
        return .success(DeskEngineMemoryWriteOutcome(vaultRevision: expectedRevision + 1, undoableOpIds: ["op-cloud"], memory: updated))
    }

    func share(expectedRevision: Int, memoryId: String, spaceId: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        if let shareHandler { return shareHandler(expectedRevision, memoryId, spaceId) }
        var updated = Self.sampleMemory
        updated.shares = [spaceId]
        return .success(DeskEngineMemoryWriteOutcome(vaultRevision: expectedRevision + 1, undoableOpIds: ["op-share"], memory: updated))
    }

    func move(expectedRevision: Int, memoryId: String, spaceId: String, subject: String?) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError> {
        if let moveHandler { return moveHandler(expectedRevision, memoryId, spaceId, subject) }
        var updated = Self.sampleMemory
        updated.space = spaceId
        return .success(DeskEngineMemoryWriteOutcome(vaultRevision: expectedRevision + 1, undoableOpIds: ["op-move"], memory: updated))
    }

    func pin(expectedRevision: Int, memoryId: String, pinned: Bool) async -> Result<DeskEngineMemoryPinOutcome, DeskEngineMemoryError> {
        if let pinHandler { return pinHandler(expectedRevision, memoryId, pinned) }
        var updated = Self.sampleMemory
        updated.pinned = pinned
        return .success(DeskEngineMemoryPinOutcome(vaultRevision: expectedRevision + 1, memory: updated))
    }

    func retryEngine() async {
        retryCalls += 1
        onRetry?()
    }
}

@MainActor
final class DeskEngineMemoryTests: XCTestCase {
    func testInboxProvenanceSensitiveSaveEditMultiStepUndoAndDrop() async {
        let fake = FakeEngineMemory()
        fake.decideHandler = { rev, id, action, text, _, _, save in
            if id == "p-sens" && !save { return .failure(.sensitiveRequiresSave) }
            if action == .edit {
                return .success(DeskEngineMemoryDecideOutcome(vaultRevision: rev + 1, undoableOpIds: ["op-edit-correct", "op-edit-keep"]))
            }
            if action == .drop {
                return .success(DeskEngineMemoryDecideOutcome(vaultRevision: rev + 1, undoableOpIds: [], memory: nil))
            }
            return .success(DeskEngineMemoryDecideOutcome(vaultRevision: rev + 1, undoableOpIds: ["op-keep-sens"]))
        }

        let model = DeskEngineMemoryModel(provider: fake)
        await model.refresh()
        XCTAssertEqual(model.proposals.count, 2)
        await model.selectItem("p-sens")

        let detail = DeskEngineMemoryWording.proposalDetail(FakeEngineMemory.sampleSensitiveProposal)
        XCTAssertTrue(detail.contains("Invented medical allergy: peanuts."))
        XCTAssertTrue(detail.contains("room invented-room-1 · line 4 · 2026-01-04"))

        // Sensitive without explicitSave refuses cleanly.
        await model.keepProposal(id: "p-sens", explicitSave: false)
        XCTAssertEqual(model.notice, DeskEngineMemoryWording.sensitiveRequiresSave)
        XCTAssertEqual(fake.lastDecideSaveFlag, false)

        // Sensitive with explicitSave succeeds.
        await model.keepProposal(id: "p-sens", explicitSave: true)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.undoStack, ["op-keep-sens"])

        // Edit returns newest-first [correct, keep]; Undo pops newest first without dependency errors.
        await model.editProposal(id: "p-reg", text: "Invented Studio uses warm slate headers.")
        XCTAssertEqual(model.undoStack, ["op-edit-correct", "op-edit-keep", "op-keep-sens"])
        await model.undoLast()
        await model.undoLast()
        XCTAssertEqual(fake.undoneOps, ["op-edit-correct", "op-edit-keep"])
        XCTAssertEqual(model.undoStack, ["op-keep-sens"])

        // Drop adds no undoable op IDs.
        await model.dropProposal(id: "p-reg")
        XCTAssertEqual(model.undoStack, ["op-keep-sens"])
    }

    func testMemoriesHistoryCloudUndoShareMovePinForgetAndTrash() async {
        let fake = FakeEngineMemory()
        let model = DeskEngineMemoryModel(provider: fake)
        await model.selectTab(.memories)
        await model.selectItem("m-1")
        XCTAssertEqual(model.selectedMemoryDetail?.history.count, 1)

        let detailText = DeskEngineMemoryWording.memoryDetail(FakeEngineMemory.sampleMemory, detail: model.selectedMemoryDetail)
        XCTAssertTrue(detailText.contains("Correction history:"))
        XCTAssertTrue(detailText.contains("Invented Studio ships every Tuesday morning."))

        await model.allowCloudSelectedMemory()
        XCTAssertEqual(model.undoStack.first, "op-cloud")
        await model.undoLast()
        XCTAssertEqual(fake.undoneOps, ["op-cloud"])

        await model.pinSelectedMemory(true)
        await model.shareSelectedMemory(spaceId: "workshop")
        await model.moveSelectedMemory(spaceId: "workshop")
        await model.forgetSelectedMemory()
        XCTAssertEqual(model.undoStack.first, "op-forget")

        await model.selectTab(.trash)
        await model.selectItem("m-trash")
        await model.undoTrashedForget(item: FakeEngineMemory.sampleTrash)
        XCTAssertEqual(fake.undoneOps.last, "op-8")

        let stackBeforeRestore = model.undoStack
        await model.restoreTrashedMemory(id: "m-trash")
        XCTAssertEqual(model.undoStack, stackBeforeRestore, "restore is not undoable in memory-spaces")
    }

    func testRevisionConflictPreservesUnsavedDraftTextAndReloads() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        fake.correctHandler = { _, _, _ in .failure(.revisionConflict) }

        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)
        await window.model.selectItem("m-1")
        window.model.setDraftText("Unsaved owner draft wording")
        XCTAssertEqual(window.draftField.stringValue, "Unsaved owner draft wording")

        await window.model.correctSelectedMemory(text: "Unsaved owner draft wording")
        XCTAssertEqual(window.model.notice, DeskEngineMemoryWording.revisionConflict)
        XCTAssertEqual(window.model.draftText, "Unsaved owner draft wording", "model must keep owner draft")
        XCTAssertEqual(window.draftField.stringValue, "Unsaved owner draft wording", "text field must keep owner draft")
    }

    func testCrashKeepsListStalePreservesDraftAndManualRetryRecovers() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)
        await window.model.selectItem("m-1")
        window.model.setDraftText("Draft typed before crash")

        // Helper crashes: list stays marked stale, draft is preserved, Retry button is shown (no auto-retry).
        fake.overviewResult = .failure(.engineNotRunning)
        await window.model.refresh()
        XCTAssertTrue(window.model.isStale)
        XCTAssertFalse(window.model.writesEnabled)
        XCTAssertTrue(window.model.offersRetry)
        XCTAssertFalse(window.retryButton.isHidden)
        XCTAssertEqual(window.model.memories.count, 1)
        XCTAssertEqual(window.model.draftText, "Draft typed before crash")
        XCTAssertEqual(window.draftField.stringValue, "Draft typed before crash")
        XCTAssertEqual(fake.retryCalls, 0, "must never auto-retry without owner click")

        // Manual Retry reconnects and restores writes while keeping draft.
        fake.onRetry = {
            fake.overviewResult = .success(DeskEngineMemoryOverview(
                vaultState: .ready, vaultRevision: 15, spaces: FakeEngineMemory.spaces,
                counts: DeskEngineMemoryCounts(memories: 1, inbox: 2, trash: 1, records: 7)
            ))
        }
        await window.model.retry()
        XCTAssertEqual(fake.retryCalls, 1)
        XCTAssertFalse(window.model.isStale)
        XCTAssertTrue(window.model.writesEnabled)
        XCTAssertTrue(window.retryButton.isHidden)
        XCTAssertEqual(window.model.draftText, "Draft typed before crash")
    }

    func testMissingEmptyLockedUnreadableAndVersionMismatchStates() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        // 1. Missing vault (no store.json yet)
        fake.overviewResult = .success(DeskEngineMemoryOverview(vaultState: .missing, vaultRevision: nil))
        fake.inboxResult = .success(DeskEngineMemoryInbox(vaultState: .missing, vaultRevision: nil, proposals: []))
        await window.model.refresh()
        XCTAssertEqual(window.model.vaultState, .missing)
        XCTAssertFalse(window.model.writesEnabled)
        XCTAssertEqual(window.model.emptyStateText, DeskEngineMemoryWording.vaultMissing)

        // 2. Initialized empty vault
        fake.overviewResult = .success(DeskEngineMemoryOverview(vaultState: .ready, vaultRevision: 0, spaces: FakeEngineMemory.spaces, counts: DeskEngineMemoryCounts()))
        fake.inboxResult = .success(DeskEngineMemoryInbox(vaultState: .ready, vaultRevision: 0, proposals: []))
        await window.model.refresh()
        XCTAssertEqual(window.model.emptyStateText, DeskEngineMemoryWording.emptyVault)

        // 3. Vault locked (Keychain key missing/locked)
        fake.overviewResult = .failure(.vaultLocked)
        await window.model.refresh()
        XCTAssertEqual(window.model.vaultState, .locked)
        XCTAssertFalse(window.model.writesEnabled)
        XCTAssertTrue(window.model.offersRetry)
        XCTAssertEqual(window.model.notice, DeskEngineMemoryWording.vaultLocked)

        // 4. Vault unreadable (damaged/wrong key)
        fake.overviewResult = .failure(.vaultUnreadable)
        await window.model.refresh()
        XCTAssertEqual(window.model.vaultState, .unreadable)
        XCTAssertFalse(window.model.writesEnabled)
        XCTAssertFalse(window.model.offersRetry)
        XCTAssertEqual(window.model.notice, DeskEngineMemoryWording.vaultUnreadable)

        // 5. Version mismatch
        fake.overviewResult = .failure(.versionMismatch(seen: 1, expected: 2))
        await window.model.refresh()
        XCTAssertTrue(window.model.hasVersionMismatch)
        XCTAssertFalse(window.model.writesEnabled)
        XCTAssertEqual(window.model.notice, "Engine version 1 does not match this app's version 2. Nothing was changed.")

        // 6. Unset memory paths ("Not set up yet")
        fake.overviewResult = .failure(.notSet)
        await window.model.refresh()
        XCTAssertFalse(window.model.writesEnabled)
        XCTAssertEqual(window.model.notice, DeskEngineMemoryWording.notSet)
    }

    func testTheWordsArePlainAndNeverLeakRawErrors() {
        let fixed = [
            DeskEngineMemoryWording.inventedCaveat,
            DeskEngineMemoryWording.notSet,
            DeskEngineMemoryWording.notConnected,
            DeskEngineMemoryWording.engineStoppedStale,
            DeskEngineMemoryWording.vaultMissing,
            DeskEngineMemoryWording.emptyVault,
            DeskEngineMemoryWording.emptyInbox,
            DeskEngineMemoryWording.emptyMemories,
            DeskEngineMemoryWording.emptyTrash,
            DeskEngineMemoryWording.searchPrompt,
            DeskEngineMemoryWording.searchNoMatch,
            DeskEngineMemoryWording.vaultLocked,
            DeskEngineMemoryWording.vaultUnreadable,
            DeskEngineMemoryWording.revisionConflict,
            DeskEngineMemoryWording.removedWithDraft,
            DeskEngineMemoryWording.proposalGone,
            DeskEngineMemoryWording.memoryGone,
            DeskEngineMemoryWording.sensitiveRequiresSave,
            DeskEngineMemoryWording.ruleRefused,
            DeskEngineMemoryWording.couldNotAnswer,
            DeskEngineMemoryWording.truncatedNote,
            DeskEngineMemoryWording.pickAnItem,
            DeskEngineMemoryWording.retireButton,
            DeskEngineMemoryWording.retireSensitiveButton,
            DeskEngineMemoryWording.versionMismatch(seen: 1, expected: 2),
        ]
        for text in fixed {
            for word in ["SQLite", "ENOENT", "errno", "stdout", "JSON", "supervisor", "process", "nil", "payload", "TCMEM1", "stack"] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\(word) in: \(text)")
            }
        }
    }

    func testWindowRendersLoadedCorrectionHistoryAndDetailErrors() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)
        await window.model.selectItem("m-1")
        XCTAssertTrue(window.detailText.string.contains("Correction history:"),
                      "window detailText must render correction history after loadMemoryDetail completes")
        XCTAssertTrue(window.detailText.string.contains("Invented Studio ships every Tuesday morning."))

        // If memory.get fails (e.g. vault locked), window must render notice and disable writes.
        fake.details["m-1"] = .failure(.vaultLocked)
        await window.model.selectItem(nil)
        await window.model.selectItem("m-1")
        XCTAssertEqual(window.noticeLabel.stringValue, DeskEngineMemoryWording.vaultLocked)
        XCTAssertFalse(window.noticeLabel.isHidden)
        XCTAssertFalse(window.model.writesEnabled)
        XCTAssertFalse(window.retryButton.isHidden)
    }

    func testShrinkingListDuringRevisionConflictPreservesSelectionAndDraft() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        let secondMemory = DeskEngineMemoryItem(
            id: "m-0",
            text: "Invented earlier item that gets removed elsewhere.",
            space: "studio",
            subject: "notes"
        )
        fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 15, memories: [secondMemory, FakeEngineMemory.sampleMemory]))
        fake.correctHandler = { _, _, _ in
            // Concurrent edit removed m-0 so m-1 shifts from row 1 to row 0.
            fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 16, memories: [FakeEngineMemory.sampleMemory]))
            return .failure(.revisionConflict)
        }

        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)
        await window.model.selectItem("m-1")
        XCTAssertEqual(window.table.selectedRow, 1)

        window.model.setDraftText("Owner draft surviving row shift")
        await window.model.correctSelectedMemory(text: "Owner draft surviving row shift")
        // Yield so any re-entrant Task scheduled by tableViewSelectionDidChange would have executed.
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(window.model.selectedId, "m-1", "selection must survive shrinking table reload")
        XCTAssertEqual(window.table.selectedRow, 0)
        XCTAssertEqual(window.model.draftText, "Owner draft surviving row shift")
        XCTAssertEqual(window.draftField.stringValue, "Owner draft surviving row shift")
        XCTAssertEqual(window.noticeLabel.stringValue, DeskEngineMemoryWording.revisionConflict)
    }

    func testForgetRestoreUndoAndRuleRefusedDoNotBlockEarlierUndoableOps() async {
        let fake = FakeEngineMemory()
        fake.undoHandler = { rev, opId in
            if opId == "op-stale" { return .failure(.ruleRefused) }
            return .success(DeskEngineMemoryUndoOutcome(vaultRevision: rev + 1, undoneOpId: opId))
        }

        let model = DeskEngineMemoryModel(provider: fake)
        await model.selectTab(.memories)
        await model.selectItem("m-1")

        // Pin -> AllowCloud ("op-cloud") -> Forget ("op-forget") -> Restore (matching forgetOpId "op-forget")
        await model.allowCloudSelectedMemory()
        await model.forgetSelectedMemory()
        XCTAssertEqual(model.undoStack, ["op-forget", "op-cloud"])

        fake.trashResult = .success(DeskEngineMemoryTrash(
            vaultState: .ready,
            vaultRevision: 17,
            items: [DeskEngineMemoryTrashItem(id: "m-1", text: FakeEngineMemory.sampleMemory.text, forgottenAt: "2026-01-05T10:00:13Z", daysRemaining: 30, forgetOpId: "op-forget")]
        ))
        await model.selectTab(.trash)
        await model.restoreTrashedMemory(id: "m-1")
        XCTAssertEqual(model.undoStack, ["op-cloud"], "restoring removes superseded forgetOpId from undoStack")

        // An un-undoable opId that returns ruleRefused is also evicted so earlier ops remain undoable.
        fake.correctHandler = { rev, _, _ in
            .success(DeskEngineMemoryWriteOutcome(vaultRevision: rev + 1, undoableOpIds: ["op-stale"], memory: FakeEngineMemory.sampleMemory))
        }
        await model.selectTab(.memories)
        await model.selectItem("m-1")
        await model.correctSelectedMemory(text: "Updated wording")
        XCTAssertEqual(model.undoStack, ["op-stale", "op-cloud"])

        await model.undoLast()
        XCTAssertEqual(model.notice, DeskEngineMemoryWording.ruleRefused)
        XCTAssertEqual(model.undoStack, ["op-cloud"], "ruleRefused opId must be evicted from head of undoStack")

        await model.undoLast()
        XCTAssertEqual(fake.undoneOps.last, "op-cloud")
        XCTAssertTrue(model.undoStack.isEmpty)
    }

    func testSearchFieldSubmitsWholeStringAndTabControlsGuardBusy() async {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        XCTAssertTrue(window.searchField.sendsWholeSearchString)
        await window.model.refresh()
        await window.model.selectItem("p-sens")
        XCTAssertEqual(window.keepButton.title, DeskEngineMemoryWording.saveSensitiveButton)
        XCTAssertEqual(window.editKeepButton.title, DeskEngineMemoryWording.editSaveSensitiveButton)
    }

    func testRemovedTargetDuringRevisionConflictKeepsDraftVisibleInWindow() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        fake.correctHandler = { _, _, _ in
            // Concurrent process forgot/removed m-1 so the reloaded list is empty.
            fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 16, memories: []))
            return .failure(.revisionConflict)
        }

        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)
        await window.model.selectItem("m-1")
        window.model.setDraftText("Owner draft after target removal")
        await window.model.correctSelectedMemory(text: "Owner draft after target removal")

        XCTAssertNil(window.model.selectedId)
        XCTAssertTrue(window.model.hasOrphanedDraft)
        XCTAssertFalse(window.draftField.isHidden, "draft field must remain visible when target was removed on conflict")
        XCTAssertEqual(window.draftField.stringValue, "Owner draft after target removal")
        XCTAssertEqual(window.detailText.string, DeskEngineMemoryWording.removedWithDraft)
        XCTAssertEqual(window.noticeLabel.stringValue, DeskEngineMemoryWording.revisionConflict)
    }

    func testShareDisabledForAlreadySharedSpaceWhileMoveStaysEnabled() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        var sharedMemory = FakeEngineMemory.sampleMemory
        sharedMemory.shares = ["workshop"]
        fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 15, memories: [sharedMemory]))

        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)
        await window.model.selectItem("m-1")

        // Spaces excluding "studio" are ["personal", "workshop"] in order.
        XCTAssertEqual(window.targetSpacePopup.numberOfItems, 2)
        // Index 0 ("personal"): not yet shared -> both Share and Move enabled.
        window.targetSpacePopup.selectItem(at: 0)
        window.targetSpaceChanged(nil)
        XCTAssertTrue(window.shareButton.isEnabled)
        XCTAssertTrue(window.moveButton.isEnabled)

        // Index 1 ("workshop"): already shared -> Share disabled, Move stays enabled.
        window.targetSpacePopup.selectItem(at: 1)
        window.targetSpaceChanged(nil)
        XCTAssertFalse(window.shareButton.isEnabled, "Share must be disabled for a space that already has the memory")
        XCTAssertTrue(window.moveButton.isEnabled, "Move into an already-shared space stays valid")
    }

    func testMoveOutOfFilteredSpaceDoesNotTriggerOrphanedDraftAndSearchClearsOrphanedDraft() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        fake.moveHandler = { _, _, _, _ in
            // Memory moved out of the currently filtered "studio" space.
            var moved = FakeEngineMemory.sampleMemory
            moved.space = "workshop"
            fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 16, memories: []))
            return .success(DeskEngineMemoryWriteOutcome(vaultRevision: 16, undoableOpIds: ["op-move-1"], memory: moved))
        }

        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)
        await window.model.selectSpace("studio")
        await window.model.selectItem("m-1")
        // User did not edit the draft; clicking Move removes m-1 from the "studio" filter cleanly.
        await window.model.moveSelectedMemory(spaceId: "workshop")

        XCTAssertNil(window.model.selectedId)
        XCTAssertFalse(window.model.hasOrphanedDraft, "normal Move without user edits must not claim item was removed elsewhere")
        XCTAssertEqual(window.model.draftText, "")
        XCTAssertTrue(window.draftField.isHidden)

        // Now verify runSearch clears an active orphaned draft and hides draftField.
        fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 16, memories: [FakeEngineMemory.sampleMemory]))
        fake.correctHandler = { _, _, _ in
            fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 17, memories: []))
            return .failure(.revisionConflict)
        }
        await window.model.refresh(preserveDraft: false)
        await window.model.selectItem("m-1")
        window.model.setDraftText("Conflicted draft before searching")
        await window.model.correctSelectedMemory(text: "Conflicted draft before searching")
        XCTAssertTrue(window.model.hasOrphanedDraft)
        XCTAssertFalse(window.draftField.isHidden)

        await window.model.runSearch(query: "Tuesday")
        XCTAssertEqual(window.model.activeTab, .search)
        XCTAssertFalse(window.model.hasOrphanedDraft, "switching to Search via runSearch must clear hasOrphanedDraft")
        XCTAssertTrue(window.draftField.isHidden, "Search tab must never display a stray editable draft field")
    }

    func testPartialRefreshFailureKeepsOldRevisionAndDisablesWritesUntilFullRefresh() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        var correctCalled = false
        fake.correctHandler = { _, _, _ in
            correctCalled = true
            return .success(DeskEngineMemoryWriteOutcome(vaultRevision: 17, undoableOpIds: ["op-bad"], memory: FakeEngineMemory.sampleMemory))
        }

        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)
        await window.model.selectItem("m-1")
        XCTAssertEqual(window.model.vaultRevision, 15)
        XCTAssertTrue(window.model.writesEnabled)
        window.model.setDraftText("Draft typed before partial refresh failure")

        // Overview advances to revision 16, but listMemories fails with couldNotAnswer.
        fake.overviewResult = .success(DeskEngineMemoryOverview(
            vaultState: .ready,
            vaultRevision: 16,
            spaces: FakeEngineMemory.spaces,
            counts: DeskEngineMemoryCounts(memories: 1, inbox: 2, trash: 1, records: 7)
        ))
        fake.listResult = .failure(.couldNotAnswer)
        await window.model.refresh(preserveDraft: true)

        XCTAssertEqual(window.model.vaultRevision, 15, "must not adopt newer overview revision when active list refresh fails")
        XCTAssertTrue(window.model.isStale, "retained list must be marked stale when refresh fails")
        XCTAssertFalse(window.model.writesEnabled, "writes must stay disabled until a complete refresh succeeds")
        XCTAssertFalse(window.saveEditButton.isEnabled)
        XCTAssertEqual(window.model.draftText, "Draft typed before partial refresh failure")
        XCTAssertEqual(window.model.notice, DeskEngineMemoryWording.couldNotAnswer)

        // Attempting a write while stale must be a no-op (cannot silently overwrite rev 16).
        await window.model.correctSelectedMemory(text: "Draft typed before partial refresh failure")
        XCTAssertFalse(correctCalled)

        // Full refresh succeeds at revision 16 -> clears stale and re-enables writes.
        fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 16, memories: [FakeEngineMemory.sampleMemory]))
        await window.model.refresh(preserveDraft: true)
        XCTAssertEqual(window.model.vaultRevision, 16)
        XCTAssertFalse(window.model.isStale)
        XCTAssertTrue(window.model.writesEnabled)
        XCTAssertTrue(window.saveEditButton.isEnabled)
    }

    func testDirtyDraftKeepsOriginalBaseRevisionAcrossRefreshesAndTriggersConflict() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        var currentRevision = 15
        var seenRevisions: [Int] = []
        fake.correctHandler = { expectedRevision, _, text in
            seenRevisions.append(expectedRevision)
            guard expectedRevision == currentRevision else {
                return .failure(.revisionConflict)
            }
            currentRevision += 1
            var updated = FakeEngineMemory.sampleMemory
            updated.text = text
            fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: currentRevision, memories: [updated]))
            return .success(DeskEngineMemoryWriteOutcome(vaultRevision: currentRevision, undoableOpIds: ["op-save"], memory: updated))
        }

        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)
        await window.model.selectItem("m-1")
        XCTAssertEqual(window.model.vaultRevision, 15)
        XCTAssertEqual(window.model.draftBaseRevision, 15)

        // User starts editing, then another process edits m-1 to rev 16.
        window.model.setDraftText("Owner draft based on rev 15")
        currentRevision = 16
        var externalEdit = FakeEngineMemory.sampleMemory
        externalEdit.text = "External edit written at rev 16."
        fake.overviewResult = .success(DeskEngineMemoryOverview(
            vaultState: .ready,
            vaultRevision: 16,
            spaces: FakeEngineMemory.spaces,
            counts: DeskEngineMemoryCounts(memories: 1, inbox: 2, trash: 1, records: 7)
        ))
        fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 16, memories: [externalEdit]))

        // Manual refresh reloads rev 16, keeps the user's draft, and keeps draftBaseRevision pinned to 15.
        await window.model.refresh(preserveDraft: true)
        XCTAssertEqual(window.model.vaultRevision, 16)
        XCTAssertEqual(window.model.draftBaseRevision, 15, "dirty draft must stay tied to its original base revision across refreshes")
        XCTAssertEqual(window.model.draftText, "Owner draft based on rev 15")

        // An unrelated metadata write (Pin) hitting revisionConflict must NOT rebase the dirty draft.
        fake.pinHandler = { _, _, _ in .failure(.revisionConflict) }
        await window.model.pinSelectedMemory(true)
        XCTAssertEqual(window.model.notice, DeskEngineMemoryWording.revisionConflict)
        XCTAssertEqual(window.model.draftBaseRevision, 15, "unrelated Pin revisionConflict must keep dirty draft pinned to rev 15")
        XCTAssertEqual(window.model.draftText, "Owner draft based on rev 15")

        // First Save Edit sends expectedRevision 15 -> triggers revisionConflict instead of silently overwriting rev 16.
        await window.model.correctSelectedMemory(text: "Owner draft based on rev 15")
        XCTAssertEqual(seenRevisions, [15])
        XCTAssertEqual(window.model.notice, DeskEngineMemoryWording.revisionConflict)
        XCTAssertEqual(window.model.draftText, "Owner draft based on rev 15")
        XCTAssertEqual(window.model.draftBaseRevision, 16, "after conflict banner is shown, draft rebases for intentional retry")

        // Second intentional Save Edit sends expectedRevision 16 -> succeeds cleanly at rev 17.
        await window.model.correctSelectedMemory(text: "Owner draft based on rev 15")
        XCTAssertEqual(seenRevisions, [15, 16])
        XCTAssertEqual(window.model.vaultRevision, 17)
        XCTAssertEqual(window.model.draftBaseRevision, 17)
        XCTAssertNil(window.model.notice)
    }

    func testFreshWindowExposesLoadedUndoableOpsAndFallsThroughOnRuleRefused() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        fake.details["m-1"] = .success(DeskEngineMemoryDetail(
            vaultRevision: 15,
            item: FakeEngineMemory.sampleMemory,
            history: [],
            recentUndoableOps: [
                DeskEngineMemoryUndoOp(opId: "op-superseded", type: "correct", at: "2026-01-05T10:00:08Z"),
                DeskEngineMemoryUndoOp(opId: "op-prior-session", type: "correct", at: "2026-01-05T10:00:06Z"),
            ]
        ))
        fake.undoHandler = { rev, opId in
            if opId == "op-superseded" { return .failure(.ruleRefused) }
            return .success(DeskEngineMemoryUndoOutcome(vaultRevision: rev + 1, undoneOpId: opId))
        }

        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        // No mutations have been performed in this window session yet.
        XCTAssertTrue(window.model.undoStack.isEmpty)
        await window.model.selectTab(.memories)
        await window.model.selectItem("m-1")

        XCTAssertTrue(window.model.canUndo, "loaded recentUndoableOps must enable Undo on a freshly opened window")
        XCTAssertTrue(window.undoButton.isEnabled)
        XCTAssertEqual(window.model.nextUndoableOpId, "op-superseded")

        // If newest loaded op returns ruleRefused, it is skipped so earlier loaded op remains undoable.
        await window.model.undoLast()
        XCTAssertEqual(window.model.notice, DeskEngineMemoryWording.ruleRefused)
        XCTAssertEqual(window.model.nextUndoableOpId, "op-prior-session")
        XCTAssertTrue(window.model.canUndo)

        await window.model.undoLast()
        XCTAssertEqual(fake.undoneOps.last, "op-prior-session")
        XCTAssertNil(window.model.nextUndoableOpId)
        XCTAssertFalse(window.model.canUndo)
        XCTAssertFalse(window.undoButton.isEnabled)

        // Freshly opened Trash selection also exposes its loaded forgetOpId via Undo.
        await window.model.selectTab(.trash)
        await window.model.selectItem("m-trash")
        XCTAssertEqual(window.model.nextUndoableOpId, "op-8")
        XCTAssertTrue(window.model.canUndo)
        XCTAssertTrue(window.undoButton.isEnabled)
    }

    func testCorrectionAndRetirementProposalsLoadAndRenderTargetsBeforeEnablingAccept() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        var decideCalls = 0
        fake.decideHandler = { rev, _, _, _, _, _, _ in
            decideCalls += 1
            return .success(DeskEngineMemoryDecideOutcome(vaultRevision: rev + 1, undoableOpIds: ["op-decide"]))
        }
        let updateProposal = DeskEngineMemoryProposal(
            id: "p-upd",
            kind: "update",
            text: "Invented Studio ships every Wednesday at 10am.",
            targets: ["m-1"],
            space: "studio",
            subject: "releases",
            sensitive: false,
            proposedBy: "invented-agent",
            quote: "We moved Invented Studio releases to Wednesday 10am.",
            source: "room",
            sourceId: "invented-room-1",
            line: 9,
            sourceAt: "2026-01-05T11:00:00Z",
            createdAt: "2026-01-05T11:05:00Z"
        )
        let retireProposal = DeskEngineMemoryProposal(
            id: "p-ret",
            kind: "retire",
            text: "Retire old schedule.",
            targets: ["m-1"],
            space: "studio",
            subject: "releases",
            sensitive: false,
            proposedBy: "invented-agent",
            quote: "Stop tracking Tuesday releases.",
            source: "room",
            sourceId: "invented-room-1",
            line: 10,
            sourceAt: "2026-01-05T11:10:00Z",
            createdAt: "2026-01-05T11:15:00Z"
        )
        let mergeProposal = DeskEngineMemoryProposal(
            id: "p-mrg",
            kind: "merge",
            text: "Merged release note.",
            targets: ["m-1", "m-missing"],
            space: "studio",
            subject: "releases",
            sensitive: false,
            proposedBy: "invented-agent",
            quote: "Combine release notes.",
            source: "room",
            sourceId: "invented-room-1",
            line: 11,
            sourceAt: "2026-01-05T11:20:00Z",
            createdAt: "2026-01-05T11:25:00Z"
        )
        XCTAssertTrue(DeskEngineMemoryWording.proposalRow(updateProposal).hasPrefix("[Update] "))
        XCTAssertTrue(DeskEngineMemoryWording.proposalRow(retireProposal).hasPrefix("[Retire] "))
        XCTAssertTrue(DeskEngineMemoryWording.proposalRow(mergeProposal).hasPrefix("[Merge] "))
        fake.inboxResult = .success(DeskEngineMemoryInbox(vaultState: .ready, vaultRevision: 15, proposals: [updateProposal, retireProposal, mergeProposal]))

        // 1. If target lookup fails, Keep/Edit & Keep stay disabled (Drop remains available) and keepProposal is refused.
        fake.details["m-1"] = .failure(.couldNotAnswer)
        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.refresh()
        await window.model.selectItem("p-upd")
        XCTAssertEqual(window.model.selectedProposalTargetsState, .failed)
        XCTAssertFalse(window.model.canAcceptSelectedProposal)
        XCTAssertFalse(window.keepButton.isEnabled, "Keep must stay disabled when target memory failed to load")
        XCTAssertFalse(window.editKeepButton.isEnabled)
        XCTAssertTrue(window.dropButton.isEnabled)
        XCTAssertTrue(window.detailText.string.contains("Could not load affected saved memory"))

        await window.model.keepProposal(id: "p-upd")
        XCTAssertEqual(decideCalls, 0, "model must refuse accepting a targeted proposal before its targets load")

        // 2. Once target lookup succeeds on refresh, detail shows the affected saved memory and enables Keep/Edit & Keep.
        fake.details["m-1"] = .success(DeskEngineMemoryDetail(
            vaultRevision: 15,
            item: FakeEngineMemory.sampleMemory,
            history: [],
            recentUndoableOps: []
        ))
        await window.model.refresh(preserveDraft: true)
        XCTAssertEqual(window.model.selectedProposalTargetsState, .loaded([FakeEngineMemory.sampleMemory], missingIds: []))
        XCTAssertTrue(window.model.canAcceptSelectedProposal)
        XCTAssertTrue(window.keepButton.isEnabled)
        XCTAssertTrue(window.editKeepButton.isEnabled)
        XCTAssertFalse(window.draftField.isHidden)
        XCTAssertTrue(window.detailText.string.contains("Affects saved memory:"))
        XCTAssertTrue(window.detailText.string.contains(FakeEngineMemory.sampleMemory.text))

        await window.model.keepProposal(id: "p-upd")
        XCTAssertEqual(decideCalls, 1)

        // 3. Retire proposal shows Retire button, hides draftField & Edit & Keep, and refuses editProposal.
        await window.model.selectItem("p-ret")
        XCTAssertEqual(window.keepButton.title, DeskEngineMemoryWording.retireButton)
        XCTAssertTrue(window.keepButton.isEnabled)
        XCTAssertTrue(window.editKeepButton.isHidden)
        XCTAssertFalse(window.editKeepButton.isEnabled)
        XCTAssertTrue(window.draftField.isHidden, "retire proposal must not show an editable wording box")
        await window.model.editProposal(id: "p-ret", text: "Should not be accepted as an edit")
        XCTAssertEqual(decideCalls, 1, "editProposal must refuse retire proposals")

        // 4. Proposal with any missing target disables Accept while keeping Drop enabled.
        await window.model.selectItem("p-mrg")
        XCTAssertEqual(window.model.selectedProposalTargetsState, .loaded([FakeEngineMemory.sampleMemory], missingIds: ["m-missing"]))
        XCTAssertFalse(window.model.canAcceptSelectedProposal, "missing target must disable Accept")
        XCTAssertFalse(window.keepButton.isEnabled)
        XCTAssertFalse(window.editKeepButton.isEnabled)
        XCTAssertTrue(window.dropButton.isEnabled)
        await window.model.keepProposal(id: "p-mrg")
        XCTAssertEqual(decideCalls, 1)
    }

    func testDetailLoadMarksBusyAndBlocksOverlappingActionsUntilComplete() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        var secondMemory = FakeEngineMemory.sampleMemory
        secondMemory.id = "m-2"
        secondMemory.text = "Second invented memory."
        fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 15, memories: [FakeEngineMemory.sampleMemory, secondMemory]))

        var detailCalls = 0
        var pinCalls = 0
        fake.pinHandler = { rev, _, _ in
            pinCalls += 1
            return .success(DeskEngineMemoryPinOutcome(vaultRevision: rev + 1, memory: FakeEngineMemory.sampleMemory))
        }

        var detailContinuation: CheckedContinuation<Result<DeskEngineMemoryDetail, DeskEngineMemoryError>, Never>?
        var startedContinuation: CheckedContinuation<Void, Never>?
        fake.detailAsyncHandler = { _ in
            detailCalls += 1
            return await withCheckedContinuation { cont in
                detailContinuation = cont
                startedContinuation?.resume()
                startedContinuation = nil
            }
        }

        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.selectTab(.memories)

        let selectTask = Task { @MainActor in
            await window.model.selectItem("m-1")
        }
        await withCheckedContinuation { cont in
            if detailContinuation != nil {
                cont.resume()
            } else {
                startedContinuation = cont
            }
        }

        // While memoryDetail is still in flight, isBusy is true and overlapping selections/writes are blocked.
        XCTAssertTrue(window.model.isBusy)
        XCTAssertFalse(window.model.writesEnabled)
        XCTAssertFalse(window.table.isEnabled)
        XCTAssertFalse(window.selectionShouldChange(in: window.table))
        XCTAssertFalse(window.pinButton.isEnabled)
        XCTAssertFalse(window.saveEditButton.isEnabled)

        await window.model.selectItem("m-2")
        await window.model.pinSelectedMemory(true)
        XCTAssertEqual(detailCalls, 1, "overlapping selectItem must not issue a concurrent memoryDetail call")
        XCTAssertEqual(pinCalls, 0, "overlapping write must be blocked while memoryDetail is in flight")
        XCTAssertEqual(window.model.selectedId, "m-1")

        // Resume memoryDetail -> busy clears and controls re-enable cleanly.
        detailContinuation?.resume(returning: .success(DeskEngineMemoryDetail(
            vaultRevision: 15,
            item: FakeEngineMemory.sampleMemory,
            history: [],
            recentUndoableOps: []
        )))
        await selectTask.value

        XCTAssertFalse(window.model.isBusy)
        XCTAssertTrue(window.model.writesEnabled)
        XCTAssertTrue(window.table.isEnabled)
        XCTAssertTrue(window.selectionShouldChange(in: window.table))
        XCTAssertTrue(window.pinButton.isEnabled)
    }

    func testSpaceLessProposalRequiresSpacePickerAndForwardsChosenSpaceOnKeepAndEdit() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        var capturedSpaces: [String?] = []
        fake.decideHandler = { rev, _, _, _, space, _, _ in
            capturedSpaces.append(space)
            return .success(DeskEngineMemoryDecideOutcome(vaultRevision: rev + 1, undoableOpIds: ["op-space-pick"]))
        }
        let spaceLess = DeskEngineMemoryProposal(
            id: "p-nospace",
            kind: "new",
            text: "Invented proposal without a space.",
            targets: [],
            space: nil,
            subject: "notes",
            sensitive: false,
            proposedBy: "invented-agent",
            quote: "Invented quote with no space.",
            source: "room",
            sourceId: "invented-room-1",
            line: 12,
            sourceAt: "2026-01-05T12:00:00Z",
            createdAt: "2026-01-05T12:01:00Z"
        )
        fake.inboxResult = .success(DeskEngineMemoryInbox(vaultState: .ready, vaultRevision: 15, proposals: [spaceLess]))

        // 1. If no spaces exist, Keep/Edit & Keep stay disabled while Drop remains enabled.
        fake.overviewResult = .success(DeskEngineMemoryOverview(
            vaultState: .ready, vaultRevision: 15, spaces: [],
            counts: DeskEngineMemoryCounts(memories: 0, inbox: 1, trash: 0, records: 1)
        ))
        let window = DeskEngineMemoryWindowController(provider: fake)
        defer { window.shutDown() }

        await window.model.refresh()
        await window.model.selectItem("p-nospace")
        XCTAssertTrue(window.model.selectedProposalNeedsSpace)
        XCTAssertFalse(window.proposalSpacePopup.isHidden)
        XCTAssertFalse(window.model.canAcceptSelectedProposal)
        XCTAssertFalse(window.keepButton.isEnabled)
        XCTAssertFalse(window.editKeepButton.isEnabled)
        XCTAssertTrue(window.dropButton.isEnabled)
        XCTAssertTrue(window.detailText.string.contains("Not set yet — pick a space below before keeping"))

        // 2. Once spaces load, picking "workshop" enables Keep and Edit & Keep and forwards "workshop".
        fake.overviewResult = .success(DeskEngineMemoryOverview(
            vaultState: .ready, vaultRevision: 15, spaces: FakeEngineMemory.spaces,
            counts: DeskEngineMemoryCounts(memories: 0, inbox: 1, trash: 0, records: 1)
        ))
        await window.model.refresh(preserveDraft: true)
        XCTAssertEqual(window.proposalSpacePopup.numberOfItems, 3)
        // Index 2 is "workshop" in FakeEngineMemory.spaces.
        window.proposalSpacePopup.selectItem(at: 2)
        window.proposalSpaceChanged(nil)
        XCTAssertEqual(window.model.selectedProposalSpaceId, "workshop")
        XCTAssertTrue(window.model.canAcceptSelectedProposal)
        XCTAssertTrue(window.keepButton.isEnabled)
        XCTAssertTrue(window.editKeepButton.isEnabled)

        await window.model.keepProposal(id: "p-nospace")
        await window.model.editProposal(id: "p-nospace", text: "Edited space-less proposal")
        XCTAssertEqual(capturedSpaces, ["workshop", "workshop"])
    }

    func testSettingsRefusedSurfacesExactPlainEnglishMessagePerReason() async {
        let fake = FakeEngineMemory()
        let model = DeskEngineMemoryModel(provider: fake)
        let reasons: [(DeskEngineMemorySettingsRefusal, String)] = [
            (.realVault, "real memory vault"),
            (.realMemoryDb, "real memory database"),
            (.realKeychain, "real Keychain"),
            (.invalidPath, "valid test vault and memory database paths"),
        ]
        for (reason, expectedPhrase) in reasons {
            fake.overviewResult = .failure(.settingsRefused(reason))
            await model.refresh()
            XCTAssertEqual(model.notice, DeskEngineMemoryWording.settingsRefused(reason))
            XCTAssertTrue(model.notice?.contains(expectedPhrase) == true, "Missing phrase '\(expectedPhrase)' in \(model.notice ?? "nil")")
            XCTAssertNotEqual(model.notice, DeskEngineMemoryWording.notSet)
            XCTAssertTrue(model.offersRetry)
        }
    }

    func testWindowLayoutDoesNotCollapseOnEmptyVaultAndShowsListAndDetailWhenPopulated() async throws {
        _ = NSApplication.shared
        let fake = FakeEngineMemory()
        fake.overviewResult = .success(DeskEngineMemoryOverview(
            vaultState: .ready, vaultRevision: 0, spaces: FakeEngineMemory.spaces,
            counts: DeskEngineMemoryCounts(memories: 0, inbox: 0, trash: 0, records: 0)
        ))
        fake.inboxResult = .success(DeskEngineMemoryInbox(vaultState: .ready, vaultRevision: 0, proposals: []))
        fake.listResult = .success(DeskEngineMemoryList(vaultState: .ready, vaultRevision: 0, memories: []))

        let controller = DeskEngineMemoryWindowController(provider: fake)
        defer { controller.shutDown() }
        let window = try XCTUnwrap(controller.window)

        // Initial layout before refresh must not collapse vertically.
        window.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, 480)
        XCTAssertGreaterThanOrEqual(controller.splitView.frame.height, 360)

        // Empty initialized vault: empty-state message and right detail pane stay visible with non-zero frames.
        await controller.model.refresh()
        window.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, 480)
        XCTAssertFalse(controller.emptyLabel.isHidden)
        XCTAssertEqual(controller.emptyLabel.stringValue, DeskEngineMemoryWording.emptyVault)
        XCTAssertGreaterThanOrEqual(controller.emptyLabel.frame.width, 200)
        XCTAssertGreaterThanOrEqual(controller.emptyLabel.frame.height, 20)
        XCTAssertGreaterThanOrEqual(controller.detailScroll.frame.width, 300)
        XCTAssertGreaterThanOrEqual(controller.detailScroll.frame.height, 160)

        // Populated inbox + selection: list, detail scroll, and draft box all have real visible frames.
        fake.overviewResult = .success(DeskEngineMemoryOverview(
            vaultState: .ready, vaultRevision: 1, spaces: FakeEngineMemory.spaces,
            counts: DeskEngineMemoryCounts(memories: 0, inbox: 1, trash: 0, records: 1)
        ))
        fake.inboxResult = .success(DeskEngineMemoryInbox(vaultState: .ready, vaultRevision: 1, proposals: [FakeEngineMemory.sampleRegularProposal]))
        await controller.model.refresh()
        await controller.model.selectItem(FakeEngineMemory.sampleRegularProposal.id)
        window.layoutIfNeeded()
        XCTAssertFalse(controller.listScroll.isHidden)
        XCTAssertGreaterThanOrEqual(controller.listScroll.frame.height, 200)
        XCTAssertGreaterThanOrEqual(controller.detailScroll.frame.height, 160)
        XCTAssertFalse(controller.draftField.isHidden)
        XCTAssertGreaterThanOrEqual(controller.draftField.frame.height, 64)
    }
}
