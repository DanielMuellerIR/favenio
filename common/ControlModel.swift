import Foundation
import CoreFoundation
import FavenioRust

struct ControlSearchInput {
    let pattern: String
    let roots: [String]
    var rootBytes: [Data]? = nil
    var root: String { roots.count == 1 ? roots[0] : "" }
    let options: SearchConfiguration
    init(pattern: String, root: String, options: SearchConfiguration) {
        self.init(pattern: pattern, roots: [root], options: options)
    }
    init(pattern: String, roots: [String], options: SearchConfiguration) {
        self.pattern = pattern; self.roots = roots; self.options = options
    }
    var transportObject: [String: Any] {
        var value: [String: Any] = ["pattern": pattern, "roots": roots,
            "options": options.queryItems.map { ["name": $0.name, "value": $0.value ?? ""] }]
        if let rootBytes { value["rootBytes"] = rootBytes.map { $0.base64EncodedString() } }
        return value
    }
    var object: [String: Any] {
        guard let data = try? RustControl.execute(FavenioControlEncodeConfiguration, data: SearchControlWire.encode(transportObject)),
              let result = preservedJSONObject(data) as? [String: Any] else { return [:] }
        return result
    }
    static func decode(_ value: Any?) throws -> ControlSearchInput {
        guard let object = value as? [String: Any] else {
            throw SearchControlFailure(code: "invalidRequest", message: tr(
                "Konfiguration braucht Muster, Suchbereiche und Optionen.",
                "Configuration requires pattern, search scopes, and options."
            ))
        }
        let data = try RustControl.execute(FavenioControlDecodeConfiguration, data: SearchControlWire.encode(object),
                                           metadataFields: metadataFieldList())
        return try fromRust(preservedJSONObject(data))
    }
    static func fromRust(_ value: Any?) throws -> ControlSearchInput {
        guard let object = value as? [String: Any],
              let pattern = object["pattern"] as? String,
              let roots = object["roots"] as? [String] ?? (object["root"] as? String).map({ [$0] }),
              let pairs = object["options"] as? [[String: String]] else {
            throw SearchControlFailure(code: "delivery", message: tr(
                "Geprüfte Suchkonfiguration konnte nicht übernommen werden.",
                "Validated search configuration could not be adopted."
            ))
        }
        let items = pairs.compactMap { pair -> URLQueryItem? in
            guard let name = pair["name"], let value = pair["value"] else { return nil }
            return URLQueryItem(name: name, value: value)
        }
        var input = ControlSearchInput(pattern: pattern, roots: roots, options: .fromQueryItems(items))
        if let bytes = object["rootBytes"] as? [String] { input.rootBytes = bytes.compactMap { Data(base64Encoded: $0) } }
        return input
    }
}

struct ControlledSearchRun {
    let id: String
    let startedAt: Double
    let input: ControlSearchInput
    init(id: String = UUID().uuidString, startedAt: Double = Date().timeIntervalSince1970, input: ControlSearchInput) {
        self.id = id; self.startedAt = startedAt; self.input = input
    }
    var state = "running"
    var warningCount = 0
    var error: String?
    var origin = "live"
}


enum ControlIdentity {
    static func object(_ identity: HitIdentity) -> [String: Any] {
        var result: [String: Any] = ["filesystemPath": identity.filesystemPath, "archiveMembers": identity.archiveMembers,
         "archiveMemberBytes": identity.archiveMemberBytes]
        if let bytes = identity.filesystemPathBytes { result["filesystemPathBytes"] = bytes.base64EncodedString() }
        return result
    }
    static func parse(_ value: Any?) throws -> HitIdentity {
        guard let object = value as? [String: Any] else {
            throw SearchControlFailure(code: "invalidRequest", message: tr("Ungültige Trefferidentität.", "Invalid hit identity."))
        }
        let data = try RustControl.execute(FavenioControlDecodeIdentity, data: SearchControlWire.encode(object))
        return try fromRust(preservedJSONObject(data))
    }
    static func fromRust(_ value: Any?) throws -> HitIdentity {
        guard let object = value as? [String: Any], let path = object["filesystemPath"] as? String,
              let members = object["archiveMembers"] as? [String],
              let bytes = object["archiveMemberBytes"] as? [String] else {
            throw SearchControlFailure(code: "delivery", message: tr(
                "Geprüfte Trefferidentität konnte nicht übernommen werden.",
                "Validated hit identity could not be adopted."
            ))
        }
        let raw = (object["filesystemPathBytes"] as? String).flatMap { Data(base64Encoded: $0) }
        return HitIdentity(filesystemPath: path, archiveMembers: members, archiveMemberBytes: bytes, filesystemPathBytes: raw)
    }
}
