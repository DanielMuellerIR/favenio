import Foundation
import FavenioRust

enum RustFastra {
    private static var invalid: SearchControlFailure {
        SearchControlFailure(code: "delivery", message: tr("Fastra-Übergabe konnte nicht verarbeitet werden.", "Fastra handoff could not be processed."))
    }

    final class Stop {
        fileprivate let handle: OpaquePointer
        init() throws {
            guard let handle = favenio_fastra_stop_new() else { throw RustFastra.invalid }
            self.handle = handle
        }
        var active: Bool { favenio_fastra_stop_active(handle) }
        func cancel() { favenio_fastra_stop_cancel(handle) }
        deinit { favenio_fastra_stop_release(handle) }
    }

    final class Transport {
        private let launch: () -> Bool
        private let available: () -> Bool
        private let send: (Data, TimeInterval) -> Data?

        init(launch: @escaping () -> Bool, available: @escaping () -> Bool,
             send: @escaping (Data, TimeInterval) -> Data?) {
            self.launch = launch
            self.available = available
            self.send = send
        }

        fileprivate func withNative<T>(_ action: (UnsafePointer<FavenioFastraTransport>) -> T) -> T {
            defer { withExtendedLifetime(self) {} }
            var callbacks = FavenioFastraTransport(context: Unmanaged.passUnretained(self).toOpaque(),
                launch: { context in
                    guard let context else { return false }
                    return Unmanaged<Transport>.fromOpaque(context).takeUnretainedValue().launch()
                }, available: { context in
                    guard let context else { return false }
                    return Unmanaged<Transport>.fromOpaque(context).takeUnretainedValue().available()
                }, send: { context, request, count, timeout, receive, target in
                    guard let context, let request, let receive else { return false }
                    let callback = Unmanaged<Transport>.fromOpaque(context).takeUnretainedValue()
                    guard let result = callback.send(Data(bytes: request, count: count), timeout) else { return false }
                    result.withUnsafeBytes { reply in
                        receive(target, reply.bindMemory(to: UInt8.self).baseAddress, reply.count)
                    }
                    return true
                })
            return withUnsafePointer(to: &callbacks, action)
        }
    }

    final class Delivery {
        private let handle: OpaquePointer
        fileprivate init(_ handle: OpaquePointer?) throws {
            guard let handle else { throw RustFastra.invalid }
            self.handle = handle
        }

        fileprivate func object() throws -> Any? {
            var count = 0
            guard let bytes = favenio_fastra_result_bytes(handle, &count) else { throw RustFastra.invalid }
            let object = preservedJSONObject(Data(bytes: bytes, count: count))
            if favenio_fastra_result_ok(handle) { return object }
            guard let error = object as? [String: String], let code = error["code"],
                  let message = error["message"] else { throw RustFastra.invalid }
            throw SearchControlFailure(code: code, message: message)
        }

        func receipt() throws -> [String: Any] {
            guard let value = try object() as? [String: Any] else { throw RustFastra.invalid }
            return value
        }

        func close(using transport: Transport) {
            transport.withNative { favenio_fastra_result_close(handle, $0) }
        }

        deinit { favenio_fastra_result_release(handle) }
    }

    static var lifetime: TimeInterval { favenio_fastra_lifetime() }

    static func validateHit(_ data: Data) throws {
        let result = try Delivery(data.withUnsafeBytes { bytes in
            favenio_fastra_validate_hit(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        })
        _ = try result.object()
    }

    static func deliver(_ data: Data, stop: Stop, transport: Transport) throws -> Delivery {
        try Delivery(transport.withNative { native in
            data.withUnsafeBytes { bytes in
                favenio_fastra_run(stop.handle, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, native)
            }
        })
    }
}
