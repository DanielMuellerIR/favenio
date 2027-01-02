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

    var metadataFieldText: String {
        if let field { return field }
        let terms = terms.compactMap(\.field)
        if !terms.isEmpty { return terms.joined(separator: " · ") }
        return criteriaEvidence.filter { $0.field == "metadata" }.compactMap(\.metadataField).joined(separator: " · ")
    }

    var metadataValueText: String {
        if let value { return value }
        let terms = terms.compactMap(\.value)
        if !terms.isEmpty { return terms.joined(separator: " · ") }
        return criteriaEvidence.filter { $0.field == "metadata" }.map { $0.value + ($0.valueTruncated ? "…" : "") }.joined(separator: " · ")
    }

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
    var title: String
    var hitIndices: [Int]

    func precedes(_ other: Self) -> Bool {
        // Wie die Rust-Gruppenordnung: lokalisierte natürliche Reihenfolge,
        // bei gleichem Titel entscheiden die verlustfreien Schlüsselbytes.
        let order = CFStringCompare(title as CFString, other.title as CFString,
            [.compareCaseInsensitive, .compareNonliteral, .compareLocalized, .compareNumerically,
             .compareWidthInsensitive, .compareForcedOrdering])
        if order != .compareEqualTo { return order == .compareLessThan }
        return key.components.lexicographicallyPrecedes(other.key.components) { $0.lexicographicallyPrecedes($1) }
    }
}

/// Eine Gruppe behält ihre interne Nummer, auch wenn eine neue Gruppe im
/// Tabellenkopf davor erscheint. Nur die Gruppengrenzen werden verschoben.
struct ResultProjection {
    let mode: ResultGroupingMode
    private let collapsed: Set<ResultGroupKey>
    private let root: String
    private var groupsByID: [ResultGroup] = []
    private var groupIDs: [ResultGroupKey: Int] = [:]
    private var groupOrder: [Int] = []
    private var rowStarts: [Int] = []
    private var locations: [(group: Int, item: Int)] = []
    private(set) var rowCount = 0
    private(set) var displayedHitCount = 0
    private(set) var collapsedGroupCount = 0
    var groups: [ResultGroup] { groupOrder.map { groupsByID[$0] } }
    var groupCount: Int { groupsByID.count }
    var hitCount: Int { mode == .none ? rowCount : locations.count }

    init(hits: [Hit], mode: ResultGroupingMode, collapsed: Set<ResultGroupKey> = [], root: String = "/") {
        self.mode = mode
        self.collapsed = collapsed
        self.root = root
        append(hits)
    }

    mutating func append(_ hits: [Hit]) {
        guard mode != .none else {
            rowCount += hits.count
            displayedHitCount = rowCount
            return
        }
        let offset = locations.count
        locations.append(contentsOf: repeatElement((group: -1, item: -1), count: hits.count))
        var newGroups: [Int] = []
        for batch in RustHits.groups(for: hits, mode: mode, root: root) {
            let group = groupID(of: batch, registering: &newGroups)
            for relativeIndex in batch.hitIndices {
                let index = offset + relativeIndex
                locations[index] = (group, groupsByID[group].hitIndices.count)
                groupsByID[group].hitIndices.append(index)
            }
        }
        placeNewGroups(newGroups)
        updateRowStarts()
    }

    mutating func merge(_ incoming: [Hit], oldPositions: [Int], newPositions: [Int]) {
        for group in groupsByID.indices {
            groupsByID[group].hitIndices = groupsByID[group].hitIndices.map { oldPositions[$0] }
        }
        var newGroups: [Int] = []
        var reordered = false
        for batch in RustHits.groups(for: incoming, mode: mode, root: root) {
            let group = groupID(of: batch, registering: &newGroups)
            let indices = batch.hitIndices.map { newPositions[$0] }
            if let first = indices.first, first < (groupsByID[group].hitIndices.first ?? Int.max),
               !groupsByID[group].title.utf8.elementsEqual(batch.title.utf8) {
                groupsByID[group].title = batch.title
                reordered = true
            }
            groupsByID[group].hitIndices = mergeOrderedValues(groupsByID[group].hitIndices, indices, using: <)
        }
        if reordered { groupOrder = groupsByID.indices.sorted { groupsByID[$0].precedes(groupsByID[$1]) } }
        else { placeNewGroups(newGroups) }
        locations.append(contentsOf: repeatElement((group: -1, item: -1), count: incoming.count))
        for (group, model) in groupsByID.enumerated() {
            for (item, index) in model.hitIndices.enumerated() { locations[index] = (group, item) }
        }
        updateRowStarts()
    }

    private mutating func groupID(of batch: ResultGroup, registering newGroups: inout [Int]) -> Int {
        if let group = groupIDs[batch.key] { return group }
        let group = groupsByID.count
        groupsByID.append(ResultGroup(key: batch.key, title: batch.title, hitIndices: []))
        groupIDs[batch.key] = group
        rowStarts.append(0)
        newGroups.append(group)
        return group
    }

    private mutating func placeNewGroups(_ newGroups: [Int]) {
        guard !newGroups.isEmpty else { return }
        groupOrder = mergeOrderedValues(groupOrder, newGroups) { groupsByID[$0].precedes(groupsByID[$1]) }
    }

    private mutating func updateRowStarts() {
        var row = 0
        collapsedGroupCount = 0
        for group in groupOrder {
            rowStarts[group] = row
            row += 1
            if collapsed.contains(groupsByID[group].key) { collapsedGroupCount += 1 }
            else { row += groupsByID[group].hitIndices.count }
        }
        rowCount = row
        displayedHitCount = row - groupCount
    }

    private func groupID(at row: Int) -> Int? {
        guard mode != .none, row >= 0, row < rowCount else { return nil }
        var first = 0, end = groupOrder.count
        while first < end {
            let middle = (first + end) / 2
            if rowStarts[groupOrder[middle]] <= row { first = middle + 1 }
            else { end = middle }
        }
        return groupOrder[first - 1]
    }

    func hitIndex(at row: Int) -> Int? {
        if mode == .none { return row >= 0 && row < rowCount ? row : nil }
        guard let group = groupID(at: row) else { return nil }
        let item = row - rowStarts[group] - 1
        return item >= 0 ? groupsByID[group].hitIndices[item] : nil
    }

    func tableRow(for hitIndex: Int) -> Int? {
        guard hitIndex >= 0, hitIndex < hitCount else { return nil }
        if mode == .none { return hitIndex }
        let (group, item) = locations[hitIndex]
        guard group >= 0, !collapsed.contains(groupsByID[group].key) else { return nil }
        return rowStarts[group] + item + 1
    }

    func group(at row: Int) -> ResultGroup? {
        guard let group = groupID(at: row), rowStarts[group] == row else { return nil }
        return groupsByID[group]
    }

    func containsGroup(_ key: ResultGroupKey) -> Bool { groupIDs[key] != nil }

    func groupKey(forHitIndex index: Int) -> ResultGroupKey? {
        guard locations.indices.contains(index), locations[index].group >= 0 else { return nil }
        return groupsByID[locations[index].group].key
    }

    func isCollapsed(_ group: ResultGroup) -> Bool { collapsed.contains(group.key) }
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
    mergeOrderedValues(existing, fresh.sorted(by: comparator), using: comparator)
}

func mergeOrderedValues<Value>(_ existing: [Value], _ incoming: [Value],
                               using comparator: (Value, Value) -> Bool,
                               mapping: ((Int, Bool, Int) -> Void)? = nil) -> [Value] {
    var result: [Value] = []
    result.reserveCapacity(existing.count + incoming.count)
    var left = existing.startIndex, right = incoming.startIndex
    while left < existing.endIndex && right < incoming.endIndex {
        if comparator(incoming[right], existing[left]) {
            mapping?(right, true, result.count)
            result.append(incoming[right]); right += 1
        } else {
            mapping?(left, false, result.count)
            result.append(existing[left]); left += 1
        }
    }
    if let mapping {
        let start = result.count
        for index in left..<existing.endIndex { mapping(index, false, start + index - left) }
        for index in right..<incoming.endIndex { mapping(index, true, start + existing.endIndex - left + index - right) }
    }
    result.append(contentsOf: existing[left...])
    result.append(contentsOf: incoming[right...])
    return result
}
