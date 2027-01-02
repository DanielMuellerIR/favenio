import Foundation
import FavenioRust

private struct ValidatedHit: Decodable {
    let type: String
    let path: String
    let isDirectory: Bool
    let filesystemPath: String
    let filesystemPathBytes: Data?
    let archiveMembers: [String]
    let archiveMemberBytes: [String]?
    let searchRoot: String?
    let searchRootPathBytes: Data?
    let line: Int?
    let size: Int?
    let field: String?
    let value: String?
    let width: Int?
    let height: Int?
    let modified: Double?
    let created: Double?
    let contentEncoding: String?

    struct Marker: Decodable {
        init(from decoder: Decoder) throws {}
    }

    let terms: Marker?
    let criteriaEvidence: Marker?
    let documentPosition: Marker?
    let documentSourceGeneration: Marker?
    let contentPreview: Marker?
    let finderMetadata: Marker?

    var hasEvidence: Bool {
        terms != nil || criteriaEvidence != nil || documentPosition != nil
            || documentSourceGeneration != nil || contentPreview != nil || finderMetadata != nil
    }
}

private struct ValidatedRecord: Decodable {
    let hit: ValidatedHit
    let wrapped: Bool

    private enum Keys: String, CodingKey { case hit }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        wrapped = fields.contains(.hit)
        hit = try wrapped ? fields.decode(ValidatedHit.self, forKey: .hit) : ValidatedHit(from: decoder)
    }
}

func decodeValidatedRustHit(_ data: Data) -> Hit? {
    guard let record = try? JSONDecoder().decode(ValidatedRecord.self, from: data) else { return nil }
    let wire = record.hit
    var hit = Hit(path: wire.path, kind: wire.type, line: wire.line, size: wire.size,
                  filesystemPath: wire.filesystemPath, archiveMembers: wire.archiveMembers,
                  archiveMemberBytes: wire.archiveMemberBytes ?? [], isDirectory: wire.isDirectory,
                  field: wire.field, value: wire.value, width: wire.width, height: wire.height,
                  modified: wire.modified, created: wire.created,
                  contentEncoding: wire.contentEncoding,
                  searchRootBytes: wire.searchRootPathBytes ?? wire.searchRoot.map { Data($0.utf8) },
                  filesystemPathBytes: wire.filesystemPathBytes)
    guard wire.hasEvidence else { return hit }
    let body = record.wrapped ? JSONByteSlices.member("hit", in: data) : data
    guard let body, let evidence = preservedJSONObject(body) as? [String: Any] else { return nil }
    hit.terms = (evidence["terms"] as? [Any])?.compactMap(TermEvidence.parse) ?? []
    hit.criteriaEvidence = (evidence["criteriaEvidence"] as? [Any])?.compactMap(CriterionEvidence.parse) ?? []
    if let generation = ContentSourceGeneration.fromValidated(evidence["documentSourceGeneration"]) {
        hit.documentEvidence = DocumentEvidence(position: DocumentPosition.fromValidated(evidence["documentPosition"]),
                                                generation: generation)
    }
    hit.contentPreview = ContentPreview.fromValidated(evidence["contentPreview"])
    if wire.finderMetadata != nil {
        guard let snapshot = JSONByteSlices.member("finderMetadata", in: body),
              let finder = FinderMetadataSnapshot.fromValidated(snapshot)
        else { return nil }
        hit.finderMetadata = finder
    }
    return hit
}

enum RustHits {
    static func decode(_ line: Data) -> SearchLine? {
        var output = FavenioHitsBuffer()
        let kind = withBytes(line) { favenio_hit_decode($0.data, $0.count, &output) }
        let value = take(output)
        switch kind {
        case 1: return decodeValidatedRustHit(value).map(SearchLine.hit)
        case 2: return .progress(String(decoding: value, as: UTF8.self))
        case 3: return SearchReportSnapshot.parse(value).map(SearchLine.report) ?? .invalidReport
        case 4: return .invalidReport
        case 5: return .dateResolution(value)
        case 6: return .invalidDateResolution
        default: return nil
        }
    }

    private static func take(_ buffer: FavenioHitsBuffer) -> Data {
        guard let bytes = buffer.data else { return Data() }
        return Data(bytesNoCopy: bytes, count: buffer.count, deallocator: .custom { address, count in
            favenio_hits_buffer_free(FavenioHitsBuffer(data: address.assumingMemoryBound(to: UInt8.self), count: count))
        })
    }

    private static func withBytes<Result>(_ value: Data, _ use: (FavenioHitSlice) -> Result) -> Result {
        value.withUnsafeBytes { raw in
            use(FavenioHitSlice(data: raw.bindMemory(to: UInt8.self).baseAddress, count: raw.count))
        }
    }

    private static func withText<Result>(_ value: String, _ use: (FavenioHitSlice) -> Result) -> Result {
        var value = value
        return value.withUTF8 { use(FavenioHitSlice(data: $0.baseAddress, count: $0.count)) }
    }

    private enum WirePurpose {
        case paths, csv, jsonl
    }

    private static func inputs(_ hits: some Sequence<Hit>, purpose: WirePurpose) -> Data? {
        var result = Data()
        result.append(91)
        for hit in hits {
            let succeeded = autoreleasepool {
                var row: [String: Any] = ["type": hit.kind, "path": hit.path,
                    "isDirectory": hit.isDirectory, "filesystemPath": hit.filesystemPath,
                    "archiveMembers": hit.archiveMembers]
                if let raw = hit.filesystemPathBytes { row["filesystemPathBytes"] = raw.base64EncodedString() }
                if !hit.archiveMemberBytes.isEmpty { row["archiveMemberBytes"] = hit.archiveMemberBytes }
                if purpose != .paths, let root = hit.searchRoot {
                    row["searchRoot"] = root
                    if let raw = hit.searchRootBytes { row["searchRootPathBytes"] = raw.base64EncodedString() }
                }
                if purpose == .csv || purpose == .jsonl {
                    row["line"] = hit.line
                    row["size"] = hit.size
                    row["field"] = hit.field
                    row["value"] = hit.value
                    row["width"] = hit.width
                    row["height"] = hit.height
                    row["modified"] = hit.modified
                    row["created"] = hit.created
                    row["contentEncoding"] = hit.contentEncoding
                    row["documentPosition"] = hit.documentPosition?.json
                    row["documentSourceGeneration"] = hit.documentSourceGeneration?.json
                }
                if purpose == .jsonl {
                    row["contentPreview"] = hit.contentPreview?.json
                    if !hit.terms.isEmpty { row["terms"] = hit.terms.map(\.json) }
                    if !hit.criteriaEvidence.isEmpty { row["criteriaEvidence"] = hit.criteriaEvidence.map(\.json) }
                }
                guard var bytes = try? JSONSerialization.data(withJSONObject: row, options: .withoutEscapingSlashes)
                else { return false }
                if purpose == .csv || purpose == .jsonl, let snapshot = hit.finderMetadata {
                    // Finder-Snapshots behalten ihre ursprünglichen JSON-Bytes.
                    bytes.removeLast()
                    bytes.append(Data(",\"finderMetadata\":".utf8))
                    bytes.append(snapshot.json)
                    bytes.append(125)
                }
                if result.count > 1 { result.append(44) }
                result.append(bytes)
                return true
            }
            if !succeeded { return nil }
        }
        result.append(93)
        return result
    }

    private struct Group: Decodable {
        let key: Data
        let title: String
        let indices: [Int]
    }

    static func groups(for hits: [Hit], mode: ResultGroupingMode, root: String) -> [ResultGroup] {
        guard !hits.isEmpty else { return [] }
        let identifier: UInt8
        switch mode {
        case .none: return []
        case .folder: identifier = 1
        case .fileExtension: identifier = 2
        case .archive: identifier = 3
        }
        var bytes = Data()
        var inputs: [FavenioHitGroupInput] = []
        inputs.reserveCapacity(hits.count)
        var members: [FavenioHitGroupMember] = []
        func span(_ data: some Sequence<UInt8>) -> FavenioHitSpan {
            let offset = bytes.count
            bytes.append(contentsOf: data)
            return FavenioHitSpan(offset: offset, count: bytes.count - offset)
        }
        for hit in hits {
            let path = span(hit.filesystemPath.utf8)
            let raw = hit.filesystemPathBytes.map { span($0) }
            let memberStart = members.count
            for (index, display) in hit.archiveMembers.enumerated() {
                let text = span(display.utf8)
                let encoded = index < hit.archiveMemberBytes.count ? span(hit.archiveMemberBytes[index].utf8) : nil
                members.append(FavenioHitGroupMember(display: text, encoded: encoded ?? FavenioHitSpan(),
                                                     has_encoded: encoded != nil))
            }
            inputs.append(FavenioHitGroupInput(filesystem_path: path,
                filesystem_bytes: raw ?? FavenioHitSpan(), member_start: memberStart,
                member_count: hit.archiveMembers.count, has_filesystem_bytes: raw != nil,
                is_directory: hit.isDirectory, has_search_root: hit.searchRootBytes != nil))
        }
        let output = withBytes(bytes) { bytes in
            inputs.withUnsafeBufferPointer { inputs in
                members.withUnsafeBufferPointer { members in
                    withText(root) { root in
                        take(favenio_hits_groups(bytes, inputs.baseAddress, inputs.count,
                                                 members.baseAddress, members.count, root, identifier))
                    }
                }
            }
        }
        guard let groups = try? JSONDecoder().decode([Group].self, from: output) else { return [] }
        return groups.compactMap { group in
            guard let components = try? JSONDecoder().decode([Data].self, from: group.key) else { return nil }
            return ResultGroup(key: ResultGroupKey(components: components), title: group.title, hitIndices: group.indices)
        }
    }

    static func transportSize(_ hits: [Hit]) -> Int? {
        autoreleasepool { inputs(hits, purpose: .jsonl)?.count }
    }

    static func export(_ hits: some Sequence<Hit>, format: HitExportFormat,
                       csvBatch: (portable: Bool, header: Bool)? = nil) throws -> Data {
        let identifier: UInt8
        let purpose: WirePurpose
        switch format {
        case .paths: identifier = 0; purpose = .paths
        case .pathsNUL: identifier = 1; purpose = .paths
        case .jsonl: identifier = 2; purpose = .jsonl
        case .csv: identifier = 3; purpose = .csv
        }
        guard let input = inputs(hits, purpose: purpose) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        var output = FavenioHitsBuffer(data: nil, count: 0)
        let succeeded = withBytes(input) { bytes in
            if let csvBatch {
                return favenio_hits_export_csv_batch(bytes, csvBatch.portable, csvBatch.header, &output)
            }
            return favenio_hits_export(bytes, identifier, &output)
        }
        guard succeeded else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return take(output)
    }

    static func csvField(_ value: String) -> String {
        withText(value) { String(decoding: take(favenio_hit_csv_field($0)), as: UTF8.self) }
    }

    static func precedes(_ left: Hit, _ right: Hit, key: String, ascending: Bool) -> Bool {
        let leftFields = SortFields(left, key: key)
        let rightFields = SortFields(right, key: key)
        return leftFields.withRaw { left in
            rightFields.withRaw { right in favenio_hit_compare(left, right, leftFields.primaryKind, ascending) < 0 }
        }
    }

    private struct SortFields {
        let primaryKind: UInt8
        var primary = ""
        let path: String
        let kind: String
        let line: Int64
        var number: Int64 = -1
        var seconds: Double = -.infinity

        init(_ hit: Hit, key: String) {
            path = hit.path
            kind = hit.kind
            line = Int64(hit.line ?? -1)
            switch key {
            case "size":
                primaryKind = 1
                number = Int64(hit.size ?? -1)
            case "line":
                primaryKind = 1
                number = line
            case "dims":
                primaryKind = 1
                number = Int64(hit.pixelArea ?? -1)
            case "modified":
                primaryKind = 2
                seconds = hit.modified ?? -.infinity
            case "created":
                primaryKind = 2
                seconds = hit.created ?? -.infinity
            default:
                primaryKind = 0
                switch key {
                case "type": primary = hit.typeDescription
                case "path": primary = path
                case "metadataField": primary = hit.metadataFieldText
                case "metadataValue": primary = hit.metadataValueText
                case "finderTags": primary = hit.finderMetadata?.tagsText ?? ""
                case "finderComment": primary = hit.finderMetadata?.commentText ?? ""
                default: primary = hit.displayName
                }
            }
        }

        func withRaw<Result>(_ use: (FavenioHitSortFields) -> Result) -> Result {
            withText(primary) { primary in
                withText(path) { path in
                    withText(kind) { kind in
                        use(FavenioHitSortFields(primary: primary, path: path, kind: kind,
                                                 line: line, number: number, seconds: seconds))
                    }
                }
            }
        }
    }
}

func rustExportData(for hits: [Hit], format: HitExportFormat) throws -> Data {
    try RustHits.export(hits, format: format)
}
