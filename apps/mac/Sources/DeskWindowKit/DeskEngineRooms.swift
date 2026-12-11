import Foundation

// Native AppKit Meeting Rooms Manager model, protocol, plain-English failure wording,
// and non-repeat keyboard subthread verdict guard (docs/plans/engine-join-rooms.md, PR 3).
//
// Opened in True Convo Test only (via the Desk window's engine status line or the
// zero-arg `rooms.manageOpen` signal); the real shipping app never constructs `EngineJoin`
// and never shows this window. This module knows nothing of EngineHelperClient, WebKit,
// or secrets: it sees plain values and keeps all room authority mutations (create room,
// add/remove seats, attach/detach folders, read-first files, domains, nesting, lead,
// and subthread confirm/correct) strictly inside native AppKit.

public enum DeskRoomManagerTab: Int, CaseIterable, Equatable, Sendable {
    case seats = 0
    case folders = 1
    case settings = 2
    case subthreads = 3

    public var title: String {
        switch self {
        case .seats: return "Seats"
        case .folders: return "Folders & Briefs"
        case .settings: return "Room Settings"
        case .subthreads: return "Subthreads"
        }
    }
}

public enum DeskRoomsStoreStatus: String, Equatable, Sendable {
    case ready
    case missing
    case locked
    case unreadable
    case busy
}

public enum DeskRoomSeatKind: String, Equatable, Sendable {
    case owner
    case lane
}

public enum DeskRoomSubthreadVerdict: Int, CaseIterable, Equatable, Sendable {
    case confirmed = 0
    case corrected = 1

    public var wireValue: String {
        switch self {
        case .confirmed: return "confirmed"
        case .corrected: return "corrected"
        }
    }

    public var buttonTitle: String {
        switch self {
        case .confirmed: return "Confirm"
        case .corrected: return "Correct"
        }
    }

    public var shortcutHint: String {
        switch self {
        case .confirmed: return "C"
        case .corrected: return "E"
        }
    }

    public func next() -> DeskRoomSubthreadVerdict {
        let all = Self.allCases
        return all[(rawValue + 1) % all.count]
    }

    public func previous() -> DeskRoomSubthreadVerdict {
        let all = Self.allCases
        return all[(rawValue - 1 + all.count) % all.count]
    }
}

/// Supported seat lanes offered in the native AppKit Room Manager.
public enum DeskRoomSeatLane: String, CaseIterable, Equatable, Sendable {
    case ollama
    case claude
    case codex
    case gemini
    case grok
    case muse

    public var displayName: String {
        switch self {
        case .ollama: return "Local Ollama (No Internet)"
        case .claude: return "Claude (Fenced CLI)"
        case .codex: return "Codex (Fenced CLI)"
        case .gemini: return "Gemini (Fenced CLI, Metered)"
        case .grok: return "Grok (Fenced CLI, Metered)"
        case .muse: return "Muse (Fenced CLI, Metered)"
        }
    }
}

// MARK: - Plain Value Models

public struct DeskRoomMember: Equatable, Sendable, Identifiable {
    public var name: String
    public var kind: DeskRoomSeatKind
    public var lane: String?
    public var model: String?
    public var folder: String?
    public var speaksFor: String?

    public var id: String { name }

    public init(name: String,
                kind: DeskRoomSeatKind,
                lane: String? = nil,
                model: String? = nil,
                folder: String? = nil,
                speaksFor: String? = nil) {
        self.name = name
        self.kind = kind
        self.lane = lane
        self.model = model
        self.folder = folder
        self.speaksFor = speaksFor
    }
}

public struct DeskRoomSummary: Equatable, Sendable, Identifiable {
    public var roomId: String
    public var roomRevision: Int
    public var title: String
    public var lead: String?
    public var memberCount: Int
    public var domains: [String]
    public var parent: String?
    public var hasFolder: Bool
    public var pendingSubthread: Bool

    public var id: String { roomId }

    public init(roomId: String,
                roomRevision: Int,
                title: String,
                lead: String? = nil,
                memberCount: Int = 1,
                domains: [String] = [],
                parent: String? = nil,
                hasFolder: Bool = false,
                pendingSubthread: Bool = false) {
        self.roomId = roomId
        self.roomRevision = roomRevision
        self.title = title
        self.lead = lead
        self.memberCount = memberCount
        self.domains = domains
        self.parent = parent
        self.hasFolder = hasFolder
        self.pendingSubthread = pendingSubthread
    }
}

public struct DeskRoomPendingSubthread: Equatable, Sendable, Identifiable {
    public var roomId: String
    public var title: String
    public var by: String

    public var id: String { roomId }

    public init(roomId: String, title: String, by: String) {
        self.roomId = roomId
        self.title = title
        self.by = by
    }
}

public struct DeskRoomOrigin: Equatable, Sendable {
    public var parent: String
    public var message: Int
    public var by: String

    public init(parent: String, message: Int, by: String) {
        self.parent = parent
        self.message = message
        self.by = by
    }
}

public struct DeskRoomIntent: Equatable, Sendable {
    public var verdict: DeskRoomSubthreadVerdict
    public var note: String?

    public init(verdict: DeskRoomSubthreadVerdict, note: String? = nil) {
        self.verdict = verdict
        self.note = note
    }
}

public struct DeskRoomUnknownDelivery: Equatable, Sendable, Identifiable {
    public var messageSeq: Int
    public var seat: String
    public var deliveryRequestId: String
    public var error: String?

    public var id: String { deliveryRequestId }

    public init(messageSeq: Int, seat: String, deliveryRequestId: String, error: String? = nil) {
        self.messageSeq = messageSeq
        self.seat = seat
        self.deliveryRequestId = deliveryRequestId
        self.error = error
    }
}

public struct DeskRoomDetail: Equatable, Sendable, Identifiable {
    public var roomId: String
    public var roomRevision: Int
    public var title: String
    public var agentsMayAddress: Bool
    public var turnBudget: Int
    public var turnsUsed: Int
    public var lead: String?
    public var folder: String?
    public var domains: [String]
    public var parent: String?
    public var readFirst: [String]
    public var origin: DeskRoomOrigin?
    public var intent: DeskRoomIntent?
    /// Proposed interpretation brief shown on the native subthread decision card before Confirm/Correct.
    public var proposalBrief: String?
    public var members: [DeskRoomMember]
    public var halted: [String]?
    public var unknownDeliveries: [DeskRoomUnknownDelivery]
    public var pendingSubthreads: [DeskRoomPendingSubthread]

    public var id: String { roomId }

    public var agentMembers: [DeskRoomMember] {
        members.filter { $0.kind == .lane }
    }

    public var isUnconfirmedSubthread: Bool {
        origin != nil && intent == nil
    }

    public init(roomId: String,
                roomRevision: Int,
                title: String,
                agentsMayAddress: Bool = false,
                turnBudget: Int = 3,
                turnsUsed: Int = 0,
                lead: String? = nil,
                folder: String? = nil,
                domains: [String] = [],
                parent: String? = nil,
                readFirst: [String] = [],
                origin: DeskRoomOrigin? = nil,
                intent: DeskRoomIntent? = nil,
                proposalBrief: String? = nil,
                members: [DeskRoomMember] = [DeskRoomMember(name: "owner", kind: .owner)],
                halted: [String]? = nil,
                unknownDeliveries: [DeskRoomUnknownDelivery] = [],
                pendingSubthreads: [DeskRoomPendingSubthread] = []) {
        self.roomId = roomId
        self.roomRevision = roomRevision
        self.title = title
        self.agentsMayAddress = agentsMayAddress
        self.turnBudget = turnBudget
        self.turnsUsed = turnsUsed
        self.lead = lead
        self.folder = folder
        self.domains = domains
        self.parent = parent
        self.readFirst = readFirst
        self.origin = origin
        self.intent = intent
        self.proposalBrief = proposalBrief
        self.members = members
        self.halted = halted
        self.unknownDeliveries = unknownDeliveries
        self.pendingSubthreads = pendingSubthreads
    }
}

public struct DeskRoomsListPage: Equatable, Sendable {
    public var status: DeskRoomsStoreStatus
    public var rooms: [DeskRoomSummary]
    public var truncated: Bool
    public var nextCursor: String?

    public init(status: DeskRoomsStoreStatus,
                rooms: [DeskRoomSummary] = [],
                truncated: Bool = false,
                nextCursor: String? = nil) {
        self.status = status
        self.rooms = rooms
        self.truncated = truncated
        self.nextCursor = nextCursor
    }
}

public struct DeskRoomSubthreadDecisionOutcome: Equatable, Sendable {
    public var roomId: String
    public var roomRevision: Int
    public var verdict: DeskRoomSubthreadVerdict
    public var startedFirstTurn: Bool

    public init(roomId: String, roomRevision: Int, verdict: DeskRoomSubthreadVerdict, startedFirstTurn: Bool) {
        self.roomId = roomId
        self.roomRevision = roomRevision
        self.verdict = verdict
        self.startedFirstTurn = startedFirstTurn
    }
}

// MARK: - Plain-English Errors & Wording ("When It Goes Wrong")

public enum DeskRoomManagerError: Error, Equatable, Sendable {
    case notSet
    case halfConfigured(String)
    case disconnected
    case stopped
    case timedOut
    case versionMismatch(seen: Int)
    case roomsLocked
    case roomsUnreadable
    case roomsBusy
    case revisionConflict
    case roomNotFound
    case roomExists
    case buildDeferredSlice6
    case ruleRefused(String)
    case invalidInput(String)
    case refused(String)

    public var disablesRoomWrites: Bool {
        switch self {
        case .notSet, .halfConfigured, .disconnected, .stopped, .versionMismatch, .roomsLocked, .roomsUnreadable:
            return true
        case .timedOut, .roomsBusy, .revisionConflict, .roomNotFound, .roomExists,
             .buildDeferredSlice6, .ruleRefused, .invalidInput, .refused:
            return false
        }
    }

    public var offersRetry: Bool {
        switch self {
        case .notSet, .halfConfigured, .disconnected, .stopped, .timedOut,
             .versionMismatch, .roomsLocked, .roomsUnreadable, .roomsBusy:
            return true
        case .revisionConflict, .roomNotFound, .roomExists, .buildDeferredSlice6,
             .ruleRefused, .invalidInput, .refused:
            return false
        }
    }

    public var plainWords: String {
        switch self {
        case .notSet:
            return DeskEngineRoomsWording.notSetUp
        case .halfConfigured(let detail):
            return detail.isEmpty
                ? "Rooms cannot start until the logbook, memory, and safety-fence test settings are configured."
                : detail
        case .disconnected:
            return "Engine is not connected. Start or retry the engine connection to manage meeting rooms."
        case .stopped:
            return "Engine stopped. Click Retry to reconnect before managing meeting rooms."
        case .timedOut:
            return "Engine took too long to answer. Click Retry to try again."
        case .versionMismatch(let seen):
            return "Engine version mismatch: expected contract version 4, got version \(seen). Update the engine helper and click Retry."
        case .roomsLocked:
            return "Your room safe is locked. Unlock your Mac and click Retry — no room files were changed."
        case .roomsUnreadable:
            return "Room store is unreadable. Nothing was overwritten or reset; inspect the test rooms folder and click Retry."
        case .roomsBusy:
            return "Room store is busy in another window. Wait a moment and click Retry."
        case .revisionConflict:
            return "Room updated elsewhere — the latest room state has been reloaded. Review it before trying again."
        case .roomNotFound:
            return "That meeting room could not be found."
        case .roomExists:
            return "A meeting room with that ID already exists."
        case .buildDeferredSlice6:
            return "Room-triggered builds arrive in Join Slice 6. Meeting rooms are read-only discussion right now."
        case .ruleRefused(let detail):
            return detail.isEmpty ? "That room change was refused by safety rules." : detail
        case .invalidInput(let detail):
            return detail.isEmpty ? "Check the room details and try again." : detail
        case .refused(let detail):
            return detail.isEmpty ? "The engine refused that room request." : detail
        }
    }
}

public enum DeskEngineRoomsWording {
    public static let windowTitle = "Meeting Rooms Manager"
    public static let notSetUp = "Rooms are not set up yet"
    public static let emptyRooms = "No meeting rooms yet. Create your first room to invite read-only seats."
    public static let selectRoomPrompt = "Select a meeting room on the left or create a new room."
    public static let emptySeats = "No agent seats in this room yet. Add a seat below to start multi-seat consultation."
    public static let emptyReadFirst = "No read-first brief files attached. Add up to 20 regular non-secret files."
    public static let emptySubthreads = "No pending subthreads waiting for your decision."
    public static let readOnlyNotice = "Slice 5 seats are strictly read-only. Each seat can read only its own folder (or the room folder) and never edits files."
    public static let keyboardHints = "Keyboard: Left/Right switches choice · C Confirm · E Correct · Return or Space applies focused choice"
    public static let maxReadFirstFiles = 20
    public static let turnBudgetRange = 1...5

    /// Validates a lowercase room or seat identifier matching Contract v4 (`^[a-z][a-z0-9_-]{0,79}$`).
    public static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 80,
              value != "__proto__", value != "constructor", value != "prototype" else {
            return false
        }
        guard let first = value.unicodeScalars.first, first.value >= 97 && first.value <= 122 else {
            return false
        }
        return value.unicodeScalars.allSatisfy { s in
            (s.value >= 97 && s.value <= 122)
                || (s.value >= 48 && s.value <= 57)
                || s.value == 95
                || s.value == 45
        }
    }
}

// MARK: - Provider Protocol (Bridged in PR 2b)

@MainActor
public protocol DeskEngineRoomsProviding: AnyObject {
    func listRooms(afterCursor: String?) async -> Result<DeskRoomsListPage, DeskRoomManagerError>
    func getRoom(roomId: String) async -> Result<DeskRoomDetail, DeskRoomManagerError>
    func createRoom(roomId: String,
                    title: String?,
                    agentsMayAddress: Bool,
                    turnBudget: Int,
                    domains: [String],
                    parent: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError>
    func addMember(roomId: String,
                   expectedRevision: Int,
                   name: String,
                   lane: String,
                   model: String?,
                   folder: String?,
                   speaksFor: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError>
    func removeMember(roomId: String,
                      expectedRevision: Int,
                      name: String) async -> Result<DeskRoomDetail, DeskRoomManagerError>
    func attachFolder(roomId: String,
                      expectedRevision: Int,
                      folder: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError>
    func setReadFirst(roomId: String,
                      expectedRevision: Int,
                      files: [String]) async -> Result<DeskRoomDetail, DeskRoomManagerError>
    func setDomains(roomId: String,
                    expectedRevision: Int,
                    domains: [String]) async -> Result<DeskRoomDetail, DeskRoomManagerError>
    func setParent(roomId: String,
                   expectedRevision: Int,
                   parent: String?) async -> Result<DeskRoomDetail, DeskRoomManagerError>
    func setLead(roomId: String,
                 expectedRevision: Int,
                 name: String) async -> Result<DeskRoomDetail, DeskRoomManagerError>
    func decideSubthread(roomId: String,
                         expectedRevision: Int,
                         verdict: DeskRoomSubthreadVerdict,
                         note: String?) async -> Result<DeskRoomSubthreadDecisionOutcome, DeskRoomManagerError>
    func retryConnection() async
}

// MARK: - Native AppKit Room Manager State Model

@MainActor
public final class DeskRoomManagerModel {
    private let provider: any DeskEngineRoomsProviding

    public private(set) var storeStatus: DeskRoomsStoreStatus = .missing
    public private(set) var rooms: [DeskRoomSummary] = []
    public private(set) var roomsTruncated: Bool = false
    public private(set) var roomsNextCursor: String?

    public private(set) var selectedRoomId: String?
    public private(set) var selectedRoom: DeskRoomDetail?
    public private(set) var selectedTab: DeskRoomManagerTab = .seats

    /// Focused subthread verdict button in the clickable decision card (keyboard + mouse).
    public private(set) var focusedSubthreadVerdict: DeskRoomSubthreadVerdict = .confirmed
    public private(set) var selectedSubthreadId: String?
    /// Loaded child subthread detail carrying its `proposalBrief` and authoritative `roomRevision`.
    public private(set) var selectedSubthreadDetail: DeskRoomDetail?

    public private(set) var isLoading: Bool = false
    public private(set) var isLoadingDetail: Bool = false
    public private(set) var isMutating: Bool = false
    public private(set) var blockingError: DeskRoomManagerError?
    public private(set) var lastError: DeskRoomManagerError?
    public private(set) var bannerMessage: String?
    public private(set) var statusNote: String?

    private var detailLoadGeneration: Int = 0
    private var subthreadLoadGeneration: Int = 0

    public var onChange: (() -> Void)?

    public init(provider: any DeskEngineRoomsProviding) {
        self.provider = provider
    }

    public var canMutate: Bool {
        guard !isMutating, !isLoadingDetail else { return false }
        if let blockingError, blockingError.disablesRoomWrites {
            return false
        }
        return true
    }

    public var canEditSelectedRoom: Bool {
        guard canMutate, let room = selectedRoom, room.roomId == selectedRoomId else { return false }
        return true
    }

    public var canDecideSelectedSubthread: Bool {
        guard canEditSelectedRoom,
              let target = selectedSubthread,
              let loaded = selectedSubthreadDetail,
              loaded.roomId == target.roomId else {
            return false
        }
        return true
    }

    /// Pending subthread target: either the currently opened unconfirmed subthread itself,
    /// or the selected pending child subthread listed inside a parent room.
    public var selectedSubthread: DeskRoomPendingSubthread? {
        guard let room = selectedRoom else { return nil }
        if room.isUnconfirmedSubthread, let origin = room.origin {
            return DeskRoomPendingSubthread(roomId: room.roomId, title: room.title, by: origin.by)
        }
        if let id = selectedSubthreadId,
           let match = room.pendingSubthreads.first(where: { $0.roomId == id }) {
            return match
        }
        return room.pendingSubthreads.first
    }

    /// Ordered room list grouped by parent->child nesting for display in the sidebar.
    public var orderedRoomTree: [(room: DeskRoomSummary, depth: Int)] {
        let byId = Dictionary(rooms.map { ($0.roomId, $0) }, uniquingKeysWith: { first, _ in first })
        var childrenByParent: [String?: [DeskRoomSummary]] = [:]
        for room in rooms {
            let parentKey: String? = (room.parent != nil && byId[room.parent!] != nil && room.parent != room.roomId)
                ? room.parent
                : nil
            childrenByParent[parentKey, default: []].append(room)
        }
        var out: [(DeskRoomSummary, Int)] = []
        var visited: Set<String> = []
        func visit(_ parentId: String?, depth: Int) {
            let kids = (childrenByParent[parentId] ?? []).sorted { $0.roomId < $1.roomId }
            for kid in kids {
                guard !visited.contains(kid.roomId) else { continue }
                visited.insert(kid.roomId)
                out.append((kid, min(depth, 3)))
                visit(kid.roomId, depth: depth + 1)
            }
        }
        visit(nil, depth: 0)
        for room in rooms where !visited.contains(room.roomId) {
            visited.insert(room.roomId)
            out.append((room, 0))
        }
        return out
    }

    // MARK: - Loading & Selection

    public func refresh(preserveSelection: Bool = true) async {
        isLoading = true
        bannerMessage = nil
        onChange?()

        let result = await provider.listRooms(afterCursor: nil)
        isLoading = false
        switch result {
        case .success(let page):
            storeStatus = page.status
            rooms = page.rooms
            roomsTruncated = page.truncated
            roomsNextCursor = page.nextCursor
            blockingError = nil
            lastError = nil
            if preserveSelection, let currentId = selectedRoomId, rooms.contains(where: { $0.roomId == currentId }) {
                await loadRoomDetail(roomId: currentId)
            } else if let first = rooms.first {
                await loadRoomDetail(roomId: first.roomId)
            } else {
                selectedRoomId = nil
                selectedRoom = nil
                selectedSubthreadId = nil
            }
        case .failure(let error):
            applyError(error)
        }
        onChange?()
    }

    public func loadMoreRooms() async {
        guard !isLoading, roomsTruncated, let cursor = roomsNextCursor else { return }
        isLoading = true
        onChange?()
        let result = await provider.listRooms(afterCursor: cursor)
        isLoading = false
        switch result {
        case .success(let page):
            let existing = Set(rooms.map(\.roomId))
            rooms.append(contentsOf: page.rooms.filter { !existing.contains($0.roomId) })
            roomsTruncated = page.truncated
            roomsNextCursor = page.nextCursor
        case .failure(let error):
            applyError(error)
        }
        onChange?()
    }

    /// Driven by sidebar click or the zero-arg `rooms.manageOpen` signal from Desk.
    public func focusRoom(roomId: String?) async {
        if rooms.isEmpty {
            await refresh(preserveSelection: false)
        }
        guard let roomId, !roomId.isEmpty else { return }
        await loadRoomDetail(roomId: roomId)
        onChange?()
    }

    public func selectTab(_ tab: DeskRoomManagerTab) {
        selectedTab = tab
        onChange?()
    }

    public func selectSubthread(roomId: String?) async {
        selectedSubthreadId = roomId
        focusedSubthreadVerdict = .confirmed
        await loadSelectedSubthreadDetail()
        onChange?()
    }

    public func moveSubthreadFocus(forward: Bool) {
        guard canDecideSelectedSubthread else { return }
        focusedSubthreadVerdict = forward ? focusedSubthreadVerdict.next() : focusedSubthreadVerdict.previous()
        onChange?()
    }

    /// Non-repeat keyboard guard (reused from Slice 4 PR 3 Decision Inbox):
    /// Ignores OS key-repeat events (`isRepeat == true`) so holding C, E, or Return
    /// never triggers unintended subthread verdicts.
    @discardableResult
    public func handleSubthreadKey(characters: String,
                                   keyCode: UInt16,
                                   isRepeat: Bool,
                                   note: String? = nil) async -> Bool {
        guard selectedTab == .subthreads, canDecideSelectedSubthread else { return false }
        if isRepeat {
            return true
        }
        switch keyCode {
        case 123: // Left arrow
            moveSubthreadFocus(forward: false)
            return true
        case 124: // Right arrow
            moveSubthreadFocus(forward: true)
            return true
        case 36, 76, 49: // Return, Enter, Space
            await decideSelectedSubthread(verdict: focusedSubthreadVerdict, note: note)
            return true
        default:
            break
        }
        switch characters.lowercased() {
        case "c":
            focusedSubthreadVerdict = .confirmed
            await decideSelectedSubthread(verdict: .confirmed, note: note)
            return true
        case "e":
            focusedSubthreadVerdict = .corrected
            await decideSelectedSubthread(verdict: .corrected, note: note)
            return true
        default:
            return false
        }
    }

    public func retryConnection() async {
        bannerMessage = nil
        statusNote = "Reconnecting to engine…"
        onChange?()
        await provider.retryConnection()
        await refresh(preserveSelection: true)
    }

    // MARK: - Authority Mutations (Native AppKit Only)

    public func createRoom(roomId rawId: String,
                           title rawTitle: String?,
                           agentsMayAddress: Bool = false,
                           turnBudget: Int = 3,
                           domains rawDomains: [String] = [],
                           parent rawParent: String? = nil) async {
        guard canMutate else { return }
        let roomId = rawId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard DeskEngineRoomsWording.isValidIdentifier(roomId) else {
            applyError(.invalidInput(
                "Room ID must start with a lowercase letter and use only lowercase letters, numbers, dashes, or underscores."
            ))
            onChange?()
            return
        }
        guard DeskEngineRoomsWording.turnBudgetRange.contains(turnBudget) else {
            applyError(.invalidInput("Turn budget must be between 1 and 5."))
            onChange?()
            return
        }
        let cleanedTitle = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (cleanedTitle?.isEmpty == false) ? cleanedTitle : nil
        let domains = normalizeDomains(rawDomains)
        let cleanedParent = rawParent?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parent = (cleanedParent?.isEmpty == false) ? cleanedParent : nil

        await runMutation { [provider] in
            await provider.createRoom(
                roomId: roomId,
                title: title,
                agentsMayAddress: agentsMayAddress,
                turnBudget: turnBudget,
                domains: domains,
                parent: parent
            )
        } onSuccess: { [weak self] detail in
            guard let self else { return }
            self.storeStatus = .ready
            self.upsertSummary(from: detail)
            self.selectedRoomId = detail.roomId
            self.selectedRoom = detail
            self.statusNote = "Created meeting room \"\(detail.title)\"."
        }
    }

    public func addSeat(name rawName: String,
                        lane rawLane: String,
                        model rawModel: String? = nil,
                        folder rawFolder: String? = nil,
                        speaksFor rawSpeaksFor: String? = nil) async {
        guard canEditSelectedRoom, let room = selectedRoom else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard DeskEngineRoomsWording.isValidIdentifier(name), name != "owner" else {
            applyError(.invalidInput(
                "Seat name must start with a lowercase letter (not \"owner\") and use only letters, numbers, dashes, or underscores."
            ))
            onChange?()
            return
        }
        let lane = rawLane.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lane.isEmpty else {
            applyError(.invalidInput("Choose a lane for this seat."))
            onChange?()
            return
        }
        let model = trimmedOrNil(rawModel)
        let folder = trimmedOrNil(rawFolder)
        let speaksFor = trimmedOrNil(rawSpeaksFor)

        await runMutation { [provider] in
            await provider.addMember(
                roomId: room.roomId,
                expectedRevision: room.roomRevision,
                name: name,
                lane: lane,
                model: model,
                folder: folder,
                speaksFor: speaksFor
            )
        } onSuccess: { [weak self] detail in
            self?.applyUpdatedRoom(detail, note: "Added seat @\(name) (\(lane)).")
        }
    }

    public func removeSeat(name rawName: String) async {
        guard canEditSelectedRoom, let room = selectedRoom else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty, name != "owner" else {
            applyError(.invalidInput("The owner seat cannot be removed."))
            onChange?()
            return
        }
        await runMutation { [provider] in
            await provider.removeMember(roomId: room.roomId, expectedRevision: room.roomRevision, name: name)
        } onSuccess: { [weak self] detail in
            self?.applyUpdatedRoom(detail, note: "Removed seat @\(name).")
        }
    }

    public func attachRoomFolder(_ folder: String?) async {
        guard canEditSelectedRoom, let room = selectedRoom else { return }
        let cleaned = trimmedOrNil(folder)
        await runMutation { [provider] in
            await provider.attachFolder(roomId: room.roomId, expectedRevision: room.roomRevision, folder: cleaned)
        } onSuccess: { [weak self] detail in
            let note = (detail.folder == nil) ? "Detached room folder." : "Attached room folder."
            self?.applyUpdatedRoom(detail, note: note)
        }
    }

    public func setReadFirstFiles(_ files: [String]) async {
        guard canEditSelectedRoom, let room = selectedRoom else { return }
        let cleaned = files.compactMap(trimmedOrNil)
        guard cleaned.count <= DeskEngineRoomsWording.maxReadFirstFiles else {
            applyError(.invalidInput(
                "A room can have at most \(DeskEngineRoomsWording.maxReadFirstFiles) read-first files."
            ))
            onChange?()
            return
        }
        await runMutation { [provider] in
            await provider.setReadFirst(roomId: room.roomId, expectedRevision: room.roomRevision, files: cleaned)
        } onSuccess: { [weak self] detail in
            self?.applyUpdatedRoom(detail, note: "Updated read-first files (\(detail.readFirst.count)).")
        }
    }

    public func setDomains(_ rawDomains: [String]) async {
        guard canEditSelectedRoom, let room = selectedRoom else { return }
        let domains = normalizeDomains(rawDomains)
        await runMutation { [provider] in
            await provider.setDomains(roomId: room.roomId, expectedRevision: room.roomRevision, domains: domains)
        } onSuccess: { [weak self] detail in
            self?.applyUpdatedRoom(detail, note: "Updated room domains.")
        }
    }

    public func setParent(_ rawParent: String?) async {
        guard canEditSelectedRoom, let room = selectedRoom else { return }
        let parent = trimmedOrNil(rawParent)?.lowercased()
        if parent == room.roomId {
            applyError(.invalidInput("A room cannot be nested inside itself."))
            onChange?()
            return
        }
        await runMutation { [provider] in
            await provider.setParent(roomId: room.roomId, expectedRevision: room.roomRevision, parent: parent)
        } onSuccess: { [weak self] detail in
            let note = (detail.parent == nil) ? "Un-nested room." : "Nested room under \(detail.parent!)."
            self?.applyUpdatedRoom(detail, note: note)
        }
    }

    public func setLead(name rawName: String) async {
        guard canEditSelectedRoom, let room = selectedRoom else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard room.agentMembers.contains(where: { $0.name == name }) else {
            applyError(.invalidInput("Choose an agent seat already in this room to be lead."))
            onChange?()
            return
        }
        await runMutation { [provider] in
            await provider.setLead(roomId: room.roomId, expectedRevision: room.roomRevision, name: name)
        } onSuccess: { [weak self] detail in
            self?.applyUpdatedRoom(detail, note: "Set @\(name) as room lead.")
        }
    }

    public func decideSelectedSubthread(verdict: DeskRoomSubthreadVerdict, note rawNote: String? = nil) async {
        guard canDecideSelectedSubthread,
              let target = selectedSubthread,
              let loadedSubthread = selectedSubthreadDetail,
              loadedSubthread.roomId == target.roomId else { return }
        let note = trimmedOrNil(rawNote)
        // F11: Contract v4 requires a correction explanation for `.corrected`.
        if verdict == .corrected, note == nil {
            applyError(.invalidInput("Enter a short correction note explaining what to adjust before clicking Correct."))
            onChange?()
            return
        }

        isMutating = true
        bannerMessage = nil
        onChange?()

        let result = await provider.decideSubthread(
            roomId: target.roomId,
            expectedRevision: loadedSubthread.roomRevision,
            verdict: verdict,
            note: note
        )
        isMutating = false
        switch result {
        case .success(let outcome):
            blockingError = nil
            lastError = nil
            statusNote = outcome.verdict == .confirmed
                ? "Confirmed subthread \"\(target.title)\"."
                : "Sent correction for subthread \"\(target.title)\"."
            focusedSubthreadVerdict = .confirmed
            await refresh(preserveSelection: true)
        case .failure(let error):
            applyError(error)
            if error == .revisionConflict, let roomId = selectedRoomId {
                await loadRoomDetail(roomId: roomId)
            }
        }
        onChange?()
    }

    // MARK: - Internals

    private func loadRoomDetail(roomId: String) async {
        detailLoadGeneration += 1
        let generation = detailLoadGeneration
        // F5: Clear previous detail atomically while loading a different room so failed or
        // in-flight switches never allow edits against the room we just left.
        if selectedRoom?.roomId != roomId {
            selectedRoom = nil
            selectedRoomId = nil
            selectedSubthreadId = nil
            selectedSubthreadDetail = nil
        }
        isLoadingDetail = true
        onChange?()

        let result = await provider.getRoom(roomId: roomId)
        guard generation == detailLoadGeneration else { return }
        isLoadingDetail = false

        switch result {
        case .success(let detail):
            selectedRoomId = detail.roomId
            selectedRoom = detail
            upsertSummary(from: detail)
            if detail.isUnconfirmedSubthread {
                selectedSubthreadId = detail.roomId
            } else if let current = selectedSubthreadId,
                      detail.pendingSubthreads.contains(where: { $0.roomId == current }) {
                // Keep existing selection.
            } else {
                selectedSubthreadId = detail.pendingSubthreads.first?.roomId
            }
            focusedSubthreadVerdict = .confirmed
            await loadSelectedSubthreadDetail()
        case .failure(let error):
            selectedRoomId = nil
            selectedRoom = nil
            selectedSubthreadId = nil
            selectedSubthreadDetail = nil
            applyError(error)
        }
    }

    /// Loads the selected pending subthread's full detail (including its `proposalBrief` and
    /// authoritative `roomRevision`) so the decision card shows what is being confirmed/corrected (F8).
    private func loadSelectedSubthreadDetail() async {
        subthreadLoadGeneration += 1
        let generation = subthreadLoadGeneration
        guard let target = selectedSubthread else {
            selectedSubthreadDetail = nil
            return
        }
        if let room = selectedRoom, room.roomId == target.roomId {
            selectedSubthreadDetail = room
            return
        }
        selectedSubthreadDetail = nil
        let result = await provider.getRoom(roomId: target.roomId)
        guard generation == subthreadLoadGeneration else { return }
        switch result {
        case .success(let childDetail):
            selectedSubthreadDetail = childDetail
        case .failure(let error):
            selectedSubthreadDetail = nil
            applyError(error)
        }
    }

    private func runMutation(_ work: @escaping () async -> Result<DeskRoomDetail, DeskRoomManagerError>,
                             onSuccess: (DeskRoomDetail) -> Void) async {
        isMutating = true
        bannerMessage = nil
        statusNote = nil
        onChange?()

        let result = await work()
        isMutating = false
        switch result {
        case .success(let detail):
            blockingError = nil
            lastError = nil
            onSuccess(detail)
        case .failure(let error):
            applyError(error)
            if error == .revisionConflict, let roomId = selectedRoomId {
                await loadRoomDetail(roomId: roomId)
            }
        }
        onChange?()
    }

    private func applyUpdatedRoom(_ detail: DeskRoomDetail, note: String) {
        upsertSummary(from: detail)
        // F9: Update detail pane only if this room is still the active selection so a slow edit
        // finishing on room A never yanks the owner away from room B.
        if selectedRoomId == detail.roomId {
            selectedRoom = detail
            statusNote = note
        }
    }

    private func applyError(_ error: DeskRoomManagerError) {
        lastError = error
        switch error {
        case .roomsLocked: storeStatus = .locked
        case .roomsUnreadable: storeStatus = .unreadable
        case .roomsBusy: storeStatus = .busy
        default: break
        }
        if error.disablesRoomWrites {
            blockingError = error
        } else if error == .roomsBusy || error == .timedOut {
            blockingError = nil
        }
        bannerMessage = error.plainWords
    }

    private func upsertSummary(from detail: DeskRoomDetail) {
        let summary = DeskRoomSummary(
            roomId: detail.roomId,
            roomRevision: detail.roomRevision,
            title: detail.title,
            lead: detail.lead,
            memberCount: detail.members.count,
            domains: detail.domains,
            parent: detail.parent,
            hasFolder: detail.folder != nil,
            pendingSubthread: detail.isUnconfirmedSubthread || !detail.pendingSubthreads.isEmpty
        )
        if let idx = rooms.firstIndex(where: { $0.roomId == detail.roomId }) {
            rooms[idx] = summary
        } else {
            rooms.append(summary)
        }
    }

    private func normalizeDomains(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            out.append(trimmed)
        }
        return out
    }

    private func trimmedOrNil(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
