import AppKit

final class DuplicateCheckController: NSObject, NSWindowDelegate {
    weak var owner: HitListController?
    let button = NSButton(title: tr("Dubletten prüfen…", "Check Duplicates…"), target: nil, action: nil)
    let scope = NSPopUpButton()
    let local = NSButton(
        checkboxWithTitle: tr("Nur lokal vorhandene Inhalte lesen", "Read locally available content only"), target: nil, action: nil)
    let start = NSButton(title: tr("Prüfen", "Check"), target: nil, action: nil)
    let stop = NSButton(title: tr("Abbrechen", "Cancel"), target: nil, action: nil)
    let status = NSTextField(wrappingLabelWithString: "")
    let scopeNote = NSTextField(wrappingLabelWithString: "")
    let issueNote = NSTextField(wrappingLabelWithString: "")
    let progress = NSProgressIndicator()
    private(set) var results = DuplicateResultsController()
    private(set) var job: DuplicateJob?
    private static let limits = tr(
        "Die Prüfung kann bis zu 64 GiB lesen, bis zu 1 GiB für Archivdateien zwischenspeichern und mit Vorbereitung bis zu fünf Minuten dauern.",
        "The check can read up to 64 GiB, temporarily cache up to 1 GiB for archive files, and take up to five minutes including preparation."
    )
    private var snapshot: [[Hit]] = []
    private var selected: [Hit] {
        snapshot.indices.contains(scope.indexOfSelectedItem)
            ? snapshot[scope.indexOfSelectedItem] : []
    }

    init(owner: HitListController) {
        self.owner = owner
        super.init()
        button.target = self
        button.action = #selector(show)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11)
        button.setAccessibilityIdentifier("duplicateCheckButton")
    }
    @objc func show() {
        guard let owner else { return }
        if results.window == nil { buildWindow(owner: owner) }
        if job == nil {
            prepareSnapshot()
        }
        results.window.makeKeyAndOrderFront(nil)
    }
    func prepareSnapshot() {
        guard let owner, job == nil else { return }
        owner.flushResultFilterPending()
        snapshot = [owner.selectedHitIndices.map { owner.hits[$0] }, owner.hits]
        scope.selectItem(at: fileObjects(snapshot[0]).count >= 2 ? 0 : 1)
        local.state = owner.localOnlyContent ? .on : .off
        changedScope()
    }
    private func fileObjects(_ hits: [Hit]) -> [Hit] {
        var seen = Set<HitIdentity>()
        return hits.filter { !$0.isDirectory && seen.insert($0.identity).inserted }
    }
    func buildWindow(owner: HitListController) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 650),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = tr("Dublettenprüfung – Favenio", "Duplicate Check – Favenio")
        panel.minSize = NSSize(width: 720, height: 650)
        panel.isReleasedWhenClosed = false
        panel.level = owner.window?.level ?? .normal
        panel.appearance = owner.window?.appearance
        panel.delegate = self
        results.window = panel
        scope.addItems(withTitles: [tr("Ausgewählte Treffer", "Selected Hits"), tr("Alle gefilterten Treffer", "All Filtered Hits")])
        scope.target = self
        scope.action = #selector(changedScope)
        scope.setAccessibilityIdentifier("duplicateScope")
        start.target = self
        start.action = #selector(begin)
        start.keyEquivalent = "\r"
        start.setAccessibilityIdentifier("duplicateStart")
        stop.target = self
        stop.action = #selector(cancel)
        stop.isEnabled = false
        stop.setAccessibilityIdentifier("duplicateCancel")
        status.font = .systemFont(ofSize: 13, weight: .semibold)
        status.setAccessibilityIdentifier("duplicateStatus")
        scopeNote.font = .systemFont(ofSize: 11)
        scopeNote.textColor = .secondaryLabelColor
        scopeNote.toolTip = tr(
            "Archive selbst zählen als Dateien. Dateien in Archiven werden einzeln geprüft.",
            "Archives themselves count as files. Files inside archives are checked individually."
        )
        scopeNote.setAccessibilityIdentifier("duplicateScopeNote")
        issueNote.font = .systemFont(ofSize: 11)
        issueNote.textColor = .secondaryLabelColor
        issueNote.maximumNumberOfLines = 3
        issueNote.setAccessibilityIdentifier("duplicateIssues")
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        let title = NSTextField(labelWithString: tr("Dateien mit gleichem Inhalt", "Files with Identical Content"))
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [scope, spacer, stop, start])
        controls.spacing = 12
        let note = NSTextField(
            wrappingLabelWithString: tr(
                """
                Das Ergebnis gilt für den Prüfzeitpunkt. Hardlinks können dieselbe Datei unter mehreren Namen zeigen.
                Die Prüfung verändert keine Dateien oder Archive und berechnet keine Speicherersparnis.
                """,
                """
                Results reflect the state at the time of the check. Hard links may show the same file under multiple names.
                The check does not modify files or archives and does not calculate storage savings.
                """
            )
        )
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let scroll = results.makeTable()
        let stack = NSStackView(views: [
            title, controls, scopeNote, local, progress, status, issueNote, scroll, note,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        let content = NSView()
        panel.contentView = content
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
        ])
        for view in [controls, scopeNote, progress, status, issueNote, scroll, note] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        issueNote.isHidden = true
        panel.center()
    }
    @objc func changedScope() {
        guard job == nil else { return }
        let selection = selected
        let files = fileObjects(selection)
        let archives = files.filter { $0.isMember }.count
        let skipped = selection.count - files.count
        let fileLabel = files.count == 1
            ? tr("1 Datei", "1 file")
            : (L10n.isGerman ? "\(files.count) Dateien" : "\(files.count) files")
        var detail = tr("Zur Prüfung ausgewählt: ", "Selected for check: ") + fileLabel
        if archives > 0 {
            detail += L10n.isGerman ? " (davon \(archives) im Archiv)" : " (\(archives) in archives)"
        }
        if skipped > 0 {
            detail += L10n.isGerman
                ? " · Ordner und doppelte Treffer übersprungen: \(skipped)"
                : " · Folders and duplicate hits skipped: \(skipped)"
        }
        scopeNote.stringValue = detail
        start.isEnabled = (2...50_000).contains(files.count)
        clearResults()
        switch files.count {
        case 0...1: status.stringValue = tr("Für einen Vergleich sind mindestens zwei Dateien nötig.", "At least two files are required for comparison.")
        case 50_001...: status.stringValue = tr("Höchstens 50.000 Dateien je Prüfung.", "At most 50,000 files per check.")
        default: status.stringValue = tr("Bereit zur Prüfung.", "Ready to check.")
        }
        status.toolTip = Self.limits
    }

    private func clearResults() {
        results.clear()
        issueNote.stringValue = ""
        issueNote.isHidden = true
        status.toolTip = nil
    }

    @objc func begin() {
        guard job == nil, start.isEnabled else { return }
        let files = fileObjects(selected)
        let operation = DuplicateJob()
        clearResults()
        job = operation
        running(true)
        progress.doubleValue = 0
        status.stringValue = L10n.isGerman ? "Bereite \(files.count) Dateien vor…" : "Preparing \(files.count) files…"
        operation.run(
            hits: files, localOnly: local.state == .on,
            progress: { [weak self, weak operation] value in
                guard let self, let operation, self.job === operation else { return }
                let phase =
                    [
                        "facts": tr("Dateifakten", "File facts"),
                        "hash": tr("Vollständig lesen", "Full read"),
                        "confirm": tr("Bytevergleich", "Byte comparison"),
                        "validate": tr("Quellen prüfen", "Verifying sources"),
                        "materialize": tr("Archive vorbereiten", "Preparing archives"),
                    ][value.phase] ?? value.phase
                self.progress.doubleValue =
                    value.total > 0 ? Double(value.done) / Double(value.total) : 0
                let name =
                    value.currentID.flatMap(Int.init).flatMap {
                        files.indices.contains($0) ? files[$0].displayName : nil
                    } ?? ""
                let measure = value.phase == "materialize" ? tr("befristet", "staged") : tr("gelesen", "read")
                self.status.stringValue =
                    "\(phase): \(value.done)/\(value.total) · \(ByteCountFormatter.string(fromByteCount: value.readBytes, countStyle: .binary)) \(measure) · \(name)"
            },
            completion: { [weak self, weak operation] outcome in
                guard let self, let operation, self.job === operation else { return }
                self.job = nil
                self.running(false)
                self.progress.doubleValue = 1
                switch outcome {
                case .success(let result):
                    self.showResult(result, files: files)
                case .failure(let error):
                    self.results.clear()
                    self.status.stringValue = tr(
                        "Prüfung fehlgeschlagen. Es liegt kein bestätigtes Ergebnis vor.",
                        "Check failed. No confirmed result is available."
                    )
                    self.status.toolTip = String(describing: error)
                    self.issueNote.stringValue = String(describing: error)
                    self.issueNote.isHidden = false
                }
            })
    }
    private func showResult(_ result: DuplicateResult, files: [Hit]) {
        results.accept(result, originals: files)
        let count = result.groups.count
        let groups = count == 1
            ? tr("1 Gruppe mit gleichem Inhalt", "1 group with identical content")
            : (L10n.isGerman ? "\(count) Gruppen mit gleichem Inhalt" : "\(count) groups with identical content")
        switch result.state {
        case "completed":
            status.stringValue = tr("Prüfung abgeschlossen · ", "Check completed · ") + groups
        case "partial":
            let unchecked = result.issueCount == 1
                ? tr("1 Datei nicht geprüft", "1 file not checked")
                : (L10n.isGerman ? "\(result.issueCount) Dateien nicht geprüft" : "\(result.issueCount) files not checked")
            status.stringValue = tr("Teilprüfung · ", "Partial check · ") + groups + " · " + unchecked
        case "limited":
            status.stringValue = tr("Prüfgrenze erreicht. Es liegt kein bestätigtes Ergebnis vor.", "Check limit reached. No confirmed result is available.")
        default:
            status.stringValue = tr("Abgebrochen. Es liegt kein bestätigtes Ergebnis vor.", "Cancelled. No confirmed result is available.")
        }
        func issueText(_ issue: DuplicateResult.Issue, key: KeyPath<Hit, String>) -> String {
            let hit = issue.id.flatMap(Int.init).flatMap { files.indices.contains($0) ? files[$0] : nil }
            return "\(hit?[keyPath: key] ?? tr("Prüfung", "Check")): \(issue.message)"
        }
        issueNote.stringValue = result.issues.prefix(3).map { issueText($0, key: \.displayName) }
            .joined(separator: "\n")
        issueNote.isHidden = result.issues.isEmpty
        let details = result.issues.map { issueText($0, key: \.path) }
        let limitDetail = result.state == "limited" ? [Self.limits] : []
        let checkedHeader = L10n.isGerman ? "Prüfzeitpunkt: \(result.checkedAt)" : "Checked at: \(result.checkedAt)"
        status.toolTip = ([checkedHeader] + details + limitDetail)
            .joined(separator: "\n")
    }

    private func running(_ value: Bool) {
        scope.isEnabled = !value
        local.isEnabled = !value
        start.isEnabled = !value
        stop.isEnabled = value
    }
    @objc func cancel() {
        job?.cancel()
        job = nil
        guard results.window != nil else { return }
        running(false)
        clearResults()
        progress.doubleValue = 0
        status.stringValue = tr("Abgebrochen. Es liegt kein bestätigtes Ergebnis vor.", "Cancelled. No confirmed result is available.")
    }
    func stopForTermination() {
        job?.cancel(force: true)
        job = nil
    }
    func windowWillClose(_ notification: Notification) { cancel() }
}

final class DuplicateResultsController: HitListController, NSTableViewDataSource,
    NSTableViewDelegate, NSMenuDelegate
{
    private var rows: [Int?] = []
    private var headers: [Int: String] = [:]
    private var relations: [Int: String] = [:]
    override var resultTableRowCount: Int { rows.count }
    override func hitIndex(forTableRow row: Int) -> Int? {
        rows.indices.contains(row) ? rows[row] : nil
    }
    override func tableRow(forHitIndex index: Int) -> Int? { rows.firstIndex { $0 == index } }
    func makeTable() -> NSScrollView {
        let names = NSTableColumn(identifier: .init("file"))
        names.title = tr("Datei und vollständiger Pfad", "File and Full Path")
        names.width = 570
        names.minWidth = 300
        let relation = NSTableColumn(identifier: .init("relation"))
        relation.title = tr("Datei oder Verknüpfung", "File or Link")
        relation.width = 190
        relation.minWidth = 150
        tableView.addTableColumn(names)
        tableView.addTableColumn(relation)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelection = true
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.setAccessibilityIdentifier("duplicateGroups")
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = tableView
        return scroll
    }
    func clear() {
        hits = []
        rows = []
        headers = [:]
        relations = [:]
        tableView.reloadData()
    }
    func accept(_ result: DuplicateResult, originals: [Hit]) {
        clear()
        for group in result.groups {
            let byteSize = ByteCountFormatter.string(fromByteCount: group.size, countStyle: .binary)
            headers[rows.count] = L10n.isGerman
                ? "Gruppe \(group.id) · \(byteSize) je Datei · \(group.memberIDs.count) Pfade · \(group.physicalFiles) Dateisystemobjekte"
                : "Group \(group.id) · \(byteSize) per file · \(group.memberIDs.count) paths · \(group.physicalFiles) \(group.physicalFiles == 1 ? "filesystem object" : "filesystem objects")"
            let archiveCount = group.memberIDs.compactMap(Int.init).filter {
                originals.indices.contains($0) && originals[$0].isMember
            }.count
            if archiveCount > 0 {
                headers[rows.count] = L10n.isGerman
                    ? "Gruppe \(group.id) · \(byteSize) je Objekt · \(group.memberIDs.count) Objekte · \(archiveCount) Archivmitglieder"
                    : "Group \(group.id) · \(byteSize) per item · \(group.memberIDs.count) items · \(archiveCount) \(archiveCount == 1 ? "archive member" : "archive members")"
            }
            rows.append(nil)
            for id in group.memberIDs {
                guard let index = Int(id), originals.indices.contains(index),
                    let file = result.files[id]
                else { continue }
                let original = originals[index]
                var hit = Hit(
                    path: original.path, kind: original.kind, line: nil, size: Int(file.size),
                    filesystemPath: original.filesystemPath,
                    archiveMembers: original.archiveMembers, isDirectory: false)
                hit.archiveMemberBytes = original.archiveMemberBytes
                hit.searchRootBytes = original.searchRootBytes
                if original.isMember {
                    hit.contentPreview = original.contentPreview
                    hit.contentEncoding = original.contentEncoding
                    hit.terms = original.terms
                }
                relations[hits.count] =
                    original.isMember
                    ? tr("Archivmitglied", "Archive member")
                    : file.linkKind == "symbolic"
                        ? tr("Symbolische Verknüpfung", "Symbolic link")
                        : file.linkKind == "hardlink"
                            ? (L10n.isGerman
                                ? "Hardlink · \(file.linkCount) Namen"
                                : "Hard link · \(file.linkCount) \(file.linkCount == 1 ? "name" : "names")")
                            : tr("Eigene Datei", "Regular file")
                rows.append(hits.count)
                hits.append(hit)
            }
        }
        tableView.reloadData()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        hitIndex(forTableRow: row) != nil
    }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { headers[row] != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        headers[row] == nil ? 44 : 30
    }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let container = NSTableCellView()
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        container.addSubview(label)
        container.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        if let header = headers[row] {
            // AppKit fordert die gesamte Gruppenzeile ohne Spaltenobjekt an.
            label.stringValue = column == nil || column?.identifier.rawValue == "file" ? header : ""
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.toolTip = header
        } else if let index = hitIndex(forTableRow: row) {
            if column?.identifier.rawValue == "relation" {
                label.stringValue = relations[index] ?? ""
                label.font = .systemFont(ofSize: 11)
            } else {
                let hit = hits[index]
                let text = NSMutableAttributedString(
                    string: hit.displayName + "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor,
                    ])
                text.append(
                    NSAttributedString(
                        string: hit.path,
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 11),
                            .foregroundColor: NSColor.secondaryLabelColor,
                        ]))
                label.maximumNumberOfLines = 2
                label.attributedStringValue = text
                label.toolTip = hit.path
            }
        }
        return container
    }
    func menuWillOpen(_ menu: NSMenu) { _ = populateHitMenu(menu) }
}
