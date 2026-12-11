import AppKit
@testable import DeskWindowKit
import Foundation
import Testing

// Native AppKit Meeting Rooms Manager tests (docs/plans/engine-join-rooms.md, PR 3).
// Invented data only; zero real files, zero real secrets, zero CODEOWNERS impact.

@MainActor
private final class FakeRoomsProvider: DeskEngineRoomsProviding {
    var listHandler: ((String?) -> Result<DeskRoomsListPage, DeskRoomManagerError>)?
    var getHandler: ((String) -> Result<DeskRoomDetail, DeskRoomManagerError>)?
    var createHandler: ((String, String?, Bool, Int, [String], String?) -> Result<DeskRoomDetail, DeskRoomManagerError>)?
    var addMemberHandler: ((String, Int, String, String, String?, String?, String?) -> Result<DeskRoomDetail, DeskRoomManagerError>)?
    var removeMemberHandler: ((String, Int, String) -> Result<DeskRoomDetail, DeskRoomManagerError>)?
    var attachHandler: ((String, Int, String?) -> Result<DeskRoomDetail, DeskRoomManagerError>)?
    var readFirstHandler: ((String, Int, [String]) -> Result<DeskRoomDetail, DeskRoomManagerError>)?
    var domainsHandler: ((String, Int, [String]) -> Result<DeskRoomDetail, DeskRoomManagerError>)?
    var parentHandler: ((String, Int, String?) -> Result<DeskRoomDetail, DeskRoomManagerError>)?
    var leadHandler: ((String, Int, String) -> Result<DeskRoomDetail, DeskRoomManagerError>)?
    var decideSubthreadHandler: ((String, Int, DeskRoomSubthreadVerdict, String?) -> Result<DeskRoomSubthreadDecisionOutcome, DeskRoomManagerError>)?

    var roomsById: [String: DeskRoomDetail] = [:]
    var storeStatus: DeskRoomsStoreStatus = .missing
    var retryCalls = 0
    private(set) var recordedVerdicts: [(roomId: String, expectedRevision: Int, verdict: DeskRoomSubthreadVerdict, note: String?)] = []

    func listRooms(afterCursor: String?) async -> Result<DeskRoomsListPage, DeskRoomManagerError> {
        if let listHandler { return listHandler(afterCursor) }
        let summaries = roomsById.values.sorted { $0.roomId < $1.roomId }.map { d in
            DeskRoomSummary(
                roomId: d.roomId,
                roomRevision: d.roomRevision,
                title: d.title,
                lead: d.lead,
                memberCount: d.members.count,
                domains: d.domains,
                parent: d.parent,
                hasFolder: d.folder != nil,
                pendingSubthread: d.isUnconfirmedSubthread || !d.pendingSubthreads.isEmpty
            )
        }
        return .success(DeskRoomsListPage(status: summaries.isEmpty ? storeStatus : .ready, rooms: summaries))
    }

    func getRoom(roomId: String) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let getHandler { return getHandler(roomId) }
        guard let detail = roomsById[roomId] else { return .failure(.roomNotFound) }
        return .success(detail)
    }

    func createRoom(roomId: String,
                    title: String?,
                    agentsMayAddress: Bool,
                    turnBudget: Int,
                    domains: [String],
                    parent: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let createHandler { return createHandler(roomId, title, agentsMayAddress, turnBudget, domains, parent) }
        if roomsById[roomId] != nil { return .failure(.roomExists) }
        let detail = DeskRoomDetail(
            roomId: roomId,
            roomRevision: 1,
            title: title ?? roomId,
            agentsMayAddress: agentsMayAddress,
            turnBudget: turnBudget,
            domains: domains,
            parent: parent
        )
        roomsById[roomId] = detail
        storeStatus = .ready
        return .success(detail)
    }

    func addMember(roomId: String,
                   expectedRevision: Int,
                   name: String,
                   lane: String,
                   model: String?,
                   folder: String?,
                   speaksFor: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let addMemberHandler { return addMemberHandler(roomId, expectedRevision, name, lane, model, folder, speaksFor) }
        guard var detail = roomsById[roomId] else { return .failure(.roomNotFound) }
        guard detail.roomRevision == expectedRevision else { return .failure(.revisionConflict) }
        detail.members.append(DeskRoomMember(name: name, kind: .lane, lane: lane, model: model, folder: folder, speaksFor: speaksFor))
        detail.roomRevision += 1
        roomsById[roomId] = detail
        return .success(detail)
    }

    func removeMember(roomId: String, expectedRevision: Int, name: String) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let removeMemberHandler { return removeMemberHandler(roomId, expectedRevision, name) }
        guard var detail = roomsById[roomId] else { return .failure(.roomNotFound) }
        guard detail.roomRevision == expectedRevision else { return .failure(.revisionConflict) }
        detail.members.removeAll { $0.name == name }
        if detail.lead == name { detail.lead = nil }
        detail.roomRevision += 1
        roomsById[roomId] = detail
        return .success(detail)
    }

    func attachFolder(roomId: String, expectedRevision: Int, folder: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let attachHandler { return attachHandler(roomId, expectedRevision, folder) }
        guard var detail = roomsById[roomId] else { return .failure(.roomNotFound) }
        guard detail.roomRevision == expectedRevision else { return .failure(.revisionConflict) }
        detail.folder = folder
        detail.roomRevision += 1
        roomsById[roomId] = detail
        return .success(detail)
    }

    func setReadFirst(roomId: String, expectedRevision: Int, files: [String]) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let readFirstHandler { return readFirstHandler(roomId, expectedRevision, files) }
        guard var detail = roomsById[roomId] else { return .failure(.roomNotFound) }
        guard detail.roomRevision == expectedRevision else { return .failure(.revisionConflict) }
        detail.readFirst = files
        detail.roomRevision += 1
        roomsById[roomId] = detail
        return .success(detail)
    }

    func setDomains(roomId: String, expectedRevision: Int, domains: [String]) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let domainsHandler { return domainsHandler(roomId, expectedRevision, domains) }
        guard var detail = roomsById[roomId] else { return .failure(.roomNotFound) }
        guard detail.roomRevision == expectedRevision else { return .failure(.revisionConflict) }
        detail.domains = domains
        detail.roomRevision += 1
        roomsById[roomId] = detail
        return .success(detail)
    }

    func setParent(roomId: String, expectedRevision: Int, parent: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let parentHandler { return parentHandler(roomId, expectedRevision, parent) }
        guard var detail = roomsById[roomId] else { return .failure(.roomNotFound) }
        guard detail.roomRevision == expectedRevision else { return .failure(.revisionConflict) }
        detail.parent = parent
        detail.roomRevision += 1
        roomsById[roomId] = detail
        return .success(detail)
    }

    func setLead(roomId: String, expectedRevision: Int, name: String) async -> Result<DeskRoomDetail, DeskRoomManagerError> {
        if let leadHandler { return leadHandler(roomId, expectedRevision, name) }
        guard var detail = roomsById[roomId] else { return .failure(.roomNotFound) }
        guard detail.roomRevision == expectedRevision else { return .failure(.revisionConflict) }
        detail.lead = name
        detail.roomRevision += 1
        roomsById[roomId] = detail
        return .success(detail)
    }

    func decideSubthread(roomId: String,
                         expectedRevision: Int,
                         verdict: DeskRoomSubthreadVerdict,
                         note: String?) async -> Result<DeskRoomSubthreadDecisionOutcome, DeskRoomManagerError> {
        recordedVerdicts.append((roomId, expectedRevision, verdict, note))
        if let decideSubthreadHandler { return decideSubthreadHandler(roomId, expectedRevision, verdict, note) }
        guard var detail = roomsById[roomId] else { return .failure(.roomNotFound) }
        guard detail.roomRevision == expectedRevision else { return .failure(.revisionConflict) }
        detail.intent = DeskRoomIntent(verdict: verdict, note: note)
        detail.roomRevision += 1
        roomsById[roomId] = detail
        // Also clear pendingSubthreads on parent room if present.
        if let parentId = detail.origin?.parent, var parentRoom = roomsById[parentId] {
            parentRoom.pendingSubthreads.removeAll { $0.roomId == roomId }
            roomsById[parentId] = parentRoom
        }
        return .success(DeskRoomSubthreadDecisionOutcome(
            roomId: roomId,
            roomRevision: detail.roomRevision,
            verdict: verdict,
            startedFirstTurn: true
        ))
    }

    func retryConnection() async {
        retryCalls += 1
    }
}

@MainActor
@Suite("DeskWindowKit: Native AppKit Meeting Rooms Manager (PR 3)")
struct DeskEngineRoomsTests {
    @Test("First-run missing store shows empty state cleanly without writing and allows creating three-project room")
    func firstRunAndThreeProjectLifecycle() async throws {
        let provider = FakeRoomsProvider()
        let model = DeskRoomManagerModel(provider: provider)
        let controller = DeskRoomManageWindowController(
            model: model,
            folderPicker: { "/tmp/invented/proj-shared" },
            filePicker: { ["/tmp/invented/proj-shared/BRIEF.md"] }
        )

        await model.refresh()
        #expect(model.storeStatus == .missing)
        #expect(model.rooms.isEmpty)
        #expect(model.blockingError == nil)
        #expect(controller.roomHeaderLabel.stringValue == DeskEngineRoomsWording.emptyRooms)

        // Create Three-Project Trial Room + 3 seats (oc, tc, cc) + lead + folder + readFirst + domains + nesting.
        await model.createRoom(
            roomId: "fit",
            title: "Three-Project Trial Room",
            agentsMayAddress: true,
            turnBudget: 3,
            domains: ["Product", "product", "Design"]
        )
        #expect(model.selectedRoom?.roomId == "fit")
        #expect(model.selectedRoom?.domains == ["product", "design"])

        await model.addSeat(name: "oc", lane: "claude", folder: "/tmp/invented/proj-a", speaksFor: "Open Convo")
        await model.addSeat(name: "tc", lane: "codex", folder: "/tmp/invented/proj-b", speaksFor: "TrueConvo")
        await model.addSeat(name: "cc", lane: "ollama", model: "llama3.2", folder: "/tmp/invented/proj-c", speaksFor: "Convo Core")
        #expect(model.selectedRoom?.agentMembers.count == 3)

        await model.setLead(name: "oc")
        #expect(model.selectedRoom?.lead == "oc")

        await model.attachRoomFolder("/tmp/invented/proj-shared")
        #expect(model.selectedRoom?.folder == "/tmp/invented/proj-shared")
        #expect(controller.detachFolderButton.isEnabled)

        await model.setReadFirstFiles(["/tmp/invented/proj-shared/BRIEF.md"])
        #expect(model.selectedRoom?.readFirst == ["/tmp/invented/proj-shared/BRIEF.md"])

        // >20 read-first files refused client-side cleanly.
        await model.setReadFirstFiles(Array(repeating: "/tmp/invented/proj-shared/BRIEF.md", count: 21))
        #expect(model.bannerMessage?.contains("20") == true)

        // Create nested child room and verify orderedRoomTree indentation depth and clickable layout frames (F1).
        await model.createRoom(roomId: "ops", title: "Ops Check", turnBudget: 3, parent: "fit")
        let tree = model.orderedRoomTree
        #expect(tree.count == 2)
        #expect(tree[0].room.roomId == "fit" && tree[0].depth == 0)
        #expect(tree[1].room.roomId == "ops" && tree[1].depth == 1)

        // F1: Verify scroll document & room row buttons measure nonzero clickable frames under macOS Auto Layout.
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let docView = try #require(controller.roomsScroll.documentView)
        #expect(docView.frame.width > 0)
        #expect(docView.frame.height > 0)
        #expect(controller.roomsStack.arrangedSubviews.count == 2)
        for row in controller.roomsStack.arrangedSubviews {
            #expect(row.frame.width > 0 && row.frame.height > 0)
        }

        // F5: Failed room switch clears editable detail so mutations cannot target the previous room.
        provider.getHandler = { roomId in
            roomId == "ops" ? .failure(.roomsBusy) : .success(provider.roomsById[roomId]!)
        }
        await model.focusRoom(roomId: "ops")
        #expect(model.selectedRoom == nil)
        #expect(model.selectedRoomId == nil)
        #expect(!model.canEditSelectedRoom)
        provider.getHandler = nil

        // F8: Unsaved seat draft clears when switching rooms so folders/names never bleed across rooms.
        controller.seatNameField.stringValue = "unsaved-seat"
        controller.seatFolderField.stringValue = "/tmp/invented/proj-unsaved"
        await model.focusRoom(roomId: "ops")
        #expect(controller.seatNameField.stringValue.isEmpty)
        #expect(controller.seatFolderField.stringValue.isEmpty)

        // Focus specific room (mirrors rooms.manageOpen signal).
        await model.focusRoom(roomId: "fit")
        #expect(model.selectedRoomId == "fit")
        #expect(model.canEditSelectedRoom)

        // Owner seat cannot be removed; agent seat removes cleanly.
        await model.removeSeat(name: "owner")
        #expect(model.bannerMessage?.contains("owner") == true)
        await model.removeSeat(name: "cc")
        #expect(model.selectedRoom?.agentMembers.count == 2)
    }

    @Test("Subthread decision card supports Confirm/Correct and enforces non-repeat keyboard guard")
    func subthreadDecisionCardAndNonRepeatGuard() async {
        let provider = FakeRoomsProvider()
        provider.storeStatus = .ready
        provider.roomsById["fit"] = DeskRoomDetail(
            roomId: "fit",
            roomRevision: 8,
            title: "Three-Project Trial Room",
            lead: "oc",
            members: [
                DeskRoomMember(name: "owner", kind: .owner),
                DeskRoomMember(name: "oc", kind: .lane, lane: "claude"),
            ],
            pendingSubthreads: [
                DeskRoomPendingSubthread(roomId: "fit--signing", title: "App signing", by: "oc"),
            ]
        )
        provider.roomsById["fit--signing"] = DeskRoomDetail(
            roomId: "fit--signing",
            roomRevision: 2,
            title: "App signing",
            parent: "fit",
            origin: DeskRoomOrigin(parent: "fit", message: 10, by: "oc"),
            intent: nil,
            proposalBrief: "Verify notarization and hardened runtime flow."
        )

        let model = DeskRoomManagerModel(provider: provider)
        let controller = DeskRoomManageWindowController(model: model)
        await model.refresh()
        model.selectTab(.subthreads)

        #expect(model.selectedSubthread?.roomId == "fit--signing")
        #expect(model.selectedSubthreadDetail?.proposalBrief == "Verify notarization and hardened runtime flow.")
        #expect(controller.subthreadBriefLabel.stringValue.contains("Verify notarization"))
        #expect(model.focusedSubthreadVerdict == .confirmed)
        #expect(!controller.subthreadCardBox.isHidden)

        // F4 & F2: Right Arrow moves AppKit firstResponder from Confirm -> Correct so Space/Return ALWAYS matches highlight.
        controller.window?.makeFirstResponder(controller.confirmSubthreadButton)
        controller.subthreadNoteField.stringValue = "Need narrower scope"
        if let rightArrow = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 124
        ) {
            #expect(controller.handleKeyEvent(rightArrow))
            #expect(model.focusedSubthreadVerdict == .corrected)
            #expect(controller.window?.firstResponder === controller.correctSubthreadButton)
        }
        if let spaceEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        ) {
            provider.decideSubthreadHandler = { _, _, _, _ in .failure(.roomsBusy) }
            #expect(controller.handleKeyEvent(spaceEvent))
            try? await Task.sleep(for: .milliseconds(25))
            #expect(provider.recordedVerdicts.last?.verdict == .corrected)
            provider.decideSubthreadHandler = nil
        }

        // F11: Submitting `.corrected` with a blank note is refused client-side before calling provider.
        let countBeforeBlankCorrect = provider.recordedVerdicts.count
        await model.decideSelectedSubthread(verdict: .corrected, note: "   ")
        #expect(provider.recordedVerdicts.count == countBeforeBlankCorrect)
        #expect(model.bannerMessage?.contains("correction note") == true)

        // F3: Open Approvals button triggers injected native Decision Inbox callback.
        var openedApprovals = 0
        controller.onOpenApprovals = { openedApprovals += 1 }
        controller.render()
        #expect(!controller.openApprovalsButton.isHidden)
        controller.openApprovalsButton.performClick(nil)
        #expect(openedApprovals == 1)
        // F4: Space while focused on another NSControl (e.g. + New Room) is NOT hijacked by subthread handler.
        controller.window?.makeFirstResponder(controller.newRoomButton)
        if let spaceEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        ) {
            #expect(!controller.handleKeyEvent(spaceEvent))
        }
        controller.window?.makeFirstResponder(nil)
        let verdictsBeforeGuard = provider.recordedVerdicts.count

        // Held/repeating key MUST be ignored (non-repeat keyboard guard).
        let ignored = await model.handleSubthreadKey(characters: "c", keyCode: 8, isRepeat: true)
        #expect(ignored)
        #expect(provider.recordedVerdicts.count == verdictsBeforeGuard)

        // Controller handleKeyEvent MUST NOT hijack Cmd+C (Copy), unrelated repeat keys, or Create Room typing.
        if let cmdC = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "c",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        ) {
            #expect(!controller.handleKeyEvent(cmdC))
        }
        if let unrelatedRepeat = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "x",
            charactersIgnoringModifiers: "x",
            isARepeat: true,
            keyCode: 7
        ) {
            #expect(!controller.handleKeyEvent(unrelatedRepeat))
        }
        // When Create Room panel is open, pressing 'c' is not hijacked into confirming a subthread.
        controller.newRoomButton.performClick(nil)
        #expect(!controller.createRoomBox.isHidden)
        if let plainC = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "c",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        ) {
            #expect(!controller.handleKeyEvent(plainC))
        }
        controller.cancelCreateRoomButton.performClick(nil)
        #expect(provider.recordedVerdicts.count == verdictsBeforeGuard)

        // Failed verdict preserves typed correction note in subthreadNoteField (never silently discards).
        controller.subthreadNoteField.stringValue = "Check notarization only"
        provider.decideSubthreadHandler = { _, _, _, _ in .failure(.roomsBusy) }
        controller.correctSubthreadButton.performClick(nil)
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(controller.subthreadNoteField.stringValue == "Check notarization only")
        #expect(!controller.retryButton.isHidden)
        provider.decideSubthreadHandler = nil

        // Left arrow wraps back to Confirm, Right arrow moves focus to Correct; Return submits Correct with note.
        _ = await model.handleSubthreadKey(characters: "", keyCode: 123, isRepeat: false)
        #expect(model.focusedSubthreadVerdict == .confirmed)
        _ = await model.handleSubthreadKey(characters: "", keyCode: 124, isRepeat: false)
        #expect(model.focusedSubthreadVerdict == .corrected)

        _ = await model.handleSubthreadKey(characters: "\r", keyCode: 36, isRepeat: false, note: "Check notarization only")
        #expect(provider.recordedVerdicts.count == verdictsBeforeGuard + 2)
        #expect(provider.recordedVerdicts.last?.roomId == "fit--signing")
        #expect(provider.recordedVerdicts.last?.expectedRevision == 2)
        #expect(provider.recordedVerdicts.last?.verdict == .corrected)
        #expect(provider.recordedVerdicts.last?.note == "Check notarization only")
        #expect(model.selectedRoom?.pendingSubthreads.isEmpty == true)
    }

    @Test("All When It Goes Wrong states display plain-English guidance, disable unsafe writes, and keep window closable")
    func whenItGoesWrongStates() async {
        let provider = FakeRoomsProvider()
        let model = DeskRoomManagerModel(provider: provider)
        let controller = DeskRoomManageWindowController(model: model)

        let blockingCases: [(DeskRoomManagerError, String)] = [
            (.notSet, "Rooms are not set up yet"),
            (.halfConfigured("Rooms cannot start until the engine logbook path is also configured."), "logbook"),
            (.disconnected, "Engine is not connected"),
            (.stopped, "Engine stopped"),
            (.versionMismatch(seen: 3), "version 4"),
            (.roomsLocked, "Your room safe is locked"),
            (.roomsUnreadable, "Room store is unreadable"),
        ]

        for (error, expectedSubstring) in blockingCases {
            provider.listHandler = { _ in .failure(error) }
            await model.refresh()
            #expect(model.blockingError == error)
            #expect(!model.canMutate)
            #expect(!controller.newRoomButton.isEnabled)
            #expect(controller.bannerLabel.stringValue.contains(expectedSubstring))
            #expect(!controller.retryButton.isHidden)
            #expect(controller.window?.styleMask.contains(.closable) == true)
        }

        // Busy room store shows plain-English busy notice, updates storeStatus to .busy,
        // clears stale blockingError from earlier .roomsUnreadable, and offers Retry.
        provider.listHandler = { _ in .failure(.roomsBusy) }
        await model.refresh()
        #expect(model.storeStatus == .busy)
        #expect(model.blockingError == nil)
        #expect(controller.bannerLabel.stringValue.contains("busy in another window"))
        #expect(!controller.retryButton.isHidden)

        // Retry triggers provider.retryConnection() and recovers cleanly when store becomes ready.
        provider.listHandler = nil
        provider.roomsById["fit"] = DeskRoomDetail(roomId: "fit", roomRevision: 3, title: "Fit Room")
        await model.retryConnection()
        #expect(provider.retryCalls == 1)
        #expect(model.blockingError == nil)
        #expect(model.canMutate)
        #expect(model.selectedRoom?.roomId == "fit")

        // Non-retryable input validation error hides Retry button (offersRetry == false).
        await model.createRoom(roomId: "BAD ID!", title: "Oops")
        #expect(controller.retryButton.isHidden)

        // Stale revisionConflict automatically reloads latest room state without clobbering, and hides Retry button.
        provider.roomsById["fit"]?.roomRevision = 9
        provider.roomsById["fit"]?.title = "Updated Elsewhere"
        await model.setDomains(["security"])
        #expect(model.bannerMessage?.contains("Room updated elsewhere") == true)
        #expect(controller.retryButton.isHidden)
        #expect(model.selectedRoom?.roomRevision == 9)
        #expect(model.selectedRoom?.title == "Updated Elsewhere")

        // Injectable folder & brief picker wiring populates seat folder field and attaches room folder/briefs.
        controller.folderPicker = { "/tmp/invented/picked-seat" }
        controller.pickSeatFolderButton.performClick(nil)
        #expect(controller.seatFolderField.stringValue == "/tmp/invented/picked-seat")

        controller.folderPicker = { "/tmp/invented/picked-room" }
        controller.attachFolderButton.performClick(nil)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(model.selectedRoom?.folder == "/tmp/invented/picked-room")

        controller.filePicker = { ["/tmp/invented/picked-room/BRIEF.md"] }
        controller.addReadFirstButton.performClick(nil)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(model.selectedRoom?.readFirst == ["/tmp/invented/picked-room/BRIEF.md"])
    }
}
