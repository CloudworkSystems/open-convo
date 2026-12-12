import AppKit
import DeskHost
import DeskHostWebKit
import WebKit

/// The Desk's window. The app has no main menu (it is a menu-bar app), so
/// the standard edit keys are mapped here, for this window only: Cmd+X, C,
/// V, A, Z and Shift+Cmd+Z go to the first responder as `cut:`, `copy:`,
/// `paste:`, `selectAll:`, `undo:` and `redo:`. Every other key equivalent
/// passes through unchanged.
public final class DeskWindow: NSWindow {
    struct EditKey {
        let key: String
        let shift: Bool
        let action: Selector
    }

    static let editKeys: [EditKey] = [
        EditKey(key: "x", shift: false, action: #selector(NSText.cut(_:))),
        EditKey(key: "c", shift: false, action: #selector(NSText.copy(_:))),
        EditKey(key: "v", shift: false, action: #selector(NSText.paste(_:))),
        EditKey(key: "a", shift: false, action: #selector(NSText.selectAll(_:))),
        EditKey(key: "z", shift: false, action: Selector(("undo:"))),
        EditKey(key: "z", shift: true, action: Selector(("redo:")))
    ]

    /// The edit action a key event maps to, if any.
    static func editAction(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command || flags == [.command, .shift] else { return nil }
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        let shift = flags.contains(.shift)
        return editKeys.first { $0.key == key && $0.shift == shift }?.action
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let action = Self.editAction(for: event), let responder = firstResponder, responder.tryToPerform(action, with: self) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// What the unsaved-work question is about.
public enum DeskUnsavedWorkQuestion: Equatable, Sendable {
    case closeWindow
    case leavePage
    case quitApp
}

/// The words of an unsaved-work question. They say why it is asked: the
/// page holds unsaved changes, or it couldn't confirm the work is saved.
/// The second names no cause: no answer can come from a listener that
/// threw (at once, on a working page) as well as from the 2 s limit or a
/// page process that ended. Keep is always the first (default) button;
/// only the second loses anything, so no answer but that one leaves the
/// page.
public struct DeskUnsavedWorkWording: Equatable, Sendable {
    public static let unsavedMessage = "You have unsaved changes in the Desk."
    public static let noAnswerMessage = "The Desk page couldn't confirm your work is saved."

    public let message: String
    public let detail: String
    public let keepButton: String
    public let loseButton: String

    public init(_ question: DeskUnsavedWorkQuestion, _ reason: DeskUnsavedWork) {
        let unsaved = reason == .unsaved
        message = unsaved ? Self.unsavedMessage : Self.noAnswerMessage
        let loss = unsaved ? "loses them" : "may lose any changes it holds"
        switch question {
        case .closeWindow:
            detail = "Closing the window now \(loss). Everything here is invented data."
            keepButton = "Keep Editing"
            loseButton = unsaved ? "Close and Lose Changes" : "Close Anyway"
        case .leavePage:
            detail = "Leaving this page now \(loss). Everything here is invented data."
            keepButton = "Keep Editing"
            loseButton = unsaved ? "Leave and Lose Changes" : "Leave Anyway"
        case .quitApp:
            detail = "Quitting now \(loss). Everything in the Desk is invented data."
            keepButton = "Keep"
            loseButton = unsaved ? "Quit and Lose Changes" : "Quit Anyway"
        }
    }

    /// The alert: these words, Keep first. Only its second button
    /// (`.alertSecondButtonReturn`) means lose.
    @MainActor
    public func makeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: keepButton)
        alert.addButton(withTitle: loseButton)
        return alert
    }
}

/// Asks whether to lose unsaved Desk work, or work the page could not
/// vouch for (`reason`). True means lose it.
@MainActor
public protocol DeskUnsavedWorkPrompting: AnyObject {
    func ask(_ question: DeskUnsavedWorkQuestion, reason: DeskUnsavedWork, in window: NSWindow) async -> Bool
    /// Ends an open question as Keep (a lock arrived).
    func dismissAsKeep()
}

/// The real question: a sheet on the Desk window, Keep Editing first.
@MainActor
public final class SheetUnsavedWorkPrompt: DeskUnsavedWorkPrompting {
    private var open: (alert: NSAlert, window: NSWindow)?

    public init() {}

    public func ask(_ question: DeskUnsavedWorkQuestion, reason: DeskUnsavedWork, in window: NSWindow) async -> Bool {
        dismissAsKeep()
        let alert = DeskUnsavedWorkWording(question, reason).makeAlert()
        return await withCheckedContinuation { continuation in
            open = (alert, window)
            alert.beginSheetModal(for: window) { [weak self, weak alert] response in
                MainActor.assumeIsolated {
                    if let self, let alert, self.open?.alert === alert { self.open = nil }
                }
                continuation.resume(returning: response == .alertSecondButtonReturn)
            }
        }
    }

    public func dismissAsKeep() {
        guard let (alert, window) = open else { return }
        open = nil
        window.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
    }
}

/// The Desk window: a native strip ("Invented data only · not private ·
/// key: …", a notice line, Lock), the Desk's web view, a native Locked
/// overlay with Unlock…, and a banner when the page's process stopped.
/// Not restorable. Closing asks first when the page holds unsaved work or
/// cannot say; a lock dismisses an open question as Keep.
///
/// Section 17's paid-usage controls (plan F4) appear only when `paidUsage`
/// is given, which the app never does yet: a second native row with the
/// confirmation's state line, "Check Claude" (section 5's local checks; it
/// works before unlock) and "Confirm paid usage is off…", which opens the
/// native statement sheet and then the owner's LocalAuthentication request.
/// A confirmation, and an end while the Desk is open, then make the Desk's
/// web view first responder, so the page reads availability again (Codex F0
/// answer 14). A Desk lock or close dismisses the statement and abandons a
/// pending request (quit reaches it through the session's close; F7's quit
/// path calls the owner too).
///
/// The adapter's "Approve Anthropic once" control (contract section 21.4)
/// appears only when `hostApproval` is given, which the app never does
/// before the adapter's PR 4b: its own row, apart from the local checks'
/// line, with the approval's state line and Approve or Withdraw. Either one
/// opens its statement sheet first and needs the Desk open; a Desk lock or
/// close answers an open statement Cancel. A change makes the page read
/// availability again, like a confirmation.
@MainActor
public final class DeskWindowController: NSWindowController, NSWindowDelegate {
    public static let windowIdentifier = NSUserInterfaceItemIdentifier("trueconvo.desk")
    public static let windowTitle = "True Convo Desk (invented data)"

    public let session: DeskSession
    private let verifier: DeskUnlockVerifier
    let prompt: DeskUnsavedWorkPrompting
    private let log: DeskSession.Log

    /// Called whenever the window becomes key.
    public var onBecameKey: (@MainActor () -> Void)?
    /// Called after the window shows a new state (for the app's menu).
    public var onStateChange: (@MainActor () -> Void)?

    let stripLabel = NSTextField(labelWithString: "")
    let noticeLabel = NSTextField(wrappingLabelWithString: "")
    let lockButton = NSButton(title: "Lock", target: nil, action: nil)
    /// Step 1, PR 3: hides the Desk window and leaves the pill showing. The
    /// Desk stays as it was; shown only once the app wires the pill.
    let shrinkButton = NSButton(title: "Shrink to Pill", target: nil, action: nil)
    /// Called after the window was hidden by Shrink to Pill (the app shows
    /// the pill). Setting it shows the button.
    public var onShrinkToPill: (@MainActor () -> Void)? {
        didSet { shrinkButton.isHidden = onShrinkToPill == nil }
    }
    let pageContainer = NSView()
    let lockedOverlay = NSView()
    let lockedTitle = NSTextField(labelWithString: "Locked")
    let lockedMessage = NSTextField(wrappingLabelWithString: "")
    let unlockButton = NSButton(title: "Unlock…", target: nil, action: nil)
    let stoppedBanner = NSView()
    let reloadButton = NSButton(title: "Reload", target: nil, action: nil)
    /// Set-aside dictation: words the Desk could not place, kept in memory.
    let heldRow = NSView()
    let heldLabel = NSTextField(wrappingLabelWithString: "")
    let heldCopyButton = NSButton(title: "Copy", target: nil, action: nil)
    let heldDismissButton = NSButton(title: "Dismiss", target: nil, action: nil)
    /// Puts text on the clipboard (a seam for tests).
    var copyToClipboard: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    /// Step 2, PR 3b: asks for a recovery key while the open Desk has none
    /// confirmed, and offers a restore when its Keychain key is missing.
    let recoveryRow = NSView()
    let recoveryLabel = NSTextField(wrappingLabelWithString: "")
    let recoveryButton = NSButton(title: DeskRecoveryWording.makeButton, target: nil, action: nil)
    let restoreButton = NSButton(title: DeskRecoveryWording.restoreButton, target: nil, action: nil)
    let recoveryPrompt: DeskRecoveryKeyPrompting
    /// A recovery-key or restore dialog is running.
    private(set) var recoveryFlowActive = false
    /// Called after the set-aside dictation changes, with how many are kept
    /// (for the app's pill and menu).
    public var onHeldDictationChange: (@MainActor (Int) -> Void)?
    private(set) var embeddedWebView: WKWebView?
    private var closingNow = false
    private var closeInProgress = false

    /// Section 17's controls, only with `paidUsage` (nil otherwise: nothing
    /// is built or shown).
    let paidUsage: DeskPaidUsageControlling?
    let statement: DeskPaidUsageStatementPrompting?
    private(set) var paidUsageRow: NSView?
    let paidUsageLine = NSTextField(wrappingLabelWithString: "")
    let paidUsageResult = NSTextField(wrappingLabelWithString: "")
    let checkClaudeButton = NSButton(title: DeskPaidUsageWording.checkButton, target: nil, action: nil)
    let confirmPaidUsageButton = NSButton(title: DeskPaidUsageWording.confirmButton, target: nil, action: nil)
    private(set) var checkingClaude = false
    /// From the Confirm press to the attempt's result: the statement, then
    /// the owner's attempt. Confirm stays off throughout (Codex F4-2).
    private(set) var confirmFlowActive = false
    /// The confirmation was active at the last change the window saw: a
    /// change out of it refreshes the page (Codex F4-6).
    private var paidUsageWasActive = false
    /// Section 21.4's control, only with `hostApproval` (nil otherwise:
    /// nothing is built or shown).
    let hostApproval: DeskHostApprovalControlling?
    let approvalStatement: DeskHostApprovalStatementPrompting?
    private(set) var hostApprovalRow: NSView?
    let hostApprovalLine = NSTextField(wrappingLabelWithString: "")
    let hostApprovalResult = NSTextField(wrappingLabelWithString: "")
    let hostApprovalButton = NSButton(title: DeskHostApprovalWording.approveButton, target: nil, action: nil)
    /// From the Approve or Withdraw press to its result.
    private(set) var approvalFlowActive = false
    /// The already-focused page's one pending re-focus.
    private(set) var refocus: Task<Void, Never>?
    /// The session state the window last showed: a change out of `open`
    /// abandons a pending confirmation.
    private var shownState: DeskSession.State?
    /// The engine helper's status line (docs/plans/engine-join-runs.md), only
    /// with `engineStatus` (nil otherwise: nothing is built or shown). It
    /// shows whatever the Desk's lock state is: it holds no private text.
    let engineStatus: DeskEngineStatusControlling?
    private(set) var engineStatusRow: NSView?
    let engineStatusLine = NSTextField(wrappingLabelWithString: "")
    let engineStatusDetail = NSTextField(wrappingLabelWithString: "")
    let engineRetryButton = NSButton(title: DeskEngineStatusWording.retryButton, target: nil, action: nil)
    /// The Runs screen (pull request 5), only with `engineRuns`: a button on
    /// the status line that opens its window. Read-only.
    let engineRuns: DeskEngineRunsProviding?
    let engineRunsButton = NSButton(title: DeskEngineRunsWording.openButton, target: nil, action: nil)
    private(set) var engineRunsWindow: DeskEngineRunsWindowController?
    /// The Memory screen (Join Slice 3, PR 4), only with `engineMemory`: a native
    /// AppKit button on the status line in True Convo Test only.
    let engineMemory: DeskEngineMemoryProviding?
    let engineMemoryButton = NSButton(title: DeskEngineMemoryWording.openButton, target: nil, action: nil)
    private(set) var engineMemoryWindow: DeskEngineMemoryWindowController?
    /// The Decision Inbox & Fence Inspector (Join Slice 4, PR 4), only with
    /// `engineDecisions` in True Convo Test: a native AppKit button on the
    /// status line that opens the out-of-band approval & 30-day Undo window
    /// while the Desk is unlocked.
    let engineDecisions: DeskDecisionInboxProviding?
    let engineDecisionsButton = NSButton(title: DeskDecisionInboxWording.openButton, target: nil, action: nil)
    private(set) var engineDecisionsWindow: DeskDecisionInboxWindowController?
    /// Native AppKit Meeting Rooms Manager (Join Slice 5, PR 4), only with
    /// `engineRooms` in True Convo Test: opens while the Desk is unlocked
    /// (`.open`) from either the status-line button or zero-arg `rooms.manageOpen`.
    let engineRooms: DeskEngineRoomsProviding?
    let engineRoomsButton = NSButton(title: "Rooms", target: nil, action: nil)
    private(set) var engineRoomsWindow: DeskRoomManageWindowController?
    /// Formats a confirmation's time for the state line (local, short).
    var formatTime: (Date) -> String = { DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short) }

    public init(session: DeskSession, verifier: DeskUnlockVerifier, prompt: DeskUnsavedWorkPrompting? = nil,
                log: @escaping DeskSession.Log = { _, _ in },
                engineStatus: DeskEngineStatusControlling? = nil, engineRuns: DeskEngineRunsProviding? = nil,
                engineMemory: DeskEngineMemoryProviding? = nil,
                engineDecisions: DeskDecisionInboxProviding? = nil,
                engineRooms: DeskEngineRoomsProviding? = nil,
                paidUsage: DeskPaidUsageControlling? = nil,
                statement: DeskPaidUsageStatementPrompting? = nil, recoveryPrompt: DeskRecoveryKeyPrompting? = nil,
                hostApproval: DeskHostApprovalControlling? = nil, approvalStatement: DeskHostApprovalStatementPrompting? = nil) {
        self.engineStatus = engineStatus
        // The Runs, Memory, and Decisions screens open from the status line, so they need one.
        self.engineRuns = engineStatus == nil ? nil : engineRuns
        self.engineMemory = engineStatus == nil ? nil : (engineMemory ?? (engineStatus as? DeskEngineMemoryProviding))
        self.engineDecisions = engineStatus == nil ? nil : (engineDecisions ?? (engineStatus as? DeskDecisionInboxProviding))
        self.engineRooms = engineStatus == nil ? nil : (engineRooms ?? (engineStatus as? DeskEngineRoomsProviding))
        self.session = session
        self.recoveryPrompt = recoveryPrompt ?? SheetRecoveryKeyPrompt()
        self.verifier = verifier
        self.prompt = prompt ?? SheetUnsavedWorkPrompt()
        self.log = log
        self.paidUsage = paidUsage
        self.statement = paidUsage == nil ? nil : (statement ?? SheetPaidUsageStatement())
        self.hostApproval = hostApproval
        self.approvalStatement = hostApproval == nil ? nil : (approvalStatement ?? SheetHostApprovalStatement())
        let window = DeskWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.identifier = Self.windowIdentifier
        window.title = Self.windowTitle
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 420)
        super.init(window: window)
        window.delegate = self
        buildViews(in: window)
        session.onChange = { [weak self] in self?.render() }
        // The banner says the page is reloading, which happens only while
        // the Desk is open; a locked Desk loads a fresh page on Unlock.
        session.onPageStopped = { [weak self] in
            guard let self else { return }
            self.stoppedBanner.isHidden = self.session.state != .open
        }
        session.onPageStarted = { [weak self] in self?.stoppedBanner.isHidden = true }
        session.onHeldDictationChange = { [weak self] in
            guard let self else { return }
            self.renderHeld()
            self.onHeldDictationChange?(self.session.heldDictation.count)
        }
        session.confirmLeavingUnsavedWork = { [weak self] _, reason in
            guard let self, let window = self.window else { return false }
            return await self.prompt.ask(.leavePage, reason: reason, in: window)
        }
        paidUsage?.onChange = { [weak self] in self?.paidUsageChanged() }
        if case .active? = paidUsage?.state { paidUsageWasActive = true }
        hostApproval?.onChange = { [weak self] in self?.renderHostApproval() }
        engineStatus?.onChange = { [weak self] in self?.renderEngineStatus() }
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: Showing

    /// Shows the window in front. A Desk closed earlier in this run reopens
    /// at once (same folder, same key); a locked one shows its overlay.
    public func showDesk() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if session.state == .closed {
            Task { await session.unlock(verifier: verifier) }
        }
    }

    /// Whether the Desk window holds the focus: True Convo is the active
    /// app, the window is visible, and it (or a sheet on it) is key, or it
    /// is the main window.
    public var holdsFocus: Bool {
        guard let window else { return false }
        let app = NSApplication.shared
        return Self.holdsFocus(appIsActive: app.isActive, windowIsVisible: window.isVisible, keyWindow: app.keyWindow,
                               window: window, windowIsMain: window.isMainWindow)
    }

    static func holdsFocus(appIsActive: Bool, windowIsVisible: Bool, keyWindow: NSWindow?, window: NSWindow, windowIsMain: Bool) -> Bool {
        appIsActive && windowIsVisible && (keyWindow === window || keyWindow?.sheetParent === window || windowIsMain)
    }

    public func showNotice(_ text: String) {
        session.post(notice: text)
    }

    // MARK: Actions

    @objc func shrinkPressed(_ sender: Any?) {
        shrinkToPill()
    }

    /// Hides the Desk window without closing or locking anything: an open
    /// Desk keeps its page and draft, a locked one stays locked. Nothing
    /// happens when the window is not showing.
    public func shrinkToPill() {
        guard let window, window.isVisible else { return }
        log("desk.window.shrunk", "state=\(session.state.logName)")
        window.orderOut(nil)
        onShrinkToPill?()
    }

    /// Whether the Desk window is on screen (shown, not shrunk or closed).
    public var isShowing: Bool { window?.isVisible ?? false }

    @objc func lockPressed(_ sender: Any?) {
        Task { await session.lock(reason: .lockButton) }
    }

    /// Copies the oldest set-aside dictation; it stays until dismissed.
    @objc func recoveryPressed(_ sender: Any?) {
        Task { await runRecoveryKeyFlow() }
    }

    @objc func restorePressed(_ sender: Any?) {
        Task { await runRestoreFlow() }
    }

    /// The recovery row and the restore button as of now.
    func renderRecovery() {
        let needs = session.needsRecoveryKey
        recoveryRow.isHidden = !needs
        if needs {
            recoveryLabel.stringValue = session.store?.hasRecoveryCopy == true
                ? DeskRecoveryWording.unconfirmedLine : DeskRecoveryWording.missingLine
        }
        recoveryButton.isEnabled = needs && !recoveryFlowActive
        restoreButton.isHidden = !session.canRestoreWithRecoveryKey
        restoreButton.isEnabled = !recoveryFlowActive
    }

    /// Make a key, show it once, then have two groups typed back. Cancel at
    /// any point leaves it unconfirmed, so the row keeps asking.
    func runRecoveryKeyFlow() async {
        guard !recoveryFlowActive, let window, session.state == .open else { return }
        guard let made = session.makeRecoveryKey() else {
            session.post(notice: DeskRecoveryWording.makeFailed)
            return
        }
        recoveryFlowActive = true
        defer {
            recoveryFlowActive = false
            renderRecovery()
        }
        renderRecovery()
        let text = made.key.displayText
        let check = RecoveryKeyCheck(displayText: text)
        var retry = false
        showing: while true {
            guard session.state == .open, await recoveryPrompt.show(text, durable: made.isDurable, in: window) else { return }
            while true {
                guard session.state == .open else { return }
                let answer = await recoveryPrompt.askBack(check, retry: retry, in: window)
                guard session.state == .open else { return }
                switch answer {
                case .typed(let first, let second):
                    if check.matches(first, second) {
                        if !session.confirmRecoveryKey() { session.post(notice: DeskRecoveryWording.confirmNotSaved) }
                        return
                    }
                    retry = true
                case .showAgain:
                    continue showing
                case .cancel:
                    return
                }
            }
        }
    }

    /// Ask for the key until it restores, the owner cancels, or it can't.
    func runRestoreFlow() async {
        guard !recoveryFlowActive, let window, session.canRestoreWithRecoveryKey else { return }
        recoveryFlowActive = true
        defer {
            recoveryFlowActive = false
            render()
        }
        renderRecovery()
        var problem: String?
        while let typed = await recoveryPrompt.askRestore(problem: problem, in: window) {
            switch session.restore(typed: typed) {
            case .restored: return
            case .malformed: problem = DeskRecoveryWording.malformed
            case .wrongKey: problem = DeskRecoveryWording.wrongKey
            case .noRecoveryCopy:
                session.post(notice: DeskRecoveryWording.noCopy)
                return
            case .failed:
                session.post(notice: DeskRecoveryWording.failed)
                return
            }
        }
    }

    @objc func heldCopyPressed(_ sender: Any?) {
        guard session.state == .open, let oldest = session.heldDictation.first else { return }
        copyToClipboard(oldest.text)
        log("desk.dictation.held.copied", "count=\(session.heldDictation.count)")
        heldLabel.stringValue = Self.heldLine(count: session.heldDictation.count, open: true, copied: true)
    }

    /// Forgets the oldest set-aside dictation.
    @objc func heldDismissPressed(_ sender: Any?) {
        guard let oldest = session.heldDictation.first else { return }
        _ = session.takeHeldDictation(oldest.deliveryId)
    }

    @objc func unlockPressed(_ sender: Any?) {
        Task { await session.unlock(verifier: verifier) }
    }

    @objc func reloadPressed(_ sender: Any?) {
        stoppedBanner.isHidden = true
        session.host?.reload()
    }

    @objc func checkClaudePressed(_ sender: Any?) {
        Task { await checkClaude() }
    }

    @objc func confirmPaidUsagePressed(_ sender: Any?) {
        Task { await confirmPaidUsage() }
    }

    @objc func hostApprovalPressed(_ sender: Any?) {
        Task { await changeHostApproval() }
    }

    // MARK: Paid usage (section 17)

    /// "Check Claude": section 5's local checks only, shown as one line. It
    /// needs no open Desk, store or Keychain.
    @discardableResult
    func checkClaude() async -> DeskClaudeCheck? {
        guard let paidUsage, !checkingClaude else { return nil }
        checkingClaude = true
        paidUsageResult.stringValue = DeskPaidUsageWording.checking
        renderPaidUsage()
        let check = await paidUsage.checkClaude()
        checkingClaude = false
        paidUsageResult.stringValue = DeskPaidUsageWording.checkLine(check)
        renderPaidUsage()
        return check
    }

    /// "Confirm paid usage is off…": the statement sheet first (The owner
    /// checks claude.ai Settings > Usage himself), then the owner's own
    /// LocalAuthentication request. Only with the Desk open. A confirmation
    /// makes the page read availability again (`refreshPageAvailability`).
    @discardableResult
    func confirmPaidUsage() async -> DeskPaidUsageConfirmResult? {
        guard let paidUsage, let statement, let window, session.state == .open, !confirmFlowActive, !paidUsage.isConfirming else {
            return nil
        }
        confirmFlowActive = true
        defer {
            confirmFlowActive = false
            renderPaidUsage()
        }
        renderPaidUsage()
        let proceed = await statement.ask(in: window)
        guard proceed, session.state == .open else { return nil }
        paidUsageResult.stringValue = DeskPaidUsageWording.confirming
        renderPaidUsage()
        // No suspension between the open-Desk check above and the owner's
        // attempt beginning inside `confirm()`: a Desk lock or close from
        // here on abandons it (Codex F4-2).
        let result = await paidUsage.confirm()
        paidUsageResult.stringValue = DeskPaidUsageWording.resultLine(result) ?? ""
        if result == .confirmed { refreshPageAvailability() }
        return result
    }

    /// The owner's change, on the main thread: the row is redrawn, and when
    /// the confirmation stops being active (an end, a run limit) while the
    /// Desk is open the page reads availability again, so Send and the
    /// native line agree (Codex F4-6). It grants nothing: the page's read
    /// answers unavailable.
    func paidUsageChanged() {
        renderPaidUsage()
        guard let paidUsage else { return }
        var active = false
        if case .active = paidUsage.state { active = true }
        let ended = paidUsageWasActive && !active
        paidUsageWasActive = active
        if ended { refreshPageAvailability() }
    }

    // MARK: Host approval (section 21.4)

    /// "Approve Anthropic once…" or "Withdraw Approval…": the statement sheet
    /// first, then the owner's write, only with the Desk open (its store is
    /// the open Desk's). A change makes the page read availability again.
    @discardableResult
    func changeHostApproval() async -> DeskHostApprovalResult? {
        guard let hostApproval, let approvalStatement, let window, session.state == .open, !approvalFlowActive else {
            return nil
        }
        let which: DeskHostApprovalStatement
        switch hostApproval.state {
        case .notApproved: which = .approve
        case .approved: which = .withdraw
        case .unreadable: return nil
        }
        approvalFlowActive = true
        defer {
            approvalFlowActive = false
            renderHostApproval()
        }
        hostApprovalResult.stringValue = ""
        renderHostApproval()
        let proceed = await approvalStatement.ask(which, in: window)
        guard proceed, session.state == .open else { return nil }
        let result = which == .approve ? hostApproval.approve() : hostApproval.withdraw()
        hostApprovalResult.stringValue = DeskHostApprovalWording.resultLine(result) ?? ""
        if result != .failed { refreshPageAvailability() }
        return result
    }

    /// How long an already-focused page stays unfocused before it is focused
    /// again (`refreshPageAvailability`).
    static let refocusDelayNanoseconds: UInt64 = 100_000_000

    /// Codex F0 answer 14: after a confirmation, the Desk's web view becomes
    /// first responder, so the page gets a focus event and reads
    /// availability again (it never grants anything or starts a run by
    /// itself). Already first responder: it resigns now and becomes first
    /// responder again once, 100 ms later, unless the Desk closed or locked
    /// or something else took the focus meanwhile. WebKit sends focus
    /// changes to the page once per run-loop turn, so a resign and a focus in
    /// the same turn would cancel out and the page would see nothing.
    func refreshPageAvailability() {
        refocus?.cancel()
        refocus = nil
        guard session.state == .open, let window, let webView = embeddedWebView, !webView.isHidden else { return }
        guard window.firstResponder === webView else {
            window.makeFirstResponder(webView)
            return
        }
        window.makeFirstResponder(nil)
        refocus = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.refocusDelayNanoseconds)
            guard let self, !Task.isCancelled, self.session.state == .open, let window = self.window,
                  let current = self.embeddedWebView, current === webView, !webView.isHidden,
                  window.firstResponder == nil || window.firstResponder === window else { return }
            window.makeFirstResponder(webView)
        }
    }

    // MARK: Closing

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closingNow { return true }
        guard !closeInProgress else { return false }
        closeInProgress = true
        Task { await closeAfterAsking() }
        return false
    }

    /// Asks first when the page holds unsaved work or cannot say (Keep
    /// Editing / Close and Lose Changes, or Close Anyway), then closes the
    /// session and the window. Only the lose answer closes.
    func closeAfterAsking() async {
        defer { closeInProgress = false }
        if let reason = await session.holdsUnsavedWork() {
            guard let window, await prompt.ask(.closeWindow, reason: reason, in: window) else {
                log("desk.close.kept", "reason=\(reason.logName)")
                return
            }
        }
        // A pending confirmation's result is discarded once the window goes.
        statement?.dismiss()
        approvalStatement?.dismiss()
        paidUsage?.abandonPendingConfirmation()
        closeEngineRuns()
        closeEngineMemory()
        closeEngineDecisions()
        closeEngineRooms()
        await session.close()
        closingNow = true
        window?.close()
        closingNow = false
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        onBecameKey?()
    }

    // MARK: Views

    private func buildViews(in window: NSWindow) {
        let content = NSView()
        window.contentView = content

        stripLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        noticeLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        noticeLabel.textColor = .secondaryLabelColor
        lockButton.target = self
        lockButton.action = #selector(lockPressed(_:))
        lockButton.bezelStyle = .rounded
        let texts = NSStackView(views: [stripLabel, noticeLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        shrinkButton.target = self
        shrinkButton.action = #selector(shrinkPressed(_:))
        shrinkButton.bezelStyle = .rounded
        shrinkButton.toolTip = "Hide the Desk and keep the pill. The Desk stays as it is; the pill's Desk button brings it back."
        shrinkButton.setContentHuggingPriority(.required, for: .horizontal)
        shrinkButton.isHidden = true
        let strip = NSStackView(views: [texts, shrinkButton, lockButton])
        strip.orientation = .horizontal
        strip.alignment = .centerY
        strip.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        lockButton.setContentHuggingPriority(.required, for: .horizontal)

        let bannerLabel = NSTextField(labelWithString: "Desk page stopped, reloading")
        reloadButton.target = self
        reloadButton.action = #selector(reloadPressed(_:))
        let bannerStack = NSStackView(views: [bannerLabel, reloadButton])
        bannerStack.orientation = .horizontal
        bannerStack.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        pin(bannerStack, in: stoppedBanner)
        stoppedBanner.wantsLayer = true
        stoppedBanner.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.25).cgColor
        stoppedBanner.isHidden = true

        lockedTitle.font = .systemFont(ofSize: 22, weight: .semibold)
        lockedMessage.alignment = .center
        lockedMessage.preferredMaxLayoutWidth = 420
        unlockButton.target = self
        unlockButton.action = #selector(unlockPressed(_:))
        unlockButton.bezelStyle = .rounded
        unlockButton.keyEquivalent = "\r"
        restoreButton.target = self
        restoreButton.action = #selector(restorePressed(_:))
        restoreButton.bezelStyle = .rounded
        restoreButton.isHidden = true
        let lockedStack = NSStackView(views: [lockedTitle, lockedMessage, unlockButton, restoreButton])
        lockedStack.orientation = .vertical
        lockedStack.alignment = .centerX
        lockedStack.spacing = 12
        lockedStack.translatesAutoresizingMaskIntoConstraints = false
        lockedOverlay.addSubview(lockedStack)
        lockedOverlay.wantsLayer = true
        lockedOverlay.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        NSLayoutConstraint.activate([
            lockedStack.centerXAnchor.constraint(equalTo: lockedOverlay.centerXAnchor),
            lockedStack.centerYAnchor.constraint(equalTo: lockedOverlay.centerYAnchor),
            lockedStack.widthAnchor.constraint(lessThanOrEqualTo: lockedOverlay.widthAnchor, constant: -40)
        ])

        var rows: [NSView] = [strip]
        if paidUsage != nil {
            let row = buildPaidUsageRow()
            paidUsageRow = row
            rows.append(row)
        }
        if hostApproval != nil {
            let row = buildHostApprovalRow()
            hostApprovalRow = row
            rows.append(row)
        }
        if engineStatus != nil {
            let row = buildEngineStatusRow()
            engineStatusRow = row
            rows.append(row)
        }
        heldLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for button in [heldCopyButton, heldDismissButton] {
            button.target = self
            button.bezelStyle = .rounded
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        heldCopyButton.action = #selector(heldCopyPressed(_:))
        heldDismissButton.action = #selector(heldDismissPressed(_:))
        heldLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let heldStack = NSStackView(views: [heldLabel, heldCopyButton, heldDismissButton])
        heldStack.orientation = .horizontal
        heldStack.alignment = .centerY
        heldStack.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        pin(heldStack, in: heldRow)
        heldRow.wantsLayer = true
        heldRow.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.18).cgColor
        heldRow.isHidden = true
        recoveryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        recoveryLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        recoveryButton.target = self
        recoveryButton.action = #selector(recoveryPressed(_:))
        recoveryButton.bezelStyle = .rounded
        recoveryButton.setContentHuggingPriority(.required, for: .horizontal)
        let recoveryStack = NSStackView(views: [recoveryLabel, recoveryButton])
        recoveryStack.orientation = .horizontal
        recoveryStack.alignment = .centerY
        recoveryStack.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        pin(recoveryStack, in: recoveryRow)
        recoveryRow.wantsLayer = true
        recoveryRow.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.15).cgColor
        recoveryRow.isHidden = true
        rows += [recoveryRow, heldRow, stoppedBanner, pageContainer]
        let column = NSStackView(views: rows)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 0
        column.distribution = .fill
        pin(column, in: content)
        for view in rows {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        pageContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        pageContainer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        pin(lockedOverlay, in: pageContainer)
    }

    /// Section 17's row: the state line and the last check or attempt's
    /// line, then Check Claude and Confirm paid usage is off….
    private func buildPaidUsageRow() -> NSView {
        paidUsageLine.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        paidUsageResult.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        paidUsageResult.textColor = .secondaryLabelColor
        for button in [checkClaudeButton, confirmPaidUsageButton] {
            button.target = self
            button.bezelStyle = .rounded
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        checkClaudeButton.action = #selector(checkClaudePressed(_:))
        confirmPaidUsageButton.action = #selector(confirmPaidUsagePressed(_:))
        let texts = NSStackView(views: [paidUsageLine, paidUsageResult])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [texts, checkClaudeButton, confirmPaidUsageButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 6, right: 12)
        return row
    }

    /// Section 21.4's row: the approval's state line and the last attempt's
    /// line, then Approve or Withdraw.
    private func buildHostApprovalRow() -> NSView {
        hostApprovalLine.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        hostApprovalResult.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hostApprovalResult.textColor = .secondaryLabelColor
        hostApprovalButton.target = self
        hostApprovalButton.action = #selector(hostApprovalPressed(_:))
        hostApprovalButton.bezelStyle = .rounded
        hostApprovalButton.setContentHuggingPriority(.required, for: .horizontal)
        let texts = NSStackView(views: [hostApprovalLine, hostApprovalResult])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [texts, hostApprovalButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 6, right: 12)
        return row
    }

    private func buildEngineStatusRow() -> NSView {
        engineStatusLine.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        engineStatusDetail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        engineStatusDetail.textColor = .secondaryLabelColor
        engineRetryButton.target = self
        engineRetryButton.action = #selector(engineRetryPressed(_:))
        engineRetryButton.bezelStyle = .rounded
        engineRetryButton.setContentHuggingPriority(.required, for: .horizontal)
        let texts = NSStackView(views: [engineStatusLine, engineStatusDetail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var views: [NSView] = [texts, engineRetryButton]
        if engineRuns != nil {
            engineRunsButton.target = self
            engineRunsButton.action = #selector(engineRunsPressed(_:))
            engineRunsButton.bezelStyle = .rounded
            engineRunsButton.setContentHuggingPriority(.required, for: .horizontal)
            views.append(engineRunsButton)
        }
        if engineMemory != nil {
            engineMemoryButton.target = self
            engineMemoryButton.action = #selector(engineMemoryPressed(_:))
            engineMemoryButton.bezelStyle = .rounded
            engineMemoryButton.setContentHuggingPriority(.required, for: .horizontal)
            views.append(engineMemoryButton)
        }
        if engineDecisions != nil {
            engineDecisionsButton.target = self
            engineDecisionsButton.action = #selector(engineDecisionsPressed(_:))
            engineDecisionsButton.bezelStyle = .rounded
            engineDecisionsButton.setContentHuggingPriority(.required, for: .horizontal)
            views.append(engineDecisionsButton)
        }
        if engineRooms != nil {
            engineRoomsButton.target = self
            engineRoomsButton.action = #selector(engineRoomsPressed(_:))
            engineRoomsButton.bezelStyle = .rounded
            engineRoomsButton.setContentHuggingPriority(.required, for: .horizontal)
            views.append(engineRoomsButton)
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 6, right: 12)
        return row
    }

    /// The engine status line as of now (nothing without `engineStatus`).
    func renderEngineStatus() {
        guard let engineStatus else { return }
        let state = engineStatus.state
        engineStatusLine.stringValue = DeskEngineStatusWording.line(state)
        let detail = DeskEngineStatusWording.detail(state)
        engineStatusDetail.stringValue = detail ?? ""
        engineStatusDetail.isHidden = detail == nil
        engineRetryButton.isHidden = !DeskEngineStatusWording.offersRetry(state)
        engineRetryButton.isEnabled = !engineStatus.isRetrying
        engineDecisionsButton.isEnabled = (session.state == .open)
        engineRoomsButton.isEnabled = (session.state == .open)
    }

    @objc func engineRunsPressed(_ sender: Any?) {
        openEngineRuns()
    }

    /// Opens the Runs window (one per Desk window), or brings it forward.
    @discardableResult
    func openEngineRuns() -> DeskEngineRunsWindowController? {
        guard let engineRuns else { return nil }
        let runs = engineRunsWindow ?? DeskEngineRunsWindowController(provider: engineRuns)
        engineRunsWindow = runs
        runs.open()
        return runs
    }

    /// The Desk window closing, or quit: the Runs window goes with it.
    func closeEngineRuns() {
        engineRunsWindow?.shutDown()
        engineRunsWindow = nil
    }

    @objc func engineMemoryPressed(_ sender: Any?) {
        openEngineMemory()
    }

    /// Opens the Memory window (one per Desk window), or brings it forward.
    @discardableResult
    func openEngineMemory() -> DeskEngineMemoryWindowController? {
        guard let engineMemory else { return nil }
        let memory = engineMemoryWindow ?? DeskEngineMemoryWindowController(provider: engineMemory)
        engineMemoryWindow = memory
        memory.open()
        return memory
    }

    /// The Desk window closing, or quit: the Memory window goes with it.
    func closeEngineMemory() {
        engineMemoryWindow?.shutDown()
        engineMemoryWindow = nil
    }

    @objc func engineDecisionsPressed(_ sender: Any?) {
        openEngineDecisions()
    }

    /// Opens the Decision Inbox & Fence Inspector window (one per Desk window),
    /// or brings it forward. Only opens while the Desk is unlocked (`.open`) so
    /// a locked Desk never exposes live permission approvals or Undo controls.
    @discardableResult
    func openEngineDecisions() -> DeskDecisionInboxWindowController? {
        guard let engineDecisions, session.state == .open else { return nil }
        let inbox = engineDecisionsWindow ?? DeskDecisionInboxWindowController(provider: engineDecisions)
        engineDecisionsWindow = inbox
        inbox.open()
        return inbox
    }

    /// The Desk window locking, closing, or quitting: the Decision Inbox goes with it.
    func closeEngineDecisions() {
        engineDecisionsWindow?.shutDown()
        engineDecisionsWindow = nil
    }

    @objc func engineRoomsPressed(_ sender: Any?) {
        openEngineRooms()
    }

    /// Opens the native AppKit Meeting Rooms Manager window (one per Desk window),
    /// or brings it forward. Only opens while the Desk is unlocked (`.open`).
    @discardableResult
    public func openEngineRooms() -> DeskRoomManageWindowController? {
        guard let engineRooms, session.state == .open else { return nil }
        let manager = engineRoomsWindow ?? DeskRoomManageWindowController(model: DeskRoomManagerModel(provider: engineRooms))
        manager.onOpenApprovals = engineDecisions == nil ? nil : { [weak self] in
            _ = self?.openEngineDecisions()
        }
        engineRoomsWindow = manager
        manager.openAndFocus()
        return manager
    }

    /// The Desk window locking, closing, or quitting: the Room Manager goes with it.
    func closeEngineRooms() {
        engineRoomsWindow?.close()
        engineRoomsWindow = nil
    }

    @objc func engineRetryPressed(_ sender: Any?) {
        Task { await retryEngine() }
    }

    /// One start, only from the button. Returns false when nothing was asked.
    @discardableResult
    func retryEngine() async -> Bool {
        guard let engineStatus, !engineStatus.isRetrying, DeskEngineStatusWording.offersRetry(engineStatus.state) else {
            return false
        }
        await engineStatus.retry()
        renderEngineStatus()
        return true
    }

    /// The approval row as of now (nothing without `hostApproval`).
    func renderHostApproval() {
        guard let hostApproval else { return }
        // A Desk that isn't open shows nothing of the approval, at once: the
        // store's own lock step runs later, so reading it here could still
        // show a saved approval and its time over a locked Desk (Codex, #207).
        guard session.state == .open else {
            hostApprovalLine.stringValue = DeskHostApprovalWording.lockedLine
            hostApprovalResult.stringValue = ""
            hostApprovalResult.isHidden = true
            hostApprovalButton.title = DeskHostApprovalWording.approveButton
            hostApprovalButton.isEnabled = false
            return
        }
        let state = hostApproval.state
        hostApprovalLine.stringValue = DeskHostApprovalWording.stateLine(state, time: formatTime)
        hostApprovalResult.isHidden = hostApprovalResult.stringValue.isEmpty
        if case .approved = state {
            hostApprovalButton.title = DeskHostApprovalWording.withdrawButton
        } else {
            hostApprovalButton.title = DeskHostApprovalWording.approveButton
        }
        hostApprovalButton.isEnabled = !approvalFlowActive && state != .unreadable
    }

    /// The paid-usage row as of now (nothing without `paidUsage`).
    func renderPaidUsage() {
        guard let paidUsage else { return }
        paidUsageLine.stringValue = DeskPaidUsageWording.stateLine(paidUsage.state, time: formatTime)
        paidUsageResult.isHidden = paidUsageResult.stringValue.isEmpty
        let busy = checkingClaude || confirmFlowActive || paidUsage.isConfirming
        checkClaudeButton.isEnabled = !busy
        var canConfirm = session.state == .open && !busy
        if case .active = paidUsage.state { canConfirm = false }
        confirmPaidUsageButton.isEnabled = canConfirm
    }

    private func pin(_ view: NSView, in container: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    private func embed(_ webView: WKWebView) {
        guard embeddedWebView !== webView else { return }
        embeddedWebView?.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        pageContainer.addSubview(webView, positioned: .below, relativeTo: lockedOverlay)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: pageContainer.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: pageContainer.trailingAnchor),
            webView.topAnchor.constraint(equalTo: pageContainer.topAnchor),
            webView.bottomAnchor.constraint(equalTo: pageContainer.bottomAnchor)
        ])
        embeddedWebView = webView
    }

    /// Shows the session's state. Locking hides the page here, at once,
    /// before the host's own lock step runs.
    func render() {
        let state = session.state
        if shownState == .open, state != .open {
            // A Desk lock, close or quit: the statement is answered Cancel,
            // a pending confirmation's result is discarded, and any open
            // Decision Inbox closes so approvals/Undo never stay over a locked Desk.
            statement?.dismiss()
            approvalStatement?.dismiss()
            paidUsage?.abandonPendingConfirmation()
            closeEngineDecisions()
            closeEngineRooms()
        }
        if let shownState, shownState != state {
            // A lock, close or other change ends any recovery dialog at once,
            // so the key never stays on screen over a locked Desk.
            recoveryPrompt.dismiss()
        }
        shownState = state
        stripLabel.stringValue = "Invented data only · not private · key: \(session.keyCustody ?? "not opened yet")"
        noticeLabel.stringValue = session.displayedNotice ?? ""
        noticeLabel.isHidden = session.displayedNotice == nil
        lockButton.isEnabled = state == .open
        switch state {
        case .open:
            if let webView = session.host?.webView { embed(webView) }
            embeddedWebView?.isHidden = false
            lockedOverlay.isHidden = true
        case .locked, .lockedNoStack, .closed, .unavailable:
            embeddedWebView?.isHidden = true
            lockedOverlay.isHidden = false
            stoppedBanner.isHidden = true
            if session.host == nil {
                embeddedWebView?.removeFromSuperview()
                embeddedWebView = nil
            }
            if case .unavailable(let message) = state {
                lockedTitle.stringValue = "Desk unavailable"
                lockedMessage.stringValue = message
                unlockButton.title = "Try Again…"
                unlockButton.isHidden = session.bundle == nil
            } else {
                lockedTitle.stringValue = "Locked"
                lockedMessage.stringValue = "Invented data only. Unlock with your Mac password or Touch ID."
                unlockButton.title = "Unlock…"
                unlockButton.isHidden = false
            }
            if state == .locked || state == .lockedNoStack {
                // A lock answers any open question as Keep.
                prompt.dismissAsKeep()
            }
        }
        renderPaidUsage()
        renderHostApproval()
        renderEngineStatus()
        renderHeld()
        renderRecovery()
        onStateChange?()
    }

    /// The set-aside dictation row: hidden when nothing is kept. A locked
    /// Desk shows only how many, never the words, and its buttons are off.
    func renderHeld() {
        let count = session.heldDictation.count
        let open = session.state == .open
        heldRow.isHidden = count == 0
        heldLabel.stringValue = count == 0 ? "" : Self.heldLine(count: count, open: open, copied: false)
        heldCopyButton.isEnabled = open && count > 0
        heldDismissButton.isEnabled = open && count > 0
    }

    static func heldLine(count: Int, open: Bool, copied: Bool) -> String {
        let what = count == 1 ? "1 dictation" : "\(count) dictations"
        guard open else { return "\(what) set aside. Unlock to copy. Kept in memory only, lost if True Convo quits." }
        if copied { return "Copied the oldest of \(what). Paste it where you want, then Dismiss it." }
        return "\(what) set aside: the Desk couldn't place the words. Kept in memory only, lost if True Convo quits."
    }
}
