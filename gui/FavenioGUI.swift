// Favenio.app — die große GUI im EasyFind-Stil.
//
// Aufbau: Suchfeld + Ordnerwahl + Optionen oben, darunter die Trefferliste.
// Die Suche läuft als Unterprozess (favenio.py --json) und streamt ihre
// Treffer live in die Tabelle. Aus der Liste heraus geht:
//   - Doppelklick        → Datei öffnen (Archiv-Einträge werden erst
//                          per --extract in einen Temp-Ordner ausgepackt)
//   - Rechtsklick        → Öffnen / Öffnen mit… / Im Finder zeigen /
//                          Pfad kopieren
//   - Drag & Drop        → Datei in den Finder oder andere Apps ziehen
//
// Außerdem versteht die App das URL-Schema favenio://results?file=…&q=…
// sowie das Startargument --handoff-url —
// darüber liefert die Schnellsuche (FavenioQuick.app) ihre Treffer an.

import AppKit
import Quartz   // QLPreviewPanel (QuickLook-Vorschau)

#if !FAVENIO_SELFTEST
@main
struct FavenioApp {
    static func main() {
        L10n.syncCoreLanguage()
        if CommandLine.arguments.contains("--check-bundle") {
            exit(checkProductBundle(identifier: "local.favenio", appName: "Favenio",
                                    helpers: ["favenio-control", "favenio-ocr", "favenio-pdf"]))
        }
        // Headless-Diagnose: was sieht DIESES Bundle beim Finder wirklich?
        if CommandLine.arguments.contains("--finder-scope") {
            runFinderScopeDiagnostic()
        }
        let app = NSApplication.shared
        applyUITestAppearance(app)
        let controller = MainController()
        app.delegate = controller
        app.setActivationPolicy(.regular)
        app.run()
    }
}
#endif

// MARK: - Haupt-Controller

/// Die Regex-Färbung braucht einen Editor mit Textattributen. Beim Einsetzen
/// und Ziehen ins Suchfeld darf AppKit aber nur den reinen Text übernehmen.
private final class SearchFieldEditor: NSTextView {
    // NSTextView übergibt an readSelection(from:type:) weiterhin die älteren
    // NeXT-Pasteboard-Kennungen statt der UTIs `.rtf` und `.rtfd`.
    private static let legacyRTFType =
        NSPasteboard.PasteboardType("NeXT Rich Text Format v1.0 pasteboard type")
    private static let legacyRTFDType =
        NSPasteboard.PasteboardType("NeXT RTFD pasteboard type")

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if super.readSelection(from: pasteboard, type: .string) {
            return true
        }
        guard let plainText = Self.plainText(from: pasteboard, type: type) else {
            return false
        }
        let plainBoard = NSPasteboard.withUniqueName()
        defer { plainBoard.releaseGlobally() }
        plainBoard.declareTypes([.string], owner: nil)
        guard plainBoard.setString(plainText, forType: .string) else {
            return false
        }
        return super.readSelection(from: plainBoard, type: .string)
    }

    private static func plainText(from pasteboard: NSPasteboard,
                                  type: NSPasteboard.PasteboardType) -> String? {
        let documentType: NSAttributedString.DocumentType
        let canonicalType: NSPasteboard.PasteboardType
        switch type {
        case .rtf, legacyRTFType:
            documentType = .rtf
            canonicalType = .rtf
        case .rtfd, legacyRTFDType:
            documentType = .rtfd
            canonicalType = .rtfd
        default:
            return nil
        }
        guard let data = pasteboard.data(forType: type) ?? pasteboard.data(forType: canonicalType) else {
            return nil
        }
        return try? NSAttributedString(
            data: data,
            options: [.documentType: documentType],
            documentAttributes: nil
        ).string
    }
}

/// Erbt von HitListController (common/FavenioCore.swift): Trefferliste,
/// Vorschau und die gemeinsamen Kontextmenü-Aktionen stehen dort EINMAL
/// für beide Apps.
final class MainController: HitListController, NSApplicationDelegate,
                            NSTableViewDataSource, NSTableViewDelegate,
                            NSMenuDelegate,
                            NSSearchFieldDelegate {
    override var localOnlyContent: Bool { filterView.localOnly }
    override var searchActionRoots: [String] { searchRoots }
    override var searchActionWarningCount: Int { skippedCount }
    override var currentSearchActionQuery: SearchActionQuery? {
        guard let input = searchControl.run?.input,
              input.rootBytes == nil || input.rootBytes == input.roots.map({ Data($0.utf8) }) else { return nil }
        return SearchActionQuery(pattern: input.pattern, roots: input.roots, configuration: input.options)
    }
    override func runSearchActionQuery(_ query: SearchActionQuery) {
        setSearchRoots(query.roots)
        searchField.stringValue = query.pattern
        applyConfiguration(query.configuration)
        startSearch()
    }

    override func restoreSearchActionSnapshot(_ snapshot: PreviousSearchSnapshot) { restoreSearchSnapshot(snapshot) }

    /// Ein Controller pro App-Prozess; Sparkle hält darüber Update-Zustand,
    /// Download und Installation über die gesamte App-Laufzeit zusammen.
    private let updaterController = makeUpdaterController()
    let searchField = NSSearchField()
    private let searchEditor = SearchFieldEditor()
    let stopButton = NSButton(title: "", target: nil, action: nil)
    let folderButton = NSButton(title: tr("Ordner…", "Folder…"), target: nil, action: nil)
    // Häufige Suchziele liegen direkt nebeneinander.
    let modeControl = SearchTargetControl()
    let actionsButton = SearchMenuButton()
    let previousSearchNote = NSButton(title: tr("Angaben geändert · Erneut suchen", "Settings changed · Search again"),
                                      target: nil, action: nil)

    let fuzzyCheckbox = NSButton(checkboxWithTitle: tr("Ähnliche Namen", "Similar Names"), target: nil, action: nil)
    // Nur bei „Metadaten": ein Feld oder alle Textfelder. Die Liste kommt
    // vom Kern (--list-metadata-fields) und wird hier nicht nachgebaut.
    let fieldPopup = NSPopUpButton()
    // Bildmaße: Breite und Höhe je von/bis, leer = egal. Gelten immer
    // zusätzlich (UND) zum Muster; das Muster darf dann auch fehlen.
    let filterView = SearchFilterView()
    let criteriaControl = CriteriaControl()
    /// Aufklapp-Schalter über den Größen-/Datums- und Ausschlussfeldern.
    /// Diese Filter braucht man selten; zugeklappt kostet die Zeile nur
    /// eine Höhe. Der Zustand überlebt den Neustart (`filtersExpandedKey`).
    /// Der Titel nennt nicht alles: Auch weitere Suchbegriffe liegen hinter
    /// dem Schalter und zählen zugeklappt mit (`FilterDisclosure.activeCount`).
    lazy var filters = FilterDisclosure(
        defaultsKey: Self.filtersExpandedKey,
        baseTitle: tr("Weitere Filter", "More Filters"),
        filterView: filterView, pixelFields: pixelFields)
    /// Die Bildmaße-Zeile; liegt seit 0.31.3 mit hinter dem Schalter.
    var sizeRow = NSStackView()
    static let filtersExpandedKey = "Favenio.filters.expanded"
    let minWidthField = NSTextField(string: "")
    let maxWidthField = NSTextField(string: "")
    let minHeightField = NSTextField(string: "")
    let maxHeightField = NSTextField(string: "")
    let archivesCheckbox = NSButton(checkboxWithTitle: tr("In Archiven suchen", "Search in Archives"),
                                    target: nil, action: nil)
    let regexCheckbox = NSButton(checkboxWithTitle: "Regex",
                                 target: nil, action: nil)
    let caseCheckbox = NSButton(checkboxWithTitle: tr("Groß/klein beachten", "Match Case"),
                                target: nil, action: nil)
    let hiddenCheckbox = NSButton(checkboxWithTitle: tr("Unsichtbare", "Hidden"),
                                  target: nil, action: nil)
    // „Genauer Name": ohne diesen Schalter ist ein Muster ohne Platzhalter ein
    // Teilstring — „release.sh" fände dann auch „test-github-release.sh".
    let exactCheckbox = NSButton(checkboxWithTitle: tr("Genauer Name", "Exact Name"),
                                 target: nil, action: nil)
    // Drei-Wege-Umschalter: Dateien & Ordner / nur Dateien / nur Ordner.
    let typeControl = NSSegmentedControl(
        labels: [tr("Dateien & Ordner", "Files & Folders"), tr("Dateien", "Files"), tr("Ordner", "Folders")],
        trackingMode: .selectOne, target: nil, action: nil)
    // Aufklappbare Liste fertiger RegEx-Vorlagen (nur im Regex-Modus sinnvoll).
    let templatesButton = NSButton(title: tr("Regex-Vorlagen ▾", "Regex Templates ▾"),
                                   target: nil, action: nil)
    let statusLabel = NSTextField(labelWithString: tr("Bereit.", "Ready."))

    var seenHitIdentities = Set<HitIdentity>()   // bereits gezeigte Objekte
    // Was dieser Lauf in den Papierkorb gelegt hat. Ein noch laufender
    // Suchprozess kennt den Papierkorb nicht und streamt Treffer unter einem
    // verschobenen Ordner oder in einem verschobenen Archiv weiter.
    var trashedPaths = TrashedPaths()
    var cachedFinderFolders: [String] = []   // Finder-Fenster (async geladen)
    var finderScopeRefresh = FinderScopeRefresh()
    private let finderMenuRequest = FinderMenuRequest()
    // Warum die Finder-Fenster fehlen (verweigerte Automation, kein Fenster,
    // Zeitüberschreitung). Steht im Ordner-Menü, statt kommentarlos zu fehlen.
    var finderScopeProblem: String?
    var finderScopeDenied = false
    var searchRoots = [FileManager.default.homeDirectoryForCurrentUser.path]
    var searchRoot: URL {
        get { URL(fileURLWithPath: searchRoots.first ?? "/") }
        set { searchRoots = [newValue.path] }
    }
    var rootsEditor: SearchRootsEditor?
    var activeSearchRun: SearchRunner?
    lazy var searchControl = LocalSearchController(host: self)
    var flushTimer: Timer?
    var pendingURL: URL?            // favenio://-URL, die vor dem Fenster kam
    /// Zustand der Suche für die Fußzeile. Gespeichert wird der ZUSTAND, nie
    /// ein fertig formulierter Satz — sonst steht dort später „Suche läuft…",
    /// obwohl sie längst fertig ist. Dieselbe Falle umgeht FavenioQuick mit
    /// runScopeNoteText().
    enum SearchPhase {
        case idle                // es wurde noch nicht gesucht
        case running
        case stopped             // vom Nutzer abgebrochen
        case finished
        case recorded(String)
        case handedOver          // Treffer der Schnellsuche, ohne eigenen Lauf
        case restored(String)
        case failed(String)      // Grund, den die Fußzeile wörtlich zeigt
    }
    var searchPhase: SearchPhase = .idle
    /// Wie viele Objekte der letzte Lauf überspringen musste (kaputtes
    /// Archiv, fehlende Leserechte). Ohne diese Zahl sieht ein Lauf, der
    /// etwas auslassen musste, genauso vollständig aus wie einer, der
    /// alles gelesen hat.
    var skippedCount = 0
    /// Ordner oder Archiv, das der Kern gerade durchsucht (nur bei .running).
    var progressPath: String?
    /// Kennzahlen der Trefferliste (Treffer, Datenmenge, Ordner) für die
    /// Fußzeile. Beim Streamen fortgeschrieben statt neu aufsummiert.
    var statistics = HitStatistics()
    /// Der offene Sichern-Dialog des Exports; das Format-Aufklappmenü darin
    /// muss seinen Dateinamen ändern können.
    var exportSavePanel: NSSavePanel?
    /// Exporttext hinter dem Suchstatus in der Fußzeile. Er überlebt eine
    /// LAUFENDE Suche (ein später Exportabschluss darf sie nicht
    /// verdrängen), aber nicht den nächsten Start: `launchSearch()` und
    /// `loadResults()` nehmen ihn weg — bis 0.34.0 hing er die ganze
    /// Sitzung hinter jedem Status.
    var exportStatus: String?
    var recordingComparison: RecordingComparison?
    var recordingComparisonWindow: RecordingComparisonWindow?
    var exportIsBusy: Bool { exportSavePanel != nil || exportWriter.isWriting || searchReportController.isSaving }

    // ---------- App-Lebenszyklus ----------

    func applicationWillFinishLaunching(_ notification: Notification) {
        // GetURL-Events (favenio://…) müssen VOR didFinishLaunching
        // registriert sein, sonst geht ein Launch-per-URL verloren.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
    }

    /// Der Finder-Dienst ändert nur den Bereich. Eine frühere Suche wird
    /// nicht ungefragt in den übergebenen Verzeichnissen wiederholt.
    @objc func searchSelectedFolders(_ pasteboard: NSPasteboard, userData: String?,
                                     error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard window.attachedSheet == nil, let paths = Self.serviceFolders(pasteboard) else {
            error.pointee = tr("Bitte nur Ordner auswählen und offene Dialoge schließen.",
                                "Select folders only and close any open dialogs.") as NSString
            return
        }
        if let message = SearchRoots.problem(paths) { error.pointee = message as NSString; return }
        stopSearchForChangedCriteria()
        setSearchRoots(paths)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(searchField)
    }

    static func serviceFolders(_ pasteboard: NSPasteboard) -> [String]? {
        guard let count = pasteboard.pasteboardItems?.count, (1...SearchRoots.maximumCount).contains(count),
              let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                  options: [.urlReadingFileURLsOnly: true]) as? [URL],
              urls.count == count,
              urls.allSatisfy({ $0.isFileURL && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
        else { return nil }
        return urls.map(\.path)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        installMainMenu(appName: "Favenio")
        installUpdateMenuItem(updaterController: updaterController)
        buildWindow()
        searchControl.listen()
        installAboutItem()
        installViewMenu()
        installFileMenu()
        installSearchRootsMenu(target: self, action: #selector(editSearchRoots))
        installTemplatesMenu()
        // Finder-Fenster für das Ordner-Popup vorab im Hintergrund laden
        // (der AppleScript-Aufruf darf den Start nicht blockieren).
        if !CommandLine.arguments.contains("--control-test-host") { refreshFinderFoldersAsync() }

        // Fallback-Weg ohne funktionierende URL-Zuordnung: Quick startet eine
        // neue App-Instanz und gibt denselben strukturierten URL-Datensatz als
        // Argument mit. Dadurch verarbeitet genau EIN Parser Wurzel, Optionen,
        // Ergebnisdatei und die gewünschte Fortsetzung der Suche.
        //
        // Die ältere Übergabe --query/--results-file gibt es nicht mehr: Sie
        // kannte keine Suchwurzel, und die Pfadspalte zeigte die Treffer
        // dann relativ zum Benutzerordner statt zum durchsuchten Ordner
        // (Review-Fund 2026-09-05). Nötig war sie nie — install.sh und das
        // DMG liefern beide Bundles nur mit derselben Version aus.
        let arguments = CommandLine.arguments
        if let flagIndex = arguments.firstIndex(of: "--handoff-url"),
           flagIndex + 1 < arguments.count,
           let handoffURL = URL(string: arguments[flagIndex + 1]) {
            handleFavenioURL(handoffURL)
        }
        // Eine URL, die schon vor dem Fensterbau eintraf, jetzt verarbeiten.
        if let url = pendingURL {
            pendingURL = nil
            handleFavenioURL(url)
        }

        // Beim Start einmal auf Festplattenvollzugriff hinweisen (bringt bei
        // Suchen über den ganzen Benutzerordner deutlich weniger Nachfragen).
        if !CommandLine.arguments.contains("--control-test-host") {
            maybePromptFullDiskAccess(appName: "Favenio")
        }

        // Tasten, die nur IN der Trefferliste gelten. Hat die Tabelle nicht
        // den Fokus, geht das Ereignis unverändert weiter — dann tippt die
        // Leertaste normal ins Suchfeld und ⌫ löscht dort ein Zeichen.
        //
        // Der Monitor läuft vor NSApplication.sendEvent und damit vor dem
        // Tastenkürzel des Menüs: Wer hier zugreift, löst die Aktion genau
        // einmal aus. Der Menüpunkt trägt dasselbe Kürzel trotzdem — dort
        // steht es sichtbar, statt Geheimwissen zu bleiben.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            // Das Ereignis muss aus dem HAUPTFENSTER kommen, und das muss
            // das Tastaturfenster sein. Der gemerkte firstResponder allein
            // reicht nicht: Während ein Sichern-Blatt oder ein NSAlert offen
            // ist, steht im Hauptfenster weiter die Tabelle — ⌫ im
            // Dateinamenfeld des Exportdialogs entfernte sonst Treffer
            // (Review-Fund 2026-09-02).
            guard let self,
                  event.window === self.window,
                  self.window.isKeyWindow
            else { return event }
            let modifiers = plainModifiers(of: event)
            // ⎋ bricht ein laufendes Auspacken ab, egal wo der Fokus steht:
            // Der Hinweis „(⎋ bricht ab)" verspricht das ohne Einschränkung,
            // und wer nach „Öffnen" ins Suchfeld klickte, leerte damit bis
            // 0.34.0 nur das Suchfeld, während die Extraktion weiterlief.
            if event.keyCode == 53, modifiers.isEmpty {
                if self.cancelMaterializations() { return nil }
            }
            // Alles Weitere gilt nur, solange die Trefferliste den Fokus hat.
            guard self.resultListHasFocus else { return event }
            switch event.keyCode {
            case 49 where modifiers.isEmpty:               // Leertaste
                self.contextRow = -1
                self.togglePreview()
                return nil
            case 53 where modifiers.isEmpty:               // ⎋
                // Die Vorschau ist nicht mehr das Tastaturfenster und kann
                // sich deshalb nicht mehr selbst schließen. Nur abfangen,
                // wenn sie wirklich offen ist — sonst gehört ⎋ weiter dem
                // Fenster (Suchfeld leeren, Blatt abbrechen).
                return self.closeOpenPreview() ? nil : event
            case 51 where modifiers.isEmpty:               // ⌫
                self.contextRow = -1
                self.removeFromResults(nil)
                return nil
            case 51 where modifiers == .command:           // ⌘⌫
                self.contextRow = -1
                self.trashSelected(nil)
                return nil
            default:
                return event
            }
        }
    }

    /// „Über Favenio" ganz oben ins App-Menü setzen.
    func installAboutItem() {
        guard let appMenu = NSApp.mainMenu?.item(at: 0)?.submenu else { return }
        let about = NSMenuItem(title: tr("Über Favenio", "About Favenio"),
                               action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        appMenu.insertItem(about, at: 0)
        appMenu.insertItem(.separator(), at: 1)
    }

    /// Über-Dialog: HIER (und nur hier) steht der lateinische Spruch, dazu
    /// Versionsnummer und Versionsdatum.
    @objc func showAbout() {
        let credits = NSAttributedString(
            string: tr(
                "facile invenio — „ich finde mit Leichtigkeit“\n\nIndexlose Datei- und Archivsuche.",
                "facile invenio — \"I find with ease\"\n\nIndexless file and archive search."
            ),
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Favenio",
            .applicationVersion: favenioVersion,         // Versionsnummer
            .version: favenioDate,                       // Versionsdatum
            .credits: credits,
        ])
    }

    /// Auswahl geändert, während die Vorschau offen ist → mitziehen.
    func tableViewSelectionDidChange(_ notification: Notification) {
        // Während applyHitsToTable die Auswahl leert und wieder setzt, ist
        // der Zwischenzustand keine Auswahländerung.
        guard !isRestoringSelection else { return }
        contextRow = -1
        refreshStatus()     // „N ausgewählt" in der Fußzeile mitziehen
        refreshContentPreview()
        reloadPreviewIfSelectionChanged()
    }

    func applicationShouldTerminateAfterLastWindowClosed(
        _ sender: NSApplication) -> Bool { true }

    /// App vorderste → Finder-Fenster (neu) laden. Nur wenn die App aktiv
    /// ist, zeigt TCC den Automations-Consent-Dialog. Läuft im Hintergrund.
    func applicationDidBecomeActive(_ notification: Notification) {
        if CommandLine.arguments.contains("--control-test-host") { return }
        // Finder-Fenster der vorigen Aktivierung sind keine gültige Antwort
        // für die neue: Bis die frische Abfrage da ist, bleibt die Liste leer.
        finderMenuRequest.cancel()
        cachedFinderFolders = []
        refreshFinderFoldersAsync(forActivation: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !searchControl.handoff.jobs.isEmpty else { return .terminateNow }
        stopSearch()
        searchControl.handoff.shutdown { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        folderComparison.stop()
        duplicateCheckController.stopForTermination()
        searchActions.stopForTermination()
        filterView.stopDateEditorForTermination()
        criteriaControl.stopForTermination()
        resultFilter.stopForTermination()
        searchControl.handoff.cancelPending()
        stopSearch()
        SearchRunner.stopForTermination()
        thumbnailController?.loader.cancelAll(clearCache: true)
        cleanupMaterializedHits()
    }

    // ---------- URL-Schema (favenio://results?file=…&q=…&root=…) ----------

    @objc func handleGetURL(_ event: NSAppleEventDescriptor,
                            withReplyEvent reply: NSAppleEventDescriptor) {
        guard let urlString = event
                .paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?
                .stringValue,
              let url = URL(string: urlString) else { return }
        if window == nil {
            pendingURL = url    // Fenster existiert noch nicht → merken
        } else {
            handleFavenioURL(url)
        }
    }

    func handleFavenioURL(_ url: URL) {
        guard url.absoluteString.utf8.count <= maximumQuickURLBytes,
              let components = URLComponents(url: url,
                                             resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "favenio"
        else { return }
        let host = components.host?.lowercased() ?? ""
        guard let format = QuickHandoffFormat(host: host) else {
            if host.hasPrefix("results-v") {
                presentActionIssue(summary: tr("Unbekannte Version der Quick-Übergabe.", "Unknown quick handoff version."), detail: nil)
            }
            return
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        if format.hasHeader {
            let transportKeys = Set(["q", "root", "file", "continue"])
            let envelope = items.filter { transportKeys.contains($0.name) }
            guard Set(envelope.map { $0.name }).count == envelope.count,
                  envelope.allSatisfy({ $0.value != nil && !$0.value!.utf8.contains(0) }),
                  !format.hasRoots || value("root") == nil else {
                presentActionIssue(summary: tr("Ungültige Quick-Übergabe.", "Invalid quick handoff."), detail: nil)
                return
            }
            if let problem = SearchConfiguration.transportProblem(items.filter { !transportKeys.contains($0.name) }) {
                presentActionIssue(summary: problem, detail: nil)
                return
            }
        }
        if let problem = CriteriaTransport.problem(items) {
            presentActionIssue(summary: problem, detail: nil)
            return
        }
        let configuration = SearchConfiguration.fromQueryItems(items)
        if let problem = format.optionProblem(configuration, explicitEncoding: items.contains(where: { $0.name == "encoding" })) {
            presentActionIssue(summary: problem, detail: nil)
            return
        }
        guard let filePath = value("file"),
              validatedQuickHandoff(URL(fileURLWithPath: filePath)) != nil,
              quickHandoffInputProblem(query: value("q") ?? "",
                                       root: value("root") ?? "") == nil else { return }
        guard let incoming = consumeQuickHandoffPayload(URL(fileURLWithPath: filePath)),
              incoming.version == format.rawValue,
              let payload = incoming.bound(to: incoming.roots ?? value("root").map { [$0] } ?? searchRoots) else {
            presentActionIssue(summary: tr("Ungültige oder zu große Ergebnisübergabe.", "Invalid or oversized results handoff."), detail: nil)
            return
        }
        if format.hasFrozenOptions {
            guard let frozen = payload.configuration,
                  frozen.queryItems.flatMap({ [Data($0.name.utf8), Data(($0.value ?? "").utf8)] })
                    == configuration.queryItems.flatMap({ [Data($0.name.utf8), Data(($0.value ?? "").utf8)] }) else {
                presentActionIssue(summary: tr("Suchoptionen und Laufzeitpunkt der Übergabe stimmen nicht überein.", "Search options and reference timestamp of the handoff do not match."), detail: nil); return
            }
        }
        if let root = value("root"), SearchRoots.problem([root], limited: false) != nil {
            presentActionIssue(summary: tr("Ungültiger Suchbereich der Quick-Übergabe.", "Invalid search scope in quick handoff."), detail: nil)
            return
        }
        if let query = value("q") { searchField.stringValue = query }
        // Ältere Übergaben führen die Optionen nur in der URL. Eingefrorene
        // Optionen werden beim Anwenden der Nutzdaten einmal übernommen.
        if payload.configuration == nil { applyConfiguration(configuration) }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if value("continue") == "1" {
            // Die Schnellsuche hat erste Treffer übergeben: diese sofort
            // zeigen und die Suche hier live fortsetzen (weitere Treffer
            // kommen hinzu, die 20 werden dabei nicht doppelt gelistet).
            continueSearch(payload: payload)
        } else {
            loadResults(payload: payload)
        }
        // Auch eine reine Ergebnisanzeige markiert ungültige URL-Eingaben;
        // der nächste Start bleibt durch denselben Validator gesperrt.
        _ = validatePixelInputs()
    }

    /// Fertige Treffer (JSONL-Datei der Schnellsuche) direkt anzeigen —
    /// die Suche lief dort schon, hier wird nichts doppelt gesucht.
    func loadResults(from file: URL) {
        guard let payload = consumeQuickHandoffPayload(file) else {
            rejectQuickHandoff()
            return
        }
        loadResults(payload: payload)
    }

    func loadResults(payload: QuickHandoffPayload) {
        guard let payload = payload.bound(to: payload.roots ?? searchRoots) else {
            presentActionIssue(summary: tr("Die Herkunft der übergebenen Treffer passt nicht zu den Suchbereichen.", "The origin of transferred hits does not match the search scopes."), detail: nil)
            return
        }
        if let configuration = payload.configuration { applyConfiguration(configuration) }
        if let roots = payload.roots { setSearchRoots(roots) }
        replaceSearchResults(payload.hits)
        showSearchColumns(payload.configuration ?? searchConfiguration, query: searchField.stringValue)
        if let configuration = payload.configuration {
            let input = ControlSearchInput(pattern: searchField.stringValue.trimmingCharacters(in: .whitespaces), roots: searchRoots, options: configuration)
            searchControl.imported(input)
            var report = SearchReportSnapshot.pending(configuration: input.object, state: "recorded")
            if let dates = payload.dateResolution { report.object["dateResolution"] = preservedJSONObject(dates) }
            searchReportController.accept(report)
        }
        applyHitsToTable(keepingSelection: payload.selection)
        exportStatus = nil
        searchPhase = .handedOver
        refreshStatus()
    }

    func rejectQuickHandoff() {
        replaceSearchResults([])
        let reason = tr("Ungültige oder zu große Ergebnisübergabe.", "Invalid or oversized results handoff.")
        searchPhase = .failed(reason)
        searchControl.failed(reason)
        refreshStatus()
    }

    // ---------- Fenster + Layout ----------

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        guard client as? NSSearchField === searchField else { return nil }
        return searchEditor
    }

    func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "Favenio"   // der lateinische Spruch nur im „Über"-Dialog
        window.isReleasedWhenClosed = false
        guard let content = window.contentView else { return }

        searchField.placeholderString = tr(
            "Suchmuster — Return startet die Suche",
            "Search pattern — press Return to search"
        )
        searchField.target = self
        searchField.action = #selector(startSearch)
        // Nur Return/Enter (bzw. die Lupe) löst die Action aus — NICHT jeder
        // Tastendruck. Ohne diese beiden Zeilen schickt NSSearchField die
        // Action von selbst, rund 0,45 s nach jeder Tipppause: gemessen am
        // 2026-09-10 feuerte „Rechnung*" mit normalen Denkpausen dreimal.
        // Jeder dieser Aufrufe leert über `startSearch` die sichtbare
        // Trefferliste und schießt den laufenden Kernprozess ab, um für zwei
        // Zeichen einen neuen zu starten — bei eingeschalteter Archivsuche
        // ein voller Archivabstieg. Der Platzhalter verspricht das Gegenteil,
        // und eine Entprellung wie in der Schnellsuche gibt es hier nicht.
        searchField.sendsWholeSearchString = true
        searchField.sendsSearchStringImmediately = false
        searchField.delegate = self   // controlTextDidChange → Regex-Färbung
        // Ohne Textattribute verliert das Feld die Tokenfarben beim Fokuswechsel.
        searchField.allowsEditingTextAttributes = true
        searchEditor.isFieldEditor = true
        window.delegate = self

        stopButton.bezelStyle = .rounded
        stopButton.target = self
        stopButton.action = #selector(searchOrStop)
        stopButton.identifier = .init("startOrStopSearch")
        updateSearchButton()
        searchField.setContentHuggingPriority(NSLayoutConstraint.Priority(1),
                                              for: .horizontal)

        folderButton.title = "📁 " + searchRoot.lastPathComponent + " ▾"
        folderButton.toolTip = searchRoot.path
        folderButton.target = self
        // Klick öffnet NICHT mehr direkt den Dateidialog, sondern ein
        // Popup-Menü (wie EasyFind): offene Finder-Fenster + wichtige Ordner
        // + „Anderer Ordner…". Ein ▾ signalisiert das Aufklappen.
        folderButton.action = #selector(showFolderMenu)

        archivesCheckbox.setAccessibilityRole(.checkBox)
        archivesCheckbox.setAccessibilityIdentifier("searchArchives")
        archivesCheckbox.setAccessibilityLabel(archivesCheckbox.title)
        archivesCheckbox.state = .on   // Archiv-Blick ist das Markenzeichen

        // Umschalter: „Dateien & Ordner" vorausgewählt; Wechsel sucht neu.
        typeControl.selectedSegment = 0
        typeControl.target = self
        typeControl.action = #selector(startSearch)

        // Regex-Umschalten färbt das Feld um (an) bzw. zurück (aus).
        regexCheckbox.target = self
        regexCheckbox.action = #selector(regexToggled)
        // „Genauer Name" wirkt sofort — sonst müsste man Return nachschieben.
        exactCheckbox.target = self
        exactCheckbox.action = #selector(toggleExact)
        templatesButton.bezelStyle = .rounded
        templatesButton.target = self
        templatesButton.action = #selector(showTemplatesMenu(_:))

        // Statuszeile darf die Fensterbreite NICHT aufblähen: lange
        // Fortschritts-Pfade werden gekürzt, die Breite an den Stack gebunden.
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.setContentCompressionResistancePriority(
            .defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        onFinderColumnsShown = { [weak self] in self?.filterView.finderMetadata = true; self?.filters.refreshTitle() }
        buildTable()
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        // Die Spalten dürfen zusammen breiter sein als das Fenster: Wer den
        // Pfad breit zieht, soll dafür nicht erst alle anderen Spalten
        // zusammenquetschen müssen. Der Rest läuft über den waagerechten
        // Balken. Bis 0.28.3 deckelte `lastColumnOnlyAutoresizingStyle` ohne
        // Scroller die Summe auf die Fensterbreite.
        scroll.hasHorizontalScroller = true
        installThumbnails(in: scroll, compact: false)
        scroll.autohidesScrollers = true
        scroll.setContentHuggingPriority(NSLayoutConstraint.Priority(1),
                                         for: .vertical)

        folderButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        folderButton.lineBreakMode = .byTruncatingHead
        folderButton.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
        let topRow = NSStackView(views: [searchField, folderButton, stopButton, actionsButton])
        topRow.orientation = .horizontal
        modeControl.selectItem(at: 0)
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        fieldPopup.addItem(withTitle: tr("Alle Textfelder", "All text fields"))
        fieldPopup.menu?.addItem(.separator())
        for field in metadataFieldList() { fieldPopup.addItem(withTitle: field) }
        fieldPopup.isHidden = true      // erst im Modus „Metadaten"
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let optionsRow = NSStackView(views: [modeControl, typeControl, archivesCheckbox,
                                             gap, filters.disclosureButton, filters.titleButton])
        optionsRow.orientation = .horizontal
        optionsRow.spacing = 10
        optionsRow.setCustomSpacing(2, after: filters.disclosureButton)
        let advancedOptions = NSStackView(views: [hiddenCheckbox, exactCheckbox, fuzzyCheckbox,
                                                  regexCheckbox, caseCheckbox, templatesButton])
        for option in [caseCheckbox, hiddenCheckbox, archivesCheckbox, fieldPopup] {
            option.target = self
            option.action = #selector(criteriaChanged)
        }
        fieldPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Maßzeile: „Bildmaße  Breite [min]–[max]  Höhe [min]–[max] px".
        for (field, placeholder) in [(minWidthField, "min"),
                                     (maxWidthField, "max"),
                                     (minHeightField, "min"),
                                     (maxHeightField, "max")] {
            field.placeholderString = placeholder
            field.alignment = .right
            field.widthAnchor.constraint(equalToConstant: 64).isActive = true
            field.target = self
            field.action = #selector(startSearch)
            // Nur Return startet die Suche, nicht schon der Fokusverlust:
            // Sonst suchte ein Klick in die Trefferliste oder das Zuklappen
            // der Filter neu und leerte die Trefferliste. Eine Änderung hält
            // `controlTextDidChange` ohnehin als geänderte Kriterien fest.
            (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
            field.delegate = self
        }
        sizeRow = NSStackView(views: [
            NSTextField(labelWithString: tr("Bildmaße:", "Dimensions:")),
            NSTextField(labelWithString: tr("Breite", "Width")), minWidthField,
            NSTextField(labelWithString: "–"), maxWidthField,
            NSTextField(labelWithString: tr("Höhe", "Height")), minHeightField,
            NSTextField(labelWithString: "–"), maxHeightField,
            NSTextField(labelWithString: "px"),
        ])
        sizeRow.orientation = .horizontal
        sizeRow.spacing = 6
        sizeRow.setCustomSpacing(14, after: sizeRow.views[4])

        filterView.onChange = { [weak self] in
            self?.stopSearchForChangedCriteria()
            self?.filters.refreshTitle()
        }
        // Aufklapp-Zeile: Dreieck plus klickbarer Titel, beide schalten um.
        criteriaControl.onChange = { [weak self] in self?.stopSearchForChangedCriteria(); self?.filters.refreshTitle() }
        contentPreviewView.onRestart = { [weak self] in self?.startSearch() }
        previousSearchNote.target = self
        previousSearchNote.action = #selector(startSearch)
        previousSearchNote.controlSize = .small
        previousSearchNote.toolTip = tr("Die Treffer stammen noch aus der vorherigen Suche.",
                                        "These results still belong to the previous search.")
        previousSearchNote.setAccessibilityIdentifier("repeatChangedSearch")
        let statusRow = NSStackView(views: [statusLabel, previousSearchNote, searchReportController.button])
        previousSearchNote.isHidden = true
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8
        let results = SearchResultsPreviewView(results: scroll, finderMetadata: finderMetadataView,
                                               contentPreview: contentPreviewView, compact: false)
        resultHint.install(in: scroll)
        let resultTools = NSStackView(views: [resultFilter.view, resultGrouping.view])
        resultTools.orientation = .horizontal
        resultTools.alignment = .centerY
        resultTools.spacing = 8
        resultFilter.view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [topRow, optionsRow, fieldPopup, filters.activeFilters, advancedOptions, criteriaControl, sizeRow, filterView,
                                        resultTools, results, statusRow])
        // Erst NACH dem Einhängen in den Stack verstecken: `NSStackView(views:)`
        // hängt eine schon versteckte Ansicht sichtbar ein.
        filters.criteria = criteriaControl
        filterView.showsOCR = selectedMode == .document
        filters.extraViews = [sizeRow, advancedOptions, criteriaControl]
        filters.extraOptions = [hiddenCheckbox, exactCheckbox, fuzzyCheckbox] + [regexCheckbox, caseCheckbox]
        fuzzyCheckbox.toolTip = tr("Name mit bis zu zwei Tippfehlern, 3 bis 128 Zeichen.", "Allow up to two typos in a name, 3 to 128 characters.")
        fuzzyCheckbox.target = self
        fuzzyCheckbox.action = #selector(toggleFuzzy)
        actionsButton.populate = { [weak self] menu in
            guard let self else { return }
            self.addCommonActions(to: menu)
            menu.addItem(withTitle: tr("Treffer exportieren…", "Export Hits…"),
                         action: #selector(self.exportAllHits(_:)), keyEquivalent: "").target = self
        }
        fieldPopup.isHidden = selectedMode != .metadata
        filters.restoreSavedState()
        resultFilter.refresh()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        // Bei offenen Filtern und beiden Vorschauen bleibt der Fensterabschluss
        // auch auf niedrigen Bildschirmen erreichbar; die Trefferliste scrollt.
        let preferredResultHeight = results.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
        preferredResultHeight.priority = .defaultHigh
        preferredResultHeight.isActive = true
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor,
                                       constant: 12),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor,
                                           constant: 12),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor,
                                            constant: -12),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor,
                                          constant: -12),
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            optionsRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            fieldPopup.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            filters.activeFilters.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sizeRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            filterView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            resultTools.widthAnchor.constraint(equalTo: stack.widthAnchor),
            results.widthAnchor.constraint(equalTo: stack.widthAnchor),
            results.heightAnchor.constraint(greaterThanOrEqualToConstant: 100),
            // Statuszeile an die Stack-Breite binden → kann das Fenster nicht
            // in die Breite ziehen (langer „durchsuche …"-Pfad).
            statusRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])

        windowViewport = SearchWindowViewport(window: window)
        window.center()
        #if !FAVENIO_SELFTEST
        window.makeKeyAndOrderFront(nil)
        #endif
        window.makeFirstResponder(searchField)
    }

    /// Die beiden Datumsspalten. Sie laufen in Tabellenziffern, damit die
    /// Musterbreiten aus `dateColumnSamples` für jedes echte Datum gelten.
    static let dateColumns: Set<String> = ["modified", "created"]
    let dateFont = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.systemFontSize, weight: .regular)
    /// Je Datumsspalte die Breite, für die die Stufe zuletzt bestimmt wurde,
    /// und diese Stufe — die Messung läuft nur bei geänderter Breite.
    var dateStages: [String: (width: CGFloat, stage: Int)] = [:]

    func buildTable() {
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        configureResultColumns(compact: false, legacyAutosaveName: "Favenio.hits.columns")
        // Beim Ziehen einer Datumsspalte deren Stufe neu bestimmen und die
        // sichtbaren Zellen neu formatieren.
        NotificationCenter.default.addObserver(
            self, selector: #selector(columnDidResize(_:)),
            name: NSTableView.columnDidResizeNotification, object: tableView)

        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelection = true
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.target = self
        tableView.doubleAction = #selector(openSelected)

        // Rechtsklick-Menü: Inhalt wird je Klick in menuNeedsUpdate gebaut.
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

    }

    // ---------- Fußzeile ----------

    override func refreshResultHint() {
        let finished: Bool
        switch searchPhase {
        case .finished: finished = true
        case .idle: finished = resultFilter.sourceCount == 0 && !seenHitIdentities.isEmpty
        default: resultHint.isHidden = true; return
        }
        showResultHint(running: activeSearchRun != nil, finished: finished, advanced: filters, field: searchField)
    }

    func updatePreviousSearchNote() {
        guard let input = searchControl.run?.input, resultFilter.sourceCount > 0 else {
            previousSearchNote.isHidden = true
            return
        }
        var original = input.options
        original.dateReferenceTime = nil
        previousSearchNote.isHidden = input.pattern.utf8.elementsEqual(searchField.stringValue.trimmingCharacters(in: .whitespaces).utf8)
            && input.roots.map { Data($0.utf8) } == searchRoots.map { Data($0.utf8) }
            && original.queryItems == searchConfiguration.queryItems
    }

    /// Schreibt die Fußzeile aus dem aktuellen Zustand neu.
    func refreshStatus() {
        refreshResultHint()
        // Der Export ist unabhängig von der Suche. Ein später Exportabschluss
        // darf weder eine neue Suche noch deren Fehlerstatus überschreiben.
        let search = statusText()
        var text = exportStatus.map { search + " — " + $0 } ?? search
        // Genauso wenig gehört ein Vorlagenfehler zur Suche: Er steht davor
        // und verdrängt weder einen Suchfehler noch die Laufanzeige.
        if let templateFailure { text = templateFailure + " — " + text }
        showStatus(text)
    }

    /// Der EINZIGE Schreiber der Fußzeile. Text und Tooltip gehören
    /// zusammen: Das Feld kürzt in der Mitte, der Tooltip zeigt das Ganze —
    /// bis 0.34.18 setzten `presentActionIssue`, `removeFromResults` und
    /// `trashSelected` nur den Text, und daneben stand weiter der Tooltip
    /// der alten Kennzahlenzeile. Die Schnellsuche hat dafür längst
    /// `showInfo` als einzigen Schreiber samt Wächter.
    func showStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.toolTip = text
    }

    /// Formuliert die Fußzeile: Kennzahlen der Trefferliste, dahinter — falls
    /// gerade etwas läuft oder abgebrochen wurde — der Zustand der Suche.
    func statusText() -> String {
        if case .restored(let note) = searchPhase {
            return hitStatisticsText(statistics, selected: selectedHitIndices.count) + " · " + note
        }
        // Kriterienänderungen können die Anzeigephase ändern, aber sie
        // prüfen den aufgezeichneten Trefferstand nicht erneut.
        let recordedState: String?
        if let run = searchControl.run, run.origin == "recording" { recordedState = run.state }
        else if case .recorded(let state) = searchPhase { recordedState = state }
        else { recordedState = nil }
        if let state = recordedState {
            let label = [
                "completed": tr("abgeschlossen", "completed"),
                "warnings": tr("mit Warnungen", "with warnings"),
                "cancelled": tr("abgebrochen", "cancelled"),
                "failed": tr("fehlgeschlagen", "failed"),
            ][state] ?? state
            var text = (L10n.isGerman ? "Aufgezeichneter Stand (\(label)) — " : "Recorded state (\(label)) — ")
                + hitStatisticsText(statistics, selected: selectedHitIndices.count)
                + skippedNote(skippedCount) + (searchControl.run?.error.map { tr(" — Originalmeldung: ", " — Original message: ") + $0 } ?? "")
                + (isMaterializing ? " — " + Self.materializingNote : "")
            if case .failed(let reason) = searchPhase { text += " — " + reason }
            if let templateNote { text += " — " + templateNote }
            return text
        }
        if case .failed(let reason) = searchPhase { return reason }
        if hits.isEmpty {
            switch searchPhase {
            case .idle:
                return templateNote ?? tr("Bereit.", "Ready.")
            case .running:
                return progressPath.map { tr("Durchsuche ", "Searching ") + abbreviateHome($0) }
                    ?? tr("Suche läuft…", "Searching…")
            case .stopped:
                return resultFilter.sourceCount > 0
                    ? tr("Suche gestoppt. Der Ansichtsfilter blendet alle bisherigen Treffer aus.", "Search stopped. The view filter hides all matches found so far.")
                    : tr("Suche gestoppt. Bis zum Abbruch keine Treffer.", "Search stopped. No matches before stopping.")
            case .finished:
                if resultFilter.sourceCount > 0 {
                    if let error = resultFilter.errorMessage { return error }
                    return resultFilter.isFiltering
                        ? tr("Ansichtsfilter wird angewendet…", "Applying view filter…")
                        : tr("Der Ansichtsfilter blendet alle Treffer aus.", "The view filter hides all matches.")
                }
                return seenHitIdentities.isEmpty
                    ? SearchReportSnapshot.emptyResultText(for: searchReportController.snapshot)
                    : tr("Die Trefferliste ist leer.", "The hit list is empty.")
            default:
                return tr("Keine Treffer.", "No matches.") + skippedNote(skippedCount)
            }
        }
        var text = hitStatisticsText(
            statistics, selected: selectedHitIndices.count)
        switch searchPhase {
        case .running:
            text += progressPath.map { tr(" — durchsuche ", " — searching ") + abbreviateHome($0) }
                ?? tr(" — Suche läuft…", " — searching…")
        case .stopped:
            text += tr(" — Suche gestoppt", " — search stopped")
        case .handedOver:
            text += tr(" — aus der Schnellsuche", " — from Quick Search")
        default:
            break
        }
        if isMaterializing { text += " — " + Self.materializingNote }
        if let templateNote { text += " — " + templateNote }
        return text + skippedNote(skippedCount)
    }

    func setSearchRoot(_ url: URL) {
        setSearchRoots([url.path])
    }

    func setSearchRoots(_ paths: [String]) {
        searchActions.cancelFinderTemplate()
        searchRoots = paths
        let scope = SearchRoots(paths)
        folderButton.title = (scope.single.map { ($0 as NSString).lastPathComponent.isEmpty ? $0 : ($0 as NSString).lastPathComponent } ?? scope.title) + " ▾"
        folderButton.toolTip = scope.detail
        updatePreviousSearchNote()
    }

    @objc func editSearchRoots() {
        guard let window, window.attachedSheet == nil, rootsEditor == nil else { return }
        let editor = SearchRootsEditor(paths: searchRoots)
        rootsEditor = editor
        editor.present(on: window) { [weak self] paths in
            guard let self else { return }
            self.rootsEditor = nil
            guard let paths else { return }
            self.stopSearchForChangedCriteria()
            self.setSearchRoots(paths)
        }
    }

    // ---------- Suche (asynchron, streamend) ----------

    /// Klick auf den Ordner-Button: EasyFind-artiges Popup statt sofortigem
    /// Dateidialog. Ganz oben die offenen Finder-Fenster (vorderstes zuerst),
    /// darunter die wichtigsten Ordner, ganz unten „Anderer Ordner…".
    /// „Ansicht"-Menü: bündelt den Unsichtbare-Umschalter mit dem Finder-
    /// Kürzel Cmd+Shift+. (dieselbe Kombi wie im Finder).
    func installViewMenu() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: tr("Ansicht", "View"))
        let hidden = NSMenuItem(title: tr("Unsichtbare Dateien", "Hidden Files"),
                                action: #selector(toggleHidden),
                                keyEquivalent: ".")
        hidden.keyEquivalentModifierMask = [.command, .shift]
        hidden.target = self
        viewMenu.addItem(hidden)
        viewItem.submenu = viewMenu
        // Vor „Bearbeiten" einsortieren (nach dem App-Menü).
        mainMenu.insertItem(viewItem, at: min(1, mainMenu.numberOfItems))
    }

    /// Cmd+Shift+. bzw. Menü: Unsichtbare-Checkbox umschalten und neu suchen.
    @objc func toggleHidden() {
        hiddenCheckbox.state = hiddenCheckbox.state == .on ? .off : .on
        startSearch()
    }

    private func refreshFinderFoldersAsync(forActivation: Bool = false) {
        finderScopeRefresh.refresh(forActivation: forActivation) { [weak self] outcome in
            self?.acceptFinderFolders(outcome)
        }
    }

    private func acceptFinderFolders(_ outcome: FinderScopeOutcome) {
        cachedFinderFolders = outcome.folders
        finderScopeProblem = outcome.problemText
        if case .denied = outcome { finderScopeDenied = true } else { finderScopeDenied = false }
    }

    func prepareFolderMenu(_ present: @escaping (NSMenu) -> Void) {
        finderMenuRequest.open(refresh: { reply in
            finderScopeRefresh.refresh(forActivation: true, reply: reply)
        }, present: { [weak self] outcome in
            guard let self else { return }
            self.acceptFinderFolders(outcome ?? .failed(tr("Antwort steht noch aus", "Waiting for Finder")))
            let menu = self.makeFolderMenu()
            if outcome == nil, let first = menu.items.first {
                self.finderMenuRequest.reserve(first) { [weak self] item, path in
                    guard let self else { return }
                    item.action = #selector(self.pickFolder(_:))
                    item.target = self
                    item.state = path.utf8.elementsEqual(self.searchRoot.path.utf8) ? .on : .off
                }
            }
            present(menu)
        }, late: { [weak self] outcome in self?.acceptFinderFolders(outcome) })
    }

    /// Menüpunkt bei verweigerter Automation: direkt in die passende
    /// Systemeinstellung springen.
    @objc func openAutomationPrefs() { openAutomationSettings() }

    @objc func showFolderMenu() {
        prepareFolderMenu { [weak self] menu in
            guard let self, self.window.isKeyWindow, self.window.attachedSheet == nil,
                  let host = self.folderButton.superview else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: self.folderButton.frame.minX,
                       y: self.folderButton.frame.minY), in: host)
        }
    }

    private func makeFolderMenu() -> NSMenu {
        let menu = NSMenu()
        if let problem = finderScopeProblem {
            let info = NSMenuItem(title: problem, action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            if finderScopeDenied {
                let fix = NSMenuItem(title: tr("Automatisierung erlauben…", "Allow Automation…"),
                                     action: #selector(openAutomationPrefs),
                                     keyEquivalent: "")
                fix.target = self
                menu.addItem(fix)
            }
            menu.addItem(.separator())
        }

        // 1) Offene Finder-Fenster. Der erste Eintrag ist das VORDERSTE
        //    Finder-Fenster. Bewusst „vorderstes" und nicht „aktives": Solange
        //    Favenio vorn ist, hat kein Finder-Fenster den Tastaturfokus.
        let windows = cachedFinderFolders
        for (index, path) in windows.enumerated() {
            let name = abbreviateHome(path)
            let title = index == 0
                ? (L10n.isGerman ? "Vorderstes Finder-Fenster — \(name)" : "Frontmost Finder Window — \(name)")
                : name
            addFolderItem(to: menu, title: title, path: path)
        }
        if !windows.isEmpty { menu.addItem(.separator()) }

        for path in searchActions.favoriteFolders {
            addFolderItem(to: menu, title: "★ " + abbreviateHome(path), path: path)
        }
        searchActions.addFavoriteControls(to: menu)
        menu.addItem(.separator())

        // 2) Wichtige Ordner (feste, verständliche deutsche Namen).
        for (title, path) in commonFolders() {
            addFolderItem(to: menu, title: title, path: path)
        }

        // 3) Beliebiger Ordner über den Dateidialog (der frühere Direktweg).
        menu.addItem(.separator())
        let other = NSMenuItem(title: tr("Suchbereiche bearbeiten…", "Edit Search Scopes…"),
                               action: #selector(chooseFolder),
                               keyEquivalent: "")
        other.target = self
        menu.addItem(other)

        return menu
    }

    /// Ein Ordner-Eintrag mit Icon, Tooltip (Pfad, ~-gekürzt) und Häkchen,
    /// falls es der gerade aktive Suchordner ist.
    func addFolderItem(to menu: NSMenu, title: String, path: String) {
        let item = NSMenuItem(title: title, action: #selector(pickFolder(_:)),
                              keyEquivalent: "")
        item.target = self
        item.representedObject = path
        item.toolTip = abbreviateHome(path)
        // Providerabhängige eigene Ordnersymbole können die Quelle abfragen.
        let icon = localOnlyContent ? NSImage(named: NSImage.folderName) : NSWorkspace.shared.icon(forFile: path)
        icon?.size = NSSize(width: 16, height: 16)
        item.image = icon
        if path == searchRoot.path { item.state = .on }
        menu.addItem(item)
    }

    @objc func pickFolder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        setSearchRoot(URL(fileURLWithPath: path))
    }

    @objc func chooseFolder() {
        editSearchRoots()
    }

    // ---------- Benannte Suchvorlagen ----------
    //
    // Eine Vorlage ist ein vollständiger Suchauftrag: Name, Muster, der beim
    // Sichern gewählte Ordner und alle Optionen (SearchTemplate im Kern).
    // Die Regex-Vorlagen darunter sind etwas anderes — eine Einfügehilfe
    // fürs Suchfeld — und bleiben getrennt.

    var templateStore = SearchTemplateStore()
    var templates: [SearchTemplate] = []
    let templatesMenu = NSMenu(title: tr("Vorlagen", "Templates"))
    var templateManager: SearchTemplateManager?

    func installTemplatesMenu() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let item = NSMenuItem()
        item.submenu = templatesMenu
        // Hinter „Ablage" — vor „Bearbeiten", falls es das gibt.
        let fileTitle = tr("Ablage", "File")
        let fileIndex = mainMenu.items.firstIndex { $0.submenu?.title == fileTitle }
        mainMenu.insertItem(item, at: min(mainMenu.numberOfItems,
                                          (fileIndex ?? 1) + 1))
        reloadTemplates()
    }

    /// Grund, warum die Vorlagendatei zuletzt nicht lesbar war. Solange er
    /// steht, wird NICHT gesichert: Die Liste ist dann leer, und ein
    /// Sichern schriebe die Datei mit der einen neuen Vorlage — alle
    /// Vorlagen einer neueren Fassung wären weg.
    var templateLoadError: String?
    /// Die zuletzt von den Vorlagen selbst gesetzte Fehlermeldung. Sie steht
    /// NEBEN dem Zustand der Suche, nicht in ihm: Der Fehler der letzten Suche
    /// („favenio.py nicht gefunden.", Kernfehler) und eine laufende Suche
    /// bleiben daneben sichtbar. Zurückgenommen wird sie nur von einer
    /// gelungenen Vorlagenaktion oder vom nächsten Suchstart.
    var templateFailure: String?

    /// Liest die Vorlagendatei neu; ein Lesefehler steht in der Fußzeile,
    /// die Liste bleibt dann leer — nicht still eine alte.
    func reloadTemplates() {
        do {
            templates = try templateStore.load()
            templateLoadError = nil
            clearTemplateFailure()
        } catch {
            templates = []
            templateLoadError = "\(error)"
            failTemplates(L10n.isGerman ? "Vorlagen nicht geladen: \(error)" : "Templates not loaded: \(error)")
        }
        rebuildTemplatesMenu()
    }

    /// Meldet einen Vorlagenfehler, ohne den Zustand der Suche anzufassen.
    /// Die vorherige Vorlagenmeldung ist damit überholt und fällt weg.
    private func failTemplates(_ message: String) {
        templateFailure = message
        templateNote = nil
        refreshStatus()
    }

    /// Nimmt NUR den eigenen Vorlagenfehler zurück. Ein Suchfehler und eine
    /// laufende Suche gehören dem Runner und bleiben unberührt.
    private func clearTemplateFailure() {
        templateFailure = nil
    }

    func rebuildTemplatesMenu() {
        templatesMenu.removeAllItems()
        let save = templatesMenu.addItem(
            withTitle: tr("Suche als Vorlage sichern…", "Save Search as Template…"),
            action: #selector(saveCurrentAsTemplate(_:)), keyEquivalent: "s")
        save.target = self
        let manage = templatesMenu.addItem(
            withTitle: tr("Vorlagen verwalten…", "Manage Templates…"),
            action: #selector(manageTemplates(_:)), keyEquivalent: "")
        manage.target = self
        guard !templates.isEmpty else { return }
        templatesMenu.addItem(.separator())
        for template in templates {
            let item = templatesMenu.addItem(
                withTitle: template.name,
                action: #selector(loadTemplate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = template.name
            item.toolTip = templateSummary(template)
        }
    }

    /// Kurzbeschreibung für Tooltip und Verwaltung: Muster, Modus, Ordner.
    func templateSummary(_ template: SearchTemplate) -> String {
        var parts: [String] = []
        parts.append(template.pattern.isEmpty
            ? tr("ohne Muster", "no pattern")
            : (L10n.isGerman ? "„\(template.pattern)“" : "\"\(template.pattern)\""))
        parts.append(template.configuration.mode.title)
        if let roots = template.roots { parts += roots.map(abbreviateHome) }
        if template.useFinderFolder { parts.append(tr("Aktueller Finder-Ordner", "Current Finder Folder")) }
        let filters = template.configuration.filterSummary
        if !filters.isEmpty { parts.append(filters) }
        if !template.configuration.exclusions.isEmpty {
            parts.append(tr("ohne ", "excluding ") + template.configuration.exclusions.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }

    /// Die sichtbare Suche als Vorlage — Name im Dialog, Ordner ist der
    /// aktuell gewählte Suchordner. Ein vorhandener Name wird ersetzt.
    @objc func saveCurrentAsTemplate(_ sender: Any?) {
        let pattern = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        let alert = NSAlert()
        alert.messageText = tr("Suche als Vorlage sichern", "Save Search as Template")
        let scopeTitle = SearchRoots(searchRoots).title
        alert.informativeText = tr("Muster und Optionen werden gespeichert. Ein vorhandener Name wird ersetzt.",
                                   "The pattern and options will be saved. An existing name will be replaced.")
        let nameField = NSTextField(string: pattern)
        nameField.placeholderString = tr("Name der Vorlage", "Template name")
        let scope = NSPopUpButton()
        scope.addItems(withTitles: [
            tr("Feste Suchbereiche speichern", "Save Fixed Search Scopes"),
            tr("Aktuellen Finder-Ordner beim Laden ermitteln", "Use Current Finder Folder When Loaded"),
            tr("Suchbereich beim Laden beibehalten", "Keep Search Scope When Loaded"),
        ])
        scope.item(at: 0)?.toolTip = scopeTitle
        scope.setAccessibilityLabel(tr("Suchbereich der Vorlage", "Template Search Scope"))
        let fields = NSStackView(views: [nameField, scope])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 6
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 56))
        fields.translatesAutoresizingMaskIntoConstraints = false
        accessory.addSubview(fields)
        NSLayoutConstraint.activate([
            fields.leadingAnchor.constraint(equalTo: accessory.leadingAnchor),
            fields.trailingAnchor.constraint(equalTo: accessory.trailingAnchor),
            fields.topAnchor.constraint(equalTo: accessory.topAnchor),
            nameField.widthAnchor.constraint(equalTo: fields.widthAnchor),
        ])
        alert.accessoryView = accessory
        alert.addButton(withTitle: tr("Sichern", "Save"))
        alert.addButton(withTitle: tr("Abbrechen", "Cancel"))
        alert.window.initialFirstResponder = nameField
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        var template = SearchTemplate(name: name, pattern: pattern,
                                      roots: scope.indexOfSelectedItem == 0 ? searchRoots : nil,
                                      configuration: searchConfiguration)
        template.useFinderFolder = scope.indexOfSelectedItem == 1
        storeTemplate(template)
    }

    /// Legt eine Vorlage an oder ersetzt die mit demselben Namen, schreibt
    /// die Datei und baut das Menü neu. Liefert die Fehlermeldung, falls
    /// die Datei nicht schreibbar war (dann bleibt die Liste unverändert).
    @discardableResult
    func storeTemplate(_ template: SearchTemplate) -> String? {
        // Der Dialog und der Headless-Test prüfen denselben Speicherpfad.
        guard !template.name.trimmingCharacters(in: .whitespaces).isEmpty else {
            let message = tr("Vorlage nicht gesichert: kein Name.", "Template not saved: no name provided.")
            failTemplates(message)
            return message
        }
        var updated = templates
        if let index = updated.firstIndex(where: { $0.name == template.name }) {
            updated[index] = template
        } else {
            updated.append(template)
        }
        return commitTemplates(updated, note: L10n.isGerman
            ? "Vorlage „\(template.name)“ gesichert."
            : "Template \"\(template.name)\" saved.")
    }

    func renameTemplate(_ name: String, to newName: String) -> String? {
        let newName = newName.trimmingCharacters(in: .whitespaces)
        guard !newName.isEmpty else { return tr("Vorlage nicht umbenannt: kein Name.", "Template not renamed: no name provided.") }
        guard let index = templates.firstIndex(where: { $0.name == name }) else {
            return L10n.isGerman ? "Vorlage „\(name)“ gibt es nicht mehr." : "Template \"\(name)\" no longer exists."
        }
        guard newName == name || !templates.contains(where: { $0.name == newName }) else {
            return L10n.isGerman ? "Es gibt schon eine Vorlage „\(newName)“." : "A template named \"\(newName)\" already exists."
        }
        var updated = templates
        updated[index].name = newName
        return commitTemplates(updated, note: L10n.isGerman
            ? "Vorlage „\(newName)“ umbenannt."
            : "Template renamed to \"\(newName)\".")
    }

    func deleteTemplate(_ name: String) -> String? {
        commitTemplates(templates.filter { $0.name != name },
                        note: L10n.isGerman ? "Vorlage „\(name)“ gelöscht." : "Template \"\(name)\" deleted.")
    }

    private func commitTemplates(_ updated: [SearchTemplate], note: String) -> String? {
        if let templateLoadError {
            let message = tr(
                "Vorlage nicht gesichert — die Vorlagendatei ist nicht lesbar und bliebe sonst überschrieben: ",
                "Template not saved — the templates file is unreadable and would otherwise be overwritten: "
            ) + templateLoadError
            failTemplates(message)
            return message
        }
        do {
            try templateStore.save(updated)
        } catch {
            let message = "\(error)"
            failTemplates(message)
            return message
        }
        templates = updated
        rebuildTemplatesMenu()
        templateManager?.reload()
        clearTemplateFailure()
        templateNote = note
        refreshStatus()
        return nil
    }

    /// Letzte Vorlagen-Meldung für die Fußzeile; die nächste Suche löscht sie.
    var templateNote: String?

    @objc func loadTemplate(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              let template = templates.first(where: { $0.name == name }) else { return }
        applyTemplate(template)
    }

    /// Befüllt die Oberfläche aus der Vorlage — und startet KEINE Suche.
    /// Fehlende gespeicherte Bereiche bleiben deklariert und werden konkret
    /// genannt; eine neue Suche prüft die vollständige Liste.
    func applyTemplate(_ template: SearchTemplate) {
        if template.useFinderFolder {
            searchActions.resolveFinderTemplate(template) { [weak self] in self?.applyTemplate($0) }
            return
        }
        searchActions.cancelFinderTemplate()
        // Nicht bloss `stopSearch()`: Das liesse bis zu 150 ms Nachschub
        // unsichtbar in `pending` liegen, den der naechste Suchstart dann
        // wegwirft. Anders als bei `replaceSearchResults` ist das hier kein
        // gewollter Listenwechsel — die Trefferliste bleibt ja stehen.
        stopSearchForChangedCriteria()
        cancelMaterializations(reportCancellation: false)
        applyConfiguration(template.configuration)
        searchField.stringValue = template.pattern
        // `applyConfiguration` faerbt zuletzt — aber noch den ALTEN Text.
        // Ohne diese Zeile stand ein geladenes Regex-Muster ungefaerbt im
        // Feld, bis der naechste Tastendruck kam. `insertTemplate` und
        // `handleFavenioURL` setzen den Text schon vor dem Faerben.
        recolorRegexField()
        var note = L10n.isGerman
            ? "Vorlage „\(template.name)“ geladen — ↩ startet die Suche."
            : "Template \"\(template.name)\" loaded — press ↩ to search."
        if let roots = template.roots { setSearchRoots(roots) }
        if let missing = template.missingRootMessage {
            note += " " + missing
        }
        // Ein Feld, das das Menü nicht kennt (andere Feldliste des Kerns),
        // fällt auf „Alle Textfelder" zurück — das steht dann dabei, statt
        // dass die Vorlage still breiter sucht als gespeichert.
        if template.configuration.mode == .metadata,
           let field = template.configuration.metadataField,
           selectedMetadataField != field {
            note += L10n.isGerman
                ? " Metadatenfeld „\(field)“ ist unbekannt — es gilt „Alle Textfelder“."
                : " Metadata field \"\(field)\" is unknown — using \"All text fields\"."
        }
        searchPhase = .idle
        progressPath = nil
        // Eine geladene Vorlage ist eine gelungene Vorlagenaktion: Sie nimmt
        // den vorherigen Vorlagenfehler zurück.
        clearTemplateFailure()
        templateNote = note
        refreshStatus()
        window?.makeFirstResponder(searchField)
    }

    @objc func manageTemplates(_ sender: Any?) {
        if templateManager == nil {
            templateManager = SearchTemplateManager(owner: self)
        }
        templateManager?.show()
    }

    // ---------- RegEx: Vorlagen + Syntaxfärbung ----------

    /// Klick auf „Regex-Vorlagen": aufklappende Liste nach Kategorien.
    @objc func showTemplatesMenu(_ sender: NSButton) {
        let menu = NSMenu()
        var lastCategory: String?
        for template in regexTemplates {
            if template.category != lastCategory {
                if lastCategory != nil { menu.addItem(.separator()) }
                let header = NSMenuItem(title: template.category, action: nil,
                                        keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
                lastCategory = template.category
            }
            let item = NSMenuItem(title: template.name,
                                  action: #selector(insertTemplate(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = template.regex
            item.toolTip = "\(template.regex)   —   " + tr("z. B. ", "e.g. ") + template.example
            menu.addItem(item)
        }
        if let host = sender.superview {
            menu.popUp(positioning: nil,
                       at: NSPoint(x: sender.frame.minX, y: sender.frame.minY),
                       in: host)
        }
    }

    /// Vorlage übernehmen: ins Suchfeld setzen, Regex-Modus an, einfärben.
    @objc func insertTemplate(_ sender: NSMenuItem) {
        guard let regex = sender.representedObject as? String else { return }
        regexCheckbox.state = .on
        searchField.stringValue = regex
        window.makeFirstResponder(searchField)
        recolorRegexField()
    }

    /// Regex-Checkbox umgeschaltet → Feld ein-/ausfärben.
    @objc func regexToggled() {
        if regexCheckbox.state == .on { fuzzyCheckbox.state = .off }
        recolorRegexField()
        criteriaChanged()
    }

    @objc func criteriaChanged() {
        filters.refreshTitle()
        stopSearchForChangedCriteria()
    }
    @objc func toggleFuzzy() {
        if fuzzyCheckbox.state == .on {
            exactCheckbox.state = .off
            regexCheckbox.state = .off
            recolorRegexField()
        }
        criteriaChanged()
    }

    @objc func toggleExact() {
        if exactCheckbox.state == .on { fuzzyCheckbox.state = .off }
        filters.refreshTitle()
        startSearch()
    }

    private func updateSearchButton() {
        let running = activeSearchRun != nil
        stopButton.title = running ? tr("Stopp", "Stop") : tr("Suchen", "Search")
        stopButton.toolTip = running ? tr("Suche stoppen", "Stop search") : tr("Suche starten (↩)", "Start search (↩)")
    }

    @objc func searchOrStop() {
        if activeSearchRun != nil { stopSearchClicked() } else { startSearch() }
    }

    /// Live-Färbung des Suchfelds beim Tippen (nur im Regex-Modus).
    func controlTextDidChange(_ notification: Notification) {
        searchActions.cancelFinderTemplate()
        if let field = notification.object as? NSTextField, pixelFields.contains(where: { $0 === field }) {
            // Die sichtbare Konfiguration gehört ab jetzt zu einem neuen
            // Lauf. Alte Treffer dürfen keinen neuen Fehlerstatus überholen.
            stopSearchForChangedCriteria()
            filters.refreshTitle()
            return
        }
        guard notification.object as? NSSearchField === searchField else { return }
        recolorRegexField()
        updatePreviousSearchNote()
        refreshResultHint()
    }

    /// Färbt den Suchtext nach RegEx-Token-Art ein (Schema von Fastra) —
    /// oder setzt ihn auf die Standardfarbe zurück, wenn Regex aus ist.
    /// Verändert nur Farb-Attribute, nie den Text → Cursor bleibt stehen.
    func recolorRegexField() {
        let editor = searchField.currentEditor() as? NSTextView
        let text = editor?.string ?? searchField.stringValue
        let full = NSRange(location: 0, length: (text as NSString).length)
        let regexOn = regexCheckbox.state == .on
        let base: NSColor = regexOn ? RegexHighlighter.literalColor
                                    : .textColor

        if let storage = editor?.textStorage {
            storage.beginEditing()
            storage.removeAttribute(.foregroundColor, range: full)
            storage.addAttribute(.foregroundColor, value: base, range: full)
            if regexOn {
                for (range, kind) in RegexHighlighter.tokenize(text) {
                    storage.addAttribute(.foregroundColor,
                                         value: RegexHighlighter.color(for: kind),
                                         range: range)
                }
            }
            storage.endEditing()
            editor?.typingAttributes[.foregroundColor] = base
        } else {
            // Feld nicht im Fokus → über den attributierten Wert färben.
            let attributed = NSMutableAttributedString(string: text)
            attributed.addAttribute(.foregroundColor, value: base, range: full)
            if regexOn {
                for (range, kind) in RegexHighlighter.tokenize(text) {
                    attributed.addAttribute(.foregroundColor,
                                            value: RegexHighlighter.color(for: kind),
                                            range: range)
                }
            }
            searchField.attributedStringValue = attributed
        }
    }

    override var resultFilterRoot: String? { SearchRoots(searchControl.run?.input.roots ?? searchRoots).single }
    override func flushResultFilterPending() { flushPending() }
    override func resultViewWillChange() {
        super.resultViewWillChange()
        searchControl.handoff.cancelPending()
        searchControl.changed()
    }
    override func replaceFilteredHits(_ incoming: [Hit], keepingSelection selection: Set<HitIdentity>) {
        hits = incoming
        statistics = .over(incoming)
        applyHitsToTable(keepingSelection: selection)
        refreshStatus()
    }
    override func appendFilteredHits(_ incoming: [Hit], keepingSelection selection: Set<HitIdentity>) {
        incoming.forEach { statistics.add($0) }
        appendStreamedHits(incoming, keepingSelection: selection) { selection, projectionCurrent in
            applyHitsToTable(keepingSelection: selection, resort: false, projectionCurrent: projectionCurrent)
        }
        refreshStatus()
    }

    /// Ersetzt den Trefferstand für Suchstart und beide Quick-Übergaben.
    /// Vorlagen benutzen diesen Weg nicht: Sie ändern nur die Suchoptionen.
    func replaceSearchResults(_ incoming: [Hit]) {
        searchActions.rememberPreviousSearch()
        thumbnailController?.prepareForNewSearch()
        recordingComparison = nil
        previousSearchNote.isHidden = true
        stopSearch()
        resultFilter.clearForSearch()
        // Vorschau und Öffnen gehören zur alten Liste. Der Abbruch verhindert,
        // dass ein fertiger Auftrag später einen verschwundenen Treffer öffnet.
        cancelMaterializations(reportCancellation: false)
        hits = incoming
        pending = []
        seenHitIdentities = Set(incoming.map { $0.identity })
        trashedPaths = TrashedPaths()
        statistics = .over(incoming)
        skippedCount = 0
        progressPath = nil
        // Auch die leere Liste geht durch dieselbe Sortier-/Auswahlpflege.
        applyHitsToTable(keepingSelection: [])
        searchControl.imported(controlInput)
        searchReportController.begin(configuration: controlInput.object, state: "recorded")
    }

    @objc func startSearch() { startSearchWithReference(nil) }

    func startSearchWithReference(_ referenceTime: String?, comparing recording: SearchRecording? = nil) {
        replaceSearchResults([])
        recordingComparison = recording.map(RecordingComparison.init)
        searchControl.begin(controlInput)
        searchReportController.reset()
        searchPhase = .idle
        guard validatePixelInputs() else {
            if case .failed(let reason) = searchPhase { searchControl.failed(reason) }
            finishRecordingComparison()
            return
        }
        let pattern = searchField.stringValue
            .trimmingCharacters(in: .whitespaces)
        // Ohne Muster nur dann suchen, wenn ein Maß- oder Faktenfilter gesetzt ist —
        // „alle Bilder über 1000 px" ist eine vollständige Frage.
        guard !pattern.isEmpty || searchConfiguration.hasPositiveFilter else {
            searchControl.failed(tr("Suchmuster oder positiver Filter fehlt.", "Search pattern or positive filter is missing."))
            refreshStatus()
            finishRecordingComparison()
            return
        }
        launchSearch(pattern: pattern, dateReferenceTime: referenceTime, frozenDateResolution: recording?.dateResolution)
        if activeSearchRun == nil { finishRecordingComparison() }
    }

    /// Setzt alle Suchoptionen der Oberfläche aus einer Konfiguration — die
    /// Gegenrichtung zu `searchConfiguration`. Genau EINE Stelle dafür; die
    /// Quick-Übergabe und das Laden einer Vorlage gehen beide hier durch.
    func applyConfiguration(_ configuration: SearchConfiguration) {
        if hits.isEmpty { showSearchColumns(configuration, query: searchField.stringValue) }
        criteriaControl.applyJSON(configuration.criteriaJSON)
        selectMode(configuration.mode)
        selectMetadataField(configuration.metadataField)
        for (field, text) in zip(pixelFields, configuration.pixelTexts) { field.stringValue = text }
        filterView.apply(configuration)
        archivesCheckbox.state = configuration.archives ? .on : .off
        hiddenCheckbox.state = configuration.includeHidden ? .on : .off
        regexCheckbox.state = configuration.regex ? .on : .off
        caseCheckbox.state = configuration.caseSensitive ? .on : .off
        exactCheckbox.state = configuration.exact ? .on : .off
        fuzzyCheckbox.state = configuration.fuzzyName ? .on : .off
        filters.refreshTitle()
        typeControl.selectedSegment = ["both", "files", "dirs"].firstIndex(of: configuration.only) ?? 0
        recolorRegexField()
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
        configuration.regex = regexCheckbox.state == .on
        configuration.caseSensitive = caseCheckbox.state == .on
        configuration.metadataField = selectedMetadataField
        configuration.only = ["both", "files", "dirs"][max(0, min(2, typeControl.selectedSegment))]
        configuration.criteriaJSON = criteriaControl.queryJSON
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
            searchPhase = .failed(error)
            refreshStatus()
            return false
        }
        return true
    }

    var selectedMode: SearchTextMode {
        SearchTextMode.allCases[
            max(0, min(SearchTextMode.allCases.count - 1,
                       modeControl.indexOfSelectedItem))]
    }

    func selectMode(_ mode: SearchTextMode) {
        modeControl.selectItem(at: SearchTextMode.allCases.firstIndex(of: mode) ?? 0)
        fieldPopup.isHidden = mode != .metadata
        filterView.showsOCR = mode == .document
        fuzzyCheckbox.isHidden = mode != .name
        filters.refreshTitle()
    }

    /// Das gewählte Metadatenfeld — nil heißt „alle Textfelder".
    var selectedMetadataField: String? {
        guard selectedMode == .metadata, fieldPopup.indexOfSelectedItem > 0
        else { return nil }
        return fieldPopup.titleOfSelectedItem
    }

    func selectMetadataField(_ field: String?) {
        if let field, fieldPopup.itemTitles.contains(field) {
            fieldPopup.selectItem(withTitle: field)
        } else {
            fieldPopup.selectItem(at: 0)
        }
    }

    @objc func modeChanged() {
        if hits.isEmpty { updateSearchColumns(mode: selectedMode) }
        selectMode(selectedMode)
        if selectedMode != .name { fuzzyCheckbox.state = .off }
        criteriaChanged()
    }

    /// Fertige Treffer der Schnellsuche (≤20) sofort zeigen und die Suche
    /// hier LIVE fortsetzen. Die schon gezeigten Treffer werden über
    /// `seenHitIdentities` nicht doppelt gelistet.
    func continueSearch(from file: URL) {
        guard let payload = consumeQuickHandoffPayload(file) else {
            rejectQuickHandoff()
            return
        }
        continueSearch(payload: payload)
    }

    func continueSearch(payload: QuickHandoffPayload) {
        guard let payload = payload.bound(to: payload.roots ?? searchRoots) else {
            presentActionIssue(summary: tr("Die Herkunft der übergebenen Treffer passt nicht zu den Suchbereichen.", "The origin of transferred hits does not match the search scopes."), detail: nil)
            return
        }
        if let configuration = payload.configuration { applyConfiguration(configuration) }
        if let roots = payload.roots { setSearchRoots(roots) }
        replaceSearchResults(payload.hits)
        applyHitsToTable(keepingSelection: payload.selection)
        searchPhase = .handedOver
        guard validatePixelInputs() else { return }
        let pattern = searchField.stringValue
            .trimmingCharacters(in: .whitespaces)
        // Wie startSearch(): ohne Muster nur weitersuchen, wenn ein
        // Maß- oder Faktenfilter gesetzt ist. Die Schnellsuche übergibt genau so eine
        // reine Maßsuche, und die Fortsetzung darf sie nicht abbrechen.
        guard !pattern.isEmpty || searchConfiguration.hasPositiveFilter else {
            refreshStatus()
            return
        }
        launchSearch(pattern: pattern, dateReferenceTime: payload.configuration?.dateReferenceTime, frozenDateResolution: payload.dateResolution)
    }

    /// Startet den Suchprozess und streamt Treffer in die (evtl. schon per
    /// `continueSearch` vorbelegte) Tabelle. Setzt hits/seenHitIdentities NICHT
    /// zurück — das machen die Aufrufer je nach Fall.
    func launchSearch(pattern: String, dateReferenceTime: String? = nil, frozenDateResolution: Data? = nil) {
        let configuration = searchConfiguration.forNewRun(reference: dateReferenceTime)
        searchControl.begin(ControlSearchInput(pattern: pattern, roots: searchRoots,
                                              options: configuration))
        searchReportController.begin(configuration: searchControl.run?.input.object ?? controlInput.object)
        guard validatePixelInputs() else {
            if case .failed(let reason) = searchPhase {
                searchControl.failed(reason)
                searchReportController.end("failed", exit: SearchExit(status: 2, reason: .exit, errorMessage: reason))
            }
            return
        }
        templateNote = nil
        clearTemplateFailure()
        exportStatus = nil
        // Kein Teilstart, wenn auch nur ein deklarierter Bereich fehlt.
        if let problem = SearchRoots(searchRoots).liveProblem {
            searchControl.failed(problem)
            searchReportController.end("failed", exit: SearchExit(status: 2, reason: .exit, errorMessage: problem))
            searchPhase = .failed(problem)
            refreshStatus()
            return
        }
        guard let arguments = configuration.arguments(
            pattern: pattern, roots: searchRoots, progress: true, frozenDateResolution: frozenDateResolution)
        else {
            let problem = findCLI() == nil
                ? tr("favenio.py nicht gefunden.", "favenio.py not found.")
                : tr("Suchmuster oder Filter ungültig.", "Invalid search pattern or filters.")
            searchControl.failed(problem)
            searchReportController.end("failed", exit: SearchExit(status: 2, reason: .exit, errorMessage: problem))
            searchPhase = .failed(problem)
            refreshStatus()
            return
        }

        showSearchColumns(configuration, query: pattern)
        searchActions.history.record(SearchActionQuery(pattern: pattern, roots: searchRoots, configuration: configuration))
        let run = SearchRunner()
        activeSearchRun = run
        run.start(arguments: searchOutputArguments(arguments), onBatch: { [weak self, weak run] hits, progress in
            guard let self, let run, self.activeSearchRun === run else { return }
            if let progress {
                self.progressPath = progress
                self.refreshStatus()
            }
            self.enqueueSearchHits(hits)
        }, onReport: { [weak self, weak run] report in
            guard let self, let run, self.activeSearchRun === run else { return }
            self.searchReportController.accept(report)
        }, completion: { [weak self, weak run] exit in
            guard let self, let run, self.activeSearchRun === run else { return }
            self.finishSearchRun(run, exit: exit)
        })
        updateSearchButton()
        skippedCount = 0
        searchPhase = .running
        progressPath = nil
        refreshStatus()
        // Die Tabelle nicht bei jedem einzelnen Treffer neu laden,
        // sondern gebündelt ein paar Mal pro Sekunde.
        flushTimer = Timer.scheduledTimer(withTimeInterval: 0.15,
                                          repeats: true) { [weak self] _ in
            self?.flushPending()
        }
    }

    func stopSearch() {
        let run = activeSearchRun
        activeSearchRun = nil
        if run != nil { searchControl.cancelled(); searchReportController.end("cancelled") }
        run?.cancel()
        flushTimer?.invalidate()
        flushTimer = nil
        updateSearchButton()
    }

    /// Ein Filter oder Maßfeld wurde geändert: Der laufende Lauf gehört zu
    /// den alten Kriterien. Anhalten, aber die schon empfangenen Treffer
    /// noch zeigen — `stopSearch()` allein ließ bis zu 150 ms Nachschub
    /// unsichtbar in `pending` liegen, während die Fußzeile ihn mitzählte.
    /// Ein Fehler der Maßfelder bleibt stehen, solange er besteht.
    func stopSearchForChangedCriteria() {
        searchActions.cancelFinderTemplate()
        stopSearch()
        flushPending()
        updatePreviousSearchNote()
        progressPath = nil
        if validatePixelInputs() {
            searchPhase = .idle
        }
        refreshStatus()
        finishRecordingComparison()
    }

    /// Klick auf den Stopp-Button: laufende Suche abbrechen.
    @objc func stopSearchClicked() {
        guard activeSearchRun != nil else { return }
        stopSearch()
        searchPhase = .stopped
        progressPath = nil
        flushPending()
        refreshStatus()
        finishRecordingComparison()
    }

    /// Sortieren, neu laden und dieselben Treffer wieder auswählen.
    ///
    /// Jede Trefferübernahme muss hier durch: `continueSearch()` und
    /// `loadResults()` luden vorher einfach neu und wandten eine bereits
    /// aktive Sortierung nicht an. Enthielt der fortgesetzte Lauf nur die
    /// übergebenen Treffer, blieb `pending` leer, `flushPending()` lief nie —
    /// und die Kopfzeile zeigte eine Sortierung, der die Liste nicht folgte
    /// (Review-Fund 2026-08-17).
    ///
    /// `reloadData()` behält die Auswahl nach ZEILENNUMMER. Nach Sortieren,
    /// Entfernen oder einer Übergabe aus der Schnellsuche zeigt dieselbe
    /// Nummer auf einen anderen Treffer; deshalb wird die Auswahl vorher
    /// geleert und danach ausschließlich über die Trefferidentität gesetzt — auch bei
    /// leerer Auswahlmenge (Review-Fund 2026-09-02). Die Zwischenschritte lösen
    /// keine Auswahl-Benachrichtigung aus, sonst flackerte die Vorschau bei
    /// jedem Nachschub; am Ende wird sie nur nachgeladen, wenn sie jetzt
    /// andere Dateien meint.
    func applyHitsToTable(keepingSelection selectedIdentities: Set<HitIdentity>,
                          resort: Bool = true, projectionCurrent: Bool = false) {
        searchControl.changed()
        if resort { sortHits() }
        isRestoringSelection = true
        if !projectionCurrent { resultGrouping.rebuild() }
        tableView.deselectAll(nil)
        tableView.reloadData()
        if !selectedIdentities.isEmpty {
            tableView.selectRowIndexes(tableRows(for: selectedIdentities), byExtendingSelection: false)
        }
        isRestoringSelection = false
        contextRow = -1
        refreshContentPreview()
        if !isAppendingStreamedHits { reloadPreviewIfSelectionChanged() }
        resultFilter.refresh()
    }

    /// Nimmt neue Treffer des aktuellen Laufs an. Bewusst entfernte oder
    /// in den Papierkorb gelegte Dateien dürfen nicht erneut erscheinen.
    func enqueueSearchHits(_ incoming: [Hit]) {
        let scope = SearchRoots(searchControl.run?.input.roots ?? searchRoots)
        for original in incoming {
            guard let hit = scope.carrying(original) else { continue }
            recordingComparison?.accept(hit)
            guard !trashedPaths.contains(hit.filesystemPath) else { continue }
            if seenHitIdentities.insert(hit.identity).inserted { pending.append(hit) }
        }
    }

    /// Offene Vorschau nachziehen, wenn die Auswahl jetzt andere Dateien
    /// meint als die, die sie zeigt.
    func reloadPreviewIfSelectionChanged() {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              QLPreviewPanel.shared().isVisible else { return }
        refreshPreview()
    }

    /// Ladezustand des Auspackens in der Fußzeile (Teil von statusText).
    override func presentMaterializationState() { refreshStatus() }

    func flushPending() {
        guard !pending.isEmpty else { return }
        let incoming = pending
        let firstBatch = hits.isEmpty
        pending = []
        if resultFilter.isActive {
            resultFilter.append(incoming)
            searchControl.changed()
        } else {
            incoming.forEach { statistics.add($0) }
            let reloaded = appendStreamedHits(incoming) { selection, projectionCurrent in
                applyHitsToTable(keepingSelection: selection, resort: false, projectionCurrent: projectionCurrent)
            }
            if !reloaded { searchControl.changed() }
        }
        if firstBatch { updatePreviousSearchNote() }
        refreshStatus()
    }

    func finishSearchRun(_ run: SearchRunner, exit: SearchExit) {
        guard activeSearchRun === run else { return }
        searchControl.finished(exit)
        searchReportController.end(searchExitIsError(exit.status, reason: exit.reason) ? "failed" : "finished", exit: exit)
        flushPending()
        flushTimer?.invalidate()
        flushTimer = nil
        activeSearchRun = nil
        updateSearchButton()
        progressPath = nil
        skippedCount = exit.warningCount
        searchPhase = searchExitIsError(exit.status, reason: exit.reason)
            ? .failed(searchFailureText(exit)) : .finished
        refreshStatus()
        finishRecordingComparison()
    }

    // ---------- Tabelle ----------

    func numberOfRows(in tableView: NSTableView) -> Int { resultTableRowCount }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        resultGrouping.projection.group(at: row) != nil
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        hitIndex(forTableRow: row) != nil
    }

    /// Welche Datumsstufe eine Datumsspalte bei ihrer aktuellen Breite
    /// zeigt. Die Zelle hat je 2 pt Rand, und ein Muster, das haargenau
    /// passt, kürzte AppKit trotzdem mit „…" — deshalb 8 pt Luft.
    func dateStage(for column: NSTableColumn) -> Int {
        let key = column.identifier.rawValue
        if let known = dateStages[key], known.width == column.width {
            return known.stage
        }
        let stage = dateColumnStage(forWidth: column.width - 8,
                                    font: dateFont)
        dateStages[key] = (column.width, stage)
        return stage
    }

    @objc func columnDidResize(_ notification: Notification) {
        guard let column = notification.userInfo?["NSTableColumn"]
                as? NSTableColumn,
              Self.dateColumns.contains(column.identifier.rawValue),
              let previous = dateStages[column.identifier.rawValue]?.stage
        else { return }
        guard dateStage(for: column) != previous else { return }
        let columnIndex = tableView.column(withIdentifier: column.identifier)
        guard columnIndex >= 0 else { return }
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return }
        tableView.reloadData(
            forRowIndexes: IndexSet(integersIn:
                visible.location ..< visible.location + visible.length),
            columnIndexes: IndexSet(integer: columnIndex))
    }

    func tableView(_ tableView: NSTableView,
                   viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        if let header = resultGrouping.header(at: row) { return header }
        // Zellbau samt Bereichsprüfung in der Basisklasse — dort steht
        // auch, warum `row < hits.count` Pflicht ist.
        guard let column = tableColumn,
              let cell = hitCell(tableView, column: column, row: row)
        else { return nil }
        guard let index = hitIndex(forTableRow: row) else { return nil }
        let hit = hits[index]
        cell.textField?.font = Self.dateColumns.contains(column.identifier.rawValue)
            ? dateFont : NSFont.systemFont(ofSize: NSFont.systemFontSize)
        renderResultColumn(column, cell: cell, hit: hit) { value in
            formatDateColumn(value, stage: dateStage(for: column))
        }
        return cell
    }

    /// Header-Klick: Trefferliste nach der gewählten Spalte sortieren.
    func tableView(_ tableView: NSTableView,
                   sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        applyHitsToTable(keepingSelection: selectedHitIdentities())
    }

    /// Drag & Drop: Was schon als Datei vorliegt — jede normale Datei, jeder
    /// schon ausgepackte Eintrag —, geht als URL ins Pasteboard. Ein noch
    /// nicht ausgepackter Archiv-Eintrag geht als DATEIVERSPRECHEN
    /// (`NSFilePromiseProvider`): AppKit will in diesem Callback sofort eine
    /// Antwort, und bis 0.31.4 wurde deshalb hier synchron ausgepackt — beim
    /// Anfassen der Zeile, auf dem Main-Thread. Das Versprechen löst der
    /// Empfänger (Finder) erst beim Ablegen ein; dann packt derselbe
    /// Manager im Hintergrund aus (`filePromiseProvider(_:writePromiseTo:)`).
    /// Abwägung in `tests/MATERIALIZATION_MEASUREMENTS.md`.
    func tableView(_ tableView: NSTableView,
                   pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let index = hitIndex(forTableRow: row) else { return nil }
        return hitPasteboardWriter(index)
    }

    // ---------- Aktionen (Doppelklick, Kontextmenü) ----------

    /// Zeilen, auf die sich eine Aktion bezieht: die Auswahl, oder —
    /// falls außerhalb der Auswahl geklickt wurde — die geklickte Zeile.
    /// Was sich nicht öffnen ließ, steht in der Fußzeile.
    override func presentActionIssue(summary: String, detail: String?) {
        showStatus(detail.map { summary + " " + $0 } ?? summary)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard populateHitMenu(menu) else { return }
        addFastraMenuItems(to: menu)
        // Dieselben Listen-Aktionen wie im Ablage-Menü, mit denselben
        // Kürzeln daneben. Sie hängen nicht an einer öffenbaren Datei: Auch
        // ein Ordner im Archiv lässt sich aus der Liste werfen.
        menu.addItem(.separator())
        addResultListItems(to: menu)
    }

    /// Die drei Punkte, die auf die Trefferliste wirken — einmal gebaut, in
    /// beiden Menüs verwendet. Gebaut werden sie im Kern; hier stehen nur die
    /// Methoden, die sie aufrufen sollen.
    func addResultListItems(to menu: NSMenu) {
        populateResultListMenu(
            menu, target: self,
            selectors: ResultListMenuSelectors(
                exportSelection: #selector(exportSelectedHits(_:)),
                removeFromList: #selector(removeFromResults(_:)),
                moveToTrash: #selector(trashSelected(_:))))
    }

    // ---------- Trefferliste verfeinern, exportieren, löschen ----------

    /// „Ablage"-Menü: Export, Entfernen aus der Trefferliste und Papierkorb.
    /// Die Tastenkürzel stehen hier sichtbar daneben, damit sie niemand
    /// erraten muss.
    func installFileMenu() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: tr("Ablage", "File"))
        let exportAll = fileMenu.addItem(
            withTitle: tr("Alle Treffer exportieren…", "Export All Hits…"),
            action: #selector(exportAllHits(_:)), keyEquivalent: "e")
        exportAll.target = self
        fileMenu.addItem(.separator())
        for (title, action) in [
            (tr("Suchstand aufzeichnen…", "Record Search State…"), #selector(saveSearchRecording)),
            (tr("Suchaufzeichnung öffnen…", "Open Search Recording…"), #selector(openSearchRecording)),
            (tr("Suche erneut ausführen und vergleichen", "Re-run Search and Compare"), #selector(rerunSearchRecording)),
        ] {
            fileMenu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        fileMenu.addItem(.separator())
        addFastraMenuItems(to: fileMenu)
        fileMenu.addItem(.separator())
        addResultListItems(to: fileMenu)
        fileItem.submenu = fileMenu
        // Direkt hinter das App-Menü, also vor „Ansicht".
        mainMenu.insertItem(fileItem, at: min(1, mainMenu.numberOfItems))
    }

    /// Zeilen, die eine Menüaktion meint.
    ///
    /// Aus dem Rechtsklick-Menü der Tabelle gilt die AppKit-Konvention: Ein
    /// Klick außerhalb der Auswahl meint nur die geklickte Zeile. Aus dem
    /// Hauptmenü und vom Tastenkürzel gilt dagegen immer die Auswahl — dort
    /// gibt es keinen Klickort, und ein liegengebliebener `contextRow` eines
    /// früheren Rechtsklicks träfe sonst die falschen Dateien.
    func rows(for sender: Any?) -> [Int] {
        if let item = sender as? NSMenuItem, item.menu === tableView.menu {
            return actionRows()
        }
        return selectedHitIndices
    }

    /// Die Treffer zu einer Zeilenmenge, in Listenreihenfolge.
    func hitsAtRows(_ rows: [Int]) -> [Hit] {
        rows.sorted().compactMap { hits.indices.contains($0) ? hits[$0] : nil }
    }

    /// Ein ungültiger Menüpunkt gibt sein Tastenkürzel wieder frei. Genau
    /// deshalb löscht ⌫ im Suchfeld weiter ein Zeichen und ⌘⌫ dort weiter bis
    /// zum Zeilenanfang, statt an Dateien zu gehen: Beide Punkte gelten nur,
    /// solange die Trefferliste den Fokus hat. Im Rechtsklick-Menü der
    /// Trefferansicht entfällt diese Bedingung — dort ist der Bezug der Klick.
    ///
    /// Dieselbe Bedingung wie beim Tastaturmonitor: Das Hauptfenster muss das
    /// Tastaturfenster sein. Solange ein Blatt oder ein Alert offen ist,
    /// bleiben alle vier Punkte grau — sonst startete ⌘⌫ aus dem Exportdialog
    /// heraus einen zweiten Papierkorb-Dialog. „Alle Treffer exportieren"
    /// braucht keine Auswahl und deshalb auch keinen Fokus in der Trefferansicht.
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let fromTableMenu = item.menu === tableView.menu
        let mainWindowIsKey = window?.isKeyWindow == true
        switch item.action {
        case #selector(saveSearchRecording):
            return mainWindowIsKey && !exportIsBusy && activeSearchRun == nil
                && searchControl.run.map { $0.origin == "live" && $0.state != "running" } == true
        case #selector(openSearchRecording):
            return mainWindowIsKey && activeSearchRun == nil && !searchControl.handoff.busy
        case #selector(rerunSearchRecording):
            return mainWindowIsKey && searchControl.openedRecording != nil
        case #selector(showSelectedInFastra(_:)):
            let indices = rows(for: item)
            return (fromTableMenu || (mainWindowIsKey && resultListHasFocus))
                && indices.count == 1 && hits.indices.contains(indices[0]) && !hits[indices[0]].isDirectory
                && searchControl.run != nil && !searchControl.handoff.busy
        case #selector(cancelFastraHandoff(_:)):
            return (fromTableMenu || mainWindowIsKey) && searchControl.handoff.busy
        case #selector(removeFromResults(_:)), #selector(trashSelected(_:)):
            guard fromTableMenu
                    || (mainWindowIsKey
                        && resultListHasFocus)
            else { return false }
            return !rows(for: item).isEmpty
        case #selector(exportSelectedHits(_:)):
            guard !exportIsBusy,
                  fromTableMenu || (mainWindowIsKey && resultListHasFocus)
            else { return false }
            return !rows(for: item).isEmpty
        case #selector(exportAllHits(_:)):
            item.title = resultGrouping.isActive
                ? tr("Alle gefilterten Treffer exportieren…", "Export All Filtered Hits…")
                : resultFilter.isActive
                    ? tr("Sichtbare Treffer exportieren…", "Export Visible Hits…")
                    : tr("Alle Treffer exportieren…", "Export All Hits…")
            return !exportIsBusy && mainWindowIsKey && !hits.isEmpty
        default:
            return super.validateMenuItem(item)
        }
    }

    /// ⌫ bzw. Menü: Treffer nur aus der ANZEIGE werfen. Die Dateien bleiben
    /// unangetastet — das dient dem schrittweisen Verfeinern der Liste, bis
    /// nur noch übrig ist, was wirklich gemeint war.
    @objc func removeFromResults(_ sender: Any?) {
        let doomed = Set(hitsAtRows(rows(for: sender)).map { $0.identity })
        guard !doomed.isEmpty else {
            showStatus(tr("Kein Treffer ausgewählt.", "No hit selected."))
            return
        }
        let removed = removeHits { doomed.contains($0.identity) }
        showStatus(removed == 1
            ? tr("1 Treffer aus der Liste entfernt — die Datei bleibt.", "1 hit removed from results — file untouched.")
            : (L10n.isGerman
                ? "\(groupedNumber(removed)) Treffer aus der Liste entfernt — die Dateien bleiben."
                : "\(groupedNumber(removed)) hits removed from results — files untouched."))
    }

    /// Entfernt Treffer aus der Liste und stellt Kennzahlen, Sortierung und
    /// Auswahl wieder her. Danach steht die Auswahl auf der Zeile, die an die
    /// Stelle der ersten entfernten gerückt ist.
    @discardableResult
    func removeHits(where shouldRemove: (Hit) -> Bool) -> Int {
        resultFilter.remove(where: shouldRemove)
        guard let firstRemoved = hits.firstIndex(where: shouldRemove) else {
            return 0
        }
        let before = hits.count
        hits.removeAll(where: shouldRemove)
        // `seenHitIdentities` bleibt unangetastet: Ein noch laufender Suchlauf soll
        // einen bewusst entfernten Treffer nicht gleich wieder einfügen.
        statistics = .over(hits)
        applyHitsToTable(keepingSelection: [])
        if !hits.isEmpty, let row = tableRow(forHitIndex: min(firstRemoved, hits.count - 1)) {
            tableView.selectRowIndexes(
                [row], byExtendingSelection: false)
        }
        refreshStatus()
        return before - hits.count
    }

    /// ⌘⌫ bzw. Menü: Die ausgewählten Dateien in den Papierkorb legen — nach
    /// Rückfrage, in EINEM `recycle`-Aufruf (damit auch eine sehr große
    /// Auswahl nicht Datei für Datei abgearbeitet wird) und mit dem
    /// Papierkorb-Geräusch des Finders.
    @objc func trashSelected(_ sender: Any?) {
        let targets = hitsAtRows(rows(for: sender))
        let split = trashableHits(targets)
        guard !split.trashable.isEmpty else {
            showStatus(targets.isEmpty
                ? tr("Kein Treffer ausgewählt.", "No hit selected.")
                : tr("Einträge in einem Archiv lassen sich nicht löschen.", "Items inside an archive cannot be deleted."))
            return
        }
        let text = trashConfirmationText(trashable: split.trashable,
                                         skipped: split.skipped)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text.message
        alert.informativeText = text.info
        alert.addButton(withTitle: tr("In den Papierkorb", "Move to Trash"))
        alert.addButton(withTitle: tr("Abbrechen", "Cancel")).keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        trashHits(split.trashable) { [weak self] trashed, error in
            guard let self else { return }
            guard !trashed.isEmpty else {
                self.showStatus(tr("Nichts in den Papierkorb gelegt: ", "Nothing moved to Trash: ")
                    + (error?.localizedDescription ?? tr("unbekannter Fehler", "unknown error")))
                return
            }
            playFinderTrashSound()
            // Mit einem Archiv verschwinden auch seine Einträge aus der
            // Liste, mit einem Ordner alles darunter: Hinter ihnen liegt
            // jetzt keine Datei mehr. Dasselbe gilt für schon vorgemerkte
            // und für noch eintreffende Treffer des laufenden Suchprozesses.
            for hit in split.trashable where trashed[hit.filesystemPath] != nil {
                self.trashedPaths.insert(hit.filesystemPath,
                                         isDirectory: hit.isDirectory)
            }
            self.pending.removeAll {
                self.trashedPaths.contains($0.filesystemPath)
            }
            self.removeHits { self.trashedPaths.contains($0.filesystemPath) }
            let failed = split.trashable.count - trashed.count
            let moved = L10n.isGerman
                ? "\(groupedNumber(trashed.count)) in den Papierkorb gelegt"
                : "Moved \(groupedNumber(trashed.count)) \(trashed.count == 1 ? "item" : "items") to the Trash"
            let failedPart = L10n.isGerman
                ? ", \(groupedNumber(failed)) nicht: "
                : ", \(groupedNumber(failed)) failed: "
            self.showStatus(failed == 0
                ? moved + "."
                : moved + failedPart
                    + (error?.localizedDescription ?? tr("unbekannter Fehler", "unknown error")))
        }
    }

    @objc func exportAllHits(_ sender: Any?) {
        guard !exportIsBusy else { return }
        runExport(hits, scope: resultGrouping.isActive
            ? tr("alle gefilterten Treffer einschließlich eingeklappter Gruppen", "all filtered hits including collapsed groups")
            : resultFilter.isActive
                ? tr("sichtbare Treffer", "visible hits")
                : tr("alle Treffer", "all hits"))
    }

    @objc func exportSelectedHits(_ sender: Any?) {
        guard !exportIsBusy else { return }
        runExport(hitsAtRows(rows(for: sender)), scope: tr("Auswahl", "selection"))
    }

    /// Vorschlag für den Dateinamen: der Suchbegriff, von allem befreit, was
    /// in einem Dateinamen nichts zu suchen hat.
    func exportBaseName() -> String {
        let query = searchField.stringValue
            .trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return tr("Favenio-Treffer", "Favenio-Hits") }
        let cleaned = query.components(
            separatedBy: CharacterSet(charactersIn: "/:\n\r")).joined(
                separator: "-")
        return "Favenio-" + String(cleaned.prefix(60))
    }

    /// Sichern-Dialog mit Format-Aufklappmenü und anschließendes Schreiben.
    func runExport(_ selected: [Hit], scope: String) {
        guard !exportIsBusy else { return }
        guard !selected.isEmpty else {
            exportStatus = tr("Kein Treffer zum Exportieren.", "No hits to export.")
            refreshStatus()
            return
        }
        let formats = HitExportFormat.allCases
        let popUp = NSPopUpButton(frame: NSRect(x: 0, y: 0,
                                                width: 340, height: 26))
        formats.forEach { popUp.addItem(withTitle: $0.title) }
        popUp.target = self
        popUp.action = #selector(exportFormatChanged(_:))
        let label = NSTextField(labelWithString: tr("Format:", "Format:"))
        let row = NSStackView(views: [label, popUp])
        row.orientation = .horizontal
        row.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)

        let panel = NSSavePanel()
        panel.message = L10n.isGerman ? "Trefferliste exportieren (\(scope))" : "Export hit list (\(scope))"
        panel.nameFieldStringValue = exportBaseName() + "."
            + formats[0].fileExtension
        panel.accessoryView = row
        exportSavePanel = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            self?.exportSavePanel = nil
            guard response == .OK, let url = panel.url,
                  let self else { return }
            let format = formats[max(0, popUp.indexOfSelectedItem)]
            let count = groupedNumber(selected.count)
            self.exportStatus = L10n.isGerman
                ? "Export läuft: \(count) Treffer…"
                : "Exporting \(count) \(selected.count == 1 ? "hit" : "hits")…"
            self.refreshStatus()
            self.exportWriter.write(selected, format: format, to: url) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.exportStatus = (L10n.isGerman
                        ? "\(count) Treffer exportiert: "
                        : "Exported \(count) \(selected.count == 1 ? "hit" : "hits"): ")
                        + abbreviateHome(url.path)
                case .failure(let error):
                    self.exportStatus = tr("Export fehlgeschlagen: ", "Export failed: ") + error.localizedDescription
                }
                self.refreshStatus()
            }
        }
    }

    /// Anderes Format gewählt → Endung im Dateinamen mitziehen.
    @objc func exportFormatChanged(_ sender: NSPopUpButton) {
        guard let panel = exportSavePanel else { return }
        let format = HitExportFormat.allCases[
            max(0, sender.indexOfSelectedItem)]
        let base = (panel.nameFieldStringValue as NSString)
            .deletingPathExtension
        panel.nameFieldStringValue = base + "." + format.fileExtension
    }
}

// MARK: - RegEx-Syntaxfärbung (Farbschema von Fastra übernommen)
//
// Fastra tokenisiert mit tree-sitter; das ist für Favenios Ein-Datei-Prinzip
// zu schwer. Hier ein schlanker linearer Scanner, der dieselben Token-Arten
// und exakt dieselben Farben (Fastra Theme/RegexFieldView) liefert.

enum RegexTokenKind {
    case anchor          // ^ $ \b \B
    case characterClass  // [...] \d \w \s .
    case quantifier      // * + ? {n,m}
    case groupDelimiter  // ( ) (?: (?<name> (?= …
    case alternation     // |
    case escape          // \. \n \t …
    case backreference   // \1 \k<name>
    case error           // unvollständig (offene Klasse, Backslash am Ende)
}

enum RegexHighlighter {
    /// Basisfarbe für gewöhnliche Zeichen (Lesbarkeit, kein Akzent).
    static let literalColor = NSColor.textColor

    /// Dynamische Farbe je Token-Art — Werte 1:1 aus Fastra.
    static func color(for kind: RegexTokenKind) -> NSColor {
        func pair(_ l: (Int, Int, Int), _ d: (Int, Int, Int)) -> NSColor {
            NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua])
                    == .darkAqua
                let (r, g, b) = dark ? d : l
                return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255,
                               blue: CGFloat(b) / 255, alpha: 1)
            }
        }
        switch kind {
        case .anchor:         return pair((0xA3, 0x39, 0x2A), (0xE8, 0x8D, 0x7C))
        case .characterClass: return pair((0x2A, 0x66, 0xB5), (0x7F, 0xB0, 0xEE))
        case .quantifier:     return pair((0xB5, 0x6C, 0x1A), (0xDF, 0xA2, 0x5A))
        case .groupDelimiter: return pair((0x70, 0x20, 0xA0), (0xC0, 0x8A, 0xE8))
        case .alternation:    return pair((0x1A, 0x40, 0x80), (0x86, 0xA9, 0xE0))
        case .escape:         return pair((0x2F, 0x5D, 0x3A), (0x94, 0xCE, 0x9F))
        case .backreference:  return pair((0xA4, 0x66, 0xD9), (0xC0, 0x9A, 0xE8))
        case .error:          return pair((0xCC, 0x00, 0x00), (0xFF, 0x6B, 0x5E))
        }
    }

    /// Zerlegt das Muster in gefärbte Token. Gewöhnliche Zeichen werden NICHT
    /// als Token ausgegeben — sie behalten die Basisfarbe. Ranges sind
    /// UTF-16-NSRange (dieselbe Einheit wie NSTextStorage).
    static func tokenize(_ pattern: String) -> [(NSRange, RegexTokenKind)] {
        let s = pattern as NSString
        let n = s.length
        var i = 0
        var out: [(NSRange, RegexTokenKind)] = []
        func isDigit(_ c: unichar) -> Bool { c >= 0x30 && c <= 0x39 }
        func push(_ location: Int, _ length: Int, _ kind: RegexTokenKind) {
            out.append((NSRange(location: location, length: length), kind))
        }
        while i < n {
            let c = s.character(at: i)
            switch c {
            case 0x5C:   // \  Backslash-Sequenz
                if i + 1 >= n { push(i, 1, .error); i += 1; break }
                let d = s.character(at: i + 1)
                switch d {
                case 0x62, 0x42:                               // b B → Anker
                    push(i, 2, .anchor); i += 2
                case 0x64, 0x44, 0x77, 0x57, 0x73, 0x53:       // d D w W s S
                    push(i, 2, .characterClass); i += 2
                case 0x31...0x39:                              // \1..\9
                    var j = i + 1
                    while j < n && isDigit(s.character(at: j)) { j += 1 }
                    push(i, j - i, .backreference); i = j
                case 0x6B:                                     // \k<name>
                    var j = i + 2
                    if j < n && s.character(at: j) == 0x3C {
                        while j < n && s.character(at: j) != 0x3E { j += 1 }
                        if j < n { j += 1 }
                    }
                    push(i, j - i, .backreference); i = j
                default:
                    push(i, 2, .escape); i += 2                // \. \n \( …
                }
            case 0x5E, 0x24:                                   // ^ $
                push(i, 1, .anchor); i += 1
            case 0x2E:                                         // .
                push(i, 1, .characterClass); i += 1
            case 0x5B:                                         // [  Zeichenklasse
                var j = i + 1
                if j < n && s.character(at: j) == 0x5E { j += 1 }   // ^
                if j < n && s.character(at: j) == 0x5D { j += 1 }   // ] direkt am Anfang
                while j < n && s.character(at: j) != 0x5D {
                    if s.character(at: j) == 0x5C { j += 1 }         // Escape überspringen
                    j += 1
                }
                if j < n { push(i, j - i + 1, .characterClass); i = j + 1 }
                else { push(i, n - i, .error); i = n }              // offen → Fehler
            case 0x28:                                         // (  Gruppe
                var len = 1
                if i + 1 < n && s.character(at: i + 1) == 0x3F {    // (?
                    if i + 2 < n {
                        let e = s.character(at: i + 2)
                        if e == 0x3A || e == 0x3D || e == 0x21 {     // (?: (?= (?!
                            len = 3
                        } else if e == 0x3C {                        // (?<
                            if i + 3 < n && (s.character(at: i + 3) == 0x3D
                                             || s.character(at: i + 3) == 0x21) {
                                len = 4                              // (?<= (?<!
                            } else {                                 // (?<name>
                                var j = i + 3
                                while j < n && s.character(at: j) != 0x3E { j += 1 }
                                if j < n { j += 1 }
                                len = j - i
                            }
                        } else { len = 2 }                           // (?flags
                    } else { len = 2 }
                }
                push(i, len, .groupDelimiter); i += len
            case 0x29:                                         // )
                push(i, 1, .groupDelimiter); i += 1
            case 0x7C:                                         // |
                push(i, 1, .alternation); i += 1
            case 0x2A, 0x2B, 0x3F:                             // * + ?
                push(i, 1, .quantifier); i += 1
            case 0x7B:                                         // {  evtl. {n,m}
                var j = i + 1
                var digits = 0
                while j < n && isDigit(s.character(at: j)) { j += 1; digits += 1 }
                if j < n && s.character(at: j) == 0x2C {        // ,
                    j += 1
                    while j < n && isDigit(s.character(at: j)) { j += 1 }
                }
                if digits > 0 && j < n && s.character(at: j) == 0x7D {
                    push(i, j - i + 1, .quantifier); i = j + 1
                } else {
                    i += 1                                     // literales {
                }
            default:
                i += 1                                         // Literal → Basisfarbe
            }
        }
        return out
    }
}

// MARK: - Verwaltung der Suchvorlagen

/// Kleines Fenster mit der Vorlagenliste: Laden, Umbenennen (Name in der
/// Zeile bearbeiten), Löschen. Eigene Klasse, weil MainController schon
/// Datenquelle der Trefferliste ist — zwei Tabellen an einem Delegate
/// müssten sich bei jedem Aufruf gegenseitig auseinanderhalten.
final class SearchTemplateManager: NSObject, NSTableViewDataSource,
                                   NSTableViewDelegate, NSTextFieldDelegate {
    unowned let owner: MainController
    let window: NSWindow
    let templateTable = NSTableView()
    let summaryLabel = NSTextField(labelWithString: "")
    let loadButton = NSButton(title: tr("Laden", "Load"), target: nil, action: nil)
    let renameButton = NSButton(title: tr("Umbenennen", "Rename"), target: nil, action: nil)
    let deleteButton = NSButton(title: tr("Löschen", "Delete"), target: nil, action: nil)

    init(owner: MainController) {
        self.owner = owner
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                          styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = tr("Suchvorlagen", "Search Templates")
        window.isReleasedWhenClosed = false
        window.center()
        let column = NSTableColumn(identifier: .init("name"))
        column.title = tr("Vorlage", "Template")
        templateTable.addTableColumn(column)
        templateTable.headerView = nil
        templateTable.dataSource = self
        templateTable.delegate = self
        templateTable.doubleAction = #selector(loadSelected)
        templateTable.target = self
        let scroll = NSScrollView()
        scroll.documentView = templateTable
        scroll.hasVerticalScroller = true
        loadButton.target = self
        loadButton.action = #selector(loadSelected)
        renameButton.target = self
        renameButton.action = #selector(renameSelected)
        deleteButton.target = self
        deleteButton.action = #selector(deleteSelected)
        summaryLabel.lineBreakMode = .byTruncatingMiddle
        summaryLabel.textColor = .secondaryLabelColor
        let buttons = NSStackView(views: [loadButton, renameButton, deleteButton])
        buttons.orientation = .horizontal
        let stack = NSStackView(views: [scroll, summaryLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = stack
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        summaryLabel.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        reload()
    }

    func show() {
        reload()
        window.makeKeyAndOrderFront(nil)
    }

    func reload() {
        templateTable.reloadData()
        selectionChanged()
    }

    var selectedTemplate: SearchTemplate? {
        let row = templateTable.selectedRow
        return owner.templates.indices.contains(row) ? owner.templates[row] : nil
    }

    func selectionChanged() {
        let selected = selectedTemplate
        loadButton.isEnabled = selected != nil
        renameButton.isEnabled = selected != nil
        deleteButton.isEnabled = selected != nil
        summaryLabel.stringValue = selected.map(owner.templateSummary)
            ?? (owner.templates.isEmpty
                ? tr(
                    "Noch keine Vorlagen — „Suche als Vorlage sichern…“ im Menü Vorlagen.",
                    "No templates yet — choose \"Save Search as Template…\" in the Templates menu."
                )
                : "")
    }

    func numberOfRows(in templateTable: NSTableView) -> Int { owner.templates.count }

    // Die Namen sind Vertrag mit AppKit: `tableView(_:viewFor:row:)` und
    // `tableViewSelectionDidChange(_:)`. Bis 0.34.0 hießen sie
    // `templateTable(…)` — nie gerufen, alle Zeilen leer, Knöpfe grau.
    func tableView(_ templateTable: NSTableView, viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        guard owner.templates.indices.contains(row) else { return nil }
        let field: NSTextField
        if let reused = templateTable.makeView(withIdentifier: .init("templateName"), owner: self) as? NSTextField {
            field = reused
        } else {
            field = NSTextField(string: "")
            field.identifier = .init("templateName")
            field.isBordered = false
            field.drawsBackground = false
            field.delegate = self
        }
        field.stringValue = owner.templates[row].name
        field.isEditable = true
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged() }

    /// Der Name wurde in der Zeile bearbeitet: umbenennen, Fehler nennen.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        let row = templateTable.row(for: field)
        guard owner.templates.indices.contains(row) else { return }
        let previous = owner.templates[row].name
        if let error = owner.renameTemplate(previous, to: field.stringValue) {
            field.stringValue = previous
            summaryLabel.stringValue = error
        }
    }

    @objc func loadSelected() {
        guard let template = selectedTemplate else { return }
        owner.applyTemplate(template)
        owner.window?.makeKeyAndOrderFront(nil)
    }

    @objc func renameSelected() {
        let row = templateTable.selectedRow
        guard row >= 0 else { return }
        templateTable.editColumn(0, row: row, with: nil, select: true)
    }

    @objc func deleteSelected() {
        guard let template = selectedTemplate else { return }
        let alert = NSAlert()
        alert.messageText = L10n.isGerman ? "Vorlage „\(template.name)“ löschen?" : "Delete template \"\(template.name)\"?"
        alert.informativeText = tr(
            "Gelöscht wird nur die Vorlage — keine Datei und kein Treffer.",
            "Only the template is deleted — no files or hits are affected."
        )
        alert.addButton(withTitle: tr("Löschen", "Delete"))
        alert.addButton(withTitle: tr("Abbrechen", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let error = owner.deleteTemplate(template.name) {
            summaryLabel.stringValue = error
        }
    }
}

// MARK: - RegEx-Vorlagen (Auswahl aus Fastras Bibliothek, such-tauglich)
