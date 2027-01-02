// FavenioQuick.app — die Mini-Schnellsuche für die Finder-Toolbar.
//
// Gedacht als Spotlight-Ersatz zum In-die-Toolbar-Ziehen (Cmd-Drag der
// App in die Finder-Kopfleiste):
//
//   Klick aufs Toolbar-Icon  → normales Suchfenster ohne Dock-Icon
//   0,6 s Pause / Return     → Suche läuft (Namenssuche; Archive/Inhalt
//                              per Umschalter, Default AUS = schnell)
//   Treffer                  → erscheinen LIVE in der Liste.
//                              Doppelklick öffnet, Rechtsklick „Öffnen mit".
//   nach fünf Sekunden       → laufende Suche pausiert; „Fortsetzen“ sucht bis zum Ende.
//   Esc (bei leerem Feld)    → App beendet sich
//
// Die App ist ein „Accessory" (LSUIElement): kein Dock-Icon. Ihr Fenster ist
// trotzdem ein normales, minimierbares NSWindow wie das Fenster der großen
// Favenio.app und kein ständig über allem schwebendes Panel.

import AppKit
import Quartz   // QLPreviewPanel (QuickLook-Vorschau)

#if !FAVENIO_SELFTEST
@main
struct FavenioQuickApp {
    static func main() {
        L10n.syncCoreLanguage()
        if CommandLine.arguments.contains("--check-bundle") {
            exit(checkProductBundle(identifier: "local.favenio.quick", appName: tr("Favenio Schnellsuche", "Favenio Quick Search"),
                                    helpers: ["favenio-ocr", "favenio-pdf"]))
        }
        // Headless-Diagnose: was sieht DIESES Bundle beim Finder wirklich?
        if CommandLine.arguments.contains("--finder-scope") {
            runFinderScopeDiagnostic()
        }
        let app = NSApplication.shared
        applyUITestAppearance(app)
        let delegate = QuickController()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

#endif

/// Erbt von HitListController (common/FavenioCore.swift): Trefferliste,
/// Vorschau und die gemeinsamen Kontextmenü-Aktionen stehen dort EINMAL
/// für beide Apps.
final class QuickController: HitListController, NSApplicationDelegate,
                             NSSearchFieldDelegate,   // NSWindowDelegate erbt die Basis über QLPreviewPanelDelegate
                             NSTableViewDataSource, NSTableViewDelegate,
                             NSMenuDelegate {
    override var localOnlyContent: Bool { filterView.localOnly }
    override var searchActionRoots: [String] { selectedSearchRoots ?? [] }
    override var searchActionWarningCount: Int { skippedCount }
    override var currentSearchActionQuery: SearchActionQuery? {
        guard let configuration = lastSearchConfiguration else { return nil }
        return SearchActionQuery(pattern: liveSearchPattern, roots: searchRoots, configuration: configuration)
    }
    var liveSearchPattern = ""
    override func restoreSearchActionSnapshot(_ snapshot: PreviousSearchSnapshot) { restoreSearchSnapshot(snapshot) }
    override func addSearchTemplateActions(to menu: NSMenu) { addQuickSearchTemplates(to: menu) }
    override func runSearchActionQuery(_ query: SearchActionQuery) {
        applySearchActionQuery(query)
        startSearch()
    }

    /// Die Schnellsuche ist ein eigenes App-Bundle und aktualisiert deshalb
    /// sich selbst aus demselben signierten Favenio-DMG wie die Haupt-App.
    private let updaterController = makeUpdaterController()
    static let hint = tr(
        "Return oder 0,6 s Pause startet die Suche · Esc beendet",
        "Press Return or pause 0.6 s to search · Esc quits"
    )
    static let debounceInterval: TimeInterval = 0.6
    var initialSearchSeconds: TimeInterval = 5
    static let windowWidth: CGFloat = 640
    static let windowHeight: CGFloat = 338
    private var userSizedWindow = false
    private var showsFullList = false

    let field = NSSearchField()
    let scopePopup = FinderScopePopup()    // Suchbereich (Finder-Fenster / Ordner)
    // Dateien & Ordner / nur Dateien / nur Ordner.
    let typeControl = NSSegmentedControl(
        labels: [tr("Beides", "Both"), tr("Dateien", "Files"), tr("Ordner", "Folders")],
        trackingMode: .selectOne, target: nil, action: nil)
    let archivesCheckbox = NSButton(checkboxWithTitle: tr("In Archiven", "In Archives"),
                                    target: nil, action: nil)
    // Häufige Suchziele liegen direkt nebeneinander.
    let modeControl = SearchTargetControl()
    let actionsButton = SearchMenuButton()
    let fuzzyCheckbox = NSButton(checkboxWithTitle: tr("Ähnliche Namen", "Similar Names"), target: nil, action: nil)
    // Bildmaße (Breite/Höhe je von/bis), leer = egal; gelten per UND.
    let filterView = SearchFilterView()
    let criteriaControl = CriteriaControl()
    let minWidthField = NSTextField(string: "")
    let maxWidthField = NSTextField(string: "")
    let minHeightField = NSTextField(string: "")
    let maxHeightField = NSTextField(string: "")
    let hiddenCheckbox = NSButton(checkboxWithTitle: tr("Unsichtbare", "Hidden"),
                                  target: nil, action: nil)
    // Ohne diesen Schalter ist ein Muster ohne Platzhalter ein Teilstring:
    // „release.sh" fände dann auch „test-github-release.sh".
    let exactCheckbox = NSButton(checkboxWithTitle: tr("Genauer Name", "Exact Name"),
                                 target: nil, action: nil)
    // Das Kürzel steht IM Titel: AppKit zeigt keinen Hinweis auf den
    // Tastaturmonitor, der Cmd+Return abfängt.
    let openButton = NSButton(title: tr("Alle in Favenio ↗ ⌘↩", "All in Favenio ↗ ⌘↩"),
                              target: nil, action: nil)
    let resumeButton = NSButton(title: tr("Fortsetzen", "Continue"), target: nil, action: nil)
    let infoLabel = NSTextField(labelWithString: QuickController.hint)
    let spinner = NSProgressIndicator()
    let scrollView = NSScrollView()
    // Aufklapp-Schalter für die seltener gebrauchten Filter — Bildmaße,
    // Größe, Datum, Ausschlüsse, weitere Begriffe —, wie „Weitere Filter"
    // in der Haupt-App. Zugeklappt gewinnt das Panel Trefferzeilen; der
    // Zustand überlebt den Neustart (`filtersExpandedKey`).
    lazy var filters = FilterDisclosure(
        defaultsKey: Self.filtersExpandedKey, baseTitle: tr("Weitere Filter", "More Filters"),
        filterView: filterView, pixelFields: pixelFields)
    var sizeRow = NSStackView()
    static let filtersExpandedKey = "FavenioQuick.filters.expanded"

    var searchRoots = [NSHomeDirectory()]
    var lastSearchConfiguration: SearchConfiguration?
    var searchRoot: String {
        get { SearchRoots(searchRoots).single ?? SearchRoots(searchRoots).title }
        set { searchRoots = [newValue] }
    }
    var manualSearchRoots: [String]?
    var displayedSearchRoots: [String]?
    var rootsEditor: SearchRootsEditor?
    var seenHitIdentities: Set<HitIdentity> = []
    var selectedSearchRoots: [String]? {
        manualSearchRoots ?? rootsForScopeItem(scopePopup.selectedItem) ?? displayedSearchRoots
    }
    func rootsForScopeItem(_ item: NSMenuItem?) -> [String]? {
        if let paths = item?.representedObject as? [String] { return paths }
        return (item?.representedObject as? String).map { [$0] }
    }
    var searching = false

    var scopeFinderFolders: [String] = []   // Finder-Fenster (async geladen)
    private let finderScopeRefresh: FinderScopeRefresh
    private let finderMenuRequest = FinderMenuRequest()
    var userPickedScope = false             // hat der Nutzer selbst gewählt?
    // Steht die Antwort des Finders für DIESE Aktivierung schon fest? Solange
    // nicht, ist der Suchbereich unbekannt — und eine Suche darf nicht
    // ersatzweise im Benutzerordner loslaufen (genau das suchte im falschen
    // Ordner, ohne es zu sagen).
    var scopeResolved = false
    var scopeProblem: String?               // warum kein Finder-Ordner da ist
    /// Hinweis zum letzten Suchlauf: Der Finder hat sich gemeldet, nachdem
    /// die Suche schon im Ersatzordner lief. `scopeProblem` ist dann nil (es
    /// gibt ja kein Problem mehr), der Hinweis muss trotzdem stehen bleiben —
    /// sonst überschreibt ihn das nächste Trefferpaket und man sieht nie, dass
    /// woanders gesucht wurde. Wird von startSearch() zurückgesetzt.
    ///
    /// Gemerkt werden nur die beiden Pfade, NICHT der fertige Satz: Die Zeile
    /// wird auch nach dem Ende der Suche noch einmal gezeigt (finish() und die
    /// Zeitpause beenden die Suche vorher), und ein gespeichertes „Suche
    /// läuft in …" behauptete dort weiter, es liefe noch. Den Text baut
    /// runScopeNoteText() aus dem aktuellen Zustand.
    var runScopeMismatch: (searched: String, finder: String)?
    var scopeDenied = false                 // Automation ausdrücklich verboten
    var deniedAlertShown = false            // Hinweis höchstens einmal pro Start
    var queuedQuery = false                 // Suche wartet auf den Suchbereich
    var scopeWaitTimer: Timer?
    /// So lange wartet eine Suche höchstens auf den Finder-Ordner; danach
    /// läuft sie im Ersatzordner — mit sichtbarem Hinweis.
    static let scopeWaitLimit: TimeInterval = 2.0

    // Debounce + Abbruch: nach der letzten Taste 0,6 s warten, dann suchen;
    // Weitertippen bricht den laufenden favenio.py-Prozess ab. Nur das
    // Ergebnis der AKTUELLEN Generation zählt.
    var debounceTimer: Timer?
    var flushTimer: Timer?
    var runningSearch: SearchRunner?
    var searchGeneration = 0
    var hasSearched = false
    var resumePipe: Pipe?
    var searchOutcomeText: String?

    #if FAVENIO_SELFTEST
    struct HandoffWorkspace {
        let application: URL
        let openURL: (URL) -> Bool
        let openApplication: (URL, NSWorkspace.OpenConfiguration, (Error?) -> Void) -> Void
        var openTargetedURL: (URL, URL, (Error?) -> Void) -> Void = { _, _, _ in }
        var terminate: () -> Void = {}
    }
    var handoffWorkspaceForSelfTest: HandoffWorkspace?
    #endif

    init(finderScopeRefresh: FinderScopeRefresh = FinderScopeRefresh()) {
        self.finderScopeRefresh = finderScopeRefresh
        super.init()
    }

    // ---------- App-Lebenszyklus ----------

    /// Der systemweite Dienst funktioniert auch vor dem ersten App-Start.
    /// Das Kürzel verwaltet macOS, ohne globales Mitlesen der Tastatur.
    @objc func openQuickSearch(_ pasteboard: NSPasteboard, userData: String?,
                               error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        showWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        installMainMenu(appName: tr("Favenio Schnellsuche", "Favenio Quick Search"), includeClose: true)
        installUpdateMenuItem(updaterController: updaterController)
        buildWindow()
        installSearchRootsMenu(target: self, action: #selector(editSearchRoots))
        if CommandLine.arguments.contains("--control-test-host"),
           let root = ProcessInfo.processInfo.environment["FAVENIO_TEST_SCOPE"],
           root.hasPrefix("/"), FileManager.default.fileExists(atPath: root) {
            scopeResolved = true
            rebuildScopePopup()
            scopePopup.addItem(withTitle: abbreviateHome(root))
            scopePopup.lastItem?.representedObject = root
            scopePopup.select(scopePopup.lastItem)
            userPickedScope = true
            manualSearchRoots = [root]
        }
        showWindow()
        // Beim allerersten Start ist die App noch im Launch-Handshake —
        // NSApp.activate verpufft dann. Ein zweites Aktivieren im nächsten
        // Runloop-Durchlauf holt das Fenster zuverlässig nach vorn.
        DispatchQueue.main.async { [weak self] in self?.showWindow() }

        // Tastatur: Esc (leeres Feld) beendet; Cmd+Return öffnet die Haupt-App;
        // Leertaste in der Trefferliste zeigt die QuickLook-Vorschau.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            // Das Ereignis muss aus dem SUCHFENSTER kommen, und das muss das
            // Tastaturfenster sein. Ein lokaler Monitor feuert auch, während
            // ein NSAlert in runModal() läuft: Beim allerersten Start
            // beendete ⎋ im Hinweis zur Finder-Freigabe die ganze App, statt
            // den Dialog zu schließen (Review-Fund 2026-09-03). Dieselbe
            // Wache wie im Tastaturmonitor der Haupt-App.
            guard let self,
                  event.window === self.window,
                  self.window.isKeyWindow
            else { return event }
            let modifiers = plainModifiers(of: event)
            if event.keyCode == 53, modifiers.isEmpty {    // 53 = Escape
                // Zuerst ein laufendes Auspacken abbrechen.
                if self.cancelMaterializations() { return nil }
                // Die Vorschau ist nicht das Tastaturfenster (siehe
                // togglePreview) und kann sich deshalb nicht selbst
                // schließen: ⎋ schließt zuerst sie, erst ein leeres Suchfeld
                // beendet die App.
                if self.closeOpenPreview() { return nil }
                if self.field.stringValue.isEmpty {
                    NSApp.terminate(nil)
                    return nil
                }
                return event
            }
            if event.keyCode == 36,                        // 36 = Return
               modifiers == .command,
               // Wie startSearch() und openInMainApp(): eine reine Maßsuche
               // ist eine vollständige Frage. Auf das Suchfeld allein zu
               // prüfen ließ ⌘↩ dort kommentarlos ins Feld durchfallen.
               !self.field.stringValue.trimmingCharacters(
                    in: .whitespaces).isEmpty || self.searchConfiguration.hasPositiveFilter {
                // Auch vor dem ersten Treffer sinnvoll: Die Haupt-App setzt
                // die Suche mit `continue=1` selbst fort. So fällt ⌘↩ während
                // des Debounce-Fensters nicht kommentarlos ins Suchfeld durch.
                self.openInMainApp()
                return nil
            }
            if modifiers.isEmpty, [36, 76].contains(event.keyCode), self.resultListHasFocus,
               !self.selectedHitIndices.isEmpty {
                self.contextRow = -1
                self.openSelected()
                return nil
            }
            if event.keyCode == 125, modifiers.isEmpty, self.window.firstResponder === self.field.currentEditor(),
               let row = self.tableRow(forHitIndex: 0) {
                self.window.makeFirstResponder(self.activeResultView)
                self.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                self.tableView.scrollRowToVisible(row)
                return nil
            }
            if event.keyCode == 49, modifiers.isEmpty,     // 49 = Leertaste
               self.resultListHasFocus {
                self.contextRow = -1
                self.togglePreview()
                return nil
            }
            return event
        }

        // Einmaliger Hinweis auf Festplattenvollzugriff (weniger Nachfragen
        // beim Durchsuchen geschützter Ordner).
        if !CommandLine.arguments.contains("--control-test-host") {
            maybePromptFullDiskAccess(appName: tr("Favenio Schnellsuche", "Favenio Quick Search"))
        }
    }

    /// Erneuter Klick aufs Toolbar-Icon, während die App schon läuft.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return true
    }

    /// App ist vorderste geworden → JETZT den Finder abfragen: nur so zeigt
    /// TCC den Automations-Consent-Dialog. Läuft im Hintergrund (kein Hang).
    /// Jede Aktivierung fragt neu, denn inzwischen kann ein anderes
    /// Finder-Fenster vorn sein; bis die Antwort da ist, gilt der Suchbereich
    /// als unbekannt.
    func applicationDidBecomeActive(_ notification: Notification) {
        if CommandLine.arguments.contains("--control-test-host") { return }
        finderMenuRequest.cancel()
        scopeResolved = false
        // Ein Finder-Ordner der vorigen Aktivierung ist keine gültige
        // Antwort für die neue. Bleibt die Abfrage aus oder scheitert sie,
        // muss das Menü auf die gemeinsamen Ersatzordner fallen.
        scopeFinderFolders = []
        finderScopeRefresh.refresh(forActivation: true) { [weak self] outcome in
            self?.applyScopeOutcome(outcome)
        }
        rebuildScopePopup()
    }

    /// Fenster geschlossen (roter Knopf / Cmd+W) → App beenden.
    ///
    /// Die Prüfung auf das eigene Fenster ist Pflicht: Der Controller ist
    /// AUCH Delegat des Quick-Look-Panels — `HitListController` setzt
    /// `panel.delegate = self`, und `QLPreviewPanelDelegate` erbt
    /// `NSWindowDelegate`. Ein `QLPreviewPanel` meldet sein `orderOut` als
    /// `windowWillClose` (am 2026-09-10 gegen das echte Panel gemessen; ein
    /// gewöhnliches `NSWindow` tut das nicht). Ohne die Prüfung beendete
    /// deshalb JEDES Schließen der Vorschau die ganze App: die Leertaste ein
    /// zweites Mal, ⎋, `previewPanel(_:handle:)` — und schlimmstenfalls der
    /// nächste Tastendruck im Suchfeld, weil `clearHits()` die Vorschau
    /// schließt.
    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        folderComparison.stop()
        duplicateCheckController.stopForTermination()
        searchActions.stopForTermination()
        filterView.stopDateEditorForTermination()
        criteriaControl.stopForTermination()
        resultFilter.stopForTermination()
        cancelSearch()
        SearchRunner.stopForTermination()
        thumbnailController?.loader.cancelAll(clearCache: true)
        cleanupMaterializedHits()
    }

    // ---------- Aufbau ----------

    func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0,
                                width: Self.windowWidth,
                                height: Self.windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.minSize = NSSize(width: 520, height: 240)
        window.title = "FavenioQuick"
        window.titleVisibility = .visible
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        guard let content = window.contentView else { return }

        // Suchfeld: höher, eingefärbt, ohne Fokusrahmen.
        field.placeholderString = tr("Favenio-Schnellsuche…", "Favenio Quick Search…")
        field.font = NSFont.systemFont(ofSize: 18)
        field.focusRingType = .none
        field.drawsBackground = true
        field.backgroundColor = fieldFillColor()
        field.delegate = self       // controlTextDidChange → Debounce
        field.target = self
        field.action = #selector(fire)
        // Nur Return/Enter (bzw. die Lupe) löst die Action aus — NICHT jeder
        // Tastendruck (sonst suchte NSSearchField beim Tippen von selbst).
        field.sendsWholeSearchString = true
        field.sendsSearchStringImmediately = false
        field.setContentHuggingPriority(NSLayoutConstraint.Priority(1),
                                        for: .horizontal)

        // Suchbereich rechts neben dem Feld, in DERSELBEN Reihe.
        scopePopup.controlSize = .regular
        // Im Feld genügt der Ordnername. Im Menü bleiben vollständige
        // Pfade sichtbar, auch bei gleichnamigen Ordnern.
        (scopePopup.cell as? NSPopUpButtonCell)?.usesItemFromMenu = false
        (scopePopup.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingMiddle
        scopePopup.setContentHuggingPriority(.defaultLow,
                                             for: .horizontal)
        scopePopup.setContentCompressionResistancePriority(.defaultLow,
                                                           for: .horizontal)

        typeControl.controlSize = .small
        typeControl.font = NSFont.systemFont(ofSize: 11)
        typeControl.selectedSegment = 0
        typeControl.target = self
        typeControl.action = #selector(optionsChanged)

        modeControl.controlSize = .small
        modeControl.font = NSFont.systemFont(ofSize: 11)
        modeControl.selectItem(at: 0)
        modeControl.target = self
        modeControl.action = #selector(optionsChanged)
        for (field, placeholder) in [(minWidthField, "min"),
                                     (maxWidthField, "max"),
                                     (minHeightField, "min"),
                                     (maxHeightField, "max")] {
            field.controlSize = .small
            field.font = NSFont.systemFont(ofSize: 11)
            field.placeholderString = placeholder
            field.alignment = .right
            field.widthAnchor.constraint(equalToConstant: 48).isActive = true
            field.target = self
            field.action = #selector(optionsChanged)
            // Nur Return startet die Suche, nicht schon der Fokusverlust:
            // Sonst suchte ein Klick in die Trefferliste oder das Zuklappen
            // der Filter neu und löschte die sichtbaren Treffer. Eine
            // Änderung deckt `controlTextDidChange` mit der Entprellung ab.
            (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
            field.delegate = self
        }

        archivesCheckbox.setAccessibilityRole(.checkBox)
        archivesCheckbox.setAccessibilityIdentifier("searchArchives")
        archivesCheckbox.setAccessibilityLabel(archivesCheckbox.title)
        for checkbox in [archivesCheckbox, hiddenCheckbox, exactCheckbox] {
            checkbox.controlSize = .small
            checkbox.font = NSFont.systemFont(ofSize: 11)
            checkbox.state = .off        // Default: schnelle Namenssuche
            checkbox.target = self
            checkbox.action = #selector(optionsChanged)
        }

        // Merken, wenn der Nutzer den Suchbereich selbst umstellt (dann nicht
        // mehr automatisch aufs vorderste Finder-Fenster zurückspringen).
        scopePopup.requestMenu = { [weak self] in
            self?.prepareScopeMenu { [weak self] in
                guard let self, self.window.isKeyWindow, self.window.attachedSheet == nil else { return }
                self.scopePopup.showRefreshedMenu()
            }
        }
        scopePopup.autoenablesItems = false
        scopePopup.target = self
        scopePopup.action = #selector(scopeChanged)

        openButton.bezelStyle = .rounded
        openButton.controlSize = .small
        openButton.font = NSFont.systemFont(ofSize: 11)
        openButton.target = self
        openButton.action = #selector(openInMainApp)
        openButton.isEnabled = false        // erst wenn es Treffer gibt
        openButton.toolTip = tr(
            "Öffnet dieselbe Suche in Favenio (⌘↩). Bisherige Treffer sind sofort sichtbar (bis 8 MiB, ausgewählte zuerst).",
            "Opens the same search in Favenio (⌘↩). Matches found so far appear immediately (up to 8 MiB, selected first)."
        )
        resumeButton.bezelStyle = .rounded
        resumeButton.controlSize = .small
        resumeButton.font = openButton.font
        resumeButton.target = self
        resumeButton.action = #selector(resumeSearch)
        resumeButton.toolTip = tr(
            "Diese Suche ab der Pause bis zum Ende fortsetzen.",
            "Continue this search from the pause until completion."
        )

        infoLabel.font = NSFont.systemFont(ofSize: 11)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        infoLabel.setContentCompressionResistancePriority(.defaultLow,
                                                          for: .horizontal)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        onFinderColumnsShown = { [weak self] in self?.filterView.finderMetadata = true; self?.filters.refreshTitle() }
        buildTable()

        // Reihen als horizontale Stacks, außen ein vertikaler Stack. Die
        // Breiten-Constraints halten alles sauber in Reihen (frühere
        // NSStackView-Überlappung kam vom fehlenden Breiten-Anker).
        let searchRow = NSStackView(views: [field, scopePopup, actionsButton])
        searchRow.orientation = .horizontal
        searchRow.spacing = 8
        searchRow.alignment = .centerY
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let optionsRow = NSStackView(views: [modeControl, archivesCheckbox, spacer,
                                             filters.disclosureButton, filters.titleButton])
        optionsRow.spacing = 8
        optionsRow.setCustomSpacing(2, after: filters.disclosureButton)
        optionsRow.alignment = .centerY
        let advancedOptions = NSStackView(views: [typeControl, hiddenCheckbox, exactCheckbox, fuzzyCheckbox])
        fuzzyCheckbox.controlSize = .small
        exactCheckbox.action = #selector(toggleExact)
        let statusRow = NSStackView(views: [spinner, infoLabel, resumeButton, openButton])
        statusRow.spacing = 6
        statusRow.alignment = .centerY
        resumeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        resumeButton.isHidden = true

        // Schmale Maßzeile: „px  B [min]–[max]  H [min]–[max]".
        func smallLabel(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.font = NSFont.systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            return label
        }
        sizeRow = NSStackView(views: [
            smallLabel("px"), smallLabel(tr("B", "W")), minWidthField,
            smallLabel("–"), maxWidthField, smallLabel(tr("H", "H")), minHeightField,
            smallLabel("–"), maxHeightField,
        ])
        sizeRow.orientation = .horizontal
        sizeRow.spacing = 4
        sizeRow.alignment = .centerY
        sizeRow.setCustomSpacing(12, after: sizeRow.views[0])
        sizeRow.setCustomSpacing(12, after: sizeRow.views[4])

        filterView.onChange = { [weak self] in
            self?.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            self?.filters.refreshTitle()
        }
        criteriaControl.onChange = { [weak self] in
            self?.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        }
        resultFilter.compact()
        contentPreviewView.onRestart = { [weak self] in self?.startSearch() }
        let results = SearchResultsPreviewView(results: scrollView, finderMetadata: finderMetadataView,
                                               contentPreview: contentPreviewView, compact: true)
        resultHint.install(in: scrollView)
        let resultTools = NSStackView(views: [resultFilter.view, resultGrouping.view])
        resultTools.orientation = .horizontal
        resultTools.alignment = .centerY
        resultTools.spacing = 8
        resultFilter.view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let outer = NSStackView(views: [searchRow, optionsRow, filters.activeFilters, advancedOptions, criteriaControl, sizeRow,
                                        filterView, resultTools, results, statusRow])
        // Erst NACH dem Einhängen in den Stack verstecken: `NSStackView(views:)`
        // hängt eine schon versteckte Ansicht sichtbar ein.
        filters.criteria = criteriaControl
        filters.advancedTypeControl = typeControl
        filterView.showsOCR = selectedMode == .document
        filters.extraViews = [sizeRow, advancedOptions, criteriaControl]
        filters.extraOptions = [hiddenCheckbox, exactCheckbox, fuzzyCheckbox]
        fuzzyCheckbox.toolTip = tr("Name mit bis zu zwei Tippfehlern, 3 bis 128 Zeichen.", "Allow up to two typos in a name, 3 to 128 characters.")
        fuzzyCheckbox.target = self
        fuzzyCheckbox.action = #selector(toggleFuzzy)
        actionsButton.populate = { [weak self] menu in
            guard let self else { return }
            self.addCommonActions(to: menu)
        }
        filters.restoreSavedState()
        resultFilter.refresh()
        outer.orientation = .vertical
        outer.spacing = 8
        outer.alignment = .leading
        outer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(outer)

        // Die Trefferliste füllt den restlichen Platz (Fenster ist resizable);
        // deshalb niedrige vertikale Hugging-Priorität und Boden-Anker.
        scrollView.setContentHuggingPriority(NSLayoutConstraint.Priority(1),
                                             for: .vertical)
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            outer.leadingAnchor.constraint(equalTo: content.leadingAnchor,
                                           constant: 12),
            outer.trailingAnchor.constraint(equalTo: content.trailingAnchor,
                                            constant: -12),
            outer.bottomAnchor.constraint(equalTo: content.bottomAnchor,
                                          constant: -12),
            searchRow.widthAnchor.constraint(equalTo: outer.widthAnchor),
            optionsRow.widthAnchor.constraint(equalTo: outer.widthAnchor),
            criteriaControl.widthAnchor.constraint(equalTo: outer.widthAnchor),
            statusRow.widthAnchor.constraint(equalTo: outer.widthAnchor),
            filters.activeFilters.widthAnchor.constraint(equalTo: outer.widthAnchor),
            sizeRow.widthAnchor.constraint(equalTo: outer.widthAnchor),
            filterView.widthAnchor.constraint(equalTo: outer.widthAnchor),
            resultTools.widthAnchor.constraint(equalTo: outer.widthAnchor),
            results.widthAnchor.constraint(equalTo: outer.widthAnchor),
            results.heightAnchor.constraint(greaterThanOrEqualToConstant: 100),
            field.heightAnchor.constraint(equalToConstant: 32),
            field.widthAnchor.constraint(greaterThanOrEqualTo: searchRow.widthAnchor, multiplier: 0.48),
            scopePopup.widthAnchor.constraint(lessThanOrEqualTo: searchRow.widthAnchor, multiplier: 0.43),
            scopePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
        ])

        // Die obere Kante bleibt beim Tippen und beim Aufklappen stehen.
        windowViewport = SearchWindowViewport(window: window)
        filters.expansionChanged = { [weak self] _ in self?.fitQuickWindow() }
        fitQuickWindow()
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            window.setFrameTopLeftPoint(NSPoint(
                x: visible.midX - Self.windowWidth / 2,
                y: visible.maxY - 120))
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if notification.object as? NSWindow === window { userSizedWindow = true }
    }

    private func fitQuickWindow() {
        guard !userSizedWindow, let window, !window.styleMask.contains(.fullScreen),
              !window.inLiveResize, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let height = (showsFullList ? 520 : Self.windowHeight) + (filters.isExpanded ? 320 : 0)
        var frame = window.frame
        let top = frame.maxY
        frame.size.height = min(visible.height, window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 1, height: height)).height)
        frame.origin.y = min(visible.maxY - frame.height, max(visible.minY, top - frame.height))
        if abs(frame.height - window.frame.height) > 1 { window.setFrame(frame, display: window.isVisible) }
    }

    func buildTable() {
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        configureResultColumns(compact: true)
        tableView.allowsColumnResizing = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelection = true
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.target = self
        tableView.doubleAction = #selector(openSelected)

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.borderType = .bezelBorder
        installThumbnails(in: scrollView, compact: true)
    }

    /// Feld-Füllfarbe je nach Erscheinungsbild: im Dark Mode etwas HELLERES
    /// Grau, im Light Mode etwas DUNKLERES Hellgrau — hebt das Feld dezent ab.
    func fieldFillColor() -> NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua])
                == .darkAqua
            return dark ? NSColor(white: 0.28, alpha: 1)
                        : NSColor(white: 0.90, alpha: 1)
        }
    }

    func showWindow() {
        updateScope()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeFirstResponder(field)
    }

    // ---------- Suchbereich (Finder-Fenster / Ordner) ----------

    /// Den Platzhalter „wird ermittelt…" auszuwählen ist keine eigene Wahl —
    /// sonst folgte die App danach nicht mehr dem vordersten Finder-Fenster.
    @objc func scopeChanged() {
        if searchActions.handleFavoriteControl(scopePopup.selectedItem) { rebuildScopePopup(); return }
        if scopePopup.selectedItem?.identifier?.rawValue == "editSearchRoots" {
            editSearchRoots()
            return
        }
        guard let roots = rootsForScopeItem(scopePopup.selectedItem) else { return }
        searchActions.cancelFinderTemplate()
        let changed = SearchRoots(roots).bytes != SearchRoots(searchRoots).bytes
        let hadWarning = scopeProblem != nil || runScopeMismatch != nil
        manualSearchRoots = roots
        userPickedScope = true
        displayedSearchRoots = roots
        refreshScopeLabel()
        scopeProblem = nil
        scopeDenied = false
        // Nur eine ausdrückliche Auswahl darf den Suchlauf wechseln. Das
        // bloße Öffnen des Menüs aktualisiert ausschließlich die Vorschläge.
        if queuedQuery || debounceTimer != nil || (hasSearched && (changed || hadWarning)) {
            startSearch()
        } else if hadWarning {
            showSearchInfo(Self.hint)
        }
    }

    @objc func editSearchRoots() {
        guard let window, window.attachedSheet == nil, rootsEditor == nil else { return }
        let editor = SearchRootsEditor(paths: manualSearchRoots ?? selectedSearchRoots ?? searchRoots)
        rootsEditor = editor
        rebuildScopePopup()
        editor.present(on: window) { [weak self] paths in
            guard let self else { return }
            self.rootsEditor = nil
            guard let paths else { return }
            self.cancelSearch(); self.clearHits()
            self.manualSearchRoots = paths; self.userPickedScope = true
            self.scopeProblem = nil; self.scopeDenied = false
            self.rebuildScopePopup()
            self.startSearch()
        }
    }

    func prepareScopeMenu(_ present: @escaping () -> Void) {
        finderMenuRequest.open(refresh: { reply in
            finderScopeRefresh.refresh(forActivation: true, reply: reply)
        }, present: { [weak self] outcome in
            guard let self else { return }
            if let outcome {
                self.applyScopeOutcome(outcome)
            } else {
                self.scopeFinderFolders = []
                self.scopeResolved = false
                self.rebuildScopePopup()
                if self.userPickedScope {
                    self.scopePopup.insertItem(withTitle: "", at: 0)
                }
                if let first = self.scopePopup.itemArray.first {
                    self.finderMenuRequest.reserve(first) { _, _ in }
                }
            }
            present()
        }, late: { [weak self] outcome in
            self?.applyScopeOutcome(outcome)
        })
    }

    func updateScope() {
        rebuildScopePopup()
    }

    func rebuildScopePopup() {
        let previous = manualSearchRoots.flatMap { SearchRoots($0).single }
            ?? rootsForScopeItem(scopePopup.selectedItem).flatMap { SearchRoots($0).single }
            ?? displayedSearchRoots.flatMap { SearchRoots($0).single }
        scopePopup.removeAllItems()
        var added = Set<Data>()
        func add(_ title: String, _ path: String) {
            guard added.insert(Data(path.utf8)).inserted else { return }
            scopePopup.addItem(withTitle: title)
            scopePopup.lastItem?.representedObject = path
            scopePopup.lastItem?.toolTip = abbreviateHome(path)
        }
        // Solange die Finder-Antwort aussteht, steht oben ein Platzhalter OHNE
        // Pfad. Damit ist der unbekannte Suchbereich sichtbar, und startSearch()
        // erkennt am fehlenden Pfad, dass es kurz warten muss.
        if let paths = manualSearchRoots, paths.count > 1 {
            scopePopup.addItem(withTitle: SearchRoots(paths).title)
            scopePopup.lastItem?.representedObject = paths
            scopePopup.lastItem?.toolTip = SearchRoots(paths).detail
        } else if !scopeResolved && manualSearchRoots == nil {
            scopePopup.addItem(withTitle: tr("Finder-Ordner wird ermittelt…", "Determining Finder folder…"))
            scopePopup.lastItem?.toolTip = tr(
                "Favenio fragt gerade den Finder nach dem vordersten Fenster.",
                "Favenio is asking Finder for the frontmost window."
            )
        }
        // Jeder Finder-Eintrag trägt den PFAD, nicht nur den Ordnernamen: Erst
        // damit sieht man, ob wirklich der gemeinte Ordner durchsucht wird —
        // „git" gibt es unter mehreren Elternordnern.
        for (index, path) in scopeFinderFolders.enumerated() {
            let shown = abbreviateHome(path)
            let label = index == 0
                ? (L10n.isGerman ? "Finder-Fenster: \(shown)" : "Finder Window: \(shown)")
                : shown
            add(label, path)
        }
        for path in searchActions.favoriteFolders { add("★ " + abbreviateHome(path), path) }
        for (title, path) in commonFolders() { add(title, path) }
        // Ein selbst gewählter Ordner bleibt wählbar, auch wenn sein
        // Finder-Fenster inzwischen zu ist — sonst spränge die Auswahl
        // kommentarlos auf den ersten Eintrag.
        if userPickedScope, let previous, !added.contains(Data(previous.utf8)) {
            add(abbreviateHome(previous), previous)
        }
        // Hat der Nutzer selbst gewählt, seine Auswahl halten; sonst den
        // ersten Eintrag (= vorderstes Finder-Fenster, sobald geladen).
        if (manualSearchRoots?.count ?? 0) > 1 { scopePopup.selectItem(at: 0) }
        else if userPickedScope, let previous,
           let item = scopePopup.itemArray.first(where: {
               ($0.representedObject as? String).map { Data($0.utf8) == Data(previous.utf8) } == true }) {
            // AppKit richtet das Menü an der ausgewählten Zeile aus. Stünde
            // sie weit unten, läge der aktuelle Finder-Ordner beim Öffnen
            // oberhalb des sichtbaren Ausschnitts. Beide zusammenhalten.
            let position = scopeFinderFolders.isEmpty ? 0 : 1
            if let menu = scopePopup.menu, menu.index(of: item) > position {
                menu.removeItem(item)
                menu.insertItem(item, at: position)
            }
            scopePopup.select(item)
        } else {
            scopePopup.selectItem(at: 0)
        }
        displayedSearchRoots = rootsForScopeItem(scopePopup.selectedItem)
        scopePopup.menu?.addItem(.separator())
        if let menu = scopePopup.menu {
            // Der Pop-up verwaltet seine Auswahl selbst. Die Spezialaktion
            // geht über scopeChanged, damit danach wieder ein Pfad gewählt ist.
            if let favorite = searchActions.addFavoriteControls(to: menu) {
                favorite.target = nil
                favorite.action = nil
            }
        }
        scopePopup.addItem(withTitle: tr("Suchbereiche bearbeiten…", "Edit Search Scopes…"))
        scopePopup.lastItem?.identifier = NSUserInterfaceItemIdentifier("editSearchRoots")
        refreshScopeLabel()
    }

    private func refreshScopeLabel() {
        guard let cell = scopePopup.cell as? NSPopUpButtonCell, !cell.usesItemFromMenu else { return }
        let paths = selectedSearchRoots ?? []
        let label: String
        if let path = SearchRoots(paths).single {
            label = (path as NSString).lastPathComponent
        } else {
            label = scopePopup.selectedItem?.title ?? ""
        }
        cell.menuItem = NSMenuItem(title: label, action: nil, keyEquivalent: "")
        let detail = paths.isEmpty ? label : SearchRoots(paths).detail
        scopePopup.toolTip = detail
        scopePopup.setAccessibilityLabel(tr("Suchbereich", "Search scope"))
        scopePopup.setAccessibilityHelp(detail)
    }

    /// Antwort des Finders verarbeiten. Wichtig: Ein Fehlschlag wird GEMELDET
    /// statt stillschweigend auf den Benutzerordner zurückzufallen.
    func applyScopeOutcome(_ outcome: FinderScopeOutcome) {
        let hadScopeWarning = scopeProblem != nil || runScopeNoteText() != nil
        if userPickedScope {
            scopeResolved = true
            scopeFinderFolders = outcome.folders
            rebuildScopePopup()
            return
        }
        scopeResolved = true
        scopeProblem = outcome.problemText
        runScopeMismatch = nil
        if case .denied = outcome { scopeDenied = true } else { scopeDenied = false }
        // FinderScopeOutcome liefert bei JEDEM Fehlschlag eine leere Liste.
        // So kann weder Timeout noch verweigerte Automation einen alten
        // Finder-Ordner aus einer früheren Aktivierung stehen lassen.
        scopeFinderFolders = outcome.folders
        rebuildScopePopup()


        if scopeProblem == nil, hasSearched, !userPickedScope,
           let front = scopeFinderFolders.first, !front.utf8.elementsEqual(searchRoot.utf8) {
            runScopeMismatch = (searched: searchRoot, finder: front)
        }
        let outcomePrefix = !searching && !(searchOutcomeText ?? "").isEmpty
            ? searchOutcomeText! + " " : ""
        if let problem = scopeProblem ?? runScopeNoteText() {
            showScopeProblem(outcomePrefix + problem)
        } else if searching {
            let runningText = L10n.isGerman
                ? "\(hits.count) Treffer — Suche läuft…"
                : "\(hits.count) \(hits.count == 1 ? "match" : "matches") — searching…"
            showSearchInfo(runningText, detail: searchRoot)
        } else if let summary = searchOutcomeText {
            showSearchInfo(summary, detail: summary + "\n" + searchRoot)
        } else if hadScopeWarning {
            showSearchInfo(Self.hint)
        }
        if scopeDenied { maybeReportDeniedAutomation() }

        // Auf den Suchbereich wartende Suche jetzt starten.
        if queuedQuery {
            queuedQuery = false
            scopeWaitTimer?.invalidate(); scopeWaitTimer = nil
            startSearch()
        }
    }

    /// Der Finder hat innerhalb der Wartezeit nicht geantwortet: Suche trotzdem
    /// starten, aber sagen, dass der Bereich nur der Ersatzordner ist.
    func scopeWaitExpired() {
        guard queuedQuery else { return }
        queuedQuery = false
        scopeResolved = true      // Platzhalter weg, sonst wartet es ewig
        // Wartet macOS gerade auf die Freigabe, ist „antwortet nicht" falsch —
        // dann steht der Dialog noch offen und die Antwort kommt danach.
        scopeProblem = finderAutomationConsentPending()
            ? tr("macOS fragt gerade nach der Finder-Freigabe.", "macOS is currently asking for Finder permission.")
            : tr("Finder-Ordner steht noch aus — Suchbereich nicht bestätigt.", "Finder folder still pending — search scope unconfirmed.")
        rebuildScopePopup()
        startSearch()
    }

    /// Der Hinweis auf den abweichenden Suchbereich — immer frisch aus dem
    /// AKTUELLEN Zustand formuliert, nie aus einem gemerkten Satz:
    ///
    /// * „Suche läuft" gilt nur, solange sie läuft. finish() und die
    ///   Zeitpause beenden den Lauf, bevor sie die Zeile neu setzen.
    /// * „Return sucht dort" gilt nur, solange der Suchbereich dem vordersten
    ///   Finder-Fenster folgt. Hat der Nutzer inzwischen selbst einen Ordner
    ///   gewählt, sucht Return dort — dann entfällt der Hinweis ganz.
    func runScopeNoteText() -> String? {
        guard let mismatch = runScopeMismatch, !userPickedScope
        else { return nil }
        let searched = abbreviateHome(mismatch.searched)
        let finder = abbreviateHome(mismatch.finder)
        if L10n.isGerman {
            return (searching ? "Suche läuft in " : "Gesucht wurde in ")
                + searched + " — Finder-Ordner ist " + finder + " (Return sucht dort)."
        }
        return (searching ? "Searching in " : "Searched in ")
            + searched + " — Finder folder is " + finder + " (Return searches there)."
    }

    /// Problemtext sichtbar (nicht grau) in die Info-Zeile schreiben.
    /// EINE Stelle für die Infozeile. Alle vier sichtbaren Eigenschaften
    /// werden immer zusammen gesetzt.
    ///
    /// Vorher schrieben die Statusmeldungen nur `stringValue`. Farbe und
    /// Umbruch setzten `cancelSearch()` und `flushPending()` zwar zurück, den
    /// TOOLTIP aber niemand: Eine erledigte Bereichswarnung blieb als
    /// Mouseover an einer harmlosen Zeile wie „12 Treffer — Suche läuft…"
    /// hängen. `detail` ist der ausführliche Text dahinter — bei laufender
    /// Suche der vollständige, nicht gekürzte Suchordner.
    override func refreshResultHint() {
        guard resultHint.superview != nil else { return }
        if scopeProblem != nil || queuedQuery || !resumeButton.isHidden { resultHint.isHidden = true; return }
        showResultHint(running: searching, finished: hasSearched, advanced: filters, field: field)
    }

    func showInfo(_ text: String, detail: String? = nil,
                  color: NSColor = .secondaryLabelColor,
                  lineBreak: NSLineBreakMode = .byTruncatingTail) {
        refreshResultHint()
        lastInfo = (text, detail, color, lineBreak)
        infoLabel.textColor = color
        infoLabel.lineBreakMode = lineBreak
        infoLabel.stringValue = text
        infoLabel.toolTip = detail
    }

    func showScopeProblem(_ problem: String) {
        let text = problem + (handoffIssue.map { " · " + $0 } ?? "")
        showInfo(text, detail: text, color: .systemOrange)
    }

    var handoffIssue: String?
    func showHandoffIssue(_ text: String, detail: String? = nil) {
        handoffIssue = text
        showInfo(text, detail: detail ?? text, color: .systemOrange)
    }
    func showSearchInfo(_ text: String, detail: String? = nil,
                        color: NSColor = .secondaryLabelColor,
                        lineBreak: NSLineBreakMode = .byTruncatingTail) {
        if let handoffIssue {
            let context = detail ?? text
            showInfo(handoffIssue, detail: handoffIssue + (context.isEmpty ? "" : "\n" + context),
                     color: .systemOrange)
        } else { showInfo(text, detail: detail, color: color, lineBreak: lineBreak) }
    }

    /// Verbotene Finder-Automation ist nichts, was man nur klein in die
    /// Info-Zeile schreibt: einmal pro Start ausdrücklich melden — mit dem Weg
    /// zur Freigabe und der Möglichkeit, das künftig zu lassen.
    func maybeReportDeniedAutomation() {
        let suppressKey = "FavenioSuppressAutomationAlert"
        if deniedAlertShown { return }
        if favenioPreferences.bool(forKey: suppressKey) { return }
        deniedAlertShown = true

        let alert = NSAlert()
        alert.messageText = tr("Finder-Ordner nicht abfragbar", "Cannot Query Finder Folder")
        alert.informativeText = tr("""
            macOS erlaubt der Schnellsuche nicht, den Finder nach dem \
            vordersten Fenster zu fragen. Deshalb kann Favenio den Ordner \
            nicht übernehmen, in dem du gerade bist — der Suchbereich muss \
            von Hand gewählt werden.

            Freigeben: Systemeinstellungen → Datenschutz & Sicherheit → \
            Automation → „Favenio Schnellsuche" → Finder aktivieren.
            """, """
            macOS does not allow Quick Search to ask Finder for the frontmost \
            window. Favenio therefore cannot pick up the folder you are \
            currently viewing — you must select the search scope manually.

            To enable: System Settings → Privacy & Security → Automation → \
            "Favenio Quick Search" → enable Finder.
            """)
        alert.addButton(withTitle: tr("Systemeinstellungen öffnen", "Open System Settings"))
        alert.addButton(withTitle: tr("Später", "Later"))
        alert.addButton(withTitle: tr("Nicht mehr melden", "Don't Ask Again"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            openAutomationSettings()
        case .alertThirdButtonReturn:
            favenioPreferences.set(true, forKey: suppressKey)
        default:
            break
        }
    }

    // ---------- Tippen → Debounce / Abbruch ----------

    /// Bei JEDER Textänderung: laufende Suche abbrechen und den 0,6-s-Timer
    /// neu starten. Verstummt das Tippen, sucht startSearch().
    func controlTextDidChange(_ obj: Notification) {
        cancelSearch()
        // Die angezeigten Treffer gehören zum ALTEN Suchtext und werden
        // deshalb sofort entwertet — nicht erst 0,6 s später in
        // startSearch(). In diesem Fenster hätten ⌘↩ und der Übergabeknopf
        // der Haupt-App sonst die alten Treffer als Startmenge zum bereits
        // neuen Suchtext übergeben; deren Pfade hätten dort über `seenHitIdentities`
        // sogar richtige Treffer der neuen Suche unterdrückt
        // (Review-Fund 2026-08-20).
        // `clearHits()` setzt die Infozeile bereits auf `Self.hint`; ein
        // zweiter Aufruf schriebe denselben Wert nur noch einmal
        // (Review-Fund 2026-08-21).
        clearHits()
        filters.refreshTitle()
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard validatePixelInputs() else { return }
        guard !query.isEmpty || searchConfiguration.hasPositiveFilter else {
            showsFullList = false
            fitQuickWindow()
            return
        }
        debounceTimer = Timer.scheduledTimer(
            withTimeInterval: Self.debounceInterval, repeats: false) {
            [weak self] _ in self?.startSearch()
        }
    }

    /// Return/Enter (oder Klick auf die Lupe): sofort suchen.
    @objc func fire() { startSearch() }

    /// Umschalten einer Suchoption startet dieselbe Suche neu.
    @objc func toggleFuzzy() {
        if fuzzyCheckbox.state == .on { exactCheckbox.state = .off }
        optionsChanged()
    }
    @objc func toggleExact() {
        if exactCheckbox.state == .on { fuzzyCheckbox.state = .off }
        optionsChanged()
    }
    @objc func optionsChanged() {
        if selectedMode != .name { fuzzyCheckbox.state = .off }
        fuzzyCheckbox.isHidden = selectedMode != .name
        filterView.showsOCR = selectedMode == .document
        filters.refreshTitle()
        if hits.isEmpty { updateSearchColumns(mode: selectedMode) }
        // Auch ein ungültiges Feld ohne Suchtext braucht eine Fehlermeldung.
        startSearch()
    }

    var searchConfiguration: SearchConfiguration {
        var configuration = SearchConfiguration()
        configuration.mode = selectedMode
        configuration.archives = archivesCheckbox.state == .on
        configuration.includeHidden = hiddenCheckbox.state == .on
        configuration.exact = exactCheckbox.state == .on
        configuration.fuzzyName = selectedMode == .name && fuzzyCheckbox.state == .on
        filterView.write(to: &configuration)
        configuration.pixelTexts = pixelFields.map { $0.stringValue }
        configuration.criteriaJSON = criteriaControl.queryJSON
        configuration.only = selectedOnly
        return configuration
    }

    var pixelFields: [NSTextField] {
        [minWidthField, maxWidthField, minHeightField, maxHeightField]
    }

    /// Kein Start und keine Übergabe darf ungültige sichtbare Grenzen ignorieren.
    @discardableResult
    func validatePixelInputs() -> Bool {
        let result = validatePixelFields(pixelFields)
        if let error = result.error {
            showInfo(error, detail: error, color: .systemRed)
            return false
        }
        return true
    }

    var selectedMode: SearchTextMode {
        SearchTextMode.allCases[
            max(0, min(SearchTextMode.allCases.count - 1,
                       modeControl.indexOfSelectedItem))]
    }

    /// CLI-Wert des sichtbaren Drei-Wege-Umschalters.
    var selectedOnly: String {
        ["both", "files", "dirs"][max(0, min(2,
            typeControl.selectedSegment))]
    }

    func cancelQueuedSearch() {
        debounceTimer?.invalidate(); debounceTimer = nil
        scopeWaitTimer?.invalidate(); scopeWaitTimer = nil
        if queuedQuery { spinner.stopAnimation(nil) }
        queuedQuery = false
    }

    /// Bricht die geplante und laufende Suche ab und entwertet alte Antworten.
    func cancelSearch() {
        cancelQueuedSearch()
        flushTimer?.invalidate(); flushTimer = nil
        searchGeneration += 1
        if runningSearch != nil { searchReportController.end("cancelled") }
        runningSearch?.cancel(); runningSearch = nil
        resumePipe = nil
        resumeButton.isHidden = true
        pending = []
        searching = false
        spinner.stopAnimation(nil)
    }

    /// Entwertet alle sichtbaren Daten der vorigen Anfrage gemeinsam. Beide
    /// Einstiege (Tippen und expliziter Suchstart) benutzen diese Funktion,
    /// damit Infozeile, Bereichshinweis und QuickLook nicht auseinanderlaufen.
    override var resultFilterRoot: String? { SearchRoots(searchRoots).single }
    override func flushResultFilterPending() { flushPending() }
    override func replaceFilteredHits(_ incoming: [Hit], keepingSelection selection: Set<HitIdentity>) {
        hits = incoming
        sortHits()
        reloadKeepingSelection(selection)
        openButton.isEnabled = resultFilter.sourceCount > 0
    }

    override func appendFilteredHits(_ incoming: [Hit], keepingSelection selection: Set<HitIdentity>) {
        appendStreamedHits(incoming, keepingSelection: selection) { selection, projectionCurrent in
            reloadKeepingSelection(selection, projectionCurrent: projectionCurrent)
        }
        openButton.isEnabled = resultFilter.sourceCount > 0
    }

    func clearHits() {
        searchActions.rememberPreviousSearch()
        thumbnailController?.prepareForNewSearch()
        handoffIssue = nil
        lastSearchConfiguration = nil
        searchReportController.reset()
        resultFilter.clearForSearch()
        hits = []
        seenHitIdentities = []
        openButton.isEnabled = false
        runScopeMismatch = nil
        skippedCount = 0
        hasSearched = false
        searchOutcomeText = nil
        previewURLs = []
        // Vorschau UND Dateiaktionen gehören zur alten Trefferliste. Die
        // gemeinsame Funktion setzt auch den gemerkten Ladezustand zurück.
        cancelMaterializations(reportCancellation: false)
        reloadKeepingSelection([])
        showInfo(Self.hint)
        closeOpenPreview()
    }

    // ---------- Suche starten (live, im Hintergrund) ----------

    func startSearch() {
        cancelSearch()   // sauberer Ausgangszustand; zählt Generation hoch
        clearHits()
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        // Ohne Suchbegriff nur mit Maß- oder Faktenfilter — „alle Bilder über 1000 px".
        guard validatePixelInputs() else { return }
        guard !query.isEmpty || searchConfiguration.hasPositiveFilter else { return }

        // Der ausgewählte Eintrag trägt keinen Pfad → der Finder-Ordner steht
        // noch aus. Dann NICHT ersatzweise im Benutzerordner suchen, sondern
        // kurz warten; das ist sichtbar und endet spätestens nach
        // `scopeWaitLimit` (scopeWaitExpired sucht dann mit Hinweis weiter).
        guard let roots = selectedSearchRoots
        else {
            queuedQuery = true
            spinner.startAnimation(nil)
            showInfo(tr("Finder-Ordner wird ermittelt…", "Determining Finder folder…"))
            scopeWaitTimer = Timer.scheduledTimer(
                withTimeInterval: Self.scopeWaitLimit, repeats: false) {
                [weak self] _ in self?.scopeWaitExpired()
            }
            return
        }

        // Ein verschwundener Ordner ist ein genannter Fehler — der Kern
        // läse ihn sonst als Namensmuster (siehe searchRootProblem).
        if let problem = SearchRoots(roots).liveProblem {
            showInfo(problem, detail: SearchRoots(roots).detail, color: .systemRed)
            return
        }
        let generation = searchGeneration
        searching = true
        spinner.startAnimation(nil)
        // Immer sagen, WO gesucht wird — und warum es nicht der Finder-Ordner
        // ist, falls dessen Abfrage schiefging.
        searchRoots = roots
        let scope = SearchRoots(roots)
        if let problem = userPickedScope ? nil : scopeProblem {
            showScopeProblem(tr("Suche in ", "Searching in ") + scope.title + " — "
                             + problem)
        } else {
            showInfo(tr("Suche in ", "Searching in ") + scope.title + " …",
                     detail: scope.detail)
        }
        // Trefferliste ein paar Mal pro Sekunde nachziehen (nicht bei jedem
        // einzelnen Treffer neu zeichnen).
        flushTimer = Timer.scheduledTimer(withTimeInterval: 0.12,
                                          repeats: true) { [weak self] _ in
            self?.flushPending()
        }

        let frozenConfiguration = searchConfiguration.forNewRun()
        showSearchColumns(frozenConfiguration, query: query)
        lastSearchConfiguration = frozenConfiguration
        liveSearchPattern = query
        var configuration: [String: Any] = ["pattern": query, "options": frozenConfiguration.queryItems.map { ["name": $0.name, "value": $0.value ?? ""] }]
        if let single = scope.single { configuration["root"] = single }
        else { configuration["schemaVersion"] = 2; configuration["roots"] = roots }
        searchReportController.begin(configuration: configuration)
        guard let arguments = frozenConfiguration.arguments(
            pattern: query, roots: roots, progress: true)
        else {
            let problem = findCLI() == nil
                ? tr("favenio.py nicht gefunden.", "favenio.py not found.")
                : tr("Suchmuster oder Filter ungültig.", "Invalid search pattern or filters.")
            searchReportController.end("failed", exit: SearchExit(status: 2, reason: .exit, errorMessage: problem))
            finish(query: query, errorText: problem)
            return
        }
        searchActions.history.record(SearchActionQuery(pattern: query, roots: roots, configuration: frozenConfiguration))
        let run = SearchRunner()
        runningSearch = run
        hasSearched = true
        let input = Pipe()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        run.standardInput = input
        resumePipe = input
        var timedArguments = searchOutputArguments(arguments)
        timedArguments.insert("--quick-pause-after=\(initialSearchSeconds)", at: timedArguments.firstIndex(of: "--") ?? timedArguments.endIndex)
        run.start(arguments: timedArguments, onBatch: { [weak self, weak run] hits, progress in
            guard let self, let run, self.runningSearch === run,
                  generation == self.searchGeneration else { return }
            self.enqueueSearchHits(hits, scope: scope)
            if let progress { self.showProgress(path: progress) }
            if !self.resumeButton.isHidden { self.flushPending() }
        }, onReport: { [weak self, weak run] report in
            guard let self, let run, self.runningSearch === run, generation == self.searchGeneration else { return }
            self.searchReportController.accept(report)
            if report.state == "paused" {
                self.searching = false
                self.resumeButton.isHidden = false
                self.spinner.stopAnimation(nil)
                self.updateSearchStatus()
            }
        }, completion: { [weak self, weak run] exit in
            guard let self, let run, self.runningSearch === run,
                  generation == self.searchGeneration else { return }
            self.runningSearch = nil
            let failed = searchExitIsError(exit.status, reason: exit.reason)
            let errorText = failed ? searchFailureText(exit) : nil
            self.searchReportController.end(failed ? "failed" : "finished", exit: exit)
            self.skippedCount = exit.warningCount
            self.finish(query: query, errorText: errorText)
        })
    }

    /// Zeigt den gerade durchsuchten Ort dezent in der Info-Zeile. Steht dort
    /// eine Warnung zum Suchbereich, bleibt die stehen — sie ist wichtiger als
    /// der laufende Ort.
    func showProgress(path: String) {
        guard searching, hits.isEmpty, pending.isEmpty,
              (scopeProblem ?? runScopeNoteText()) == nil
        else { return }
        let documentProgress = path.hasPrefix("PDF-OCR · ") || path.hasPrefix("PDF-Textebene · ")
            || path.hasPrefix("PDF OCR · ") || path.hasPrefix("PDF text layer · ")
        showSearchInfo(tr("Durchsuche ", "Searching ") + abbreviateHome(path),
                 detail: documentProgress ? path : searchRoot, color: .tertiaryLabelColor,
                 lineBreak: documentProgress ? .byTruncatingTail : .byTruncatingMiddle)
    }

    func enqueueSearchHits(_ incoming: [Hit], scope: SearchRoots) {
        for original in incoming {
            guard let hit = scope.carrying(original), seenHitIdentities.insert(hit.identity).inserted else { continue }
            pending.append(hit)
        }
    }

    /// Neu laden und dabei dieselben Treffer wieder auswählen.
    ///
    /// AppKit hält die Auswahl bei `reloadData()` einer view-basierten Tabelle
    /// NICHT. Vorher tat das nur `flushPending()`; der Sortierklick lud einfach
    /// neu, und die Auswahl verschwand oder zeigte danach auf einen anderen
    /// Treffer — samt einer offenen Vorschau, die beim alten Treffer blieb
    /// (Review-Fund 2026-08-17).
    func reloadKeepingSelection(_ selectedIdentities: Set<HitIdentity>, projectionCurrent: Bool = false) {
        isRestoringSelection = true
        if !projectionCurrent { resultGrouping.rebuild() }
        tableView.deselectAll(nil)
        tableView.reloadData()
        if !selectedIdentities.isEmpty {
            let rows = tableRows(for: selectedIdentities)
            tableView.selectRowIndexes(rows, byExtendingSelection: false)
        }
        isRestoringSelection = false
        contextRow = -1
        // Eine offene Vorschau zeigt sonst weiter den Treffer der alten Zeile.
        refreshContentPreview()
        if !isAppendingStreamedHits, QLPreviewPanel.sharedPreviewPanelExists(),
           QLPreviewPanel.shared().isVisible {
            refreshPreview()
        }
        resultFilter.refresh()
    }

    func flushPending() {
        guard !pending.isEmpty else { return }
        let incoming = pending
        pending = []
        if resultFilter.isActive {
            resultFilter.append(incoming)
        } else {
            appendStreamedHits(incoming) { selection, projectionCurrent in
                reloadKeepingSelection(selection, projectionCurrent: projectionCurrent)
            }
        }
        if !showsFullList, resultFilter.sourceCount >= 4 {
            showsFullList = true
            fitQuickWindow()
        }
        openButton.isEnabled = resultFilter.sourceCount > 0
        updateSearchStatus()
    }

    func updateSearchStatus() {
        let paused = !resumeButton.isHidden
        let count = resultFilter.sourceCount
        let summary: String
        if paused {
            summary = L10n.isGerman
                ? "Pausiert · Weitere Treffer möglich (\(count) bisher)."
                : "Paused · More matches possible (\(count) so far)."
        } else {
            summary = L10n.isGerman
                ? "\(count) Treffer — Suche läuft…"
                : "\(count) \(count == 1 ? "match" : "matches") — searching…"
        }
        searchOutcomeText = paused ? summary : nil
        if let problem = scopeProblem ?? runScopeNoteText() {
            showScopeProblem(summary + " " + problem)
        } else {
            showSearchInfo(summary, detail: summary + "\n" + searchRoot)
        }
    }

    @objc func resumeSearch() {
        guard !resumeButton.isHidden, let input = resumePipe else { return }
        do {
            try input.fileHandleForWriting.write(contentsOf: Data([0x31]))
        } catch {
            cancelSearch()
            showInfo(tr("Fortsetzen fehlgeschlagen. Bitte die Suche neu starten.", "Failed to continue. Please restart the search."))
            return
        }
        resumeButton.isHidden = true
        searching = true
        spinner.startAnimation(nil)
        updateSearchStatus()
    }

    /// Wie viele Objekte der letzte Lauf überspringen musste. Ohne diese
    /// Zahl sieht ein Lauf, der ein kaputtes Archiv oder einen gesperrten
    /// Ordner auslassen musste, genauso vollständig aus wie einer, der
    /// alles gelesen hat.
    var skippedCount = 0

    /// Suche beendet: Endstand einschließlich der gesammelten Warnungen zeigen.
    func finish(query: String, errorText: String?) {
        flushPending()
        cancelSearch()
        openButton.isEnabled = resultFilter.sourceCount > 0
        if let errorText {
            searchOutcomeText = errorText
            // Der Grund ist oft länger als die Infozeile (etwa die fremde
            // Xcode-Lizenzzeile); der Tooltip zeigt ihn ganz.
            let previousIssue = handoffIssue
            handoffIssue = nil
            showInfo(errorText, detail: errorText + (previousIssue.map { "\n" + $0 } ?? ""))
            return
        }
        // Bei reinen Maß-/Faktenfiltern gibt es keinen Suchbegriff; „für „"" mit
        // leeren Anführungszeichen sagt dann nichts. Stattdessen nennt der
        // Satz die Filter, nach denen tatsächlich gesucht wurde.
        let criterion = query.isEmpty
            ? (searchConfiguration.filterSummary.isEmpty ? "" : " (\(searchConfiguration.filterSummary))")
            : (L10n.isGerman ? " für „\(query)“" : " for \"\(query)\"")
        let coverage = searchReportController.snapshot?.coverage == "withinRequestedScope"
            ? tr("Suchbereich durchsucht", "Search scope completed")
            : tr("Suche beendet · Abdeckung eingeschränkt", "Search finished · Limited coverage")
        let count = resultFilter.sourceCount
        let summary = count == 0
            ? SearchReportSnapshot.emptyResultText(for: searchReportController.snapshot)
            : (L10n.isGerman
                ? "\(coverage) · \(count) Treffer\(criterion)."
                : "\(coverage) · \(count) \(count == 1 ? "match" : "matches")\(criterion).")
                + skippedNote(skippedCount)
        searchOutcomeText = summary
        // Gerade wenn NICHTS gefunden wurde, muss ein unklarer Suchbereich
        // dabeistehen — sonst sucht man den Fehler beim Suchbegriff.
        if let problem = scopeProblem ?? runScopeNoteText() {
            showScopeProblem(summary.isEmpty ? problem : summary + " " + problem)
        } else {
            let searched = count == 0
                ? (L10n.isGerman ? "\nGesucht\(criterion) in \(searchRoot)." : "\nSearched\(criterion) in \(searchRoot).")
                : "\n" + searchRoot
            showSearchInfo(summary, detail: summary + searched)
        }
    }

    // ---------- Übergabe an die große GUI (auf Wunsch) ----------

    /// Button „Alle in Favenio ↗" bzw. Cmd+Return: die schon gefundenen
    /// Treffer an die Haupt-App übergeben, die sie sofort zeigt und die Suche
    /// vollständig fortsetzt (dort kann man sortieren und alle sehen).
    @objc func openInMainApp() {
        handoffIssue = nil
        guard validatePixelInputs() else { return }
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        // Dieselbe Bedingung wie startSearch(): eine reine Maßsuche ist eine
        // vollständige Frage und muss sich übergeben lassen. Sonst sind der
        // aktive Knopf „Alle in Favenio" und ⌘↩ dort wirkungslos.
        guard !query.isEmpty || searchConfiguration.hasPositiveFilter else { return }
        let configuration = (hasSearched ? lastSearchConfiguration : nil) ?? searchConfiguration.forNewRun()
        let roots: [String]
        if hasSearched {
            // Vorhandene Treffer gehören genau zu diesem laufenden/letzten
            // Suchpfad, auch wenn der Finder sich inzwischen gemeldet hat.
            roots = searchRoots
        } else if let selectedRoots = selectedSearchRoots {
            // ⌘↩ im Debounce-Fenster: Noch kein Quick-Lauf hat searchRoot
            // gesetzt, also den sichtbar gewählten Bereich übergeben.
            roots = selectedRoots
        } else {
            // Der Finder-Bereich ist noch unbekannt. Keinen Ersatzordner raten;
            // der Nutzer kann nach der Auflösung erneut übergeben.
            showHandoffIssue(tr("Finder-Ordner wird noch ermittelt…", "Still determining Finder folder…"))
            return
        }
        if let problem = SearchRoots.problem(roots) ?? quickHandoffInputProblem(query: query, root: SearchRoots(roots).single ?? "") {
            showHandoffIssue(problem, detail: problem)
            return
        }
        if let problem = SearchConfiguration.transportProblem(configuration.queryItems) {
            showHandoffIssue(problem, detail: problem)
            return
        }
        let seed = QuickHandoffSeed(resultFilter.unfilteredHits, selection: selectedHitIdentities())
        let finderSnapshots = seed.finderSnapshots
        let format = QuickHandoffFormat.forSending(configuration, rootCount: roots.count,
                                                   hasSelection: !seed.selection.isEmpty,
                                                   finderSnapshots: finderSnapshots)
        let mainAppURL = locateMainApp()
        let info = mainAppURL.flatMap { Bundle(url: $0)?.infoDictionary } ?? [:]
        if let feature = format.missingSupport(info, options: configuration, finderSnapshots: finderSnapshots) {
            showHandoffIssue(L10n.isGerman
                ? "Die Haupt-App unterstützt diese Übergabe nicht (\(feature)). Bitte beide Apps gemeinsam aktualisieren."
                : "The main app does not support this handoff (\(feature)). Please update both apps together.")
            return
        }
        let resultsFile: URL
        let dateResolution = searchReportController.snapshot?.object["dateResolution"].flatMap { DateRangeTransport.resolution($0) }
        do { resultsFile = try writeQuickHandoff(seed, selection: seed.selection,
                                               version: format.rawValue, roots: format.hasRoots ? roots : nil,
                                               configuration: format.hasFrozenOptions ? configuration : nil,
                                               dateResolution: format.hasFrozenOptions ? dateResolution : nil,
                                               continuingSearch: true) } catch {
            showHandoffIssue(tr("Konnte Treffer nicht zwischenspeichern.", "Could not stage hits for handoff."))
            return
        }
        cancelSearch()   // eigenen Suchlauf stoppen
        openMainApp(query: query, roots: roots, resultsFile: resultsFile, format: format, options: configuration, mainAppURL: mainAppURL)
    }

    func openMainApp(query: String, roots: [String], resultsFile: URL, format: QuickHandoffFormat,
                     options: SearchConfiguration, mainAppURL: URL?) {
        // Weg 1: URL-Schema — mit continue=1 setzt die große GUI die Suche
        // live fort (zeigt die übergebenen Treffer sofort). Optionen mitgeben, damit sie mit
        // denselben Einstellungen weitersucht.
        var components = URLComponents()
        components.scheme = "favenio"
        components.host = format.host
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "file", value: resultsFile.path),
            URLQueryItem(name: "continue", value: "1"),
        ] + options.queryItems
        if !format.hasRoots, let root = SearchRoots(roots).single { components.queryItems?.append(URLQueryItem(name: "root", value: root)) }
        guard let handoffURL = components.url,
              handoffURL.absoluteString.utf8.count <= maximumQuickURLBytes else {
            try? FileManager.default.removeItem(at: resultsFile)
            showInfo(tr("Konnte Ergebnisübergabe nicht erzeugen.", "Could not create results handoff."))
            return
        }
        func terminateAfterHandoff() {
            #if FAVENIO_SELFTEST
            handoffWorkspaceForSelfTest?.terminate()
            #else
            NSApp.terminate(nil)
            #endif
        }
        func finishHandoff(_ error: Error?) {
            DispatchQueue.main.async {
                if error == nil {
                    terminateAfterHandoff()
                } else {
                    try? FileManager.default.removeItem(at: resultsFile)
                    self.showInfo(tr("Favenio.app konnte nicht gestartet werden.", "Could not launch Favenio.app."))
                }
            }
        }
        if format.hasHeader, let appURL = mainAppURL {
            #if FAVENIO_SELFTEST
            handoffWorkspaceForSelfTest?.openTargetedURL(handoffURL, appURL, finishHandoff)
            #else
            NSWorkspace.shared.open([handoffURL], withApplicationAt: appURL,
                                    configuration: NSWorkspace.OpenConfiguration()) { _, error in
                finishHandoff(error)
            }
            #endif
            return
        }
        #if FAVENIO_SELFTEST
        let opened = handoffWorkspaceForSelfTest?.openURL(handoffURL) == true
        #else
        let opened = NSWorkspace.shared.open(handoffURL)
        #endif
        if opened {
            terminateAfterHandoff()
            return
        }
        // Weg 2 (Fallback): Favenio.app direkt starten. Derselbe strukturierte
        // URL-Datensatz reist als Argument mit; dadurch bleiben Wurzel,
        // Optionen und das Fortsetzen der Suche exakt wie im primären Weg.
        guard let appURL = mainAppURL else {
            try? FileManager.default.removeItem(at: resultsFile)
            showInfo(tr(
                "Favenio.app nicht gefunden — bitte einmal manuell starten.",
                "Favenio.app not found — please launch it manually once."
            ))
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        // Argumente erreichen zuverlässig nur eine neue App-Instanz. Der
        // Fallback wird ausschließlich gebraucht, wenn die registrierte
        // URL-Zuordnung versagt hat; eine zweite Instanz ist dann der sichere
        // Weg, den Datensatz trotzdem zuzustellen.
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--handoff-url", handoffURL.absoluteString]
        #if FAVENIO_SELFTEST
        handoffWorkspaceForSelfTest?.openApplication(appURL, configuration, finishHandoff)
        #else
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
            finishHandoff(error)
        }
        #endif
    }

    /// Die große Favenio.app finden: über die Bundle-ID (LaunchServices)
    /// oder als Nachbarin im selben Ordner wie diese App.
    func locateMainApp() -> URL? {
        #if FAVENIO_SELFTEST
        return handoffWorkspaceForSelfTest?.application
        #else
        if let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "local.favenio") {
            return url
        }
        let sibling = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("Favenio.app")
        if FileManager.default.fileExists(atPath: sibling.path) {
            return sibling
        }
        return nil
        #endif
    }

    // ---------- Trefferliste (Anzeige + Öffnen) ----------

    func numberOfRows(in tableView: NSTableView) -> Int { resultTableRowCount }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        resultGrouping.projection.group(at: row) != nil
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        hitIndex(forTableRow: row) != nil
    }

    func tableView(_ tableView: NSTableView,
                   viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        if let header = resultGrouping.header(at: row) { return header }
        // Zellbau samt Bereichsprüfung in der Basisklasse.
        guard let column = tableColumn,
              let cell = hitCell(tableView, column: column, row: row)
        else { return nil }
        guard let index = hitIndex(forTableRow: row) else { return nil }
        let hit = hits[index]
        renderResultColumn(column, cell: cell, hit: hit) { value in
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            cell.textField?.font = font
            return formatDateColumn(value, stage: dateColumnStage(forWidth: column.width - 8, font: font))
        }
        return cell
    }

    /// Header-Klick: Trefferliste nach Name oder Pfad sortieren.
    func tableView(_ tableView: NSTableView,
                   sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        let selectedIdentities = selectedHitIdentities()
        sortHits()
        reloadKeepingSelection(selectedIdentities)
    }

    /// Zeilen, auf die sich eine Aktion bezieht: die geklickte Zeile, sonst
    /// die Auswahl.
    /// Was sich nicht öffnen ließ, steht in der Infozeile.
    override func presentActionIssue(summary: String, detail: String?) {
        let previousIssue = handoffIssue
        handoffIssue = nil
        showInfo(summary, detail: (detail ?? summary) + (previousIssue.map { "\n" + $0 } ?? ""))
    }

    /// Was showInfo() zuletzt geschrieben hat — die Infozeile wird nur
    /// dort angefasst (Wächter-Test), gelesen wird deshalb hier.
    typealias InfoState = (text: String, detail: String?, color: NSColor,
                           lineBreak: NSLineBreakMode)
    var lastInfo: InfoState = (QuickController.hint, nil,
                               .secondaryLabelColor, .byTruncatingTail)
    /// Ladezustand des Auspackens in der Infozeile. Die Zeile ist nicht aus
    /// dem Zustand formuliert; deshalb wird gemerkt, was vorher dort stand,
    /// und nach dem Auspacken wiederhergestellt — sofern inzwischen nichts
    /// anderes hingeschrieben wurde.
    private var infoBeforeMaterializing: InfoState?

    override func presentMaterializationState() {
        if isMaterializing {
            if infoBeforeMaterializing == nil {
                infoBeforeMaterializing = lastInfo
                showInfo(Self.materializingNote)
            }
            return
        }
        guard let previous = infoBeforeMaterializing else { return }
        infoBeforeMaterializing = nil
        if lastInfo.text == Self.materializingNote {
            showInfo(previous.text, detail: previous.detail,
                     color: previous.color, lineBreak: previous.lineBreak)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRestoringSelection else { return }
        contextRow = -1
        refreshContentPreview()
        if QLPreviewPanel.sharedPreviewPanelExists(),
           QLPreviewPanel.shared().isVisible {
            refreshPreview()
        }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let index = hitIndex(forTableRow: row) else { return nil }
        return hitPasteboardWriter(index)
    }

    // ---------- Rechtsklick-Menü (Öffnen / Öffnen mit / …) ----------

    func menuNeedsUpdate(_ menu: NSMenu) { populateHitMenu(menu) }
}
