import Foundation

// The native AppKit Memory window model, wording, and protocol
// (docs/plans/engine-join-memory.md, pull request 3).
// INACTIVE: the Desk window does not open this window until pull request 4,
// in True Convo Test only. This module knows nothing of EngineHelperClient or
// web content: it sees plain values and keeps human-only memory writes out of
// DeskHostProtocol and WebView JavaScript.

public enum DeskEngineMemoryTab: Int, CaseIterable, Equatable, Sendable {
    case inbox = 0
    case memories = 1
    case trash = 2
    case search = 3

    public var title: String {
        switch self {
        case .inbox: return "Inbox"
        case .memories: return "Memories"
        case .trash: return "Trash"
        case .search: return "Search"
        }
    }
}

public enum DeskEngineMemoryVaultState: Equatable, Sendable {
    case unknown
    case ready
    case missing
    case locked
    case unreadable
}

public enum DeskEngineMemoryDecideAction: String, Equatable, Sendable {
    case keep
    case edit
    case drop
}

public struct DeskEngineMemorySpace: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var kind: String

    public init(id: String, name: String, kind: String) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

public struct DeskEngineMemoryCounts: Equatable, Sendable {
    public var memories: Int
    public var inbox: Int
    public var trash: Int
    public var records: Int

    public init(memories: Int = 0, inbox: Int = 0, trash: Int = 0, records: Int = 0) {
        self.memories = memories
        self.inbox = inbox
        self.trash = trash
        self.records = records
    }
}

public struct DeskEngineMemoryOverview: Equatable, Sendable {
    public var vaultState: DeskEngineMemoryVaultState
    public var vaultRevision: Int?
    public var spaces: [DeskEngineMemorySpace]
    public var counts: DeskEngineMemoryCounts

    public init(vaultState: DeskEngineMemoryVaultState,
                vaultRevision: Int? = nil,
                spaces: [DeskEngineMemorySpace] = [],
                counts: DeskEngineMemoryCounts = DeskEngineMemoryCounts()) {
        self.vaultState = vaultState
        self.vaultRevision = vaultRevision
        self.spaces = spaces
        self.counts = counts
    }
}

public struct DeskEngineMemoryHistoryItem: Equatable, Sendable {
    public var text: String
    public var actor: String
    public var at: String

    public init(text: String, actor: String, at: String) {
        self.text = text
        self.actor = actor
        self.at = at
    }
}

public struct DeskEngineMemoryUndoOp: Equatable, Sendable, Identifiable {
    public var opId: String
    public var type: String
    public var at: String

    public var id: String { opId }

    public init(opId: String, type: String, at: String) {
        self.opId = opId
        self.type = type
        self.at = at
    }
}

public struct DeskEngineMemoryItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var space: String
    public var subject: String
    public var shares: [String]
    public var cloud: Bool
    public var sensitive: Bool
    public var labelKind: String
    public var labelDate: String
    public var quote: String
    public var keptAt: String
    public var pinned: Bool
    public var historyCount: Int
    public var latestUndoableOpId: String?

    public init(id: String,
                text: String,
                space: String,
                subject: String,
                shares: [String] = [],
                cloud: Bool = false,
                sensitive: Bool = false,
                labelKind: String = "owner said",
                labelDate: String = "",
                quote: String = "",
                keptAt: String = "",
                pinned: Bool = false,
                historyCount: Int = 0,
                latestUndoableOpId: String? = nil) {
        self.id = id
        self.text = text
        self.space = space
        self.subject = subject
        self.shares = shares
        self.cloud = cloud
        self.sensitive = sensitive
        self.labelKind = labelKind
        self.labelDate = labelDate
        self.quote = quote
        self.keptAt = keptAt
        self.pinned = pinned
        self.historyCount = historyCount
        self.latestUndoableOpId = latestUndoableOpId
    }
}

public struct DeskEngineMemoryList: Equatable, Sendable {
    public var vaultState: DeskEngineMemoryVaultState
    public var vaultRevision: Int?
    public var memories: [DeskEngineMemoryItem]
    public var truncated: Bool

    public init(vaultState: DeskEngineMemoryVaultState,
                vaultRevision: Int? = nil,
                memories: [DeskEngineMemoryItem] = [],
                truncated: Bool = false) {
        self.vaultState = vaultState
        self.vaultRevision = vaultRevision
        self.memories = memories
        self.truncated = truncated
    }
}

public struct DeskEngineMemoryDetail: Equatable, Sendable {
    public var vaultRevision: Int
    public var item: DeskEngineMemoryItem
    public var history: [DeskEngineMemoryHistoryItem]
    public var recentUndoableOps: [DeskEngineMemoryUndoOp]
    public var truncated: Bool

    public init(vaultRevision: Int,
                item: DeskEngineMemoryItem,
                history: [DeskEngineMemoryHistoryItem] = [],
                recentUndoableOps: [DeskEngineMemoryUndoOp] = [],
                truncated: Bool = false) {
        self.vaultRevision = vaultRevision
        self.item = item
        self.history = history
        self.recentUndoableOps = recentUndoableOps
        self.truncated = truncated
    }
}

public struct DeskEngineMemoryProposal: Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var text: String
    public var targets: [String]
    public var space: String?
    public var subject: String
    public var sensitive: Bool
    public var proposedBy: String
    public var quote: String
    public var source: String?
    public var sourceId: String?
    public var line: Int?
    public var sourceAt: String?
    public var createdAt: String

    public init(id: String,
                kind: String = "new",
                text: String,
                targets: [String] = [],
                space: String? = nil,
                subject: String,
                sensitive: Bool = false,
                proposedBy: String = "",
                quote: String,
                source: String? = nil,
                sourceId: String? = nil,
                line: Int? = nil,
                sourceAt: String? = nil,
                createdAt: String = "") {
        self.id = id
        self.kind = kind
        self.text = text
        self.targets = targets
        self.space = space
        self.subject = subject
        self.sensitive = sensitive
        self.proposedBy = proposedBy
        self.quote = quote
        self.source = source
        self.sourceId = sourceId
        self.line = line
        self.sourceAt = sourceAt
        self.createdAt = createdAt
    }
}

public enum DeskEngineMemoryProposalTargetsState: Equatable, Sendable {
    case none
    case loading
    case loaded([DeskEngineMemoryItem], missingIds: [String])
    case failed
}

public struct DeskEngineMemoryInbox: Equatable, Sendable {
    public var vaultState: DeskEngineMemoryVaultState
    public var vaultRevision: Int?
    public var proposals: [DeskEngineMemoryProposal]
    public var truncated: Bool

    public init(vaultState: DeskEngineMemoryVaultState,
                vaultRevision: Int? = nil,
                proposals: [DeskEngineMemoryProposal] = [],
                truncated: Bool = false) {
        self.vaultState = vaultState
        self.vaultRevision = vaultRevision
        self.proposals = proposals
        self.truncated = truncated
    }
}

public struct DeskEngineMemoryTrashItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var forgottenAt: String
    public var daysRemaining: Int
    public var forgetOpId: String?

    public init(id: String, text: String, forgottenAt: String, daysRemaining: Int, forgetOpId: String? = nil) {
        self.id = id
        self.text = text
        self.forgottenAt = forgottenAt
        self.daysRemaining = daysRemaining
        self.forgetOpId = forgetOpId
    }
}

public struct DeskEngineMemoryTrash: Equatable, Sendable {
    public var vaultState: DeskEngineMemoryVaultState
    public var vaultRevision: Int?
    public var items: [DeskEngineMemoryTrashItem]
    public var truncated: Bool

    public init(vaultState: DeskEngineMemoryVaultState,
                vaultRevision: Int? = nil,
                items: [DeskEngineMemoryTrashItem] = [],
                truncated: Bool = false) {
        self.vaultState = vaultState
        self.vaultRevision = vaultRevision
        self.items = items
        self.truncated = truncated
    }
}

public struct DeskEngineMemorySearchHit: Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var quote: String
    public var source: String
    public var sourceId: String
    public var line: Int?
    public var at: String
    public var space: String?
    public var confirmed: Bool
    public var cloud: Bool

    public init(id: String,
                text: String,
                quote: String,
                source: String,
                sourceId: String,
                line: Int? = nil,
                at: String,
                space: String? = nil,
                confirmed: Bool,
                cloud: Bool = false) {
        self.id = id
        self.text = text
        self.quote = quote
        self.source = source
        self.sourceId = sourceId
        self.line = line
        self.at = at
        self.space = space
        self.confirmed = confirmed
        self.cloud = cloud
    }
}

public struct DeskEngineMemorySearchResult: Equatable, Sendable {
    public var vaultState: DeskEngineMemoryVaultState
    public var vaultRevision: Int?
    public var abstained: Bool
    public var hits: [DeskEngineMemorySearchHit]
    public var truncated: Bool

    public init(vaultState: DeskEngineMemoryVaultState,
                vaultRevision: Int? = nil,
                abstained: Bool,
                hits: [DeskEngineMemorySearchHit] = [],
                truncated: Bool = false) {
        self.vaultState = vaultState
        self.vaultRevision = vaultRevision
        self.abstained = abstained
        self.hits = hits
        self.truncated = truncated
    }
}

public struct DeskEngineMemoryDecideOutcome: Equatable, Sendable {
    public var vaultRevision: Int
    /// Newest-first (reverse application order); empty on drop.
    public var undoableOpIds: [String]
    public var memory: DeskEngineMemoryItem?

    public init(vaultRevision: Int, undoableOpIds: [String], memory: DeskEngineMemoryItem? = nil) {
        self.vaultRevision = vaultRevision
        self.undoableOpIds = undoableOpIds
        self.memory = memory
    }
}

public struct DeskEngineMemoryWriteOutcome: Equatable, Sendable {
    public var vaultRevision: Int
    /// Newest-first; empty for non-undoable operations like restore.
    public var undoableOpIds: [String]
    public var memory: DeskEngineMemoryItem

    public init(vaultRevision: Int, undoableOpIds: [String], memory: DeskEngineMemoryItem) {
        self.vaultRevision = vaultRevision
        self.undoableOpIds = undoableOpIds
        self.memory = memory
    }
}

public struct DeskEngineMemoryForgetOutcome: Equatable, Sendable {
    public var vaultRevision: Int
    public var undoableOpIds: [String]

    public init(vaultRevision: Int, undoableOpIds: [String]) {
        self.vaultRevision = vaultRevision
        self.undoableOpIds = undoableOpIds
    }
}

public struct DeskEngineMemoryUndoOutcome: Equatable, Sendable {
    public var vaultRevision: Int
    public var undoneOpId: String

    public init(vaultRevision: Int, undoneOpId: String) {
        self.vaultRevision = vaultRevision
        self.undoneOpId = undoneOpId
    }
}

public struct DeskEngineMemoryPinOutcome: Equatable, Sendable {
    public var vaultRevision: Int
    public var memory: DeskEngineMemoryItem

    public init(vaultRevision: Int, memory: DeskEngineMemoryItem) {
        self.vaultRevision = vaultRevision
        self.memory = memory
    }
}

/// Plain error cases the Memory window handles without ever exposing raw errors.
public enum DeskEngineMemoryError: Error, Equatable, Sendable {
    case notSet
    case settingsRefused(DeskEngineMemorySettingsRefusal)
    case engineNotRunning
    case versionMismatch(seen: Int, expected: Int)
    case vaultMissing
    case vaultLocked
    case vaultUnreadable
    case revisionConflict
    case proposalNotFound
    case memoryNotFound
    case sensitiveRequiresSave
    case ruleRefused
    case couldNotAnswer
}

@MainActor
public protocol DeskEngineMemoryProviding: AnyObject {
    func overview() async -> Result<DeskEngineMemoryOverview, DeskEngineMemoryError>
    func listMemories(space: String?) async -> Result<DeskEngineMemoryList, DeskEngineMemoryError>
    func memoryDetail(id: String) async -> Result<DeskEngineMemoryDetail, DeskEngineMemoryError>
    func inbox() async -> Result<DeskEngineMemoryInbox, DeskEngineMemoryError>
    func trash() async -> Result<DeskEngineMemoryTrash, DeskEngineMemoryError>
    func search(query: String, space: String?) async -> Result<DeskEngineMemorySearchResult, DeskEngineMemoryError>
    func decide(expectedRevision: Int,
                proposalId: String,
                action: DeskEngineMemoryDecideAction,
                text: String?,
                space: String?,
                subject: String?,
                save: Bool) async -> Result<DeskEngineMemoryDecideOutcome, DeskEngineMemoryError>
    func correct(expectedRevision: Int, memoryId: String, text: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>
    func forget(expectedRevision: Int, memoryId: String) async -> Result<DeskEngineMemoryForgetOutcome, DeskEngineMemoryError>
    func restore(expectedRevision: Int, memoryId: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>
    func undo(expectedRevision: Int, opId: String) async -> Result<DeskEngineMemoryUndoOutcome, DeskEngineMemoryError>
    func allowCloud(expectedRevision: Int, memoryId: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>
    func share(expectedRevision: Int, memoryId: String, spaceId: String) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>
    func move(expectedRevision: Int, memoryId: String, spaceId: String, subject: String?) async -> Result<DeskEngineMemoryWriteOutcome, DeskEngineMemoryError>
    func pin(expectedRevision: Int, memoryId: String, pinned: Bool) async -> Result<DeskEngineMemoryPinOutcome, DeskEngineMemoryError>
    func retryEngine() async
}

/// Plain-English copy for the Memory window (docs/plans/engine-join-memory.md,
/// "When It Goes Wrong"). Never shows raw errors, stack traces, or paths.
public enum DeskEngineMemoryWording {
    public static let windowTitle = "Memory"
    public static let openButton = "Memory…"
    public static let refreshButton = "Refresh"
    public static let retryButton = "Retry"
    public static let undoButton = "Undo"
    public static let searchButton = "Search"
    public static let allSpacesTitle = "All Spaces"

    public static let keepButton = "Keep"
    public static let saveSensitiveButton = "Save Sensitive"
    public static let retireButton = "Retire"
    public static let retireSensitiveButton = "Retire Sensitive"
    public static let editKeepButton = "Edit & Keep"
    public static let editSaveSensitiveButton = "Edit & Save Sensitive"
    public static let dropButton = "Drop"
    public static let saveEditButton = "Save Edit"
    public static let pinButton = "Pin"
    public static let unpinButton = "Unpin"
    public static let allowCloudButton = "Allow Cloud Use"
    public static let cloudAllowedLabel = "Cloud Allowed"
    public static let shareButton = "Share"
    public static let moveButton = "Move"
    public static let forgetButton = "Forget"
    public static let restoreButton = "Restore"
    public static let undoForgetButton = "Undo Forget"

    public static let inventedCaveat = "These memories come from an isolated test safe for invented data only. Your real memory safe is never opened here."
    public static let notSet = "Not set up yet. Set a test memory safe in True Convo Test settings to use Memory."
    public static let notConnected = "Engine memory is not connected. Press Retry to try again."
    public static let engineStoppedStale = "Engine stopped — showing the last loaded list. Press Retry to reconnect."
    public static let vaultMissing = "No memory safe at this path yet — initialize the test vault once before saving."
    public static let emptyVault = "No memories saved yet. Proposals from your agents will appear here for your Keep, Edit, or Drop."
    public static let emptyInbox = "No proposals waiting for review."
    public static let emptyMemories = "No kept memories in this space yet."
    public static let emptyTrash = "Trash is empty. Forgotten memories stay here for 30 days."
    public static let searchPrompt = "Enter a word or phrase to search confirmed memories and recent notes."
    public static let searchNoMatch = "No verified record matched that search."
    public static let vaultLocked = "Your memory safe is locked because its Mac Keychain key could not be read. Nothing was changed or reset. Press Retry after unlocking, or restore with your recovery key."
    public static let vaultUnreadable = "Your memory safe could not be opened. Nothing was changed or reset."
    public static let revisionConflict = "Memory updated elsewhere — review the latest item and try again."
    public static let removedWithDraft = "The item you were editing was removed elsewhere. Your typed draft is kept below so you can copy or review it."
    public static let proposalGone = "That proposal is no longer waiting in your inbox."
    public static let memoryGone = "That memory could not be found."
    public static let sensitiveRequiresSave = "This sensitive memory requires clicking Save Sensitive to confirm."
    public static let ruleRefused = "The memory rules did not allow that change."
    public static let couldNotAnswer = "The engine could not complete that request. Press Refresh and try again."
    public static let truncatedNote = "Some items are not shown."
    public static let pickAnItem = "Pick an item on the left to inspect or update it."

    public static func versionMismatch(seen: Int, expected: Int) -> String {
        "Engine version \(seen) does not match this app's version \(expected). Nothing was changed."
    }

    public static func settingsRefused(_ reason: DeskEngineMemorySettingsRefusal) -> String {
        switch reason {
        case .invalidPath:
            return "Engine memory is not connected — set valid test vault and memory database paths."
        case .realVault:
            return "True Convo Test will not open your real memory vault. Set a separate test vault folder."
        case .realMemoryDb:
            return "True Convo Test will not open your real memory database. Set a separate test memory database path."
        case .realKeychain:
            return "True Convo Test cannot use the real Keychain key mode."
        }
    }

    public static func proposalRow(_ proposal: DeskEngineMemoryProposal) -> String {
        var prefix = ""
        if proposal.sensitive { prefix += "[Sensitive] " }
        switch proposal.kind {
        case "update", "correct": prefix += "[Update] "
        case "merge": prefix += "[Merge] "
        case "retire": prefix += "[Retire] "
        default: break
        }
        let whereWhen = provenanceLine(source: proposal.source, sourceId: proposal.sourceId, line: proposal.line, at: proposal.sourceAt ?? proposal.createdAt)
        return "\(prefix)\(singleLine(proposal.text))\n\(whereWhen)"
    }

    public static func memoryRow(_ item: DeskEngineMemoryItem) -> String {
        var tags: [String] = [item.space, item.subject]
        if item.pinned { tags.append("pinned") }
        if item.cloud { tags.append("cloud allowed") } else { tags.append("local only") }
        if item.sensitive { tags.append("sensitive") }
        return "\(singleLine(item.text))\n\(tags.joined(separator: " · "))"
    }

    public static func trashRow(_ item: DeskEngineMemoryTrashItem) -> String {
        let days = item.daysRemaining == 1 ? "1 day left" : "\(item.daysRemaining) days left"
        return "\(singleLine(item.text))\nIn Trash · \(days)"
    }

    public static func searchRow(_ hit: DeskEngineMemorySearchHit) -> String {
        let tag = hit.confirmed ? "Confirmed" : "Unconfirmed note"
        let space = hit.space.map { " · \($0)" } ?? ""
        return "[\(tag)] \(singleLine(hit.text))\n\(provenanceLine(source: hit.source, sourceId: hit.sourceId, line: hit.line, at: hit.at))\(space)"
    }

    public static func proposalDetail(_ proposal: DeskEngineMemoryProposal,
                                      targetsState: DeskEngineMemoryProposalTargetsState = .none) -> String {
        var lines: [String] = []
        lines.append(proposal.sensitive ? "Sensitive proposal (\(proposal.kind))" : "Proposal (\(proposal.kind))")
        lines.append("Proposed memory: \(proposal.text)")
        if !proposal.targets.isEmpty {
            switch targetsState {
            case .loading:
                lines.append("Affects saved memory: Loading affected saved memory…")
            case .failed:
                lines.append("Affects saved memory: Could not load affected saved memory. Press Refresh to try again.")
            case .loaded(let items, let missingIds):
                let total = items.count + missingIds.count
                lines.append(total == 1 ? "Affects saved memory:" : "Affects saved memories:")
                for item in items {
                    lines.append("• \(item.text) (\(item.space) · \(item.subject))")
                }
                for missingId in missingIds {
                    lines.append("• Saved memory \(missingId) is no longer in saved memories.")
                }
            case .none:
                lines.append("Affects saved memory: \(proposal.targets.joined(separator: ", "))")
            }
        }
        lines.append("Exact quote: \"\(proposal.quote)\"")
        lines.append("Source: \(provenanceLine(source: proposal.source, sourceId: proposal.sourceId, line: proposal.line, at: proposal.sourceAt))")
        if !proposal.createdAt.isEmpty {
            lines.append("Proposed on: \(shortDate(proposal.createdAt))")
        }
        if let space = proposal.space {
            lines.append("Space: \(space) · Subject: \(proposal.subject)")
        } else if proposal.kind == "new" || proposal.kind == "merge" {
            lines.append("Space: Not set yet — pick a space below before keeping · Subject: \(proposal.subject)")
        } else {
            lines.append("Subject: \(proposal.subject)")
        }
        if !proposal.proposedBy.isEmpty {
            lines.append("Proposed by: \(proposal.proposedBy)")
        }
        return lines.joined(separator: "\n")
    }

    public static func memoryDetail(_ item: DeskEngineMemoryItem, detail: DeskEngineMemoryDetail?) -> String {
        var lines: [String] = []
        lines.append(item.text)
        var meta: [String] = ["Space: \(item.space)", "Subject: \(item.subject)", item.cloud ? "Cloud allowed" : "Local only"]
        if item.pinned { meta.append("Pinned") }
        if item.sensitive { meta.append("Sensitive") }
        lines.append(meta.joined(separator: " · "))
        if !item.shares.isEmpty {
            lines.append("Shared with: \(item.shares.joined(separator: ", "))")
        }
        if !item.labelDate.isEmpty {
            lines.append("Provenance: \(item.labelKind) on \(item.labelDate)")
        }
        if !item.quote.isEmpty {
            lines.append("Exact quote: \"\(item.quote)\"")
        }
        if let detail, !detail.history.isEmpty {
            lines.append("")
            lines.append("Correction history:")
            for entry in detail.history {
                lines.append("• \(shortDate(entry.at)) (\(entry.actor)): \(entry.text)")
            }
            if detail.truncated {
                lines.append(truncatedNote)
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func trashDetail(_ item: DeskEngineMemoryTrashItem) -> String {
        let days = item.daysRemaining == 1 ? "1 day remaining" : "\(item.daysRemaining) days remaining"
        return """
        In Trash (\(days))
        \(item.text)
        Forgotten on: \(shortDate(item.forgottenAt))

        Use Restore to bring this memory back, or Undo Forget to reverse the forget step directly.
        """
    }

    public static func searchDetail(_ hit: DeskEngineMemorySearchHit) -> String {
        var lines: [String] = []
        lines.append(hit.confirmed ? "Confirmed memory" : "Unconfirmed note")
        lines.append(hit.text)
        lines.append("Exact quote: \"\(hit.quote)\"")
        lines.append("Source: \(provenanceLine(source: hit.source, sourceId: hit.sourceId, line: hit.line, at: hit.at))")
        if let space = hit.space {
            lines.append("Space: \(space) · \(hit.cloud ? "Cloud allowed" : "Local only")")
        }
        return lines.joined(separator: "\n")
    }

    static func provenanceLine(source: String?, sourceId: String?, line: Int?, at: String?) -> String {
        var parts: [String] = []
        if let source, !source.isEmpty {
            if let sourceId, !sourceId.isEmpty {
                parts.append("\(source) \(sourceId)")
            } else {
                parts.append(source)
            }
        }
        if let line { parts.append("line \(line)") }
        if let at, !at.isEmpty { parts.append(shortDate(at)) }
        return parts.isEmpty ? "Source record unavailable" : parts.joined(separator: " · ")
    }

    static func shortDate(_ iso: String) -> String {
        iso.count >= 10 ? String(iso.prefix(10)) : iso
    }

    static func singleLine(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return first.count > 100 ? String(first.prefix(99)) + "…" : first
    }
}

/// Testable state machine for the native AppKit Memory window.
/// Preserves unsaved `draftText` across `revisionConflict` and helper crashes,
/// disables writes when locked/unreadable/missing/mismatched/stale, and never
/// auto-restarts on failure.
@MainActor
public final class DeskEngineMemoryModel {
    public private(set) var activeTab: DeskEngineMemoryTab = .inbox
    public private(set) var selectedSpaceId: String? = nil
    public private(set) var vaultState: DeskEngineMemoryVaultState = .unknown
    public private(set) var vaultRevision: Int? = nil
    public private(set) var spaces: [DeskEngineMemorySpace] = []
    public private(set) var counts = DeskEngineMemoryCounts()
    public private(set) var proposals: [DeskEngineMemoryProposal] = []
    public private(set) var memories: [DeskEngineMemoryItem] = []
    public private(set) var trashItems: [DeskEngineMemoryTrashItem] = []
    public private(set) var searchQuery: String = ""
    public private(set) var searchResult: DeskEngineMemorySearchResult? = nil
    public private(set) var selectedId: String? = nil
    public private(set) var selectedMemoryDetail: DeskEngineMemoryDetail? = nil
    public private(set) var selectedProposalTargetsState: DeskEngineMemoryProposalTargetsState = .none
    /// Space chosen in the Inbox review pane for a space-less `new` or `merge` proposal.
    public private(set) var selectedProposalSpaceId: String? = nil
    public private(set) var listTruncated = false
    public private(set) var hasLoaded = false
    public private(set) var isStale = false
    public private(set) var isBusy = false
    public private(set) var hasVersionMismatch = false
    public private(set) var offersRetry = false
    public private(set) var notice: String? = nil
    /// Draft text in the edit box; preserved across `revisionConflict` and helper crash.
    public private(set) var draftText: String = ""
    /// Vault revision the current draft was loaded from; stays pinned across non-conflict
    /// refreshes while the draft has unsaved edits so Save Edit never silently overwrites
    /// concurrent changes.
    public private(set) var draftBaseRevision: Int? = nil
    /// True when the item being edited disappeared on refresh while `draftText` is non-empty,
    /// so the window keeps the draft box visible for review and copy.
    public private(set) var hasOrphanedDraft = false
    /// Newest-first stack of undoable op IDs from this session's mutations.
    public private(set) var undoStack: [String] = []
    public var onChange: (@MainActor () -> Void)?

    private var draftBaseText: String = ""
    /// Monotonic token so stale in-flight target lookups from an earlier selection never overwrite newer state.
    private var proposalTargetLoadToken = 0
    /// Op IDs already undone, superseded by restore, or refused as non-undoable so loaded lists never offer them again.
    private var unavailableUndoOpIds: Set<String> = []
    private let provider: DeskEngineMemoryProviding

    public init(provider: DeskEngineMemoryProviding) {
        self.provider = provider
    }

    public var writesEnabled: Bool {
        vaultState == .ready && vaultRevision != nil && !isStale && !isBusy && !hasVersionMismatch
    }

    /// The next op ID that `undoLast()` will undo: prefers this session's newest mutation
    /// (`undoStack`), and falls back to undoable ops already loaded for the selected memory
    /// or trashed item so changes made before this window opened can still be undone.
    public var nextUndoableOpId: String? {
        if let opId = undoStack.first(where: { !unavailableUndoOpIds.contains($0) }) {
            return opId
        }
        if let selected = selectedMemory {
            if let detail = selectedMemoryDetail, detail.item.id == selected.id {
                if let opId = detail.recentUndoableOps.first(where: { !unavailableUndoOpIds.contains($0.opId) })?.opId {
                    return opId
                }
            } else if let opId = selected.latestUndoableOpId, !unavailableUndoOpIds.contains(opId) {
                return opId
            }
        }
        if let opId = selectedTrashItem?.forgetOpId, !unavailableUndoOpIds.contains(opId) {
            return opId
        }
        return nil
    }

    public var canUndo: Bool {
        writesEnabled && nextUndoableOpId != nil
    }

    /// True when the selected Inbox proposal needs the owner to pick a destination space before keeping.
    public var selectedProposalNeedsSpace: Bool {
        guard let proposal = selectedProposal else { return false }
        return proposal.space == nil && (proposal.kind == "new" || proposal.kind == "merge")
    }

    /// True only when writes are enabled, all named target memories have been loaded (with none missing),
    /// and any space-less `new`/`merge` proposal has a valid destination space picked.
    public var canAcceptSelectedProposal: Bool {
        guard writesEnabled, let proposal = selectedProposal else { return false }
        if selectedProposalNeedsSpace {
            guard let picked = selectedProposalSpaceId, spaces.contains(where: { $0.id == picked }) else { return false }
        }
        if proposal.targets.isEmpty { return proposal.kind == "new" }
        if case .loaded(_, let missingIds) = selectedProposalTargetsState {
            return missingIds.isEmpty
        }
        return false
    }

    public func selectProposalSpace(_ spaceId: String?) {
        guard selectedProposalSpaceId != spaceId else { return }
        selectedProposalSpaceId = spaceId
        onChange?()
    }

    public var selectedProposal: DeskEngineMemoryProposal? {
        guard activeTab == .inbox, let selectedId else { return nil }
        return proposals.first { $0.id == selectedId }
    }

    public var selectedMemory: DeskEngineMemoryItem? {
        guard activeTab == .memories, let selectedId else { return nil }
        return memories.first { $0.id == selectedId }
    }

    public var selectedTrashItem: DeskEngineMemoryTrashItem? {
        guard activeTab == .trash, let selectedId else { return nil }
        return trashItems.first { $0.id == selectedId }
    }

    public var selectedSearchHit: DeskEngineMemorySearchHit? {
        guard activeTab == .search, let selectedId else { return nil }
        return searchResult?.hits.first { $0.id == selectedId }
    }

    /// Plain empty-state text for the active tab, or `nil` when items exist or an error/loading state applies.
    public var emptyStateText: String? {
        guard hasLoaded, !isStale, !hasVersionMismatch else { return nil }
        if vaultState == .missing { return DeskEngineMemoryWording.vaultMissing }
        guard vaultState == .ready else { return nil }
        if counts.memories == 0 && counts.inbox == 0 && (activeTab == .inbox || activeTab == .memories) {
            return DeskEngineMemoryWording.emptyVault
        }
        switch activeTab {
        case .inbox:
            return proposals.isEmpty ? DeskEngineMemoryWording.emptyInbox : nil
        case .memories:
            return memories.isEmpty ? DeskEngineMemoryWording.emptyMemories : nil
        case .trash:
            return trashItems.isEmpty ? DeskEngineMemoryWording.emptyTrash : nil
        case .search:
            if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return DeskEngineMemoryWording.searchPrompt
            }
            if let result = searchResult, result.abstained || result.hits.isEmpty {
                return DeskEngineMemoryWording.searchNoMatch
            }
            return nil
        }
    }

    public func setDraftText(_ text: String) {
        guard draftText != text else { return }
        draftText = text
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hasOrphanedDraft = false
        }
        onChange?()
    }

    public func selectTab(_ tab: DeskEngineMemoryTab) async {
        guard !isBusy, activeTab != tab else { return }
        activeTab = tab
        selectedId = nil
        selectedMemoryDetail = nil
        selectedProposalSpaceId = nil
        resetProposalTargets()
        clearDraft()
        onChange?()
        await refresh(preserveDraft: false)
    }

    public func selectSpace(_ spaceId: String?) async {
        guard !isBusy, selectedSpaceId != spaceId else { return }
        selectedSpaceId = spaceId
        if activeTab == .memories || activeTab == .search {
            selectedId = nil
            selectedMemoryDetail = nil
            selectedProposalSpaceId = nil
            resetProposalTargets()
            clearDraft()
        }
        onChange?()
        await refresh(preserveDraft: false)
    }

    public func selectItem(_ id: String?) async {
        guard !isBusy, selectedId != id else { return }
        selectedId = id
        selectedMemoryDetail = nil
        selectedProposalSpaceId = nil
        resetProposalTargets()
        hasOrphanedDraft = false
        if let id {
            switch activeTab {
            case .inbox:
                let proposal = proposals.first { $0.id == id }
                if let proposal, proposal.space == nil, proposal.kind == "new" || proposal.kind == "merge" {
                    selectedProposalSpaceId = spaces.first?.id
                }
                if proposal?.kind == "retire" {
                    clearDraft()
                } else {
                    let loaded = proposal?.text ?? ""
                    draftText = loaded
                    draftBaseText = loaded
                    draftBaseRevision = vaultRevision
                }
                if let proposal, !proposal.targets.isEmpty {
                    isBusy = true
                    onChange?()
                    defer {
                        isBusy = false
                        onChange?()
                    }
                    await loadProposalTargets(for: proposal)
                    return
                }
            case .memories:
                let loaded = memories.first { $0.id == id }?.text ?? ""
                draftText = loaded
                draftBaseText = loaded
                draftBaseRevision = vaultRevision
                isBusy = true
                onChange?()
                defer {
                    isBusy = false
                    onChange?()
                }
                await loadMemoryDetail(id: id)
                return
            case .trash, .search:
                clearDraft()
            }
        } else {
            clearDraft()
        }
        onChange?()
    }

    /// Reloads overview and the active tab. Preserves `draftText` when `preserveDraft` is true
    /// (default), so refreshes, `revisionConflict`, and helper crashes never discard user edits.
    /// `rebaseDirtyDraft` is true only after a draft-submitting action (`Save Edit` / `Edit & Keep`)
    /// hit `revisionConflict` and showed the latest item for intentional retry.
    public func refresh(preserveDraft: Bool = true,
                        keepNotice: String? = nil,
                        rebaseDirtyDraft: Bool = false) async {
        guard !isBusy else { return }
        isBusy = true
        onChange?()
        defer {
            isBusy = false
            onChange?()
        }

        let overviewResult = await provider.overview()
        let ov: DeskEngineMemoryOverview
        switch overviewResult {
        case .failure(let error):
            applyError(error, preserveDraft: preserveDraft, markStaleOnRefreshFailure: true)
            return
        case .success(let loaded):
            ov = loaded
        }

        let effectiveSpaceId: String? = (ov.vaultState == .ready
            && selectedSpaceId != nil
            && !ov.spaces.contains(where: { $0.id == selectedSpaceId }))
            ? nil
            : selectedSpaceId

        func commitOverview() {
            vaultState = ov.vaultState
            vaultRevision = ov.vaultRevision
            spaces = ov.spaces
            counts = ov.counts
            selectedSpaceId = effectiveSpaceId
            hasLoaded = true
            isStale = false
            hasVersionMismatch = false
            offersRetry = false
            // For `.missing`, `emptyStateText` displays `vaultMissing`, avoiding duplicate banners.
            notice = keepNotice
        }

        switch activeTab {
        case .inbox:
            switch await provider.inbox() {
            case .success(let res):
                commitOverview()
                vaultState = res.vaultState
                vaultRevision = res.vaultRevision
                proposals = res.proposals
                listTruncated = res.truncated
                if let sel = selectedId {
                    if let current = proposals.first(where: { $0.id == sel }) {
                        hasOrphanedDraft = false
                        if current.kind == "retire" {
                            clearDraft()
                        } else {
                            let isDirty = draftText != draftBaseText
                            if !preserveDraft || !isDirty {
                                draftText = current.text
                                draftBaseText = current.text
                                draftBaseRevision = vaultRevision
                            } else if rebaseDirtyDraft {
                                // Owner's draft save just hit revisionConflict and reloaded the latest item; rebase for intentional retry.
                                draftBaseText = current.text
                                draftBaseRevision = vaultRevision
                            }
                        }
                        if current.space == nil && (current.kind == "new" || current.kind == "merge") {
                            if let picked = selectedProposalSpaceId, spaces.contains(where: { $0.id == picked }) {
                                // Keep the owner's chosen destination space across refresh.
                            } else {
                                selectedProposalSpaceId = spaces.first?.id
                            }
                        } else {
                            selectedProposalSpaceId = nil
                        }
                        if current.targets.isEmpty {
                            resetProposalTargets()
                        } else {
                            await loadProposalTargets(for: current)
                        }
                    } else {
                        let hadUserEdits = draftText != draftBaseText
                        let keepOrphan = preserveDraft
                            && !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && (hadUserEdits || rebaseDirtyDraft)
                        selectedId = nil
                        selectedProposalSpaceId = nil
                        resetProposalTargets()
                        if keepOrphan {
                            hasOrphanedDraft = true
                            draftBaseRevision = nil
                        } else {
                            clearDraft()
                        }
                    }
                } else if !preserveDraft {
                    resetProposalTargets()
                    clearDraft()
                }
            case .failure(let error):
                applyError(error, preserveDraft: preserveDraft, markStaleOnRefreshFailure: true)
                return
            }
        case .memories:
            switch await provider.listMemories(space: effectiveSpaceId) {
            case .success(let res):
                commitOverview()
                vaultState = res.vaultState
                vaultRevision = res.vaultRevision
                memories = res.memories
                listTruncated = res.truncated
                if let sel = selectedId {
                    if let current = memories.first(where: { $0.id == sel }) {
                        hasOrphanedDraft = false
                        let isDirty = draftText != draftBaseText
                        if !preserveDraft || !isDirty {
                            draftText = current.text
                            draftBaseText = current.text
                            draftBaseRevision = vaultRevision
                        } else if rebaseDirtyDraft {
                            // Owner's draft save just hit revisionConflict and reloaded the latest item; rebase for intentional retry.
                            draftBaseText = current.text
                            draftBaseRevision = vaultRevision
                        }
                        await loadMemoryDetail(id: sel)
                    } else {
                        let hadUserEdits = draftText != draftBaseText
                        let keepOrphan = preserveDraft
                            && !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && (hadUserEdits || rebaseDirtyDraft)
                        selectedId = nil
                        selectedMemoryDetail = nil
                        if keepOrphan {
                            hasOrphanedDraft = true
                            draftBaseRevision = nil
                        } else {
                            clearDraft()
                        }
                    }
                } else if !preserveDraft {
                    clearDraft()
                }
            case .failure(let error):
                applyError(error, preserveDraft: preserveDraft, markStaleOnRefreshFailure: true)
                return
            }
        case .trash:
            switch await provider.trash() {
            case .success(let res):
                commitOverview()
                vaultState = res.vaultState
                vaultRevision = res.vaultRevision
                trashItems = res.items
                listTruncated = res.truncated
                if let sel = selectedId, !trashItems.contains(where: { $0.id == sel }) {
                    selectedId = nil
                }
            case .failure(let error):
                applyError(error, preserveDraft: preserveDraft, markStaleOnRefreshFailure: true)
                return
            }
        case .search:
            let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                commitOverview()
                searchResult = nil
                selectedId = nil
                listTruncated = false
            } else {
                switch await provider.search(query: trimmed, space: effectiveSpaceId) {
                case .success(let res):
                    commitOverview()
                    vaultState = res.vaultState
                    vaultRevision = res.vaultRevision
                    searchResult = res
                    listTruncated = res.truncated
                    if let sel = selectedId, !res.hits.contains(where: { $0.id == sel }) {
                        selectedId = nil
                    }
                case .failure(let error):
                    applyError(error, preserveDraft: preserveDraft, markStaleOnRefreshFailure: true)
                    return
                }
            }
        }

        if notice == nil && listTruncated {
            notice = DeskEngineMemoryWording.truncatedNote
        }
    }

    public func runSearch(query: String) async {
        guard !isBusy else { return }
        searchQuery = query
        if activeTab != .search {
            activeTab = .search
            selectedId = nil
            selectedMemoryDetail = nil
            resetProposalTargets()
            clearDraft()
        } else {
            hasOrphanedDraft = false
        }
        await refresh(preserveDraft: false)
    }

    /// Manual Retry button: asks the provider to restart once, then refreshes.
    public func retry() async {
        guard !isBusy else { return }
        isBusy = true
        onChange?()
        await provider.retryEngine()
        isBusy = false
        await refresh(preserveDraft: true)
    }

    // MARK: - Human-only write actions

    public func keepProposal(id: String, space: String? = nil, explicitSave: Bool = false) async {
        let resolvedSpace = resolvedSpaceForProposal(id: id, explicitSpace: space)
        guard let rev = readyRevision(),
              proposalTargetsReady(for: id),
              proposalSpaceReady(for: id, resolvedSpace: resolvedSpace) else { return }
        await performWrite(clearDraftOnSuccess: true) {
            switch await self.provider.decide(expectedRevision: rev, proposalId: id, action: .keep, text: nil, space: resolvedSpace, subject: nil, save: explicitSave) {
            case .success(let out):
                self.recordUndoable(out.undoableOpIds)
                self.vaultRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func editProposal(id: String, text: String, space: String? = nil, subject: String? = nil, explicitSave: Bool = false) async {
        guard proposals.first(where: { $0.id == id })?.kind != "retire" else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let rev = (selectedId == id ? draftExpectedRevision() : readyRevision())
        let resolvedSpace = resolvedSpaceForProposal(id: id, explicitSpace: space)
        guard !trimmed.isEmpty,
              let rev,
              proposalTargetsReady(for: id),
              proposalSpaceReady(for: id, resolvedSpace: resolvedSpace) else { return }
        await performWrite(clearDraftOnSuccess: true, rebaseDraftOnConflict: selectedId == id) {
            switch await self.provider.decide(expectedRevision: rev, proposalId: id, action: .edit, text: trimmed, space: resolvedSpace, subject: subject, save: explicitSave) {
            case .success(let out):
                self.recordUndoable(out.undoableOpIds)
                self.vaultRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func dropProposal(id: String) async {
        guard let rev = readyRevision() else { return }
        await performWrite(clearDraftOnSuccess: true) {
            switch await self.provider.decide(expectedRevision: rev, proposalId: id, action: .drop, text: nil, space: nil, subject: nil, save: false) {
            case .success(let out):
                self.recordUndoable(out.undoableOpIds)
                self.vaultRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func correctSelectedMemory(text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = selectedMemory?.id, !trimmed.isEmpty, let rev = draftExpectedRevision() else { return }
        await performWrite(clearDraftOnSuccess: false, rebaseDraftOnConflict: true) {
            switch await self.provider.correct(expectedRevision: rev, memoryId: id, text: trimmed) {
            case .success(let out):
                self.recordUndoable(out.undoableOpIds)
                self.vaultRevision = out.vaultRevision
                self.draftText = out.memory.text
                self.draftBaseText = out.memory.text
                self.draftBaseRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func forgetSelectedMemory() async {
        guard let id = selectedMemory?.id, let rev = readyRevision() else { return }
        await performWrite(clearDraftOnSuccess: true) {
            switch await self.provider.forget(expectedRevision: rev, memoryId: id) {
            case .success(let out):
                self.recordUndoable(out.undoableOpIds)
                self.vaultRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func pinSelectedMemory(_ pinned: Bool) async {
        guard let id = selectedMemory?.id, let rev = readyRevision() else { return }
        await performWrite(clearDraftOnSuccess: false) {
            switch await self.provider.pin(expectedRevision: rev, memoryId: id, pinned: pinned) {
            case .success(let out):
                self.vaultRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func allowCloudSelectedMemory() async {
        guard let id = selectedMemory?.id, let rev = readyRevision() else { return }
        await performWrite(clearDraftOnSuccess: false) {
            switch await self.provider.allowCloud(expectedRevision: rev, memoryId: id) {
            case .success(let out):
                self.recordUndoable(out.undoableOpIds)
                self.vaultRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func shareSelectedMemory(spaceId: String) async {
        guard let memory = selectedMemory,
              memory.space != spaceId,
              !memory.shares.contains(spaceId),
              let rev = readyRevision() else { return }
        await performWrite(clearDraftOnSuccess: false) {
            switch await self.provider.share(expectedRevision: rev, memoryId: memory.id, spaceId: spaceId) {
            case .success(let out):
                self.recordUndoable(out.undoableOpIds)
                self.vaultRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func moveSelectedMemory(spaceId: String, subject: String? = nil) async {
        guard let id = selectedMemory?.id, let rev = readyRevision() else { return }
        await performWrite(clearDraftOnSuccess: false) {
            switch await self.provider.move(expectedRevision: rev, memoryId: id, spaceId: spaceId, subject: subject) {
            case .success(let out):
                self.recordUndoable(out.undoableOpIds)
                self.vaultRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func restoreTrashedMemory(id: String) async {
        guard let rev = readyRevision() else { return }
        let matchedForgetOpId = trashItems.first(where: { $0.id == id })?.forgetOpId
        await performWrite(clearDraftOnSuccess: false) {
            switch await self.provider.restore(expectedRevision: rev, memoryId: id) {
            case .success(let out):
                // restore is not undoable in packages/memory-spaces; undoableOpIds is empty,
                // and any matching forgetOpId is now superseded and must not block undoStack.
                if let matchedForgetOpId {
                    self.unavailableUndoOpIds.insert(matchedForgetOpId)
                    self.undoStack.removeAll { $0 == matchedForgetOpId }
                }
                self.recordUndoable(out.undoableOpIds)
                self.vaultRevision = out.vaultRevision
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    public func undoTrashedForget(item: DeskEngineMemoryTrashItem) async {
        guard let forgetOpId = item.forgetOpId else { return }
        await undo(opId: forgetOpId)
    }

    public func undoLast() async {
        guard let opId = nextUndoableOpId else { return }
        await undo(opId: opId)
    }

    public func undo(opId: String) async {
        guard let rev = readyRevision() else { return }
        await performWrite(clearDraftOnSuccess: false) {
            switch await self.provider.undo(expectedRevision: rev, opId: opId) {
            case .success(let out):
                self.vaultRevision = out.vaultRevision
                self.unavailableUndoOpIds.insert(out.undoneOpId)
                self.undoStack.removeAll { $0 == out.undoneOpId }
                return .success(())
            case .failure(.ruleRefused):
                // Un-undoable op (e.g. superseded by a later restore or edit): mark unavailable so it never blocks earlier ops.
                self.unavailableUndoOpIds.insert(opId)
                self.undoStack.removeAll { $0 == opId }
                return .failure(.ruleRefused)
            case .failure(.memoryNotFound):
                self.unavailableUndoOpIds.insert(opId)
                self.undoStack.removeAll { $0 == opId }
                return .failure(.memoryNotFound)
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    // MARK: - Helpers

    private func clearDraft() {
        draftText = ""
        draftBaseText = ""
        draftBaseRevision = nil
        hasOrphanedDraft = false
    }

    private func readyRevision() -> Int? {
        guard writesEnabled, let rev = vaultRevision else { return nil }
        return rev
    }

    private func draftExpectedRevision() -> Int? {
        guard let current = readyRevision() else { return nil }
        return draftBaseRevision ?? current
    }

    private func recordUndoable(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            unavailableUndoOpIds.remove(id)
        }
        // `ids` arrives newest-first from the helper; prepend so `undoStack.first` is always newest.
        undoStack.insert(contentsOf: ids, at: 0)
    }

    private func resolvedSpaceForProposal(id: String, explicitSpace: String?) -> String? {
        if let explicitSpace, !explicitSpace.isEmpty { return explicitSpace }
        guard let proposal = proposals.first(where: { $0.id == id }),
              proposal.space == nil,
              proposal.kind == "new" || proposal.kind == "merge",
              selectedId == id else { return nil }
        return selectedProposalSpaceId
    }

    private func proposalSpaceReady(for proposalId: String, resolvedSpace: String?) -> Bool {
        guard let proposal = proposals.first(where: { $0.id == proposalId }) else { return true }
        guard proposal.space == nil && (proposal.kind == "new" || proposal.kind == "merge") else { return true }
        guard let resolvedSpace, !resolvedSpace.isEmpty else { return false }
        return spaces.isEmpty || spaces.contains(where: { $0.id == resolvedSpace })
    }

    private func resetProposalTargets() {
        proposalTargetLoadToken += 1
        selectedProposalTargetsState = .none
    }

    private func proposalTargetsReady(for proposalId: String) -> Bool {
        guard let proposal = proposals.first(where: { $0.id == proposalId }) else { return true }
        if proposal.targets.isEmpty { return proposal.kind == "new" }
        guard activeTab == .inbox, selectedId == proposalId else { return false }
        if case .loaded(_, let missingIds) = selectedProposalTargetsState {
            return missingIds.isEmpty
        }
        return false
    }

    private func loadProposalTargets(for proposal: DeskEngineMemoryProposal) async {
        guard !proposal.targets.isEmpty else {
            resetProposalTargets()
            onChange?()
            return
        }
        proposalTargetLoadToken += 1
        let token = proposalTargetLoadToken
        selectedProposalTargetsState = .loading
        onChange?()

        var loaded: [DeskEngineMemoryItem] = []
        var missingIds: [String] = []
        for targetId in proposal.targets {
            switch await provider.memoryDetail(id: targetId) {
            case .success(let detail):
                loaded.append(detail.item)
            case .failure(.memoryNotFound):
                missingIds.append(targetId)
            case .failure(let error):
                guard token == proposalTargetLoadToken, activeTab == .inbox, selectedId == proposal.id else { return }
                selectedProposalTargetsState = .failed
                applyError(error, preserveDraft: true)
                onChange?()
                return
            }
            guard token == proposalTargetLoadToken, activeTab == .inbox, selectedId == proposal.id else { return }
        }
        selectedProposalTargetsState = .loaded(loaded, missingIds: missingIds)
        onChange?()
    }

    private func loadMemoryDetail(id: String) async {
        switch await provider.memoryDetail(id: id) {
        case .success(let detail):
            if activeTab == .memories && selectedId == id {
                selectedMemoryDetail = detail
            }
        case .failure(let error):
            applyError(error, preserveDraft: true)
        }
        onChange?()
    }

    private func performWrite(clearDraftOnSuccess: Bool,
                              rebaseDraftOnConflict: Bool = false,
                              _ operation: @MainActor () async -> Result<Void, DeskEngineMemoryError>) async {
        guard !isBusy else { return }
        isBusy = true
        onChange?()
        let result = await operation()
        isBusy = false

        switch result {
        case .success:
            notice = nil
            if clearDraftOnSuccess {
                clearDraft()
            }
            await refresh(preserveDraft: !clearDraftOnSuccess)
        case .failure(.revisionConflict):
            // Critical safety rule: keep the owner's draft text intact, reload latest items,
            // and show the plain concurrent-edit notice. Only draft-submitting writes rebase the draft.
            await refresh(preserveDraft: true,
                          keepNotice: DeskEngineMemoryWording.revisionConflict,
                          rebaseDirtyDraft: rebaseDraftOnConflict)
        case .failure(let error):
            applyError(error, preserveDraft: true)
            onChange?()
        }
    }

    private func applyError(_ error: DeskEngineMemoryError,
                            preserveDraft: Bool,
                            markStaleOnRefreshFailure: Bool = false) {
        if !preserveDraft {
            clearDraft()
        }
        switch error {
        case .notSet:
            vaultState = .unknown
            vaultRevision = nil
            hasVersionMismatch = false
            offersRetry = false
            notice = DeskEngineMemoryWording.notSet
        case .settingsRefused(let reason):
            vaultState = .unknown
            vaultRevision = nil
            hasVersionMismatch = false
            offersRetry = true
            notice = DeskEngineMemoryWording.settingsRefused(reason)
        case .engineNotRunning:
            hasVersionMismatch = false
            offersRetry = true
            if hasLoaded {
                isStale = true
                notice = DeskEngineMemoryWording.engineStoppedStale
            } else {
                notice = DeskEngineMemoryWording.notConnected
            }
        case .versionMismatch(let seen, let expected):
            hasVersionMismatch = true
            offersRetry = false
            notice = DeskEngineMemoryWording.versionMismatch(seen: seen, expected: expected)
        case .vaultMissing:
            vaultState = .missing
            vaultRevision = nil
            hasVersionMismatch = false
            offersRetry = false
            notice = DeskEngineMemoryWording.vaultMissing
        case .vaultLocked:
            vaultState = .locked
            vaultRevision = nil
            hasVersionMismatch = false
            offersRetry = true
            notice = DeskEngineMemoryWording.vaultLocked
        case .vaultUnreadable:
            vaultState = .unreadable
            vaultRevision = nil
            hasVersionMismatch = false
            offersRetry = false
            notice = DeskEngineMemoryWording.vaultUnreadable
        case .revisionConflict:
            notice = DeskEngineMemoryWording.revisionConflict
        case .proposalNotFound:
            notice = DeskEngineMemoryWording.proposalGone
        case .memoryNotFound:
            notice = DeskEngineMemoryWording.memoryGone
        case .sensitiveRequiresSave:
            notice = DeskEngineMemoryWording.sensitiveRequiresSave
        case .ruleRefused:
            notice = DeskEngineMemoryWording.ruleRefused
        case .couldNotAnswer:
            notice = DeskEngineMemoryWording.couldNotAnswer
        }
        if markStaleOnRefreshFailure && hasLoaded && vaultState == .ready {
            isStale = true
        }
    }
}
