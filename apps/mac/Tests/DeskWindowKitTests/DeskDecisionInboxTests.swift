import AppKit
import DeskHost
@testable import DeskWindowKit
import Foundation
import Testing

// Native AppKit Decision Inbox & Fence Inspector tests
// (docs/plans/engine-join-fence.md, PR 3 & Build Requirements #1, #14, #17, #18).
// Invented data only; zero real files, zero real secrets, zero CODEOWNERS impact.

@MainActor
private final class FakeDecisionInboxProvider: DeskDecisionInboxProviding {
    var inboxAsyncHandler: ((String?) async -> Result<DeskDecisionInboxPage, DeskDecisionInboxError>)?
    var inboxHandler: ((String?) -> Result<DeskDecisionInboxPage, DeskDecisionInboxError>)?
    var historyAsyncHandler: (() async -> Result<DeskDecisionHistoryPage, DeskDecisionInboxError>)?
    var historyHandler: (() -> Result<DeskDecisionHistoryPage, DeskDecisionInboxError>)?
    var historyResult: Result<DeskDecisionHistoryPage, DeskDecisionInboxError> = .success(DeskDecisionHistoryPage(status: .ready))
    var decideHandler: ((String, DeskDecisionAction) -> Result<DeskDecisionActionOutcome, DeskDecisionInboxError>)?
    var snapshotsHandler: ((String?) -> Result<DeskFenceSnapshotListPage, DeskDecisionInboxError>)?
    var inspectAsyncHandler: ((String, String?, String?) async -> Result<DeskFenceSnapshotInspection, DeskDecisionInboxError>)?
    var inspectHandler: ((String, String?, String?) -> Result<DeskFenceSnapshotInspection, DeskDecisionInboxError>)?
    var undoHandler: ((String, Bool, String?) -> Result<DeskFenceUndoOutcome, DeskDecisionInboxError>)?
    var listKeysAsyncHandler: ((String) async -> Result<DeskFenceJobKeysList, DeskDecisionInboxError>)?
    var listKeysHandler: ((String) -> Result<DeskFenceJobKeysList, DeskDecisionInboxError>)?
    var toggleKeyHandler: ((String, String, Bool) -> Result<DeskFenceJobKeySwitch, DeskDecisionInboxError>)?
    var onRetry: (() -> Void)?

    private(set) var recordedDecisions: [(decisionId: String, action: DeskDecisionAction)] = []
    private(set) var recordedInboxCursors: [String?] = []
    private(set) var recordedSnapshotCursors: [String?] = []
    private(set) var recordedInspectCalls: [(jobId: String, afterPath: String?, expectedHash: String?)] = []
    private(set) var recordedUndoCalls: [(jobId: String, confirm: Bool, expectedHash: String?)] = []
    private(set) var recordedKeyToggles: [(jobId: String, keyName: String, enabled: Bool)] = []
    private(set) var recordedHistoryCalls = 0
    private(set) var retryCalls = 0

    func decisionsInbox(afterCursor: String?) async -> Result<DeskDecisionInboxPage, DeskDecisionInboxError> {
        recordedInboxCursors.append(afterCursor)
        if let inboxAsyncHandler { return await inboxAsyncHandler(afterCursor) }
        if let inboxHandler { return inboxHandler(afterCursor) }
        return .success(DeskDecisionInboxPage(status: .missing, emptyMessage: DeskDecisionInboxWording.emptyPending))
    }

    func decisionsHistory() async -> Result<DeskDecisionHistoryPage, DeskDecisionInboxError> {
        recordedHistoryCalls += 1
        if let historyAsyncHandler { return await historyAsyncHandler() }
        if let historyHandler { return historyHandler() }
        return historyResult
    }

    func decide(decisionId: String, action: DeskDecisionAction) async -> Result<DeskDecisionActionOutcome, DeskDecisionInboxError> {
        recordedDecisions.append((decisionId, action))
        if let decideHandler { return decideHandler(decisionId, action) }
        let state: String
        switch action {
        case .approve: state = "approved"
        case .deny: state = "denied"
        case .deferKeepPending: state = "pending"
        case .deferWithdraw: state = "withdrawn"
        }
        return .success(DeskDecisionActionOutcome(
            decisionId: decisionId,
            decision: action.buttonTitle.lowercased(),
            action: action == .deferKeepPending ? "keep-pending" : nil,
            answer: action == .approve ? "yes" : (action == .deny ? "no" : nil),
            source: "person",
            state: state
        ))
    }

    func listSnapshots(afterCursor: String?) async -> Result<DeskFenceSnapshotListPage, DeskDecisionInboxError> {
        recordedSnapshotCursors.append(afterCursor)
        if let snapshotsHandler { return snapshotsHandler(afterCursor) }
        return .success(DeskFenceSnapshotListPage(status: .missing, emptyMessage: DeskDecisionInboxWording.emptySnapshots))
    }

    func inspectSnapshot(jobId: String,
                         afterPath: String?,
                         expectedConflictStateHash: String?) async -> Result<DeskFenceSnapshotInspection, DeskDecisionInboxError> {
        recordedInspectCalls.append((jobId, afterPath, expectedConflictStateHash))
        if let inspectAsyncHandler { return await inspectAsyncHandler(jobId, afterPath, expectedConflictStateHash) }
        if let inspectHandler { return inspectHandler(jobId, afterPath, expectedConflictStateHash) }
        return .failure(.snapshotNotFound)
    }

    func undoSnapshot(jobId: String,
                      confirmConflictOverwrite: Bool,
                      expectedConflictStateHash: String?) async -> Result<DeskFenceUndoOutcome, DeskDecisionInboxError> {
        recordedUndoCalls.append((jobId, confirmConflictOverwrite, expectedConflictStateHash))
        if let undoHandler { return undoHandler(jobId, confirmConflictOverwrite, expectedConflictStateHash) }
        return .success(DeskFenceUndoOutcome(
            jobId: jobId,
            restoredCount: 1,
            removedCount: 0,
            verifiedByteForByte: true,
            recoveredFromInterruptedUndo: false,
            undoneAt: "2026-01-10T12:10:00.000Z"
        ))
    }

    func listJobKeys(jobId: String) async -> Result<DeskFenceJobKeysList, DeskDecisionInboxError> {
        if let listKeysAsyncHandler { return await listKeysAsyncHandler(jobId) }
        if let listKeysHandler { return listKeysHandler(jobId) }
        return .success(DeskFenceJobKeysList(jobId: jobId, keys: []))
    }

    func toggleJobKey(jobId: String, keyName: String, enabled: Bool) async -> Result<DeskFenceJobKeySwitch, DeskDecisionInboxError> {
        recordedKeyToggles.append((jobId, keyName, enabled))
        if let toggleKeyHandler { return toggleKeyHandler(jobId, keyName, enabled) }
        return .success(DeskFenceJobKeySwitch(keyName: keyName, enabled: enabled))
    }

    func retryConnection() async {
        retryCalls += 1
        onRetry?()
    }
}

private func makeCard(_ index: Int,
                      fenceKind: DeskDecisionFenceKind = .upload,
                      target: String? = nil,
                      description: String? = nil) -> DeskDecisionCard {
    let id = String(format: "dec-%04d", index)
    return DeskDecisionCard(
        decisionId: id,
        actionId: "act-\(id)",
        kind: "send",
        fenceKind: fenceKind,
        actionTarget: target ?? "POST mock-upload.example.invalid:18443/v1/item-\(index)",
        digest: String(repeating: "a", count: 64),
        description: description ?? "Send invented item \(index)",
        askedAt: String(format: "2026-01-10T12:%02d:%02d.000Z", index / 60, index % 60),
        expiresAt: "2026-01-10T13:00:00.000Z",
        state: "pending"
    )
}

private func makeSnapshot(_ index: Int, status: String = "completed") -> DeskFenceSnapshot {
    DeskFenceSnapshot(
        jobId: String(format: "job-%04d", index),
        workDir: "/INVENTED_ROOT/project-\(index)",
        createdAt: String(format: "2026-01-10T10:%02d:%02d.000Z", index / 60, index % 60),
        expiresAt: "2026-02-09T10:00:00.000Z",
        status: status,
        cloneMethod: "apfs-clone",
        backupExcluded: true,
        fileCount: 12
    )
}

@Suite("DeskDecisionInbox: graphical cards, non-repeat keyboard batch triage, keyset paging, Undo review, and failure states")
@MainActor
struct DeskDecisionInboxTests {

    @Test("Graphical choice card displays authoritative actionTarget, unfenced-override warning, and safe default focus")
    func graphicalCardTargetsAndSafeDefaults() async {
        let provider = FakeDecisionInboxProvider()
        let uploadCard = makeCard(
            1,
            fenceKind: .upload,
            target: "POST actual-upload.example.invalid:18443/v1/artifact [job:invented-1]",
            description: "Send report to safe-alias.invalid"
        )
        let overrideCard = makeCard(
            2,
            fenceKind: .unfencedOverride,
            target: "invented-override-1, claude in /INVENTED_ROOT/invented-work",
            description: "Turn off safety fence for one job"
        )
        provider.inboxHandler = { _ in
            .success(DeskDecisionInboxPage(status: .ready, pending: [uploadCard, overrideCard]))
        }

        let controller = DeskDecisionInboxWindowController(provider: provider)
        await controller.model.refresh()

        // Card 1: authoritative target (including port) is displayed prominently, never only the alias note
        #expect(controller.inspector.cardBox.isHidden == false)
        #expect(controller.inspector.targetValueLabel.stringValue == "POST actual-upload.example.invalid:18443/v1/artifact [job:invented-1]")
        #expect(controller.inspector.kindBadgeLabel.stringValue == "Upload Request (Single-Use)")
        #expect(controller.model.focusedChoice == .approve)

        // Move to card 2 (unfenced-override): shows full path, explicit one-time risk warning, and defaults keyboard focus to Deny
        controller.handleKeyDown(keyCode: 125, isARepeat: false, charactersIgnoringModifiers: nil)
        #expect(controller.model.selectedDecisionId == overrideCard.decisionId)
        #expect(controller.inspector.targetValueLabel.stringValue == "invented-override-1, claude in /INVENTED_ROOT/invented-work")
        #expect(controller.inspector.riskCalloutLabel.isHidden == false)
        #expect(controller.inspector.riskCalloutLabel.stringValue.contains("one job only"))
        #expect(controller.model.focusedChoice == .deny)
    }

    @Test("Requirement #14a: Holding confirmation key across card transition never records a second approval")
    func keyRepeatAndHeldKeyNeverApproveSecondCard() async {
        let provider = FakeDecisionInboxProvider()
        let card1 = makeCard(1)
        let card2 = makeCard(2)
        let card3 = makeCard(3)
        provider.inboxHandler = { _ in
            .success(DeskDecisionInboxPage(status: .ready, pending: [card1, card2, card3]))
        }

        let controller = DeskDecisionInboxWindowController(provider: provider)
        await controller.model.refresh()
        #expect(controller.model.selectedDecisionId == card1.decisionId)

        // 1. Fresh non-repeat Return approves card 1.
        let consumed1 = controller.handleKeyDown(keyCode: 36, isARepeat: false, charactersIgnoringModifiers: "\r")
        #expect(consumed1 == true)
        await Task.yield()
        await Task.yield()

        #expect(provider.recordedDecisions.count == 1)
        #expect(provider.recordedDecisions[0].decisionId == card1.decisionId)
        #expect(provider.recordedDecisions[0].action == .approve)
        #expect(controller.model.selectedDecisionId == card2.decisionId)

        // 2. OS key-repeat events while Return stays held across the transition to card 2 MUST be ignored.
        for _ in 0..<5 {
            let suppressed = controller.handleKeyDown(keyCode: 36, isARepeat: true, charactersIgnoringModifiers: "\r")
            #expect(suppressed == true)
        }
        // Even a duplicate non-repeat keyDown for the same keyCode without an intervening keyUp is blocked.
        let blockedDuplicate = controller.handleKeyDown(keyCode: 36, isARepeat: false, charactersIgnoringModifiers: "\r")
        #expect(blockedDuplicate == true)
        await Task.yield()
        #expect(provider.recordedDecisions.count == 1)
        #expect(controller.model.selectedDecisionId == card2.decisionId)

        // 3. Releasing Return (keyUp) and pressing a fresh non-repeat 'D' denies card 2.
        controller.handleKeyUp(keyCode: 36)
        let consumed2 = controller.handleKeyDown(keyCode: 2, isARepeat: false, charactersIgnoringModifiers: "d")
        #expect(consumed2 == true)
        await Task.yield()
        await Task.yield()

        #expect(provider.recordedDecisions.count == 2)
        #expect(provider.recordedDecisions[1].decisionId == card2.decisionId)
        #expect(provider.recordedDecisions[1].action == .deny)
        #expect(controller.model.selectedDecisionId == card3.decisionId)

        // 4. Command/Option modified chords are NOT intercepted as Approve (standard macOS shortcuts stay untouched).
        let cmdA = controller.handleKeyDown(keyCode: 0, isARepeat: false, charactersIgnoringModifiers: "a", hasDisallowedModifier: true)
        #expect(cmdA == false)
        await Task.yield()
        #expect(provider.recordedDecisions.count == 2)

        // 5. Spacebar (keyCode 49) obeys the same single non-repeat physical keypress guard (never bypasses via NSButton repeat).
        let spaceFirst = controller.handleKeyDown(keyCode: 49, isARepeat: false, charactersIgnoringModifiers: " ")
        #expect(spaceFirst == true)
        await Task.yield()
        await Task.yield()
        #expect(provider.recordedDecisions.count == 3)
        // Repeating Spacebar while held is suppressed cleanly.
        let spaceRepeat = controller.handleKeyDown(keyCode: 49, isARepeat: true, charactersIgnoringModifiers: " ")
        #expect(spaceRepeat == true)
        #expect(provider.recordedDecisions.count == 3)
        controller.handleKeyUp(keyCode: 49)
    }

    @Test("Requirement #14b: Keyset cursor paging reaches decision card 201+ on an unchanged queue")
    func keysetCursorReachesCard201Unchanged() async {
        let provider = FakeDecisionInboxProvider()
        let allCards = (1...205).map { makeCard($0) }
        provider.inboxHandler = { cursor in
            let filtered = cursor.map { c in allCards.filter { $0.decisionId > c } } ?? allCards
            let slice = Array(filtered.prefix(200))
            let truncated = filtered.count > 200
            return .success(DeskDecisionInboxPage(
                status: .ready,
                pending: slice,
                truncated: truncated,
                nextCursor: truncated ? slice.last?.decisionId : nil
            ))
        }

        let model = DeskDecisionInboxModel(provider: provider)
        await model.refresh()
        #expect(model.pendingCards.count == 200)
        await model.loadMoreDecisions()
        #expect(model.pendingCards.count == 205)
        #expect(model.pendingTruncated == false)
        #expect(model.pendingCards.contains { $0.decisionId == "dec-0201" })
        #expect(model.pendingCards.last?.decisionId == "dec-0205")
    }

    @Test("Requirement #14b: Keyset cursor paging reaches decision card 201+ even after an earlier card expires")
    func keysetCursorReachesCard201AfterEarlierExpiry() async {
        let provider = FakeDecisionInboxProvider()
        var allCards = (1...205).map { makeCard($0) }

        provider.inboxHandler = { cursor in
            let filtered: [DeskDecisionCard]
            if let cursor {
                // Cursor encodes the last returned decisionId (e.g. "dec-0200")
                filtered = allCards.filter { $0.decisionId > cursor }
            } else {
                filtered = allCards
            }
            let slice = Array(filtered.prefix(200))
            let truncated = filtered.count > 200
            let nextCursor = truncated ? slice.last?.decisionId : nil
            return .success(DeskDecisionInboxPage(
                status: .ready,
                pending: slice,
                truncated: truncated,
                nextCursor: nextCursor
            ))
        }

        let model = DeskDecisionInboxModel(provider: provider)
        await model.refresh()
        #expect(model.pendingCards.count == 200)
        #expect(model.pendingTruncated == true)
        #expect(model.pendingNextCursor == "dec-0200")
        #expect(model.canLoadMoreDecisions == true)

        // Simulate card #10 expiring before the owner clicks Load More Decisions!
        allCards.removeAll { $0.decisionId == "dec-0010" }

        await model.loadMoreDecisions()
        #expect(provider.recordedInboxCursors == [nil, "dec-0200"])
        #expect(model.pendingCards.count == 205)
        #expect(model.pendingTruncated == false)
        #expect(model.pendingCards.contains { $0.decisionId == "dec-0201" })
        #expect(model.pendingCards.last?.decisionId == "dec-0205")
    }

    @Test("Requirement #14b: Keyset cursor paging reaches oldest retained snapshot out of 201+ jobs")
    func keysetCursorReachesSnapshot201Plus() async {
        let provider = FakeDecisionInboxProvider()
        // Newest-first list (job-0205 down to job-0001)
        let allSnapshots = (1...205).reversed().map { makeSnapshot($0) }

        provider.snapshotsHandler = { cursor in
            let filtered: [DeskFenceSnapshot]
            if let cursor {
                filtered = allSnapshots.filter { $0.jobId < cursor }
            } else {
                filtered = allSnapshots
            }
            let slice = Array(filtered.prefix(200))
            let truncated = filtered.count > 200
            let nextCursor = truncated ? slice.last?.jobId : nil
            return .success(DeskFenceSnapshotListPage(
                status: .ready,
                snapshots: slice,
                truncated: truncated,
                nextCursor: nextCursor
            ))
        }

        let model = DeskDecisionInboxModel(provider: provider)
        await model.refresh()
        #expect(model.snapshots.count == 200)
        #expect(model.snapshotsTruncated == true)
        #expect(model.snapshotsNextCursor == "job-0006")
        #expect(model.canLoadMoreSnapshots == true)

        await model.loadMoreSnapshots()
        #expect(provider.recordedSnapshotCursors == [nil, "job-0006"])
        #expect(model.snapshots.count == 205)
        #expect(model.snapshotsTruncated == false)
        #expect(model.snapshots.last?.jobId == "job-0001")
    }

    @Test("Requirements #1 & #17: Truncated Undo disables Confirm until >100 files are paged, and stale conflictStateHash pauses Undo")
    func undoReviewPagingPast100AndStaleConflictRefusal() async {
        let provider = FakeDecisionInboxProvider()
        let snap = makeSnapshot(1, status: "completed")
        provider.snapshotsHandler = { _ in
            .success(DeskFenceSnapshotListPage(status: .ready, snapshots: [snap]))
        }

        let hashV1 = String(repeating: "1", count: 64)
        let hashV2 = String(repeating: "2", count: 64)
        let page1Files = (1...100).map { DeskFenceFileChange(path: String(format: "file-%03d.txt", $0), change: "modified") }
        let page2Files = (101...105).map { DeskFenceFileChange(path: String(format: "file-%03d.txt", $0), change: "modified") }
        let ownerConflict = DeskFenceFileChange(path: "file-104.txt", change: "modified")

        provider.inspectHandler = { jobId, afterPath, expectedHash in
            if afterPath == nil {
                return .success(DeskFenceSnapshotInspection(
                    jobId: jobId,
                    status: "completed",
                    isActive: false,
                    jobInterrupted: false,
                    undoInterrupted: false,
                    hasConflicts: true,
                    conflictStateHash: hashV1,
                    conflicts: [],
                    changesToRevert: page1Files,
                    changesToRevertCount: 105,
                    warning: "1 file changed after the job ended.",
                    truncated: true,
                    nextAfterPath: "file-100.txt"
                ))
            }
            #expect(afterPath == "file-100.txt")
            #expect(expectedHash == hashV1)
            return .success(DeskFenceSnapshotInspection(
                jobId: jobId,
                status: "completed",
                isActive: false,
                jobInterrupted: false,
                undoInterrupted: false,
                hasConflicts: true,
                conflictStateHash: hashV1,
                conflicts: [ownerConflict],
                changesToRevert: page2Files,
                changesToRevertCount: 105,
                warning: "1 file changed after the job ended (file-104.txt).",
                truncated: false,
                nextAfterPath: nil
            ))
        }

        var undoAttempt = 0
        provider.undoHandler = { jobId, confirm, expectedHash in
            undoAttempt += 1
            if undoAttempt == 1 {
                // Simulate an editor save landing while the review sheet was open!
                return .failure(.undoConflict(DeskFenceUndoConflict(
                    jobId: jobId,
                    conflictStateHash: hashV2,
                    conflictStateChanged: true,
                    conflicts: [ownerConflict, DeskFenceFileChange(path: "file-105.txt", change: "modified")],
                    warning: "file-105.txt changed while you were reviewing Undo.",
                    truncated: false
                )))
            }
            #expect(confirm == true)
            #expect(expectedHash == hashV2)
            return .success(DeskFenceUndoOutcome(
                jobId: jobId,
                restoredCount: 105,
                removedCount: 0,
                verifiedByteForByte: true,
                recoveredFromInterruptedUndo: false,
                undoneAt: "2026-01-10T12:15:00.000Z"
            ))
        }

        let controller = DeskDecisionInboxWindowController(provider: provider)
        await controller.model.refresh()
        controller.model.selectTab(.undo)

        // 1. Inspect page 1 (truncated: true) -> Confirm Undo AND conflict checkbox MUST be disabled until remaining files are loaded.
        await controller.model.inspectSelectedSnapshot()
        #expect(controller.model.activeUndoReview?.truncated == true)
        #expect(controller.model.canConfirmUndo == false)
        #expect(controller.model.canAcknowledgeUndoConflict == false)
        #expect(controller.inspector.confirmUndoButton.isEnabled == false)
        #expect(controller.inspector.conflictCheckbox.isEnabled == false)
        #expect(controller.inspector.loadMoreFilesButton.isHidden == false)
        // Attempting to check conflict acknowledgement while truncated is refused.
        controller.model.setConflictOverwriteAcknowledged(true)
        #expect(controller.model.conflictOverwriteAcknowledged == false)

        // 2. Load page 2 -> reaches file-104.txt owner conflict; Confirm stays disabled until checkbox acknowledged.
        await controller.model.loadMoreUndoFiles()
        #expect(controller.model.activeUndoReview?.truncated == false)
        #expect(controller.model.activeUndoReview?.changesToRevert.count == 105)
        #expect(controller.model.activeUndoReview?.conflicts == [ownerConflict])
        #expect(controller.model.canConfirmUndo == false)

        // 3. Acknowledge conflict -> attempt 1 hits stale conflictStateChanged -> resets checkbox & refuses overwrite!
        controller.model.setConflictOverwriteAcknowledged(true)
        #expect(controller.model.canConfirmUndo == true)
        await controller.model.confirmActiveUndo()

        #expect(controller.model.conflictOverwriteAcknowledged == false)
        #expect(controller.model.canConfirmUndo == false)
        #expect(controller.model.activeUndoReview?.conflictStateHash == hashV2)
        #expect(controller.model.undoReviewStaleConflictNotice == DeskDecisionInboxWording.staleConflictBanner)
        #expect(controller.model.snapshots.first?.status == "completed")

        // 4. Re-acknowledge updated conflictStateHash (hashV2) -> Undo succeeds cleanly!
        controller.model.setConflictOverwriteAcknowledged(true)
        await controller.model.confirmActiveUndo()
        #expect(controller.model.activeUndoReview == nil)
        #expect(controller.model.snapshots.first?.status == "undone")
        #expect(controller.model.statusBanner?.contains("Verified byte-for-byte.") == true)
    }

    @Test("Active job disables Undo; interrupted job requires explicit conflict confirmation")
    func activeAndInterruptedJobUndoGuards() async {
        let provider = FakeDecisionInboxProvider()
        let activeSnap = makeSnapshot(1, status: "active")
        let interruptedSnap = makeSnapshot(2, status: "interrupted")
        provider.snapshotsHandler = { _ in
            .success(DeskFenceSnapshotListPage(status: .ready, snapshots: [activeSnap, interruptedSnap]))
        }
        provider.inspectHandler = { jobId, _, _ in
            if jobId == activeSnap.jobId {
                return .success(DeskFenceSnapshotInspection(
                    jobId: jobId,
                    status: "active",
                    isActive: true,
                    conflictStateHash: String(repeating: "a", count: 64)
                ))
            }
            return .success(DeskFenceSnapshotInspection(
                jobId: jobId,
                status: "interrupted",
                isActive: false,
                jobInterrupted: true,
                hasConflicts: false,
                conflictStateHash: String(repeating: "b", count: 64),
                warning: "This job was interrupted before it finished."
            ))
        }

        let controller = DeskDecisionInboxWindowController(provider: provider)
        await controller.model.refresh()
        controller.model.selectTab(.undo)

        // Active job cannot be undone
        #expect(controller.inspector.reviewUndoButton.isEnabled == false)
        await controller.model.inspectSelectedSnapshot()
        #expect(controller.model.canConfirmUndo == false)

        // Interrupted job requires explicit confirmation even with empty conflicts array
        controller.model.selectSnapshot(jobId: interruptedSnap.jobId)
        await controller.model.inspectSelectedSnapshot()
        #expect(controller.model.activeUndoReview?.requiresConflictConfirmation == true)
        #expect(controller.model.canConfirmUndo == false)
        controller.model.setConflictOverwriteAcknowledged(true)
        #expect(controller.model.canConfirmUndo == true)
    }

    @Test("Per-job key-name switches render names only and immediately call toggleJobKey")
    func perJobKeySwitches() async {
        let provider = FakeDecisionInboxProvider()
        let snap = makeSnapshot(1, status: "active")
        provider.snapshotsHandler = { _ in
            .success(DeskFenceSnapshotListPage(status: .ready, snapshots: [snap]))
        }
        provider.listKeysHandler = { jobId in
            .success(DeskFenceJobKeysList(jobId: jobId, keys: [
                DeskFenceJobKeySwitch(keyName: "provider_primary_key", enabled: true),
                DeskFenceJobKeySwitch(keyName: "provider_secondary_key", enabled: false),
            ]))
        }

        let controller = DeskDecisionInboxWindowController(provider: provider)
        await controller.model.refresh()
        controller.model.selectTab(.keys)

        #expect(controller.inspector.keySwitchesByName["provider_primary_key"]?.state == .on)
        #expect(controller.inspector.keySwitchesByName["provider_secondary_key"]?.state == .off)

        await controller.model.toggleJobKey(keyName: "provider_primary_key", enabled: false)
        #expect(provider.recordedKeyToggles.count == 1)
        #expect(provider.recordedKeyToggles[0].keyName == "provider_primary_key")
        #expect(provider.recordedKeyToggles[0].enabled == false)
        #expect(controller.inspector.keySwitchesByName["provider_primary_key"]?.state == .off)
    }

    @Test("Every 'When It Goes Wrong' state disables writes, offers plain-English notice + Retry, recovers, and stays closable")
    func allWhenItGoesWrongStatesAndClosability() async {
        let blockingCases: [(DeskDecisionInboxError, String, Bool)] = [
            (.notSetUp, "Not set up yet", false),
            (.engineNotConnected, "Engine is not connected", true),
            (.engineStopped, "Engine stopped", true),
            (.versionMismatch(expected: 3, seen: 2), "expected v3, saw v2", true),
            (.decisionsBusy, "Another approval action is running", true),
            (.decisionsUnreadable, "approval ledger could not be opened safely", true),
            (.snapshotsUnreadable, "Undo snapshots folder could not be opened safely", true),
        ]

        for (errorCase, expectedSubstring, expectsRetry) in blockingCases {
            let provider = FakeDecisionInboxProvider()
            var failNow = true
            provider.inboxHandler = { _ in
                if failNow { return .failure(errorCase) }
                return .success(DeskDecisionInboxPage(status: .ready, pending: [makeCard(1)]))
            }
            provider.onRetry = { failNow = false }

            let controller = DeskDecisionInboxWindowController(provider: provider)
            await controller.model.refresh()

            #expect(controller.model.writesDisabledByError == true, "writes must be disabled for \(errorCase)")
            #expect(controller.model.canDecideSelectedCard == false)
            #expect(controller.model.canConfirmUndo == false)
            #expect(controller.model.canToggleKeys == false)
            #expect(controller.model.showsRetryButton == expectsRetry, "retry visibility mismatch for \(errorCase)")
            #expect(controller.model.topNoticeText?.contains(expectedSubstring) == true, "missing wording for \(errorCase)")
            #expect(controller.window?.styleMask.contains(.closable) == true)

            if expectsRetry {
                await controller.model.retry()
                #expect(provider.retryCalls == 1)
                #expect(controller.model.writesDisabledByError == false)
                #expect(controller.model.pendingCards.count == 1)
            }

            // Always closable cleanly in every state
            controller.shutDown()
        }

        // .couldNotAnswer shows Retry and clears any previous blockingError
        let retryProvider = FakeDecisionInboxProvider()
        var phase = 0
        retryProvider.inboxHandler = { _ in
            if phase == 0 { return .failure(.engineStopped) }
            if phase == 1 { return .failure(.couldNotAnswer) }
            return .success(DeskDecisionInboxPage(status: .ready, pending: [makeCard(1)]))
        }
        let retryController = DeskDecisionInboxWindowController(provider: retryProvider)
        await retryController.model.refresh()
        #expect(retryController.model.blockingError == .engineStopped)
        phase = 1
        await retryController.model.refresh()
        #expect(retryController.model.blockingError == nil)
        #expect(retryController.model.showsRetryButton == true)
        #expect(retryController.retryButton.isHidden == false)
        phase = 2
        await retryController.model.retry()
        #expect(retryController.model.showsRetryButton == false)
        #expect(retryController.model.pendingCards.count == 1)
        retryController.shutDown()
    }

    @Test("Regressions: switching/cancelling mid-inspect never bricks Undo, stale conflict preserves truncation, post-undo review works, and job-key switches stay isolated")
    func concurrencyAndEdgeCaseRegressions() async {
        // 1. Switching snapshots mid-inspect resets isInspectingUndo (P1-1), and undone snapshots remain reviewable (P1-4)
        let provider = FakeDecisionInboxProvider()
        let snap1 = makeSnapshot(1, status: "undone")
        let snap2 = makeSnapshot(2, status: "completed")
        provider.snapshotsHandler = { _ in
            .success(DeskFenceSnapshotListPage(status: .ready, snapshots: [snap1, snap2]))
        }
        var releaseFirstInspect: CheckedContinuation<Void, Never>?
        provider.inspectAsyncHandler = { jobId, _, _ in
            if jobId == snap1.jobId {
                await withCheckedContinuation { cont in releaseFirstInspect = cont }
            }
            return .success(DeskFenceSnapshotInspection(
                jobId: jobId,
                status: "completed",
                conflictStateHash: String(repeating: "a", count: 64)
            ))
        }

        let controller = DeskDecisionInboxWindowController(provider: provider)
        await controller.model.refresh()
        controller.model.selectTab(.undo)

        // Post-undo snapshot keeps Review Undo enabled (for post-undo edit conflict flow)
        #expect(controller.inspector.reviewUndoButton.isEnabled == true)

        let inspectTask = Task { await controller.model.inspectSelectedSnapshot() }
        await Task.yield()
        #expect(controller.model.isInspectingUndo == true)
        // Switch to snap2 while snap1 inspect is still in flight -> isInspectingUndo resets immediately!
        controller.model.selectSnapshot(jobId: snap2.jobId)
        #expect(controller.model.isInspectingUndo == false)
        #expect(controller.model.canReviewSelectedSnapshot == true)
        releaseFirstInspect?.resume()
        await inspectTask.value
        #expect(controller.model.activeUndoReview == nil)

        // 2. Refresh while loadMoreDecisions is in flight resets isLoadingMoreDecisions (P1-1)
        var releasePage2: CheckedContinuation<Void, Never>?
        provider.inboxAsyncHandler = { cursor in
            if cursor != nil {
                await withCheckedContinuation { cont in releasePage2 = cont }
            }
            return .success(DeskDecisionInboxPage(
                status: .ready,
                pending: [makeCard(1)],
                truncated: true,
                nextCursor: "dec-0001"
            ))
        }
        await controller.model.refresh()
        let loadMoreTask = Task { await controller.model.loadMoreDecisions() }
        await Task.yield()
        #expect(controller.model.isLoadingMoreDecisions == true)
        await controller.model.refresh()
        #expect(controller.model.isLoadingMoreDecisions == false)
        #expect(controller.model.canLoadMoreDecisions == true)
        releasePage2?.resume()
        await loadMoreTask.value

        // 3. Stale undoConflict(truncated: false) on a truncated >100-file review preserves truncated == true (P1-2)
        let hash1 = String(repeating: "1", count: 64)
        let hash2 = String(repeating: "2", count: 64)
        provider.inspectAsyncHandler = nil
        provider.inspectHandler = { jobId, afterPath, _ in
            if afterPath == nil {
                return .success(DeskFenceSnapshotInspection(
                    jobId: jobId,
                    status: "completed",
                    hasConflicts: false,
                    conflictStateHash: hash1,
                    changesToRevert: [DeskFenceFileChange(path: "file-001.txt", change: "modified")],
                    changesToRevertCount: 150,
                    truncated: true,
                    nextAfterPath: "file-100.txt"
                ))
            }
            // Editor modified 1 file mid-paging; conflict reply itself is non-truncated (1 conflict)
            return .failure(.undoConflict(DeskFenceUndoConflict(
                jobId: jobId,
                conflictStateHash: hash2,
                conflictStateChanged: true,
                conflicts: [DeskFenceFileChange(path: "file-120.txt", change: "modified")],
                warning: "file-120.txt changed.",
                truncated: false
            )))
        }
        await controller.model.inspectSelectedSnapshot()
        await controller.model.loadMoreUndoFiles()
        #expect(controller.model.activeUndoReview?.truncated == true)
        #expect(controller.model.activeUndoReview?.nextAfterPath == nil)
        #expect(controller.model.canConfirmUndo == false)
        #expect(controller.inspector.loadMoreFilesButton.isHidden == true)
        #expect(controller.inspector.reviewUndoButton.isHidden == false)
        #expect(controller.inspector.reviewUndoButton.title == "Reload Changed Files")

        // 4. Refresh when selected snapshot disappears clears activeUndoReview (P1-3)
        provider.snapshotsHandler = { _ in
            .success(DeskFenceSnapshotListPage(status: .ready, snapshots: [makeSnapshot(99, status: "completed")]))
        }
        await controller.model.refresh()
        #expect(controller.model.selectedSnapshotJobId == "job-0099")
        #expect(controller.model.activeUndoReview == nil)

        // 5. loadJobKeys clears old job's switches immediately and drops stale responses (P2-8)
        var releaseJob1Keys: CheckedContinuation<Void, Never>?
        provider.listKeysAsyncHandler = { jobId in
            if jobId == "job-0001" {
                await withCheckedContinuation { cont in releaseJob1Keys = cont }
                return .success(DeskFenceJobKeysList(jobId: jobId, keys: [DeskFenceJobKeySwitch(keyName: "old_key", enabled: true)]))
            }
            return .success(DeskFenceJobKeysList(jobId: jobId, keys: [DeskFenceJobKeySwitch(keyName: "new_key", enabled: false)]))
        }
        let k1Task = Task { await controller.model.loadJobKeys(jobId: "job-0001") }
        await Task.yield()
        await controller.model.loadJobKeys(jobId: "job-0002")
        releaseJob1Keys?.resume()
        await k1Task.value
        #expect(controller.model.selectedKeysJobId == "job-0002")
        #expect(controller.model.jobKeySwitches.map(\.keyName) == ["new_key"])
        controller.shutDown()
    }

    @Test("Requirement #18 authority boundary: DeskHostProtocol exposes zero decision, Undo, key-toggle, or override operations")
    func deskHostProtocolAuthorityBoundary() throws {
        let forbiddenTokens = [
            "decisions.", "fence.", "approve", "decide", "claim",
            "override", "unfenced", "snapshot", "undo", "keys.toggle", "key_toggle",
        ]
        let allOps = Set(
            HostOperation.allCases.map(\.rawValue)
                + HostOperation.advertised.map(\.rawValue)
                + HostOperation.participantAdvertised.map(\.rawValue)
        )
        #expect(!allOps.isEmpty)
        for op in allOps {
            let lower = op.lowercased()
            for token in forbiddenTokens {
                #expect(!lower.contains(token), "DeskHostProtocol must never expose \(op)")
            }
        }
        let reqId = UUID().uuidString.lowercased()
        for op in [
            "decisions.decide", "decisions.claim", "decisions.finish", "decisions.ask",
            "fence.snapshots.create", "fence.snapshots.inspect", "fence.snapshots.undo",
            "fence.snapshots.prune", "fence.keys.toggle", "fence.unfenced-override",
        ] {
            let data = try JSONSerialization.data(withJSONObject: [
                "v": DeskHost.protocolVersion,
                "requestId": reqId,
                "connectionId": "invented-conn-1",
                "generation": 1,
                "operation": op,
                "payload": [:] as [String: Any],
            ])
            do {
                _ = try HostRequest.decode(data, acceptsParticipant: true)
                Issue.record("DeskHostProtocol accepted forbidden human-only operation \(op)")
            } catch let rejection as HostRequestRejection {
                #expect(rejection.refusal == .unknownOperation)
            }
        }
    }

    @Test("Native keyboard focus takes precedence on Space/Return: Deny focused records Deny, Refresh focused is never hijacked, and single-key 'a' cannot approve unfenced overrides")
    func nativeKeyboardFocusRespectsTabTargetAndOverrideGuard() async {
        let provider = FakeDecisionInboxProvider()
        let ordinaryCard = makeCard(1, fenceKind: .upload)
        let overrideCard = makeCard(2, fenceKind: .unfencedOverride, target: "job-ov, claude in /INVENTED_ROOT/work")
        provider.inboxHandler = { _ in
            .success(DeskDecisionInboxPage(status: .ready, pending: [ordinaryCard, overrideCard]))
        }
        provider.decideHandler = { id, action in
            .success(DeskDecisionActionOutcome(
                decisionId: id,
                decision: action == .approve ? "approve" : "deny",
                state: action == .approve ? "approved" : "denied"
            ))
        }

        let controller = DeskDecisionInboxWindowController(provider: provider)
        await controller.model.refresh()
        #expect(controller.model.selectedDecisionId == "dec-0001")
        #expect(controller.model.focusedChoice == .approve)

        // 1. User Tabs to Refresh button while "▸" marker is on Approve and presses Space:
        //    handleKeyDown MUST return false (do NOT hijack Space into approving the card!).
        let win = controller.window!
        #expect(win.makeFirstResponder(controller.refreshButton))
        let consumedOnRefresh = controller.handleKeyDown(keyCode: 49, isARepeat: false, charactersIgnoringModifiers: " ")
        controller.handleKeyUp(keyCode: 49)
        #expect(consumedOnRefresh == false)
        await Task.yield()
        #expect(provider.recordedDecisions.isEmpty)

        // 2. User Tabs to Deny button while "▸" marker is still on Approve and presses Space:
        //    MUST synchronize and record .deny (NEVER .approve!).
        #expect(win.makeFirstResponder(controller.inspector.denyButton))
        let consumedOnDeny = controller.handleKeyDown(keyCode: 49, isARepeat: false, charactersIgnoringModifiers: " ")
        controller.handleKeyUp(keyCode: 49)
        #expect(consumedOnDeny == true)
        for _ in 0..<20 where provider.recordedDecisions.isEmpty {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(provider.recordedDecisions.count == 1)
        #expect(provider.recordedDecisions[0].decisionId == "dec-0001")
        #expect(provider.recordedDecisions[0].action == .deny)

        // 3. Now on unfenced-override card (dec-0002): single-key "a" MUST NOT approve it.
        #expect(controller.model.selectedDecisionId == "dec-0002")
        #expect(controller.model.focusedChoice == .deny)
        let consumedA = controller.handleKeyDown(keyCode: 0, isARepeat: false, charactersIgnoringModifiers: "a")
        controller.handleKeyUp(keyCode: 0)
        #expect(consumedA == true)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(provider.recordedDecisions.count == 1, "single-key 'a' must never approve an unfenced-override card")

        // 4. When listTable (an NSControl) has keyboard focus (normal after clicking a card row),
        //    Return MUST still confirm the marked choice (.deny on unfenced-override card dec-0002).
        #expect(win.makeFirstResponder(controller.listTable))
        let consumedOnList = controller.handleKeyDown(keyCode: 36, isARepeat: false, charactersIgnoringModifiers: "\r")
        controller.handleKeyUp(keyCode: 36)
        #expect(consumedOnList == true)
        for _ in 0..<20 where provider.recordedDecisions.count < 2 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(provider.recordedDecisions.count == 2)
        #expect(provider.recordedDecisions[1].decisionId == "dec-0002")
        #expect(provider.recordedDecisions[1].action == .deny)

        controller.shutDown()
    }

    @Test("F3 regression: approving an ordinary card with native focus on Approve moves focus to Deny on the next unfenced-override card so a second Space records Deny")
    func approveAdvanceSyncsNativeFocusToDenyOnOverrideCard() async {
        let provider = FakeDecisionInboxProvider()
        let ordinaryCard = makeCard(1, fenceKind: .upload)
        let overrideCard = makeCard(2, fenceKind: .unfencedOverride, target: "job-ov, claude in /INVENTED_ROOT/work")
        provider.inboxHandler = { _ in
            .success(DeskDecisionInboxPage(status: .ready, pending: [ordinaryCard, overrideCard]))
        }
        provider.decideHandler = { id, action in
            .success(DeskDecisionActionOutcome(
                decisionId: id,
                decision: action == .approve ? "approve" : "deny",
                state: action == .approve ? "approved" : "denied"
            ))
        }

        let controller = DeskDecisionInboxWindowController(provider: provider)
        await controller.model.refresh()
        #expect(controller.model.selectedDecisionId == "dec-0001")

        // 1. User Tabs to Approve on ordinary card dec-0001 and presses Space.
        let win = controller.window!
        #expect(win.makeFirstResponder(controller.inspector.approveButton))
        let firstSpace = controller.handleKeyDown(keyCode: 49, isARepeat: false, charactersIgnoringModifiers: " ")
        controller.handleKeyUp(keyCode: 49)
        #expect(firstSpace == true)
        for _ in 0..<40 where controller.model.selectedDecisionId != "dec-0002" {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(provider.recordedDecisions.count == 1)
        #expect(provider.recordedDecisions[0].decisionId == "dec-0001")
        #expect(provider.recordedDecisions[0].action == .approve)

        // 2. Card advances to unfenced-override dec-0002: marker AND native focus MUST NOT stay on Approve!
        #expect(controller.model.selectedDecisionId == "dec-0002")
        #expect(controller.model.focusedChoice == .deny)
        #expect(win.firstResponder !== controller.inspector.approveButton)

        // 3. Pressing Space again MUST record .deny on dec-0002 (never .approve!).
        let secondSpace = controller.handleKeyDown(keyCode: 49, isARepeat: false, charactersIgnoringModifiers: " ")
        controller.handleKeyUp(keyCode: 49)
        #expect(secondSpace == true)
        for _ in 0..<40 where provider.recordedDecisions.count < 2 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(provider.recordedDecisions.count == 2)
        #expect(provider.recordedDecisions[1].decisionId == "dec-0002")
        #expect(provider.recordedDecisions[1].action == .deny)

        controller.shutDown()
    }

    @Test("Answering a card auto-refreshes History with source: person without clicking Refresh")
    func answeringCardAutoRefreshesHistoryWithoutManualRefresh() async {
        let provider = FakeDecisionInboxProvider()
        let card = makeCard(1, fenceKind: .extraFolder)
        var entries: [DeskDecisionHistoryEntry] = [
            DeskDecisionHistoryEntry(seq: 1, type: "asked", decisionId: "dec-0001", actionId: card.actionId, kind: "file", description: card.description, at: "2026-12-09T08:00:00Z"),
        ]
        provider.inboxHandler = { _ in
            .success(DeskDecisionInboxPage(status: .ready, pending: [card]))
        }
        provider.historyHandler = {
            .success(DeskDecisionHistoryPage(status: .ready, entries: entries))
        }
        provider.decideHandler = { id, action in
            entries.append(DeskDecisionHistoryEntry(
                seq: 2,
                type: "answered",
                decisionId: id,
                answer: action == .approve ? "yes" : "no",
                source: "person",
                at: "2026-12-09T08:01:00Z"
            ))
            return .success(DeskDecisionActionOutcome(decisionId: id, decision: "approve", state: "approved"))
        }

        let model = DeskDecisionInboxModel(provider: provider)
        await model.refresh()
        #expect(model.historyEntries.count == 1)

        await model.decideSelected(action: .approve)
        #expect(model.pendingCards.isEmpty)
        #expect(model.historyEntries.count == 2)
        #expect(model.historyEntries[1].type == "answered")
        #expect(model.historyEntries[1].decisionId == "dec-0001")
        #expect(model.historyEntries[1].source == "person")
    }

    @Test("Switching to the History tab auto-refreshes newly recorded entries and drops stale responses")
    func switchingToHistoryTabAutoRefreshesAndDropsStaleResponses() async {
        let provider = FakeDecisionInboxProvider()
        var entries: [DeskDecisionHistoryEntry] = [
            DeskDecisionHistoryEntry(seq: 1, type: "asked", decisionId: "dec-0001", at: "2026-12-09T08:00:00Z"),
        ]
        provider.historyHandler = {
            .success(DeskDecisionHistoryPage(status: .ready, entries: entries))
        }

        let controller = DeskDecisionInboxWindowController(provider: provider)
        await controller.model.refresh()
        #expect(controller.model.historyEntries.count == 1)
        let callsBeforeTabSwitch = provider.recordedHistoryCalls

        // Record an external answer in the ledger before switching tabs.
        entries.append(DeskDecisionHistoryEntry(
            seq: 2,
            type: "answered",
            decisionId: "dec-0001",
            answer: "yes",
            source: "person",
            at: "2026-12-09T08:02:00Z"
        ))

        controller.tabControl.selectedSegment = DeskDecisionInboxTab.history.rawValue
        controller.tabControl.sendAction(controller.tabControl.action, to: controller.tabControl.target)

        for _ in 0..<40 where controller.model.historyEntries.count < 2 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(provider.recordedHistoryCalls == callsBeforeTabSwitch + 1)
        #expect(controller.model.historyEntries.count == 2)
        #expect(controller.model.historyEntries[1].source == "person")

        // Stale overlapping history response must not overwrite a newer history refresh
        // AND must not fire a redundant onChange render after the newer call already rendered.
        var callCount = 0
        var changeCount = 0
        let previousOnChange = controller.model.onChange
        controller.model.onChange = {
            changeCount += 1
            previousOnChange?()
        }
        provider.historyHandler = nil
        provider.historyAsyncHandler = {
            callCount += 1
            if callCount == 1 {
                try? await Task.sleep(for: .milliseconds(40))
                return .success(DeskDecisionHistoryPage(status: .ready, entries: [entries[0]]))
            }
            return .success(DeskDecisionHistoryPage(status: .ready, entries: entries))
        }
        async let slow: Void = controller.model.refreshHistory()
        try? await Task.sleep(for: .milliseconds(5))
        await controller.model.refreshHistory()
        let changesAfterFast = changeCount
        await slow
        #expect(controller.model.historyEntries.count == 2)
        #expect(changeCount == changesAfterFast, "superseded refreshHistory() must not fire a redundant onChange")

        controller.shutDown()
    }
}
