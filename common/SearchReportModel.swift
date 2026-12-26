import Foundation

struct SearchReportSnapshot {
    var object: [String: Any]
    static let byteLimit = 262_144

    static func parse(_ data: Data) -> Self? {
        guard data.count <= byteLimit, let text = String(data: data, encoding: .utf8),
              let fields = rustAction(["operation": "parseReport", "raw": text]) else { return nil }
        return Self(object: fields)
    }

    var state: String { object["state"] as? String ?? "unavailable" }
    var reasons: [[String: Any]] { object["reasons"] as? [[String: Any]] ?? [] }
    private func field(_ key: String) -> String {
        rustAction(["operation": "report", "object": object])?[key] as? String ?? ""
    }
    var coverage: String { field("coverage") }
    var summary: String { field("summary") }
    var displayText: String { field("display") }

    static func emptyResultText(for report: Self?) -> String {
        rustAction(["operation": "emptyResult", "object": report?.object as Any? ?? NSNull()])?["text"]
            as? String ?? tr("Keine Treffer. Abdeckung unbekannt.", "No matches. Coverage unknown.")
    }

    func ending(_ state: String, warningCount: Int? = nil, error: String? = nil) -> Self {
        var request: [String: Any] = ["operation": "endReport", "object": object, "state": state]
        if let warningCount { request["warnings"] = warningCount }
        if let error { request["error"] = error }
        return Self(object: rustAction(request) ?? object)
    }

    var exportObject: [String: Any] { rustAction(["operation": "exportReport", "object": object]) ?? object }
    static func pending(configuration: [String: Any], state: String = "unavailable") -> Self {
        Self(object: rustAction(["operation": "pendingReport", "object": configuration, "state": state]) ?? [:])
    }
}
