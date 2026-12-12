import AppKit
import Foundation

/// Top-aligned document container for `NSScrollView` so sidebar room rows measure
/// nonzero width and height under Auto Layout.
private final class DeskRoomListDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Native AppKit Meeting Rooms Manager window controller (docs/plans/engine-join-rooms.md, PR 3).
///
/// Owns all room authority mutations exclusively inside native AppKit:
/// creating rooms, adding/removing seats, picking per-seat or room folders via `NSOpenPanel`,
/// attaching `read-first` brief files, updating domains/nesting/lead, and confirming or
/// correcting pending subthreads via a unified clickable & keyboard-navigable decision card.
/// Stays closable in every error state and never touches WebKit or secrets.
@MainActor
public final class DeskRoomManageWindowController: NSWindowController {
    public let model: DeskRoomManagerModel

    /// Injectable file/folder picker & native approvals seams so automated tests verify wiring
    /// without blocking on modal dialogs, and PR 2b wires `onOpenApprovals` to Decision Inbox (F3).
    public var folderPicker: () -> String?
    public var filePicker: () -> [String]
    public var onOpenApprovals: (() -> Void)?

    // MARK: - Top Banner & Controls
    let bannerBox = NSBox()
    let bannerLabel = NSTextField(wrappingLabelWithString: "")
    let retryButton = NSButton(title: "Retry", target: nil, action: nil)
    let openApprovalsButton = NSButton(title: "Open Approvals…", target: nil, action: nil)
    let statusNoteLabel = NSTextField(labelWithString: "")

    // MARK: - Left Sidebar (Room Tree)
    let roomsScroll = NSScrollView()
    let roomsStack = NSStackView()
    let newRoomButton = NSButton(title: "+ New Room", target: nil, action: nil)
    let loadMoreButton = NSButton(title: "Load More", target: nil, action: nil)

    // MARK: - Right Detail Pane
    let roomHeaderLabel = NSTextField(wrappingLabelWithString: "")
    let readOnlyNoticeLabel = NSTextField(wrappingLabelWithString: DeskEngineRoomsWording.readOnlyNotice)
    let tabControl = NSSegmentedControl(labels: DeskRoomManagerTab.allCases.map(\.title),
                                        trackingMode: .selectOne,
                                        target: nil,
                                        action: nil)
    let emptyDetailLabel = NSTextField(wrappingLabelWithString: DeskEngineRoomsWording.selectRoomPrompt)

    // Seats Tab
    let seatsContainer = NSStackView()
    let seatsListStack = NSStackView()
    let seatNameField = NSTextField(string: "")
    let seatLanePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let seatModelField = NSTextField(string: "")
    let seatSpeaksForField = NSTextField(string: "")
    let seatFolderField = NSTextField(string: "")
    let pickSeatFolderButton = NSButton(title: "Choose Folder…", target: nil, action: nil)
    let addSeatButton = NSButton(title: "Add Seat", target: nil, action: nil)

    // Folders & Briefs Tab
    let foldersContainer = NSStackView()
    let roomFolderValueLabel = NSTextField(wrappingLabelWithString: "(No room folder attached)")
    let attachFolderButton = NSButton(title: "Attach Folder…", target: nil, action: nil)
    let detachFolderButton = NSButton(title: "Detach Folder", target: nil, action: nil)
    let readFirstListStack = NSStackView()
    let addReadFirstButton = NSButton(title: "Add Read-First Brief…", target: nil, action: nil)

    // Settings Tab
    let settingsContainer = NSStackView()
    let domainsField = NSTextField(string: "")
    let saveDomainsButton = NSButton(title: "Save Domains", target: nil, action: nil)
    let parentField = NSTextField(string: "")
    let saveParentButton = NSButton(title: "Save Parent", target: nil, action: nil)
    let leadPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let saveLeadButton = NSButton(title: "Set Lead", target: nil, action: nil)

    // Subthreads Tab (Unified Clickable Card + Keyboard Triage)
    let subthreadsContainer = NSStackView()
    let subthreadCardBox = NSBox()
    let subthreadBadgeLabel = NSTextField(labelWithString: "Pending Subthread Proposal")
    let subthreadTitleLabel = NSTextField(wrappingLabelWithString: "")
    let subthreadMetaLabel = NSTextField(wrappingLabelWithString: "")
    let subthreadBriefLabel = NSTextField(wrappingLabelWithString: "")
    let subthreadNoteField = NSTextField(string: "")
    let confirmSubthreadButton = NSButton(title: "Confirm (C)", target: nil, action: nil)
    let correctSubthreadButton = NSButton(title: "Correct (E)", target: nil, action: nil)
    let subthreadKeyboardHintLabel = NSTextField(wrappingLabelWithString: DeskEngineRoomsWording.keyboardHints)
    let emptySubthreadsLabel = NSTextField(wrappingLabelWithString: DeskEngineRoomsWording.emptySubthreads)

    // Create Room Inline Panel
    let createRoomBox = NSBox()
    let createRoomIdField = NSTextField(string: "")
    let createRoomTitleField = NSTextField(string: "")
    let createRoomBudgetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let createRoomAgentsMayAddressCheckbox = NSButton(checkboxWithTitle: "Allow seats to address each other (@name)", target: nil, action: nil)
    let createRoomDomainsField = NSTextField(string: "")
    let createRoomParentField = NSTextField(string: "")
    let confirmCreateRoomButton = NSButton(title: "Create Room", target: nil, action: nil)
    let cancelCreateRoomButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var isCreatePanelOpen = false
    /// F8: Track last rendered targets so unsaved seat/subthread drafts never carry across switches.
    private var lastRenderedRoomId: String?
    private var lastRenderedSubthreadId: String?

    private var keyMonitor: Any?

    public init(model: DeskRoomManagerModel,
                folderPicker: (() -> String?)? = nil,
                filePicker: (() -> [String])? = nil) {
        self.model = model
        self.folderPicker = folderPicker ?? { Self.runFolderOpenPanel() }
        self.filePicker = filePicker ?? { Self.runBriefFilesOpenPanel() }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = DeskEngineRoomsWording.windowTitle
        window.minSize = NSSize(width: 740, height: 520)
        window.isReleasedWhenClosed = false
        super.init(window: window)

        buildUI()
        model.onChange = { [weak self] in
            self?.render()
        }
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    public func openAndFocus(roomId: String? = nil) {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        installKeyMonitorIfNeeded()
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let roomId {
                await self.model.focusRoom(roomId: roomId)
            } else {
                await self.model.refresh(preserveSelection: true)
            }
        }
    }

    /// Directly handles a key event (exposed internally for deterministic unit testing of
    /// the non-repeat keyboard guard on subthread verdicts).
    @discardableResult
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true || keyMonitor == nil else { return false }
        guard !isCreatePanelOpen, model.selectedTab == .subthreads, model.canDecideSelectedSubthread else {
            return false
        }
        // Never hijack standard shortcuts (Cmd+C, Cmd+E, Ctrl+..., Opt+...) or typing in any text field.
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            return false
        }
        if window?.firstResponder is NSTextView {
            return false
        }
        let chars = event.charactersIgnoringModifiers ?? ""
        let keyCode = event.keyCode
        let isActivateKey = (keyCode == 36 || keyCode == 76 || keyCode == 49)
        let isArrowKey = (keyCode == 123 || keyCode == 124)
        let isLetterShortcut = (chars.lowercased() == "c" || chars.lowercased() == "e")
        guard isActivateKey || isArrowKey || isLetterShortcut else { return false }

        // F4: When an AppKit control has focus, let Space/Return activate THAT exact control
        // (synchronizing verdict if it's Confirm/Correct, or letting AppKit handle other controls).
        if isActivateKey, let responder = window?.firstResponder {
            if responder === confirmSubthreadButton {
                if event.isARepeat { return true }
                submitSubthreadFromKeyboard(verdict: .confirmed)
                return true
            }
            if responder === correctSubthreadButton {
                if event.isARepeat { return true }
                submitSubthreadFromKeyboard(verdict: .corrected)
                return true
            }
            if responder is NSControl {
                return false
            }
        }

        if event.isARepeat {
            return true
        }
        // F2: Handle Left/Right synchronously and move AppKit firstResponder to match the
        // highlighted button so Space/Return ALWAYS activates the visibly highlighted choice.
        if isArrowKey {
            model.moveSubthreadFocus(forward: keyCode == 124)
            let focusedButton = (model.focusedSubthreadVerdict == .confirmed)
                ? confirmSubthreadButton
                : correctSubthreadButton
            window?.makeFirstResponder(focusedButton)
            return true
        }
        let note = subthreadNoteField.stringValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.model.handleSubthreadKey(
                characters: chars,
                keyCode: keyCode,
                isRepeat: false,
                note: note
            )
            if self.model.bannerMessage == nil, (isActivateKey || isLetterShortcut) {
                self.subthreadNoteField.stringValue = ""
            } else if self.model.lastError == .invalidInput("Enter a short correction note explaining what to adjust before clicking Correct.") {
                self.window?.makeFirstResponder(self.subthreadNoteField)
            }
        }
        return true
    }

    private func submitSubthreadFromKeyboard(verdict: DeskRoomSubthreadVerdict) {
        let note = subthreadNoteField.stringValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.model.decideSelectedSubthread(verdict: verdict, note: note)
            if self.model.bannerMessage == nil {
                self.subthreadNoteField.stringValue = ""
            } else if verdict == .corrected && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.window?.makeFirstResponder(self.subthreadNoteField)
            }
        }
    }

    // MARK: - Default Native Pickers

    private static func runFolderOpenPanel() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = "Choose Folder"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    private static func runBriefFilesOpenPanel() -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        panel.prompt = "Add Brief Files"
        return panel.runModal() == .OK ? panel.urls.map(\.path) : []
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event) ? nil : event
        }
    }

    // MARK: - Layout Construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        // Banner
        bannerBox.boxType = .custom
        bannerBox.cornerRadius = 6
        bannerBox.borderWidth = 1
        bannerBox.borderColor = .systemOrange
        bannerBox.fillColor = NSColor.systemOrange.withAlphaComponent(0.10)
        bannerBox.contentViewMargins = NSSize(width: 10, height: 8)

        bannerLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        retryButton.target = self
        retryButton.action = #selector(retryPressed)
        retryButton.bezelStyle = .rounded

        let bannerRow = NSStackView(views: [bannerLabel, retryButton])
        bannerRow.orientation = .horizontal
        bannerRow.alignment = .centerY
        bannerRow.spacing = 10
        bannerBox.contentView = bannerRow

        statusNoteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusNoteLabel.textColor = .secondaryLabelColor

        // Sidebar: F1 flipped document view pinned to scroll viewport width and sized by rows.
        roomsStack.orientation = .vertical
        roomsStack.alignment = .leading
        roomsStack.spacing = 4
        roomsStack.translatesAutoresizingMaskIntoConstraints = false

        let roomsDocument = DeskRoomListDocumentView()
        roomsDocument.translatesAutoresizingMaskIntoConstraints = false
        roomsDocument.addSubview(roomsStack)
        roomsScroll.documentView = roomsDocument
        roomsScroll.hasVerticalScroller = true
        roomsScroll.borderType = .bezelBorder
        NSLayoutConstraint.activate([
            roomsDocument.leadingAnchor.constraint(equalTo: roomsScroll.contentView.leadingAnchor),
            roomsDocument.trailingAnchor.constraint(equalTo: roomsScroll.contentView.trailingAnchor),
            roomsDocument.topAnchor.constraint(equalTo: roomsScroll.contentView.topAnchor),
            roomsDocument.widthAnchor.constraint(equalTo: roomsScroll.contentView.widthAnchor),
            roomsStack.topAnchor.constraint(equalTo: roomsDocument.topAnchor, constant: 6),
            roomsStack.leadingAnchor.constraint(equalTo: roomsDocument.leadingAnchor, constant: 6),
            roomsStack.trailingAnchor.constraint(equalTo: roomsDocument.trailingAnchor, constant: -6),
            roomsStack.bottomAnchor.constraint(equalTo: roomsDocument.bottomAnchor, constant: -6),
        ])

        newRoomButton.target = self
        newRoomButton.action = #selector(openCreateRoomPanel)
        loadMoreButton.target = self
        loadMoreButton.action = #selector(loadMorePressed)

        let sidebarFooter = NSStackView(views: [newRoomButton, loadMoreButton])
        sidebarFooter.orientation = .horizontal
        sidebarFooter.spacing = 8

        let sidebar = NSStackView(views: [roomsScroll, sidebarFooter])
        sidebar.orientation = .vertical
        sidebar.alignment = .leading
        sidebar.spacing = 8
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.widthAnchor.constraint(equalToConstant: 240).isActive = true

        // Detail Header & Tabs
        roomHeaderLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        readOnlyNoticeLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        readOnlyNoticeLabel.textColor = .secondaryLabelColor
        openApprovalsButton.target = self
        openApprovalsButton.action = #selector(openApprovalsPressed)
        openApprovalsButton.bezelStyle = .rounded

        let headerRow = NSStackView(views: [roomHeaderLabel, openApprovalsButton])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 10

        tabControl.selectedSegment = 0
        tabControl.target = self
        tabControl.action = #selector(tabChanged)

        buildSeatsTab()
        buildFoldersTab()
        buildSettingsTab()
        buildSubthreadsTab()
        buildCreateRoomPanel()

        let detailStack = NSStackView(views: [
            headerRow,
            readOnlyNoticeLabel,
            tabControl,
            createRoomBox,
            emptyDetailLabel,
            seatsContainer,
            foldersContainer,
            settingsContainer,
            subthreadsContainer,
        ])
        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.spacing = 10

        let mainSplit = NSStackView(views: [sidebar, detailStack])
        mainSplit.orientation = .horizontal
        mainSplit.alignment = .top
        mainSplit.spacing = 16

        let rootStack = NSStackView(views: [bannerBox, statusNoteLabel, mainSplit])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            rootStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            rootStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
            bannerBox.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            mainSplit.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            roomsScroll.widthAnchor.constraint(equalTo: sidebar.widthAnchor),
            roomsScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 420),
        ])
    }

    private func buildSeatsTab() {
        seatsContainer.orientation = .vertical
        seatsContainer.alignment = .leading
        seatsContainer.spacing = 8

        seatsListStack.orientation = .vertical
        seatsListStack.alignment = .leading
        seatsListStack.spacing = 6

        seatNameField.placeholderString = "Seat name (e.g. oc, tc, loc)"
        for lane in DeskRoomSeatLane.allCases {
            seatLanePopup.addItem(withTitle: lane.displayName)
            seatLanePopup.lastItem?.representedObject = lane.rawValue
        }
        seatModelField.placeholderString = "Model (optional, e.g. llama3.2)"
        seatSpeaksForField.placeholderString = "Speaks for (optional, e.g. Open Convo)"
        seatFolderField.placeholderString = "Private seat folder (optional, read-only)"

        pickSeatFolderButton.target = self
        pickSeatFolderButton.action = #selector(pickSeatFolderPressed)
        addSeatButton.target = self
        addSeatButton.action = #selector(addSeatPressed)

        let folderRow = NSStackView(views: [seatFolderField, pickSeatFolderButton])
        folderRow.orientation = .horizontal
        folderRow.spacing = 8

        let formTitle = NSTextField(labelWithString: "Add Read-Only Seat")
        formTitle.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        seatsContainer.addArrangedSubview(seatsListStack)
        seatsContainer.addArrangedSubview(formTitle)
        seatsContainer.addArrangedSubview(seatNameField)
        seatsContainer.addArrangedSubview(seatLanePopup)
        seatsContainer.addArrangedSubview(seatModelField)
        seatsContainer.addArrangedSubview(seatSpeaksForField)
        seatsContainer.addArrangedSubview(folderRow)
        seatsContainer.addArrangedSubview(addSeatButton)
    }

    private func buildFoldersTab() {
        foldersContainer.orientation = .vertical
        foldersContainer.alignment = .leading
        foldersContainer.spacing = 10

        attachFolderButton.target = self
        attachFolderButton.action = #selector(attachRoomFolderPressed)
        detachFolderButton.target = self
        detachFolderButton.action = #selector(detachRoomFolderPressed)

        let folderButtons = NSStackView(views: [attachFolderButton, detachFolderButton])
        folderButtons.orientation = .horizontal
        folderButtons.spacing = 8

        readFirstListStack.orientation = .vertical
        readFirstListStack.alignment = .leading
        readFirstListStack.spacing = 4

        addReadFirstButton.target = self
        addReadFirstButton.action = #selector(addReadFirstPressed)

        foldersContainer.addArrangedSubview(NSTextField(labelWithString: "Shared Room Folder (Read-Only)"))
        foldersContainer.addArrangedSubview(roomFolderValueLabel)
        foldersContainer.addArrangedSubview(folderButtons)
        foldersContainer.addArrangedSubview(NSTextField(labelWithString: "Read-First Brief Files (Max 20)"))
        foldersContainer.addArrangedSubview(readFirstListStack)
        foldersContainer.addArrangedSubview(addReadFirstButton)
    }

    private func buildSettingsTab() {
        settingsContainer.orientation = .vertical
        settingsContainer.alignment = .leading
        settingsContainer.spacing = 10

        domainsField.placeholderString = "Comma-separated domains (e.g. product, design)"
        saveDomainsButton.target = self
        saveDomainsButton.action = #selector(saveDomainsPressed)

        parentField.placeholderString = "Parent room ID (blank to un-nest)"
        saveParentButton.target = self
        saveParentButton.action = #selector(saveParentPressed)

        saveLeadButton.target = self
        saveLeadButton.action = #selector(saveLeadPressed)

        settingsContainer.addArrangedSubview(NSTextField(labelWithString: "Domains"))
        settingsContainer.addArrangedSubview(NSStackView(views: [domainsField, saveDomainsButton]))
        settingsContainer.addArrangedSubview(NSTextField(labelWithString: "Parent Room"))
        settingsContainer.addArrangedSubview(NSStackView(views: [parentField, saveParentButton]))
        settingsContainer.addArrangedSubview(NSTextField(labelWithString: "Room Lead"))
        settingsContainer.addArrangedSubview(NSStackView(views: [leadPopup, saveLeadButton]))
    }

    private func buildSubthreadsTab() {
        subthreadsContainer.orientation = .vertical
        subthreadsContainer.alignment = .leading
        subthreadsContainer.spacing = 10

        subthreadCardBox.boxType = .custom
        subthreadCardBox.cornerRadius = 8
        subthreadCardBox.borderWidth = 1
        subthreadCardBox.borderColor = .separatorColor
        subthreadCardBox.fillColor = .controlBackgroundColor
        subthreadCardBox.contentViewMargins = NSSize(width: 14, height: 14)

        subthreadBadgeLabel.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        subthreadBadgeLabel.textColor = .controlAccentColor
        subthreadTitleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 1)
        subthreadMetaLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subthreadMetaLabel.textColor = .secondaryLabelColor
        subthreadBriefLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        subthreadBriefLabel.isSelectable = true
        subthreadNoteField.placeholderString = "Optional for Confirm · required for Correct (explain what to adjust)…"
        subthreadKeyboardHintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subthreadKeyboardHintLabel.textColor = .secondaryLabelColor

        confirmSubthreadButton.wantsLayer = true
        confirmSubthreadButton.target = self
        confirmSubthreadButton.action = #selector(confirmSubthreadPressed)
        correctSubthreadButton.wantsLayer = true
        correctSubthreadButton.target = self
        correctSubthreadButton.action = #selector(correctSubthreadPressed)

        let buttonsRow = NSStackView(views: [confirmSubthreadButton, correctSubthreadButton])
        buttonsRow.orientation = .horizontal
        buttonsRow.spacing = 8

        let cardStack = NSStackView(views: [
            subthreadBadgeLabel,
            subthreadTitleLabel,
            subthreadMetaLabel,
            subthreadBriefLabel,
            subthreadNoteField,
            buttonsRow,
            subthreadKeyboardHintLabel,
        ])
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 8
        subthreadCardBox.contentView = cardStack

        subthreadsContainer.addArrangedSubview(emptySubthreadsLabel)
        subthreadsContainer.addArrangedSubview(subthreadCardBox)
    }

    private func buildCreateRoomPanel() {
        createRoomBox.boxType = .custom
        createRoomBox.cornerRadius = 8
        createRoomBox.borderWidth = 1
        createRoomBox.borderColor = .separatorColor
        createRoomBox.fillColor = .controlBackgroundColor
        createRoomBox.contentViewMargins = NSSize(width: 12, height: 12)

        createRoomIdField.placeholderString = "Room ID (lowercase, e.g. three-project-trial)"
        createRoomTitleField.placeholderString = "Room Title (e.g. Three-Project Trial Room)"
        for budget in DeskEngineRoomsWording.turnBudgetRange {
            createRoomBudgetPopup.addItem(withTitle: "\(budget) turns per message")
            createRoomBudgetPopup.lastItem?.tag = budget
        }
        createRoomBudgetPopup.selectItem(withTag: 3)
        createRoomDomainsField.placeholderString = "Domains (optional, comma-separated)"
        createRoomParentField.placeholderString = "Parent room ID (optional)"

        confirmCreateRoomButton.target = self
        confirmCreateRoomButton.action = #selector(confirmCreateRoomPressed)
        cancelCreateRoomButton.target = self
        cancelCreateRoomButton.action = #selector(cancelCreateRoomPressed)

        let stack = NSStackView(views: [
            NSTextField(labelWithString: "Create New Meeting Room"),
            createRoomIdField,
            createRoomTitleField,
            createRoomBudgetPopup,
            createRoomAgentsMayAddressCheckbox,
            createRoomDomainsField,
            createRoomParentField,
            NSStackView(views: [confirmCreateRoomButton, cancelCreateRoomButton]),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        createRoomBox.contentView = stack
        createRoomBox.isHidden = true
    }

    // MARK: - Rendering

    public func render() {
        // 1. Banner & Status
        if let banner = model.bannerMessage, !banner.isEmpty {
            bannerLabel.stringValue = banner
            bannerBox.isHidden = false
            retryButton.isHidden = !(model.lastError?.offersRetry ?? false)
        } else {
            bannerBox.isHidden = true
        }
        statusNoteLabel.stringValue = model.statusNote ?? ""
        statusNoteLabel.isHidden = (model.statusNote?.isEmpty ?? true)

        // 2. Sidebar Room Tree
        for view in roomsStack.arrangedSubviews {
            roomsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let tree = model.orderedRoomTree
        if tree.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: DeskEngineRoomsWording.emptyRooms)
            empty.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            empty.textColor = .secondaryLabelColor
            roomsStack.addArrangedSubview(empty)
        } else {
            for (summary, depth) in tree {
                let indent = String(repeating: "  ", count: depth)
                let badge = summary.pendingSubthread ? " ●" : ""
                let title = "\(indent)\(summary.title) (\(summary.memberCount))\(badge)"
                let button = NSButton(title: title, target: self, action: #selector(roomRowSelected(_:)))
                button.bezelStyle = .inline
                button.identifier = NSUserInterfaceItemIdentifier(summary.roomId)
                button.state = (summary.roomId == model.selectedRoomId) ? .on : .off
                roomsStack.addArrangedSubview(button)
            }
        }
        newRoomButton.isEnabled = model.canMutate
        loadMoreButton.isHidden = !model.roomsTruncated
        loadMoreButton.isEnabled = !model.isLoading

        // 3. Create panel & Detail visibility
        createRoomBox.isHidden = !isCreatePanelOpen
        confirmCreateRoomButton.isEnabled = model.canMutate

        guard let room = model.selectedRoom else {
            if lastRenderedRoomId != nil {
                clearSeatDraftFields()
                subthreadNoteField.stringValue = ""
                lastRenderedRoomId = nil
                lastRenderedSubthreadId = nil
            }
            openApprovalsButton.isHidden = (onOpenApprovals == nil)
            roomHeaderLabel.stringValue = model.rooms.isEmpty
                ? DeskEngineRoomsWording.emptyRooms
                : DeskEngineRoomsWording.selectRoomPrompt
            tabControl.isHidden = true
            emptyDetailLabel.isHidden = isCreatePanelOpen
            seatsContainer.isHidden = true
            foldersContainer.isHidden = true
            settingsContainer.isHidden = true
            subthreadsContainer.isHidden = true
            return
        }

        // F8: Reset unsaved add-seat & subthread-note drafts whenever the active room or proposal changes.
        if lastRenderedRoomId != room.roomId {
            clearSeatDraftFields()
            lastRenderedRoomId = room.roomId
        }
        let currentSubthreadId = model.selectedSubthread?.roomId
        if lastRenderedSubthreadId != currentSubthreadId {
            subthreadNoteField.stringValue = ""
            lastRenderedSubthreadId = currentSubthreadId
        }
        openApprovalsButton.isHidden = (onOpenApprovals == nil)

        tabControl.isHidden = false
        tabControl.selectedSegment = model.selectedTab.rawValue
        emptyDetailLabel.isHidden = true

        let leadLabel = room.lead.map { "Lead: @\($0)" } ?? "No lead yet"
        roomHeaderLabel.stringValue = "\(room.title) (\(room.roomId)) · rev \(room.roomRevision) · \(room.turnsUsed)/\(room.turnBudget) turns · \(leadLabel)"

        seatsContainer.isHidden = isCreatePanelOpen || model.selectedTab != .seats
        foldersContainer.isHidden = isCreatePanelOpen || model.selectedTab != .folders
        settingsContainer.isHidden = isCreatePanelOpen || model.selectedTab != .settings
        subthreadsContainer.isHidden = isCreatePanelOpen || model.selectedTab != .subthreads

        renderSeats(room)
        renderFolders(room)
        renderSettings(room)
        renderSubthreads(room)
    }

    private func renderSeats(_ room: DeskRoomDetail) {
        for view in seatsListStack.arrangedSubviews {
            seatsListStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let editEnabled = model.canEditSelectedRoom
        let agents = room.agentMembers
        if agents.isEmpty {
            seatsListStack.addArrangedSubview(NSTextField(wrappingLabelWithString: DeskEngineRoomsWording.emptySeats))
        } else {
            for member in agents {
                let lane = member.lane ?? "unknown"
                let speaks = member.speaksFor.map { " · speaks for \($0)" } ?? ""
                let folder = member.folder.map { " · folder: \($0)" } ?? ""
                let leadMark = (room.lead == member.name) ? " [Lead]" : ""
                let label = NSTextField(labelWithString: "@\(member.name) (\(lane))\(speaks)\(folder)\(leadMark)")
                let removeBtn = NSButton(title: "Remove", target: self, action: #selector(removeSeatPressed(_:)))
                removeBtn.identifier = NSUserInterfaceItemIdentifier(member.name)
                removeBtn.isEnabled = editEnabled
                let row = NSStackView(views: [label, removeBtn])
                row.orientation = .horizontal
                row.spacing = 8
                seatsListStack.addArrangedSubview(row)
            }
        }
        addSeatButton.isEnabled = editEnabled
        pickSeatFolderButton.isEnabled = editEnabled
    }

    private func renderFolders(_ room: DeskRoomDetail) {
        let editEnabled = model.canEditSelectedRoom
        roomFolderValueLabel.stringValue = room.folder ?? "(No room folder attached)"
        attachFolderButton.isEnabled = editEnabled
        detachFolderButton.isEnabled = editEnabled && room.folder != nil

        for view in readFirstListStack.arrangedSubviews {
            readFirstListStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if room.readFirst.isEmpty {
            readFirstListStack.addArrangedSubview(NSTextField(wrappingLabelWithString: DeskEngineRoomsWording.emptyReadFirst))
        } else {
            for file in room.readFirst {
                let label = NSTextField(labelWithString: file)
                let removeBtn = NSButton(title: "Remove", target: self, action: #selector(removeReadFirstPressed(_:)))
                removeBtn.identifier = NSUserInterfaceItemIdentifier(file)
                removeBtn.isEnabled = editEnabled
                let row = NSStackView(views: [label, removeBtn])
                row.orientation = .horizontal
                row.spacing = 8
                readFirstListStack.addArrangedSubview(row)
            }
        }
        addReadFirstButton.isEnabled = editEnabled && room.readFirst.count < DeskEngineRoomsWording.maxReadFirstFiles
    }

    private func renderSettings(_ room: DeskRoomDetail) {
        domainsField.stringValue = room.domains.joined(separator: ", ")
        parentField.stringValue = room.parent ?? ""
        leadPopup.removeAllItems()
        for member in room.agentMembers {
            leadPopup.addItem(withTitle: "@\(member.name)")
            leadPopup.lastItem?.representedObject = member.name
        }
        if let lead = room.lead {
            for item in leadPopup.itemArray where (item.representedObject as? String) == lead {
                leadPopup.select(item)
            }
        }
        let editEnabled = model.canEditSelectedRoom
        saveDomainsButton.isEnabled = editEnabled
        saveParentButton.isEnabled = editEnabled
        saveLeadButton.isEnabled = editEnabled && !room.agentMembers.isEmpty
    }

    private func renderSubthreads(_ room: DeskRoomDetail) {
        guard let pending = model.selectedSubthread else {
            emptySubthreadsLabel.isHidden = false
            subthreadCardBox.isHidden = true
            return
        }
        emptySubthreadsLabel.isHidden = true
        subthreadCardBox.isHidden = false
        subthreadTitleLabel.stringValue = pending.title
        subthreadMetaLabel.stringValue = "Subthread ID: \(pending.roomId) · Proposed by @\(pending.by)"
        if let loaded = model.selectedSubthreadDetail, loaded.roomId == pending.roomId {
            let brief = loaded.proposalBrief?.trimmingCharacters(in: .whitespacesAndNewlines)
            subthreadBriefLabel.stringValue = (brief?.isEmpty == false)
                ? "Proposed brief: \(brief!)"
                : "Proposed brief: (no extra brief text provided)"
        } else {
            subthreadBriefLabel.stringValue = "Loading proposed brief…"
        }

        let enabled = model.canDecideSelectedSubthread
        let buttons: [(DeskRoomSubthreadVerdict, NSButton)] = [
            (.confirmed, confirmSubthreadButton),
            (.corrected, correctSubthreadButton),
        ]
        for (verdict, button) in buttons {
            button.isEnabled = enabled
            let focused = (model.focusedSubthreadVerdict == verdict)
            button.title = focused
                ? "▸ \(verdict.buttonTitle) (\(verdict.shortcutHint))"
                : "\(verdict.buttonTitle) (\(verdict.shortcutHint))"
            button.layer?.cornerRadius = 6
            button.layer?.borderWidth = focused ? 2 : 0
            button.layer?.borderColor = focused ? NSColor.controlAccentColor.cgColor : nil
        }
    }

    // MARK: - Actions

    @objc private func retryPressed() {
        Task { @MainActor in await model.retryConnection() }
    }

    @objc private func openApprovalsPressed() {
        onOpenApprovals?()
    }

    private func clearSeatDraftFields() {
        seatNameField.stringValue = ""
        seatModelField.stringValue = ""
        seatFolderField.stringValue = ""
        seatSpeaksForField.stringValue = ""
    }

    @objc private func loadMorePressed() {
        Task { @MainActor in await model.loadMoreRooms() }
    }

    @objc private func roomRowSelected(_ sender: NSButton) {
        guard let roomId = sender.identifier?.rawValue else { return }
        isCreatePanelOpen = false
        Task { @MainActor in await model.focusRoom(roomId: roomId) }
    }

    @objc private func tabChanged() {
        if let tab = DeskRoomManagerTab(rawValue: tabControl.selectedSegment) {
            model.selectTab(tab)
        }
    }

    @objc private func openCreateRoomPanel() {
        isCreatePanelOpen = true
        render()
    }

    @objc private func cancelCreateRoomPressed() {
        isCreatePanelOpen = false
        render()
    }

    @objc private func confirmCreateRoomPressed() {
        let roomId = createRoomIdField.stringValue
        let title = createRoomTitleField.stringValue
        let budget = createRoomBudgetPopup.selectedTag() > 0 ? createRoomBudgetPopup.selectedTag() : 3
        let agentsMayAddress = (createRoomAgentsMayAddressCheckbox.state == .on)
        let domains = createRoomDomainsField.stringValue.split(separator: ",").map(String.init)
        let parent = createRoomParentField.stringValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.model.createRoom(
                roomId: roomId,
                title: title,
                agentsMayAddress: agentsMayAddress,
                turnBudget: budget,
                domains: domains,
                parent: parent
            )
            if self.model.bannerMessage == nil {
                self.isCreatePanelOpen = false
                self.createRoomIdField.stringValue = ""
                self.createRoomTitleField.stringValue = ""
                self.createRoomDomainsField.stringValue = ""
                self.createRoomParentField.stringValue = ""
                self.render()
            }
        }
    }

    @objc private func pickSeatFolderPressed() {
        if let path = folderPicker() {
            seatFolderField.stringValue = path
        }
    }

    @objc private func addSeatPressed() {
        let name = seatNameField.stringValue
        let lane = (seatLanePopup.selectedItem?.representedObject as? String) ?? DeskRoomSeatLane.ollama.rawValue
        let modelName = seatModelField.stringValue
        let folder = seatFolderField.stringValue
        let speaksFor = seatSpeaksForField.stringValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.model.addSeat(
                name: name,
                lane: lane,
                model: modelName,
                folder: folder,
                speaksFor: speaksFor
            )
            if self.model.bannerMessage == nil {
                self.seatNameField.stringValue = ""
                self.seatModelField.stringValue = ""
                self.seatFolderField.stringValue = ""
                self.seatSpeaksForField.stringValue = ""
            }
        }
    }

    @objc private func removeSeatPressed(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue else { return }
        Task { @MainActor in await model.removeSeat(name: name) }
    }

    @objc private func attachRoomFolderPressed() {
        guard let path = folderPicker() else { return }
        Task { @MainActor in await model.attachRoomFolder(path) }
    }

    @objc private func detachRoomFolderPressed() {
        Task { @MainActor in await model.attachRoomFolder(nil) }
    }

    @objc private func addReadFirstPressed() {
        let picked = filePicker()
        guard !picked.isEmpty, let existing = model.selectedRoom?.readFirst else { return }
        var combined = existing
        for file in picked where !combined.contains(file) {
            combined.append(file)
        }
        Task { @MainActor in await model.setReadFirstFiles(combined) }
    }

    @objc private func removeReadFirstPressed(_ sender: NSButton) {
        guard let target = sender.identifier?.rawValue,
              let existing = model.selectedRoom?.readFirst else { return }
        let updated = existing.filter { $0 != target }
        Task { @MainActor in await model.setReadFirstFiles(updated) }
    }

    @objc private func saveDomainsPressed() {
        let domains = domainsField.stringValue.split(separator: ",").map(String.init)
        Task { @MainActor in await model.setDomains(domains) }
    }

    @objc private func saveParentPressed() {
        let parent = parentField.stringValue
        Task { @MainActor in await model.setParent(parent) }
    }

    @objc private func saveLeadPressed() {
        guard let name = leadPopup.selectedItem?.representedObject as? String else { return }
        Task { @MainActor in await model.setLead(name: name) }
    }

    @objc private func confirmSubthreadPressed() {
        let note = subthreadNoteField.stringValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.model.decideSelectedSubthread(verdict: .confirmed, note: note)
            if self.model.bannerMessage == nil {
                self.subthreadNoteField.stringValue = ""
            }
        }
    }

    @objc private func correctSubthreadPressed() {
        let note = subthreadNoteField.stringValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.model.decideSelectedSubthread(verdict: .corrected, note: note)
            if self.model.bannerMessage == nil {
                self.subthreadNoteField.stringValue = ""
            } else if note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.window?.makeFirstResponder(self.subthreadNoteField)
            }
        }
    }
}
