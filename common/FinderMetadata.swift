import Foundation

// Schneidet Werte aus bereits syntaxgeprüftem JSON aus. Ein Dictionary-Roundtrip
// würde ursprüngliche Zahlenlexeme und führendes U+FEFF vor der Prüfung verlieren.
enum JSONByteSlices {
    private static func values(_ data: Data, object: Bool) -> [(String?, Data)]? {
        let bytes = Array(data)
        var index = 0
        func whitespace() { while index < bytes.count && [9, 10, 13, 32].contains(bytes[index]) { index += 1 } }
        func stringEnd() -> Bool {
            guard index < bytes.count, bytes[index] == 34 else { return false }
            index += 1
            while index < bytes.count {
                if bytes[index] == 34 { index += 1; return true }
                if bytes[index] == 92 { index += 1 }
                index += 1
            }
            return false
        }
        whitespace()
        guard index < bytes.count, bytes[index] == (object ? 123 : 91) else { return nil }
        index += 1
        var result: [(String?, Data)] = []
        var names = Set<Data>()
        while index < bytes.count {
            whitespace()
            if index < bytes.count, bytes[index] == (object ? 125 : 93) { return result }
            var name: String?
            if object {
                let start = index
                guard stringEnd(), let key = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index])),
                      names.insert(Data(key.utf8)).inserted else { return nil }
                name = key
                whitespace()
                guard index < bytes.count, bytes[index] == 58 else { return nil }
                index += 1; whitespace()
            }
            let start = index
            var depth = 0
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 34 { guard stringEnd() else { return nil }; continue }
                if depth == 0 && (byte == 44 || byte == 125 || byte == 93) { break }
                if byte == 123 || byte == 91 { depth += 1 }
                if byte == 125 || byte == 93 { depth -= 1 }
                guard depth >= 0, depth <= 64 else { return nil }
                index += 1
            }
            guard index > start, depth == 0 else { return nil }
            result.append((name, Data(bytes[start..<index])))
            guard index < bytes.count else { return nil }
            if bytes[index] == 44 { index += 1 }
            else if bytes[index] == (object ? 125 : 93) { return result }
            else { return nil }
        }
        return nil
    }
    static func member(_ name: String, in data: Data) -> Data? {
        values(data, object: true)?.first { $0.0 == name }?.1
    }
    static func items(_ data: Data) -> [Data]? { values(data, object: false)?.map { $0.1 } }
}

struct FinderTagValue: Hashable {
    let nameBytes: Data
    let rawBytes: Data
    let color: Int?
    var name: String { String(decoding: nameBytes, as: UTF8.self) }
    var raw: String { String(decoding: rawBytes, as: UTF8.self) }
}

// Prüft ausschließlich den Datenvertrag. Lesen und Suchauswertung bleiben im Python-Kern.
struct FinderMetadataSnapshot: Hashable {
    let json: Data
    let generation: ContentSourceGeneration?
    let tags: [FinderTagValue]?
    let commentBytes: Data?
    let tagStatus: String?
    let commentStatus: String?
    var comment: String? { commentBytes.map { String(decoding: $0, as: UTF8.self) } }
    // JSON-Escapierung und Einrückung ändern den erfassten Wert nicht.
    // Namen/Kommentare bleiben dennoch über ihre Originalbytes unterschieden.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generation == rhs.generation && lhs.tags == rhs.tags && lhs.commentBytes == rhs.commentBytes
            && lhs.tagStatus == rhs.tagStatus && lhs.commentStatus == rhs.commentStatus
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(generation); hasher.combine(tags); hasher.combine(commentBytes)
        hasher.combine(tagStatus); hasher.combine(commentStatus)
    }
    var object: Any { preservedJSONObject(json)! }

    static func statusTitle(_ status: String?) -> String {
        switch status {
        case "available": return tr("Leer", "Empty")
        case "absent": return tr("Nicht gespeichert", "Not stored")
        case "unreadable": return tr("Nicht lesbar", "Unreadable")
        case "invalid": return tr("Ungültiger Wert", "Invalid value")
        case "limited": return tr("Grenze überschritten", "Limit exceeded")
        case "unsupported": return tr("Nicht unterstützt", "Unsupported")
        case "notApplicable": return tr("Nicht anwendbar", "Not applicable")
        case "sourceChanged": return tr("Quelle verändert", "Source changed")
        default: return tr("Nicht erfasst", "Not captured")
        }
    }
    var tagsText: String { tags.map { $0.isEmpty ? tr("Leer", "Empty") : $0.map(\.name).joined(separator: ", ") } ?? Self.statusTitle(tagStatus) }
    var commentText: String { comment.map { $0.isEmpty ? tr("Leer", "Empty") : $0 } ?? Self.statusTitle(commentStatus) }

    static func parse(_ data: Data, size: Int? = nil, modified: Double? = nil, inArchive: Bool = false) -> Self? {
        guard RustContent.validateFinder(data, size: size, modified: modified, inArchive: inArchive)
        else { return nil }
        return fromValidated(data)
    }

    static func fromValidated(_ data: Data) -> Self? {
        guard let object = preservedJSONObject(data) as? [String: Any],
              let fields = object["fields"] as? [String: [String: Any]] else { return nil }
        let tagField = fields["finderTags"]
        let commentField = fields["finderComment"]
        let tags = (tagField?["values"] as? [[String: Any]])?.compactMap { tag -> FinderTagValue? in
            guard let name = tag["name"] as? String, let raw = tag["raw"] as? String else { return nil }
            return FinderTagValue(nameBytes: Data(name.utf8), rawBytes: Data(raw.utf8), color: tag["color"] as? Int)
        }
        return Self(json: data, generation: ContentSourceGeneration.fromValidated(object["sourceGeneration"]),
                    tags: tags, commentBytes: (commentField?["value"] as? String).map { Data($0.utf8) },
                    tagStatus: tagField?["status"] as? String, commentStatus: commentField?["status"] as? String)
    }
}
