import Foundation
import FavenioRust

enum RustControl {
    static func execute(_ operation: FavenioControlOperation, data: Data = Data(), metadataFields: [String] = []) throws -> Data {
        let fields = try JSONEncoder().encode(metadataFields)
        let reply = data.withUnsafeBytes { input in
            fields.withUnsafeBytes { catalog in
                favenio_control_execute(operation, input.bindMemory(to: UInt8.self).baseAddress, input.count,
                                        catalog.bindMemory(to: UInt8.self).baseAddress, catalog.count)
            }
        }
        let invalid = SearchControlFailure(code: "delivery", message: tr("Steuerungsantwort konnte nicht verarbeitet werden.", "Control response could not be processed."))
        guard let reply else { throw invalid }
        defer { favenio_control_response_release(reply) }
        var count = 0
        guard let bytes = favenio_control_response_bytes(reply, &count) else { throw invalid }
        let result = Data(bytes: bytes, count: count)
        if favenio_control_response_ok(reply) { return result }
        guard let response = jsonObject(result) as? [String: String],
              let code = response["code"], let message = response["message"] else { throw invalid }
        throw SearchControlFailure(code: code, message: message)
    }

    static func jsonObject(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data)
    }
}
