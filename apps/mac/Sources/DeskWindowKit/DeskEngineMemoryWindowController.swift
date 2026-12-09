import AppKit
import Foundation

/// Native AppKit Memory window for True Convo Test (docs/plans/engine-join-memory.md,
/// pull request 3). Mirrors `DeskEngineRunsWindowController` so human-only memory
/// operations stay completely out of WebView JavaScript and `DeskHostProtocol`.
/// Closable in every state (including locked, unreadable, or version mismatch).
@MainActor
public final class DeskEngineMemoryWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    public static let windowIdentifier = NSUserInterfaceItemIdentifier("true-convo-engine-memory")

    public let model: DeskEngineMemoryModel

    // Top controls
    let tabControl = NSSegmentedControl(labels: DeskEngineMemoryTab.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    let spacePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let searchField = NSSearchField()
    let undoButton = NSButton(title: DeskEngineMemoryWording.undoButton, target: nil, action: nil)
    let retryButton = NSButton(title: DeskEngineMemoryWording.retryButton, target: nil, action: nil)
    let refreshButton = NSButton(title: DeskEngineMemoryWording.refreshButton, target: nil, action: nil)

    // Notices & empty state
    let noticeLabel = NSTextField(wrappingLabelWithString: "")
    let caveatLabel = NSTextField(wrappingLabelWithString: DeskEngineMemoryWording.inventedCaveat)
    let emptyLabel = NSTextField(wrappingLabelWithString: "")

    // Master list & detail pane
    let table = NSTableView()
    let detailText = NSTextView()
    let draftField = NSTextField()

    // Action buttons
    let proposalSpacePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let keepButton = NSButton(title: DeskEngineMemoryWording.keepButton, target: nil, action: nil)
    let editKeepButton = NSButton(title: DeskEngineMemoryWording.editKeepButton, target: nil, action: nil)
    let dropButton = NSButton(title: DeskEngineMemoryWording.dropButton, target: nil, action: nil)

    let saveEditButton = NSButton(title: DeskEngineMemoryWording.saveEditButton, target: nil, action: nil)
    let pinButton = NSButton(title: DeskEngineMemoryWording.pinButton, target: nil, action: nil)
    let allowCloudButton = NSButton(title: DeskEngineMemoryWording.allowCloudButton, target: nil, action: nil)
    let targetSpacePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let shareButton = NSButton(title: DeskEngineMemoryWording.shareButton, target: nil, action: nil)
    let moveButton = NSButton(title: DeskEngineMemoryWording.moveButton, target: nil, action: nil)
    let forgetButton = NSButton(title: DeskEngineMemoryWording.forgetButton, target: nil, action: nil)

    let restoreButton = NSButton(title: DeskEngineMemoryWording.restoreButton, target: nil, action: nil)
    let undoForgetButton = NSButton(title: DeskEngineMemoryWording.undoForgetButton, target: nil, action: nil)

    let listScroll = NSScrollView()
    let detailScroll = NSScrollView()
    let splitView = NSStackView()
    private let inboxActions = NSStackView()
    private let memoryActions = NSStackView()
    private let trashActions = NSStackView()
    private var shownRows: [String] = []
    private var shownSpaceIds: [String?] = [nil]
    private var shownProposalSpaceIds: [String] = []
    private var shownTargetSpaceIds: [String] = []
    /// Suppresses re-entrant `tableViewSelectionDidChange` callbacks during programmatic `render()`.
    private var isRendering = false

    public init(provider: DeskEngineMemoryProviding) {
        model = DeskEngineMemoryModel(provider: provider)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: true)
        window.identifier = Self.windowIdentifier
        window.title = DeskEngineMemoryWording.windowTitle
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build(in: window)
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
        Task { await model.refresh() }
    }

    public func shutDown() {
        window?.close()
    }

    // MARK: - Layout

    private func build(in window: NSWindow) {
        tabControl.selectedSegment = 0
        tabControl.target = self
        tabControl.action = #selector(tabChanged(_:))

        spacePopup.target = self
        spacePopup.action = #selector(spaceChanged(_:))

        searchField.placeholderString = "Search memory…"
        searchField.sendsWholeSearchString = true
        searchField.target = self
        searchField.action = #selector(searchSubmitted(_:))
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true

        configureButton(undoButton, action: #selector(undoPressed(_:)))
        configureButton(retryButton, action: #selector(retryPressed(_:)))
        configureButton(refreshButton, action: #selector(refreshPressed(_:)))

        let toolbar = NSStackView(views: [tabControl, spacePopup, searchField, undoButton, retryButton, refreshButton])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 8
        toolbar.setContentHuggingPriority(.required, for: .vertical)
        toolbar.setContentCompressionResistancePriority(.required, for: .vertical)

        noticeLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        noticeLabel.setContentHuggingPriority(.required, for: .vertical)
        noticeLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        caveatLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caveatLabel.textColor = .secondaryLabelColor
        caveatLabel.setContentHuggingPriority(.required, for: .vertical)
        caveatLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("memory-row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 40
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true

        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        listScroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.setContentHuggingPriority(.defaultHigh, for: .vertical)
        emptyLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        let left = NSStackView(views: [emptyLabel, listScroll])
        left.orientation = .vertical
        left.alignment = .leading
        left.distribution = .fill
        left.spacing = 8
        emptyLabel.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
        listScroll.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true

        detailText.frame = NSRect(x: 0, y: 0, width: 460, height: 240)
        detailText.isEditable = false
        detailText.isSelectable = true
        detailText.drawsBackground = false
        detailText.font = .systemFont(ofSize: NSFont.systemFontSize)
        detailText.textContainerInset = NSSize(width: 8, height: 8)
        detailText.isHorizontallyResizable = false
        detailText.isVerticallyResizable = true
        detailText.autoresizingMask = [.width]
        detailText.minSize = NSSize(width: 0, height: 0)
        detailText.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        detailText.textContainer?.widthTracksTextView = true
        detailText.textContainer?.containerSize = NSSize(width: 460, height: CGFloat.greatestFiniteMagnitude)
        detailScroll.documentView = detailText
        detailScroll.hasVerticalScroller = true
        detailScroll.drawsBackground = false
        detailScroll.borderType = .bezelBorder
        detailScroll.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        detailScroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        draftField.placeholderString = "Edit memory wording here…"
        draftField.delegate = self
        draftField.usesSingleLineMode = false
        draftField.lineBreakMode = .byWordWrapping
        draftField.setContentHuggingPriority(.defaultHigh, for: .vertical)
        draftField.setContentCompressionResistancePriority(.required, for: .vertical)

        proposalSpacePopup.target = self
        proposalSpacePopup.action = #selector(proposalSpaceChanged(_:))
        configureButton(keepButton, action: #selector(keepPressed(_:)))
        configureButton(editKeepButton, action: #selector(editKeepPressed(_:)))
        configureButton(dropButton, action: #selector(dropPressed(_:)))
        inboxActions.orientation = .horizontal
        inboxActions.spacing = 8
        inboxActions.setViews([proposalSpacePopup, keepButton, editKeepButton, dropButton], in: .leading)
        inboxActions.setContentHuggingPriority(.required, for: .vertical)

        configureButton(saveEditButton, action: #selector(saveEditPressed(_:)))
        configureButton(pinButton, action: #selector(pinPressed(_:)))
        configureButton(allowCloudButton, action: #selector(allowCloudPressed(_:)))
        targetSpacePopup.target = self
        targetSpacePopup.action = #selector(targetSpaceChanged(_:))
        configureButton(shareButton, action: #selector(sharePressed(_:)))
        configureButton(moveButton, action: #selector(movePressed(_:)))
        configureButton(forgetButton, action: #selector(forgetPressed(_:)))
        let memoryRow1 = NSStackView(views: [saveEditButton, pinButton, allowCloudButton, forgetButton])
        memoryRow1.orientation = .horizontal
        memoryRow1.spacing = 6
        let memoryRow2 = NSStackView(views: [targetSpacePopup, shareButton, moveButton])
        memoryRow2.orientation = .horizontal
        memoryRow2.spacing = 6
        memoryActions.orientation = .vertical
        memoryActions.alignment = .leading
        memoryActions.spacing = 6
        memoryActions.setViews([memoryRow1, memoryRow2], in: .top)
        memoryActions.setContentHuggingPriority(.required, for: .vertical)

        configureButton(restoreButton, action: #selector(restorePressed(_:)))
        configureButton(undoForgetButton, action: #selector(undoForgetPressed(_:)))
        trashActions.orientation = .horizontal
        trashActions.spacing = 8
        trashActions.setViews([restoreButton, undoForgetButton], in: .leading)
        trashActions.setContentHuggingPriority(.required, for: .vertical)

        let right = NSStackView(views: [detailScroll, draftField, inboxActions, memoryActions, trashActions])
        right.orientation = .vertical
        right.alignment = .leading
        right.distribution = .fill
        right.spacing = 8
        detailScroll.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        detailScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        draftField.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        draftField.heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true

        splitView.orientation = .horizontal
        splitView.alignment = .top
        splitView.distribution = .fill
        splitView.spacing = 12
        splitView.setViews([left, right], in: .leading)
        splitView.setContentHuggingPriority(.defaultLow, for: .vertical)
        left.widthAnchor.constraint(equalTo: splitView.widthAnchor, multiplier: 0.4).isActive = true
        left.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        left.heightAnchor.constraint(equalTo: splitView.heightAnchor).isActive = true
        right.heightAnchor.constraint(equalTo: splitView.heightAnchor).isActive = true

        let all = NSStackView(views: [toolbar, noticeLabel, caveatLabel, splitView])
        all.orientation = .vertical
        all.alignment = .leading
        all.distribution = .fill
        all.spacing = 8
        all.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        all.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 920, height: 600))
        content.addSubview(all)
        window.contentView = content
        window.contentMinSize = NSSize(width: 760, height: 480)
        NSLayoutConstraint.activate([
            all.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            all.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            all.topAnchor.constraint(equalTo: content.topAnchor),
            all.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            toolbar.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -24),
            noticeLabel.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -24),
            caveatLabel.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -24),
            splitView.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -24),
            splitView.heightAnchor.constraint(greaterThanOrEqualToConstant: 360),
        ])
        window.setContentSize(NSSize(width: 920, height: 600))
    }

    private func configureButton(_ button: NSButton, action: Selector) {
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
    }

    // MARK: - Rendering

    func render() {
        isRendering = true
        defer { isRendering = false }

        tabControl.selectedSegment = model.activeTab.rawValue
        tabControl.isEnabled = !model.isBusy
        refreshSpacePopup()
        spacePopup.isEnabled = !model.isBusy && (model.activeTab == .memories || model.activeTab == .search)
        searchField.isEnabled = !model.isBusy

        noticeLabel.stringValue = model.notice ?? ""
        noticeLabel.isHidden = model.notice == nil

        undoButton.isEnabled = model.canUndo
        retryButton.isHidden = !model.offersRetry
        retryButton.isEnabled = !model.isBusy
        refreshButton.isEnabled = !model.isBusy
        table.isEnabled = !model.isBusy

        let rows = currentRows()
        if rows != shownRows {
            shownRows = rows
            table.reloadData()
        }
        let ids = currentRowIDs()
        if let sel = model.selectedId, let idx = ids.firstIndex(of: sel) {
            if table.selectedRow != idx {
                table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            }
        } else if table.selectedRow != -1 {
            table.deselectAll(nil)
        }

        if let empty = model.emptyStateText {
            emptyLabel.stringValue = empty
            emptyLabel.isHidden = false
            listScroll.isHidden = rows.isEmpty
        } else {
            emptyLabel.isHidden = true
            listScroll.isHidden = rows.isEmpty
        }

        let detail = currentDetailText()
        if detailText.string != detail {
            detailText.string = detail
        }

        // Preserve user-typed draft in the text field whenever model.draftText matches or updates.
        if draftField.stringValue != model.draftText {
            draftField.stringValue = model.draftText
        }

        let showDraft = (model.activeTab == .inbox && model.selectedProposal != nil && model.selectedProposal?.kind != "retire")
            || (model.activeTab == .memories && model.selectedMemory != nil)
            || model.hasOrphanedDraft
        draftField.isHidden = !showDraft
        draftField.isEditable = showDraft && !model.isBusy

        renderActions()
    }

    private func renderActions() {
        let canWrite = model.writesEnabled

        if let proposal = model.selectedProposal {
            inboxActions.isHidden = false
            let isRetire = proposal.kind == "retire"
            let needsSpace = model.selectedProposalNeedsSpace
            if needsSpace {
                refreshProposalSpacePopup()
                proposalSpacePopup.isHidden = false
                proposalSpacePopup.isEnabled = canWrite && !shownProposalSpaceIds.isEmpty
            } else {
                proposalSpacePopup.isHidden = true
            }
            keepButton.title = isRetire
                ? (proposal.sensitive ? DeskEngineMemoryWording.retireSensitiveButton : DeskEngineMemoryWording.retireButton)
                : (proposal.sensitive ? DeskEngineMemoryWording.saveSensitiveButton : DeskEngineMemoryWording.keepButton)
            editKeepButton.title = proposal.sensitive ? DeskEngineMemoryWording.editSaveSensitiveButton : DeskEngineMemoryWording.editKeepButton
            editKeepButton.isHidden = isRetire
            keepButton.isEnabled = model.canAcceptSelectedProposal
            editKeepButton.isEnabled = !isRetire && model.canAcceptSelectedProposal && !model.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            dropButton.isEnabled = canWrite
        } else {
            inboxActions.isHidden = true
        }

        if let memory = model.selectedMemory {
            memoryActions.isHidden = false
            saveEditButton.isEnabled = canWrite && !model.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            pinButton.title = memory.pinned ? DeskEngineMemoryWording.unpinButton : DeskEngineMemoryWording.pinButton
            pinButton.isEnabled = canWrite
            allowCloudButton.title = memory.cloud ? DeskEngineMemoryWording.cloudAllowedLabel : DeskEngineMemoryWording.allowCloudButton
            allowCloudButton.isEnabled = canWrite && !memory.cloud
            refreshTargetSpacePopup(excluding: memory.space)
            let hasTargetSpace = !shownTargetSpaceIds.isEmpty
            let targetIndex = targetSpacePopup.indexOfSelectedItem
            let selectedTargetSpaceId = shownTargetSpaceIds.indices.contains(targetIndex) ? shownTargetSpaceIds[targetIndex] : nil
            let canShareTarget = selectedTargetSpaceId.map { !memory.shares.contains($0) } ?? false
            targetSpacePopup.isEnabled = canWrite && hasTargetSpace
            shareButton.isEnabled = canWrite && canShareTarget
            moveButton.isEnabled = canWrite && hasTargetSpace
            forgetButton.isEnabled = canWrite
        } else {
            memoryActions.isHidden = true
        }

        if let trash = model.selectedTrashItem {
            trashActions.isHidden = false
            restoreButton.isEnabled = canWrite
            undoForgetButton.isEnabled = canWrite && trash.forgetOpId != nil
        } else {
            trashActions.isHidden = true
        }
    }

    private func refreshSpacePopup() {
        let desiredIds: [String?] = [nil] + model.spaces.map { Optional($0.id) }
        if desiredIds != shownSpaceIds {
            shownSpaceIds = desiredIds
            spacePopup.removeAllItems()
            spacePopup.menu?.addItem(NSMenuItem(title: DeskEngineMemoryWording.allSpacesTitle, action: nil, keyEquivalent: ""))
            for space in model.spaces {
                spacePopup.menu?.addItem(NSMenuItem(title: space.name, action: nil, keyEquivalent: ""))
            }
        }
        if let idx = shownSpaceIds.firstIndex(of: model.selectedSpaceId) {
            spacePopup.selectItem(at: idx)
        }
    }

    private func refreshProposalSpacePopup() {
        let ids = model.spaces.map(\.id)
        if ids != shownProposalSpaceIds {
            shownProposalSpaceIds = ids
            proposalSpacePopup.removeAllItems()
            for space in model.spaces {
                proposalSpacePopup.menu?.addItem(NSMenuItem(title: space.name, action: nil, keyEquivalent: ""))
            }
        }
        if let picked = model.selectedProposalSpaceId, let idx = shownProposalSpaceIds.firstIndex(of: picked) {
            proposalSpacePopup.selectItem(at: idx)
        }
    }

    private func refreshTargetSpacePopup(excluding currentSpaceId: String) {
        let candidates = model.spaces.filter { $0.id != currentSpaceId }
        let ids = candidates.map(\.id)
        if ids != shownTargetSpaceIds {
            shownTargetSpaceIds = ids
            targetSpacePopup.removeAllItems()
            for space in candidates {
                targetSpacePopup.menu?.addItem(NSMenuItem(title: space.name, action: nil, keyEquivalent: ""))
            }
        }
    }

    private func currentRows() -> [String] {
        switch model.activeTab {
        case .inbox:
            return model.proposals.map(DeskEngineMemoryWording.proposalRow)
        case .memories:
            return model.memories.map(DeskEngineMemoryWording.memoryRow)
        case .trash:
            return model.trashItems.map(DeskEngineMemoryWording.trashRow)
        case .search:
            return (model.searchResult?.hits ?? []).map(DeskEngineMemoryWording.searchRow)
        }
    }

    private func currentRowIDs() -> [String] {
        switch model.activeTab {
        case .inbox: return model.proposals.map(\.id)
        case .memories: return model.memories.map(\.id)
        case .trash: return model.trashItems.map(\.id)
        case .search: return (model.searchResult?.hits ?? []).map(\.id)
        }
    }

    private func currentDetailText() -> String {
        switch model.activeTab {
        case .inbox:
            if let proposal = model.selectedProposal {
                return DeskEngineMemoryWording.proposalDetail(proposal, targetsState: model.selectedProposalTargetsState)
            }
            if model.hasOrphanedDraft { return DeskEngineMemoryWording.removedWithDraft }
            return model.proposals.isEmpty ? "" : DeskEngineMemoryWording.pickAnItem
        case .memories:
            if let memory = model.selectedMemory {
                return DeskEngineMemoryWording.memoryDetail(memory, detail: model.selectedMemoryDetail)
            }
            if model.hasOrphanedDraft { return DeskEngineMemoryWording.removedWithDraft }
            return model.memories.isEmpty ? "" : DeskEngineMemoryWording.pickAnItem
        case .trash:
            if let item = model.selectedTrashItem { return DeskEngineMemoryWording.trashDetail(item) }
            return model.trashItems.isEmpty ? "" : DeskEngineMemoryWording.pickAnItem
        case .search:
            if let hit = model.selectedSearchHit { return DeskEngineMemoryWording.searchDetail(hit) }
            return (model.searchResult?.hits.isEmpty ?? true) ? "" : DeskEngineMemoryWording.pickAnItem
        }
    }

    // MARK: - Actions

    @objc func tabChanged(_ sender: Any?) {
        guard let tab = DeskEngineMemoryTab(rawValue: tabControl.selectedSegment) else { return }
        Task { await model.selectTab(tab) }
    }

    @objc func spaceChanged(_ sender: Any?) {
        let idx = spacePopup.indexOfSelectedItem
        guard shownSpaceIds.indices.contains(idx) else { return }
        Task { await model.selectSpace(shownSpaceIds[idx]) }
    }

    @objc func searchSubmitted(_ sender: Any?) {
        let query = searchField.stringValue
        Task { await model.runSearch(query: query) }
    }

    @objc func refreshPressed(_ sender: Any?) {
        Task { await model.refresh() }
    }

    @objc func retryPressed(_ sender: Any?) {
        Task { await model.retry() }
    }

    @objc func undoPressed(_ sender: Any?) {
        Task { await model.undoLast() }
    }

    @objc func proposalSpaceChanged(_ sender: Any?) {
        let idx = proposalSpacePopup.indexOfSelectedItem
        let spaceId = shownProposalSpaceIds.indices.contains(idx) ? shownProposalSpaceIds[idx] : nil
        model.selectProposalSpace(spaceId)
    }

    @objc func keepPressed(_ sender: Any?) {
        guard let proposal = model.selectedProposal else { return }
        let pickedSpace = model.selectedProposalNeedsSpace ? model.selectedProposalSpaceId : nil
        Task { await model.keepProposal(id: proposal.id, space: pickedSpace, explicitSave: proposal.sensitive) }
    }

    @objc func editKeepPressed(_ sender: Any?) {
        guard let proposal = model.selectedProposal else { return }
        let text = draftField.stringValue
        model.setDraftText(text)
        let pickedSpace = model.selectedProposalNeedsSpace ? model.selectedProposalSpaceId : nil
        Task { await model.editProposal(id: proposal.id, text: text, space: pickedSpace, explicitSave: proposal.sensitive) }
    }

    @objc func dropPressed(_ sender: Any?) {
        guard let proposal = model.selectedProposal else { return }
        Task { await model.dropProposal(id: proposal.id) }
    }

    @objc func saveEditPressed(_ sender: Any?) {
        let text = draftField.stringValue
        model.setDraftText(text)
        Task { await model.correctSelectedMemory(text: text) }
    }

    @objc func pinPressed(_ sender: Any?) {
        guard let memory = model.selectedMemory else { return }
        Task { await model.pinSelectedMemory(!memory.pinned) }
    }

    @objc func allowCloudPressed(_ sender: Any?) {
        Task { await model.allowCloudSelectedMemory() }
    }

    @objc func targetSpaceChanged(_ sender: Any?) {
        renderActions()
    }

    @objc func sharePressed(_ sender: Any?) {
        let idx = targetSpacePopup.indexOfSelectedItem
        guard shownTargetSpaceIds.indices.contains(idx) else { return }
        Task { await model.shareSelectedMemory(spaceId: shownTargetSpaceIds[idx]) }
    }

    @objc func movePressed(_ sender: Any?) {
        let idx = targetSpacePopup.indexOfSelectedItem
        guard shownTargetSpaceIds.indices.contains(idx) else { return }
        Task { await model.moveSelectedMemory(spaceId: shownTargetSpaceIds[idx]) }
    }

    @objc func forgetPressed(_ sender: Any?) {
        Task { await model.forgetSelectedMemory() }
    }

    @objc func restorePressed(_ sender: Any?) {
        guard let item = model.selectedTrashItem else { return }
        Task { await model.restoreTrashedMemory(id: item.id) }
    }

    @objc func undoForgetPressed(_ sender: Any?) {
        guard let item = model.selectedTrashItem else { return }
        Task { await model.undoTrashedForget(item: item) }
    }

    // MARK: - Table & Draft Delegate

    public func controlTextDidChange(_ obj: Notification) {
        model.setDraftText(draftField.stringValue)
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        shownRows.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(wrappingLabelWithString: "")
        guard shownRows.indices.contains(row) else { return label }
        label.stringValue = shownRows[row]
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return label
    }

    public func selectionShouldChange(in tableView: NSTableView) -> Bool {
        !model.isBusy
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRendering, !model.isBusy else { return }
        let row = table.selectedRow
        let ids = currentRowIDs()
        let id = ids.indices.contains(row) ? ids[row] : nil
        guard id != model.selectedId else { return }
        Task { await model.selectItem(id) }
    }
}
