import AppKit

/// Beide Programme lesen dieselbe Favoritenliste. Testprogramme haben einen
/// eigenen Bundle-Bezeichner und benutzen ihren gewöhnlichen Einstellungsbereich.
final class SearchFolderFavorites {
    static let maximumCount = 64
    private static let key = "favoriteSearchFolders"
    private let defaults: UserDefaults

    init(defaults: UserDefaults? = nil) {
        let shared = ["local.favenio", "local.favenio.quick"].contains(Bundle.main.bundleIdentifier ?? "")
        self.defaults = defaults ?? (shared ? UserDefaults(suiteName: "local.favenio.search-folders") : nil)
            ?? favenioPreferences
    }

    var paths: [String] {
        var seen = Set<Data>()
        return Array((defaults.stringArray(forKey: Self.key) ?? []).prefix(Self.maximumCount).filter {
            SearchRoots.problem([$0]) == nil && seen.insert(Data($0.utf8)).inserted
        })
    }

    func contains(_ path: String) -> Bool {
        paths.contains { $0.utf8.elementsEqual(path.utf8) }
    }

    @discardableResult
    func toggle(_ path: String) -> Bool {
        var updated = paths
        if let index = updated.firstIndex(where: { $0.utf8.elementsEqual(path.utf8) }) {
            updated.remove(at: index)
        } else {
            guard updated.count < Self.maximumCount, SearchRoots.problem([path]) == nil else { return false }
            updated.append(path)
        }
        defaults.set(updated, forKey: Self.key)
        return true
    }
}

struct SearchActionQuery {
    let pattern: String
    let roots: [String]
    let configuration: SearchConfiguration

    var title: String {
        pattern.isEmpty ? tr("Suche mit Filtern", "Search with Filters") : String(pattern.prefix(80))
    }
}

final class SearchHistoryStore {
    private static let enabledKey = "searchHistoryEnabled"
    private static let entriesKey = "searchHistoryV1"
    private static let maximumCount = 20
    private static let maximumBytes = 512 * 1024
    private let defaults: UserDefaults

    private struct Entry: Codable {
        let pattern: String
        let roots: [String]
        let options: String

        func matches(_ other: Entry) -> Bool {
            pattern.utf8.elementsEqual(other.pattern.utf8)
                && options.utf8.elementsEqual(other.options.utf8)
                && roots.count == other.roots.count
                && zip(roots, other.roots).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
        }
    }

    init(defaults: UserDefaults = favenioPreferences) { self.defaults = defaults }

    var enabled: Bool { defaults.bool(forKey: Self.enabledKey) }

    func setEnabled(_ enabled: Bool) {
        if !enabled { clear() }
        defaults.set(enabled, forKey: Self.enabledKey)
    }

    func clear() { defaults.removeObject(forKey: Self.entriesKey) }

    private func load() -> [Entry] {
        guard enabled, let data = defaults.data(forKey: Self.entriesKey),
              data.count <= Self.maximumBytes else { return [] }
        return Array(((try? PropertyListDecoder().decode([Entry].self, from: data)) ?? []).prefix(Self.maximumCount))
    }

    var queries: [SearchActionQuery] {
        load().compactMap { entry in
            guard let configuration = try? SearchTemplateFormat.decodeOptions(entry.options) else { return nil }
            return SearchActionQuery(pattern: entry.pattern, roots: entry.roots, configuration: configuration)
        }
    }

    func record(_ query: SearchActionQuery) {
        guard enabled else { return }
        var configuration = query.configuration
        // Bei einer Wiederholung beziehen sich relative Zeitangaben auf den neuen Lauf.
        configuration.dateReferenceTime = nil
        let entry = Entry(pattern: query.pattern, roots: query.roots,
                          options: SearchTemplateFormat.encodeOptions(configuration))
        let encoder = PropertyListEncoder()
        guard let single = try? encoder.encode([entry]), single.count <= Self.maximumBytes else { return }
        var entries = [entry] + load().filter { !$0.matches(entry) }.prefix(Self.maximumCount - 1)
        while let encoded = try? encoder.encode(entries) {
            if encoded.count <= Self.maximumBytes {
                defaults.set(encoded, forKey: Self.entriesKey)
                return
            }
            guard !entries.isEmpty else { return }
            entries.removeLast()
        }
    }
}

final class SearchActionsController: NSObject, NSMenuItemValidation {
    private static let favoriteControl = NSUserInterfaceItemIdentifier("toggleFavoriteSearchFolder")
    private struct FavoriteControl { let path: String }
    private weak var owner: HitListController?
    private let favorites = SearchFolderFavorites()
    let history = SearchHistoryStore()
    private var previousSearch: PreviousSearchSnapshot?
    private var isRestoringSearch = false
    private var templateRequest = 0
    private let templateFinder = FinderScopeRefresh()
    private let pins = PinnedHitList()
    private var pinsPanel: PinnedHitsPanel?
    private var measuringCache = false

    init(owner: HitListController) {
        self.owner = owner
    }

    var favoriteFolders: [String] { favorites.paths }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(restorePreviousSearch): return previousSearch != nil
        case #selector(pinSelection): return owner?.selectedHitIndices.isEmpty == false
        default: return true
        }
    }

    @discardableResult
    func addFavoriteControls(to menu: NSMenu) -> NSMenuItem? {
        guard let owner, let path = SearchRoots(owner.searchActionRoots).single else { return nil }
        let title = favorites.contains(path)
            ? tr("Aus Favoriten entfernen", "Remove from Favorites")
            : tr("Suchordner zu Favoriten hinzufügen", "Add Search Folder to Favorites")
        let item = menu.addItem(withTitle: title, action: #selector(toggleFavorite(_:)), keyEquivalent: "")
        item.target = self
        item.identifier = Self.favoriteControl
        item.representedObject = FavoriteControl(path: path)
        item.toolTip = abbreviateHome(path)
        return item
    }

    @discardableResult
    func handleFavoriteControl(_ item: NSMenuItem?) -> Bool {
        guard let item, item.identifier == Self.favoriteControl else { return false }
        toggleFavorite(item)
        return true
    }

    @objc private func toggleFavorite(_ item: NSMenuItem) {
        guard let control = item.representedObject as? FavoriteControl else { return }
        if !favorites.toggle(control.path) {
            let count = SearchFolderFavorites.maximumCount
            owner?.presentActionIssue(
                summary: L10n.isGerman ? "Höchstens \(count) Favoriten sind möglich." : "Up to \(count) favorites are supported.",
                detail: nil)
        }
    }
}

extension SearchActionsController {
    func addSearchMenuItems(to menu: NSMenu) {
        let back = menu.addItem(withTitle: tr("Zum vorherigen Suchstand", "Back to Previous Search"),
                                action: #selector(restorePreviousSearch), keyEquivalent: "")
        back.target = self
        back.isEnabled = previousSearch != nil
        let item = NSMenuItem(title: tr("Suchhistorie", "Search History"), action: nil, keyEquivalent: "")
        let historyMenu = NSMenu(title: item.title)
        historyMenu.autoenablesItems = false
        let enabled = history.enabled
        if enabled {
            let queries = history.queries
            for query in queries {
                let title = query.title + " · " + SearchRoots(query.roots).title
                let repeatItem = historyMenu.addItem(withTitle: title, action: #selector(repeatSearch(_:)), keyEquivalent: "")
                repeatItem.target = self
                repeatItem.representedObject = query
                repeatItem.toolTip = SearchRoots(query.roots).detail
            }
            if historyMenu.numberOfItems > 0 { historyMenu.addItem(.separator()) }
            let clear = historyMenu.addItem(withTitle: tr("Historie löschen", "Clear History"), action: #selector(clearHistory), keyEquivalent: "")
            clear.target = self
            clear.isEnabled = !queries.isEmpty
        }
        let title = enabled
            ? tr("Historie ausschalten und löschen", "Turn Off and Clear History")
            : tr("Suchhistorie einschalten", "Turn On Search History")
        let toggle = historyMenu.addItem(withTitle: title, action: #selector(toggleHistory), keyEquivalent: "")
        toggle.target = self
        item.submenu = historyMenu
        menu.addItem(item)
        owner?.addSearchTemplateActions(to: menu)
        menu.addItem(.separator())
        addPinMenuItem(to: menu, context: false)
        let pinsTitle = pins.hits.isEmpty ? tr("Merkliste öffnen…", "Open Pinned Hits…")
            : (L10n.isGerman ? "Merkliste öffnen (\(pins.hits.count))…" : "Open Pinned Hits (\(pins.hits.count))…")
        menu.addItem(withTitle: pinsTitle, action: #selector(showPins), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: tr("Temporärer Archivspeicher…", "Temporary Archive Storage…"),
                     action: #selector(showMaterializationStorage), keyEquivalent: "").target = self
    }

    @objc private func repeatSearch(_ item: NSMenuItem) {
        guard history.enabled, let query = item.representedObject as? SearchActionQuery else { return }
        owner?.runSearchActionQuery(query)
    }

    @objc private func toggleHistory() { history.setEnabled(!history.enabled) }
    @objc private func clearHistory() { history.clear() }
}

extension SearchActionsController {
    func addHitSearchItems(to menu: NSMenu, hit: Hit) {
        guard let owner, !owner.searchActionRoots.isEmpty else { return }
        menu.addItem(.separator())
        addPinMenuItem(to: menu, context: true)
        guard let query = owner.currentSearchActionQuery else { return }
        if let fileExtension = Self.extensionOfFile(hit) {
            let title = fileExtension.isEmpty
                ? tr("Dateien ohne Endung anzeigen", "Show Files without an Extension")
                : (L10n.isGerman ? "Nur Endung .\(fileExtension) anzeigen" : "Show Only .\(fileExtension) Files")
            let item = menu.addItem(withTitle: title, action: #selector(filterByExtension(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = fileExtension
        }
        guard !hit.isMember, hit.filesystemPathData.elementsEqual(hit.filesystemPath.utf8) else { return }
        let folder = hit.isDirectory ? hit.filesystemPath : (hit.filesystemPath as NSString).deletingLastPathComponent
        guard SearchRoots.problem([folder]) == nil else { return }
        let here = menu.addItem(withTitle: tr("In diesem Ordner suchen", "Search in This Folder"),
                                action: #selector(repeatSearchInScope(_:)), keyEquivalent: "")
        here.target = self
        here.toolTip = abbreviateHome(folder)
        here.representedObject = SearchActionQuery(pattern: query.pattern, roots: [folder], configuration: query.configuration)
        guard let pattern = Self.exclusion(for: folder, hit: hit, roots: query.roots),
              !query.configuration.exclusions.contains(where: { $0.utf8.elementsEqual(pattern.utf8) }) else { return }
        var configuration = query.configuration
        configuration.exclusions.append(pattern)
        let exclude = menu.addItem(withTitle: tr("Relativen Ordnerpfad ausschließen", "Exclude Relative Folder Path"),
                                   action: #selector(repeatSearchInScope(_:)), keyEquivalent: "")
        exclude.target = self
        exclude.toolTip = tr("Der Pfad gilt relativ zu jeder Such- und Archivwurzel.",
                             "The path applies relative to each search and archive root.") + " " + pattern
        exclude.representedObject = SearchActionQuery(pattern: query.pattern, roots: query.roots, configuration: configuration)
    }

    private static func extensionOfFile(_ hit: Hit) -> String? {
        guard !hit.isDirectory else { return nil }
        if let bytes = hit.archiveMemberBytes.last {
            guard Data(base64Encoded: bytes)?.elementsEqual(hit.archiveMembers.last?.utf8 ?? "".utf8) == true else { return nil }
        } else if !hit.filesystemPathData.elementsEqual(hit.filesystemPath.utf8) { return nil }
        let name = hit.displayName
        // Wie posixpath.splitext zählen führende Punkte eines Namens nicht.
        guard let lastDot = name.lastIndex(of: "."), name[..<lastDot].contains(where: { $0 != "." }) else { return "" }
        return String(name[name.index(after: lastDot)...])
    }

    private static func exclusion(for folder: String, hit: Hit, roots: [String]) -> String? {
        let origin = hit.searchRootBytes ?? SearchRoots(roots).single.map { Data($0.utf8) }
        guard let origin, roots.contains(where: { origin.elementsEqual($0.utf8) }),
              let originPath = String(data: origin, encoding: .utf8) else { return nil }
        let prefix = Data((originPath == "/" ? "/" : originPath + "/").utf8)
        let folderBytes = Data(folder.utf8)
        guard folderBytes.count > prefix.count, folderBytes.starts(with: prefix) else { return nil }
        let relative = String(decoding: folderBytes.dropFirst(prefix.count), as: UTF8.self)
        guard relative.rangeOfCharacter(from: .newlines) == nil else { return nil }
        // fnmatch-Literale; der abschließende Schrägstrich erzwingt auch
        // bei einstufigen Pfaden die Bindung an die jeweilige Wurzel.
        return relative.unicodeScalars.map {
            switch $0 {
            case "[", "?", "*": return "[" + String($0) + "]"
            default: return String($0)
            }
        }.joined() + "/"
    }

    @objc private func filterByExtension(_ item: NSMenuItem) {
        guard let owner, let value = item.representedObject as? String else { return }
        let filter = owner.resultFilter
        let condition = CriteriaNode(field: "extension", matchOperator: "equals", value: value)
        let text: String
        if let current = filter.criteria.queryJSON {
            guard var existing = CriteriaNode.fromJSON(current) else { return }
            if existing.groupOperator == "and" {
                existing.children.append(condition)
                text = existing.json
            } else {
                text = CriteriaNode(groupOperator: "and", children: [existing, condition]).json
            }
        } else {
            text = condition.json
        }
        guard CriteriaNode.fromJSON(text) != nil else {
            owner.presentActionIssue(summary: tr("Der Ansichtsfilter erreicht seine Grenze.", "The view filter has reached its limit."), detail: nil)
            return
        }
        owner.flushResultFilterPending()
        rememberPreviousSearch()
        filter.criteria.applyJSON(text)
        filter.apply()
    }

    @objc private func repeatSearchInScope(_ item: NSMenuItem) {
        guard let query = item.representedObject as? SearchActionQuery else { return }
        owner?.runSearchActionQuery(query)
    }
}

/// Zählt die vorhandene Wire-Repräsentation plus Platz für Swift-Strukturen.
/// Die Stapelgröße begrenzt auch den kurzzeitig benötigten Kodierspeicher.
struct SessionHitBudget {
    let countLimit: Int
    var remainingBytes: Int
    private(set) var count = 0

    mutating func take(_ input: some Sequence<Hit>) -> [Hit] {
        var iterator = input.makeIterator()
        var saved: [Hit] = []
        while count < countLimit {
            var batch: [Hit] = []
            while batch.count < min(32, countLimit - count), let hit = iterator.next() {
                batch.append(hit)
            }
            guard !batch.isEmpty, let bytes = RustHits.transportSize(batch) else { break }
            let cost = bytes + batch.count * 256
            guard cost <= remainingBytes else { break }
            remainingBytes -= cost
            count += batch.count
            saved.append(contentsOf: batch)
        }
        return saved
    }
}

struct PreviousSearchSnapshot {
    let query: SearchActionQuery
    let visible: [Hit]
    let source: [Hit]
    let selection: Set<HitIdentity>
    let filter: ResultFilterSavedSettings?
    let grouping: ResultGroupingMode
    let collapsed: Set<ResultGroupKey>
    let sorting: [NSSortDescriptor]
    let report: SearchReportSnapshot?
    let truncated: Bool
    let filterPending: Bool
    let warningCount: Int

    init(query: SearchActionQuery, owner: HitListController) {
        self.query = query
        var budget = SessionHitBudget(countLimit: 2_000, remainingBytes: 8 * 1024 * 1024)
        let savedVisible = budget.take(owner.hits)
        visible = savedVisible
        let seen = Set(savedVisible.map(\.identity))
        let allSource = owner.resultFilter.unfilteredHits
        if let sourceHits = owner.resultFilter.sourceHits {
            // Sichtbare Treffer zuerst behalten, auch wenn sie in der
            // ungefilterten Liste erst nach vielen ausgeblendeten stehen.
            let hidden = budget.take(sourceHits.lazy.filter { !seen.contains($0.identity) })
            if savedVisible.count + hidden.count == sourceHits.count {
                source = sourceHits.map { $0 }
            } else {
                source = savedVisible + hidden
            }
        } else {
            source = savedVisible
        }
        let selected = owner.tableView.selectedRowIndexes
        selection = Set(savedVisible.indices.compactMap { index in
            guard let row = owner.tableRow(forHitIndex: index), selected.contains(row) else { return nil }
            return savedVisible[index].identity
        })
        filter = owner.resultFilter.savedSettings
        grouping = owner.resultGrouping.mode
        collapsed = Set(owner.resultGrouping.collapsed.prefix(2_000))
        sorting = owner.tableView.sortDescriptors
        let current = owner.searchReportController.snapshot
        report = current?.historical().boundedForSession()
        truncated = source.count != allSource.count
        filterPending = owner.resultFilter.isFiltering
        warningCount = max(owner.searchActionWarningCount, current?.object["warningCount"] as? Int ?? 0)
    }

    var note: String {
        var status = tr("Vorheriger Suchstand wiederhergestellt.", "Previous search restored.")
        if let report, report.coverage != "withinRequestedScope" {
            switch report.state {
            case "cancelled":
                status += tr(" · Suche abgebrochen", " · Search cancelled")
            case "failed":
                status += tr(" · Suche fehlgeschlagen", " · Search failed")
            default:
                status += tr(" · Suchabdeckung unvollständig", " · Search coverage incomplete")
            }
        }
        if truncated { status += tr(" · Trefferliste beim Speichern gekürzt", " · Hit list shortened when saved") }
        if filterPending { status += tr(" · Ansichtsfilter war noch aktiv", " · Result filter was still running") }
        return status + skippedNote(warningCount)
    }
}

struct ResultFilterSavedSettings {
    let path: String
    let rules: String?
    let query: String
    let reference: String?
    let resolution: Data?
    let error: String?
}

extension SearchActionsController {
    func rememberPreviousSearch() {
        cancelFinderTemplate()
        guard !isRestoringSearch, let owner, let query = owner.currentSearchActionQuery,
              query.pattern.utf8.count <= 64 * 1024,
              query.roots.reduce(0, { $0 + $1.utf8.count }) <= SearchRoots.maximumBytes,
              SearchTemplateFormat.encodeOptions(query.configuration).utf8.count <= 512 * 1024 else { return }
        previousSearch = PreviousSearchSnapshot(query: query, owner: owner)
    }

    @objc func restorePreviousSearch() {
        guard let owner, let previousSearch, !isRestoringSearch else { return }
        self.previousSearch = nil
        isRestoringSearch = true
        defer { isRestoringSearch = false }
        owner.restoreSearchActionSnapshot(previousSearch)
    }
}

extension SearchActionsController {
    func cancelFinderTemplate() { templateRequest += 1 }

    func resolveFinderTemplate(_ template: SearchTemplate, completion: @escaping (SearchTemplate) -> Void) {
        cancelFinderTemplate()
        let request = templateRequest
        templateFinder.refresh(forActivation: true) { [weak self] outcome in
            guard let self, self.templateRequest == request, let owner = self.owner else { return }
            guard let path = outcome.folders.first else {
                owner.presentActionIssue(summary: tr("Vorlage braucht einen aktuellen Finder-Ordner.",
                                                     "This template requires a current Finder folder."),
                                         detail: outcome.problemText)
                return
            }
            if let problem = SearchRoots([path]).liveProblem {
                owner.presentActionIssue(summary: problem, detail: nil)
                return
            }
            var resolved = template
            resolved.roots = [path]
            resolved.useFinderFolder = false
            completion(resolved)
        }
    }
}

extension SearchActionsController {
    private func addPinMenuItem(to menu: NSMenu, context: Bool) {
        let title = context ? tr("An Merkliste anheften", "Pin Hits")
            : tr("Auswahl an Merkliste anheften", "Pin Selected Hits")
        let item = menu.addItem(withTitle: title, action: context ? #selector(pinContext) : #selector(pinSelection),
                                keyEquivalent: "")
        item.target = self
    }

    @objc private func pinContext() {
        guard let owner else { return }
        addPins(at: owner.actionRows(), owner: owner)
    }

    @objc private func pinSelection() {
        guard let owner else { return }
        addPins(at: owner.selectedHitIndices, owner: owner)
    }

    private func addPins(at rows: [Int], owner: HitListController) {
        guard !rows.isEmpty else { return }
        let result = pins.add(rows.lazy.map { owner.hits[$0] })
        if let pinsPanel, pinsPanel.window.isVisible { pinsPanel.refreshPins() }
        let added = L10n.isGerman ? "\(result.added) Treffer angeheftet." : "\(result.added) hits pinned."
        let limit = result.limited
            ? tr(" Die Merkliste hat ihre Grenze erreicht.", " The pinned list has reached its limit.") : ""
        let summary = result.added == 0 && !result.limited
            ? tr("Diese Treffer sind bereits angeheftet.", "These hits are already pinned.") : added + limit
        owner.presentActionIssue(summary: summary, detail: nil)
    }

    @objc private func showPins() {
        guard let owner else { return }
        if pinsPanel == nil { pinsPanel = PinnedHitsPanel(owner: owner, pins: pins) }
        pinsPanel?.show()
    }

    func stopForTermination() {
        pinsPanel?.duplicateCheckController.stopForTermination()
        pinsPanel?.cancelMaterializations(reportCancellation: false)
    }
}

extension SearchActionsController {
    @objc private func showMaterializationStorage() {
        guard !measuringCache, let owner, let window = owner.window, window.attachedSheet == nil else { return }
        measuringCache = true
        MaterializationManager.shared.cacheStorage(purge: false) { [weak self, weak window] storage in
            guard let self else { return }
            self.measuringCache = false
            guard let window, window.attachedSheet == nil else { return }
            guard let storage else {
                owner.presentActionIssue(summary: tr("Archivspeicher konnte nicht ermittelt werden.",
                                                     "Could not measure archive storage."), detail: nil)
                return
            }
            let alert = NSAlert()
            alert.messageText = tr("Temporärer Archivspeicher", "Temporary Archive Storage")
            alert.informativeText = self.storageText(storage) + "\n\n" + tr(
                "Die Anzeige zählt zugewiesene Dateiblöcke. Dateien, die Favenio an andere Apps übergeben hat oder die gerade verwendet werden, bleiben verfügbar.",
                "The estimate counts allocated filesystem blocks. Files handed to other apps and files in use remain available.")
            if storage.reclaimableEntries > 0 {
                alert.addButton(withTitle: tr("Ungenutzte Dateien freigeben", "Release Unused Files"))
            }
            alert.addButton(withTitle: tr("Schließen", "Close"))
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, storage.reclaimableEntries > 0 else { return }
                self?.releaseMaterializationStorage()
            }
        }
    }

    private func storageText(_ storage: MaterializationCacheStorage) -> String {
        let used = ByteCountFormatter.string(fromByteCount: storage.allocatedBytes, countStyle: .binary)
        let reclaimable = ByteCountFormatter.string(fromByteCount: storage.reclaimableBytes, countStyle: .binary)
        let summary = L10n.isGerman ? "\(used) belegt · \(reclaimable) freigebbar"
            : "\(used) allocated · \(reclaimable) reclaimable"
        if storage.incomplete {
            return summary + tr("\nEinige Dateiblöcke konnten nicht ermittelt werden.",
                                 "\nSome file blocks could not be measured.")
        }
        return summary
    }

    private func releaseMaterializationStorage() {
        guard !measuringCache else { return }
        measuringCache = true
        MaterializationManager.shared.cacheStorage(purge: true) { [weak self] storage in
            guard let self else { return }
            self.measuringCache = false
            guard let storage else {
                self.owner?.presentActionIssue(summary: tr("Archivspeicher konnte nicht freigegeben werden.",
                                                          "Could not release archive storage."), detail: nil)
                return
            }
            let status = storage.failedEntries > 0
                ? tr("Einige Dateien konnten nicht freigegeben werden.", "Some files could not be released.")
                : (L10n.isGerman ? "\(storage.purgedEntries) temporäre Dateien freigegeben." : "\(storage.purgedEntries) temporary files released.")
            self.owner?.presentActionIssue(summary: status, detail: self.storageText(storage))
        }
    }
}
