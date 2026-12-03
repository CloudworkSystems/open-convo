import AppKit
import Foundation

/// The Runs window: a plain list of jobs on the left, the picked job's steps
/// on the right, Refresh, and the lines that say when the list is empty, old
/// or cut short. Read-only: nothing here can start, stop or change a job.
/// While it is open it asks for the list again every few seconds, one
/// request at a time, so a job run from the command line shows up by itself.
@MainActor
public final class DeskEngineRunsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    public static let windowIdentifier = NSUserInterfaceItemIdentifier("true-convo-engine-runs")
    /// How often the open window asks again.
    public static let refreshInterval: TimeInterval = 3

    let model: DeskEngineRunsModel
    let table = NSTableView()
    let detailText = NSTextView()
    let noticeLabel = NSTextField(wrappingLabelWithString: "")
    let caveatLabel = NSTextField(wrappingLabelWithString: DeskEngineRunsWording.inventedCaveat)
    let emptyTitle = NSTextField(labelWithString: DeskEngineRunsWording.emptyTitle)
    let emptyDetail = NSTextField(wrappingLabelWithString: DeskEngineRunsWording.emptyDetail)
    let refreshButton = NSButton(title: DeskEngineRunsWording.refreshButton, target: nil, action: nil)
    private let listScroll = NSScrollView()
    private var timer: Timer?
    private var shownRows: [String] = []
    /// Formats a job's times (local, short).
    var formatTime: (Date) -> String = { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .short) }

    public init(provider: DeskEngineRunsProviding) {
        model = DeskEngineRunsModel(provider: provider)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.identifier = Self.windowIdentifier
        window.title = DeskEngineRunsWording.windowTitle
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

    /// Shows the window, asks for the list, and keeps asking while it is open.
    public func open() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        startRefreshing()
        Task { await model.refresh() }
    }

    func startRefreshing() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.model.refresh() }
        }
    }

    public func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    /// Closes the window and stops asking (the Desk window closed, or quit).
    public func shutDown() {
        timer?.invalidate()
        timer = nil
        window?.close()
    }

    private func build(in window: NSWindow) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("run"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 38
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true

        detailText.isEditable = false
        detailText.isSelectable = true
        detailText.drawsBackground = false
        detailText.font = .systemFont(ofSize: NSFont.systemFontSize)
        detailText.textContainerInset = NSSize(width: 8, height: 8)
        detailText.autoresizingMask = [.width]
        let detailScroll = NSScrollView()
        detailScroll.documentView = detailText
        detailScroll.hasVerticalScroller = true
        detailScroll.drawsBackground = false

        emptyTitle.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        emptyDetail.textColor = .secondaryLabelColor
        let empty = NSStackView(views: [emptyTitle, emptyDetail])
        empty.orientation = .vertical
        empty.alignment = .leading
        empty.spacing = 4

        let left = NSStackView(views: [empty, listScroll])
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 8
        listScroll.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true

        let split = NSStackView(views: [left, detailScroll])
        split.orientation = .horizontal
        split.distribution = .fill
        split.spacing = 12
        left.widthAnchor.constraint(equalTo: split.widthAnchor, multiplier: 0.4).isActive = true

        noticeLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caveatLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caveatLabel.textColor = .secondaryLabelColor
        refreshButton.target = self
        refreshButton.action = #selector(refreshPressed(_:))
        refreshButton.bezelStyle = .rounded
        refreshButton.setContentHuggingPriority(.required, for: .horizontal)
        let texts = NSStackView(views: [noticeLabel, caveatLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [texts, refreshButton])
        top.orientation = .horizontal
        top.alignment = .centerY

        let all = NSStackView(views: [top, split])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 10
        all.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        all.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(all)
        window.contentView = content
        NSLayoutConstraint.activate([
            all.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            all.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            all.topAnchor.constraint(equalTo: content.topAnchor),
            all.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            top.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -24),
            split.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -24)
        ])
    }

    /// The window as of now.
    func render() {
        let notice = model.listNotice
        noticeLabel.stringValue = notice ?? ""
        noticeLabel.isHidden = notice == nil
        emptyTitle.isHidden = !model.showsEmpty
        emptyDetail.isHidden = !model.showsEmpty
        listScroll.isHidden = model.runs.isEmpty
        refreshButton.isEnabled = !model.isRefreshing

        let selected = model.selectedID
        // The same holds for the list: rows are redrawn only when they changed.
        let rows = model.runs.map { DeskEngineRunsWording.row($0, time: formatTime) }
        if rows != shownRows {
            shownRows = rows
            table.reloadData()
        }
        if let selected, let row = model.runs.firstIndex(where: { $0.id == selected }) {
            if table.selectedRow != row { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        } else if table.selectedRow != -1 {
            table.deselectAll(nil)
        }

        let text: String
        if let detail = model.detail {
            let steps = DeskEngineRunsWording.detail(detail, time: formatTime)
            text = model.detailNotice.map { "\($0)\n\n\(steps)" } ?? steps
        } else if let notice = model.detailNotice {
            text = notice
        } else {
            text = model.runs.isEmpty ? "" : DeskEngineRunsWording.pickAJob
        }
        // Unchanged text is left alone, so the every-few-seconds refresh never
        // drops what the owner has highlighted to copy.
        if detailText.string != text { detailText.string = text }
    }

    @objc func refreshPressed(_ sender: Any?) {
        Task { await model.refresh() }
    }

    // MARK: Table

    public func numberOfRows(in tableView: NSTableView) -> Int {
        model.runs.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(wrappingLabelWithString: "")
        guard model.runs.indices.contains(row) else { return label }
        label.stringValue = DeskEngineRunsWording.row(model.runs[row], time: formatTime)
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return label
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        let id = model.runs.indices.contains(row) ? model.runs[row].id : nil
        guard id != model.selectedID else { return }
        Task { await model.select(id) }
    }
}
