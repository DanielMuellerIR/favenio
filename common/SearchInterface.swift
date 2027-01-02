import AppKit

/// Die Leiste liest dieselben Eingabefelder wie der Suchauftrag. Kein zweiter
/// Filterspeicher: Auch geladene Vorlagen und ungültige Rohtexte bleiben sichtbar.
final class ActiveSearchFilters: NSStackView {
    struct Entry {
        let title: String
        let edit: () -> Void
        let remove: () -> Void
    }
    private var entries: [Entry] = []
    private var limit = 0
    private var changed: (() -> Void)?

    func display(_ values: [Entry], changed: @escaping () -> Void) {
        self.changed = changed
        let redraw = values.map(\.title) != entries.map(\.title)
        entries = values
        isHidden = values.isEmpty
        if redraw || limit == 0 { rebuild() }
    }

    override func layout() {
        super.layout()
        if limit != visibleLimit { rebuild() }
    }

    private var visibleLimit: Int { max(1, min(6, Int((bounds.width - 80) / 180))) }

    private func rebuild() {
        limit = visibleLimit
        orientation = .horizontal
        alignment = .centerY
        spacing = 6
        for child in arrangedSubviews { removeArrangedSubview(child); child.removeFromSuperview() }
        for (index, entry) in entries.prefix(limit).enumerated() {
            let edit = NSButton(title: entry.title, target: self, action: #selector(editEntry(_:)))
            edit.tag = index
            edit.identifier = .init("activeFilterEdit-\(index)")
            edit.lineBreakMode = .byTruncatingMiddle
            edit.widthAnchor.constraint(lessThanOrEqualToConstant: 144).isActive = true
            edit.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            edit.toolTip = entry.title
            edit.setAccessibilityLabel(tr("Bearbeiten: ", "Edit: ") + entry.title)
            let remove = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill",
                accessibilityDescription: tr("Entfernen", "Remove"))!, target: self, action: #selector(removeEntry(_:)))
            remove.tag = index
            remove.identifier = .init("activeFilterRemove-\(index)")
            remove.toolTip = tr("Entfernen: ", "Remove: ") + entry.title
            remove.setAccessibilityLabel(remove.toolTip)
            remove.contentTintColor = .secondaryLabelColor
            for button in [edit, remove] {
                button.isBordered = false
                button.controlSize = .small
                button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            }
            let pair = NSStackView(views: [edit, remove])
            pair.spacing = 4
            pair.edgeInsets = NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 5)
            pair.wantsLayer = true
            pair.layer?.cornerRadius = 7
            pair.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
            addArrangedSubview(pair)
        }
        if entries.count > limit {
            let more = NSButton(title: "+\(entries.count - limit) ▾", target: self, action: #selector(showMore(_:)))
            more.setAccessibilityLabel(tr("Weitere aktive Filter", "More active filters"))
            more.controlSize = .small
            addArrangedSubview(more)
        }
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        addArrangedSubview(space)
    }

    @objc private func editEntry(_ sender: AnyObject) {
        guard let index = sender.tag else { return }
        if entries.indices.contains(index) { entries[index].edit() }
    }
    @objc private func removeEntry(_ sender: AnyObject) {
        guard let index = sender.tag else { return }
        guard entries.indices.contains(index) else { return }
        entries[index].remove()
        changed?()
    }
    @objc private func showMore(_ sender: NSButton) {
        let menu = NSMenu()
        for index in entries.indices.dropFirst(limit) {
            let item = menu.addItem(withTitle: entries[index].title, action: nil, keyEquivalent: "")
            item.submenu = NSMenu()
            for (title, action) in [(tr("Bearbeiten…", "Edit…"), #selector(editEntry(_:))),
                                    (tr("Entfernen", "Remove"), #selector(removeEntry(_:)))] {
                let child = item.submenu!.addItem(withTitle: title, action: action, keyEquivalent: "")
                child.target = self
                child.tag = index
            }
        }
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }
}

extension FilterDisclosure {
    /// Durch die Begrenzung auf eine Zeile bleibt die Liste auch bei vielen
    /// Ausschlüssen bedienbar. Der Rest ist im Menü einzeln zugänglich.
    func updateActiveFilters() {
        let view = filterView
        var entries: [ActiveSearchFilters.Entry] = []
        func add(_ title: String, _ control: NSView?, edit: (() -> Void)? = nil, remove: @escaping () -> Void) {
            entries.append(.init(title: title, edit: { [weak self, weak control] in
                self?.setExpanded(true)
                if let edit { edit() }
                else if let control {
                    control.window?.makeFirstResponder(control)
                    control.scrollToVisible(control.bounds)
                }
            }, remove: remove))
        }
        if let types = advancedTypeControl, types.selectedSegment > 0 {
            let title = types.selectedSegment == 1 ? tr("Nur Dateien", "Files only") : tr("Nur Ordner", "Folders only")
            add(title, types) { types.selectedSegment = 0 }
        }
        let names = [tr("Breite ab", "Min width"), tr("Breite bis", "Max width"),
                     tr("Höhe ab", "Min height"), tr("Höhe bis", "Max height")]
        for (name, field) in zip(names, pixelFields) where !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            add("\(name) \(field.stringValue) px", field) { field.stringValue = "" }
        }
        let facts = view.rawFacts
        for option in FactFilterOption.all {
            guard let text = facts[option.key], let field = view.factFields[option.key] else { continue }
            add("\(option.title) \(text)", field) { field.stringValue = "" }
        }
        for key in view.dateRanges.keys.sorted() {
            guard let range = view.dateRanges[key] else { continue }
            let name = key == "modified" ? tr("Geändert", "Modified") : tr("Erstellt", "Created")
            add("\(name) · \(range.title)", nil, edit: { view.editDate(key) }) { view.dateRanges[key] = nil }
        }
        for (index, term) in view.terms.enumerated() {
            add(tr("Und ", "And ") + term, view.termsEditor) { view.terms.remove(at: index) }
        }
        for (index, text) in view.exclusions.enumerated() {
            add(tr("Ohne ", "Exclude ") + text, view.exclusionsEditor) { view.exclusions.remove(at: index) }
        }
        if view.textEncoding != .utf8 {
            add(view.textEncoding.title, view.encodingPopup) { view.textEncoding = .utf8 }
        }
        var buttons = [view.literalWildcardsCheckbox, view.finderMetadataCheckbox, view.localOnlyCheckbox]
        if view.showsOCR { buttons += [view.ocrCheckbox, view.pdfOCRCheckbox, view.pptxOCRCheckbox] }
        for button in buttons + extraOptions where button.state == .on {
            add(button.title, button) { button.state = .off }
        }
        if let criteria, criteria.queryJSON != nil {
            add(criteria.summaryLabel.stringValue, criteria, edit: { criteria.edit(nil) }) {
                criteria.deactivate()
            }
        }
        activeFilters.display(entries) { [weak self] in
            self?.refreshTitle()
            self?.filterView.onChange?()
        }
    }
}

/// Alle vier Ziele bleiben mit einem Klick erreichbar. Der Umschalter hält
/// dieselbe Reihenfolge wie Suchvorlagen und Übergabedaten.
final class SearchTargetControl: NSSegmentedControl {
    convenience init() {
        self.init(frame: .zero)
        trackingMode = .selectOne
        segmentCount = SearchTextMode.allCases.count
        for (index, mode) in SearchTextMode.allCases.enumerated() {
            setLabel(mode.title, forSegment: index)
            setToolTip(mode.title, forSegment: index)
        }
        selectedSegment = 0
        setAccessibilityIdentifier("searchTextMode")
        setAccessibilityLabel(tr("Suchziel", "Search target"))
        toolTip = searchTextModeToolTip
    }
    func selectItem(at index: Int) { selectedSegment = index }
    func selectItem(withTitle title: String) {
        if let index = SearchTextMode.allCases.firstIndex(where: { $0.title == title }) { selectItem(at: index) }
    }
}

final class SearchMenuButton: NSButton {
    var populate: ((NSMenu) -> Void)?
    convenience init() {
        self.init(frame: .zero)
        let label = tr("Weitere Aktionen", "More actions")
        image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: label)
        imagePosition = .imageOnly
        bezelStyle = .rounded
        toolTip = label
        setAccessibilityLabel(label)
        identifier = .init("searchActions")
        target = self
        action = #selector(showActions)
    }

    @objc private func showActions() {
        let menu = NSMenu()
        populate?(menu)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }
}

extension HitListController {
    func showSearchColumns(_ configuration: SearchConfiguration, query: String) {
        updateSearchColumns(mode: configuration.mode,
                            hasDimensions: configuration.pixelTexts.contains { !$0.isEmpty },
                            query: query, configuration: configuration)
    }

    func addCommonActions(to menu: NSMenu) {
        searchActions.addSearchMenuItems(to: menu)
        menu.addItem(.separator())
        menu.addItem(makeNameAndPathMenuItem())
        if let grid = thumbnailController { menu.addItem(grid.makeReuseMenuItem()) }
        menu.addItem(.separator())
        if searchReportController.button.isEnabled {
            menu.addItem(withTitle: searchReportController.button.title,
                action: #selector(SearchReportController.show), keyEquivalent: "").target = searchReportController
        }
        menu.addItem(withTitle: tr("Ordner vergleichen…", "Compare Folders…"),
                     action: #selector(FolderComparisonController.show), keyEquivalent: "").target = folderComparison
        menu.addItem(withTitle: duplicateCheckController.button.title,
            action: #selector(DuplicateCheckController.show), keyEquivalent: "").target = duplicateCheckController
    }
}

/// Leere Tabellen erklären die Ursache direkt am Ort der Treffer. Der Hinweis
/// beansprucht keine Zeile, sobald der erste Treffer eintrifft.
final class ResultHintView: NSStackView {
    let label = NSTextField(labelWithString: "")
    let button = NSButton(title: "", target: nil, action: nil)
    private var perform: (() -> Void)?

    func install(in scroll: NSScrollView) {
        orientation = .vertical
        alignment = .centerX
        spacing = 7
        edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.alignment = .center
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.target = self
        button.action = #selector(activate)
        button.identifier = .init("resultHintAction")
        label.identifier = .init("resultHintMessage")
        addArrangedSubview(label)
        addArrangedSubview(button)
        translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(self)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            centerYAnchor.constraint(equalTo: scroll.centerYAnchor, constant: 10),
            widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -12),
            label.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
        ])
        isHidden = true
    }

    func display(_ message: String, action: String? = nil, perform: (() -> Void)? = nil) {
        self.perform = perform
        label.stringValue = message
        label.toolTip = message
        button.title = action ?? ""
        button.isHidden = action == nil
        isHidden = false
    }

    @objc private func activate() { perform?() }
}

extension HitListController {
    func showResultHint(running: Bool, finished: Bool, advanced: FilterDisclosure, field: NSSearchField) {
        guard resultHint.superview != nil else { return }
        guard hits.isEmpty, !running, !resultFilter.isFiltering else {
            resultHint.isHidden = true
            return
        }
        if resultFilter.isActive && resultFilter.sourceCount > 0 {
            resultHint.display(resultFilter.errorMessage ?? tr("Der Filter blendet alle Treffer aus.", "The filter hides all results."),
                               action: tr("Alle Treffer zeigen", "Show all results")) { [weak self] in self?.resultFilter.reset() }
        } else if finished, let report = searchReportController.snapshot, !report.reasons.isEmpty {
            resultHint.display(SearchReportSnapshot.emptyResultText(for: report),
                               action: tr("Suchbericht öffnen", "Open search report")) { [weak self] in
                self?.searchReportController.show()
            }
        } else if finished {
            resultHint.display(tr("Keine Treffer in dieser Ansicht", "No results in this view"),
                               action: tr("Suchfilter prüfen", "Review search filters")) { [weak advanced] in advanced?.setExpanded(true) }
        } else if field.stringValue.isEmpty && advanced.activeCount == 0 {
            resultHint.display(tr("Nach Namen, Inhalten oder Dokumenttext suchen", "Find names, contents or document text"),
                               action: tr("Beispiel einsetzen", "Insert example")) { [weak field] in
                guard let field else { return }
                field.stringValue = tr("Rechnung", "Invoice")
                field.window?.makeFirstResponder(field)
                field.selectText(nil)
                NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
            }
        } else { resultHint.isHidden = true }
    }
}
