import Foundation

struct DuplicateProgress: Codable {
    let type: String
    let schemaVersion: Int
    let phase: String
    let done: Int
    let total: Int
    let readBytes: Int64
    let currentID: String?
}

struct DuplicateResult: Codable {
    struct Group: Codable {
        let id: String
        let memberIDs: [String]
        let sha256: String
        let size: Int64
        let physicalFiles: Int
        let byteVerified: Bool
    }
    struct File: Codable {
        let sourceGeneration: [String: String]
        let size: Int64
        let linkKind: String
        let linkCount: Int
        let guardGeneration: [String: String]?
    }
    struct Issue: Codable { let id: String?; let reason: String; let message: String }
    let type: String
    let schemaVersion: Int
    let state: String
    let complete: Bool
    let checkedAt: String
    let scopeCount: Int
    let hashedFiles: Int
    let readBytes: Int64
    let groups: [Group]
    let files: [String: File]
    let issueCount: Int
    let issues: [Issue]

    func validate(ids: Set<String>, guarded: [String: ContentSourceGeneration] = [:]) -> Bool {
        guard ids == Set((0..<ids.count).map(String.init)),
              let data = try? JSONEncoder().encode(self), let object = preservedJSONObject(data) else { return false }
        return rustAction(["operation": "duplicateProof", "object": object, "scope": ids.count,
                           "guards": guarded.mapValues(\.json)])?["valid"] as? Bool == true
    }
}

final class DuplicateJob {
    enum Failure: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self { case .invalid(let message): return message }
        }
    }
    private let runner = RustActionRun()
    private let materializer: MaterializationManager
    init(materializer: MaterializationManager = .shared) { self.materializer = materializer }

    var activePID: Int32? { runner.isRunning ? runner.processIdentifier : nil }
    func cancel(force: Bool = false) { runner.cancel(force: force) }

    func run(hits: [Hit], localOnly: Bool, progress: @escaping (DuplicateProgress) -> Void,
             completion: @escaping (Result<DuplicateResult, Error>) -> Void) {
        guard let cli = findCLI() else {
            searchDeliveryQueue.async { completion(.failure(Failure.invalid(tr("Kern fehlt.", "Search engine is missing.")))) }
            return
        }
        runner.start(["operation": "duplicates", "python": pythonPath, "script": cli, "localOnly": localOnly],
                     hits: hits, materializer: materializer, receive: { event in
            if event["kind"] as? String == "progress" {
                if let data = try? JSONSerialization.data(withJSONObject: event),
                   let info = try? JSONDecoder().decode(DuplicateProgress.self, from: data) { progress(info) }
            } else if let value = event["result"],
                      let data = try? JSONSerialization.data(withJSONObject: value),
                      let result = try? JSONDecoder().decode(DuplicateResult.self, from: data) {
                completion(.success(result))
            } else {
                completion(.failure(Failure.invalid(event["error"] as? String ?? tr("Ungültiger Dublettenbeleg.", "Invalid duplicate proof."))))
            }
        })
    }
    deinit { runner.cancel() }
}
