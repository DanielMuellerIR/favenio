import AppKit

extension QuickController {
    func applySearchActionRoots(_ paths: [String]) {
        manualSearchRoots = paths
        userPickedScope = true
        scopeProblem = nil
        scopeDenied = false
        rebuildScopePopup()
    }

    func applySearchActionQuery(_ query: SearchActionQuery) {
        field.stringValue = query.pattern
        if !query.roots.isEmpty { applySearchActionRoots(query.roots) }
        showSearchColumns(query.configuration, query: query.pattern)
        let configuration = query.configuration
        modeControl.selectItem(at: SearchTextMode.allCases.firstIndex(of: configuration.mode) ?? 0)
        archivesCheckbox.state = configuration.archives ? .on : .off
        hiddenCheckbox.state = configuration.includeHidden ? .on : .off
        exactCheckbox.state = configuration.exact ? .on : .off
        typeControl.selectedSegment = ["both", "files", "dirs"].firstIndex(of: configuration.only) ?? 0
        for (field, text) in zip(pixelFields, configuration.pixelTexts) { field.stringValue = text }
        criteriaControl.applyJSON(configuration.criteriaJSON)
        filterView.apply(configuration)
        fuzzyCheckbox.state = configuration.fuzzyName ? .on : .off
        fuzzyCheckbox.isHidden = selectedMode != .name
        filterView.showsOCR = selectedMode == .document
        filters.refreshTitle()
    }
}

extension QuickController {
    func restoreSearchSnapshot(_ snapshot: PreviousSearchSnapshot) {
        cancelSearch()
        clearHits()
        let query = snapshot.query
        applySearchActionQuery(query)
        searchRoots = query.roots
        liveSearchPattern = query.pattern
        lastSearchConfiguration = query.configuration
        hasSearched = true
        skippedCount = snapshot.warningCount
        seenHitIdentities = Set(snapshot.source.map(\.identity))
        resultFilter.restore(snapshot)
        var configuration: [String: Any] = ["pattern": query.pattern,
            "options": query.configuration.queryItems.map { ["name": $0.name, "value": $0.value ?? ""] }]
        if let single = SearchRoots(query.roots).single { configuration["root"] = single }
        else { configuration["schemaVersion"] = 2; configuration["roots"] = query.roots }
        searchReportController.accept(snapshot.report ?? .pending(configuration: configuration, state: "recorded"))
        let summary = snapshot.note + " · " + (L10n.isGerman
            ? "\(snapshot.visible.count) Treffer" : "\(snapshot.visible.count) matches")
        searchOutcomeText = summary
        showSearchInfo(summary, detail: summary + "\n" + SearchRoots(query.roots).detail)
    }
}

extension QuickController {
    func addQuickSearchTemplates(to menu: NSMenu) {
        let item = NSMenuItem(title: tr("Suchvorlagen", "Search Templates"), action: nil, keyEquivalent: "")
        let choices = NSMenu(title: item.title)
        choices.autoenablesItems = false
        do {
            let templates = try SearchTemplateStore().load()
            for template in templates {
                let choice = choices.addItem(withTitle: template.name, action: #selector(loadQuickSearchTemplate(_:)), keyEquivalent: "")
                choice.target = self
                choice.representedObject = template
                let options = template.configuration
                let supportsPaths = template.rootBytes == nil || template.rootBytes == template.roots?.map { Data($0.utf8) }
                choice.isEnabled = !options.regex && !options.caseSensitive && options.metadataField == nil && supportsPaths
                choice.toolTip = choice.isEnabled
                    ? (template.useFinderFolder ? tr("Aktueller Finder-Ordner", "Current Finder Folder") : template.roots.map { SearchRoots($0).detail })
                    : tr("Diese Vorlage benötigt die Haupt-App.", "This template requires the main app.")
            }
            if templates.isEmpty {
                choices.addItem(withTitle: tr("In Favenio zuerst eine Vorlage sichern", "Save a Template in Favenio First"),
                                action: nil, keyEquivalent: "").isEnabled = false
            }
        } catch {
            let problem = choices.addItem(withTitle: tr("Vorlagen konnten nicht geladen werden", "Could Not Load Templates"),
                                          action: nil, keyEquivalent: "")
            problem.toolTip = String(describing: error)
            problem.isEnabled = false
        }
        item.submenu = choices
        menu.addItem(item)
    }

    @objc private func loadQuickSearchTemplate(_ item: NSMenuItem) {
        guard let template = item.representedObject as? SearchTemplate, item.isEnabled else { return }
        applyQuickSearchTemplate(template)
    }

    private func applyQuickSearchTemplate(_ template: SearchTemplate) {
        if template.useFinderFolder {
            cancelQueuedSearch()
            searchActions.resolveFinderTemplate(template) { [weak self] in self?.applyQuickSearchTemplate($0) }
            return
        }
        searchActions.cancelFinderTemplate()
        cancelSearch()
        clearHits()
        applySearchActionQuery(SearchActionQuery(pattern: template.pattern, roots: template.roots ?? [],
                                                 configuration: template.configuration))
        let note = (L10n.isGerman ? "Vorlage „\(template.name)“ geladen — ↩ startet die Suche."
                                 : "Template \"\(template.name)\" loaded — press ↩ to search.")
            + (template.missingRootMessage.map { " " + $0 } ?? "")
        showSearchInfo(note, detail: note)
        window?.makeFirstResponder(field)
    }
}
