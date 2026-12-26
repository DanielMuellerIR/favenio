import Foundation
import Darwin
import FavenioRust

final class SearchRunner {
    static let batchHitLimit = 256
    static let batchByteLimit = 1024 * 1024
    static let recordByteLimit = batchByteLimit
    static let outstandingLimit = 2

    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var cancelled = false
    private var started = false
    private var finalPeaks = (packets: 0, bytes: 0)
    var standardInput: Pipe?

    var transportPeaks: (packets: Int, bytes: Int) {
        lock.lock(); defer { lock.unlock() }
        guard let handle else { return finalPeaks }
        return (favenio_search_peak_packets(handle), favenio_search_peak_bytes(handle))
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    var processIdentifier: pid_t {
        lock.lock(); defer { lock.unlock() }
        return pid_t(favenio_search_pid(handle))
    }

    var isRunning: Bool { processIdentifier != 0 }

    func cancel(force: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if force { favenio_search_force_cancel(handle) } else { favenio_search_cancel(handle) }
    }

    static func stopForTermination() {
        favenio_search_shutdown()
    }

    private var isComplete: Bool {
        lock.lock(); defer { lock.unlock() }
        return favenio_search_is_complete(handle) != 0
    }

    func stopForTermination(deadline: TimeInterval) {
        cancel()
        while !isComplete && ProcessInfo.processInfo.systemUptime < deadline - 0.04 {
            Thread.sleep(forTimeInterval: 0.005)
        }
        if !isComplete { cancel(force: true) }
        while !isComplete && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    func start(arguments: [String], executable: String = pythonPath,
               onBatch: @escaping ([Hit], String?) -> Void,
               onReport: @escaping (SearchReportSnapshot) -> Void = { _ in },
               onDateResolution: @escaping (Data) -> Void = { _ in },
               completion: @escaping (SearchExit) -> Void) {
        lock.lock()
        precondition(!started)
        started = true
        let alreadyCancelled = cancelled
        let input = standardInput?.fileHandleForReading.fileDescriptor ?? -1
        if !alreadyCancelled, let encoded = try? JSONEncoder().encode(arguments) {
            handle = executable.withCString { path in
                encoded.withUnsafeBytes { raw in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    return favenio_search_start(path, bytes.baseAddress, bytes.count, input)
                }
            }
        }
        let run = handle
        lock.unlock()
        guard let run else {
            let exit = alreadyCancelled
                ? SearchExit(status: SIGTERM, reason: .uncaughtSignal)
                : SearchExit(status: 2, reason: .exit, errorMessage: tr("Suchprozess konnte nicht gestartet werden.", "Search process could not be started."))
            searchDeliveryQueue.async { completion(exit) }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let exit = drain(run, onBatch: onBatch, onReport: onReport, onDateResolution: onDateResolution)
            lock.lock()
            finalPeaks = (favenio_search_peak_packets(run), favenio_search_peak_bytes(run))
            handle = nil
            favenio_search_release(run)
            lock.unlock()
            searchDeliveryQueue.async { completion(exit) }
        }
    }

    private func drain(_ run: OpaquePointer, onBatch: ([Hit], String?) -> Void,
                       onReport: (SearchReportSnapshot) -> Void, onDateResolution: (Data) -> Void) -> SearchExit {
        while let event = favenio_search_next(run) {
            defer { favenio_event_release(event) }
            var count = 0
            guard let bytes = favenio_event_info(event, &count),
                  let info = try? JSONSerialization.jsonObject(with: Data(bytes: bytes, count: count)) as? [String: Any]
            else { break }
            var index = 0
            func takeRecord() -> Data? {
                defer { index += 1 }
                guard let record = favenio_event_record(event, index, &count) else { return nil }
                return Data(bytes: record, count: count)
            }
            let report = info["hasReport"] as? Bool == true
                ? takeRecord().flatMap { preservedJSONObject($0) as? [String: Any] }.map(SearchReportSnapshot.init)
                : nil
            if info["kind"] as? String == "finish" {
                return SearchExit(
                    status: info["status"] as? Int32 ?? 2,
                    reason: info["signalled"] as? Bool == true ? .uncaughtSignal : .exit,
                    errorMessage: info["error"] as? String,
                    warningCount: info["warnings"] as? Int ?? 0,
                    report: report
                )
            }
            let resolution = info["hasDates"] as? Bool == true
                ? takeRecord().flatMap { preservedJSONObject($0) }.flatMap { DateRangeTransport.text($0) }.map { Data($0.utf8) }
                : nil
            var hits: [Hit] = []
            while index < favenio_event_record_count(event) {
                if let hit = autoreleasepool(invoking: { takeRecord().flatMap(decodeValidatedRustHit) }) { hits.append(hit) }
            }
            let progress = info["progress"] as? String
            searchDeliveryQueue.sync {
                guard !isCancelled else { return }
                if let report { onReport(report) }
                if let resolution { onDateResolution(resolution) }
                onBatch(hits, progress)
            }
        }
        return SearchExit(status: 2, reason: .exit, errorMessage: tr("Keine Abschlussmeldung vom Suchprozess.", "No completion message from search process."))
    }
}
