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

    func historical() -> Self {
        if ["running", "paused"].contains(state) { return ending("cancelled") }
        if state == "failed", (object["error"] as? String ?? "").isEmpty {
            return ending("failed", error: tr("Suche fehlgeschlagen.", "Search failed."))
        }
        return self
    }

    func boundedForSession() -> Self {
        if let data = try? JSONSerialization.data(withJSONObject: object), data.count <= Self.byteLimit {
            return self
        }
        // Auch wenn der vollständige Bericht nicht ins Budget passt,
        // Laufzustand und Diagnose für den gespeicherten Stand behalten.
        let error = (object["error"] as? String).map { String(decoding: $0.utf8.prefix(4_096), as: UTF8.self) }
        var report = Self.pending(configuration: [:], state: state)
            .ending(state, warningCount: object["warningCount"] as? Int, error: error)
        report.object["coverage"] = coverage
        if let dates = object["dateResolution"], let proof = DateRangeTransport.resolution(dates) {
            report.object["dateResolution"] = preservedJSONObject(proof)
        }
        return report
    }

    var exportObject: [String: Any] { rustAction(["operation": "exportReport", "object": object]) ?? object }
    static func pending(configuration: [String: Any], state: String = "unavailable") -> Self {
        Self(object: rustAction(["operation": "pendingReport", "object": configuration, "state": state]) ?? [:])
    }
}
