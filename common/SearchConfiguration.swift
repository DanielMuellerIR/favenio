import Foundation
import CoreFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum SearchTextMode: String, CaseIterable {
    case name, content, metadata, document

    var title: String {
        return RustConfiguration.title(rawValue, in: "modes")
    }
}

/// Die kuratierte Feldliste der Metadatensuche — vom Kern erfragt
/// (`--list-metadata-fields`), nicht in Swift nachgebaut. Einmal je
/// Prozess; leer, wenn der Kern nicht erreichbar ist.
func metadataFieldList() -> [String] {
    return RustConfiguration.metadataFields
}

/// Ein Katalog für Eingabefelder, CLI, Übergabe und Zusammenfassung.
/// Werte bleiben Text; Einheiten und Zeitpunkte validiert ausschließlich Python.
struct FactFilterOption {
    let key: String
    let group: String
    let title: String
    let placeholder: String

    static let all: [FactFilterOption] = [
        .init(key: "min-size", group: tr("Größe", "Size"), title: tr("Größe ab", "Min size"), placeholder: tr("z. B. 1 MiB", "e.g. 1 MiB")),
        .init(key: "max-size", group: tr("Größe", "Size"), title: tr("Größe bis", "Max size"), placeholder: tr("z. B. 10 MiB", "e.g. 10 MiB")),
        .init(key: "modified-from", group: tr("Geändert", "Modified"), title: tr("Geändert ab", "Modified from"), placeholder: "2026-09-05T00:00:00Z"),
        .init(key: "modified-to", group: tr("Geändert", "Modified"), title: tr("Geändert bis", "Modified to"), placeholder: "2026-09-05T23:59:59Z"),
        .init(key: "created-from", group: tr("Erstellt", "Created"), title: tr("Erstellt ab", "Created from"), placeholder: "2026-09-05T00:00:00Z"),
        .init(key: "created-to", group: tr("Erstellt", "Created"), title: tr("Erstellt bis", "Created to"), placeholder: "2026-09-05T23:59:59Z")
    ]
}

/// Kriterien- und Kalenderfelder in Suchtransporten. Maßtexte bleiben bis
/// zur Prüfung erhalten, einschließlich ungültiger URL-Eingaben.
enum CriteriaTransport {
    static let maximumBytes = 65_536

    static func problem(_ items: [URLQueryItem]) -> String? {
        return RustConfiguration.problem("criteriaProblem", ["options": RustConfiguration.options(items)])
    }
}

enum SearchTextEncoding: String, CaseIterable {
    case utf8 = "utf-8", automatic = "auto", utf16LE = "utf-16-le", utf16BE = "utf-16-be"
    case windows1252 = "windows-1252", latin1 = "iso-8859-1", macRoman = "mac-roman"

    var title: String {
        return RustConfiguration.title(rawValue, in: "encodings")
    }
}

struct SearchConfiguration: Equatable {
    var textEncoding: SearchTextEncoding = .utf8
    static func supportsLocalContentCapability(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return number.doubleValue == 1
    }
    var localOnly = false
    static func supportsPDFOCRCapability(_ raw: Any?) -> Bool { supportsOCRCapability(raw) }

    static func supportsOCRCapability(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return number.doubleValue == 1
    }
    var pptxOCR = false
    var pdfOCR = false
    var ocr = false
    var finderMetadata = false
    var requiresFinderMetadata: Bool {
        return RustConfiguration.feature("finderMetadata", options: queryItems)
    }
    var requiresTransportVersion2: Bool {
        RustConfiguration.feature("transportVersion2", options: queryItems)
    }
    var mode: SearchTextMode = .name
    var regex = false
    var caseSensitive = false
    var archives = false
    var includeHidden = false
    var exact = false
    var fuzzyName = false
    var literalWildcards = false
    var only = "both"
    var metadataField: String? = nil
    var pixelTexts = ["", "", "", ""]
    var exclusions: [String] = []
    var rawFacts: [String: String] = [:]
    /// Weitere Suchbegriffe (`--term`), die ZUSÄTZLICH zum Muster zutreffen
    /// müssen — im selben Ziel (Name, Inhalt, Metadaten), nicht zwingend in
    /// derselben Zeile. Rohtexte, einer je Zeile des Eingabefelds.
    var terms: [String] = []
    var criteriaJSON: String? = nil
    var dateRanges: [String: DateRangeSpec] = [:]
    var dateReferenceTime: String? = nil
    var requiresDateRanges: Bool {
        RustConfiguration.feature("dateRanges", options: queryItems)
    }
    func forNewRun(reference: String? = nil) -> SearchConfiguration {
        var result = self
        result.dateReferenceTime = requiresDateRanges ? (reference ?? DateRangeTransport.referenceNow()) : nil
        return result
    }

    /// Auch fehlerhafter nichtleerer Faktentext muss Python erreichen, damit
    /// der Nutzer dessen konkrete Diagnose sieht. Ausschlüsse zählen nicht;
    /// weitere Suchbegriffe zählen — sie sind selbst eine Frage, die auch
    /// ohne Muster im Suchfeld eine Suche trägt.
    var hasPositiveFilter: Bool {
        return RustConfiguration.feature("hasPositiveFilter", options: queryItems)
    }

    /// Kurzfassung der positiven Filter für Endmeldung und Vorlagen-
    /// Tooltip: Maße, Fakten und weitere Begriffe — alles, was
    /// `hasPositiveFilter` zählt. Eine reine Begriffssuche ohne Muster
    /// nannte bis 0.34.0 „Keine Treffer in ~" ohne die Begriffe.
    var filterSummary: String {
        let pixels = validatePixelTexts(pixelTexts).limits.summary
        let facts = FactFilterOption.all.compactMap { option -> String? in
            guard let text = rawFacts[option.key], !text.isEmpty else { return nil }
            return option.title + " " + text
        }
        let termList = terms.isEmpty ? ""
            : (L10n.isGerman
                ? "Begriffe " + terms.map { "„\($0)“" }.joined(separator: ", ")
                : "Terms " + terms.map { "\"\($0)\"" }.joined(separator: ", "))
        let criteria = criteriaJSON == nil ? "" : tr("Zusätzliche Kriterien", "Additional criteria")
        let encoding = textEncoding == .utf8 ? "" : tr("Textkodierung: ", "Text encoding: ") + textEncoding.title
        let dates = dateRanges.keys.sorted().map { ($0 == "modified" ? tr("Geändert: ", "Modified: ") : tr("Erstellt: ", "Created: ")) + dateRanges[$0]!.title + " (" + dateRanges[$0]!.timeZone + ")" }
        return ([
            pixels,
            termList,
            criteria,
            encoding,
            localOnly ? tr("Nur lokale Inhalte", "Local content only") : "",
            ocr ? tr("Bild-OCR im Dokumenttext (DE/EN)", "Image OCR in document text (DE/EN)") : "",
            pdfOCR ? tr("Scan-PDF-OCR im Dokumenttext", "Scanned PDF OCR in document text") : "",
            pptxOCR ? tr("PPTX-Bild-OCR im Dokumenttext", "PPTX image OCR in document text") : "",
        ].filter { !$0.isEmpty } + facts + dates).joined(separator: ", ")
    }

    static let pixelKeys = ["minw", "maxw", "minh", "maxh"]

    static func transportProblem(_ items: [URLQueryItem]) -> String? {
        return RustConfiguration.problem("configurationProblem", ["options": RustConfiguration.options(items)])
    }

    static func fromQueryItems(_ items: [URLQueryItem]) -> SearchConfiguration {
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        var result = SearchConfiguration()
        result.localOnly = value("local-only") == "1"
        result.ocr = value("ocr") == "1"
        result.pdfOCR = value("pdf-ocr") == "1"
        result.pptxOCR = value("pptx-ocr") == "1"
        result.finderMetadata = value("finder-metadata") == "1"
        result.textEncoding = SearchTextEncoding(rawValue: value("encoding") ?? "utf-8") ?? .utf8
        result.mode = SearchTextMode(rawValue: value("mode") ?? "")
            ?? (value("content") == "1" ? .content : .name)
        result.regex = value("regex") == "1"
        result.caseSensitive = value("case") == "1"
        result.archives = value("archives") == "1"
        result.includeHidden = value("hidden") == "1"
        result.exact = value("exact") == "1"
        result.fuzzyName = value("fuzzy-name") == "1"
        result.literalWildcards = value("literal-wildcards") == "1"
        result.only = ["both", "files", "dirs"].contains(value("only") ?? "")
            ? value("only")! : "both"
        result.metadataField = value("field")
        result.pixelTexts = pixelKeys.map { value($0) ?? "" }
        for option in FactFilterOption.all {
            if let text = value(option.key), !text.isEmpty { result.rawFacts[option.key] = text }
        }
        result.exclusions = items.filter { $0.name == "exclude" }.compactMap { $0.value }
        result.terms = items.filter { $0.name == "term" }.compactMap { $0.value }
        result.criteriaJSON = value("criteria")
        if let text = value("date-ranges"), let ranges = DateRangeTransport.ranges(text) { result.dateRanges = ranges }
        result.dateReferenceTime = value("date-reference-time")
        return result
    }

    var queryItems: [URLQueryItem] {
        var items = [URLQueryItem(name: "mode", value: mode.rawValue),
            URLQueryItem(name: "content", value: mode == .content ? "1" : "0"),
            URLQueryItem(name: "only", value: only)]
        for (key, enabled) in [("regex", regex), ("case", caseSensitive),
                               ("archives", archives), ("hidden", includeHidden),
                               ("exact", exact), ("literal-wildcards", literalWildcards)] {
            items.append(URLQueryItem(name: key, value: enabled ? "1" : "0"))
        }
        if fuzzyName { items.append(URLQueryItem(name: "fuzzy-name", value: "1")) }
        if textEncoding != .utf8 { items.append(URLQueryItem(name: "encoding", value: textEncoding.rawValue)) }
        if localOnly { items.append(URLQueryItem(name: "local-only", value: "1")) }
        if ocr { items.append(URLQueryItem(name: "ocr", value: "1")) }
        if pdfOCR { items.append(URLQueryItem(name: "pdf-ocr", value: "1")) }
        if pptxOCR { items.append(URLQueryItem(name: "pptx-ocr", value: "1")) }
        if finderMetadata { items.append(URLQueryItem(name: "finder-metadata", value: "1")) }
        if let metadataField { items.append(URLQueryItem(name: "field", value: metadataField)) }
        for (key, text) in zip(Self.pixelKeys, pixelTexts) {
            items.append(URLQueryItem(name: key, value: text))
        }
        for option in FactFilterOption.all {
            if let text = rawFacts[option.key], !text.isEmpty {
                items.append(URLQueryItem(name: option.key, value: text))
            }
        }
        items += exclusions.map { URLQueryItem(name: "exclude", value: $0) }
        items += terms.map { URLQueryItem(name: "term", value: $0) }
        if let criteriaJSON { items.append(URLQueryItem(name: "criteria", value: criteriaJSON)) }
        if !dateRanges.isEmpty, let text = DateRangeTransport.text(["schemaVersion": 1, "ranges": dateRanges.mapValues { $0.object }]) {
            items.append(URLQueryItem(name: "date-ranges", value: text))
        }
        if let dateReferenceTime { items.append(URLQueryItem(name: "date-reference-time", value: dateReferenceTime)) }
        return items
    }

    func arguments(pattern: String, root: String, progress: Bool = false) -> [String]? {
        arguments(pattern: pattern, roots: [root], progress: progress)
    }

    func arguments(pattern: String, roots: [String], progress: Bool = false, frozenDateResolution: Data? = nil) -> [String]? {
        guard let cli = findCLI() else { return nil }
        var request: [String: Any] = ["engine": cli, "pattern": pattern, "roots": roots,
                                     "progress": progress, "options": RustConfiguration.options(queryItems)]
        if let frozenDateResolution {
            guard !DateRangeTransport.hasDuplicateKeys(frozenDateResolution),
                  let proof = preservedJSONObject(frozenDateResolution) else { return nil }
            request["frozen"] = proof
        }
        return RustConfiguration.value("configurationArguments", request)
    }
}

/// Neue Suchen prüfen alle deklarierten Bereiche; historische Transporte
/// bleiben ohne Quellenprüfung lesbar. Der Kern entscheidet über Lesbarkeit.
func searchRootProblem(_ root: String) -> String? {
    #if !os(macOS)
    return FileManager.default.fileExists(atPath: root) ? nil : tr("Suchbereich fehlt: ", "Search scope missing: ") + abbreviateHome(root)
    #else
    // Auf macOS 12 prüft der Kern den Pfad; die lokale Politik wird dort vor Zugriff abgewiesen.
    guard #available(macOS 13, *) else { return nil }
    guard let present = LocalContentAccess.withoutMaterialization(allowLegacy: false, {
        var information = stat()
        return stat(root, &information) == 0 || errno == EDEADLK || errno == EAGAIN
    }) else { return tr("Suchbereich ohne Materialisierung nicht prüfbar: ", "Search scope cannot be checked without materialization: ") + abbreviateHome(root) }
    return present ? nil : tr("Suchbereich fehlt: ", "Search scope missing: ") + abbreviateHome(root)
    #endif
}

struct SearchRoots {
    static let maximumCount = 16
    static let maximumPathBytes = 4096
    static let maximumBytes = 65_536
    let paths: [String]
    let bytes: [Data]
    init(_ paths: [String], rawBytes: [Data]? = nil) { self.paths = paths; bytes = rawBytes ?? paths.map { Data($0.utf8) } }
    static func problem(_ paths: [String], limited: Bool = true, rawBytes: [Data]? = nil) -> String? {
        return RustConfiguration.problem("rootProblem",
            RustConfiguration.scope(paths, rawBytes: rawBytes?.map { $0.base64EncodedString() }, limited: limited))
    }
    static func decodeRawPaths(_ value: Any, paths: [String]) -> [Data]? {
        guard let values = value as? [String],
              let encoded: [String] = RustConfiguration.value("rootBytes", RustConfiguration.scope(paths, rawBytes: values))
        else { return nil }
        return encoded.compactMap { Data(base64Encoded: $0) }
    }
    var liveProblem: String? { Self.problem(paths, limited: paths.count != 1) ?? paths.compactMap(searchRootProblem).first }
    var single: String? { paths.count == 1 ? paths[0] : nil }
    var title: String { single.map { abbreviateHome($0) } ?? (L10n.isGerman ? "\(paths.count) Bereiche" : "\(paths.count) scopes") }
    var detail: String { paths.joined(separator: "\n") }
    func carrying(_ hit: Hit, legacy: Bool = false) -> Hit? {
        var result = hit
        if let value = hit.searchRootBytes {
            guard let index = bytes.firstIndex(of: value) else { return nil }
            result.searchRootBytes = bytes[index]
        } else if let first = bytes.first, bytes.count == 1 {
            result.searchRootBytes = first
        } else if !legacy { return nil }
        return result
    }
}

struct SearchTemplate: Equatable {
    var name: String
    var pattern: String
    /// Ohne feste Bereiche bleibt der aktuelle Bereich erhalten, sofern
    /// die Vorlage beim Laden keinen Finder-Ordner anfordert.
    var roots: [String]?
    var useFinderFolder = false
    var rootBytes: [Data]? = nil
    var root: String? { roots.flatMap { $0.count == 1 ? $0[0] : nil } }
    var configuration: SearchConfiguration

    init(name: String, pattern: String, root: String?, configuration: SearchConfiguration) {
        self.init(name: name, pattern: pattern, roots: root.map { [$0] }, configuration: configuration)
    }
    init(name: String, pattern: String, roots: [String]?, configuration: SearchConfiguration) {
        self.name = name; self.pattern = pattern; self.roots = roots; self.configuration = configuration
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.pattern == rhs.pattern && lhs.configuration == rhs.configuration
            && lhs.useFinderFolder == rhs.useFinderFolder
            && (lhs.rootBytes ?? lhs.roots?.map { Data($0.utf8) }) == (rhs.rootBytes ?? rhs.roots?.map { Data($0.utf8) })
    }

    /// nil, wenn kein Ordner gespeichert ist oder er existiert.
    var missingRootMessage: String? {
        guard let roots, let missing = roots.first(where: { searchRootProblem($0) != nil }) else { return nil }
        return L10n.isGerman
            ? "Suchbereich der Vorlage „\(name)“ fehlt: \(missing)"
            : "Search scope of template \"\(name)\" is missing: \(missing)"
    }
}

struct SearchTemplateError: Error, CustomStringConvertible, Equatable {
    let description: String
}

/// Das Dateiformat der Vorlagen, versioniert:
///
///     {"version": 1,
///      "templates": [{"name": "…", "pattern": "…", "root": "/…" | null,
///                     "options": "mode=name&regex=1&exclude=…"}]}
///
/// `options` ist die Query der Quick-URL. Format 1 überliest unbekannte
/// Schlüssel; Format 2 mit Kriterien, Format 3 mit Wurzellisten und Format 4
/// mit Kalenderfragen, Format 5 mit Finder-Eigenschaften und Format 6 mit
/// lokaler Lesepolitik und die neueren Formate weisen unbekannte Optionen ab.
/// Format 11 erlaubt `useFinderFolder` bei Vorlagen ohne feste Suchbereiche. Eine höhere
/// `version` wird abgelehnt und genannt, statt still
/// falsch gelesen zu werden — ein fehlender oder falscher Wert ebenso.
enum SearchTemplateFormat {
    static let version = 11
    static let maximumBytes = 8 * 1024 * 1024

    static func encodeOptions(_ configuration: SearchConfiguration) -> String {
        return RustConfiguration.value("templateEncodeOptions", ["options": RustConfiguration.options(configuration.queryItems)]) ?? ""
    }

    /// Von Hand eingetragene Leerzeichen, Prozentzeichen und Umlaute
    /// bleiben lesbar. Ein unkodiertes `#` würde die Query abschneiden
    /// und wird mit einem Fehler zurückgewiesen.
    static func decodeOptions(_ options: String) throws -> SearchConfiguration {
        let object = try RustConfiguration.call("templateDecodeOptions", ["text": options])
        return SearchConfiguration.fromQueryItems(try RustConfiguration.queryItems(object))
    }

    static func encode(_ templates: [SearchTemplate]) throws -> Data {
        let encoded = try RustConfiguration.call("templateEncode", ["templates": templates.map(RustConfiguration.templateObject)])
        guard let text = encoded as? String, let data = Data(base64Encoded: text) else {
            throw SearchTemplateError(description: tr("Ungültige Vorlagendatei in der Antwort.", "Invalid template file in response."))
        }
        return data
    }

    static func decode(_ data: Data) throws -> [SearchTemplate] {
        guard data.count <= maximumBytes else {
            throw SearchTemplateError(description: tr("Vorlagendatei überschreitet 8 MiB.", "Template file exceeds 8 MiB."))
        }
        let object = try RustConfiguration.call("templateDecode", ["data": data.base64EncodedString()])
        return try RustConfiguration.templates(object)
    }
}

/// Liest und schreibt die Vorlagendatei — lokal, außerhalb jedes
/// Repositorys: `~/Library/Application Support/Favenio/search-templates.json`.
/// Geschrieben wird atomar; der Ordner entsteht beim ersten Sichern.
final class SearchTemplateStore {
    static var defaultURL: URL {
        #if os(Linux)
        let base = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil }
            ?? NSHomeDirectory() + "/.local/share"
        let support = URL(fileURLWithPath: base, isDirectory: true)
        #else
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support")
        #endif
        return support.appendingPathComponent("Favenio", isDirectory: true)
            .appendingPathComponent("search-templates.json")
    }

    let fileURL: URL

    init(fileURL: URL = SearchTemplateStore.defaultURL) {
        self.fileURL = fileURL
    }

    /// Keine Datei heißt: keine Vorlagen. Alles andere, was nicht lesbar
    /// ist, kommt als Fehler mit Grund zurück.
    func load() throws -> [SearchTemplate] {
        try RustConfiguration.templates(RustConfiguration.call("templateLoad", ["path": fileURL.path]))
    }

    func save(_ templates: [SearchTemplate]) throws {
        _ = try RustConfiguration.call("templateSave", ["path": fileURL.path, "templates": templates.map(RustConfiguration.templateObject)])
    }
}

/// Mehrzeiliges Eingabefeld mit Platzhalter, in beiden Apps für die
/// Ausschlüsse und (seit 0.34.0) die weiteren Begriffe. `NSTextView` kennt keinen
/// `placeholderString`; der graue Beispieltext wird gezeichnet, solange das
/// Feld leer ist, und verschwindet mit dem ersten Zeichen.
