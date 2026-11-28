import Foundation
import CoreFoundation

struct CriteriaNode: Equatable {
    var id = UUID().uuidString
    var groupOperator: String? = nil
    var field = "name"
    var matchOperator = "contains"
    var value = ""
    var caseSensitive = false
    var negate = false
    var metadataField: String? = nil
    var children: [CriteriaNode] = []
    var dateRange: DateRangeSpec? = nil
    var hasDateRanges: Bool { dateRange != nil || children.contains { $0.hasDateRanges } }
    var hasFinderFields: Bool { ["finderTags", "finderComment"].contains(field) || children.contains { $0.hasFinderFields } }

    var object: [String: Any] {
        if let groupOperator {
            return ["id": id, "op": groupOperator, "children": children.map { $0.object }]
        }
        var result: [String: Any] = ["id": id, "field": field,
                                   "operator": matchOperator, "value": dateRange.map { $0.object as Any } ?? value]
        if caseSensitive { result["caseSensitive"] = true }
        if negate { result["negate"] = true }
        if let metadataField { result["metadataField"] = metadataField }
        return result
    }

    var conditionCount: Int {
        groupOperator == nil ? 1 : children.reduce(0) { $0 + $1.conditionCount }
    }
    var identifiers: [String] { [id] + children.flatMap { $0.identifiers } }

    static func parse(_ object: Any, depth: Int = 1) -> CriteriaNode? {
        guard depth == 1,
              let document: [String: Any] = RustConfiguration.value("criteriaNormalize", ["root": object, "metadataFields": metadataFieldList()]),
              let root = document["root"] else { return nil }
        return fromValidatedObject(root)
    }

    static func fromJSON(_ text: String) -> CriteriaNode? {
        guard let root: [String: Any] = RustConfiguration.value("criteriaParse", ["text": text, "metadataFields": metadataFieldList()])
        else { return nil }
        return fromValidatedObject(root)
    }

    private static func fromValidatedObject(_ value: Any) -> CriteriaNode? {
        guard let object = value as? [String: Any], let id = object["id"] as? String else { return nil }
        if let op = object["op"] as? String, let raw = object["children"] as? [Any] {
            let children = raw.compactMap(fromValidatedObject)
            guard children.count == raw.count else { return nil }
            return CriteriaNode(id: id, groupOperator: op, children: children)
        }
        guard let field = object["field"] as? String, let op = object["operator"] as? String,
              let value = object["value"] else { return nil }
        return CriteriaNode(id: id, field: field, matchOperator: op, value: value as? String ?? "",
                            caseSensitive: object["caseSensitive"] as? Bool ?? false,
                            negate: object["negate"] as? Bool ?? false,
                            metadataField: object["metadataField"] as? String,
                            dateRange: DateRangeSpec.fromValidatedObject(value))
    }

    var json: String {
        let object: [String: Any] = ["schemaVersion": hasFinderFields ? 3 : hasDateRanges ? 2 : 1, "root": self.object]
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

enum CriteriaCatalog {
    static let fields = RustConfiguration.catalog["fields"] as? [String] ?? []
    static let labels = RustConfiguration.catalog["labels"] as? [String: String] ?? [:]
    private static let operatorsByField = RustConfiguration.catalog["operators"] as? [String: [String]] ?? [:]
    private static let titlesByField = RustConfiguration.catalog["operatorTitles"] as? [String: [String: String]] ?? [:]
    static let numericFields = Set(fields.filter { operators(for: $0).contains("atLeast") })

    static func operators(for field: String) -> [String] {
        operatorsByField[field] ?? []
    }

    static func operatorTitle(_ key: String, field: String) -> String {
        titlesByField[field]?[key] ?? labels[key] ?? key
    }
}
