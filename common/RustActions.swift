import Darwin
import Foundation
import FavenioRust

func rustActionObject(_ reply: OpaquePointer?) -> [String: Any]? {
    guard let reply else { return nil }
    defer { favenio_action_release(reply) }
    var count = 0
    guard let pointer = favenio_action_bytes(reply, &count) else { return nil }
    return preservedJSONObject(Data(bytes: pointer, count: count)) as? [String: Any]
}

func rustAction(_ object: [String: Any]) -> [String: Any]? {
    guard let bytes = try? JSONSerialization.data(withJSONObject: object) else { return nil }
    return bytes.withUnsafeBytes {
        let data = $0.bindMemory(to: UInt8.self)
        return rustActionObject(favenio_action_call(data.baseAddress, data.count))
    }
}

final class RustActionRun: @unchecked Sendable {
    private let lock = NSLock()
    private var task: OpaquePointer?
    private var stopped = false
    var processIdentifier: pid_t {
        lock.lock(); defer { lock.unlock() }
        return pid_t(favenio_action_pid(task))
    }
    var isRunning: Bool { processIdentifier != 0 }
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    func cancel(force: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        if force { favenio_action_force_cancel(task) } else { favenio_action_cancel(task) }
    }

    func stopForTermination(deadline: TimeInterval) {
        cancel()
        while isRunning && ProcessInfo.processInfo.systemUptime < deadline - 0.04 {
            Thread.sleep(forTimeInterval: 0.005)
        }
        if isRunning { cancel(force: true) }
        while isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    func start(_ options: [String: Any], hits: [Hit], materializer: MaterializationManager? = nil,
               receive: @escaping ([String: Any]) -> Void,
               finished: @escaping () -> Void = {}) {
        let owner = materializer?.native
        DispatchQueue.global(qos: .userInitiated).async { [self, owner] in
            defer { searchDeliveryQueue.async { finished() } }
            guard !isCancelled, let configuration = try? JSONSerialization.data(withJSONObject: options) else { return }
            let rows = jsonlData(for: hits)
            lock.lock()
            if !stopped {
                task = configuration.withUnsafeBytes { rawOptions in
                    rows.withUnsafeBytes { rawRows in
                        let options = rawOptions.bindMemory(to: UInt8.self)
                        let data = rawRows.bindMemory(to: UInt8.self)
                        return favenio_action_start(options.baseAddress, options.count, data.baseAddress, data.count, owner?.handle)
                    }
                }
            }
            let started = task
            lock.unlock()
            guard let started else {
                searchDeliveryQueue.async {
                    if !self.isCancelled { receive(["kind": "error", "error": tr("Auftrag konnte nicht gestartet werden.", "Task could not be started.")]) }
                }
                return
            }
            while let message = rustActionObject(favenio_action_next(started)) {
                searchDeliveryQueue.async {
                    if !self.isCancelled { receive(message) }
                }
            }
            lock.lock()
            task = nil
            favenio_action_task_release(started)
            lock.unlock()
        }
    }
}
