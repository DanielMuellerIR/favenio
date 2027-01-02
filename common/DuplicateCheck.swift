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
                Die Größenschätzung zählt eigenständige Dateien außerhalb von Archiven. Die tatsächlich belegten Bytes können abweichen.
                """,
                """
                Results reflect the state at the time of the check. Hard links may show the same file under multiple names.
                The size estimate counts independent files outside archives. Actual disk usage can differ.
                """
            )
        )
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let evaluation = results.makeEvaluationControls()
        let scroll = results.makeTable()
        let stack = NSStackView(views: [
            title, controls, scopeNote, local, progress, status, issueNote, evaluation, scroll, note,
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
        for view in [controls, scopeNote, progress, status, issueNote, evaluation, scroll, note] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        issueNote.isHidden = true
        evaluation.isHidden = true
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
    private var rowByHit: [Int] = []
    private var headers: [Int: String] = [:]
    private var groups: [EvaluatedDuplicateGroup] = []
    private var members: [EvaluatedDuplicateMember] = []
    private var suggestions = Set<HitIdentity>()
    private(set) var marks = Set<HitIdentity>()
    private var preferredFolder: URL?
    private var preferredPaths = Set<Data>()
    private var folderCheck: Task<Set<Data>, Never>?
    private let groupOrder = NSPopUpButton()
    private let originalOrder = NSPopUpButton()
    private let folderButton = NSButton(title: tr("Originalordner wählen…", "Choose Original Folder…"), target: nil, action: nil)
    private let clearFolderButton = NSButton(title: tr("Ordnerwahl aufheben", "Clear Preferred Folder"), target: nil, action: nil)
    private let preferredPath = NSTextField(labelWithString: "")
    private let markCopies = NSButton(title: tr("Vorgeschlagene Kopien markieren", "Mark Suggested Copies"), target: nil, action: nil)
    private let clearMarks = NSButton(title: tr("Markierungen entfernen", "Clear Marks"), target: nil, action: nil)
    private let analysisSummary = NSTextField(labelWithString: "")
    private let evaluation = NSStackView()
    private var canMarkCopies = false
    private var logicalTotal: Int64 = 0

    override var resultTableRowCount: Int { rows.count }
    override func hitIndex(forTableRow row: Int) -> Int? {
        rows.indices.contains(row) ? rows[row] : nil
    }
    override func tableRow(forHitIndex index: Int) -> Int? {
        rowByHit.indices.contains(index) ? rowByHit[index] : nil
    }

    private func toolbarRow(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    func makeEvaluationControls() -> NSStackView {
        groupOrder.addItems(withTitles: DuplicateGroupOrder.allCases.map(\.title))
        groupOrder.target = self
        groupOrder.action = #selector(updateProjection)
        groupOrder.setAccessibilityLabel(tr("Gruppen sortieren", "Sort Groups"))
        originalOrder.addItems(withTitles: DuplicateOriginalOrder.allCases.map(\.title))
        originalOrder.target = self
        originalOrder.action = #selector(updateProjection)
        originalOrder.setAccessibilityLabel(tr("Originalvorschlag nach Änderungsdatum", "Suggest Original by Modification Date"))
        folderButton.target = self
        folderButton.action = #selector(chooseOriginalFolder)
        clearFolderButton.target = self
        clearFolderButton.action = #selector(clearOriginalFolder)
        preferredPath.lineBreakMode = .byTruncatingMiddle
        preferredPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preferredPath.textColor = .secondaryLabelColor
        markCopies.target = self
        markCopies.action = #selector(markSuggestedCopies)
        clearMarks.target = self
        clearMarks.action = #selector(clearReviewMarks)
        analysisSummary.lineBreakMode = .byTruncatingTail
        analysisSummary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        analysisSummary.setAccessibilityIdentifier("duplicateAnalysisSummary")

        evaluation.orientation = .vertical
        evaluation.alignment = .leading
        evaluation.spacing = 6
        for row in [
            toolbarRow([NSTextField(labelWithString: tr("Gruppen", "Groups")), groupOrder,
                        NSTextField(labelWithString: tr("Originalvorschlag", "Suggested Original")), originalOrder]),
            toolbarRow([folderButton, clearFolderButton, preferredPath]),
            toolbarRow([markCopies, clearMarks]),
        ] {
            evaluation.addArrangedSubview(row)
            row.widthAnchor.constraint(lessThanOrEqualTo: evaluation.widthAnchor).isActive = true
        }
        evaluation.addArrangedSubview(analysisSummary)
        analysisSummary.widthAnchor.constraint(lessThanOrEqualTo: evaluation.widthAnchor).isActive = true
        evaluation.setAccessibilityIdentifier("duplicateEvaluation")
        return evaluation
    }

    func makeTable() -> NSScrollView {
        for (key, title, width, minimum) in [
            ("file", tr("Datei und vollständiger Pfad", "File and Full Path"), 430.0, 245.0),
            ("relation", tr("Datei oder Verknüpfung", "File or Link"), 177.0, 140.0),
            ("modified", tr("Geändert", "Modified"), 125.0, 98.0),
            ("mark", tr("Markiert", "Marked"), 68.0, 60.0),
        ] {
            let column = NSTableColumn(identifier: .init(key))
            column.title = title
            column.width = width
            column.minWidth = minimum
            tableView.addTableColumn(column)
        }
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
        groups = []
        marks = []
        logicalTotal = 0
        checkPreferredFolder(keeping: [])
    }

    func accept(_ result: DuplicateResult, originals: [Hit]) {
        marks = []
        groups = result.groups.map { EvaluatedDuplicateGroup(proof: $0, files: result.files, originals: originals) }
        logicalTotal = groups.reduce(Int64.zero) { count, group in
            let (sum, overflow) = count.addingReportingOverflow(group.logicalBytes)
            return overflow ? Int64.max : sum
        }
        checkPreferredFolder(keeping: [])
    }

    private func checkPreferredFolder(keeping selection: Set<HitIdentity>) {
        folderCheck?.cancel()
        folderCheck = nil
        preferredPaths = []
        defer { renderGroups(keeping: selection) }
        guard let url = preferredFolder, !groups.isEmpty else { return }
        // Ordneridentitäten auch auf langsamen Volumes nur einmal pro
        // Ergebnis und Ordnerwahl prüfen. Sortieren braucht danach keine Dateioperationen.
        let paths = groups.flatMap { $0.independentFiles.map(\.hit.filesystemPathData) }
        let check = Task.detached(priority: .utility) { () -> Set<Data> in
            guard let directory = DuplicatePreferredFolder(url) else { return [] }
            var matches = Set<Data>()
            for path in paths {
                guard !Task.isCancelled else { return [] }
                if directory.contains(path) { matches.insert(path) }
            }
            return matches
        }
        folderCheck = check
        Task { @MainActor [weak self] in
            let matches = await check.value
            guard let self, self.folderCheck == check else { return }
            self.folderCheck = nil
            self.preferredPaths = matches
            self.updateProjection()
        }
    }

    @objc private func updateProjection() { renderGroups(keeping: selectedHitIdentities()) }

    private var orderedGroups: [EvaluatedDuplicateGroup] {
        let order = DuplicateGroupOrder.allCases
        let index = groupOrder.indexOfSelectedItem
        return (order.indices.contains(index) ? order[index] : .checked).ordered(groups)
    }

    private var chosenOriginalOrder: DuplicateOriginalOrder {
        originalOrder.indexOfSelectedItem == 1 ? .newest : .oldest
    }

    private func header(for group: EvaluatedDuplicateGroup) -> String {
        let number = group.proof.id
        let bytes = ByteCountFormatter.string(fromByteCount: group.proof.size, countStyle: .binary)
        let count = group.members.count
        let archives = group.members.filter { $0.hit.isMember }.count
        if archives > 0 {
            return L10n.isGerman
                ? "Gruppe \(number) · \(bytes) je Objekt · \(count) Objekte · \(archives) Archivmitglieder"
                : "Group \(number) · \(bytes) per item · \(count) items · \(archives) \(archives == 1 ? "archive member" : "archive members")"
        }
        let physical = group.proof.physicalFiles
        return L10n.isGerman
            ? "Gruppe \(number) · \(bytes) je Datei · \(count) Pfade · \(physical) Dateisystemobjekte"
            : "Group \(number) · \(bytes) per file · \(count) paths · \(physical) \(physical == 1 ? "filesystem object" : "filesystem objects")"
    }

    private func renderGroups(keeping selection: Set<HitIdentity>) {
        rows = []
        rowByHit = []
        headers = [:]
        hits = []
        members = []
        suggestions = []
        canMarkCopies = false
        let order = chosenOriginalOrder
        let sorted = orderedGroups
        for group in sorted {
            headers[rows.count] = header(for: group)
            rows.append(nil)
            if folderCheck == nil, let original = group.suggestedOriginal(order: order, prefers: preferredPaths.contains) {
                suggestions.insert(original)
                if group.independentFiles.count > 1 { canMarkCopies = true }
            }
            for member in group.members {
                rowByHit.append(rows.count)
                rows.append(hits.count)
                hits.append(member.hit)
                members.append(member)
            }
        }
        contextRow = -1
        tableView.reloadData()
        tableView.selectRowIndexes(tableRows(for: selection), byExtendingSelection: false)
        evaluation.isHidden = sorted.isEmpty
        refreshEvaluationSummary()
    }

    private func refreshEvaluationSummary() {
        let size = ByteCountFormatter.string(fromByteCount: logicalTotal, countStyle: .binary)
        analysisSummary.stringValue = L10n.isGerman ? "Logisches Potenzial: \(size) · \(marks.count) markiert"
            : "Logical potential: \(size) · \(marks.count) marked"
        analysisSummary.toolTip = analysisSummary.stringValue
        markCopies.isEnabled = canMarkCopies
        clearMarks.isEnabled = !marks.isEmpty
        clearFolderButton.isEnabled = preferredFolder != nil
        preferredPath.stringValue = preferredFolder.map { abbreviateHome($0.path) } ?? ""
        preferredPath.toolTip = preferredFolder?.path
    }

    @objc private func chooseOriginalFolder() {
        guard let window, window.attachedSheet == nil else { return }
        let chooser = NSOpenPanel()
        chooser.canChooseFiles = false
        chooser.canChooseDirectories = true
        chooser.allowsMultipleSelection = false
        chooser.directoryURL = preferredFolder
        chooser.prompt = tr("Ordner bevorzugen", "Prefer Folder")
        chooser.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = chooser.url else { return }
            self.preferredFolder = url
            self.checkPreferredFolder(keeping: self.selectedHitIdentities())
        }
    }

    @objc private func clearOriginalFolder() {
        preferredFolder = nil
        checkPreferredFolder(keeping: selectedHitIdentities())
    }

    @objc private func markSuggestedCopies() {
        marks = Set(groups.flatMap { group -> [HitIdentity] in
            guard group.independentFiles.contains(where: { suggestions.contains($0.hit.identity) }) else { return [] }
            return group.independentFiles.map { $0.hit.identity }.filter { !suggestions.contains($0) }
        })
        updateMarkColumn()
    }

    @objc private func clearReviewMarks() {
        marks.removeAll()
        updateMarkColumn()
    }

    @objc private func toggleReviewMark(_ sender: NSButton) {
        guard hits.indices.contains(sender.tag) else { return }
        let identity = hits[sender.tag].identity
        if sender.state == .on { marks.insert(identity) }
        else { marks.remove(identity) }
        refreshEvaluationSummary()
    }

    private func updateMarkColumn() {
        let index = tableView.column(withIdentifier: .init("mark"))
        if index >= 0 {
            tableView.reloadData(forRowIndexes: IndexSet(integersIn: 0..<rows.count),
                                 columnIndexes: IndexSet(integer: index))
        }
        refreshEvaluationSummary()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        hitIndex(forTableRow: row) != nil
    }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { headers[row] != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        headers[row] == nil ? 44 : 30
    }

    private func relation(for member: EvaluatedDuplicateMember) -> String {
        if member.hit.isMember { return tr("Archivmitglied", "Archive member") }
        if member.proof.linkKind == "symbolic" { return tr("Symbolische Verknüpfung", "Symbolic link") }
        if member.proof.linkKind == "hardlink" {
            let count = member.proof.linkCount
            return L10n.isGerman ? "Hardlink · \(count) Namen" : "Hard link · \(count) names"
        }
        if member.archiveFile { return tr("Archivdatei", "Archive file") }
        return tr("Eigene Datei", "Regular file")
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        if let index = hitIndex(forTableRow: row), column?.identifier.rawValue == "mark" {
            let hit = hits[index]
            let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleReviewMark(_:)))
            button.tag = index
            button.state = marks.contains(hit.identity) ? .on : .off
            button.setAccessibilityLabel(tr("Markieren: ", "Mark: ") + hit.displayName)
            button.toolTip = hit.path
            return button
        }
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
            let hit = hits[index]
            switch column?.identifier.rawValue {
            case "relation":
                let text = relation(for: members[index])
                label.stringValue = suggestions.contains(hit.identity)
                    ? text + "\n" + tr("Empfohlenes Original", "Suggested original") : text
                label.maximumNumberOfLines = 2
                label.font = .systemFont(ofSize: 11)
                label.toolTip = label.stringValue
            case "modified":
                label.stringValue = hit.modified.map {
                    DateFormatter.localizedString(from: Date(timeIntervalSince1970: $0), dateStyle: .short, timeStyle: .short)
                } ?? "—"
                label.font = .systemFont(ofSize: 11)
            default:
                let text = NSMutableAttributedString(
                    string: hit.displayName + "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor,
                    ])
                text.append(NSAttributedString(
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
