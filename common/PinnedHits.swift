import AppKit
import UniformTypeIdentifiers
import Quartz

/// Die Reihenfolge folgt dem Anheften. Identitäten stammen aus dem Treffer,
/// einschließlich Originalbytes für Dateipfade und verschachtelte Archive.
final class PinnedHitList {
    private static let maximumCount = 2_000
    private static let maximumBytes = 8 * 1024 * 1024
    private(set) var hits: [Hit] = []
    private var sizes: [HitIdentity: Int] = [:]
    private var bytes = 0

    func add(_ incoming: some Sequence<Hit>) -> (added: Int, limited: Bool) {
        let start = hits.count
        var limited = false
        for hit in incoming {
            let identity = hit.identity
            guard sizes[identity] == nil else { continue }
            guard hits.count < Self.maximumCount else { return (hits.count - start, true) }
            guard let size = RustHits.transportSize([hit]), size + 256 <= Self.maximumBytes - bytes else {
                limited = true
                continue
            }
            let cost = size + 256
            sizes[identity] = cost
            bytes += cost
            hits.append(hit)
        }
        return (hits.count - start, limited)
    }

    func remove(_ identities: Set<HitIdentity>) {
        for identity in identities {
            bytes -= sizes.removeValue(forKey: identity) ?? 0
        }
        hits.removeAll { identities.contains($0.identity) }
    }
}

final class PinnedHitsPanel: HitListController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private weak var searchOwner: HitListController?
    private let pins: PinnedHitList
    private let count = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let unpin = NSButton(title: tr("Aus Merkliste entfernen", "Remove from Pinned Hits"), target: nil, action: nil)
    private let open = NSButton(title: tr("Öffnen", "Open"), target: nil, action: nil)
    private let export = NSButton(title: tr("Merkliste exportieren…", "Export Pinned Hits…"), target: nil, action: nil)
    private var savePanel: NSSavePanel?

    override var localOnlyContent: Bool { searchOwner?.localOnlyContent ?? true }

    init(owner: HitListController, pins: PinnedHitList) {
        self.searchOwner = owner
        self.pins = pins
        super.init()
        buildPanel()
    }

    private func buildPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 410),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = tr("Temporäre Merkliste – Favenio", "Session Pinned Hits – Favenio")
        panel.minSize = NSSize(width: 540, height: 320)
        panel.isReleasedWhenClosed = false
        panel.level = searchOwner?.window?.level ?? .normal
        panel.appearance = searchOwner?.window?.appearance
        panel.delegate = self
        window = panel

        for (key, title, width) in [
            ("name", tr("Name", "Name"), CGFloat(230)),
            ("folder", tr("Ordner", "Folder"), CGFloat(440)),
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
            column.title = title
            column.width = width
            column.minWidth = 100
            tableView.addTableColumn(column)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(openSelected)
        tableView.allowsMultipleSelection = true
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.setAccessibilityIdentifier("pinnedHits")
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = tableView

        unpin.target = self
        unpin.action = #selector(unpinSelected)
        open.target = self
        open.action = #selector(openPinSelection)
        export.target = self
        export.action = #selector(exportPins)
        count.font = .systemFont(ofSize: 13, weight: .semibold)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        let upper = NSStackView(views: [count, NSView(), unpin, open])
        let lower = NSStackView(views: [duplicateCheckController.button, NSView(), export])
        let stack = NSStackView(views: [upper, scroll, lower, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let content = NSView()
        panel.contentView = content
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 170),
        ])
        for child in [upper, scroll, lower, status] {
            child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        panel.center()
        refreshPins()
    }

    func show() {
        refreshPins()
        window.makeKeyAndOrderFront(nil)
    }

    func refreshPins() {
        let selection = selectedHitIdentities()
        cancelMaterializations(reportCancellation: false)
        replaceFilteredHits(pins.hits, keepingSelection: selection)
        count.stringValue = L10n.isGerman ? "\(hits.count) angeheftet" : "\(hits.count) pinned"
        export.isEnabled = !hits.isEmpty && savePanel == nil && !exportWriter.isWriting
        duplicateCheckController.button.isEnabled = !hits.isEmpty
        refreshSelection()
        refreshQuickLookSelection()
    }

    private func refreshQuickLookSelection() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
           panel.isVisible, panel.dataSource === self {
            refreshPreview()
        }
    }

    private func refreshSelection() {
        unpin.isEnabled = !selectedHitIndices.isEmpty
        open.isEnabled = selectedHitIndices.contains { hits[$0].hasOpenableFile }
    }

    @objc private func openPinSelection() {
        contextRow = -1
        openActionRows()
    }

    @objc private func unpinSelected() { removePins(at: selectedHitIndices) }
    @objc private func unpinContext() { removePins(at: actionRows()) }

    private func removePins(at indices: [Int]) {
        pins.remove(Set(indices.map { hits[$0].identity }))
        refreshPins()
    }

    @objc private func exportPins() {
        guard savePanel == nil, !exportWriter.isWriting, !hits.isEmpty else { return }
        let selection = hits
        let panel = NSSavePanel()
        panel.nameFieldStringValue = tr("Favenio-Merkliste.jsonl", "Favenio-Pinned-Hits.jsonl")
        panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .plainText]
        panel.canCreateDirectories = true
        savePanel = panel
        export.isEnabled = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.savePanel = nil
            guard response == .OK, let url = panel.url else {
                self.export.isEnabled = !self.hits.isEmpty
                return
            }
            self.exportWriter.write(selection, format: .jsonl, to: url) { [weak self] result in
                guard let self else { return }
                self.export.isEnabled = !self.hits.isEmpty
                switch result {
                case .success:
                    self.presentActionIssue(summary: tr("Merkliste exportiert.", "Pinned hits exported."), detail: url.path)
                case .failure(let error):
                    self.presentActionIssue(summary: tr("Export fehlgeschlagen.", "Export failed."),
                                            detail: error.localizedDescription)
                }
            }
        }
    }

    override func presentActionIssue(summary: String, detail: String?) {
        status.stringValue = summary
        status.toolTip = detail ?? summary
    }

    func numberOfRows(in tableView: NSTableView) -> Int { hits.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, hits.indices.contains(row), let cell = hitCell(tableView, column: column, row: row) else { return nil }
        let hit = hits[row]
        cell.textField?.stringValue = column.identifier.rawValue == "name" ? hit.displayName : abbreviateHome(hit.folderPath)
        cell.textField?.toolTip = hit.path
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRestoringSelection else { return }
        contextRow = -1
        refreshSelection()
        refreshContentPreview()
        refreshQuickLookSelection()
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard populateHitMenu(menu) else { return }
        menu.addItem(.separator())
        menu.addItem(withTitle: tr("Aus Merkliste entfernen", "Remove from Pinned Hits"),
                     action: #selector(unpinContext), keyEquivalent: "").target = self
    }
    func windowWillClose(_ notification: Notification) {
        cancelMaterializations(reportCancellation: false)
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().dataSource === self {
            closeOpenPreview()
        }
    }
}
