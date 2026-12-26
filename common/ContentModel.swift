import Darwin
import Foundation

// JSONSerialization entfernt ein führendes U+FEFF auch in Stringwerten.
// Optionale Beleg- und Berichtszweige brauchen den bytegetreuen JSONDecoder-Pfad;
// Standardtreffer behalten ihren bisherigen schlanken Parser.
private enum PreviewJSONValue: Decodable {
    case object([String: PreviewJSONValue]), array([PreviewJSONValue]), string(String), number(Double), boolean(Bool), null
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let object = try? value.decode([String: PreviewJSONValue].self) { self = .object(object) }
        else if let array = try? value.decode([PreviewJSONValue].self) { self = .array(array) }
        else if let text = try? value.decode(String.self) { self = .string(text) }
        else if let flag = try? value.decode(Bool.self) { self = .boolean(flag) }
        else { self = .number(try value.decode(Double.self)) }
    }
    var value: Any {
        switch self {
        case .object(let items): return items.mapValues { $0.value }
        case .array(let items): return items.map { $0.value }
        case .string(let text): return text
        case .number(let number): return NSNumber(value: number)
        case .boolean(let flag): return NSNumber(value: flag)
        case .null: return NSNull()
        }
    }
}

func preservedJSONObject(_ data: Data) -> Any? {
    (try? JSONDecoder().decode(PreviewJSONValue.self, from: data))?.value
}

enum LocalContentAccess {
    static func withoutMaterialization<Result>(allowLegacy: Bool = true, _ body: () -> Result) -> Result? {
        #if os(macOS)
        if #available(macOS 13, *) {
            let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
            guard previous >= 0,
                  setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                                IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { return nil }
            defer {
                _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previous)
            }
            guard getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
                    == IOPOL_MATERIALIZE_DATALESS_FILES_OFF else { return nil }
            return body()
        }
        #endif
        return allowLegacy ? body() : nil
    }
}

struct ContentSourceGeneration: Hashable {
    let device: String
    let inode: String
    let size: String
    let modifiedNS: String
    let changedNS: String

    var json: [String: String] {
        ["device": device, "inode": inode, "size": size,
         "modifiedNS": modifiedNS, "changedNS": changedNS]
    }

    static func parse(_ raw: Any?) -> Self? {
        guard let raw, let fields = RustContent.parse(.generation, raw) else { return nil }
        return fromValidated(fields)
    }

    static func fromValidated(_ raw: Any?) -> Self? {
        guard let fields = raw as? [String: String],
              let device = fields["device"], let inode = fields["inode"], let size = fields["size"],
              let modified = fields["modifiedNS"], let changed = fields["changedNS"] else { return nil }
        return Self(device: device, inode: inode, size: size, modifiedNS: modified, changedNS: changed)
    }

    static func from(_ information: stat) -> Self {
        guard let generation = fromValidated(RustContent.statGeneration(information)) else {
            preconditionFailure(tr("Ungültige Dateigeneration aus dem Rust-Kern.", "Invalid file generation from Rust core."))
        }
        return generation
    }

    static func current(_ path: String, localOnly: Bool = false) -> Self? {
        current(Data(path.utf8), localOnly: localOnly)
    }

    static func current(_ path: Data, localOnly: Bool = false) -> Self? {
        fromValidated(RustContent.currentGeneration(path, localOnly: localOnly))
    }
}

struct DocumentPosition: Hashable {
    private enum Kind: String {
        case pdfPage, pdfTextPage, pdfOCR, imageOCR
        case docxParagraph, odtParagraph, epubParagraph, xlsxCell, pptxParagraph, pptxOCR

        var defaultReader: String {
            switch self {
            case .pdfPage: return "pdfkit-v1"
            case .pdfTextPage, .pdfOCR: return "pdfkit-vision-v1"
            case .imageOCR: return "vision-image-v1"
            case .docxParagraph: return "docx-v1"
            case .odtParagraph: return "odt-v1"
            case .epubParagraph: return "epub-v1"
            case .xlsxCell: return "xlsx-v1"
            case .pptxParagraph: return "pptx-v1"
            case .pptxOCR: return "pptx-vision-v1"
            }
        }
    }

    // Verschieden kodierte Paketpfade und Blattnamen können verschiedene Quellen bezeichnen.
    private struct SourceName: Hashable {
        let text: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(text.utf8.count)
            for byte in text.utf8 { hasher.combine(byte) }
        }
    }

    private enum DOCXPart: String {
        case document, header, footer, footnote, endnote

        var label: String {
            switch self {
            case .document: return tr("Haupttext", "Body")
            case .header: return tr("Kopfzeile", "Header")
            case .footer: return tr("Fußzeile", "Footer")
            case .footnote: return tr("Fußnote", "Footnote")
            case .endnote: return tr("Endnote", "Endnote")
            }
        }
    }

    private enum CellValue: String {
        case text, number, boolean, date, cachedString, cachedNumber, cachedBoolean, cachedDate

        var label: String {
            switch self {
            case .text: return tr("Text", "Text")
            case .number: return tr("Zahl, unformatiert", "Number, unformatted")
            case .boolean: return tr("Wahrheitswert", "Boolean")
            case .date: return tr("ISO-Datum", "ISO date")
            case .cachedString: return tr("gespeichertes Formelergebnis: Text", "cached formula result: text")
            case .cachedNumber: return tr("gespeichertes Formelergebnis: Zahl, unformatiert", "cached formula result: number, unformatted")
            case .cachedBoolean: return tr("gespeichertes Formelergebnis: Wahrheitswert", "cached formula result: boolean")
            case .cachedDate: return tr("gespeichertes Formelergebnis: ISO-Datum", "cached formula result: ISO date")
            }
        }
    }

    private struct WorksheetCell: Hashable {
        let part: SourceName
        let sheet: SourceName
        let sheetIndex: Int
        let address: String
        let value: CellValue
    }

    private struct SlideObject: Hashable {
        let part: SourceName
        let slide: Int
        let id: String
    }

    private enum SlideText: Hashable {
        case shape
        case table(row: Int, column: Int)

        var kind: String {
            switch self {
            case .shape: return "shape"
            case .table: return "table"
            }
        }
    }

    private struct OCRBlock: Hashable {
        let number: Int
        let confidence: Double
        let region: [Double]
    }

    private enum Location: Hashable {
        case pdfPage(Int)
        case pdfTextPage(Int)
        case pdfOCR(page: Int, OCRBlock)
        case imageOCR(OCRBlock)
        case docxParagraph(part: SourceName, role: DOCXPart, paragraph: Int)
        case odtParagraph(Int)
        case epubParagraph(part: SourceName, chapter: Int, paragraph: Int)
        case xlsxCell(WorksheetCell)
        case pptxParagraph(SlideObject, SlideText, paragraph: Int)
        case pptxOCR(SlideObject, OCRBlock)

        var kind: Kind {
            switch self {
            case .pdfPage: return .pdfPage
            case .pdfTextPage: return .pdfTextPage
            case .pdfOCR: return .pdfOCR
            case .imageOCR: return .imageOCR
            case .docxParagraph: return .docxParagraph
            case .odtParagraph: return .odtParagraph
            case .epubParagraph: return .epubParagraph
            case .xlsxCell: return .xlsxCell
            case .pptxParagraph: return .pptxParagraph
            case .pptxOCR: return .pptxOCR
            }
        }
    }

    private struct ReaderBinding: Hashable {
        let name: String
        let fingerprint: String?
    }

    private let location: Location
    private let readerBinding: ReaderBinding?
    let line: Int

    var reader: String { readerOverride ?? location.kind.defaultReader }
    var readerOverride: String? { readerBinding?.name }
    var kind: String { location.kind.rawValue }
    var page: Int {
        switch location {
        case .pdfPage(let page), .pdfTextPage(let page), .pdfOCR(let page, _): return page
        default: return 0
        }
    }
    var part: String? {
        switch location {
        case .docxParagraph(let part, _, _), .epubParagraph(let part, _, _): return part.text
        case .odtParagraph: return "content.xml"
        case .xlsxCell(let cell): return cell.part.text
        case .pptxParagraph(let object, _, _), .pptxOCR(let object, _): return object.part.text
        default: return nil
        }
    }
    var partKind: String? {
        if case .docxParagraph(_, let role, _) = location { return role.rawValue }
        return nil
    }
    var paragraph: Int? {
        switch location {
        case .docxParagraph(_, _, let number), .odtParagraph(let number),
             .epubParagraph(_, _, let number), .pptxParagraph(_, _, let number): return number
        default: return nil
        }
    }
    var chapter: Int? {
        if case .epubParagraph(_, let chapter, _) = location { return chapter }
        return nil
    }

    private var worksheetCell: WorksheetCell? {
        if case .xlsxCell(let cell) = location { return cell }
        return nil
    }
    var sheet: String? { worksheetCell?.sheet.text }
    var sheetIndex: Int? { worksheetCell?.sheetIndex }
    var cell: String? { worksheetCell?.address }
    var valueKind: String? { worksheetCell?.value.rawValue }

    private var slideObject: SlideObject? {
        switch location {
        case .pptxParagraph(let object, _, _), .pptxOCR(let object, _): return object
        default: return nil
        }
    }
    var slide: Int? { slideObject?.slide }
    var objectID: String? { slideObject?.id }
    var objectKind: String? {
        switch location {
        case .pptxParagraph(_, let placement, _): return placement.kind
        case .pptxOCR: return "picture"
        default: return nil
        }
    }
    var row: Int? {
        if case .pptxParagraph(_, .table(let row, _), _) = location { return row }
        return nil
    }
    var column: Int? {
        if case .pptxParagraph(_, .table(_, let column), _) = location { return column }
        return nil
    }

    private var ocr: OCRBlock? {
        switch location {
        case .pdfOCR(_, let block), .imageOCR(let block), .pptxOCR(_, let block): return block
        default: return nil
        }
    }
    var ocrBlock: Int? { ocr?.number }
    var ocrConfidence: Double? { ocr?.confidence }
    var ocrRegion: [Double]? { ocr?.region }

    var json: [String: Any] {
        var result: [String: Any] = ["kind": kind, "line": line]
        switch location {
        case .pdfPage(let page), .pdfTextPage(let page), .pdfOCR(let page, _):
            result["page"] = page
        case .imageOCR:
            break
        case .docxParagraph(let part, let role, let paragraph):
            result["part"] = part.text
            result["partKind"] = role.rawValue
            result["paragraph"] = paragraph
        case .odtParagraph(let paragraph):
            result["part"] = "content.xml"
            result["paragraph"] = paragraph
        case .epubParagraph(let part, let chapter, let paragraph):
            result["part"] = part.text
            result["chapter"] = chapter
            result["paragraph"] = paragraph
        case .xlsxCell(let cell):
            result["part"] = cell.part.text
            result["sheet"] = cell.sheet.text
            result["sheetIndex"] = cell.sheetIndex
            result["cell"] = cell.address
            result["valueKind"] = cell.value.rawValue
        case .pptxParagraph(let object, let placement, let paragraph):
            result["part"] = object.part.text
            result["slide"] = object.slide
            result["objectID"] = object.id
            result["objectKind"] = placement.kind
            result["paragraph"] = paragraph
            if case .table(let row, let column) = placement {
                result["row"] = row
                result["column"] = column
            }
        case .pptxOCR(let object, _):
            result["part"] = object.part.text
            result["slide"] = object.slide
            result["objectID"] = object.id
            result["objectKind"] = "picture"
        }
        if let ocr {
            result["block"] = ocr.number
            result["confidence"] = ocr.confidence
            result["region"] = ocr.region
        }
        result["reader"] = readerBinding?.name
        result["readerFingerprint"] = readerBinding?.fingerprint
        return result
    }

    var title: String {
        switch location {
        case .pdfPage(let page):
            return L10n.isGerman ? "Seite \(page) · Zeile \(line)" : "Page \(page) · Line \(line)"
        case .pdfTextPage(let page):
            return L10n.isGerman ? "Seite \(page) · Textebene · Zeile \(line)" : "Page \(page) · Text layer · Line \(line)"
        case .pdfOCR(let page, let block):
            return L10n.isGerman
                ? "Seite \(page) · OCR · Bereich \(block.number) (ca.) · Zeile \(line)"
                : "Page \(page) · OCR · Region \(block.number) (approx.) · Line \(line)"
        case .imageOCR(let block):
            return L10n.isGerman
                ? "OCR · Bereich \(block.number) (ca.) · Zeile \(line)"
                : "OCR · Region \(block.number) (approx.) · Line \(line)"
        case .docxParagraph(let part, let role, let paragraph):
            let source = role == .document ? role.label : "\(role.label) (\(part.text))"
            return L10n.isGerman ? "\(source) · Absatz \(paragraph) · Zeile \(line)" : "\(source) · Paragraph \(paragraph) · Line \(line)"
        case .odtParagraph(let paragraph):
            return L10n.isGerman ? "ODT-Haupttext · Absatz \(paragraph) · Zeile \(line)" : "ODT body · Paragraph \(paragraph) · Line \(line)"
        case .epubParagraph(let part, let chapter, let paragraph):
            return L10n.isGerman
                ? "Kapitel \(chapter) (\(part.text)) · Absatz \(paragraph) · Zeile \(line)"
                : "Chapter \(chapter) (\(part.text)) · Paragraph \(paragraph) · Line \(line)"
        case .xlsxCell(let cell):
            return L10n.isGerman
                ? "Blatt \(cell.sheetIndex) „\(cell.sheet.text)“ · Zelle \(cell.address) · \(cell.value.label) · Zeile \(line)"
                : "Sheet \(cell.sheetIndex) \"\(cell.sheet.text)\" · Cell \(cell.address) · \(cell.value.label) · Line \(line)"
        case .pptxParagraph(let object, let placement, let paragraph):
            let label: String
            switch placement {
            case .shape: label = L10n.isGerman ? "Objekt \(object.id)" : "Object \(object.id)"
            case .table(let row, let column):
                label = L10n.isGerman ? "Tabelle \(object.id) · Zelle \(row),\(column)" : "Table \(object.id) · Cell \(row),\(column)"
            }
            return L10n.isGerman
                ? "Folie \(object.slide) · \(label) · Absatz \(paragraph) · Zeile \(line)"
                : "Slide \(object.slide) · \(label) · Paragraph \(paragraph) · Line \(line)"
        case .pptxOCR(let object, let block):
            return L10n.isGerman
                ? "Folie \(object.slide) · Bild \(object.id) · OCR · Bereich \(block.number) (ca.) · Zeile \(line)"
                : "Slide \(object.slide) · Image \(object.id) · OCR · Region \(block.number) (approx.) · Line \(line)"
        }
    }

    static func parse(_ raw: Any?) -> Self? {
        guard let raw, let object = RustContent.parse(.position, raw) else { return nil }
        return fromValidated(object)
    }

    static func fromValidated(_ raw: Any?) -> Self? {
        guard let object = raw as? [String: Any], let name = object["kind"] as? String,
              let kind = Kind(rawValue: name), let line = object["line"] as? Int,
              let location = location(from: object, kind: kind) else { return nil }
        let reader = (object["reader"] as? String).map {
            ReaderBinding(name: $0, fingerprint: object["readerFingerprint"] as? String)
        }
        return Self(location: location, readerBinding: reader, line: line)
    }

    private static func location(from object: [String: Any], kind: Kind) -> Location? {
        let page = object["page"] as? Int
        let part = (object["part"] as? String).map(SourceName.init(text:))
        let paragraph = object["paragraph"] as? Int
        switch kind {
        case .pdfPage:
            return page.map(Location.pdfPage)
        case .pdfTextPage:
            return page.map(Location.pdfTextPage)
        case .pdfOCR:
            guard let page, let block = ocrBlock(from: object) else { return nil }
            return .pdfOCR(page: page, block)
        case .imageOCR:
            return ocrBlock(from: object).map(Location.imageOCR)
        case .docxParagraph:
            guard let part, let paragraph, let name = object["partKind"] as? String,
                  let role = DOCXPart(rawValue: name) else { return nil }
            return .docxParagraph(part: part, role: role, paragraph: paragraph)
        case .odtParagraph:
            return paragraph.map(Location.odtParagraph)
        case .epubParagraph:
            guard let part, let paragraph, let chapter = object["chapter"] as? Int else { return nil }
            return .epubParagraph(part: part, chapter: chapter, paragraph: paragraph)
        case .xlsxCell:
            guard let part, let sheet = object["sheet"] as? String, let sheetIndex = object["sheetIndex"] as? Int,
                  let address = object["cell"] as? String, let name = object["valueKind"] as? String,
                  let value = CellValue(rawValue: name) else { return nil }
            return .xlsxCell(WorksheetCell(part: part, sheet: SourceName(text: sheet), sheetIndex: sheetIndex,
                                           address: address, value: value))
        case .pptxParagraph, .pptxOCR:
            guard let part, let slide = object["slide"] as? Int, let id = object["objectID"] as? String else { return nil }
            let source = SlideObject(part: part, slide: slide, id: id)
            if kind == .pptxOCR {
                return ocrBlock(from: object).map { .pptxOCR(source, $0) }
            }
            guard let paragraph, let objectKind = object["objectKind"] as? String else { return nil }
            if objectKind == "table" {
                guard let row = object["row"] as? Int, let column = object["column"] as? Int else { return nil }
                return .pptxParagraph(source, .table(row: row, column: column), paragraph: paragraph)
            }
            return .pptxParagraph(source, .shape, paragraph: paragraph)
        }
    }

    private static func ocrBlock(from object: [String: Any]) -> OCRBlock? {
        guard let number = object["block"] as? Int, let confidence = object["confidence"] as? Double,
              let region = object["region"] as? [Double] else { return nil }
        return OCRBlock(number: number, confidence: confidence, region: region)
    }
}

final class DocumentEvidence: Hashable {
    let position: DocumentPosition?
    let generation: ContentSourceGeneration
    init(position: DocumentPosition?, generation: ContentSourceGeneration) {
        self.position = position; self.generation = generation
    }
    static func == (lhs: DocumentEvidence, rhs: DocumentEvidence) -> Bool {
        lhs === rhs || (lhs.position == rhs.position && lhs.generation == rhs.generation)
    }
    func hash(into hasher: inout Hasher) { hasher.combine(position); hasher.combine(generation) }
}

struct ContentPreviewQuery: Hashable {
    let pattern: String
    let regex: Bool
    let caseSensitive: Bool
    let exact: Bool
    let literalWildcards: Bool
    let encoding: String?
    var documentReader: String? = nil
    var json: [String: Any] {
        var result: [String: Any] = ["pattern": pattern, "regex": regex, "caseSensitive": caseSensitive,
                                   "exact": exact, "literalWildcards": literalWildcards]
        if let encoding { result["encoding"] = encoding }
        if let documentReader { result["documentReader"] = documentReader }
        return result
    }
    fileprivate static func fromValidated(_ raw: Any?) -> Self? {
        guard let object = raw as? [String: Any], let pattern = object["pattern"] as? String,
              let regex = object["regex"] as? Bool, let caseSensitive = object["caseSensitive"] as? Bool,
              let exact = object["exact"] as? Bool, let literalWildcards = object["literalWildcards"] as? Bool
        else { return nil }
        return Self(pattern: pattern, regex: regex, caseSensitive: caseSensitive, exact: exact,
                    literalWildcards: literalWildcards, encoding: object["encoding"] as? String,
                    documentReader: object["documentReader"] as? String)
    }
}

struct ContentPreviewArchiveLimits: Hashable {
    let memberBytes: Int
    let totalBytes: Int
    let ratio: Double
    var json: [String: Any] { ["memberBytes": memberBytes, "totalBytes": totalBytes, "ratio": ratio] }
    fileprivate static func fromValidated(_ raw: Any?) -> Self? {
        guard let object = raw as? [String: Any], let member = object["memberBytes"] as? Int,
              let total = object["totalBytes"] as? Int, let ratio = object["ratio"] as? Double else { return nil }
        return Self(memberBytes: member, totalBytes: total, ratio: ratio)
    }
}

struct ContentPreviewNavigation: Hashable {
    struct ContextLine: Hashable {
        let line: Int
        let text: String
        let truncated: Bool
        let excerptSHA256: String
        var documentPosition: DocumentPosition? = nil
        var json: [String: Any] {
            var result: [String: Any] = ["line": line, "text": text, "truncated": truncated,
                "excerptSHA256": excerptSHA256]
            if let documentPosition { result["documentPosition"] = documentPosition.json }
            return result
        }
    }
    let queryIndex: Int
    let occurrence: Int
    let reason: String
    let contextLines: [ContextLine]
    let readBytes: Int
    var documentReason: String? = nil
    var documentMessage: String? = nil
    var json: [String: Any] {
        var result: [String: Any] = ["queryIndex": queryIndex, "occurrence": occurrence, "reason": reason,
         "contextLines": contextLines.map { $0.json }, "readBytes": readBytes]
        if let documentReason { result["documentReason"] = documentReason }
        if let documentMessage { result["documentMessage"] = documentMessage }
        return result
    }
    fileprivate static func fromValidated(_ raw: Any?) -> Self? {
        guard let object = raw as? [String: Any], let index = object["queryIndex"] as? Int,
              let occurrence = object["occurrence"] as? Int, let reason = object["reason"] as? String,
              let bytes = object["readBytes"] as? Int, let lines = object["contextLines"] as? [[String: Any]]
        else { return nil }
        let contexts = lines.compactMap { line -> ContextLine? in
            guard let number = line["line"] as? Int, let text = line["text"] as? String,
                  let truncated = line["truncated"] as? Bool, let hash = line["excerptSHA256"] as? String
            else { return nil }
            return ContextLine(line: number, text: text, truncated: truncated, excerptSHA256: hash,
                               documentPosition: DocumentPosition.fromValidated(line["documentPosition"]))
        }
        return Self(queryIndex: index, occurrence: occurrence, reason: reason, contextLines: contexts,
                    readBytes: bytes, documentReason: object["documentReason"] as? String,
                    documentMessage: object["documentMessage"] as? String)
    }
}

struct ContentSnippet: Hashable {
    let line: Int
    let text: String
    let label: String
    let termIndex: Int?
    let criterionID: String?
    let binding: String
    let range: NSRange?
    let prefixTruncated: Bool
    let suffixTruncated: Bool
    let matchTruncated: Bool
    let excerptSHA256: String
    let query: ContentPreviewQuery?
    var documentPosition: DocumentPosition? = nil

    var json: [String: Any] {
        var result: [String: Any] = ["line": line, "text": text, "label": label, "positionBinding": binding,
            "prefixTruncated": prefixTruncated, "suffixTruncated": suffixTruncated, "excerptSHA256": excerptSHA256]
        if let termIndex { result["termIndex"] = termIndex }
        if let criterionID { result["criterionID"] = criterionID }
        if let range { result["location"] = range.location; result["length"] = range.length }
        if matchTruncated { result["matchTruncated"] = true }
        if let query { result["query"] = query.json }
        if let documentPosition { result["documentPosition"] = documentPosition.json }
        return result
    }

    fileprivate static func fromValidated(_ raw: [String: Any]) -> Self? {
        guard let line = raw["line"] as? Int, let text = raw["text"] as? String,
              let label = raw["label"] as? String, let binding = raw["positionBinding"] as? String,
              let hash = raw["excerptSHA256"] as? String else { return nil }
        let range = (raw["location"] as? Int).flatMap { location in
            (raw["length"] as? Int).map { NSRange(location: location, length: $0) }
        }
        return Self(line: line, text: text, label: label,
                    termIndex: raw["termIndex"] as? Int, criterionID: raw["criterionID"] as? String,
                    binding: binding, range: range, prefixTruncated: raw["prefixTruncated"] as? Bool ?? false,
                    suffixTruncated: raw["suffixTruncated"] as? Bool ?? false,
                    matchTruncated: raw["matchTruncated"] as? Bool ?? false, excerptSHA256: hash,
                    query: ContentPreviewQuery.fromValidated(raw["query"]),
                    documentPosition: DocumentPosition.fromValidated(raw["documentPosition"]))
    }
}

// Eine optionale Referenz hält den Standardtreffer klein. Leere Statusobjekte
// werden geteilt; ihre Anzahl darf nicht mit großen Trefferlisten wachsen.
final class ContentPreview: Hashable {
    let status: String
    let sourceGeneration: ContentSourceGeneration?
    let encoding: String?
    let snippets: [ContentSnippet]
    let omitted: Int?
    let navigation: ContentPreviewNavigation?
    let archiveLimits: ContentPreviewArchiveLimits?

    init(status: String, sourceGeneration: ContentSourceGeneration?, encoding: String?, snippets: [ContentSnippet], omitted: Int?, navigation: ContentPreviewNavigation? = nil, archiveLimits: ContentPreviewArchiveLimits? = nil) {
        self.status = status; self.sourceGeneration = sourceGeneration; self.encoding = encoding
        self.snippets = snippets; self.omitted = omitted; self.navigation = navigation; self.archiveLimits = archiveLimits
    }

    static func == (lhs: ContentPreview, rhs: ContentPreview) -> Bool {
        lhs === rhs || (lhs.status == rhs.status && lhs.sourceGeneration == rhs.sourceGeneration
            && lhs.encoding == rhs.encoding && lhs.snippets == rhs.snippets && lhs.omitted == rhs.omitted && lhs.navigation == rhs.navigation && lhs.archiveLimits == rhs.archiveLimits)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(status); hasher.combine(sourceGeneration); hasher.combine(encoding)
        hasher.combine(snippets); hasher.combine(omitted); hasher.combine(navigation); hasher.combine(archiveLimits)
    }

    private static let emptyStates: [String: ContentPreview] = Dictionary(uniqueKeysWithValues:
        ["invalid", "noContentEvidence", "sourceChanged", "budgetExceeded"].map {
            ($0, ContentPreview(status: $0, sourceGeneration: nil, encoding: nil, snippets: [], omitted: $0 == "budgetExceeded" ? nil : 0))
        })

    var json: [String: Any] {
        var result: [String: Any] = ["schemaVersion": 1, "status": status, "snippets": snippets.map { $0.json }]
        if let omitted { result["omitted"] = omitted }
        if let navigation { result["navigation"] = navigation.json }
        if let archiveLimits { result["archiveLimits"] = archiveLimits.json }
        if let sourceGeneration { result["sourceGeneration"] = sourceGeneration.json }
        if let encoding { result["contentEncoding"] = encoding }
        return result
    }

    static func parse(_ raw: Any?, contentEncoding: String?) -> ContentPreview? {
        guard let raw else { return nil }
        let object = RustContent.parse(.preview, raw, encoding: contentEncoding)
        return fromValidated(object) ?? emptyStates["invalid"]
    }

    static func fromValidated(_ raw: Any?) -> ContentPreview? {
        guard let object = raw as? [String: Any], let status = object["status"] as? String,
              let values = object["snippets"] as? [[String: Any]] else { return nil }
        let snippets = values.compactMap(ContentSnippet.fromValidated)
        guard snippets.count == values.count else { return nil }
        let generation = ContentSourceGeneration.fromValidated(object["sourceGeneration"])
        let encoding = object["contentEncoding"] as? String
        let omitted = object["omitted"] as? Int
        let navigation = ContentPreviewNavigation.fromValidated(object["navigation"])
        let archiveLimits = ContentPreviewArchiveLimits.fromValidated(object["archiveLimits"])
        if navigation == nil, archiveLimits == nil, generation == nil, encoding == nil, (omitted ?? 0) == 0,
           let empty = emptyStates[status] { return empty }
        return Self(status: status, sourceGeneration: generation, encoding: encoding, snippets: snippets,
                    omitted: omitted, navigation: navigation, archiveLimits: archiveLimits)
    }
}
