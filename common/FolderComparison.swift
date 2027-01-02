import AppKit

/// Der Kern liest beide Bäume und entscheidet über Gleichheit. Die Oberfläche
/// behält pro Eintrag nur die Anzeige, keine Dateiinhalte und keine Dateihandles.
final class FolderComparisonController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private struct Entry {
        let path: String
        let status: String
        let detail: String?
    }

    private weak var owner: HitListController?
    private var panel: NSPanel?
    private let table = NSTableView()
    private let fields = [NSTextField(labelWithString: ""), NSTextField(labelWithString: "")]
    private var roots = ["", ""]
    private var choices: [NSButton] = []
    private let local = NSButton(checkboxWithTitle: tr("Nur lokale Dateien", "Local files only"), target: nil, action: nil)
    private let differences = NSButton(checkboxWithTitle: tr("Nur Unterschiede", "Differences only"), target: nil, action: nil)
    private let start = NSButton(title: "", target: nil, action: nil)
    private let message = NSTextField(labelWithString: "")
    private var entries: [Entry] = []
    private var visible: [Int] = []
    private var process: Process?
    private(set) var complete = false
    var isRunning: Bool { process != nil }
    var differenceCount: Int { entries.lazy.filter { $0.status != "equal" }.count }

    init(owner: HitListController) { self.owner = owner }

    private func build() {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = tr("Ordner vergleichen", "Compare Folders")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = .init(width: 520, height: 310)
        window.center()
        panel = window
        guard let content = window.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        func add(_ row: NSView) {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        ])
        for (index, label) in [tr("Links…", "Left…"), tr("Rechts…", "Right…")].enumerated() {
            let choose = NSButton(title: label, target: self, action: #selector(chooseFolder))
            choose.tag = index
            choose.widthAnchor.constraint(equalToConstant: 94).isActive = true
            choices.append(choose)
            let field = fields[index]
            field.lineBreakMode = .byTruncatingMiddle
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.isSelectable = true
            add(NSStackView(views: [choose, field]))
        }
        differences.state = .on
        differences.target = self
        differences.action = #selector(rebuild)
        start.target = self
        start.action = #selector(runOrCancel)
        start.keyEquivalent = "\r"
        add(NSStackView(views: [local, differences, NSView(), start]))
        for (id, label, width) in [("status", tr("Vergleich", "Comparison"), 150),
                                    ("path", tr("Relativer Pfad", "Relative path"), 500)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = label
            column.width = CGFloat(width)
            column.minWidth = 100
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = table
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        add(scroll)
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        add(message)
        local.state = owner?.localOnlyContent == true ? .on : .off
        setFolders(Array((owner?.searchActionRoots ?? []).prefix(2)))
    }

    @objc func show() {
        if panel == nil { build() }
        panel?.makeKeyAndOrderFront(nil)
    }

    @objc private func chooseFolder(_ button: NSButton) {
        guard let panel, !isRunning else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = false
        picker.allowsMultipleSelection = false
        picker.beginSheetModal(for: panel) { [weak self] result in
            guard let self, result == .OK, let url = picker.url, !self.isRunning else { return }
            var paths = self.roots
            paths[button.tag] = url.path
            self.setFolders(paths)
        }
    }

    private func setFolders(_ paths: [String]) {
        roots = Array((paths + ["", ""]).prefix(2))
        for index in roots.indices {
            let path = roots[index]
            fields[index].stringValue = path.isEmpty ? tr("Ordner wählen", "Choose folder") : abbreviateHome(path)
            fields[index].toolTip = path
        }
        complete = false
        entries.removeAll()
        rebuild()
        updateControls(tr("Vergleicht Pfade und Dateiinhalte. Beide Ordner bleiben unverändert.",
                          "Compares paths and file contents. Both folders stay unchanged."))
    }

    private func updateControls(_ text: String) {
        message.stringValue = text
        message.toolTip = text
        for button in choices { button.isEnabled = !isRunning }
        local.isEnabled = !isRunning
        start.title = isRunning ? tr("Stoppen", "Stop") : tr("Vergleichen", "Compare")
        start.isEnabled = !roots.contains("") && Data(roots[0].utf8) != Data(roots[1].utf8)
    }

    @objc private func runOrCancel() {
        if isRunning { stop(); return }
        guard start.isEnabled, let cli = findCLI() else { updateControls(tr("Suchkern fehlt.", "Search engine missing.")); return }
        let child = Process()
        let pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: pythonPath)
        child.arguments = [cli, "--json", "--compare-folders"] + roots + (local.state == .on ? ["--local-only"] : [])
        child.environment = L10n.processEnvironment()
        child.standardOutput = pipe
        // Der Kern liefert auch die lokalisierten Fehler im Abschlussdatensatz.
        child.standardError = FileHandle.nullDevice
        child.standardInput = FileHandle.nullDevice
        entries.removeAll()
        complete = false
        rebuild()
        do { try child.run() } catch { updateControls(error.localizedDescription); return }
        process = child
        updateControls(tr("Vergleiche Ordner…", "Comparing folders…"))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let handle = pipe.fileHandleForReading
            var buffer = Data()
            var rows: [Entry] = []
            var summary: [String: Any]?
            var failed = false
            do {
                while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
                    buffer.append(chunk)
                    while let end = buffer.firstIndex(of: 10) {
                        let line = buffer[..<end]
                        defer { buffer.removeSubrange(...end) }
                        guard let record = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                              record["schemaVersion"] as? Int == 1, summary == nil else { throw CocoaError(.fileReadCorruptFile) }
                        if record["type"] as? String == "folderComparisonSummary" { summary = record; continue }
                        guard record["type"] as? String == "folderComparison", rows.count < 50_000,
                              let path = record["relativePath"] as? String, let status = record["status"] as? String,
                              ["equal", "different", "leftOnly", "rightOnly", "error"].contains(status)
                        else { throw CocoaError(.fileReadCorruptFile) }
                        rows.append(Entry(path: path, status: status, detail: record["message"] as? String))
                    }
                    guard buffer.count <= 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                }
            } catch { failed = true; if child.isRunning { child.terminate() } }
            try? handle.close()
            child.waitUntilExit()
            let success = !failed && buffer.isEmpty && child.terminationReason == .exit &&
                [0, 1].contains(child.terminationStatus) && summary?["complete"] as? Bool == true
            let note = summary?["message"] as? String
            let result = rows
            DispatchQueue.main.async {
                guard let self, self.process === child else { return }
                self.process = nil
                self.entries = result
                self.complete = success
                self.rebuild()
                let count = self.differenceCount
                let figures = L10n.isGerman ? "\(result.count) Einträge · \(count) Abweichungen" :
                                              "\(result.count) entries · \(count) differences"
                let partial = tr("Unvollständig", "Incomplete") + " · " + (note ?? figures)
                self.updateControls(success ? figures : partial)
            }
        }
    }

    func stop() {
        guard let child = process else { return }
        process = nil
        if child.isRunning { child.terminate() }
        updateControls(tr("Vergleich abgebrochen.", "Comparison stopped."))
    }

    func windowWillClose(_ notification: Notification) { stop() }

    @objc private func rebuild() {
        visible = entries.indices.filter { differences.state != .on || entries[$0].status != "equal" }
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard visible.indices.contains(row), let key = column?.identifier else { return nil }
        let entry = entries[visible[row]]
        let cell = tableView.makeView(withIdentifier: key, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        cell.identifier = key
        cell.lineBreakMode = .byTruncatingMiddle
        let labels = ["leftOnly": tr("Nur links", "Left only"), "rightOnly": tr("Nur rechts", "Right only"),
                      "equal": tr("Gleich", "Equal"), "different": tr("Verschieden", "Different"), "error": tr("Fehler", "Error")]
        cell.stringValue = key.rawValue == "path" ? entry.path : labels[entry.status] ?? "?"
        cell.toolTip = [entry.path, entry.detail].compactMap { $0 }.joined(separator: "\n")
        return cell
    }

    #if FAVENIO_SELFTEST
    func testComparison(_ paths: [String]) -> Bool {
        if panel == nil { build() }
        setFolders(paths)
        runOrCancel()
        let deadline = Date(timeIntervalSinceNow: 10)
        while isRunning && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        guard complete, differenceCount == 8, visible.count == 8 else { stop(); return false }
        runOrCancel()
        stop()
        return !complete && !isRunning && entries.isEmpty
    }
    #endif
}
