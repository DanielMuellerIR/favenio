import Foundation
#if os(macOS)
import AppKit
import CryptoKit
import Darwin
#else
import Glibc
#endif

protocol FastraHandoffOwner: AnyObject {
    var handoffRunID: String? { get }
    var handoffHits: [Hit] { get }
    func handoffIssue(_ text: String)
}

struct HandoffSourceState: Equatable {
    let device: UInt64
    let inode: UInt64
    let size: UInt64
    let modificationSeconds: Int64
    let modificationNanoseconds: Int64
    let changeSeconds: Int64
    let changeNanoseconds: Int64
    init(_ value: stat) {
        device = UInt64(value.st_dev); inode = UInt64(value.st_ino); size = UInt64(max(0, value.st_size))
        #if os(macOS)
        modificationSeconds = Int64(value.st_mtimespec.tv_sec); modificationNanoseconds = Int64(value.st_mtimespec.tv_nsec)
        changeSeconds = Int64(value.st_ctimespec.tv_sec); changeNanoseconds = Int64(value.st_ctimespec.tv_nsec)
        #else
        modificationSeconds = Int64(value.st_mtim.tv_sec); modificationNanoseconds = Int64(value.st_mtim.tv_nsec)
        changeSeconds = Int64(value.st_ctim.tv_sec); changeNanoseconds = Int64(value.st_ctim.tv_nsec)
        #endif
    }
    var object: [String: Any] {
        ["device": device, "inode": inode, "size": size,
         "modificationSeconds": modificationSeconds, "modificationNanoseconds": modificationNanoseconds,
         "changeSeconds": changeSeconds, "changeNanoseconds": changeNanoseconds]
    }
    static func read(_ url: URL, limit: Int?, check: () throws -> Void) throws -> (HandoffSourceState, Data?) {
        try check()
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK)
        guard descriptor >= 0 else { throw SearchControlFailure(code: "sourceUnavailable", message: tr("Quelle ist nicht lesbar.", "Source is not readable.")) }
        defer { close(descriptor) }
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size >= 0 else {
            throw SearchControlFailure(code: "sourceUnavailable", message: tr("Quelle ist keine reguläre Datei.", "Source is not a regular file."))
        }
        let state = HandoffSourceState(before)
        var data: Data?
        if let limit {
            guard state.size <= UInt64(limit) else { throw SearchControlFailure(code: "capacity", message: tr("Quelle überschreitet die zulässige Größe.", "Source exceeds the allowed size.")) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            var bytes = Data()
            while true {
                try check()
                let chunk = try handle.read(upToCount: min(262_144, limit - bytes.count + 1)) ?? Data()
                if chunk.isEmpty { break }
                bytes.append(chunk)
                guard bytes.count <= limit else { throw SearchControlFailure(code: "capacity", message: tr("Quelle überschreitet die zulässige Größe.", "Source exceeds the allowed size.")) }
            }
            data = bytes
        }
        var after = stat()
        var current = stat()
        guard fstat(descriptor, &after) == 0, stat(url.path, &current) == 0,
              state == HandoffSourceState(after), state == HandoffSourceState(current) else {
            throw SearchControlFailure(code: "stale", message: tr("Quelle wurde während der Übergabe verändert.", "Source changed during handoff."))
        }
        return (state, data)
    }
}

final class FastraHandoffController {
    static let applicationID = "de.dm0.fastra"
    weak var owner: FastraHandoffOwner?
    var send: (Data, String, TimeInterval) -> Data? = { SearchControlClient.send($0, name: $1, timeout: $2) }
    var ensureApplication: ((@escaping (Bool) -> Void) -> Void)?
    private(set) var jobs: [String: Job] = [:]
    private var order: [String] = []
    private let work = DispatchQueue(label: "Favenio.fastraHandoff", qos: .userInitiated)
    private(set) var isShuttingDown = false

    final class Job {
        let id = UUID().uuidString
        let run: ControlledSearchRun
        let hit: Hit
        let stop: RustFastra.Stop
        var state = "preparing"
        var error: SearchControlFailure?
        var receipt: [String: Any]?

        init(hit: Hit, run: ControlledSearchRun) throws {
            self.hit = hit
            self.run = run
            self.stop = try RustFastra.Stop()
        }

        var terminal: Bool { ["ready", "failed", "cancelled"].contains(state) }
        var object: [String: Any] {
            var value: [String: Any] = ["id": id, "runID": run.id, "identity": ControlIdentity.object(hit.identity), "state": state]
            if let error { value["error"] = error.object }
            if let receipt { value["fastra"] = receipt }
            return value
        }
    }

    init(owner: FastraHandoffOwner) { self.owner = owner }
    var busy: Bool { jobs.values.contains { !$0.terminal } }

    func start(hit: Hit, run: ControlledSearchRun) throws -> Job {
        precondition(Thread.isMainThread)
        guard !isShuttingDown else { throw SearchControlFailure(code: "busy", message: tr("Favenio wird beendet.", "Favenio is quitting.")) }
        guard !busy else { throw SearchControlFailure(code: "busy", message: tr("Eine Fastra-Übergabe läuft bereits.", "A Fastra handoff is already in progress.")) }
        let hitData = jsonlData(for: [hit])
        try RustFastra.validateHit(hitData)
        guard let cli = findCLI() else { throw SearchControlFailure(code: "sourceUnavailable", message: tr("Python-Kern fehlt.", "Python search engine is missing.")) }

        let job = try Job(hit: hit, run: run)
        let fields: [String: Any] = [
            "requestID": job.id, "runID": run.id, "configuration": run.input.object,
            "metadataFields": run.input.options.metadataField == nil ? [] : metadataFieldList(),
            "python": pythonPath, "script": cli, "temporaryDirectory": FileManager.default.temporaryDirectory.path,
        ]
        let data = SearchControlWire.encode(fields, rawMember: "hit", data: hitData)
        let endpoint = "\(Self.applicationID).control.v1.\(getuid())"
        let startOverride = ensureApplication
        let request = send
        let transport = RustFastra.Transport(launch: { [self] in
            launchOnMain(job, endpoint: endpoint, startOverride: startOverride)
        }, available: {
            startOverride != nil || SearchControlClient.available(endpoint)
        }, send: { data, timeout in
            request(data, endpoint, timeout)
        })

        jobs[job.id] = job; order.append(job.id)
        while order.count > 32 { jobs.removeValue(forKey: order.removeFirst()) }
        owner?.handoffIssue(tr("Fastra-Übergabe wird vorbereitet…", "Preparing Fastra handoff…"))
        searchDeliveryQueue.asyncAfter(deadline: .now() + RustFastra.lifetime) { [weak self, weak job] in
            if let self, let job, !job.terminal {
                self.finish(job, error: SearchControlFailure(code: "expired", message: tr("Übergabe hat ihre 30-Sekunden-Frist überschritten.", "Handoff exceeded its 30-second deadline.")))
            }
        }
        work.async { [self] in
            do {
                let result = try RustFastra.deliver(data, stop: job.stop, transport: transport)
                do {
                    let receipt = try result.receipt()
                    let published = searchDeliveryQueue.sync {
                        guard self.current(job) else { return false }
                        job.receipt = receipt; job.state = "ready"
                        self.owner?.handoffIssue(tr("In Fastra übernommen: eigene schreibgeschützte Inhaltskopie.", "Opened in Fastra: read-only content copy."))
                        return true
                    }
                    if !published { result.close(using: transport) }
                } catch {
                    result.close(using: transport)
                    throw error
                }
            } catch { searchDeliveryQueue.async { self.finish(job, error: error) } }
        }
        return job
    }

    private final class LaunchReply {
        let signal = DispatchSemaphore(value: 0)
        var launched = false
        func complete(_ launched: Bool) { self.launched = launched; signal.signal() }
    }

    private func launchOnMain(_ job: Job, endpoint: String,
                              startOverride: ((@escaping (Bool) -> Void) -> Void)?) -> Bool {
        let reply = LaunchReply()
        searchDeliveryQueue.async { [self] in
            guard job.stop.active, current(job) else { reply.complete(false); return }
            job.state = "opening"
            if let startOverride { startOverride(reply.complete); return }
            if SearchControlClient.available(endpoint) { reply.complete(true); return }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.applicationID),
                  Bundle(url: url)?.bundleIdentifier == Self.applicationID else { reply.complete(false); return }
            let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                reply.complete(error == nil)
            }
        }
        while job.stop.active {
            if reply.signal.wait(timeout: .now() + 0.08) == .success { return reply.launched }
        }
        return false
    }

    private func current(_ job: Job) -> Bool {
        guard !job.terminal else { return false }
        guard owner?.handoffRunID == job.run.id,
              owner?.handoffHits.contains(where: { $0.identity == job.hit.identity }) == true else {
            finish(job, error: SearchControlFailure(code: "stale", message: tr("Suchlauf oder Treffer ist nicht mehr aktuell.", "Search run or hit is no longer current.")))
            return false
        }
        return true
    }

    #if FAVENIO_SELFTEST
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    #endif

    private func finish(_ job: Job, error: Error) {
        guard !job.terminal else { return }
        let failure = error as? SearchControlFailure ?? SearchControlFailure(code: "sourceUnavailable", message: error.localizedDescription)
        job.state = failure.code == "cancelled" ? "cancelled" : "failed"; job.error = failure
        job.stop.cancel()
        owner?.handoffIssue(L10n.isGerman ? "Fastra-Übergabe: \(failure.message)" : "Fastra handoff: \(failure.message)")
    }

    func cancel(_ id: String) {
        if let job = jobs[id], !job.terminal { finish(job, error: SearchControlFailure(code: "cancelled", message: tr("Übergabe abgebrochen.", "Handoff cancelled."))) }
    }
    func cancelPending() { jobs.values.filter { !$0.terminal }.forEach { cancel($0.id) } }

    func shutdown(completion: @escaping () -> Void) {
        precondition(Thread.isMainThread)
        isShuttingDown = true; cancelPending()
        var replied = false
        let reply = DispatchWorkItem {
            guard !replied else { return }
            replied = true; completion()
        }
        work.async { searchDeliveryQueue.async(execute: reply) }
        searchDeliveryQueue.asyncAfter(deadline: .now() + 5, execute: reply)
    }
}
