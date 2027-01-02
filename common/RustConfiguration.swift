import Foundation
import FavenioRust

enum RustConfiguration {
    static func call(_ operation: String, _ fields: [String: Any] = [:]) throws -> Any {
        var request = fields
        request["operation"] = operation
        guard let input = try? JSONSerialization.data(withJSONObject: request),
              let response = input.withUnsafeBytes({ raw in
                  let bytes = raw.bindMemory(to: UInt8.self)
                  return favenio_configuration_call(bytes.baseAddress, bytes.count)
              }) else {
            throw SearchTemplateError(description: tr("Konfigurationsauftrag konnte nicht verarbeitet werden.", "Configuration request could not be processed."))
        }
        defer { favenio_configuration_response_release(response) }
        var count = 0
        guard let bytes = favenio_configuration_response_bytes(response, &count),
              let envelope = preservedJSONObject(Data(bytes: bytes, count: count)) as? [String: Any]
        else { throw SearchTemplateError(description: tr("Ungültige Antwort des Konfigurationsmodells.", "Invalid response from configuration model.")) }
        guard envelope["ok"] as? Bool == true, let result = envelope["result"] else {
            throw SearchTemplateError(description: envelope["error"] as? String ?? tr("Ungültiger Konfigurationsauftrag.", "Invalid configuration request."))
        }
        return result
    }

    static func value<T>(_ operation: String, _ fields: [String: Any] = [:]) -> T? {
        (try? call(operation, fields)) as? T
    }

    static func problem(_ operation: String, _ fields: [String: Any]) -> String? {
        do { return try call(operation, fields) as? String }
        catch { return String(describing: error) }
    }

    static func options(_ items: [URLQueryItem]) -> [[String: Any]] {
        items.map { ["name": $0.name, "value": $0.value as Any? ?? NSNull()] }
    }

    static func queryItems(_ object: Any) throws -> [URLQueryItem] {
        guard let pairs = object as? [[String: String]] else {
            throw SearchTemplateError(description: tr("Ungültige Suchoptionen in der Antwort.", "Invalid search options in response."))
        }
        return try pairs.map { pair in
            guard let name = pair["name"], let value = pair["value"] else {
                throw SearchTemplateError(description: tr("Ungültiger Suchoptionseintrag in der Antwort.", "Invalid search option entry in response."))
            }
            return URLQueryItem(name: name, value: value)
        }
    }

    static func feature(_ name: String, options items: [URLQueryItem]) -> Bool {
        value("configurationFeature", ["feature": name, "options": options(items)]) == true
    }

    static func scope(_ paths: [String], rawBytes: Any? = nil, limited: Bool = true) -> [String: Any] {
        var request: [String: Any] = ["roots": paths, "limited": limited]
        if let rawBytes { request["rootBytes"] = rawBytes }
        return request
    }

    static let catalog: [String: Any] = value("catalog") ?? [:]

    static let metadataFields: [String] = {
        guard let cli = findCLI() else { return [] }
        return value("metadataFields", ["python": pythonPath, "engine": cli]) ?? []
    }()

    static func title(_ id: String, in catalogKey: String) -> String {
        let titles = catalog[catalogKey] as? [[String: String]]
        return titles?.first { $0["id"] == id }?["title"] ?? id
    }

    static func templateObject(_ template: SearchTemplate) -> [String: Any] {
        let pairs = template.configuration.queryItems.map { [$0.name, $0.value ?? ""] }
        var object: [String: Any] = ["name": template.name, "pattern": template.pattern,
                                    "roots": template.roots ?? [], "options": pairs]
        if let raw = template.rootBytes { object["rootBytes"] = raw.map { $0.base64EncodedString() } }
        if template.useFinderFolder { object["useFinderFolder"] = true }
        return object
    }

    static func templates(_ object: Any) throws -> [SearchTemplate] {
        guard let entries = object as? [[String: Any]] else {
            throw SearchTemplateError(description: tr("Ungültige Vorlagenliste in der Antwort.", "Invalid template list in response."))
        }
        return try entries.map { entry in
            guard let name = entry["name"] as? String, let pattern = entry["pattern"] as? String,
                  let roots = entry["roots"] as? [String], let options = entry["options"] else {
                throw SearchTemplateError(description: tr("Ungültige Vorlage in der Antwort.", "Invalid template in response."))
            }
            var template = SearchTemplate(name: name, pattern: pattern, roots: roots.isEmpty ? nil : roots,
                                          configuration: SearchConfiguration.fromQueryItems(try queryItems(options)))
            template.useFinderFolder = entry["useFinderFolder"] as? Bool ?? false
            if let encoded = entry["rootBytes"] as? [String] {
                let bytes = encoded.compactMap { Data(base64Encoded: $0) }
                guard bytes.count == roots.count else {
                    throw SearchTemplateError(description: tr("Ungültige POSIX-Suchwurzeln der Vorlage.", "Invalid POSIX search roots in template."))
                }
                template.rootBytes = bytes
            }
            return template
        }
    }

    static func hasDuplicateKeys(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return favenio_configuration_has_duplicate_keys(bytes.baseAddress, bytes.count) != 0
        }
    }
}
