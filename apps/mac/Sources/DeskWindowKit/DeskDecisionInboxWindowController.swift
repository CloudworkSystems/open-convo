import AppKit
import Foundation

/// Native AppKit graphical card & fence inspector panel used inside
/// `DeskDecisionInboxWindowController` (docs/plans/engine-join-fence.md, PR 3).
///
/// Renders one consistent, human-scannable clickable choice card for pending
/// decisions (with full keyboard-focus highlight), the 30-day APFS Undo file-change
/// & conflict review panel, per-job key-name switches (never secret values),
/// and decision history details.
@MainActor
public final class DeskFenceInspectorView: NSView {
    // MARK: - Pending Decision Card Controls
    let cardBox = NSBox()
    let kindBadgeLabel = NSTextField(labelWithString: "")
    let targetHeadingLabel = NSTextField(labelWithString: "Target")
    let targetValueLabel = NSTextField(wrappingLabelWithString: "")
    let descriptionText = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 120))
    let descriptionScroll = NSScrollView()
    let riskCalloutLabel = NSTextField(wrappingLabelWithString: "")
    let metaLabel = NSTextField(wrappingLabelWithString: "")
    let approveButton = NSButton(title: "Approve (A)", target: nil, action: nil)
    let denyButton = NSButton(title: "Deny (D)", target: nil, action: nil)
    let keepPendingButton = NSButton(title: "Keep Pending (K)", target: nil, action: nil)
    let withdrawButton = NSButton(title: "Withdraw (W)", target: nil, action: nil)
    let keyboardHintLabel = NSTextField(wrappingLabelWithString: DeskDecisionInboxWording.keyboardHints)

    // MARK: - Undo Snapshot Inspector Controls
    let undoContainer = NSStackView()
    let undoHeaderLabel = NSTextField(wrappingLabelWithString: "")
    let reviewUndoButton = NSButton(title: DeskDecisionInboxWording.reviewUndoButton, target: nil, action: nil)
    let undoWarningLabel = NSTextField(wrappingLabelWithString: "")
    let undoChangesText = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 160))
    let undoChangesScroll = NSScrollView()
    let loadMoreFilesButton = NSButton(title: DeskDecisionInboxWording.loadMoreFilesButton, target: nil, action: nil)
    let conflictCheckbox = NSButton(checkboxWithTitle: DeskDecisionInboxWording.conflictCheckboxTitle, target: nil, action: nil)
    let confirmUndoButton = NSButton(title: DeskDecisionInboxWording.confirmUndoButton, target: nil, action: nil)
    let cancelUndoButton = NSButton(title: DeskDecisionInboxWording.cancelUndoButton, target: nil, action: nil)

    // MARK: - Job Keys Controls
    let keysContainer = NSStackView()
    let keysHeadingLabel = NSTextField(wrappingLabelWithString: "")
    let keysListStack = NSStackView()
    private(set) var keySwitchesByName: [String: NSSwitch] = [:]

    // MARK: - History & Empty Detail Controls
    let historyDetailText = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
    let historyDetailScroll = NSScrollView()
    let emptyDetailLabel = NSTextField(wrappingLabelWithString: "")

    // MARK: - Callbacks
    var onDecisionAction: ((DeskDecisionAction) -> Void)?
    var onReviewUndo: (() -> Void)?
    var onLoadMoreFiles: (() -> Void)?
    var onConflictCheckboxToggled: ((Bool) -> Void)?
    var onConfirmUndo: (() -> Void)?
    var onCancelUndo: (() -> Void)?
    var onToggleJobKey: ((String, Bool) -> Void)?

    private var actionButtons: [(DeskDecisionAction, NSButton)] {
        [
            (.approve, approveButton),
            (.deny, denyButton),
            (.deferKeepPending, keepPendingButton),
            (.deferWithdraw, withdrawButton),
        ]
    }

    func choiceAction(for responder: NSResponder?) -> DeskDecisionAction? {
        guard let responder else { return nil }
        for (action, button) in actionButtons where responder === button {
            return action
        }
        return nil
    }

    func button(for action: DeskDecisionAction) -> NSButton {
        switch action {
        case .approve: return approveButton
        case .deny: return denyButton
        case .deferKeepPending: return keepPendingButton
        case .deferWithdraw: return withdrawButton
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    private func buildLayout() {
        // 1. Consistent graphical Decision Card
        cardBox.boxType = .custom
        cardBox.cornerRadius = 8
        cardBox.borderWidth = 1
        cardBox.borderColor = .separatorColor
        cardBox.fillColor = .controlBackgroundColor
        cardBox.contentViewMargins = NSSize(width: 14, height: 14)

        kindBadgeLabel.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        kindBadgeLabel.textColor = .controlAccentColor

        targetHeadingLabel.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        targetHeadingLabel.textColor = .secondaryLabelColor

        targetValueLabel.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        targetValueLabel.isSelectable = true

        configureReadOnlyTextView(descriptionText, font: .systemFont(ofSize: NSFont.systemFontSize))
        descriptionScroll.documentView = descriptionText
        descriptionScroll.hasVerticalScroller = true
        descriptionScroll.drawsBackground = false
        descriptionScroll.borderType = .noBorder
        descriptionScroll.translatesAutoresizingMaskIntoConstraints = false
        descriptionScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
        descriptionScroll.heightAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true

        riskCalloutLabel.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        riskCalloutLabel.textColor = .systemOrange

        metaLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        metaLabel.textColor = .secondaryLabelColor

        configureButton(approveButton, tag: DeskDecisionAction.approve.rawValue, action: #selector(decisionButtonPressed(_:)))
        configureButton(denyButton, tag: DeskDecisionAction.deny.rawValue, action: #selector(decisionButtonPressed(_:)))
        configureButton(keepPendingButton, tag: DeskDecisionAction.deferKeepPending.rawValue, action: #selector(decisionButtonPressed(_:)))
        configureButton(withdrawButton, tag: DeskDecisionAction.deferWithdraw.rawValue, action: #selector(decisionButtonPressed(_:)))

        let buttonRow = NSStackView(views: [approveButton, denyButton, keepPendingButton, withdrawButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8

        keyboardHintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        keyboardHintLabel.textColor = .secondaryLabelColor

        let cardStack = NSStackView(views: [
            kindBadgeLabel,
            targetHeadingLabel,
            targetValueLabel,
            descriptionScroll,
            riskCalloutLabel,
            metaLabel,
            buttonRow,
            keyboardHintLabel,
        ])
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 8
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        let cardContent = NSView()
        cardContent.addSubview(cardStack)
        cardBox.contentView = cardContent
        NSLayoutConstraint.activate([
            cardStack.leadingAnchor.constraint(equalTo: cardContent.leadingAnchor),
            cardStack.trailingAnchor.constraint(equalTo: cardContent.trailingAnchor),
            cardStack.topAnchor.constraint(equalTo: cardContent.topAnchor),
            cardStack.bottomAnchor.constraint(lessThanOrEqualTo: cardContent.bottomAnchor),
            descriptionScroll.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
        ])

        // 2. Undo Inspector Panel
        undoHeaderLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        undoHeaderLabel.isSelectable = true

        reviewUndoButton.target = self
        reviewUndoButton.action = #selector(reviewUndoPressed(_:))
        reviewUndoButton.bezelStyle = .rounded

        undoWarningLabel.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        undoWarningLabel.textColor = .systemOrange

        configureReadOnlyTextView(undoChangesText, font: .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular))
        undoChangesScroll.documentView = undoChangesText
        undoChangesScroll.hasVerticalScroller = true
        undoChangesScroll.borderType = .bezelBorder
        undoChangesScroll.translatesAutoresizingMaskIntoConstraints = false
        undoChangesScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true

        loadMoreFilesButton.target = self
        loadMoreFilesButton.action = #selector(loadMoreFilesPressed(_:))
        loadMoreFilesButton.bezelStyle = .rounded

        conflictCheckbox.target = self
        conflictCheckbox.action = #selector(conflictCheckboxPressed(_:))

        confirmUndoButton.target = self
        confirmUndoButton.action = #selector(confirmUndoPressed(_:))
        confirmUndoButton.bezelStyle = .rounded

        cancelUndoButton.target = self
        cancelUndoButton.action = #selector(cancelUndoPressed(_:))
        cancelUndoButton.bezelStyle = .rounded

        let undoActionRow = NSStackView(views: [loadMoreFilesButton, confirmUndoButton, cancelUndoButton])
        undoActionRow.orientation = .horizontal
        undoActionRow.spacing = 8

        undoContainer.orientation = .vertical
        undoContainer.alignment = .leading
        undoContainer.spacing = 8
        undoContainer.addArrangedSubview(undoHeaderLabel)
        undoContainer.addArrangedSubview(reviewUndoButton)
        undoContainer.addArrangedSubview(undoWarningLabel)
        undoContainer.addArrangedSubview(undoChangesScroll)
        undoContainer.addArrangedSubview(conflictCheckbox)
        undoContainer.addArrangedSubview(undoActionRow)
        undoChangesScroll.widthAnchor.constraint(equalTo: undoContainer.widthAnchor).isActive = true

        // 3. Per-Job Key Switches Panel
        keysHeadingLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        keysListStack.orientation = .vertical
        keysListStack.alignment = .leading
        keysListStack.spacing = 6

        keysContainer.orientation = .vertical
        keysContainer.alignment = .leading
        keysContainer.spacing = 10
        keysContainer.addArrangedSubview(keysHeadingLabel)
        keysContainer.addArrangedSubview(keysListStack)

        // 4. History Detail & Empty Label
        configureReadOnlyTextView(historyDetailText, font: .systemFont(ofSize: NSFont.systemFontSize))
        historyDetailScroll.documentView = historyDetailText
        historyDetailScroll.hasVerticalScroller = true
        historyDetailScroll.drawsBackground = false
        historyDetailScroll.translatesAutoresizingMaskIntoConstraints = false
        historyDetailScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true

        emptyDetailLabel.textColor = .secondaryLabelColor
        emptyDetailLabel.font = .systemFont(ofSize: NSFont.systemFontSize)

        let root = NSStackView(views: [emptyDetailLabel, cardBox, undoContainer, keysContainer, historyDetailScroll])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            cardBox.widthAnchor.constraint(equalTo: root.widthAnchor),
            undoContainer.widthAnchor.constraint(equalTo: root.widthAnchor),
            keysContainer.widthAnchor.constraint(equalTo: root.widthAnchor),
            historyDetailScroll.widthAnchor.constraint(equalTo: root.widthAnchor),
        ])
    }

    private func configureReadOnlyTextView(_ textView: NSTextView, font: NSFont) {
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = font
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 420, height: CGFloat.greatestFiniteMagnitude)
    }

    private func configureButton(_ button: NSButton, tag: Int, action: Selector) {
        button.tag = tag
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.wantsLayer = true
    }

    // MARK: - Rendering

    func render(model: DeskDecisionInboxModel) {
        emptyDetailLabel.isHidden = true
        cardBox.isHidden = true
        undoContainer.isHidden = true
        keysContainer.isHidden = true
        historyDetailScroll.isHidden = true

        switch model.selectedTab {
        case .pending:
            renderPendingCard(model: model)
        case .undo:
            renderUndoInspector(model: model)
        case .keys:
            renderJobKeys(model: model)
        case .history:
            renderHistory(model: model)
        }
    }

    private func renderPendingCard(model: DeskDecisionInboxModel) {
        guard let card = model.selectedCard else {
            emptyDetailLabel.stringValue = model.pendingEmptyMessage
            emptyDetailLabel.isHidden = false
            return
        }

        cardBox.isHidden = false
        kindBadgeLabel.stringValue = card.fenceKind.badgeTitle
        let targetText = (card.actionTarget?.isEmpty == false) ? card.actionTarget! : card.actionId
        targetValueLabel.stringValue = targetText
        descriptionText.string = card.description

        if let callout = card.fenceKind.riskCallout {
            riskCalloutLabel.stringValue = callout
            riskCalloutLabel.isHidden = false
        } else {
            riskCalloutLabel.stringValue = ""
            riskCalloutLabel.isHidden = true
        }

        var metaParts: [String] = ["ID: \(card.decisionId)"]
        if let asked = card.askedAt { metaParts.append("Asked: \(asked)") }
        if let expires = card.expiresAt { metaParts.append("Expires: \(expires)") }
        metaLabel.stringValue = metaParts.joined(separator: " · ")

        let enabled = model.canDecideSelectedCard
        for (action, button) in actionButtons {
            button.isEnabled = enabled
            let isFocused = (model.focusedChoice == action)
            button.title = isFocused
                ? "▸ \(action.buttonTitle) (\(action.shortcutHint))"
                : "\(action.buttonTitle) (\(action.shortcutHint))"
            button.layer?.cornerRadius = 6
            button.layer?.borderWidth = isFocused ? 2 : 0
            button.layer?.borderColor = isFocused ? NSColor.controlAccentColor.cgColor : nil
        }
    }

    private func renderUndoInspector(model: DeskDecisionInboxModel) {
        guard let snap = model.selectedSnapshot else {
            emptyDetailLabel.stringValue = model.snapshotsEmptyMessage
            emptyDetailLabel.isHidden = false
            return
        }

        undoContainer.isHidden = false
        let backupNote = snap.backupExcluded ? "Excluded from Time Machine" : "Not backup-excluded"
        undoHeaderLabel.stringValue = "Job \(snap.jobId) · \(DeskDecisionInboxWording.snapshotStatusLabel(snap.status))\nFolder: \(snap.workDir)\nFiles: \(snap.fileCount) · Method: \(snap.cloneMethod) · \(backupNote)"

        let matchingReview = (model.activeUndoReview?.jobId == snap.jobId) ? model.activeUndoReview : nil
        reviewUndoButton.title = (matchingReview != nil) ? "Reload Changed Files" : DeskDecisionInboxWording.reviewUndoButton
        let needsFreshReinspect = (matchingReview?.truncated == true && matchingReview?.nextAfterPath == nil)
        reviewUndoButton.isEnabled = model.canReviewSelectedSnapshot && !snap.isActive
        reviewUndoButton.isHidden = (matchingReview != nil) && !needsFreshReinspect

        guard let review = matchingReview else {
            undoWarningLabel.stringValue = snap.isActive ? DeskDecisionInboxWording.activeJobUndoDisabled : ""
            undoWarningLabel.isHidden = !snap.isActive
            undoChangesScroll.isHidden = true
            loadMoreFilesButton.isHidden = true
            conflictCheckbox.isHidden = true
            confirmUndoButton.isHidden = true
            cancelUndoButton.isHidden = true
            return
        }

        // Build plain-English warning text
        var warnings: [String] = []
        if let stale = model.undoReviewStaleConflictNotice, !stale.isEmpty {
            warnings.append(stale)
        }
        if review.isActive {
            warnings.append(DeskDecisionInboxWording.activeJobUndoDisabled)
        }
        if review.truncated {
            warnings.append(DeskDecisionInboxWording.truncatedUndoDisabledBanner)
        }
        if let helperWarning = review.warning, !helperWarning.isEmpty, !warnings.contains(helperWarning) {
            warnings.append(helperWarning)
        }
        undoWarningLabel.stringValue = warnings.joined(separator: "\n")
        undoWarningLabel.isHidden = warnings.isEmpty

        // Render full reviewed file list
        var lines: [String] = []
        lines.append("Files to revert (\(review.changesToRevert.count) shown of \(review.changesToRevertCount)):")
        if review.changesToRevert.isEmpty {
            lines.append("  (none)")
        } else {
            for item in review.changesToRevert {
                lines.append("  • [\(item.change)] \(item.path)")
            }
        }
        if !review.conflicts.isEmpty {
            lines.append("")
            lines.append("Later edits that will be overwritten (\(review.conflicts.count)):")
            for item in review.conflicts {
                lines.append("  ! [\(item.change)] \(item.path)")
            }
        }
        undoChangesText.string = lines.joined(separator: "\n")
        undoChangesScroll.isHidden = false

        loadMoreFilesButton.isHidden = !review.truncated || review.nextAfterPath == nil
        loadMoreFilesButton.isEnabled = model.canLoadMoreUndoFiles

        conflictCheckbox.isHidden = !review.requiresConflictConfirmation
        conflictCheckbox.state = model.conflictOverwriteAcknowledged ? .on : .off
        conflictCheckbox.isEnabled = model.canAcknowledgeUndoConflict

        confirmUndoButton.isHidden = false
        confirmUndoButton.isEnabled = model.canConfirmUndo
        cancelUndoButton.isHidden = false
        cancelUndoButton.isEnabled = !model.isMutating
    }

    private func renderJobKeys(model: DeskDecisionInboxModel) {
        guard let jobId = model.selectedKeysJobId else {
            emptyDetailLabel.stringValue = DeskDecisionInboxWording.emptyKeys
            emptyDetailLabel.isHidden = false
            return
        }
        keysContainer.isHidden = false
        keysHeadingLabel.stringValue = "Key switches for job \(jobId) (names only — secrets never appear here)"

        for view in keysListStack.arrangedSubviews {
            keysListStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        keySwitchesByName.removeAll()

        if model.jobKeySwitches.isEmpty {
            let none = NSTextField(labelWithString: "No key switches recorded for this job.")
            none.textColor = .secondaryLabelColor
            keysListStack.addArrangedSubview(none)
            return
        }

        for item in model.jobKeySwitches {
            let label = NSTextField(labelWithString: item.keyName)
            label.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            let toggle = NSSwitch()
            toggle.state = item.enabled ? .on : .off
            toggle.isEnabled = model.canToggleKeys
            toggle.identifier = NSUserInterfaceItemIdentifier(item.keyName)
            toggle.target = self
            toggle.action = #selector(keySwitchToggled(_:))
            keySwitchesByName[item.keyName] = toggle

            let row = NSStackView(views: [label, toggle])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 12
            keysListStack.addArrangedSubview(row)
        }
    }

    private func renderHistory(model: DeskDecisionInboxModel) {
        if model.historyEntries.isEmpty {
            emptyDetailLabel.stringValue = DeskDecisionInboxWording.emptyHistory
            emptyDetailLabel.isHidden = false
            return
        }
        historyDetailScroll.isHidden = false
        let lines = model.historyEntries.map { entry -> String in
            var parts = ["#\(entry.seq) [\(entry.type)]"]
            if let decisionId = entry.decisionId { parts.append(decisionId) }
            if let answer = entry.answer { parts.append("answer: \(answer)") }
            if let source = entry.source { parts.append("by: \(source)") }
            if let outcome = entry.outcome { parts.append("outcome: \(outcome)") }
            if let at = entry.at { parts.append(at) }
            let header = parts.joined(separator: " · ")
            if let desc = entry.description, !desc.isEmpty {
                return "\(header)\n  \(desc)"
            }
            return header
        }
        historyDetailText.string = lines.joined(separator: "\n\n")
    }

    // MARK: - Actions

    @objc private func decisionButtonPressed(_ sender: NSButton) {
        guard let action = DeskDecisionAction(rawValue: sender.tag) else { return }
        onDecisionAction?(action)
    }

    @objc private func reviewUndoPressed(_ sender: Any?) {
        onReviewUndo?()
    }

    @objc private func loadMoreFilesPressed(_ sender: Any?) {
        onLoadMoreFiles?()
    }

    @objc private func conflictCheckboxPressed(_ sender: NSButton) {
        onConflictCheckboxToggled?(sender.state == .on)
    }

    @objc private func confirmUndoPressed(_ sender: Any?) {
        onConfirmUndo?()
    }

    @objc private func cancelUndoPressed(_ sender: Any?) {
        onCancelUndo?()
    }

    @objc private func keySwitchToggled(_ sender: NSSwitch) {
        guard let keyName = sender.identifier?.rawValue, !keyName.isEmpty else { return }
        onToggleJobKey?(keyName, sender.state == .on)
    }
}

// MARK: - Window Subclass Routing Non-Repeat Batch Triage Keys

private final class DeskDecisionInboxWindow: NSWindow {
    weak var keyRouter: DeskDecisionInboxWindowController?

    override func sendEvent(_ event: NSEvent) {
        if let router = keyRouter {
            if event.type == .keyDown {
                let hasDisallowedMod = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
                if router.handleKeyDown(
                    keyCode: event.keyCode,
                    isARepeat: event.isARepeat,
                    charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                    hasDisallowedModifier: hasDisallowedMod
                ) {
                    return
                }
            } else if event.type == .keyUp {
                router.handleKeyUp(keyCode: event.keyCode)
            }
        }
        super.sendEvent(event)
    }
}

// MARK: - Native AppKit Decision Inbox Window Controller

/// Native AppKit Decision Inbox window for True Convo Test
/// (docs/plans/engine-join-fence.md, PR 3).
///
/// Always closable in every state (including not set up, disconnected, stopped,
/// contract version mismatch, busy ledger, damaged ledger/snapshots, or active
/// conflict review). Enforces single non-repeat physical keypresses during
/// keyboard batch triage via `DeskBatchKeyGuard`.
@MainActor
public final class DeskDecisionInboxWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    public static let windowIdentifier = NSUserInterfaceItemIdentifier("true-convo-decision-inbox")

    public let model: DeskDecisionInboxModel
    public let inspector = DeskFenceInspectorView()
    public private(set) var keyGuard = DeskBatchKeyGuard()

    let tabControl = NSSegmentedControl(labels: DeskDecisionInboxTab.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    let retryButton = NSButton(title: DeskDecisionInboxWording.retryButton, target: nil, action: nil)
    let refreshButton = NSButton(title: DeskDecisionInboxWording.refreshButton, target: nil, action: nil)
    let loadMoreListButton = NSButton(title: DeskDecisionInboxWording.loadMoreDecisionsButton, target: nil, action: nil)

    let noticeLabel = NSTextField(wrappingLabelWithString: "")
    let caveatLabel = NSTextField(wrappingLabelWithString: DeskDecisionInboxWording.inventedCaveat)
    let listTable = NSTableView()
    let listScroll = NSScrollView()

    private var shownRows: [String] = []
    private var isRendering = false
    private var lastRenderedDecisionId: String?
    private var activeTasks: [UUID: Task<Void, Never>] = [:]

    public init(provider: DeskDecisionInboxProviding) {
        model = DeskDecisionInboxModel(provider: provider)
        let window = DeskDecisionInboxWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        window.identifier = Self.windowIdentifier
        window.title = DeskDecisionInboxWording.windowTitle
        window.contentMinSize = NSSize(width: 760, height: 480)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.keyRouter = self
        build(in: window)
        wireInspectorCallbacks()
        model.onChange = { [weak self] in self?.render() }
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    public func open() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        runTask { [weak self] in await self?.model.refresh() }
    }

    public func shutDown() {
        cancelAllTasks()
        keyGuard.resetAllHeldKeys()
        window?.close()
    }

    public func windowDidResignKey(_ notification: Notification) {
        keyGuard.resetAllHeldKeys()
    }

    public func windowWillClose(_ notification: Notification) {
        cancelAllTasks()
        keyGuard.resetAllHeldKeys()
    }

    private func cancelAllTasks() {
        for task in activeTasks.values {
            task.cancel()
        }
        activeTasks.removeAll()
    }

    // MARK: - Keyboard Batch Triage Entry Points

    /// Handles a key-down event during Pending Decisions review.
    /// Returns `true` when the event was consumed by the Decision Inbox (including
    /// when a repeated/held confirmation key is intentionally suppressed).
    @discardableResult
    public func handleKeyDown(keyCode: UInt16,
                              isARepeat: Bool,
                              charactersIgnoringModifiers: String?,
                              hasDisallowedModifier: Bool = false) -> Bool {
        guard model.selectedTab == .pending else { return false }
        guard let decoded = DeskBatchKeyGuard.decodeCommand(
            keyCode: keyCode,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            hasDisallowedModifier: hasDisallowedModifier
        ) else {
            return false
        }

        // Respect macOS native keyboard focus (Full Keyboard Access / Tab navigation):
        // - If a choice button (Approve/Deny/Keep Pending/Withdraw) is firstResponder,
        //   synchronize `model.focusedChoice` to that button before confirming.
        // - If another native NSControl (e.g. Refresh, Retry, Load More, tab control)
        //   has keyboard focus, do NOT hijack Space/Return into approving a decision card.
        if case .confirmFocusedChoice = decoded {
            let responder = window?.firstResponder
            if let nativeChoice = inspector.choiceAction(for: responder) {
                model.setFocusedChoice(nativeChoice)
            } else if responder is NSControl, responder !== listTable {
                return false
            }
        }
        if case .previousChoice = decoded, window?.firstResponder === tabControl { return false }
        if case .nextChoice = decoded, window?.firstResponder === tabControl { return false }

        // Unfenced overrides must never be approved by a single-key "a" shortcut.
        if case .triggerAction(.approve) = decoded, model.selectedCard?.fenceKind == .unfencedOverride {
            return true
        }

        // Let the guard decide whether this physical keypress is allowed.
        guard let accepted = keyGuard.acceptKeyDown(
            keyCode: keyCode,
            isARepeat: isARepeat,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            hasDisallowedModifier: hasDisallowedModifier,
            activeCardId: model.selectedDecisionId
        ) else {
            // Suppress key-repeat or held-key confirmation events so AppKit does not beep
            // or trigger a default button action on the next card.
            switch decoded {
            case .confirmFocusedChoice, .triggerAction:
                return true
            default:
                return false
            }
        }

        switch accepted {
        case .previousCard:
            model.moveCardSelection(delta: -1)
            syncNativeChoiceFocusIfNeeded()
            return true
        case .nextCard:
            model.moveCardSelection(delta: 1)
            syncNativeChoiceFocusIfNeeded()
            return true
        case .previousChoice:
            model.moveChoiceFocus(delta: -1)
            syncNativeChoiceFocusIfNeeded()
            return true
        case .nextChoice:
            model.moveChoiceFocus(delta: 1)
            syncNativeChoiceFocusIfNeeded()
            return true
        case .confirmFocusedChoice:
            guard model.canDecideSelectedCard, let cardId = model.selectedDecisionId else { return true }
            let action = inspector.choiceAction(for: window?.firstResponder) ?? model.focusedChoice
            model.setFocusedChoice(action)
            runTask { [weak self] in await self?.model.decide(decisionId: cardId, action: action) }
            return true
        case .triggerAction(let action):
            guard model.canDecideSelectedCard, let cardId = model.selectedDecisionId else { return true }
            model.setFocusedChoice(action)
            syncNativeChoiceFocusIfNeeded()
            runTask { [weak self] in await self?.model.decide(decisionId: cardId, action: action) }
            return true
        }
    }

    private func syncNativeChoiceFocusIfNeeded() {
        guard let win = window else { return }
        if inspector.choiceAction(for: win.firstResponder) != nil {
            win.makeFirstResponder(inspector.button(for: model.focusedChoice))
        }
    }

    public func handleKeyUp(keyCode: UInt16) {
        keyGuard.recordKeyUp(keyCode: keyCode)
    }

    // MARK: - Layout

    private func build(in window: NSWindow) {
        tabControl.selectedSegment = 0
        tabControl.target = self
        tabControl.action = #selector(tabChanged(_:))

        retryButton.target = self
        retryButton.action = #selector(retryPressed(_:))
        retryButton.bezelStyle = .rounded

        refreshButton.target = self
        refreshButton.action = #selector(refreshPressed(_:))
        refreshButton.bezelStyle = .rounded

        loadMoreListButton.target = self
        loadMoreListButton.action = #selector(loadMorePressed(_:))
        loadMoreListButton.bezelStyle = .rounded

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toolbar = NSStackView(views: [tabControl, spacer, retryButton, refreshButton])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 8

        noticeLabel.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        noticeLabel.textColor = .systemOrange

        caveatLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caveatLabel.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.resizingMask = .autoresizingMask
        listTable.addTableColumn(column)
        listTable.headerView = nil
        listTable.rowHeight = 44
        listTable.dataSource = self
        listTable.delegate = self
        listTable.allowsMultipleSelection = false
        listTable.allowsEmptySelection = true

        listScroll.documentView = listTable
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        listScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true

        let leftPane = NSStackView(views: [listScroll, loadMoreListButton])
        leftPane.orientation = .vertical
        leftPane.alignment = .leading
        leftPane.spacing = 6
        listScroll.widthAnchor.constraint(equalTo: leftPane.widthAnchor).isActive = true

        let split = NSStackView(views: [leftPane, inspector])
        split.orientation = .horizontal
        split.alignment = .top
        split.spacing = 14
        leftPane.widthAnchor.constraint(equalTo: split.widthAnchor, multiplier: 0.36).isActive = true
        leftPane.heightAnchor.constraint(equalTo: split.heightAnchor).isActive = true
        inspector.heightAnchor.constraint(equalTo: split.heightAnchor).isActive = true
        split.heightAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true

        let root = NSStackView(views: [toolbar, noticeLabel, caveatLabel, split])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(root)
        window.contentView = content
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            toolbar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            split.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
        ])
    }

    private func wireInspectorCallbacks() {
        inspector.onDecisionAction = { [weak self] action in
            guard let self, let cardId = self.model.selectedDecisionId else { return }
            self.model.setFocusedChoice(action)
            self.runTask { [weak self] in await self?.model.decide(decisionId: cardId, action: action) }
        }
        inspector.onReviewUndo = { [weak self] in
            self?.runTask { [weak self] in await self?.model.inspectSelectedSnapshot() }
        }
        inspector.onLoadMoreFiles = { [weak self] in
            self?.runTask { [weak self] in await self?.model.loadMoreUndoFiles() }
        }
        inspector.onConflictCheckboxToggled = { [weak self] checked in
            self?.model.setConflictOverwriteAcknowledged(checked)
        }
        inspector.onConfirmUndo = { [weak self] in
            self?.runTask { [weak self] in await self?.model.confirmActiveUndo() }
        }
        inspector.onCancelUndo = { [weak self] in
            self?.model.dismissUndoReview()
        }
        inspector.onToggleJobKey = { [weak self] keyName, enabled in
            self?.runTask { [weak self] in await self?.model.toggleJobKey(keyName: keyName, enabled: enabled) }
        }
    }

    // MARK: - Render

    func render() {
        isRendering = true
        defer { isRendering = false }

        tabControl.selectedSegment = model.selectedTab.rawValue
        retryButton.isHidden = !model.showsRetryButton
        retryButton.isEnabled = !model.isRefreshing && !model.isMutating
        refreshButton.isEnabled = !model.isRefreshing && !model.isMutating

        var notices: [String] = []
        if let top = model.topNoticeText, !top.isEmpty {
            notices.append(top)
        }
        if model.selectedTab == .pending && model.pendingTruncated {
            notices.append(DeskDecisionInboxWording.truncatedPendingBanner)
        } else if model.selectedTab == .undo && model.snapshotsTruncated {
            notices.append(DeskDecisionInboxWording.truncatedSnapshotsBanner)
        }
        noticeLabel.stringValue = notices.joined(separator: "\n")
        noticeLabel.isHidden = notices.isEmpty

        switch model.selectedTab {
        case .pending:
            shownRows = model.pendingCards.map { card in
                let target = card.actionTarget ?? card.actionId
                return "\(card.fenceKind.badgeTitle)\n\(target)"
            }
            loadMoreListButton.title = DeskDecisionInboxWording.loadMoreDecisionsButton
            loadMoreListButton.isHidden = !model.pendingTruncated
            loadMoreListButton.isEnabled = model.canLoadMoreDecisions
        case .undo:
            shownRows = model.snapshots.map { snap in
                "\(snap.jobId) · \(DeskDecisionInboxWording.snapshotStatusLabel(snap.status))\n\(snap.workDir)"
            }
            loadMoreListButton.title = DeskDecisionInboxWording.loadMoreSnapshotsButton
            loadMoreListButton.isHidden = !model.snapshotsTruncated
            loadMoreListButton.isEnabled = model.canLoadMoreSnapshots
        case .keys:
            shownRows = model.snapshots.map { snap in
                "\(snap.jobId)\n\(DeskDecisionInboxWording.snapshotStatusLabel(snap.status))"
            }
            loadMoreListButton.title = DeskDecisionInboxWording.loadMoreSnapshotsButton
            loadMoreListButton.isHidden = !model.snapshotsTruncated
            loadMoreListButton.isEnabled = model.canLoadMoreSnapshots
        case .history:
            shownRows = model.historyEntries.map { entry in
                "#\(entry.seq) · \(entry.type)\n\(entry.decisionId ?? "")"
            }
            loadMoreListButton.isHidden = true
        }

        listTable.isEnabled = !model.isMutating
        listTable.reloadData()
        selectCurrentRowInTable()
        inspector.render(model: model)
        if model.selectedTab == .pending {
            let currentId = model.selectedDecisionId
            if currentId != lastRenderedDecisionId {
                lastRenderedDecisionId = currentId
                if currentId != nil {
                    syncNativeChoiceFocusIfNeeded()
                }
            }
        } else {
            lastRenderedDecisionId = nil
        }
    }

    private func selectCurrentRowInTable() {
        let index: Int?
        switch model.selectedTab {
        case .pending:
            index = model.pendingCards.firstIndex { $0.decisionId == model.selectedDecisionId }
        case .undo:
            index = model.snapshots.firstIndex { $0.jobId == model.selectedSnapshotJobId }
        case .keys:
            index = model.snapshots.firstIndex { $0.jobId == model.selectedKeysJobId }
        case .history:
            index = model.historyEntries.isEmpty ? nil : 0
        }
        if let index {
            listTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            listTable.deselectAll(nil)
        }
    }

    private func runTask(_ operation: @escaping @MainActor () async -> Void) {
        let taskId = UUID()
        activeTasks[taskId] = Task { @MainActor [weak self] in
            defer { self?.activeTasks.removeValue(forKey: taskId) }
            await operation()
        }
    }

    // MARK: - Controls

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        guard let tab = DeskDecisionInboxTab(rawValue: sender.selectedSegment) else { return }
        keyGuard.resetAllHeldKeys()
        model.selectTab(tab)
        if tab == .history {
            runTask { [weak self] in await self?.model.refreshHistory() }
        }
    }

    @objc private func retryPressed(_ sender: Any?) {
        runTask { [weak self] in await self?.model.retry() }
    }

    @objc private func refreshPressed(_ sender: Any?) {
        runTask { [weak self] in await self?.model.refresh() }
    }

    @objc private func loadMorePressed(_ sender: Any?) {
        switch model.selectedTab {
        case .pending:
            runTask { [weak self] in await self?.model.loadMoreDecisions() }
        case .undo, .keys:
            runTask { [weak self] in await self?.model.loadMoreSnapshots() }
        case .history:
            break
        }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        shownRows.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("decision-row")
        let field = (tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField)
            ?? NSTextField(wrappingLabelWithString: "")
        field.identifier = identifier
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.maximumNumberOfLines = 2
        field.lineBreakMode = .byTruncatingMiddle
        field.stringValue = row < shownRows.count ? shownRows[row] : ""
        return field
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRendering, !model.isMutating else { return }
        let row = listTable.selectedRow
        guard row >= 0 else { return }

        switch model.selectedTab {
        case .pending:
            if row < model.pendingCards.count {
                model.selectDecision(id: model.pendingCards[row].decisionId)
            }
        case .undo:
            if row < model.snapshots.count {
                model.selectSnapshot(jobId: model.snapshots[row].jobId)
            }
        case .keys:
            if row < model.snapshots.count {
                let jobId = model.snapshots[row].jobId
                runTask { [weak self] in await self?.model.loadJobKeys(jobId: jobId) }
            }
        case .history:
            break
        }
    }
}
