import Foundation
import FavenioRust

enum MaterializationOutcome: Equatable {
    case ready(URL)
    case failed(String)
    case cancelled
}

final class MaterializationRequest {
    fileprivate let handle: OpaquePointer
    fileprivate init(_ handle: OpaquePointer) { self.handle = handle }
    func cancel() { favenio_materialization_cancel(handle) }
    func release() { favenio_materialization_release_lease(handle) }
    deinit { favenio_materialization_release(handle) }

    fileprivate var result: MaterializationOutcome? {
        guard let object = rustActionObject(favenio_materialization_poll(handle)) else { return nil }
        switch object["kind"] as? String {
        case "ready":
            return (object["path"] as? String).map { .ready(URL(fileURLWithPath: $0)) }
        case "cancelled": return .cancelled
        default: return .failed(object["error"] as? String ?? tr("Datei konnte nicht bereitgestellt werden.", "File could not be prepared."))
        }
    }
}

struct MaterializationCacheStorage {
    var allocatedBytes: Int64 = 0
    var reclaimableBytes: Int64 = 0
    var reclaimableEntries = 0
    var purgedEntries = 0
    var failedEntries = 0
    var incomplete = false

    init() {}

    init?(_ object: [String: Any]?) {
        guard let object,
              let allocated = object["allocatedBytes"] as? Int64,
              let reclaimable = object["reclaimableBytes"] as? Int64,
              let entries = object["reclaimableEntries"] as? Int,
              let purged = object["purgedEntries"] as? Int,
              let failed = object["failedEntries"] as? Int,
              let incomplete = object["incomplete"] as? Bool else { return nil }
        allocatedBytes = allocated
        reclaimableBytes = reclaimable
        reclaimableEntries = entries
        purgedEntries = purged
        failedEntries = failed
        self.incomplete = incomplete
    }
}

final class RustMaterializer {
    let handle: OpaquePointer
    init?(_ options: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: options),
              let handle = data.withUnsafeBytes({ raw -> OpaquePointer? in
                  let bytes = raw.bindMemory(to: UInt8.self)
                  return favenio_materializer_create(bytes.baseAddress, bytes.count)
              }) else { return nil }
        self.handle = handle
    }

    func cleanup() { favenio_materializer_cleanup(handle) }
    func cacheStorage(purge: Bool) -> MaterializationCacheStorage? {
        MaterializationCacheStorage(rustActionObject(favenio_materializer_cache_storage(handle, purge)))
    }
    deinit { cleanup(); favenio_materializer_release(handle) }
}

final class MaterializationManager {
    static let shared = MaterializationManager()
    static let maximumConcurrentExtractions = 4
    var interpreter = pythonPath
    var cliPath: String?
    var extraArguments: [String] = []
    var temporaryDirectory = FileManager.default.temporaryDirectory

    private let lock = NSLock()
    private var storage: RustMaterializer?
    private enum Retention { case lease, internalCopy, external }
    private typealias Delivery = (MaterializationOutcome, MaterializationRequest?) -> Void
    private var pending: [UUID: (MaterializationRequest, Delivery)] = [:]
    private var order: [UUID] = []
    private var timer: DispatchSourceTimer?
    var native: RustMaterializer? {
        lock.lock(); defer { lock.unlock() }
        if let storage { return storage }
        guard let cli = cliPath ?? findCLI() else { return nil }
        let value = RustMaterializer(["python": interpreter, "script": cli, "temporary": temporaryDirectory.path])
        storage = value
        return value
    }

    private func lookup(_ hit: Hit, at path: String? = nil) -> [String: Any]? {
        guard let manager = native else { return nil }
        return jsonlData(for: [hit]).withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            if let path {
                return path.withCString {
                    rustActionObject(favenio_materializer_lookup(manager.handle, bytes.baseAddress, bytes.count, $0))
                }
            }
            return rustActionObject(favenio_materializer_lookup(manager.handle, bytes.baseAddress, bytes.count, nil))
        }
    }
    func knownURL(for hit: Hit) -> URL? {
        (lookup(hit)?["path"] as? String).map { URL(fileURLWithPath: $0) }
    }
    func generationSnapshot(for hit: Hit, url: URL) -> (source: ContentSourceGeneration, leaf: ContentSourceGeneration)? {
        guard let object = lookup(hit, at: url.path),
              let source = ContentSourceGeneration.parse(object["source"]),
              let leaf = ContentSourceGeneration.parse(object["leaf"]) else { return nil }
        return (source, leaf)
    }
    @discardableResult
    func request(_ hit: Hit, localOnly: Bool = false, ephemeral: Bool = false,
                 completion: @escaping (MaterializationOutcome) -> Void) -> MaterializationRequest? {
        request(hit, localOnly: localOnly, retention: ephemeral ? .lease : .external) { outcome, _ in
            completion(outcome)
        }
    }

    /// Die Quelle bleibt geschützt, bis der Empfänger seine Kopie erstellt
    /// hat. Nur die Kopie am Ziel des Dateiversprechens verlässt Favenio.
    func withCopySource(_ hit: Hit, completion: @escaping (MaterializationOutcome, MaterializationRequest?) -> Void) {
        _ = request(hit, localOnly: false, retention: .internalCopy, completion: completion)
    }

    private func request(_ hit: Hit, localOnly: Bool, retention: Retention,
                         completion: @escaping Delivery) -> MaterializationRequest? {
        guard let manager = native, let cli = cliPath ?? findCLI(),
              let options = try? JSONSerialization.data(withJSONObject: [
                  "python": interpreter, "script": cli, "extra": extraArguments,
                  "localOnly": localOnly, "ephemeral": retention == .lease,
                  "internalCopy": retention == .internalCopy,
              ]) else {
            completion(.failed(tr("favenio.py oder Temp-Ordner fehlt.", "favenio.py or temporary folder is missing.")), nil)
            return nil
        }
        let rows = jsonlData(for: [hit])
        let handle = rows.withUnsafeBytes { raw in
            options.withUnsafeBytes { input in
                let bytes = raw.bindMemory(to: UInt8.self)
                let configuration = input.bindMemory(to: UInt8.self)
                return favenio_materialization_start(manager.handle, bytes.baseAddress, bytes.count,
                                                      configuration.baseAddress, configuration.count)
            }
        }
        guard let handle else {
            completion(.failed(tr("Ungültiger Treffer.", "Invalid hit.")), nil)
            return nil
        }
        let request = MaterializationRequest(handle)
        if favenio_materialization_immediate(handle), let outcome = request.result {
            let lease: MaterializationRequest?
            if case .ready = outcome, retention != .external && hit.isMember { lease = request }
            else { lease = nil }
            completion(outcome, lease)
            return lease
        }
        lock.lock()
        let id = UUID()
        pending[id] = (request, completion)
        order.append(id)
        if timer == nil {
            let source = DispatchSource.makeTimerSource(queue: searchDeliveryQueue)
            source.schedule(deadline: .now(), repeating: 0.02)
            source.setEventHandler { [self] in deliver() }
            timer = source
            source.resume()
        }
        lock.unlock()
        return request
    }
    private func deliver() {
        lock.lock()
        let candidates = order
        lock.unlock()
        for id in candidates {
            lock.lock()
            guard let (request, completion) = pending[id], let outcome = request.result else {
                lock.unlock()
                continue
            }
            pending.removeValue(forKey: id)
            lock.unlock()
            completion(outcome, request)
        }
        lock.lock()
        order.removeAll { pending[$0] == nil }
        if pending.isEmpty {
            timer?.cancel()
            timer = nil
        }
        lock.unlock()
    }
    func cacheStorage(purge: Bool, completion: @escaping (MaterializationCacheStorage?) -> Void) {
        lock.lock()
        let current = storage
        lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            let result = current == nil ? MaterializationCacheStorage() : current?.cacheStorage(purge: purge)
            searchDeliveryQueue.async { completion(result) }
        }
    }

    func cleanup() {
        lock.lock(); defer { lock.unlock() }
        for (request, _) in pending.values { request.cancel() }
        storage?.cleanup()
        storage = nil
    }
}
