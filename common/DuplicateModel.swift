import Darwin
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

enum DuplicateGroupOrder: CaseIterable {
    case checked, size, paths, logicalBytes

    var title: String {
        switch self {
        case .checked: return tr("Prüfreihenfolge", "Check Order")
        case .size: return tr("Größte Dateien zuerst", "Largest Files First")
        case .paths: return tr("Meiste Pfade zuerst", "Most Paths First")
        case .logicalBytes: return tr("Größtes logisches Potenzial zuerst", "Highest Logical Potential First")
        }
    }

    func ordered(_ groups: [EvaluatedDuplicateGroup]) -> [EvaluatedDuplicateGroup] {
        let rank: (EvaluatedDuplicateGroup) -> Int64
        switch self {
        case .checked: return groups
        case .size: rank = { $0.proof.size }
        case .paths: rank = { Int64($0.members.count) }
        case .logicalBytes: rank = { $0.logicalBytes }
        }
        let ranked = groups.enumerated().map { (index: $0.offset, rank: rank($0.element)) }
        return ranked.sorted { left, right in
            left.rank == right.rank ? left.index < right.index : left.rank > right.rank
        }.map { groups[$0.index] }
    }
}

enum DuplicateOriginalOrder: CaseIterable {
    case oldest, newest

    var title: String {
        switch self {
        case .oldest: return tr("Älteste Änderung", "Oldest Modification")
        case .newest: return tr("Neueste Änderung", "Newest Modification")
        }
    }
}

struct EvaluatedDuplicateMember {
    // Diese Endungen zählen vorsichtshalber auch dann als Archiv, wenn der
    // passende Entpacker fehlt oder die Datei bei der Prüfung ungeöffnet blieb.
    private static let archiveExtensions: Set<String> = [
        "zip", "jar", "whl", "epub", "docx", "xlsx", "pptx", "odt", "ods", "odp",
        "pages", "numbers", "key", "tar", "tgz", "tbz2", "txz", "gz", "bz2", "xz",
        "7z", "iso", "tzst", "zst", "rar", "dmg", "cab",
    ]

    let hit: Hit
    let proof: DuplicateResult.File
    let modifiedNS: Int64?
    let archiveFile: Bool

    var countsForEstimate: Bool {
        !hit.isMember && !archiveFile && proof.linkKind == "regular" && proof.linkCount == 1
    }

    init(original: Hit, file: DuplicateResult.File) {
        proof = file
        let suffix = original.displayName.lastIndex(of: ".")
            .map { original.displayName[original.displayName.index(after: $0)...].lowercased() }
        archiveFile = !original.isMember && suffix.map(Self.archiveExtensions.contains) == true
        // Bei Archivmitgliedern beschreibt der Dateibeleg die temporäre
        // Vergleichsdatei und liefert keinen ursprünglichen Zeitstempel.
        modifiedNS = original.isMember ? nil : file.sourceGeneration["modifiedNS"].flatMap(Int64.init)
        var snapshot = Hit(
            path: original.path, kind: original.kind, line: nil, size: Int(exactly: file.size),
            filesystemPath: original.filesystemPath, archiveMembers: original.archiveMembers,
            archiveMemberBytes: original.archiveMemberBytes, isDirectory: false,
            modified: modifiedNS.map { Double($0) / 1_000_000_000 },
            searchRootBytes: original.searchRootBytes, filesystemPathBytes: original.filesystemPathBytes)
        if original.isMember {
            snapshot.contentPreview = original.contentPreview
            snapshot.contentEncoding = original.contentEncoding
            snapshot.terms = original.terms
            snapshot.documentEvidence = original.documentEvidence
        }
        hit = snapshot
    }
}

/// Verzeichnisidentität und Zugehörigkeit eines Pfads, dessen Bytes
/// einschließlich ungültigem UTF-8 für Dateiaktionen erhalten bleiben.
final class DuplicatePreferredFolder {
    private struct DirectoryID: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ status: stat) {
            device = status.st_dev
            inode = status.st_ino
        }
    }

    private let identity: DirectoryID
    private var parents: [Data: Bool] = [:]

    init?(_ folder: URL) {
        guard let found = LocalContentAccess.withoutMaterialization({
            folder.withUnsafeFileSystemRepresentation { path -> DirectoryID? in
                var status = stat()
                guard let path, stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { return nil }
                return DirectoryID(status)
            }
        }) ?? nil else { return nil }
        identity = found
    }

    func contains(_ path: Data) -> Bool {
        guard path.first == 47, !path.contains(0), let separator = path.lastIndex(of: 47) else { return false }
        let parent = Data(path.prefix(max(1, separator)))
        if let result = parents[parent] { return result }
        let name = parent.map(CChar.init(bitPattern:)) + [0]
        let result = LocalContentAccess.withoutMaterialization { () -> Bool in
            let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
            var directory = open(name, flags)
            guard directory >= 0 else { return false }
            defer { close(directory) }
            var status = stat()
            guard fstat(directory, &status) == 0 else { return false }
            // ".." relativ zum geöffneten Verzeichnis folgt der realen
            // Hierarchie, auch wenn ein Vorfahr über einen Symlink erreicht wurde.
            for _ in 0..<Int(PATH_MAX) {
                let current = DirectoryID(status)
                if current == identity { return true }
                let next = openat(directory, "..", flags)
                guard next >= 0 else { return false }
                close(directory)
                directory = next
                guard fstat(directory, &status) == 0, DirectoryID(status) != current else { return false }
            }
            return false
        } ?? false
        parents[parent] = result
        return result
    }
}

struct EvaluatedDuplicateGroup {
    private struct PhysicalFile: Hashable {
        let device: String
        let inode: String
    }

    let proof: DuplicateResult.Group
    let members: [EvaluatedDuplicateMember]
    let independentFiles: [EvaluatedDuplicateMember]
    let logicalBytes: Int64

    init(proof: DuplicateResult.Group, files: [String: DuplicateResult.File], originals: [Hit]) {
        self.proof = proof
        let checked = proof.memberIDs.compactMap { id -> EvaluatedDuplicateMember? in
            guard let index = Int(id), originals.indices.contains(index), let file = files[id] else { return nil }
            return EvaluatedDuplicateMember(original: originals[index], file: file)
        }
        members = checked
        // Ein Pfad durch einen Ordner-Symlink kann trotz linkCount == 1
        // dieselbe physische Datei ein zweites Mal bezeichnen.
        let candidates = checked.compactMap { member -> (PhysicalFile, EvaluatedDuplicateMember)? in
            guard member.countsForEstimate, let device = member.proof.sourceGeneration["device"],
                  let inode = member.proof.sourceGeneration["inode"] else { return nil }
            return (PhysicalFile(device: device, inode: inode), member)
        }
        let byPhysicalFile = Dictionary(grouping: candidates, by: { $0.0 })
        let independent = candidates.compactMap { key, member in
            byPhysicalFile[key]?.count == 1 ? member : nil
        }
        independentFiles = independent
        // Mindestens eine eigenständige Datei bleibt als Original übrig.
        let copies = max(0, independent.count - 1)
        let (bytes, overflow) = proof.size.multipliedReportingOverflow(by: Int64(copies))
        logicalBytes = overflow ? Int64.max : bytes
    }

    func suggestedOriginal(in folder: DuplicatePreferredFolder?, order: DuplicateOriginalOrder) -> HitIdentity? {
        suggestedOriginal(order: order) { folder?.contains($0) == true }
    }

    func suggestedOriginal(order: DuplicateOriginalOrder, prefers: (Data) -> Bool) -> HitIdentity? {
        let candidates = independentFiles.filter { $0.modifiedNS != nil }
        let preferred = candidates.filter { prefers($0.hit.filesystemPathData) }
        let pool = preferred.isEmpty ? candidates : preferred
        let suggestion = pool.min { left, right in
            let lhs = left.modifiedNS ?? 0, rhs = right.modifiedNS ?? 0
            return order == .oldest ? lhs < rhs : lhs > rhs
        }
        return suggestion?.hit.identity
    }
}
