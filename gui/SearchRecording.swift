import AppKit

extension LocalSearchController {
    func captureRecording() throws -> [String: Any] {
        let bytes = try captureRecordingData()
        guard let recording = preservedJSONObject(bytes) as? [String: Any] else {
            throw SearchControlFailure(code: "delivery", message: tr("Aufzeichnung konnte nicht übernommen werden.", "Recording could not be adopted."))
        }
        return recording
    }

    func captureRecordingData() throws -> Data {
        guard let host, let run, ["completed", "warnings", "cancelled", "failed"].contains(run.state),
              host.activeSearchRun == nil, run.origin != "recording" else {
            throw SearchControlFailure(code: "busy", message: tr("Nur einen beendeten Suchlauf aufzeichnen; laufende Suche zuerst abbrechen.", "Only completed search runs can be recorded; cancel the running search first."))
        }
        host.flushPending()
        let sourceHits = host.resultFilter.unfilteredHits
        guard sourceHits.count <= SearchRecording.maximumHits else {
            throw SearchControlFailure(code: "capacity", message: tr("Aufzeichnung ist auf 128 Treffer begrenzt; kein stilles Abschneiden.", "Recording is limited to 128 hits; no silent truncation."))
        }
        let dateResolution = host.searchReportController.snapshot?.object["dateResolution"].flatMap { DateRangeTransport.resolution($0) }
        if run.input.options.requiresDateRanges && dateResolution == nil && (!sourceHits.isEmpty || !["failed", "cancelled"].contains(run.state)) {
            throw SearchControlFailure(code: "capacity", message: tr("Die tatsächlichen Kalendergrenzen des Laufs fehlen; keine unvollständige Aufnahme.", "Actual calendar bounds of the run are missing; refusing incomplete recording."))
        }
        let recording = SearchRecording(input: run.input, runID: run.id, startedAt: run.startedAt,
            capturedAt: Date().timeIntervalSince1970, state: run.state, warningCount: run.warningCount,
            error: run.error, hits: sourceHits, selection: Array(host.selectedHitIdentities()), dateResolution: dateResolution)
        return try recording.encoded()
    }
    func openRecording(_ recording: SearchRecording) throws {
        guard let host, host.activeSearchRun == nil, !handoff.busy else {
            throw SearchControlFailure(code: "busy", message: tr("Suche oder Übergabe läuft; zuerst ausdrücklich abbrechen.", "Search or handoff is running; cancel explicitly first."))
        }
        host.setSearchRoots(recording.input.roots)
        host.searchField.stringValue = recording.input.pattern
        host.applyConfiguration(recording.input.options)
        host.recolorRegexField()
        host.showSearchColumns(recording.input.options, query: recording.input.pattern)
        host.replaceSearchResults(recording.hits)
        // Historische Kennung nur als Herkunft: jede Wiederöffnung erhält eine
        // neue aktuelle Kennung, damit alte Aufträge keine neue Ansicht treffen.
        begin(recording.input)
        run?.state = recording.state
        run?.origin = "recording"
        run?.warningCount = recording.warningCount
        run?.error = recording.error
        openedRecording = recording
        host.applyHitsToTable(keepingSelection: Set(recording.selection))
        host.skippedCount = recording.warningCount
        host.searchPhase = .recorded(recording.state)
        var report = SearchReportSnapshot.pending(configuration: recording.input.object, state: "recorded")
        if let dateResolution = recording.dateResolution { report.object["dateResolution"] = preservedJSONObject(dateResolution) }
        host.searchReportController.accept(report)
        host.exportStatus = nil
        host.refreshStatus()
    }
}

final class RecordingComparison {
    let earlier: SearchRecording
    private let formerIdentities: Set<HitIdentity>
    private var observed = Set<HitIdentity>()
    private(set) var newHits: [Hit] = []
    var earlierOnly: [Hit] { earlier.hits.filter { !observed.contains($0.identity) } }

    init(_ earlier: SearchRecording) {
        self.earlier = earlier
        formerIdentities = Set(earlier.hits.map(\.identity))
    }

    func accept(_ hit: Hit) {
        if observed.insert(hit.identity).inserted && !formerIdentities.contains(hit.identity) {
            newHits.append(hit)
        }
    }

    func incompatibility(_ current: ControlSearchInput, report: SearchReportSnapshot?) -> String? {
        let roots = SearchRoots(current.roots, rawBytes: current.rootBytes).bytes
        guard roots == SearchRoots(earlier.input.roots, rawBytes: earlier.input.rootBytes).bytes else {
            return tr("Die Suchbereiche unterscheiden sich.", "The search scopes differ.")
        }
        if let config = report?.object["configuration"] as? [String: Any],
           let paths = config["paths"] as? [String], paths.map({ Data($0.utf8) }) != roots {
            return tr("Der Kern hat andere Suchbereiche verwendet.", "The search engine used different search scopes.")
        }
        func criteria(_ input: ControlSearchInput) -> [Data] {
            [Data(input.pattern.utf8)] + input.options.queryItems.filter { $0.name != "date-reference-time" }
                .flatMap { [Data($0.name.utf8), Data(($0.value ?? "").utf8)] }
        }
        guard criteria(earlier.input) == criteria(current) else {
            return tr("Die Suchkriterien unterscheiden sich.", "The search criteria differ.")
        }
        guard current.options.requiresDateRanges else { return nil }
        func bounds(_ data: Data?, for input: ControlSearchInput) -> [String: [Double]]? {
            guard let data, DateRangeTransport.bound(data, to: input.options),
                  let object = preservedJSONObject(data) as? [String: Any],
                  let entries = object["entries"] as? [[String: Any]] else { return nil }
            return Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
                guard let id = entry["id"] as? String,
                      let lower = entry["lowerEpoch"] as? Double,
                      let upper = entry["upperEpoch"] as? Double else { return nil }
                return (id, [lower, upper])
            })
        }
        let recentProof = report?.object["dateResolution"].flatMap(DateRangeTransport.resolution)
        guard let old = bounds(earlier.dateResolution, for: earlier.input),
              let new = bounds(recentProof, for: current) else {
            return tr("Tatsächlich verwendete Kalendergrenzen fehlen für mindestens einen Lauf.", "Actual calendar bounds are missing for at least one run.")
        }
        return old == new ? nil : tr("Die tatsächlich verwendeten Kalendergrenzen unterscheiden sich.", "The actual calendar bounds used differ.")
    }

    func coverageNotes(_ run: ControlledSearchRun, report: SearchReportSnapshot?) -> [String] {
        let earlierNote: String
        switch earlier.state {
        case "warnings": earlierNote = tr("Die frühere Suche hatte Warnungen. Ihre Abdeckung ist eingeschränkt.", "The earlier search had warnings. Its coverage is limited.")
        case "cancelled": earlierNote = tr("Die frühere Suche wurde abgebrochen.", "The earlier search was cancelled.")
        case "failed": earlierNote = tr("Die frühere Suche ist fehlgeschlagen.", "The earlier search failed.")
        default: earlierNote = tr("Die frühere Aufzeichnung enthält keinen Suchbericht. Ihre Abdeckung ist unbekannt.", "The earlier recording contains no search report. Its coverage is unknown.")
        }
        let currentNote: String
        switch run.state {
        case "cancelled": currentNote = tr("Die neue Suche wurde abgebrochen. Die Liste enthält nur bisher empfangene Treffer.", "The new search was cancelled. The list contains only hits received so far.")
        case "failed": currentNote = run.error ?? tr("Die neue Suche ist fehlgeschlagen.", "The new search failed.")
        default:
            currentNote = report?.coverage == "withinRequestedScope"
                ? tr("Die neue Suche wurde im angefragten Umfang beendet.", "The new search finished within the requested scope.")
                : tr("Die Abdeckung der neuen Suche ist eingeschränkt oder unbekannt. Einzelheiten stehen im Suchbericht.", "Coverage of the new search is limited or unknown. See the search report for details.")
        }
        return [earlierNote, currentNote]
    }
}

extension MainController {
    @objc func saveSearchRecording() {
        guard let window, window.attachedSheet == nil, !exportIsBusy else { return }
        let recording: Data
        do { recording = try searchControl.captureRecordingData() }
        catch {
            presentActionIssue(summary: (error as? SearchControlFailure)?.message ?? error.localizedDescription, detail: nil)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = tr("Favenio-Suchstand.json", "Favenio-Search-Recording.json")
        exportSavePanel = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.exportSavePanel = nil
            guard response == .OK, let url = panel.url else { return }
            let started = self.exportWriter.writeData(recording, to: url) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success: self.exportStatus = tr("Suchstand aufgezeichnet.", "Search state recorded.")
                case .failure(let error): self.exportStatus = tr("Aufzeichnung fehlgeschlagen. ", "Recording failed. ") + error.localizedDescription
                }
                self.refreshStatus()
            }
            if !started { self.presentActionIssue(summary: tr("Ein anderer Export läuft bereits.", "Another export is already in progress."), detail: nil) }
        }
    }

    @objc func openSearchRecording() {
        guard let window, window.attachedSheet == nil, activeSearchRun == nil, !searchControl.handoff.busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let runID = self.searchControl.run?.id
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let loaded = Result { try HandoffSourceState.read(url, limit: SearchControlWire.maximumRequestBytes, check: {}).1 }
                DispatchQueue.main.async {
                    guard let self, self.searchControl.run?.id == runID else { return }
                    do { try self.searchControl.openRecording(Self.decodeSearchRecording(loaded.get())) }
                    catch {
                        self.presentActionIssue(summary: (error as? SearchControlFailure)?.message ?? error.localizedDescription, detail: nil)
                    }
                }
            }
        }
    }

    static func decodeSearchRecording(_ data: Data?) throws -> SearchRecording {
        let invalid = SearchControlFailure(code: "invalidRequest", message: tr("Ungültige Suchaufzeichnung.", "Invalid search recording."))
        guard let data else { throw invalid }
        return try SearchRecording.decodeFile(data)
    }

    @objc func rerunSearchRecording() {
        guard let recording = searchControl.openedRecording, window?.attachedSheet == nil else { return }
        recordingComparisonWindow?.window.close()
        recordingComparisonWindow = nil
        setSearchRoots(recording.input.roots)
        searchField.stringValue = recording.input.pattern
        applyConfiguration(recording.input.options)
        let reference = recording.dateResolution == nil ? nil : recording.input.options.dateReferenceTime
        startSearchWithReference(reference, comparing: recording)
    }

    func finishRecordingComparison() {
        guard let comparison = recordingComparison, let run = searchControl.run, run.state != "running" else { return }
        recordingComparison = nil
        let report = searchReportController.snapshot
        let problem = run.state == "failed" ? tr("Für den Vergleich fehlt ein neuer Suchlauf mit auswertbaren Treffern.", "A new search run with evaluable hits is required for comparison.")
            : comparison.incompatibility(run.input, report: report)
        let window = RecordingComparisonWindow(comparison, run: run, report: report, problem: problem)
        window.onClose = { [weak self] in self?.recordingComparisonWindow = nil }
        recordingComparisonWindow = window
        #if !FAVENIO_SELFTEST
        window.window.makeKeyAndOrderFront(nil)
        #endif
    }
}

final class RecordingComparisonWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 780, height: 420),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    let summary: NSTextField
    let tabs: NSSegmentedControl
    let table = NSTableView()
    let newHits: [Hit]
    let earlierOnly: [Hit]
    var onClose: (() -> Void)?
    private var rows: [Hit] { tabs.selectedSegment == 1 ? earlierOnly : newHits }

    init(_ comparison: RecordingComparison, run: ControlledSearchRun, report: SearchReportSnapshot?, problem: String?) {
        let notes = comparison.coverageNotes(run, report: report)
        let dates = ISO8601DateFormatter()
        let earlierTime = dates.string(from: Date(timeIntervalSince1970: comparison.earlier.startedAt))
        let currentTime = dates.string(from: Date(timeIntervalSince1970: run.startedAt))
        let times = L10n.isGerman
            ? "Früher \(earlierTime) · Neu \(currentTime)"
            : "Earlier \(earlierTime) · New \(currentTime)"
        summary = NSTextField(wrappingLabelWithString: ([times] + notes + [problem
            ?? tr(
                "Dateien, die nur früher gefunden wurden, können weiterhin existieren.",
                "Files found only in the earlier run may still exist."
            )]).joined(separator: "\n"))
        newHits = problem == nil ? comparison.newHits : []
        earlierOnly = problem == nil ? comparison.earlierOnly : []
        let newCount = groupedNumber(newHits.count)
        let earlierCount = groupedNumber(earlierOnly.count)
        tabs = NSSegmentedControl(labels: [
            L10n.isGerman ? "Neu gefunden (\(newCount))" : "Newly found (\(newCount))",
            L10n.isGerman ? "Nur früher gefunden (\(earlierCount))" : "Earlier only (\(earlierCount))",
        ], trackingMode: .selectOne, target: nil, action: nil)
        super.init()
        window.title = tr("Suchläufe vergleichen", "Compare Search Runs")
        window.delegate = self
        window.minSize = NSSize(width: 580, height: 340)
        window.isReleasedWhenClosed = false
        summary.setAccessibilityIdentifier("recordingComparisonSummary")
        summary.lineBreakMode = .byWordWrapping
        let stack = NSStackView(views: [summary])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        window.contentView = stack
        summary.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        if problem == nil {
            tabs.selectedSegment = newHits.isEmpty && !earlierOnly.isEmpty ? 1 : 0
            tabs.target = self
            tabs.action = #selector(tabChanged)
            table.addTableColumn(NSTableColumn(identifier: .init("path")))
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            table.headerView = nil
            table.usesAlternatingRowBackgroundColors = true
            table.dataSource = self
            table.delegate = self
            let scroll = NSScrollView()
            scroll.documentView = table
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            stack.addArrangedSubview(tabs)
            stack.addArrangedSubview(scroll)
            scroll.widthAnchor.constraint(equalTo: summary.widthAnchor).isActive = true
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
            table.reloadData()
        }
        window.center()
    }

    @objc private func tabChanged() { table.reloadData() }
    func windowWillClose(_ notification: Notification) { onClose?() }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let path = rows[row].path
        let label = NSTextField(labelWithString: path)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = path
        return label
    }
}
