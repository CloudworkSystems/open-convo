import AppKit
import Foundation

// The Runs screen (docs/plans/engine-join-runs.md, pull request 5): a native
// window, opened from the Desk window's engine status line, that lists the
// jobs in the engine's test logbook and, for one job, its steps and whether
// each passed. Read-only. INACTIVE: the Desk window offers it only when it is
// given a `DeskEngineRunsProviding`, which the app does not do before the
// plan's pull request 6, in True Convo Test only. This module knows nothing
// of the helper's modules: it sees plain values.

/// One job, as the list shows it.
public struct DeskEngineRun: Equatable, Sendable, Identifiable {
    public var id: String
    /// The job's short title (what was asked for), never a prompt or a reply.
    public var title: String?
    public var kind: String?
    public var status: String?
    public var failure: String?
    public var startedAt: Date?
    public var endedAt: Date?
    public var stepsTotal: Int
    public var stepsPassed: Int
    public var stepsFailed: Int

    public init(id: String, title: String? = nil, kind: String? = nil, status: String? = nil, failure: String? = nil,
                startedAt: Date? = nil, endedAt: Date? = nil, stepsTotal: Int = 0, stepsPassed: Int = 0, stepsFailed: Int = 0) {
        self.id = id
        self.title = title
        self.kind = kind
        self.status = status
        self.failure = failure
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.stepsTotal = stepsTotal
        self.stepsPassed = stepsPassed
        self.stepsFailed = stepsFailed
    }
}

public struct DeskEngineCheckItem: Equatable, Sendable {
    public var item: String?
    public var ok: Bool
    public var note: String?

    public init(item: String?, ok: Bool, note: String?) {
        self.item = item
        self.ok = ok
        self.note = note
    }
}

public struct DeskEngineStep: Equatable, Sendable {
    public var name: String?
    public var status: String?
    public var error: String?
    public var checks: [DeskEngineCheckItem]

    public init(name: String?, status: String?, error: String? = nil, checks: [DeskEngineCheckItem] = []) {
        self.name = name
        self.status = status
        self.error = error
        self.checks = checks
    }
}

public struct DeskEngineRunDetail: Equatable, Sendable {
    public var run: DeskEngineRun
    public var steps: [DeskEngineStep]
    /// The engine left steps or checks out to stay inside its limits.
    public var truncated: Bool

    public init(run: DeskEngineRun, steps: [DeskEngineStep], truncated: Bool = false) {
        self.run = run
        self.steps = steps
        self.truncated = truncated
    }
}

public struct DeskEngineRunList: Equatable, Sendable {
    public var runs: [DeskEngineRun]
    /// The engine left jobs out (older ones beyond its limit).
    public var truncated: Bool

    public init(runs: [DeskEngineRun], truncated: Bool = false) {
        self.runs = runs
        self.truncated = truncated
    }
}

/// Why the engine gave no answer, as the screen needs to know it.
public enum DeskEngineRunsError: Error, Equatable, Sendable {
    /// The engine isn't running (never started, stopped, or it was closed).
    case engineNotRunning
    /// The job is no longer in the logbook.
    case runGone
    /// The engine answered that it couldn't.
    case couldNotAnswer
}

/// The engine's jobs, as the Runs screen asks for them.
@MainActor
public protocol DeskEngineRunsProviding: AnyObject {
    func listRuns() async -> Result<DeskEngineRunList, DeskEngineRunsError>
    func run(id: String) async -> Result<DeskEngineRunDetail, DeskEngineRunsError>
}

/// The words of the screen: plain, never a raw error.
public enum DeskEngineRunsWording {
    public static let windowTitle = "Runs"
    public static let openButton = "Runs…"
    public static let refreshButton = "Refresh"
    public static let emptyTitle = "No jobs have run yet"
    public static let emptyDetail = "A job is a piece of work your AI workers did, one step at a time. "
        + "Run one with the engine and it shows up here."
    /// The plan's one line: the logbook is a plain file, for invented data only.
    public static let inventedCaveat = "These jobs come from a test logbook of invented jobs. "
        + "It is a plain file on this Mac, so run invented work only."
    public static let staleLine = "This list is from earlier: the engine isn't running. "
        + "Press Retry on the Engine line, then Refresh."
    public static let notRunningEmpty = "The engine isn't running, so there is nothing to show yet. "
        + "Press Retry on the Engine line, then Refresh."
    public static let couldNotAnswer = "The engine couldn't answer that. Press Refresh to ask again."
    /// Above a job's steps that were kept from before a request got no answer.
    public static let staleDetailNotRunning = "These steps are from earlier: the engine isn't running. "
        + "Press Retry on the Engine line, then Refresh."
    public static let staleDetailNoAnswer = "These steps are from earlier: the engine couldn't answer just now. "
        + "Press Refresh to ask again."
    public static let listTruncated = "Some jobs aren't shown."
    public static let detailTruncated = "Some steps of this job aren't shown."
    public static let runGone = "That job is no longer in the logbook. Press Refresh."
    public static let pickAJob = "Pick a job to see its steps."
    public static let untitled = "(no title)"

    /// A status in plain words; the engine's own word when it isn't one of these.
    public static func status(_ status: String?) -> String {
        switch status {
        case "pass": return "passed"
        case "fail", "failed": return "failed"
        case "running": return "running"
        case "waiting", "awaiting-approval": return "waiting for approval"
        case "shipped": return "finished"
        case "skipped": return "skipped"
        default: return "unknown"
        }
    }

    /// One row of the list: the title, then how it went.
    public static func row(_ run: DeskEngineRun, time: (Date) -> String) -> String {
        var parts = [status(run.status)]
        if run.stepsTotal > 0 {
            parts.append(run.stepsFailed > 0
                ? "\(run.stepsPassed) of \(run.stepsTotal) steps passed, \(run.stepsFailed) failed"
                : "\(run.stepsPassed) of \(run.stepsTotal) steps passed")
        }
        if let started = run.startedAt { parts.append(time(started)) }
        return "\(name(run.title, or: untitled))\n\(parts.joined(separator: " · "))"
    }

    /// One job's steps, as text: each step and check with its pass or fail,
    /// in this screen's own words. The engine's free text about a failure
    /// (a job's `failure`, a step's `error`, a check's `note`) is never
    /// shown: it can hold a raw tool error or a command's output, and the
    /// plan promises neither appears here.
    public static func detail(_ detail: DeskEngineRunDetail, time: (Date) -> String) -> String {
        let run = detail.run
        var lines = [name(run.title, or: untitled)]
        var head = [status(run.status)]
        if let started = run.startedAt { head.append("started \(time(started))") }
        if let ended = run.endedAt { head.append("ended \(time(ended))") }
        lines.append(head.joined(separator: " · "))
        lines.append("")
        if detail.steps.isEmpty { lines.append("This job has no steps yet.") }
        for (index, step) in detail.steps.enumerated() {
            lines.append("\(index + 1). \(name(step.name, or: "step")): \(status(step.status))")
            for check in step.checks {
                lines.append("    \(check.ok ? "ok" : "not ok"): \(name(check.item, or: "check"))")
            }
        }
        if detail.steps.contains(where: { isFailure($0.status) }) || isFailure(run.status) {
            lines.append("")
            lines.append(whyNote)
        }
        if detail.truncated {
            lines.append("")
            lines.append(detailTruncated)
        }
        return lines.joined(separator: "\n")
    }

    /// Where the reasons are, since this screen doesn't show them.
    public static let whyNote = "This screen shows which steps passed, not why one failed. "
        + "For the reason, read the job with the engine's own trace command."

    static func isFailure(_ status: String?) -> Bool {
        status == "fail" || status == "failed"
    }

    /// A step's or check's name on one line, clipped: a name, never a message.
    static func name(_ text: String?, or fallback: String) -> String {
        guard let first = text?.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces), !first.isEmpty else { return fallback }
        return first.count > 80 ? String(first.prefix(79)) + "…" : first
    }
}

/// What the Runs screen holds and shows, apart from its views, so every rule
/// is tested without a window.
@MainActor
public final class DeskEngineRunsModel {
    public private(set) var runs: [DeskEngineRun] = []
    /// The list is from before the engine stopped answering.
    public private(set) var isStale = false
    public private(set) var listTruncated = false
    /// True once a list has come back, even an empty one.
    public private(set) var hasLoaded = false
    /// A line about the last request that got no answer, if any.
    public private(set) var notice: String?
    public private(set) var selectedID: String?
    public private(set) var detail: DeskEngineRunDetail?
    /// A line about the picked job: alone when there are no steps to show,
    /// above the steps when they are from before a request got no answer.
    public private(set) var detailNotice: String?
    public private(set) var isRefreshing = false
    public var onChange: (@MainActor () -> Void)?

    private let provider: DeskEngineRunsProviding

    public init(provider: DeskEngineRunsProviding) {
        self.provider = provider
    }

    /// Asks for the list. A list already shown is kept when the engine gives
    /// no answer, and marked as old.
    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        onChange?()
        let result = await provider.listRuns()
        isRefreshing = false
        switch result {
        case .success(let list):
            runs = list.runs
            listTruncated = list.truncated
            hasLoaded = true
            isStale = false
            notice = nil
            if let selectedID, !runs.contains(where: { $0.id == selectedID }) {
                self.selectedID = nil
                detail = nil
                detailNotice = nil
            }
        case .failure(let error):
            isStale = hasLoaded
            switch error {
            case .engineNotRunning: notice = hasLoaded ? DeskEngineRunsWording.staleLine : DeskEngineRunsWording.notRunningEmpty
            case .couldNotAnswer, .runGone: notice = DeskEngineRunsWording.couldNotAnswer
            }
            // The picked job's steps are as old as the list.
            if detail != nil {
                detailNotice = error == .engineNotRunning
                    ? DeskEngineRunsWording.staleDetailNotRunning : DeskEngineRunsWording.staleDetailNoAnswer
            }
        }
        onChange?()
        if case .success = result, let selectedID { await select(selectedID) }
    }

    /// Asks for one job's steps. What was shown for that job stays when the
    /// engine gives no answer.
    public func select(_ id: String?) async {
        guard let id else {
            selectedID = nil
            detail = nil
            detailNotice = nil
            onChange?()
            return
        }
        if selectedID != id {
            selectedID = id
            detail = nil
            detailNotice = nil
            onChange?()
        }
        let result = await provider.run(id: id)
        guard selectedID == id else { return }
        switch result {
        case .success(let found):
            detail = found
            detailNotice = nil
        case .failure(.runGone):
            detail = nil
            detailNotice = DeskEngineRunsWording.runGone
        case .failure(.engineNotRunning):
            isStale = hasLoaded
            notice = hasLoaded ? DeskEngineRunsWording.staleLine : DeskEngineRunsWording.notRunningEmpty
            // Steps already shown stay, marked as old; they never pass as current.
            detailNotice = detail == nil ? notice : DeskEngineRunsWording.staleDetailNotRunning
        case .failure(.couldNotAnswer):
            detailNotice = detail == nil ? DeskEngineRunsWording.couldNotAnswer : DeskEngineRunsWording.staleDetailNoAnswer
        }
        onChange?()
    }

    /// The line above the list, if any: old, cut short, or no answer.
    public var listNotice: String? {
        if let notice { return notice }
        if listTruncated { return DeskEngineRunsWording.listTruncated }
        return nil
    }

    /// True when the empty-state words show: a list came back with no jobs.
    public var showsEmpty: Bool { hasLoaded && runs.isEmpty && !isStale }
}
