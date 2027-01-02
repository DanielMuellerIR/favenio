import AppKit
import Darwin
import Quartz

private func duplicateRequire(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw NSError(domain: "DuplicateProbe", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
private func duplicateWait(_ condition: () -> Bool) throws {
    let until = Date().addingTimeInterval(12)
    while !condition(), Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    try duplicateRequire(condition(), "Timeout")
}
struct DuplicateProbe {
    private static func checkPinnedResults(owner: HitListController, root: URL) throws {
        let original = owner.hits
        let pins = PinnedHitList()
        owner.hits = [original[0]]
        try duplicateRequire(pins.add(owner.hits).added == 1, "Erster Suchlauf fehlt in der Merkliste")
        owner.hits = [original[1], original[0]]
        try duplicateRequire(pins.add(owner.hits).added == 1, "Doppelte Datei aus zwei Suchläufen")
        owner.hits = [original[2]]
        let panel = PinnedHitsPanel(owner: owner, pins: pins)
        let check = panel.duplicateCheckController
        check.buildWindow(owner: panel)
        defer {
            check.cancel()
            check.results.window.close()
            panel.window.close()
            owner.hits = original
        }
        let expected = Array(original.prefix(2)).map(\.identity)
        try duplicateRequire(panel.hits.map(\.identity) == expected, "Merkliste zeigt den letzten Suchlauf")
        let url = root.appendingPathComponent("pinned.jsonl")
        var written = false
        try duplicateRequire(panel.exportWriter.write(panel.hits, format: .jsonl, to: url) { _ in
            written = true
        }, "Export der Merkliste startet nicht")
        try duplicateWait { written }
        let rows = try Data(contentsOf: url).split(separator: 10)
        try duplicateRequire(rows.count == 2 && rows.compactMap { parseHit(Data($0))?.identity } == expected,
                             "Export der Merkliste verliert die Suchläufe")
        check.prepareSnapshot()
        check.begin()
        try duplicateWait { check.job == nil }
        try duplicateRequire(Set(check.results.hits.map(\.identity)) == Set(expected),
                             "Dublettenprüfung verwendet die falsche Liste")
        pins.remove([expected[0]])
        panel.refreshPins()
        try duplicateRequire(panel.hits.map(\.identity) == [expected[1]] && owner.hits == [original[2]],
                             "Entfernen verändert die aktive Suche")
        try duplicateRequire(PinnedHitList().hits.isEmpty, "Neue Sitzung übernimmt die alte Merkliste")
    }

    static func evaluationScenario(_ root: URL) throws {
        let preferred = root.appendingPathComponent("preferred")
        let similar = root.appendingPathComponent("pref")
        let alias = root.appendingPathComponent("alias")
        for directory in [preferred, similar] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: preferred)
        func hit(_ path: String, archiveMembers: [String] = []) -> Hit {
            Hit(path: path + archiveMembers.map { "!/" + $0 }.joined(),
                kind: archiveMembers.isEmpty ? "file" : "member", line: nil, size: 12,
                filesystemPath: path, archiveMembers: archiveMembers, isDirectory: false)
        }
        let originals = [
            hit(similar.appendingPathComponent("one").path), hit(alias.appendingPathComponent("newest").path), hit("/same-inode/path"),
            hit("/directory-symlink/path"), hit("/else/zipfile.zip"), hit("/else/zipfile.zip", archiveMembers: ["in"]),
            hit("/else/hardlink"), hit("/else/symlink"),
        ]
        let files = Dictionary(uniqueKeysWithValues: originals.indices.map { index in
            let inode = index == 3 ? 2 : index
            let kind = index == 6 ? "hardlink" : index == 7 ? "symbolic" : "regular"
            let proof = DuplicateResult.File(
                sourceGeneration: ["device": "4", "inode": String(inode), "modifiedNS": String(index + 1)],
                size: 12, linkKind: kind, linkCount: index == 6 ? 2 : 1, guardGeneration: nil)
            return (String(index), proof)
        })
        let group = DuplicateResult.Group(id: "1", memberIDs: originals.indices.map(String.init),
                                          sha256: "", size: 12, physicalFiles: 7, byteVerified: true)
        let model = EvaluatedDuplicateGroup(proof: group, files: files, originals: originals)
        try duplicateRequire(model.logicalBytes == 12 && model.independentFiles.count == 2,
                             "Logische Schätzung zählt Archiv, Verknüpfung oder dasselbe Dateisystemobjekt mehrfach")
        try duplicateRequire(model.suggestedOriginal(in: nil, order: .oldest) == originals[0].identity
                             && model.suggestedOriginal(in: nil, order: .newest) == originals[1].identity,
                             "Originalvorschlag nutzt nicht die geprüfte Änderungszeit")
        try duplicateRequire(model.suggestedOriginal(in: DuplicatePreferredFolder(preferred), order: .oldest) == originals[1].identity
                             && model.suggestedOriginal(in: DuplicatePreferredFolder(similar), order: .oldest) == originals[0].identity,
                             "Bevorzugter Ordner gilt nicht komponentengenau")
        let small = DuplicateResult.Group(id: "2", memberIDs: ["0", "1"], sha256: "",
                                          size: 6, physicalFiles: 2, byteVerified: true)
        let alternative = EvaluatedDuplicateGroup(proof: small, files: files, originals: originals)
        try duplicateRequire(DuplicateGroupOrder.logicalBytes.ordered([alternative, model]).first?.proof.id == "1",
                             "Gruppen nicht nach logischem Potenzial sortiert")
    }
    static func archiveScenario(_ root: URL) throws {
        let fixtures = root.appendingPathComponent("archives")
        try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: false)
        let python = Process(), pipe = Pipe(), errors = Pipe()
        python.executableURL = URL(fileURLWithPath: pythonPath)
        python.arguments = ["-c", """
import gzip,io,pathlib,sys,tarfile,zipfile
r=pathlib.Path(sys.argv[1]);(r/'normal').write_bytes(b'alpha')
inner=io.BytesIO()
with zipfile.ZipFile(inner,'w',zipfile.ZIP_STORED) as z:z.writestr('deep',b'alpha')
with zipfile.ZipFile(r/'own.zip','w',zipfile.ZIP_STORED) as z:
 z.writestr('name!/member',b'alpha');z.writestr('inner.zip',inner.getvalue())
with tarfile.open(r/'own.tar','w',format=tarfile.GNU_FORMAT,encoding='utf-8',errors='surrogateescape') as t:
 for name,data in [('normal-tar',b'alpha'),(b'bad\\x80'.decode('utf-8','surrogateescape'),b'alpha'),(b'bad\\x81'.decode('utf-8','surrogateescape'),b'bravo')]:
  i=tarfile.TarInfo(name);i.size=len(data);t.addfile(i,io.BytesIO(data))
with gzip.open(r/'single.gz','wb') as g:g.write(b'alpha')
for name in ['broken.zip','limited.zip']:
 with zipfile.ZipFile(r/name,'w',zipfile.ZIP_STORED) as z:z.writestr('crc',b'alpha')
p=r/'broken.zip';b=bytearray(p.read_bytes());b[33]^=1;p.write_bytes(b)
""", fixtures.path]
        python.standardOutput = pipe; python.standardError = errors
        try python.run(); python.waitUntilExit()
        try duplicateRequire(python.terminationStatus == 0, String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        let search = Process(), output = Pipe()
        search.executableURL = URL(fileURLWithPath: pythonPath)
        search.arguments = [findCLI()!, "--json", "--archive-depth", "3", "*", fixtures.path]
        search.standardOutput = output; search.standardError = FileHandle.nullDevice
        try search.run(); let data = output.fileHandleForReading.readDataToEndOfFile(); search.waitUntilExit()
        var objects = data.split(separator: 10).compactMap { parseHit(Data($0)) }.filter { !$0.isDirectory && ($0.isMember || ["normal", "own.zip"].contains($0.displayName)) }
        try duplicateRequire(objects.contains { $0.isMember && $0.filesystemPath.hasSuffix("single.gz") && $0.size == nil }, "Unbekannte Kataloggröße fehlt")
        let bad = objects.filter { $0.archiveMembers.last == "bad�" }
        try duplicateRequire(bad.count == 2 && Set(bad.map { $0.identity }).count == 2, "Rohnamen zusammengeführt")
        for index in objects.indices where objects[index].filesystemPath.hasSuffix("limited.zip") {
            objects[index].contentPreview = ContentPreview(status: "noContentEvidence", sourceGeneration: nil, encoding: "utf-8", snippets: [], omitted: 0,
                archiveLimits: ContentPreviewArchiveLimits(memberBytes: 4, totalBytes: 16, ratio: 1000))
        }
        let manager = MaterializationManager(); manager.temporaryDirectory = root.appendingPathComponent("materializations")
        try FileManager.default.createDirectory(at: manager.temporaryDirectory, withIntermediateDirectories: false)
        let sharedIndex = objects.firstIndex { $0.archiveMembers == ["name!/member"] }!
        var openedURL: URL?
        _ = manager.request(objects[sharedIndex]) { if case .ready(let url) = $0 { openedURL = url } }
        let operation = DuplicateJob(materializer: manager)
        var outcome: Result<DuplicateResult, Error>?
        operation.run(hits: objects, localOnly: false, progress: { _ in }, completion: { outcome = $0 })
        try duplicateWait { outcome != nil && openedURL != nil }
        let result = try outcome!.get()
        try duplicateRequire(result.state == "partial" && result.issueCount == 2 && result.groups.count == 1, "Archivfehler/Budget/Teilgruppe: \(result.state) \(result.issueCount) \(result.groups.count)")
        try duplicateRequire(result.groups[0].memberIDs.count == 6, "Datei/ZIP/Tar/Gzip/verschachtelte Gruppe unvollständig")
        try duplicateRequire(result.files[String(sharedIndex)]?.sourceGeneration == ContentSourceGeneration.current(openedURL!.path)?.json, "Paralleles Öffnen und Prüfung verwenden verschiedene Dateien")
        let expected = Set(result.groups[0].memberIDs.compactMap(Int.init).map { objects[$0].identity })
        let controller = DuplicateResultsController(); _ = controller.makeTable(); controller.accept(result, originals: objects)
        try duplicateRequire(Set(controller.hits.map { $0.identity }) == expected, "Originalidentität in Dublettengruppen verändert")
        let exported = jsonlData(for: controller.hits).split(separator: 10).compactMap { parseHit(Data($0)) }
        try duplicateRequire(Set(exported.map { $0.identity }) == expected, "Export verändert Archividentitäten")
        let sharedHit = controller.hits.first { $0.identity == objects[sharedIndex].identity }!
        try duplicateRequire(manager.knownURL(for: sharedHit) == openedURL, "Öffnen der Ergebnisgruppe verliert die gemeinsame Datei")
        let normal = objects.first { !$0.isMember && $0.displayName == "normal" }!
        let cachedOperation = DuplicateJob(materializer: manager)
        var firstPreparedBytes: Int64?, cachedResult: Result<DuplicateResult, Error>?
        cachedOperation.run(hits: [normal, sharedHit], localOnly: false, progress: { value in
            if value.phase == "materialize" && firstPreparedBytes == nil { firstPreparedBytes = value.readBytes }
        }, completion: { cachedResult = $0 })
        Thread.sleep(forTimeInterval: 0.1)
        try duplicateWait { cachedResult != nil && firstPreparedBytes != nil }
        try duplicateRequire(firstPreparedBytes == 0, "Fortschrittsframe liest spätere Vorbereitungsmutationen")
        let cachedGroups = try cachedResult!.get().groups.count
        try duplicateRequire(cachedGroups == 1, "Cachevergleich fehlt")
        try duplicateRequire(controller.hits.contains { $0.archiveMemberBytes.last == Data([98,97,100,128]).base64EncodedString() }, "Falscher Rohname bestätigt")
        try duplicateRequire(!controller.hits.contains { !$0.isMember && $0.filesystemPath.hasSuffix("own.zip") }, "Container mit seinem Inhalt verwechselt")
        var localResult: Result<DuplicateResult, Error>?
        let localOperation = DuplicateJob(materializer: manager)
        localOperation.run(hits: [normal, sharedHit], localOnly: true, progress: { _ in }, completion: { localResult = $0 })
        try duplicateWait { localResult != nil }
        let localGroups = try localResult!.get().groups.count
        try duplicateRequire(localGroups == 1, "Lokaler Archivvortest verliert vorhandenen Inhalt")
        manager.cleanup()
        try duplicateWait { !FileManager.default.fileExists(atPath: openedURL!.path) }

        let slowFolder = root.appendingPathComponent("slow-materialization")
        try FileManager.default.createDirectory(at: slowFolder, withIntermediateDirectories: false)
        let slowScript = slowFolder.appendingPathComponent("slow.py")
        try Data("import os,pathlib,sys,time\nr=pathlib.Path(sys.argv[sys.argv.index('--extract-root')+1]);(r.parent.parent/'materializing.pid').write_text(str(os.getpid()))\ntime.sleep(30)\n".utf8).write(to: slowScript)
        let slow = MaterializationManager(); slow.cliPath = slowScript.path; slow.temporaryDirectory = slowFolder
        let cancelled = DuplicateJob(materializer: slow); var late = false
        cancelled.run(hits: [objects[sharedIndex]], localOnly: false, progress: { _ in }, completion: { _ in late = true })
        let pidFile = slowFolder.appendingPathComponent("materializing.pid")
        var pid: Int32?
        try duplicateWait { pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap(Int32.init); return pid != nil }
        cancelled.cancel()
        try duplicateWait { kill(pid!, 0) != 0 && errno == ESRCH }
        try duplicateRequire(!late, "Ergebnis nach Materialisierungsabbruch")
        slow.cleanup()
        let blockedFolder = root.appendingPathComponent("blocked-materialization")
        try FileManager.default.createDirectory(at: blockedFolder, withIntermediateDirectories: false)
        let blocked = MaterializationManager(); blocked.cliPath = slowScript.path; blocked.temporaryDirectory = blockedFolder
        let missing = root.appendingPathComponent("missing-archive.zip")
        let missingHit = Hit(path: missing.path + "!/item", kind: "member", line: nil, size: nil, filesystemPath: missing.path, archiveMembers: ["item"], isDirectory: false)
        let copyURL = root.appendingPathComponent("guard-copy"); try Data("alpha".utf8).write(to: copyURL)
        let copy = Hit(path: copyURL.path, kind: "file", line: nil, size: nil, filesystemPath: copyURL.path, archiveMembers: [], isDirectory: false)
        let gated = DuplicateJob(materializer: blocked); var gatedResult: Result<DuplicateResult, Error>?
        gated.run(hits: [normal, copy, missingHit], localOnly: true, progress: { _ in }, completion: { gatedResult = $0 })
        try duplicateWait { gatedResult != nil }
        let gatedProof = try gatedResult!.get()
        try duplicateRequire(gatedProof.state == "partial" && gatedProof.groups.count == 1, "Lokaler Vortest verliert bekannte Teilgruppe")
        try duplicateRequire(!FileManager.default.fileExists(atPath: blockedFolder.appendingPathComponent("materializing.pid").path), "Nicht lokale/unbekannte Wurzel startete gemeinsamen Materialisierer")
        blocked.cleanup()
    }

    static func run(_ arguments: [String]) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath: arguments[1])
        try evaluationScenario(root)
        func hit(_ name: String, _ data: Data) throws -> Hit {
            let url = root.appendingPathComponent(name); try data.write(to: url)
            return Hit(path: url.path, kind: "file", line: nil, size: nil, filesystemPath: url.path, archiveMembers: [], isDirectory: false)
        }
        let a = try hit("alpha", Data("alpha".utf8)), b = try hit("copy", Data("alpha".utf8)), c = try hit("different", Data("bravo".utf8))
        let owner = HitListController()
        owner.window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 720, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        owner.window.isReleasedWhenClosed = false; owner.hits = [a, b, c]
        try checkPinnedResults(owner: owner, root: root)
        let controller = owner.duplicateCheckController
        controller.buildWindow(owner: owner); controller.results.window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        controller.results.window.orderFront(nil)
        defer { controller.cancel(); controller.results.window.close(); owner.window.close() }
        try duplicateRequire(!controller.results.window.isKeyWindow, "Test hat Fokus übernommen")
        controller.prepareSnapshot(); owner.hits = []
        try duplicateRequire(controller.scopeNote.stringValue.contains(tr("3 Dateien", "3 files")), "Menge nicht festgehalten")
        controller.begin()
        try duplicateWait { controller.job == nil }
        try duplicateRequire(controller.status.stringValue == tr("Prüfung abgeschlossen · 1 Gruppe mit gleichem Inhalt", "Check completed · 1 group with identical content"), controller.status.stringValue + (controller.status.toolTip ?? ""))
        try duplicateRequire(controller.results.hits.count == 2 && controller.results.resultTableRowCount == 3, "Gruppenprojektion")
        let header = controller.results.tableView.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView
        try duplicateRequire(header?.textField?.stringValue.hasPrefix(tr("Gruppe 1", "Group 1")) == true, "Native Gruppenüberschrift fehlt bei nil-Spalte")
        try duplicateRequire(controller.results.hitIndex(forTableRow: 0) == nil && controller.results.hitIndex(forTableRow: 1) == 0, "Kopf ist keine Datei")
        controller.results.tableView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try duplicateRequire(controller.results.selectedHitIndices == [0], "Auswahl mapping")
        let previewPanel = QLPreviewPanel.shared()!
        previewPanel.dataSource = controller.results
        try duplicateRequire(!owner.acceptsPreviewPanelControl(previewPanel), "App-Delegate übernimmt fremde Dublettenvorschau")
        owner.beginPreviewPanelControl(previewPanel)
        try duplicateRequire(previewPanel.dataSource === controller.results, "Fremde beginPreviewPanelControl überschreibt Datenquelle")
        try duplicateRequire(controller.results.acceptsPreviewPanelControl(previewPanel), "Eigener Vorschaucontroller wird abgewiesen")
        previewPanel.dataSource = nil

        let first = controller.results.tableView.rect(ofRow: 1)
        try duplicateRequire(first.height >= 40, "Dateizeile zu niedrig")
        let missingURL = root.appendingPathComponent("verschwundene-datei")
        let missing = Hit(path: missingURL.path, kind: "file", line: nil, size: nil,
                          filesystemPath: missingURL.path, archiveMembers: [], isDirectory: false)
        owner.hits = [a, b, missing]
        controller.prepareSnapshot()
        controller.begin()
        try duplicateWait { controller.job == nil }
        try duplicateRequire(controller.status.stringValue == tr("Teilprüfung · 1 Gruppe mit gleichem Inhalt · 1 Datei nicht geprüft", "Partial check · 1 group with identical content · 1 file not checked"),
                             controller.status.stringValue)
        try duplicateRequire(controller.results.hits.count == 2 && !controller.issueNote.isHidden
                             && controller.issueNote.stringValue.contains(missingURL.lastPathComponent),
                             "Teilprüfung zeigt die bestätigte Gruppe oder den ausgefallenen Kandidaten nicht")
        controller.results.window.contentView?.layoutSubtreeIfNeeded()
        try duplicateRequire(controller.status.frame.height >= controller.status.intrinsicContentSize.height
                             && controller.issueNote.frame.height >= controller.issueNote.intrinsicContentSize.height,
                             "Prüfstatus oder Hinweis abgeschnitten")
        let decoded = try JSONDecoder().decode(DuplicateResult.self, from: JSONSerialization.data(withJSONObject: [
            "type":"duplicateResult", "schemaVersion":1, "state":"completed", "complete":true,
            "checkedAt":"2026-10-18T15:00:00Z", "scopeCount":2, "hashedFiles":2, "readBytes":20,
            "groups":[["id":"1","memberIDs":["0","0"],"sha256":String(repeating:"a",count:64),"size":5,"physicalFiles":1,"byteVerified":true]],
            "files":["0":["sourceGeneration":ContentSourceGeneration.current(a.filesystemPath)!.json,"size":5,"linkKind":"regular","linkCount":1]],
            "issueCount":0,"issues":[]]))
        try duplicateRequire(!decoded.validate(ids: ["0","1"]), "Doppelte Belegidentität akzeptiert")
        try archiveScenario(root)
        var large: [Hit] = []
        for name in ["large-a", "large-b"] {
            let item = try hit(name, Data()); let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: item.filesystemPath))
            try handle.truncate(atOffset: 4 * 1024 * 1024 * 1024); try handle.close(); large.append(item)
        }
        let job = DuplicateJob(); var cancellationStarted = false, called = false
        var hashingPID: pid_t?
        job.run(hits: large, localOnly: false, progress: { value in
            if value.phase == "hash" {
                hashingPID = job.activePID
                cancellationStarted = true
                job.cancel()
            }
        }, completion: { _ in called = true })
        try duplicateWait { cancellationStarted && job.activePID == nil }
        guard let hashingPID, hashingPID > 1 else {
            throw NSError(domain: "DuplicateProbe", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Fortschritt kam erst nach Prozessende"])
        }
        try duplicateRequire(kill(hashingPID, 0) != 0 && errno == ESRCH,
                             "Abbruch gemeldet, obwohl der Prüfprozess noch läuft")
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        try duplicateRequire(!called, "Spätes Ergebnis nach Abbruch")
        controller.cancel(); try duplicateRequire(controller.results.hits.isEmpty, "Altes Ergebnis nach Abbruch")
        print("{\"passed\":true,\"frozenScope\":true,\"verifiedGroups\":1,\"cancelledChildReaped\":true,\"lateResultIgnored\":true}")
    }
}
