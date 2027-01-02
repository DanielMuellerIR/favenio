import Foundation
import CoreFoundation
import FavenioRust

let maximumHandoffBytes = 8 * 1024 * 1024
let maximumHandoffLineBytes = 1024 * 1024
let maximumQuickURLBytes = 262_144

enum QuickHandoffFormat: Int, CaseIterable {
    case legacy = 1, selection = 2, roots = 3, dates = 4, finder = 5
    case local = 6, ocr = 7, pdfOCR = 8, pptxOCR = 9

    var host: String { self == .legacy ? "results" : "results-v\(rawValue)" }
    var hasHeader: Bool { self != .legacy }
    var hasRoots: Bool { rawValue >= Self.roots.rawValue }
    var hasFrozenOptions: Bool { rawValue >= Self.dates.rawValue }

    init?(host: String) {
        guard let format = Self.allCases.first(where: { $0.host == host }) else { return nil }
        self = format
    }

    static func decode(_ value: Any?) -> Self? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return allCases.first { Double($0.rawValue) == number.doubleValue }
    }

    static func forSending(_ options: SearchConfiguration, rootCount: Int, hasSelection: Bool,
                           finderSnapshots: Bool) -> Self {
        guard let version = try? RustQuickHandoff.call("forSending", [
            "options": RustConfiguration.options(options.queryItems), "rootCount": rootCount,
            "hasSelection": hasSelection, "finderSnapshots": finderSnapshots,
        ]) else { return .legacy }
        return decode(version) ?? .legacy
    }

    func optionProblem(_ options: SearchConfiguration, explicitEncoding: Bool = false) -> String? {
        do {
            return try RustQuickHandoff.call("optionProblem", [
                "version": rawValue, "options": RustConfiguration.options(options.queryItems),
                "explicitEncoding": explicitEncoding,
            ]) as? String
        } catch {
            return tr("Ungültige Quick-Übergabe.", "Invalid quick handoff.")
        }
    }

    func missingSupport(_ info: [String: Any], options: SearchConfiguration, finderSnapshots: Bool) -> String? {
        if options.fuzzyName && !SearchConfiguration.supportsOCRCapability(info["FavenioFuzzyNameSchemaVersion"]) {
            return tr("Ähnliche Namen", "Similar names")
        }
        let versions = info.compactMapValues { $0 as? NSNumber }
        do {
            return try RustQuickHandoff.call("missingSupport", [
                "version": rawValue, "options": RustConfiguration.options(options.queryItems),
                "versions": versions, "finderSnapshots": finderSnapshots,
            ]) as? String
        } catch {
            return L10n.isGerman ? "Übergabeformat \(rawValue)" : "Handoff format \(rawValue)"
        }
    }
}

func quickHandoffInputProblem(query: String, root: String) -> String? {
    do {
        return try RustQuickHandoff.call("inputProblem", ["query": query, "root": root]) as? String
    } catch {
        return tr("Ungültige Quick-Übergabe.", "Invalid quick handoff.")
    }
}

/// Höchstens zwanzig ausgewählte Treffer rücken vor. Der Rest wird aus
/// demselben Trefferstand gelesen, bis der Writer sein Bytelimit erreicht.
struct QuickHandoffSeed: Sequence {
    private let source: [Hit]
    private let prioritized: [Hit]
    let selection: Set<HitIdentity>
    let finderSnapshots: Bool

    init(_ source: [Hit], selection: Set<HitIdentity>) {
        self.source = source
        let limit = Swift.min(20, selection.count)
        var prioritized: [Hit] = []
        var finderSnapshots = false
        for hit in source {
            if prioritized.count < limit, selection.contains(hit.identity) { prioritized.append(hit) }
            finderSnapshots = finderSnapshots || hit.finderMetadata != nil
            if prioritized.count == limit && finderSnapshots { break }
        }
        self.prioritized = prioritized
        self.selection = Set(prioritized.map(\.identity))
        self.finderSnapshots = finderSnapshots
    }

    func makeIterator() -> AnyIterator<Hit> {
        var first = prioritized.makeIterator()
        var rest = source.makeIterator()
        return AnyIterator {
            if let hit = first.next() { return hit }
            while let hit = rest.next() {
                if selection.isEmpty || !selection.contains(hit.identity) { return hit }
            }
            return nil
        }
    }
}

func writeQuickHandoff(_ hits: some Sequence<Hit>, selection: Set<HitIdentity> = [], version: Int = 1, roots: [String]? = nil,
                       configuration: SearchConfiguration? = nil, dateResolution: Data? = nil,
                       continuingSearch: Bool = false) throws -> URL {
    let payload = QuickHandoffPayload(selection: selection, version: version, roots: roots,
                                      configuration: configuration, dateResolution: dateResolution)
    var request = try payload.wire()
    request["temporary"] = RustQuickHandoff.temporaryPath
    request["continuing"] = continuingSearch
    let input = try JSONSerialization.data(withJSONObject: request)
    var error: UInt8 = 0
    var writer = input.withUnsafeBytes { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        return favenio_quick_writer_create(bytes.baseAddress, bytes.count, &error)
    }
    guard writer != nil else { throw RustQuickHandoff.failure(error) }
    defer { favenio_quick_writer_release(writer) }
    for hit in hits {
        let row = jsonlData(for: [hit])
        let status = row.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return favenio_quick_writer_push(writer, bytes.baseAddress, bytes.count)
        }
        if status == 1 { break }
        if status > 1 { throw RustQuickHandoff.failure(status) }
    }
    let response = favenio_quick_writer_finish(writer)
    writer = nil
    guard let path = try RustQuickHandoff.decode(response) as? String else { throw CocoaError(.fileWriteUnknown) }
    return URL(fileURLWithPath: path)
}

func validatedQuickHandoff(_ candidate: URL) -> URL? {
    guard candidate.isFileURL else { return nil }
    let url = candidate.standardizedFileURL
    let request = ["path": url.path, "temporary": RustQuickHandoff.temporaryPath]
    guard (try? RustQuickHandoff.call("validate", request) as? Bool) == true else { return nil }
    return url
}

struct QuickHandoffPayload {
    var hits: [Hit] = []
    var selection: Set<HitIdentity> = []
    var version = 1
    var roots: [String]?
    var configuration: SearchConfiguration?
    var dateResolution: Data?

    func bound(to paths: [String]) -> QuickHandoffPayload? {
        guard var request = try? wire() else { return nil }
        request["targetRoots"] = paths
        request["hits"] = hits.map { hit -> [String: Any] in
            let identity = hit.identity
            var object: [String: Any] = ["filesystemPath": identity.filesystemPath, "archiveMembers": identity.archiveMembers,
                                         "archiveMemberBytes": identity.archiveMemberBytes]
            if let bytes = identity.filesystemPathBytes {
                object["filesystemPathBytes"] = bytes.base64EncodedString()
            }
            var proof: [String: Any] = ["identity": object, "finder": hit.finderMetadata != nil]
            if let root = hit.searchRootBytes { proof["rootBytes"] = root.base64EncodedString() }
            if let encoding = hit.contentEncoding { proof["encoding"] = encoding }
            return proof
        }
        guard let value = try? RustQuickHandoff.call("bind", request) as? [String: Any],
              let indices = value["indices"] as? [Int], indices.allSatisfy({ hits.indices.contains($0) })
        else { return nil }
        let defaultRoot = (value["defaultRoot"] as? String).map { Data($0.utf8) }
        var result = self
        result.roots = paths
        result.hits = indices.map { index in
            var hit = hits[index]
            if hit.searchRootBytes == nil { hit.searchRootBytes = defaultRoot }
            return hit
        }
        return result
    }

    fileprivate func wire() throws -> [String: Any] {
        var request: [String: Any] = ["version": version, "selection": selection.map { identity in
            ["filesystemPath": identity.filesystemPath, "archiveMembers": identity.archiveMembers,
             "archiveMemberBytes": identity.archiveMemberBytes] as [String: Any]
        }]
        if let roots { request["roots"] = roots }
        if let configuration { request["options"] = RustConfiguration.options(configuration.queryItems) }
        if let dateResolution {
            guard !DateRangeTransport.hasDuplicateKeys(dateResolution),
                  let proof = preservedJSONObject(dateResolution) else { throw CocoaError(.fileWriteUnknown) }
            request["dateResolution"] = proof
        }
        return request
    }

    fileprivate static func decode(_ value: Any) -> Self? {
        guard let object = value as? [String: Any], let version = object["version"] as? Int,
              let rows = object["hits"] as? [String], let chosen = object["selection"] as? [[String: Any]] else { return nil }
        let hits = rows.compactMap { parseHit(Data($0.utf8)) }
        let selection = chosen.compactMap { row -> HitIdentity? in
            guard let path = row["filesystemPath"] as? String, let members = row["archiveMembers"] as? [String],
                  let bytes = row["archiveMemberBytes"] as? [String] else { return nil }
            return HitIdentity(filesystemPath: path, archiveMembers: members, archiveMemberBytes: bytes)
        }
        guard hits.count == rows.count, selection.count == chosen.count else { return nil }
        var payload = Self(hits: hits, selection: Set(selection), version: version, roots: object["roots"] as? [String])
        if let options = object["options"] {
            guard let items = try? RustConfiguration.queryItems(options) else { return nil }
            payload.configuration = SearchConfiguration.fromQueryItems(items)
        }
        if let proof = object["dateResolution"] {
            guard let bytes = DateRangeTransport.resolution(proof) else { return nil }
            payload.dateResolution = bytes
        }
        return payload
    }
}

func consumeQuickHandoff(_ candidate: URL) -> [Hit]? {
    consumeQuickHandoffPayload(candidate)?.hits
}

func consumeQuickHandoffPayload(_ candidate: URL) -> QuickHandoffPayload? {
    guard candidate.isFileURL, let value = try? RustQuickHandoff.call("consume", [
        "temporary": RustQuickHandoff.temporaryPath, "path": candidate.standardizedFileURL.path,
    ]) else { return nil }
    return QuickHandoffPayload.decode(value)
}

private enum RustQuickHandoff {
    static var temporaryPath: String { FileManager.default.temporaryDirectory.path }

    static func failure(_ error: UInt8) -> CocoaError {
        CocoaError(error == 3 ? .fileWriteOutOfSpace : .fileWriteUnknown)
    }

    static func call(_ operation: String, _ fields: [String: Any]) throws -> Any {
        var request = fields
        request["operation"] = operation
        let input = try JSONSerialization.data(withJSONObject: request)
        let response = input.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return favenio_quick_call(bytes.baseAddress, bytes.count)
        }
        return try decode(response)
    }

    static func decode(_ response: OpaquePointer?) throws -> Any {
        guard let response else { throw CocoaError(.fileWriteUnknown) }
        defer { favenio_quick_response_release(response) }
        var count = 0
        guard let bytes = favenio_quick_response_bytes(response, &count),
              let envelope = preservedJSONObject(Data(bytes: bytes, count: count)) as? [String: Any]
        else { throw CocoaError(.fileWriteUnknown) }
        if let error = envelope["error"] as? UInt8 { throw failure(error) }
        guard let value = envelope["value"] else { throw CocoaError(.fileWriteUnknown) }
        return value
    }
}
