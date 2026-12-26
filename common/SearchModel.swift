import Foundation
import CoreFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func displayPOSIXPath(_ bytes: Data) -> String {
    let decoded = String(decoding: bytes, as: UTF8.self)
    if decoded.utf8.elementsEqual(bytes) { return decoded }

    // Der Python-Suchkern ersetzt bei POSIX-Pfaden jedes ungültige Byte einzeln.
    var result = String.UnicodeScalarView()
    var parser = Unicode.UTF8.ForwardParser()
    var input = bytes.makeIterator()
    while true {
        switch parser.parseScalar(from: &input) {
        case .valid(let scalar):
            result.append(Unicode.UTF8.decode(scalar))
        case .error(let length):
            for _ in 0..<length { result.append("\u{FFFD}") }
        case .emptyInput:
            return String(result)
        }
    }
}

struct Hit: Hashable {
    let path: String   // menschenlesbarer Pfad; kann !/-Notation enthalten
    let kind: String   // "file", "dir" oder "member" (= im Archiv)
    let line: Int?     // Zeilennummer bei Inhaltssuche, sonst nil
    let size: Int?     // Dateigröße in Bytes; bei Ordnern nil
    let filesystemPath: String
    let archiveMembers: [String]
    /// Verlustfreie Base64-Namen je Archivstufe. Die sichtbaren Namen können
    /// bei ungültigem UTF-8 dasselbe Ersatzzeichen tragen; diese Liste hält
    /// Identität und Materialisierung trotzdem auseinander.
    var archiveMemberBytes: [String] = []
    /// Ist der Treffer ein Verzeichnis? Der `kind` allein genügt dafür nicht:
    /// Ein Ordner INNERHALB eines Archivs kommt als `member` an und sah damit
    /// aus wie eine Datei (Review-Fund 2026-08-17). Der Kern schickt das
    /// Merkmal jetzt als `isDirectory` mit.
    let isDirectory: Bool
    /// Metadatensuche: das Feld und der Wert, in dem das Muster stand
    /// (`Keywords` / `Winter`). Nur bei `--metadata`-Treffern gesetzt.
    var field: String? = nil
    var value: String? = nil
    /// Pixelmaße, wenn ein Maßfilter sie ermittelt hat; sonst nil.
    var width: Int? = nil
    var height: Int? = nil
    /// Änderungs- und Erstellungszeit als Unix-Zeit (Sekunden seit 1970),
    /// wie der Kern sie aus `stat` bzw. dem Archivkatalog liest. Beide
    /// optional: Ein Zip- oder Tar-Eintrag kennt nur die Änderungszeit,
    /// ein bsdtar-Eintrag keine von beiden.
    var modified: Double? = nil
    var created: Double? = nil
    /// Mehrwortsuche (`--term`): je Begriff der Beleg — Zeile bei Inhalt,
    /// Feld und Wert bei Metadaten. Leer bei einem Begriff.
    var terms: [TermEvidence] = []
    var criteriaEvidence: [CriterionEvidence] = []
    var contentEncoding: String? = nil
    var contentPreview: ContentPreview? = nil
    var documentEvidence: DocumentEvidence? = nil
    var searchRootBytes: Data? = nil
    var finderMetadata: FinderMetadataSnapshot? = nil
    var filesystemPathBytes: Data? = nil
    var filesystemPathData: Data { filesystemPathBytes ?? Data(filesystemPath.utf8) }
    var searchRoot: String? { searchRootBytes.map(displayPOSIXPath) }
    var documentPosition: DocumentPosition? { documentEvidence?.position }
    var documentSourceGeneration: ContentSourceGeneration? { documentEvidence?.generation }

    /// Anzeige und Suchbelege können sich ändern; das gefundene Objekt wird
    /// allein durch Dateisystempfad und die einzelnen Archivstufen bestimmt.
    var identity: HitIdentity {
        HitIdentity(filesystemPath: filesystemPath,
                    archiveMembers: archiveMembers,
                    archiveMemberBytes: archiveMemberBytes, filesystemPathBytes: filesystemPathBytes)
    }

    /// Liegt der Treffer INNERHALB eines Archivs?
    var isMember: Bool { !archiveMembers.isEmpty }

    /// Gibt es hinter dem Treffer überhaupt eine Datei, die man öffnen,
    /// anzeigen oder vorschauen kann?
    ///
    /// Für einen ORDNER im Archiv nicht: Er hat keinen Inhalt zum
    /// Herausschreiben, `materializeHit()` liefert deshalb nil. Ein Ordner im
    /// Dateisystem hat dagegen sehr wohl einen Pfad, den der Finder öffnet.
    /// Die Oberflächen fragen hier, statt die Bedingung nachzubauen.
    var hasOpenableFile: Bool { !(isMember && isDirectory) }

    /// Die Spalte „Maße": „1200×800" oder leer.
    var dimensionsText: String {
        guard let width, let height else { return "" }
        return "\(width)×\(height)"
    }

    /// Fläche in Pixeln — die Größe, nach der die Maß-Spalte sortiert.
    /// Gedeckelt statt fangend: Ein beschädigter oder präparierter Bildkopf
    /// kann sehr große Kanten melden, und `width * height` beendet in Swift
    /// bei Überlauf den ganzen Prozess. Der Kern lehnt solche Köpfe seit
    /// 0.26.1 ab; die Sortierung darf sich darauf trotzdem nicht verlassen,
    /// weil die Zahlen aus einem fremden Prozess kommen.
    var pixelArea: Int? {
        guard let width, let height else { return nil }
        let (product, overflow) = width.multipliedReportingOverflow(by: height)
        return overflow ? Int.max : product
    }

    /// Nur der Dateiname (letzte Komponente), für die Namensspalte.
    var displayName: String {
        let lastSegment = archiveMembers.last ?? filesystemPath
        return (lastSegment as NSString).lastPathComponent
    }

    /// Der ORDNER, in dem der Treffer liegt — ohne den Dateinamen, den die
    /// Namensspalte schon zeigt. Bei einem Archiv-Eintrag in `!/`-Notation
    /// bis zum Ordner im Archiv (`a.zip!/docs`), bei einem Eintrag direkt in
    /// der Archivwurzel das Archiv selbst (`a.zip`).
    ///
    /// Aus den STRUKTURIERTEN Feldern gebaut, nicht aus `path` geschnitten:
    /// Ein Eintragsname darf selbst `!/` enthalten, und nur die Eintragsliste
    /// sagt, wo das Archiv aufhört und der Ordner darin anfängt.
    var folderPath: String {
        guard let last = archiveMembers.last else {
            return (filesystemPath as NSString).deletingLastPathComponent
        }
        var folder = ([filesystemPath] + archiveMembers.dropLast())
            .joined(separator: "!/")
        let inner = (last as NSString).deletingLastPathComponent
        if !inner.isEmpty { folder += "!/" + inner }
        return folder
    }

    /// Die Spalte „Pfad": `folderPath` relativ zum durchsuchten Ordner.
    /// Ein Treffer direkt im Suchordner hat einen leeren Pfad; ein Treffer
    /// außerhalb (anderer Startpfad, Übergabe aus der Schnellsuche mit
    /// anderem Ordner) behält seinen vollen Pfad, statt einen falschen
    /// relativen zu erfinden.
    func folderText(relativeTo root: String, showSearchRoot: Bool = false) -> String {
        if showSearchRoot, let source = searchRoot {
            let relative = folderText(relativeTo: source)
            return abbreviateHome(source) + (relative.isEmpty ? "" : " → " + relative)
        }
        let folder = folderPath
        var base = searchRoot ?? root
        if Data(base.utf8) == Data(filesystemPath.utf8), !isDirectory {
            base = (base as NSString).deletingLastPathComponent
        }
        while base.count > 1 && base.hasSuffix("/") { base.removeLast() }
        if base == "/" {
            return folder == "/" ? "" : String(folder.dropFirst())
        }
        let bytes = Data(folder.utf8), prefix = Data((base + "/").utf8)
        if bytes == Data(base.utf8) { return "" }
        if bytes.starts(with: prefix) {
            return String(decoding: bytes.dropFirst(prefix.count), as: UTF8.self)
        }
        return folder
    }

}

/// Stabile Trefferidentität. Ein einzelner Name darf selbst `!/` enthalten;
/// deshalb niemals die Archivstufen zu einem Identitätstext zusammenfügen.
struct HitIdentity: Hashable {
    let filesystemPath: String
    let archiveMembers: [String]
    let archiveMemberBytes: [String]
    let filesystemPathBytes: Data?

    init(filesystemPath: String, archiveMembers: [String],
         archiveMemberBytes: [String] = [], filesystemPathBytes: Data? = nil) {
        self.filesystemPath = filesystemPath
        self.archiveMembers = archiveMembers
        self.archiveMemberBytes = archiveMemberBytes
        self.filesystemPathBytes = filesystemPathBytes
    }

    // Swift-Strings setzen NFC/NFD gleich; eine Dateiidentität behält ihre Originalbytes.
    static func == (lhs: HitIdentity, rhs: HitIdentity) -> Bool {
        (lhs.filesystemPathBytes ?? Data(lhs.filesystemPath.utf8)) == (rhs.filesystemPathBytes ?? Data(rhs.filesystemPath.utf8))
            && sameOriginalTexts(lhs.archiveMembers, rhs.archiveMembers)
            && sameOriginalTexts(lhs.archiveMemberBytes, rhs.archiveMemberBytes)
    }

    private static func sameOriginalTexts(_ lhs: [String], _ rhs: [String]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }

    private static func hashOriginalText(_ text: String, into hasher: inout Hasher) {
        hasher.combine(text.utf8.count)
        if text.utf8.withContiguousStorageIfAvailable({ bytes in
            hasher.combine(bytes: UnsafeRawBufferPointer(bytes))
            return true
        }) == nil {
            Array(text.utf8).withUnsafeBufferPointer { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        }
    }

    func hash(into hasher: inout Hasher) {
        // Foundation.Data lässt bei langen gemeinsamen Präfixen die
        // unterscheidenden Dateinamen aus. Beide Pfadrepräsentationen müssen
        // dieselben vollständigen Bytes in denselben Hasher schreiben.
        if let filesystemPathBytes {
            hasher.combine(filesystemPathBytes.count)
            filesystemPathBytes.withUnsafeBytes { hasher.combine(bytes: $0) }
        } else {
            Self.hashOriginalText(filesystemPath, into: &hasher)
        }
        for values in [archiveMembers, archiveMemberBytes] {
            hasher.combine(values.count)
            for value in values { Self.hashOriginalText(value, into: &hasher) }
        }
    }
}

/// EINE Zeile des JSONL-Stroms der Suche: ein Fortschrittsobjekt
/// (`type: progress`, der Ordner bzw. das Archiv, das der Kern gerade
/// durchsucht), ein optionaler Bericht oder ein Treffer. Alles andere — Müll, fremde Zeilen, ein
/// Treffer ohne `isDirectory` — ist nil.
enum SearchLine {
    case progress(String)
    case report(SearchReportSnapshot)
    case invalidReport
    case dateResolution(Data)
    case invalidDateResolution
    case hit(Hit)
}

/// Ein Beleg der Mehrwortsuche: der Begriff und wo er stand.
struct TermEvidence: Hashable {
    let term: String
    var line: Int? = nil
    var field: String? = nil
    var value: String? = nil
    var documentPosition: DocumentPosition? = nil

    var json: [String: Any] {
        var object: [String: Any] = ["term": term]
        if let line { object["line"] = line }
        if let field { object["field"] = field }
        if let value { object["value"] = value }
        if let documentPosition { object["documentPosition"] = documentPosition.json }
        return object
    }

    static func parse(_ object: Any) -> TermEvidence? {
        guard let dict = object as? [String: Any],
              let term = dict["term"] as? String else { return nil }
        let position = DocumentPosition.parse(dict["documentPosition"])
        if dict["documentPosition"] != nil && position == nil { return nil }
        return TermEvidence(term: term, line: dict["line"] as? Int,
                            field: dict["field"] as? String,
                            value: dict["value"] as? String, documentPosition: position)
    }
}

struct CriterionEvidence: Hashable {
    let id: String
    let field: String
    let value: String
    var valueTruncated = false
    var negated = false
    var line: Int? = nil
    var metadataField: String? = nil
    var contentEncoding: String? = nil
    var documentPosition: DocumentPosition? = nil

    var json: [String: Any] {
        var result: [String: Any] = ["id": id, "field": field, "value": value]
        if valueTruncated { result["valueTruncated"] = true }
        if negated { result["negated"] = true }
        if let line { result["line"] = line }
        if let metadataField { result["metadataField"] = metadataField }
        if let contentEncoding { result["contentEncoding"] = contentEncoding }
        if let documentPosition { result["documentPosition"] = documentPosition.json }
        return result
    }

    static func parse(_ object: Any) -> CriterionEvidence? {
        guard let object = object as? [String: Any],
              let id = object["id"] as? String,
              let field = object["field"] as? String,
              let value = object["value"] as? String else { return nil }
        for key in ["valueTruncated", "negated"] where object[key] != nil {
            guard let number = object[key] as? NSNumber,
                  CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        }
        var line: Int?
        if let raw = object["line"] {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue > 0, number.doubleValue < Double(Int.max),
                  number.doubleValue.rounded() == number.doubleValue else { return nil }
            line = number.intValue
        }
        guard object["metadataField"] == nil || object["metadataField"] is String else { return nil }
        let position = DocumentPosition.parse(object["documentPosition"])
        if object["documentPosition"] != nil && position == nil { return nil }
        return CriterionEvidence(id: id, field: field, value: value,
                                 valueTruncated: object["valueTruncated"] as? Bool ?? false,
                                 negated: object["negated"] as? Bool ?? false, line: line,
                                 metadataField: object["metadataField"] as? String,
                                 contentEncoding: object["contentEncoding"] as? String, documentPosition: position)
    }
}

func parseSearchLine(_ lineData: Data) -> SearchLine? {
    RustHits.decode(lineData)
}

/// Liest einen einzelnen Treffer aus einem JSONL-Datensatz.
func parseHit(_ lineData: Data) -> Hit? {
    if case .hit(let hit)? = parseSearchLine(lineData) { return hit }
    return nil
}

/// Liest die Fortschrittsanzeige aus einem JSONL-Datensatz.
func parseProgress(_ lineData: Data) -> String? {
    if case .progress(let path)? = parseSearchLine(lineData) { return path }
    return nil
}

struct PixelLimits: Equatable {
    var minWidth: Int? = nil
    var maxWidth: Int? = nil
    var minHeight: Int? = nil
    var maxHeight: Int? = nil

    var isEmpty: Bool {
        minWidth == nil && maxWidth == nil && minHeight == nil
            && maxHeight == nil
    }

    /// Beschreibung für Statuszeilen: „B ≥ 1000, H 500–800".
    var summary: String {
        func span(_ label: String, _ low: Int?, _ high: Int?) -> String? {
            switch (low, high) {
            case (nil, nil): return nil
            case (let low?, nil): return "\(label) ≥ \(low)"
            case (nil, let high?): return "\(label) ≤ \(high)"
            case (let low?, let high?): return "\(label) \(low)–\(high)"
            }
        }
        return [span(tr("B", "W"), minWidth, maxWidth),
                span(tr("H", "H"), minHeight, maxHeight)]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

func parsePixelLimit(_ text: String) -> Int? {
    let value: String? = RustConfiguration.value("pixelLimit", ["text": text])
    return value.flatMap(Int.init)
}

func validatePixelTexts(_ texts: [String]) -> (limits: PixelLimits, errors: [String?]) {
    precondition(texts.count == 4)
    guard let result: [String: Any] = RustConfiguration.value("pixelFields", ["texts": texts]),
          let values = result["limits"] as? [Any], values.count == 4,
          let errors = result["errors"] as? [Any], errors.count == 4 else {
        return (PixelLimits(), Array(repeating: tr("Pixelgrenzen konnten nicht geprüft werden.", "Pixel limits could not be validated."), count: 4))
    }
    let limits = values.map { ($0 as? String).flatMap(Int.init) }
    return (PixelLimits(minWidth: limits[0], maxWidth: limits[1],
                        minHeight: limits[2], maxHeight: limits[3]),
            errors.map { $0 as? String })
}

enum ResultGroupingMode: String, CaseIterable {
    case none, folder, fileExtension, archive
    var title: String {
        switch self {
        case .none: return tr("Keine", "None")
        case .folder: return tr("Ordner", "Folder")
        case .fileExtension: return tr("Endung", "Extension")
        case .archive: return tr("Quellarchiv", "Source Archive")
        }
    }
}

struct ResultGroupKey: Hashable {
    let components: [Data]
}

struct ResultGroup {
    let key: ResultGroupKey
    let title: String
    let hitIndices: [Int]
}

enum ResultTableRow {
    case group(Int), hit(Int)
}

/// Darstellung ohne Suchauswertung: Trefferindices bleiben auf die unveränderte
/// gefilterte Liste bezogen. Rohbytes trennen auch gleich aussehende Archivordner.
struct ResultProjection {
    let mode: ResultGroupingMode
    let hitCount: Int
    private(set) var groups: [ResultGroup] = []
    private(set) var rows: [ResultTableRow] = []
    private var inverse: [Int?] = []
    private(set) var displayedHitCount: Int
    var rowCount: Int { mode == .none ? hitCount : rows.count }

    init(hits: [Hit], mode: ResultGroupingMode, collapsed: Set<ResultGroupKey> = [], root: String = "/") {
        self.mode = mode
        hitCount = hits.count
        displayedHitCount = mode == .none ? hits.count : 0
        guard mode != .none else { return }
        groups = RustHits.groups(for: hits, mode: mode, root: root)
        inverse = Array(repeating: nil, count: hits.count)
        for (index, group) in groups.enumerated() {
            rows.append(.group(index))
            guard !collapsed.contains(group.key) else { continue }
            for hitIndex in group.hitIndices {
                inverse[hitIndex] = rows.count
                rows.append(.hit(hitIndex))
                displayedHitCount += 1
            }
        }
    }

    func hitIndex(at row: Int) -> Int? {
        guard row >= 0, row < rowCount else { return nil }
        if mode == .none { return row }
        if case .hit(let index) = rows[row] { return index }
        return nil
    }

    func tableRow(for hitIndex: Int) -> Int? {
        guard hitIndex >= 0, hitIndex < hitCount else { return nil }
        return mode == .none ? hitIndex : inverse[hitIndex]
    }

    func group(at row: Int) -> ResultGroup? {
        guard mode != .none, rows.indices.contains(row), case .group(let index) = rows[row] else { return nil }
        return groups[index]
    }

    static func group(for hit: Hit, mode: ResultGroupingMode, root: String) -> (ResultGroupKey, String) {
        guard let group = RustHits.groups(for: [hit], mode: mode, root: root).first else {
            return (ResultGroupKey(components: []), "")
        }
        return (group.key, group.title)
    }
}

enum HitExportFormat: String, CaseIterable {
    case paths
    case pathsNUL
    case jsonl
    case csv

    /// Beschriftung im Format-Aufklappmenü des Sichern-Dialogs.
    var title: String {
        switch self {
        case .paths:
            return tr("Pfade — eine Zeile pro Treffer (.txt)", "Paths — one line per match (.txt)")
        case .pathsNUL:
            return tr("Pfade — NUL-getrennt für xargs -0 (.txt)", "Paths — NUL-separated for xargs -0 (.txt)")
        case .jsonl:
            return tr("JSON Lines — ein Objekt pro Treffer (.jsonl)", "JSON Lines — one object per match (.jsonl)")
        case .csv:
            return tr("CSV — für Tabellenkalkulation (.csv)", "CSV — for spreadsheets (.csv)")
        }
    }

    var fileExtension: String {
        switch self {
        case .paths, .pathsNUL: return "txt"
        case .jsonl: return "jsonl"
        case .csv: return "csv"
        }
    }
}

func csvField(_ value: String) -> String {
    RustHits.csvField(value)
}

func exportData(for hits: [Hit], format: HitExportFormat) throws -> Data {
    try rustExportData(for: hits, format: format)
}

func abbreviateHome(_ path: String) -> String {
    let home = NSHomeDirectory()
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
}

func compareHits(_ lhs: Hit, _ rhs: Hit, key: String, ascending: Bool) -> Bool {
    RustHits.precedes(lhs, rhs, key: key, ascending: ascending)
}

func mergingSortedValues<Value>(_ existing: [Value], _ fresh: [Value],
                                using comparator: (Value, Value) -> Bool) -> [Value] {
    let incoming = fresh.sorted(by: comparator)
    var result: [Value] = []
    result.reserveCapacity(existing.count + incoming.count)
    var left = existing.startIndex, right = incoming.startIndex
    while left < existing.endIndex && right < incoming.endIndex {
        if comparator(incoming[right], existing[left]) {
            result.append(incoming[right]); right += 1
        } else {
            result.append(existing[left]); left += 1
        }
    }
    result.append(contentsOf: existing[left...])
    result.append(contentsOf: incoming[right...])
    return result
}
