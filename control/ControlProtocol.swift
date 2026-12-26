import Foundation
import CoreFoundation
import FavenioRust
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct SearchControlFailure: Error {
    let code: String
    let message: String
    var object: [String: Any] { ["code": code, "message": message] }
}

enum SearchControlWire {
    static let maximumRequestBytes = 262_144
    static let maximumReplyBytes = 1_048_576
    static let maximumPage = 128
    static let capabilities: [String: Any] = {
        guard let data = try? RustControl.execute(FavenioControlCapabilities),
              let object = RustControl.jsonObject(data) as? [String: Any] else {
            preconditionFailure(tr("Steuerungsfähigkeiten konnten nicht geladen werden.", "Failed to load control capabilities."))
        }
        return object
    }()
    static func endpoint(_ identifier: String) -> String {
        "\(identifier).search-control.\(getuid()).v1"
    }
    private static let encodingFailure = Data(
        (L10n.isGerman
            ? #"{"protocolVersion":1,"error":{"code":"delivery","message":"Antwort konnte nicht kodiert werden."}}"#
            : #"{"protocolVersion":1,"error":{"code":"delivery","message":"Response could not be encoded."}}"#
        ).utf8
    )
    static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? encodingFailure
    }
    static func encode(_ object: [String: Any], rawMember key: String, data: Data) -> Data {
        guard var result = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let keyData = try? JSONSerialization.data(withJSONObject: key, options: [.fragmentsAllowed]) else {
            return encodingFailure
        }
        result.removeLast()
        if !object.isEmpty { result.append(0x2c) }
        result.append(keyData)
        result.append(0x3a)
        result.append(data)
        result.append(0x7d)
        return result
    }
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue >= 0,
              number.doubleValue < Double(Int.max), number.doubleValue.rounded() == number.doubleValue else { return nil }
        return number.intValue
    }
    static func decode(_ data: Data, parse: (Data) -> Any? = { try? JSONSerialization.jsonObject(with: $0) }) throws -> [String: Any] {
        let validated = try RustControl.execute(FavenioControlValidateRequest, data: data)
        guard let object = parse(validated) as? [String: Any] else {
            throw SearchControlFailure(code: "invalidRequest", message: tr("Ungültiger Steuerungsauftrag.", "Invalid control request."))
        }
        return object
    }
}

#if os(macOS)
final class SearchControlServer {
    private var port: CFMessagePort?
    private let handler: (Data) -> Data
    private let queue = DispatchQueue(label: "Favenio.searchControl.transport")
    init(name: String, handler: @escaping (Data) -> Data) {
        self.handler = handler
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        var shouldFree = DarwinBoolean(false)
        port = CFMessagePortCreateLocal(nil, name as CFString, { _, _, data, info in
            guard let data, let info, CFDataGetLength(data) <= SearchControlWire.maximumRequestBytes else { return nil }
            let server = Unmanaged<SearchControlServer>.fromOpaque(info).takeUnretainedValue()
            return Unmanaged.passRetained(server.handler(data as Data) as CFData)
        }, &context, &shouldFree)
        // Ein Port im eigenen Prozess kann zu einem anderen Controller gehören.
        if shouldFree.boolValue { port = nil }
        if let port { CFMessagePortSetDispatchQueue(port, queue) }
    }
    var isListening: Bool { port != nil }
    deinit { if let port { CFMessagePortInvalidate(port) } }
}

enum SearchControlClient {
    static func available(_ name: String) -> Bool { CFMessagePortCreateRemote(nil, name as CFString) != nil }
    static func send(_ data: Data, name: String, timeout: TimeInterval) -> Data? {
        guard timeout > 0, data.count <= SearchControlWire.maximumRequestBytes,
              let port = CFMessagePortCreateRemote(nil, name as CFString) else { return nil }
        var response: Unmanaged<CFData>?
        let result = CFMessagePortSendRequest(port, 1, data as CFData, min(timeout, 0.25), timeout,
                                             CFRunLoopMode.defaultMode.rawValue, &response)
        guard result == kCFMessagePortSuccess, let response else { return nil }
        let bytes = response.takeRetainedValue() as Data
        return bytes.count <= SearchControlWire.maximumReplyBytes ? bytes : nil
    }
}

#endif
