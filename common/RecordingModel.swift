import Foundation
import CoreFoundation
import FavenioRust

struct SearchRecording {
    static let maximumBytes = 196_608
    static let maximumHits = 128
    let input: ControlSearchInput
    let runID: String
    let startedAt: Double
    let capturedAt: Double
    let state: String
    let warningCount: Int
    let error: String?
    let hits: [Hit]
    let selection: [HitIdentity]
    var dateResolution: Data? = nil

    var object: [String: Any] {
        guard let data = try? encoded(), let value = preservedJSONObject(data) as? [String: Any] else { return [:] }
        return value
    }

    func encoded() throws -> Data {
        var fields: [String: Any] = ["configuration": input.transportObject, "runID": runID,
            "startedAt": startedAt, "capturedAt": capturedAt, "state": state, "warningCount": warningCount,
            "selection": selection.map(ControlIdentity.object)]
        if let error { fields["error"] = error }
        if let dateResolution { fields["dateResolution"] = preservedJSONObject(dateResolution) }

        var rows = Data([0x5b])
        for (index, hit) in hits.enumerated() {
            var row = jsonlData(for: [hit])
            if row.last == 0x0a { row.removeLast() }
            guard row.count + rows.count <= Self.maximumBytes else {
                throw SearchControlFailure(code: "capacity", message: tr(
                    "Aufzeichnung überschreitet 196.608 Byte; kein stilles Abschneiden.",
                    "Recording exceeds 196,608 bytes; no silent truncation."
                ))
            }
            if index > 0 { rows.append(0x2c) }
            rows.append(row)
        }
        rows.append(0x5d)
        return try RustControl.execute(FavenioControlEncodeRecording,
                                       data: SearchControlWire.encode(fields, rawMember: "hits", data: rows))
    }

    static func decode(_ value: Any?, rawData: Data? = nil) throws -> SearchRecording {
        if let rawData {
            return try fromRust(RustControl.execute(FavenioControlDecodeRecording, data: rawData,
                                                    metadataFields: metadataFieldList()))
        }
        guard let object = value as? [String: Any] else {
            throw SearchControlFailure(code: "invalidRequest", message: tr(
                "Ungültiger oder zu großer aufgezeichneter Suchstand.",
                "Invalid or oversized recorded search state."
            ))
        }
        return try fromRust(RustControl.execute(FavenioControlDecodeRecordingObject, data: SearchControlWire.encode(object),
                                                metadataFields: metadataFieldList()))
    }

    static func decodeFile(_ data: Data) throws -> SearchRecording {
        try fromRust(RustControl.execute(FavenioControlDecodeRecordingFile, data: data,
                                         metadataFields: metadataFieldList()))
    }

    private static func fromRust(_ data: Data) throws -> SearchRecording {
        let invalid = SearchControlFailure(code: "delivery", message: tr(
            "Geprüfte Suchaufzeichnung konnte nicht übernommen werden.",
            "Validated search recording could not be adopted."
        ))
        guard let object = preservedJSONObject(data) as? [String: Any],
              let runID = object["runID"] as? String,
              let startedAt = object["startedAt"] as? Double,
              let capturedAt = object["capturedAt"] as? Double,
              let state = object["state"] as? String,
              let warningCount = object["warningCount"] as? Int,
              let hitsData = JSONByteSlices.member("hits", in: data), let rows = JSONByteSlices.items(hitsData),
              let selected = object["selection"] as? [[String: Any]] else { throw invalid }
        let input = try ControlSearchInput.fromRust(object["configuration"])
        let hits = try rows.map { row -> Hit in
            guard let hit = parseHit(row) else { throw invalid }
            return hit
        }
        let selection = try selected.map(ControlIdentity.fromRust)
        let dateResolution = (object["dateResolution"] as? [String: Any])
            .flatMap(DateRangeTransport.text).map { Data($0.utf8) }
        return SearchRecording(input: input, runID: runID, startedAt: startedAt, capturedAt: capturedAt,
            state: state, warningCount: warningCount, error: object["error"] as? String, hits: hits,
            selection: selection, dateResolution: dateResolution)
    }
}
