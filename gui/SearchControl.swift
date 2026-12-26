import AppKit

final class LocalSearchController {
    weak var host: MainController?
    let runtimeID = UUID().uuidString
    let windowID = UUID().uuidString
    var run: ControlledSearchRun?
    var openedRecording: SearchRecording?
    var recordedSource: [String: Any]? {
        openedRecording.map { ["runID": $0.runID, "startedAt": $0.startedAt, "capturedAt": $0.capturedAt] }
    }
    private(set) var generation = 0
    private struct Replay { let request: Data; let reply: Data; let at: TimeInterval }
    private var replays: [String: Replay] = [:]
    private var replayOrder: [String] = []
    private var server: SearchControlServer?
    lazy var handoff = FastraHandoffController(owner: self)
    init(host: MainController) { self.host = host }

    func listen() {
        guard server == nil, let identifier = Bundle.main.bundleIdentifier else { return }
        let candidate = SearchControlServer(name: SearchControlWire.endpoint(identifier)) { [weak self] data in
            DispatchQueue.main.sync {
                self?.handle(data) ?? SearchControlWire.encode(["error": ["code": "delivery", "message": tr("Fenster geschlossen.", "Window closed.")]])
            }
        }
        if candidate.isListening { server = candidate }
        else { host?.presentActionIssue(summary: tr("Lokale Suchsteuerung ist bereits belegt.", "Local search control endpoint is already in use."), detail: nil) }
    }
    func begin(_ input: ControlSearchInput) { openedRecording = nil; handoff.cancelPending(); run = ControlledSearchRun(input: input); changed() }
    func changed() { generation += 1 }
    func cancelled() { if run?.state == "running" { run?.state = "cancelled" } }
    func finished(_ exit: SearchExit) {
        guard run?.state == "running" else { return }
        run?.warningCount = exit.warningCount
        if searchExitIsError(exit.status, reason: exit.reason) {
            run?.state = "failed"; run?.error = searchFailureText(exit)
        } else { run?.state = exit.warningCount > 0 ? "warnings" : "completed" }
    }
    func failed(_ message: String) { run?.state = "failed"; run?.error = message }
    func imported(_ input: ControlSearchInput) {
        begin(input); run?.state = "recorded"; run?.origin = "quick"
    }
    var status: [String: Any] {
        guard let host else { return ["state": "closed"] }
        var selection: [[String: Any]] = []
        var selectionBytes = 0
        for index in host.selectedHitIndices.prefix(SearchControlWire.maximumPage) {
            let identity = Self.identityObject(host.hits[index].identity)
            let bytes = SearchControlWire.encode(identity).count
            guard selectionBytes + bytes <= SearchControlWire.maximumReplyBytes / 4 else { break }
            selection.append(identity)
            selectionBytes += bytes
        }
        var object: [String: Any] = ["state": run?.state ?? "idle", "generation": generation,
            "count": host.hits.count, "pendingCount": host.pending.count,
            "warningCount": run?.warningCount ?? 0,
            "complete": run?.state == "completed" && host.searchReportController.snapshot?.coverage == "withinRequestedScope"
                && !host.resultFilter.isFiltering && host.resultFilter.errorMessage == nil,
            "resultFilter": host.resultFilter.state,
            "resultGrouping": host.resultGrouping.state,
            "coverage": host.searchReportController.snapshot?.coverage ?? "incomplete",
            "selectionCount": host.selectedHitIndices.count,
            "selectionTruncated": host.selectedHitIndices.count > selection.count,
            "selection": selection]
        if let run {
            object["runID"] = run.id; object["startedAt"] = run.startedAt
            object["configuration"] = run.input.object; object["origin"] = run.origin
            if let error = run.error { object["error"] = error }
        }
        if let report = host.searchReportController.snapshot {
            object["reportRunID"] = report.object["runID"]; object["reportState"] = report.state
        }
        if let recordedSource { object["recordedSource"] = recordedSource }
        if let path = host.progressPath { object["progressPath"] = path }
        return object
    }
    static func identityObject(_ identity: HitIdentity) -> [String: Any] { ControlIdentity.object(identity) }
    static func identity(_ value: Any?) throws -> HitIdentity { try ControlIdentity.parse(value) }
    func requireRun(_ request: [String: Any]) throws {
        guard let id = request["runID"] as? String, id == run?.id else {
            throw SearchControlFailure(code: "stale", message: tr("Suchlauf ist nicht mehr aktuell.", "Search run is no longer current."))
        }
    }
    func handle(_ data: Data) -> Data {
        precondition(Thread.isMainThread)
        do {
            let request = try SearchControlWire.decode(data, parse: preservedJSONObject)
            let canonical = request["operation"] as? String == "openRecording" ? data : SearchControlWire.encode(request)
            let id = request["id"] as! String
            let operation = request["operation"] as! String
            let now = Date().timeIntervalSince1970
            if let replay = replays[id], now - replay.at <= 300 {
                guard replay.request == canonical else { throw SearchControlFailure(code: "invalidRequest", message: tr("Auftrags-ID wurde für einen anderen Inhalt benutzt.", "Request ID was reused for different content.")) }
                return replay.reply
            }
            guard let deadline = request["deadline"] as? Double, deadline > now, deadline <= now + 10 else {
                throw SearchControlFailure(code: "expired", message: tr("Auftrag ist abgelaufen oder seine Frist liegt mehr als zehn Sekunden voraus.", "Request has expired or its deadline is more than ten seconds ahead."))
            }
            if let runtime = request["runtimeID"] as? String, runtime != runtimeID {
                throw SearchControlFailure(code: "stale", message: tr("Favenio wurde inzwischen neu gestartet.", "Favenio has been restarted in the meantime."))
            }
            if let window = request["windowID"] as? String, window != windowID {
                throw SearchControlFailure(code: "stale", message: tr("Zielfenster ist nicht mehr vorhanden.", "Target window no longer exists."))
            }
            let mutations = Set(["configure", "start", "replace", "cancel", "select", "handoff", "cancelHandoff", "openRecording"])
            if mutations.contains(operation) {
                guard !handoff.isShuttingDown else { throw SearchControlFailure(code: "busy", message: tr("Favenio wird beendet.", "Favenio is quitting.")) }
                guard request["runtimeID"] as? String == runtimeID, request["windowID"] as? String == windowID else {
                    throw SearchControlFailure(code: "invalidRequest", message: tr("Ändernde Aufträge brauchen die aktuelle Laufzeit- und Fensterkennung.", "Mutating requests require the current runtime and window IDs."))
                }
                guard host?.window?.attachedSheet == nil, NSApp.modalWindow == nil else {
                    throw SearchControlFailure(code: "busy", message: tr("Ein Dialog ist geöffnet.", "A dialog is currently open."))
                }
            }
            guard let host else { throw SearchControlFailure(code: "stale", message: tr("Fenster geschlossen.", "Window closed.")) }
            var reply: [String: Any] = ["protocolVersion": 1, "runtimeID": runtimeID, "windowID": windowID, "requestID": id]
            var recordingData: Data?
            switch operation {
            case "capabilities": reply["capabilities"] = SearchControlWire.capabilities; reply["productVersion"] = favenioVersion
            case "configuration": reply["configuration"] = host.controlInput.object
            case "configure":
                guard host.window?.attachedSheet == nil else { throw SearchControlFailure(code: "busy", message: tr("Ein Dialog ist geöffnet.", "A dialog is currently open.")) }
                let input = try ControlSearchInput.decode(request["configuration"])
                host.setSearchRoots(input.roots)
                host.searchField.stringValue = input.pattern
                host.applyConfiguration(input.options)
                host.recolorRegexField()
                reply["configuration"] = host.controlInput.object
            case "start", "replace":
                guard host.window?.attachedSheet == nil else { throw SearchControlFailure(code: "busy", message: tr("Ein Dialog ist geöffnet.", "A dialog is currently open.")) }
                guard operation == "replace" || host.activeSearchRun == nil else { throw SearchControlFailure(code: "busy", message: tr("Suche läuft; zum Ersetzen die Operation replace verwenden.", "Search is running; use the replace operation to supersede it.")) }
                let pattern = host.searchField.stringValue.trimmingCharacters(in: .whitespaces)
                guard !pattern.isEmpty || host.searchConfiguration.hasPositiveFilter else { throw SearchControlFailure(code: "invalidRequest", message: tr("Suchmuster oder positiver Filter fehlt.", "Search pattern or positive filter is missing.")) }
                let reference = request["dateReferenceTime"] as? String
                if request["dateReferenceTime"] != nil && (reference == nil || !DateRangeTransport.isISO(reference!)) {
                    throw SearchControlFailure(code: "invalidRequest", message: tr("Laufzeitpunkt muss ein ISO-Text mit Z oder Offset sein.", "Reference timestamp must be an ISO string with Z or offset."))
                }
                if reference != nil && !host.searchConfiguration.requiresDateRanges {
                    throw SearchControlFailure(code: "invalidRequest", message: tr("Ein Laufzeitpunkt braucht Kalenderbereiche.", "A reference timestamp requires calendar date ranges."))
                }
                host.startSearchWithReference(reference)
                reply["status"] = status
            case "cancel": try requireRun(request); host.stopSearchClicked(); reply["status"] = status
            case "status": host.flushPending(); reply["status"] = status
            case "report":
                try requireRun(request)
                reply["report"] = host.searchReportController.snapshot?.exportObject ?? ["state": "unavailable", "coverage": "incomplete"]
                reply["runID"] = run?.id
            case "results":
                try requireRun(request); host.flushPending()
                guard let offset = SearchControlWire.integer(request["offset"]), let limit = SearchControlWire.integer(request["limit"]),
                      limit > 0, limit <= SearchControlWire.maximumPage, offset <= host.hits.count else {
                    throw SearchControlFailure(code: "invalidRequest", message: tr("Ungültige Ergebnisseite.", "Invalid result page."))
                }
                if let requested = request["generation"] {
                    guard SearchControlWire.integer(requested) == generation else { throw SearchControlFailure(code: "stale", message: tr("Ergebnisliste hat sich verändert; bei Offset null neu beginnen.", "Result list changed; restart from offset zero.")) }
                } else if offset != 0 { throw SearchControlFailure(code: "invalidRequest", message: tr("Folgeseiten brauchen eine Ergebnisgeneration.", "Subsequent pages require a result generation.")) }
                var page: [[String: Any]] = []
                var byteCount = 4096
                for hit in host.hits.dropFirst(offset).prefix(limit) {
                    let bytes = jsonlData(for: [hit])
                    guard byteCount + bytes.count <= SearchControlWire.maximumReplyBytes / 2 else {
                        if page.isEmpty { throw SearchControlFailure(code: "capacity", message: tr("Ein einzelner Treffer ist zu groß für die Steuerungsantwort.", "A single hit is too large for the control response.")) }
                        break
                    }
                    byteCount += bytes.count
                    guard let row = preservedJSONObject(bytes) as? [String: Any] else {
                        throw SearchControlFailure(code: "invalidRequest", message: tr("Treffer kann nicht übertragen werden.", "Hit cannot be transferred."))
                    }
                    page.append(row)
                }
                reply["hits"] = page; reply["runID"] = run!.id; reply["generation"] = generation
                reply["count"] = host.hits.count; reply["nextOffset"] = offset + page.count
                reply["hasMore"] = offset + page.count < host.hits.count
                reply["state"] = run!.state
                reply["resultFilter"] = host.resultFilter.state
                reply["resultGrouping"] = host.resultGrouping.state
            case "select":
                try requireRun(request); host.flushPending()
                let identity = try Self.identity(request["identity"])
                guard let row = host.revealTableRow(for: identity) else { throw SearchControlFailure(code: "missingHit", message: tr("Treffer gehört nicht mehr zur aktuellen Liste.", "Hit is no longer part of the current list.")) }
                host.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                host.tableView.scrollRowToVisible(row)
                reply["identity"] = Self.identityObject(identity); reply["runID"] = run!.id
            case "captureRecording":
                try requireRun(request); recordingData = try captureRecordingData()
            case "openRecording":
                let recording = try SearchRecording.decode(request["recording"], rawData: JSONByteSlices.member("recording", in: data))
                try openRecording(recording); reply["status"] = status
            case "handoff":
                try requireRun(request); host.flushPending()
                let identity = try Self.identity(request["identity"])
                guard let row = host.revealTableRow(for: identity),
                      let index = host.hitIndex(forTableRow: row) else {
                    throw SearchControlFailure(code: "missingHit", message: tr("Treffer gehört nicht mehr zur aktuellen Liste.", "Hit is no longer part of the current list."))
                }
                let hit = host.hits[index]
                host.tableView.scrollRowToVisible(row)
                reply["handoff"] = try handoff.start(hit: hit, run: run!).object
            case "handoffStatus", "cancelHandoff":
                guard let id = request["jobID"] as? String, let job = handoff.jobs[id] else {
                    throw SearchControlFailure(code: "stale", message: tr("Übergabeauftrag ist nicht mehr vorhanden.", "Handoff job no longer exists."))
                }
                if operation == "cancelHandoff" { handoff.cancel(id) }
                reply["handoff"] = job.object
            default: break
            }
            let bytes = recordingData.map { SearchControlWire.encode(reply, rawMember: "recording", data: $0) }
                ?? SearchControlWire.encode(reply)
            guard bytes.count <= SearchControlWire.maximumReplyBytes else { throw SearchControlFailure(code: "capacity", message: tr("Steuerungsantwort überschreitet die Größe.", "Control response exceeds size limit.")) }
            if mutations.contains(operation) {
                replays[id] = Replay(request: canonical, reply: bytes, at: now)
                replayOrder.append(id)
                while replayOrder.count > 128 { replays.removeValue(forKey: replayOrder.removeFirst()) }
            }
            return bytes
        } catch {
            let failure = error as? SearchControlFailure ?? SearchControlFailure(code: "invalidRequest", message: tr("Auftrag konnte nicht verarbeitet werden.", "Request could not be processed."))
            return SearchControlWire.encode(["protocolVersion": 1, "runtimeID": runtimeID, "windowID": windowID, "error": failure.object])
        }
    }
}

extension MainController {
    var controlInput: ControlSearchInput {
        ControlSearchInput(pattern: searchField.stringValue, roots: searchRoots, options: searchConfiguration)
    }
    @objc func showSelectedInFastra(_ sender: Any?) {
        let rows = rows(for: sender)
        guard rows.count == 1, let row = rows.first, hits.indices.contains(row), let run = searchControl.run else {
            presentActionIssue(summary: tr("Für die Fastra-Übergabe genau einen aktuellen Treffer auswählen.", "Select exactly one current hit for Fastra handoff."), detail: nil); return
        }
        do { _ = try searchControl.handoff.start(hit: hits[row], run: run) }
        catch { presentActionIssue(summary: (error as? SearchControlFailure)?.message ?? error.localizedDescription, detail: nil) }
    }
    @objc func cancelFastraHandoff(_ sender: Any?) { searchControl.handoff.cancelPending() }
    func addFastraMenuItems(to menu: NSMenu) {
        let show = menu.addItem(withTitle: tr("In Fastra zeigen", "Show in Fastra"), action: #selector(showSelectedInFastra(_:)), keyEquivalent: "")
        show.target = self
        let cancel = menu.addItem(withTitle: tr("Fastra-Übergabe abbrechen", "Cancel Fastra Handoff"), action: #selector(cancelFastraHandoff(_:)), keyEquivalent: "")
        cancel.target = self
    }
}
