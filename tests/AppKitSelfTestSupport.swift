import AppKit

#if FAVENIO_SELFTEST
private var testPreferences: UserDefaults?

var favenioPreferences: UserDefaults {
    guard let testPreferences else { preconditionFailure("Selbsttest ohne Einstellungsdomäne") }
    return testPreferences
}

func runWithIsolatedPreferences(
    bundleIdentifierPrefix: String, filterKey: String, success: String?, run: () -> Int32
) -> Int32 {
    let prefix = bundleIdentifierPrefix + "."
    guard let bundleIdentifier = Bundle.main.bundleIdentifier, bundleIdentifier.hasPrefix(prefix),
          UUID(uuidString: String(bundleIdentifier.dropFirst(prefix.count))) != nil else {
        print("SELFTEST FEHLER: unerwartete Bundle-ID")
        return 2
    }
    let suite = bundleIdentifier + "." + UUID().uuidString
    guard let settings = UserDefaults(suiteName: suite) else {
        print("SELFTEST FEHLER: Einstellungsdomäne fehlt")
        return 2
    }

    // Die App-Standarddomäne simuliert persönliche Einstellungen. Auch
    // AppKit selbst sieht hier nur die separate Identität des Test-Bundles.
    let standard = UserDefaults.standard
    let original = standard.persistentDomain(forName: bundleIdentifier)
    let seeded: [String: Any] = [
        filterKey: true,
        "finderColumn.finderTags": false,
        "finderColumn.finderComment": true,
        "NSTableView Columns Favenio.hits.columns": ["path", "name"],
        "NSTableView Columns v3 Favenio.hits.columns": ["name": 321],
        "resultView.thumbnails": true,
        "contentPreview.enabled": false,
    ]
    standard.setPersistentDomain(seeded, forName: bundleIdentifier)
    testPreferences = settings
    let status = run()
    testPreferences = nil
    settings.removePersistentDomain(forName: suite)
    _ = settings.synchronize()
    let after = standard.persistentDomain(forName: bundleIdentifier) ?? [:]
    if let original { standard.setPersistentDomain(original, forName: bundleIdentifier) }
    else { standard.removePersistentDomain(forName: bundleIdentifier) }
    _ = standard.synchronize()
    guard status == 0 || status == 1,
          NSDictionary(dictionary: after.filter { seeded.keys.contains($0.key) }).isEqual(to: seeded),
          settings.persistentDomain(forName: suite) == nil else {
        print("SELFTEST FEHLER: Einstellungsisolation oder Aufräumen fehlgeschlagen")
        return 2
    }
    print("SELFTEST ISOLATION OK")
    if status == 0, let success { print("SELFTEST OK — \(success)") }
    return status
}

#endif

/// Läuft in beiden Bundle-Selbsttests an den echten Controller-Feldern,
/// ohne Fenster zu öffnen oder einen Suchprozess zu starten.
func pixelFieldSelfTest(_ fields: [NSTextField], validate: () -> Bool) -> String? {
    for (inputs, valid) in [(["", "", "", ""], true),
                            (["1.000 px", "1000", "", ""], true),
                            (["-1", "", "", ""], false),
                            (["10.5", "", "", ""], false),
                            ([String(Int.max) + "0", "", "", ""], false),
                            (["1001", "1000", "", ""], false),
                            (["", "", "2", "1"], false),
                            (["", "", "1", "2"], true)] {
        for (field, input) in zip(fields, inputs) { field.stringValue = input }
        guard validate() == valid else { return "Maßvalidierung falsch: \(inputs)" }
        guard valid ? fields.allSatisfy({ $0.toolTip == nil })
                    : fields.contains(where: { $0.toolTip != nil && $0.textColor == .systemRed })
        else { return "Maßfelder markieren Fehler nicht korrekt: \(inputs)" }
    }
    for field in fields { field.stringValue = "" }
    _ = validate()
    return nil
}

func filterDisclosureSelfTest(_ filters: FilterDisclosure) -> String? {
    guard !filters.isExpanded, !filters.extraViews.isEmpty,
          filters.extraViews.allSatisfy({ $0.isHidden }) else {
        return "Weitere Filter sind beim Start nicht zugeklappt"
    }
    filters.toggle(nil)
    guard filters.isExpanded, filters.extraViews.allSatisfy({ !$0.isHidden }),
          filters.disclosureButton.state == .on,
          favenioPreferences.bool(forKey: filters.defaultsKey) else {
        return "Aufklapp-Schalter zeigt die Filter nicht"
    }
    filters.toggle(nil)
    // Nur Return startet eine Suche aus einem Maßfeld. Mit der Voreinstellung
    // schickt ein NSTextField seine Action auch beim bloßen Fokusverlust —
    // und beim Zuklappen, weil das versteckte Feld den Fokus abgibt.
    guard filters.pixelFields.allSatisfy({
        ($0.cell as? NSTextFieldCell)?.sendsActionOnEndEditing == false }) else {
        return "Maßfelder suchen schon beim Fokusverlust"
    }
    filters.filterView.exclusions = ["node_modules"]
    filters.filterView.rawFacts = ["min-size": "1 MiB"]
    filters.pixelFields[0].stringValue = "100"
    filters.pixelFields[1].stringValue = " "
    filters.refreshTitle()
    guard filters.titleButton.title.contains(tr("3 aktiv", "3 active")) else {
        return "Zugeklappter Schalter nennt aktive Filter nicht"
    }
    guard !filters.activeFilters.isHidden,
          let pair = filters.activeFilters.arrangedSubviews.first as? NSStackView,
          let remove = pair.arrangedSubviews.last as? NSButton else {
        return "Direkt sichtbare Filter fehlen"
    }
    remove.performClick(nil)
    guard filters.pixelFields[0].stringValue.isEmpty,
          filters.filterView.exclusions == ["node_modules"],
          filters.filterView.rawFacts["min-size"] == "1 MiB" else {
        return "Entfernen einer Bildgrenze verändert andere Bedingungen"
    }
    filters.filterView.pdfOCR = true
    filters.filterView.showsOCR = false
    filters.refreshTitle()
    guard filters.activeCount == 2, filters.filterView.pdfOCRCheckbox.isHidden else {
        return "Unwirksame OCR wird als aktiv dargestellt"
    }
    filters.filterView.showsOCR = true
    filters.refreshTitle()
    guard filters.activeCount == 3, !filters.filterView.pdfOCRCheckbox.isHidden else {
        return "Die gewählte OCR-Option geht beim Moduswechsel verloren"
    }
    filters.filterView.pdfOCR = false
    filters.filterView.showsOCR = false
    filters.refreshTitle()
    return nil
}

func resultFilterListSelfTest(_ owner: HitListController, terminate: () -> Void) -> String? {
    func wait(_ condition: () -> Bool) -> Bool {
        let until = ProcessInfo.processInfo.systemUptime + 8
        while !condition(), ProcessInfo.processInfo.systemUptime < until {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        return condition()
    }
    defer { owner.resultFilter.stopForTermination() }
    let first = Hit(path: "/missing/keep-a.txt", kind: "file", line: 7, size: 8,
        filesystemPath: "/missing/keep-a.txt", archiveMembers: [], isDirectory: false)
    let other = Hit(path: "/missing/other.txt", kind: "file", line: nil, size: nil,
        filesystemPath: "/missing/other.txt", archiveMembers: [], isDirectory: false)
    owner.replaceFilteredHits([first, other], keepingSelection: [first.identity])
    let filter = owner.resultFilter
    filter.criteria.applyJSON(CriteriaNode(field: "name", value: "keep-").json)
    filter.apply()
    guard wait({ !filter.isFiltering }), owner.hits == [first],
          owner.selectedHitIdentities() == [first.identity], filter.sourceCount == 2 else {
        return "Ansichtsfilter verliert Quellmenge, Belege oder Auswahl"
    }
    let incoming = Hit(path: "/missing/keep-stream.txt", kind: "file", line: 9, size: 10,
        filesystemPath: "/missing/keep-stream.txt", archiveMembers: [], isDirectory: false)
    owner.pending = [incoming]
    owner.flushResultFilterPending()
    guard wait({ !filter.isFiltering }), owner.hits.count == 2, filter.sourceCount == 3,
          owner.selectedHitIdentities() == [first.identity] else { return "Filter-Nachschub verändert Auswahl oder Quelle" }
    filter.pathSearch.stringValue = "a.txt"
    filter.applyPath()
    guard wait({ !filter.isFiltering }), owner.hits == [first], filter.sourceCount == 3 else {
        return "Pfadfeld und Regeln werden nicht gemeinsam angewendet"
    }
    filter.pathSearch.stringValue = "stream"
    filter.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    let saved = PreviousSearchSnapshot(query: SearchActionQuery(pattern: "txt", roots: ["/missing"],
                                      configuration: SearchConfiguration()), owner: owner)
    filter.clearForSearch()
    filter.restore(saved)
    guard filter.pathSearch.stringValue == "a.txt", filter.sourceCount == 3,
          owner.hits == [first], filter.criteria.queryJSON != nil else {
        return "Zurück zeigt die neue Eingabe am alten Filterergebnis"
    }
    filter.pathSearch.stringValue = ""
    filter.applyPath()
    guard wait({ !filter.isFiltering }), owner.hits.count == 2, filter.criteria.queryJSON != nil else {
        return "Das Leeren des Pfadfelds löscht die übrigen Regeln"
    }
    filter.reset()
    guard owner.hits.count == 3, !filter.isActive, owner.selectedHitIdentities() == [first.identity] else {
        return "Filterreset verliert Originaltreffer oder Auswahl"
    }
    filter.clearForSearch()
    let name = String(repeating: "a", count: 100) + "X.txt"
    let slow = Hit(path: "/missing/" + name, kind: "file", line: nil, size: 0,
        filesystemPath: "/missing/" + name, archiveMembers: [], isDirectory: false)
    owner.replaceFilteredHits([slow], keepingSelection: [])
    filter.criteria.applyJSON(CriteriaNode(field: "name", matchOperator: "regex", value: "(a+)+$").json)
    filter.apply()
    guard wait({ filter.runningProcessIdentifier != nil }), let pid = filter.runningProcessIdentifier else {
        return "Filter-Lifecycle-Gegenprobe startet keinen eigenen Prozess"
    }
    terminate()
    guard wait({ kill(pid, 0) != 0 }), !filter.isFiltering else { return "App-Ende lässt Filterprozess zurück" }
    return nil
}

func resultGroupingListSelfTest(_ owner: HitListController) -> String? {
    let a = Hit(path: "/missing/a/keep-first.txt", kind: "file", line: 7, size: 8,
        filesystemPath: "/missing/a/keep-first.txt", archiveMembers: [], isDirectory: false)
    let b = Hit(path: "/missing/b/other.md", kind: "file", line: nil, size: 9,
        filesystemPath: "/missing/b/other.md", archiveMembers: [], isDirectory: false)
    let c = Hit(path: "/missing/a/keep-last.txt", kind: "file", line: 11, size: 10,
        filesystemPath: "/missing/a/keep-last.txt", archiveMembers: [], isDirectory: false)
    let source = [a, b, c]
    owner.replaceFilteredHits(source, keepingSelection: [a.identity, b.identity])
    let groups = owner.resultGrouping
    defer {
        owner.resultFilter.stopForTermination()
        groups.setMode(.none)
        owner.resultFilter.clearForSearch()
        owner.replaceFilteredHits([], keepingSelection: [])
    }
    groups.setMode(.folder)
    guard owner.resultTableRowCount == 5, owner.selectedHitIdentities() == [a.identity, b.identity],
          owner.actionRows().count == 2 else { return "Ordnergruppen verlieren Auswahl oder Trefferabbildung" }
    guard let header = (0..<owner.resultTableRowCount).first(where: { groups.projection.group(at: $0) != nil }) else {
        return "Gruppenüberschrift fehlt"
    }
    owner.contextRow = header
    guard owner.actionRows().isEmpty, owner.hitCell(owner.tableView,
        column: owner.tableView.tableColumns[0], row: header) == nil else { return "Gruppenüberschrift wird als Datei behandelt" }
    owner.contextRow = -1
    groups.collapseAll()
    guard owner.hits.count == 3, groups.projection.displayedHitCount == 0,
          owner.selectedHitIdentities().isEmpty, owner.resultTableRowCount == 2 else {
        return "Einklappen verliert Treffer oder behält unsichtbare Auswahl"
    }
    let incoming = Hit(path: "/missing/a/keep-stream.txt", kind: "file", line: 13, size: 12,
        filesystemPath: "/missing/a/keep-stream.txt", archiveMembers: [], isDirectory: false)
    owner.appendFilteredHits([incoming], keepingSelection: [])
    guard owner.hits.count == 4, groups.projection.displayedHitCount == 0,
          let row = owner.revealTableRow(for: a.identity), owner.hitIndex(forTableRow: row).map({ owner.hits[$0].identity }) == a.identity else {
        return "Nachschub oder ausdrückliches Aufklappen verliert Gruppenidentität"
    }
    owner.tableView.selectRowIndexes([row], byExtendingSelection: false)
    groups.setMode(.fileExtension)
    guard owner.selectedHitIdentities() == [a.identity] else { return "Gruppierungswechsel wählt eine andere Datei" }
    groups.collapseAll()
    owner.resultFilter.criteria.applyJSON(CriteriaNode(field: "name", value: "keep-").json)
    owner.resultFilter.apply()
    let until = ProcessInfo.processInfo.systemUptime + 8
    while owner.resultFilter.isFiltering && ProcessInfo.processInfo.systemUptime < until {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    guard !owner.resultFilter.isFiltering, owner.resultFilter.errorMessage == nil,
          owner.hits.count == 3, owner.resultFilter.sourceCount == 4,
          groups.projection.displayedHitCount == 0 else { return "Ansichtsfilter und Klappzustand verlieren Quellmenge oder Darstellung" }
    owner.resultFilter.reset()
    groups.expandAll()
    guard owner.hits.count == 4, groups.projection.displayedHitCount == 4 else {
        return "Filterreset/Aufklappen verliert Originaltreffer"
    }
    groups.collapseAll()
    owner.resultFilter.clearForSearch()
    owner.replaceFilteredHits(source, keepingSelection: [])
    guard groups.projection.displayedHitCount == 3 else { return "Neue Suche behält alte eingeklappte Gruppen" }
    let archived = Hit(path: "/missing/outer!/source.zip!/folder!/a.txt", kind: "member", line: nil, size: 1,
        filesystemPath: "/missing/outer!/source.zip", archiveMembers: ["folder!/a.txt"], isDirectory: false)
    owner.replaceFilteredHits([a, archived], keepingSelection: [a.identity, archived.identity])
    let menu = NSMenu()
    let chain = menu.addItem(withTitle: tr("Archivkette anzeigen…", "Show Archive Chain…"), action: #selector(HitListController.ctxArchiveChain), keyEquivalent: "")
    chain.target = owner
    menu.update()
    guard !chain.isEnabled else { return "Menüautomatik aktiviert Archivkette für mehrere Treffer" }
    owner.tableView.selectRowIndexes(owner.tableRows(for: [archived.identity]), byExtendingSelection: false)
    menu.update()
    guard chain.isEnabled,
          sourceArchiveURLs(for: [a, archived, archived]).map({ $0.path }) == [archived.filesystemPath],
          archiveChainText(for: archived).contains(tr("Treffer: folder!/a.txt", "Hit: folder!/a.txt")) else {
        return "Archivketten-Menü oder Quellarchiv verwendet falsche Identität"
    }
    if let scroll = owner.tableView.enclosingScrollView {
        // Die kompakte Standardsicht kann ohne Seitenlaufleiste auskommen.
        // Für die Scrollprüfung braucht die Testtabelle horizontalen Überlauf.
        let pathColumn = owner.tableView.tableColumn(withIdentifier: .init("path"))
        let oldWidth = pathColumn?.width
        if let oldWidth { pathColumn?.width = oldWidth + 400 }
        defer {
            if let oldWidth { pathColumn?.width = oldWidth }
        }
        let long = String(repeating: "long-", count: 100)
        let layoutHits = (0..<20).map { index in
            Hit(path: "/missing/group-\(index)-\(long)/a.txt", kind: "file", line: nil, size: 1,
                filesystemPath: "/missing/group-\(index)-\(long)/a.txt", archiveMembers: [], isDirectory: false)
        }
        owner.replaceFilteredHits(layoutHits, keepingSelection: [])
        groups.setMode(.folder)
        owner.window?.contentView?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        guard let row = owner.tableView.rowView(atRow: 0, makeIfNecessary: true),
              let header = descendants(row).first(where: { $0 is ResultGroupHeaderView }),
              let count = descendants(header).compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue == tr("1 Treffer", "1 match") }),
              let scroller = scroll.verticalScroller else { return "Native Gruppen-Geometrie fehlt" }
        func headerFits() -> Bool {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
            header.layoutSubtreeIfNeeded()
            let frame = count.convert(count.bounds, to: owner.tableView)
            let right = min(owner.tableView.visibleRect.maxX, scroller.convert(scroller.bounds, to: owner.tableView).minX)
            return frame.minX >= owner.tableView.visibleRect.minX && abs(frame.maxX - right) < 1
        }
        guard headerFits() else {
            return "Gruppentrefferzahl liegt außerhalb des freien nativen Tabellenbereichs"
        }
        scroll.contentView.scroll(to: NSPoint(x: 100, y: scroll.contentView.bounds.minY))
        guard scroll.contentView.bounds.minX == 100, headerFits() else {
            return "Native Gruppenzeile verliert ihre Ausrichtung nach Scrollen und Ereignisschleife"
        }
        print("RESULT GROUP HEADER OK: native window, scroller, scroll and count geometry")
    }
    return nil
}

func finderColumnsSelfTest(_ owner: HitListController) -> String? {
    guard let menu = owner.tableView.headerView?.menu else { return "Finder-Spaltenmenü fehlt" }
    let callback = owner.onFinderColumnsShown
    var captured = 0
    owner.onFinderColumnsShown = { captured += 1 }
    defer { owner.onFinderColumnsShown = callback }
    for key in ["finderTags", "finderComment"] {
        guard let column = owner.tableView.tableColumn(withIdentifier: .init(key)),
              let index = menu.items.firstIndex(where: { $0.representedObject as? String == key }),
              menu.items[index].isEnabled else { return "Finder-Spalteneintrag fehlt: " + key }
        let hidden = column.isHidden
        menu.performActionForItem(at: index)
        guard column.isHidden != hidden, menu.items[index].state == (hidden ? .on : .off)
        else { return "Native Menüaktion schaltet Finder-Spalte nicht um: " + key }
        menu.performActionForItem(at: index)
        guard column.isHidden == hidden, menu.items[index].state == (hidden ? .off : .on)
        else { return "Zweite Menüaktion stellt Finder-Spalte nicht wieder her: " + key }
    }
    guard captured == 2 else { return "Finder-Spalten aktivieren die Erfassung nicht genau beim Einblenden" }
    print("FINDER COLUMNS OK: native NSMenu actions, checkmarks, visibility, capture callback")
    return nil
}

func resultColumnsSelfTest(_ owner: HitListController, compact: Bool) -> String? {
    let table = owner.tableView
    let preference = compact ? "quick.hitColumns." : "main.hitColumns."
    let modes = SearchTextMode.allCases
    let saved = modes.map { favenioPreferences.object(forKey: preference + $0.rawValue) }
    defer {
        for (index, mode) in modes.enumerated() {
            if let value = saved[index] { favenioPreferences.set(value, forKey: preference + mode.rawValue) }
            else { favenioPreferences.removeObject(forKey: preference + mode.rawValue) }
        }
        owner.updateSearchColumns(mode: .name)
    }
    func shown() -> [String] {
        table.tableColumns.filter { !$0.isHidden }.map { $0.identifier.rawValue }
    }
    func standardColumns() -> [String] {
        shown().filter { $0 != "finderTags" && $0 != "finderComment" }
    }
    func toggle(_ key: String) -> Bool {
        guard let menu = table.headerView?.menu,
              let index = menu.items.firstIndex(where: { $0.representedObject as? String == key }),
              menu.items[index].isEnabled else { return false }
        let wasVisible = shown().contains(key)
        menu.performActionForItem(at: index)
        return shown().contains(key) != wasVisible && menu.items[index].state == (wasVisible ? .off : .on)
    }
    owner.updateSearchColumns(mode: .name)
    guard standardColumns() == ["name", "path", "size", "modified"] else {
        return "Standardspalten der Namenssuche falsch: " + standardColumns().joined(separator: ", ")
    }
    owner.updateSearchColumns(mode: .name, hasDimensions: true)
    guard standardColumns().last == "dims" else { return "Maßsuche zeigt keine Maße" }
    owner.updateSearchColumns(mode: .content)
    guard standardColumns() == ["name", "line", "snippet", "path"], toggle("size"), let name = table.tableColumn(withIdentifier: .init("name"))
    else { return "Inhaltsspalten oder native Spaltenmenüs fehlen" }
    name.width = 219
    table.moveColumn(table.column(withIdentifier: .init("path")), toColumn: 1)
    let adjusted = shown()
    guard adjusted.prefix(2).elementsEqual(["name", "path"])
    else { return "Native Spaltenreihenfolge wurde nicht übernommen" }
    owner.updateSearchColumns(mode: .metadata)
    guard standardColumns() == ["name", "metadataField", "metadataValue", "path"] else { return "Metadatenspalten fehlen" }
    owner.updateSearchColumns(mode: .document)
    guard standardColumns() == ["name", "line", "snippet", "path"] else { return "Dokumenttextspalten fehlen" }
    owner.updateSearchColumns(mode: .content)
    guard shown() == adjusted, name.width == 219, favenioPreferences.dictionary(forKey: preference + "content") != nil
    else { return "Spaltenbreite, Reihenfolge oder Sichtbarkeit überleben Moduswechsel nicht" }
    let path = "/missing/sommerreise-fiona-mit-der-bahn-durch-die-alpen-2026.jpg"
    var hit = Hit(path: path, kind: "file", line: 42, size: 2,
                  filesystemPath: path, archiveMembers: [], isDirectory: false)
    let snippet = ContentSnippet(line: 42, text: "hier steht der Treffer", label: "Treffer",
                                 termIndex: nil, criterionID: nil, binding: "exact",
                                 range: NSRange(location: 15, length: 7), prefixTruncated: true,
                                 suffixTruncated: false, matchTruncated: false, excerptSHA256: "", query: nil)
    hit.contentPreview = ContentPreview(status: "ready", sourceGeneration: nil, encoding: nil,
                                       snippets: [snippet], omitted: 0)
    owner.replaceFilteredHits([hit], keepingSelection: [])
    defer { owner.replaceFilteredHits([], keepingSelection: []) }
    guard let column = table.tableColumn(withIdentifier: .init("snippet")),
          let cell = owner.hitCell(table, column: column, row: 0),
          let nameCell = owner.hitCell(table, column: name, row: 0)
    else { return "Native Zellen für Name und Ausschnitt fehlen" }
    owner.renderResultColumn(column, cell: cell, hit: hit) { _ in "" }
    owner.renderResultColumn(name, cell: nameCell, hit: hit) { _ in "" }
    let display = cell.textField?.attributedStringValue
    guard display?.string == "…hier steht der Treffer",
          display?.attribute(.underlineStyle, at: 16, effectiveRange: nil) != nil,
          display?.attribute(.underlineStyle, at: 3, effectiveRange: nil) == nil,
          nameCell.imageView?.image != nil
    else { return "Dateisymbol oder gebundene Hervorhebung fehlt in nativer Zelle" }
    // Dieselbe Zelle zuerst ohne, dann mit Hervorhebung messen. AppKit
    // kann trotz unverändertem lineBreakMode am Feld zwei Zeilen anfordern.
    let narrow = NSRect(x: 0, y: 0, width: 175, height: 100)
    guard let plain = nameCell.textField?.cell, plain.cellSize.width > narrow.width else {
        return "Testname passt unerwartet in die schmale Spalte"
    }
    let singleHeight = plain.cellSize.height
    guard plain.cellSize(forBounds: narrow).height == singleHeight else {
        return "Unmarkierter Dateiname bricht in der schmalen Spalte um"
    }
    owner.updateSearchColumns(mode: .name, query: "Fiona", configuration: SearchConfiguration())
    func checkName(_ cell: NSTableCellView) -> Bool {
        owner.renderResultColumn(name, cell: cell, hit: hit) { _ in "" }
        guard let label = cell.textField, let textCell = label.cell,
              label.accessibilityValue() == hit.displayName,
              textCell.cellSize(forBounds: narrow).height == singleHeight else { return false }
        let value = label.attributedStringValue
        let match = (value.string as NSString).range(of: "fiona")
        guard match.location != NSNotFound,
              value.attribute(.underlineStyle, at: match.location, effectiveRange: nil) != nil,
              let style = value.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        else { return false }
        return style.lineBreakMode == .byTruncatingMiddle
    }
    guard checkName(nameCell) else { return "Markierter Dateiname wird nicht einzeilig in der Mitte gekürzt" }
    let splitPath = "/missing/bild\r\nfiona\u{2028}2026.jpg"
    let split = Hit(path: splitPath, kind: "file", line: nil, size: 2,
                    filesystemPath: splitPath, archiveMembers: [], isDirectory: false)
    owner.renderResultColumn(name, cell: nameCell, hit: split) { _ in "" }
    guard let splitLabel = nameCell.textField, splitLabel.stringValue == "bild↵↵fiona↵2026.jpg",
          splitLabel.toolTip == split.displayName,
          splitLabel.attributedStringValue.attribute(.underlineStyle, at: 6, effectiveRange: nil) != nil
    else { return "Umbruch im Dateinamen verschiebt die Hervorhebung" }
    let originalHeight = table.rowHeight
    let originalWidth = name.width
    let moreItem = owner.makeNameAndPathMenuItem()
    guard let menu = table.headerView?.menu,
          let index = menu.items.firstIndex(where: { $0.action == moreItem.action }),
          moreItem.state == .off, shown().contains("path")
    else { return "Menüschalter für zweizeilige Ansicht fehlt" }
    menu.performActionForItem(at: index)
    guard moreItem.state == .on, !shown().contains("path"), table.rowHeight > originalHeight,
          name.width > originalWidth, let combined = owner.hitCell(table, column: name, row: 0)
    else { return "Zweizeilige Ansicht oder Haken im Mehr-Menü fehlen" }
    guard checkName(combined) else { return "Markierter Dateiname verdrängt die separate Pfadzeile" }
    // Außerhalb der Tabelle fehlen die Vorgaben für die Zellgröße. Sonst
    // richtet AppKit die Unteransichten an der ungekürzten Textbreite aus.
    combined.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        combined.widthAnchor.constraint(equalToConstant: name.width),
        combined.heightAnchor.constraint(equalToConstant: table.rowHeight),
    ])
    combined.setFrameSize(NSSize(width: name.width, height: table.rowHeight))
    combined.layoutSubtreeIfNeeded()
    guard let main = combined.textField,
          let folder = combined.subviews.compactMap({ $0 as? NSTextField }).first(where: { $0 !== main }),
          !folder.stringValue.isEmpty, folder.toolTip == hit.folderPath,
          !main.frame.intersects(folder.frame), combined.bounds.contains(folder.frame)
    else { return "Name und Pfad liegen nicht in zwei getrennten nativen Zeilen" }
    let restored = HitListController()
    restored.configureResultColumns(compact: compact)
    guard restored.makeNameAndPathMenuItem().state == .on,
          restored.tableView.tableColumn(withIdentifier: .init("path"))?.isHidden == true
    else { return "Neues Trefferfenster übernimmt die zweizeilige Einstellung nicht" }
    menu.performActionForItem(at: index)
    guard moreItem.state == .off, table.rowHeight == originalHeight, name.width == originalWidth,
          shown().contains("path")
    else { return "Einzeilige Ansicht stellt ursprüngliche Spaltenbreite oder Pfadspalte nicht wieder her" }
    print("RESULT COLUMNS OK: modes, pixel sizes, native menu, persisted width/order/visibility and two-line names")
    return nil
}

func ungroupedStreamSelfTest(_ owner: HitListController) -> String? {
    let first = Hit(path: "/missing/first.txt", kind: "file", line: nil, size: 2,
        filesystemPath: "/missing/first.txt", archiveMembers: [], isDirectory: false)
    let fresh = Hit(path: "/missing/fresh.txt", kind: "file", line: nil, size: 1,
        filesystemPath: "/missing/fresh.txt", archiveMembers: [], isDirectory: false)
    owner.replaceFilteredHits([first], keepingSelection: [first.identity])
    let previousReload = owner.tableView.onReload
    var reloads = 0
    owner.tableView.onReload = { reloads += 1; previousReload?() }
    defer {
        owner.tableView.onReload = previousReload
        owner.replaceFilteredHits([], keepingSelection: [])
    }
    owner.pending = [fresh]
    owner.flushResultFilterPending()
    guard owner.pending.isEmpty, owner.tableView.numberOfRows == 2, owner.hits == [first, fresh],
          owner.selectedHitIdentities() == [first.identity], reloads == 0 else {
        return "Ungruppierter Nachschub lädt die ganze Tabelle oder verschiebt die Auswahl"
    }
    print("RESULT APPEND OK: native table rows and selection without reload")
    return nil
}

func contentPreviewDisclosureSelfTest(_ controller: HitListController) -> String? {
    let view = controller.contentPreviewView
    let arguments = ["-u", "core", "--json", "--", "needle", "/fixture"]
    let withPreview = ["-u", "core", "--json", "--content-preview", "--", "needle", "/fixture"]
    guard view.enabled, !view.body.isHidden,
          controller.contentPreviewArguments(arguments) == withPreview else {
        return "Fundstellenvorschau ist beim ersten Start nicht aktiv"
    }
    view.toggle.performClick(nil)
    let disabled = ContentPreviewView()
    guard !view.enabled, view.body.isHidden, !disabled.enabled, disabled.body.isHidden,
          controller.contentPreviewArguments(arguments) == arguments else {
        return "Fundstellenvorschau bleibt nach dem Ausschalten nicht deaktiviert"
    }
    view.toggle.performClick(nil)
    let enabled = ContentPreviewView()
    guard view.enabled, !view.body.isHidden, enabled.enabled, !enabled.body.isHidden,
          controller.contentPreviewArguments(arguments) == withPreview else {
        return "Fundstellenvorschau bleibt nach dem Einschalten nicht aktiv"
    }
    return nil
}

func staleHitRowSelfTest(_ owner: HitListController,
                         cellAt: (NSTableColumn, Int) -> NSView?) -> String? {
    let urls = [URL(fileURLWithPath: "/fixture/first.txt"), URL(fileURLWithPath: "/fixture/second.txt")]
    owner.hits = urls.map {
        Hit(path: $0.path, kind: "file", line: nil, size: nil,
            filesystemPath: $0.path, archiveMembers: [], isDirectory: false)
    }
    owner.tableView.reloadData()
    let column = NSTableColumn(identifier: .init("name"))
    guard (cellAt(column, 1) as? NSTableCellView)?.textField?.stringValue == "second.txt" else {
        return "Tabellendelegat liefert keine Zelle für den vorhandenen Treffer"
    }
    owner.hits.removeLast()
    guard owner.tableView.numberOfRows == 2,
          cellAt(column, 1) == nil, cellAt(column, -1) == nil,
          (cellAt(column, 0) as? NSTableCellView)?.textField?.stringValue == "first.txt" else {
        return "Tabellendelegat verwechselt veraltete Zeilen mit vorhandenen Treffern"
    }
    owner.previewURLs = urls
    guard owner.numberOfPreviewItems(in: nil) == 2,
          owner.previewPanel(nil, previewItemAt: 1) as? URL == urls[1] else {
        return "Vorschau-Datenquelle liefert den vorhandenen Eintrag nicht"
    }
    owner.previewURLs.removeLast()
    guard owner.numberOfPreviewItems(in: nil) == 1,
          owner.previewPanel(nil, previewItemAt: 1) == nil,
          owner.previewPanel(nil, previewItemAt: -1) == nil,
          owner.previewPanel(nil, previewItemAt: 0) as? URL == urls[0] else {
        return "Vorschau-Datenquelle verwechselt veraltete Indizes mit vorhandenen Einträgen"
    }
    owner.previewURLs = []
    guard owner.previewPanel(nil, previewItemAt: 0) == nil else {
        return "Leere Vorschau liefert einen Eintrag"
    }
    return nil
}

#if FAVENIO_SELFTEST
/// Getrennte App-Bundles und echte AppKit-Geometrie. Die Demo liest nur einen
/// neu angelegten Testordner und bringt das Fenster nie in den Vordergrund.
func inspectSearchLayout(_ owner: HitListController, field: NSSearchField,
                         mode: SearchTargetControl, archives: NSButton,
                         filters: FilterDisclosure, output: URL,
                         openScopeMenu: (@escaping (NSMenu) -> Void) -> Void,
                         search: (String) -> Void, complete: () -> Bool) -> Int32 {
    guard let window = owner.window, let content = window.contentView else { return 1 }
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let root = base.appendingPathComponent(tr("Beispiele", "Examples"))
    defer { window.orderOut(nil); try? FileManager.default.removeItem(at: base) }
    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let example = tr("Rechnung", "Invoice")
        for (index, folder) in [tr("Buchhaltung", "Accounting"), tr("Kunden", "Clients"), tr("Projekte", "Projects")].enumerated() {
            let directory = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for number in 1...4 {
                let suffix = number == 3 ? tr("-Bahnreise-durch-die-Schweizer-Alpen-2026",
                                              "-Rail-journey-through-the-Swiss-Alps-2026") : ""
                let name = String(format: "%@-%02d%@.txt", example, index * 4 + number, suffix)
                try "\(example) \(index + 1)-\(number)\n".write(to: directory.appendingPathComponent(name),
                    atomically: true, encoding: .utf8)
            }
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        func render(_ name: String) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
            content.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            for item in [mode as NSView, archives, field, owner.tableView.enclosingScrollView!]
                where item.isHiddenOrHasHiddenAncestor || item.frame.width < 18 || item.frame.height < 12 ||
                      !content.bounds.insetBy(dx: -1, dy: -1).contains(item.convert(item.bounds, to: content)) {
                throw NSError(domain: "Layout", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(name): \(item) \(item.convert(item.bounds, to: content)) in \(content.bounds)"])
            }
            guard mode.accessibilityIdentifier() == "searchTextMode", mode.segmentCount == 4,
                  archives.accessibilityRole() == .checkBox, archives.accessibilityLabel() == archives.title,
                  archives.accessibilityIdentifier() == "searchArchives" else {
                throw NSError(domain: "Accessibility", code: 2)
            }
            guard let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
                throw CocoaError(.fileReadUnknown)
            }
            guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor.windowBackgroundColor.setFill()
            content.bounds.fill()
            content.displayIgnoringOpacity(content.bounds, in: context)
            NSGraphicsContext.restoreGraphicsState()
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
            print("LAYOUT OK \(name) \(content.bounds.size) list \(owner.tableView.enclosingScrollView!.frame.size)")
        }
        // AppKit registriert seine Bedienungshilfen erst beim Abschluss
        // des Starts. Testfenster dürfen dabei nie in den Vordergrund.
        guard NSApp.setActivationPolicy(.prohibited) else {
            print("LAYOUT FEHLER: Aktivierung nicht gesperrt"); return 1
        }
        NSApp.finishLaunching()
        window.orderBack(nil)
        func waitForSearch(_ expected: Int) throws {
            let end = Date(timeIntervalSinceNow: 12)
            while !complete() && Date() < end { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
            guard owner.hits.count == expected, complete() else {
                throw NSError(domain: "Search", code: 3, userInfo: [NSLocalizedDescriptionKey:
                    "Modus \(mode.selectedSegment), Archive \(archives.state.rawValue): \(owner.hits.count) statt \(expected) Treffer"])
            }
        }
        // Live-Prüfung nur bei bestehender Freigabe. Die isolierten Bundles
        // lösen keinen Dialog aus und protokollieren keine echten Pfade.
        if ProcessInfo.processInfo.environment["FAVENIO_TEST_LIVE_FINDER"] == "1" {
            let permission = finderAutomationPermission()
            if permission == noErr {
                var response: FinderScopeOutcome?
                finderWindowFoldersAsync { response = $0 }
                let timeout = Date(timeIntervalSinceNow: 8)
                while response == nil && Date() < timeout {
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
                }
                guard let response else { print("FINDER TIMEOUT"); return 1 }
                print("FINDER LIVE", response.statusName, response.folders.count)
                guard ["folders", "no-window"].contains(response.statusName) else { return 1 }
                if let path = response.folders.first {
                    for attempt in 1...2 {
                        var menu: NSMenu?
                        openScopeMenu { menu = $0 }
                        let end = Date(timeIntervalSinceNow: 8)
                        while menu?.items.first?.representedObject as? String == nil && Date() < end {
                            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
                        }
                        guard let first = menu?.items.first, first.isEnabled,
                              let actual = first.representedObject as? String,
                              actual.utf8.elementsEqual(path.utf8) else {
                            print("FINDER FEHLER: Erstes Menüelement, Versuch", attempt)
                            return 1
                        }
                    }
                    print("FINDER MENU OK: frontmost folder on first and second opening without activation")
                }
            } else {
                print("FINDER SKIP", permission)
            }
        }
        try render("empty")
        field.stringValue = example
        search(root.path)
        try waitForSearch(12)
        let paths = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        guard owner.folderComparison.testComparison(paths.prefix(2).map(\.path)) else {
            print("LAYOUT FEHLER: Ordnervergleich"); return 1
        }
        try render("standard")
        guard let list = owner.tableView.enclosingScrollView, list.frame.width > content.bounds.width * 0.9 else {
            print("LAYOUT FEHLER: Leere Vorschau verkleinert die Namenssuche"); return 1
        }
        filters.filterView.exclusions = ["Cache", "node_modules"]
        filters.refreshTitle()
        try render("active")
        guard !filters.activeFilters.isHiddenOrHasHiddenAncestor && filters.activeCount == 2 else { return 1 }
        filters.filterView.exclusions = []
        filters.refreshTitle()
        filters.setExpanded(true)
        try render("expanded")
        filters.setExpanded(false)
        owner.resultFilter.pathSearch.stringValue = "-03"
        owner.resultFilter.applyPath()
        let end = Date(timeIntervalSinceNow: 8)
        while owner.resultFilter.isFiltering && Date() < end { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        guard owner.hits.count == 1, owner.resultFilter.sourceCount == 12 else {
            print("LAYOUT FEHLER: Pfadfilter"); return 1
        }
        try render("filtered")
        owner.resultFilter.reset()
        guard owner.hits.count == 12 else { return 1 }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: pythonPath)
        zip.arguments = ["-c", "import sys,zipfile\nwith zipfile.ZipFile(sys.argv[1], 'w') as z: z.writestr(sys.argv[2] + '.txt', sys.argv[2])",
                         root.appendingPathComponent("Archiv.zip").path, example]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { return 1 }
        // Das unkomprimierte ZIP enthält den Suchtext auch als Rohbytes.
        // Entscheidend ist daher die Identität des Treffers als Archivmitglied.
        for index in [1, 0] {
            mode.selectedSegment = index
            guard let action = mode.action, NSApp.sendAction(action, to: mode.target, from: mode) else { return 1 }
            if complete() { search(root.path) }
            try waitForSearch(index == 1 || archives.state == .on ? 13 : 12)
            guard owner.hits.contains(where: { $0.isMember }) == (archives.state == .on) else { return 1 }
            if index == 1 {
                owner.tableView.selectRowIndexes([0], byExtendingSelection: false)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
                try render("content")
            }
            archives.performClick(nil)
            if complete() { search(root.path) }
            try waitForSearch(index == 1 || archives.state == .on ? 13 : 12)
            guard owner.hits.contains(where: { $0.isMember }) == (archives.state == .on) else { return 1 }
        }
        // Ein Wechsel zwischen anderen Programmen während der Probe ist
        // zulässig. Nur die Test-App selbst darf keinen Fokus übernehmen.
        guard !NSApp.isActive, !window.isKeyWindow, NSApp.activationPolicy() == .prohibited,
              NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            print("LAYOUT FEHLER: Testfenster hat den Fokus übernommen"); return 1
        }
        print("LAYOUT OK Name ↔ Inhalt, Archive an/aus, Ordnervergleich, Abbruch und Fokus")
        return 0
    } catch { print("LAYOUT FEHLER: \(error.localizedDescription)"); return 1 }
}
#endif
