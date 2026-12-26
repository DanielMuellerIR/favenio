import AppKit

enum ContentPreviewProbe {
    final class Rows: NSObject, NSTableViewDataSource {
        let owner: HitListController
        init(_ owner: HitListController) { self.owner = owner }
        func numberOfRows(in tableView: NSTableView) -> Int { owner.hits.count }
    }

    static func wait(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(4)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    static func runPositionFixtures(_ lines: [Data]) throws {
        var positions = Set<DocumentPosition>()
        let rows: [[String: Any]] = lines.map { line in
            guard let hit = parseHit(line), let position = hit.documentPosition else { return ["accepted": false] }
            positions.insert(position)
            let written = jsonlData(for: [hit]).prefix(while: { $0 != 10 })
            return ["accepted": true, "title": position.title, "reader": position.reader,
                    "previewStatus": hit.contentPreview?.status ?? "missing",
                    "roundtrip": parseHit(written) == hit,
                    "written": preservedJSONObject(written) ?? NSNull()]
        }
        let result = try JSONSerialization.data(withJSONObject: ["rows": rows, "distinctPositions": positions.count])
        FileHandle.standardOutput.write(result)
    }

    static func run(_ arguments: [String]) throws {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let lines: [Data] = data.split(separator: 10)
        let mode = arguments.dropFirst().first ?? "parse"
        if mode == "positions" {
            try runPositionFixtures(lines)
            return
        }
        _ = NSApplication.shared
        defer { MaterializationManager.shared.cleanup() }
        let hits = lines.compactMap(parseHit)
        guard !hits.isEmpty else { exit(2) }
        var report: [String: Any] = [:]
        if mode == "parse" {
            report["hitStride"] = MemoryLayout<Hit>.stride
            report["previewStorageBytes"] = MemoryLayout<ContentPreview?>.size
            let first = hits[0]
            let preview = first.contentPreview
            report["status"] = preview?.status ?? "missing"
            report["documentReason"] = preview?.navigation?.documentReason
            report["documentMessage"] = preview?.navigation?.documentMessage
            report["requestedEncoding"] = preview?.snippets.first?.query?.encoding ?? "missing"
            report["roundtrip"] = parseHit(jsonlData(for: [first]).prefix(while: { $0 != 10 })) == first
            report["same_generation"] = preview?.sourceGeneration == ContentSourceGeneration.current(first.filesystemPath)
            if let preview, preview.status == "ready" {
                let view = ContentPreviewView()
                view.render(preview, hit: first)
                report["rendered"] = view.textView.string
                var marks: [String] = []
                view.textView.textStorage?.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: view.textView.string.utf16.count)) { value, range, _ in
                    if value != nil { marks.append((view.textView.string as NSString).substring(with: range)) }
                }
                report["marks"] = marks
            }
        } else if mode == "layout" {
            let view = ContentPreviewView()
            view.toggle.state = .on; view.syncVisibility(); view.compact()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let content = window.contentView!
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                view.topAnchor.constraint(equalTo: content.topAnchor)])
            view.show("Quellstand geprüft", source: "/archive.zip!/" + String(repeating: "x", count: 5000))
            content.layoutSubtreeIfNeeded()
            report["compactWidth"] = window.frame.width <= 520 && view.frame.width <= 520
            report["sourceRetained"] = view.sourceLabel.stringValue.utf8.count > 5000 && view.sourceLabel.toolTip == view.sourceLabel.stringValue
            report["fittingWidth"] = view.fittingSize.width
            window.close()
        } else if ["pdf", "docx", "odt", "epub", "xlsx", "xlsx-unavailable", "pptx"].contains(mode) {
            let docx = mode != "pdf"
            let initial = mode == "pptx"
                ? tr("Folie 1 · Objekt 2 · Absatz 1 · Zeile 1", "Slide 1 · Object 2 · Paragraph 1 · Line 1")
                : mode.hasPrefix("xlsx")
                    ? tr("Blatt 1 „Übersicht“ · Zelle A1 · Text · Zeile 1", "Sheet 1 \"Übersicht\" · Cell A1 · Text · Line 1")
                    : mode == "epub"
                        ? tr("Kapitel 1 (OPS/z.xhtml) · Absatz 1 · Zeile 1", "Chapter 1 (OPS/z.xhtml) · Paragraph 1 · Line 1")
                        : mode == "odt"
                            ? tr("ODT-Haupttext · Absatz 1 · Zeile 1", "ODT body · Paragraph 1 · Line 1")
                            : docx
                                ? tr("Haupttext · Absatz 1 · Zeile 1", "Body · Paragraph 1 · Line 1")
                                : tr("Seite 1 · Zeile 1", "Page 1 · Line 1")
            let next = mode == "pptx"
                ? tr("Folie 1 · Tabelle 3 · Zelle 1,1 · Absatz 1 · Zeile 1", "Slide 1 · Table 3 · Cell 1,1 · Paragraph 1 · Line 1")
                : mode.hasPrefix("xlsx")
                    ? tr("Blatt 1 „Übersicht“ · Zelle A3 · Text · Zeile 1", "Sheet 1 \"Übersicht\" · Cell A3 · Text · Line 1")
                    : mode == "epub"
                        ? tr("Kapitel 2 (OPS/a.xhtml) · Absatz 1 · Zeile 1", "Chapter 2 (OPS/a.xhtml) · Paragraph 1 · Line 1")
                        : mode == "odt"
                            ? tr("ODT-Haupttext · Absatz 3 · Zeile 1", "ODT body · Paragraph 3 · Line 1")
                            : docx
                                ? tr("Haupttext · Absatz 3 · Zeile 1", "Body · Paragraph 3 · Line 1")
                                : tr("Seite 3 · Zeile 1", "Page 3 · Line 1")
            let context = mode == "pptx"
                ? tr("Kontext · Folie 1 · Objekt 2 · Absatz 2", "Context · Slide 1 · Object 2 · Paragraph 2")
                : mode.hasPrefix("xlsx")
                    ? tr("Kontext · Blatt 1 „Übersicht“ · Zelle A2", "Context · Sheet 1 \"Übersicht\" · Cell A2")
                    : mode == "epub"
                        ? tr("Kontext · Kapitel 1 (OPS/z.xhtml) · Absatz 2", "Context · Chapter 1 (OPS/z.xhtml) · Paragraph 2")
                        : mode == "odt"
                            ? tr("Kontext · ODT-Haupttext · Absatz 2", "Context · ODT body · Paragraph 2")
                            : docx
                                ? tr("Kontext · Haupttext · Absatz 2", "Context · Body · Paragraph 2")
                                : tr("Kontext · Seite 2", "Context · Page 2")
            let first = hits[0]
            func distinctSpellings(_ field: String, _ composed: String, _ decomposed: String) -> Bool {
                guard var json = first.documentPosition?.json else { return false }
                json[field] = composed
                guard let nfc = DocumentPosition.parse(json) else { return false }
                json[field] = decomposed
                guard let nfd = DocumentPosition.parse(json) else { return false }
                return nfc != nfd && Set([nfc, nfd]).count == 2
            }
            if docx, mode != "odt" {
                report["partByteIdentity"] = distinctSpellings("part", "word/Büro.xml", "word/Bu\u{0308}ro.xml")
            }
            if mode.hasPrefix("xlsx") {
                report["sheetByteIdentity"] = distinctSpellings("sheet", "Büro", "Bu\u{0308}ro")
            }
            report["roundtrip"] = parseHit(jsonlData(for: [first]).prefix(while: { $0 != 10 })) == first
            report["positionExport"] = (mode.hasPrefix("xlsx") ? first.documentPosition?.cell == "A1" : docx ? first.documentPosition?.paragraph == 1 : first.documentPosition?.page == 1) && first.documentSourceGeneration != nil
            report["location"] = first.locationText.contains(initial)
            let csv = String(decoding: try exportData(for: [first], format: .csv), as: UTF8.self)
            report["csv"] = csv.contains("documentPage,documentLine,documentPart,documentPartKind,documentParagraph") && csv.contains(mode == "pptx" ? "pptx-text-v1,,1,ppt/slides/z.xml,,1,,,,,,1,2,shape,," : mode.hasPrefix("xlsx") ? "xlsx-text-v1,,1,xl/worksheets/z.xml,,,,Übersicht,1,A1,text" : mode == "epub" ? "epub-text-v1,,1,OPS/z.xhtml,,1,1" : mode == "odt" ? "odt-text-v1,,1,content.xml,,1," : docx ? "docx-text-v1,,1,word/document.xml,document,1" : "pdfkit-text-v1,1,1")
            var config = SearchConfiguration(); config.mode = .document
            report["configuration"] = config.arguments(pattern: "needle", root: first.filesystemPath)?.contains("--document-text") == true && SearchConfiguration.fromQueryItems(config.queryItems).mode == .document && config.requiresTransportVersion2
            let owner = HitListController(); owner.hits = hits
            let rows = Rows(owner); owner.tableView.dataSource = rows
            owner.tableView.addTableColumn(NSTableColumn(identifier: .init("name")))
            owner.tableView.reloadData(); owner.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            let controller = owner.contentPreviewController; controller.cliPath = arguments.last
            controller.view.toggle.state = .on; controller.view.syncVisibility(); controller.selectionChanged(force: true)
            report["initial"] = wait { controller.view.textView.string.contains(initial) && controller.view.nextButton.isEnabled }
            if mode == "xlsx-unavailable" {
                controller.view.nextButton.performClick(nil)
                report["unavailable"] = wait { !controller.isLoading && controller.view.statusLabel.stringValue.hasPrefix(tr("Dokument nicht nachladbar:", "Document cannot be reloaded:")) && controller.view.textView.string.contains(initial) }
            } else {
            controller.view.nextButton.performClick(nil)
            report["next"] = wait { !controller.isLoading && controller.view.textView.string.contains(next) }
            controller.view.previousButton.performClick(nil)
            report["previous"] = wait { !controller.isLoading && controller.view.textView.string.contains(initial) }
            controller.view.contextButton.performClick(nil)
            report["context"] = wait { !controller.isLoading && controller.view.textView.string.contains(context) }
            controller.view.nextButton.performClick(nil); controller.view.toggle.performClick(nil)
            report["offCancels"] = !controller.isLoading && controller.view.textView.string.isEmpty
            }
            withExtendedLifetime(rows) {}
        } else if mode == "cancel-load" {
            let owner = HitListController(); owner.hits = hits
            let rows = Rows(owner); owner.tableView.dataSource = rows
            owner.tableView.addTableColumn(NSTableColumn(identifier: .init("name")))
            owner.tableView.reloadData(); owner.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            let controller = owner.contentPreviewController
            let wrapper = arguments.last!; controller.cliPath = wrapper
            let marker = wrapper + ".pid"
            controller.view.toggle.state = .on; controller.view.syncVisibility(); controller.selectionChanged(force: true)
            func start() -> pid_t? {
                try? FileManager.default.removeItem(atPath: marker)
                guard wait({ !controller.view.navigationBar.isHidden }) else { return nil }
                controller.view.nextButton.performClick(nil)
                var startedPID: pid_t?
                guard wait({
                    guard let text = try? String(contentsOfFile: marker, encoding: .utf8), let pid = Int32(text), kill(pid, 0) == 0 else { return false }
                    startedPID = pid; return true
                }) else { return nil }
                return startedPID
            }
            func gone(_ pid: pid_t?) -> Bool { guard let pid else { return false }; return wait { kill(pid, 0) != 0 } }
            var pid = start(); report["escapeKilled"] = owner.cancelMaterializations() && gone(pid)
            pid = start(); controller.view.toggle.performClick(nil)
            report["offKilled"] = gone(pid) && !controller.isLoading && controller.view.textView.string.isEmpty
            controller.view.toggle.performClick(nil)
            pid = start(); controller.view.cancelButton.performClick(nil)
            report["buttonKilled"] = gone(pid) && !controller.isLoading
            pid = start()
            owner.tableView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false); controller.selectionChanged()
            report["selectionKilled"] = gone(pid) && !controller.isLoading
            pid = start()
            let deadline = Date().addingTimeInterval(6)
            while controller.isLoading, Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
            report["timeoutKilled"] = gone(pid) && !controller.isLoading && controller.view.statusLabel.stringValue.contains(tr("fünf Sekunden", "five seconds"))
            pid = start()
            try Data("changed source".utf8).write(to: URL(fileURLWithPath: hits[1].filesystemPath))
            report["sourceKilled"] = gone(pid) && controller.view.textView.string.isEmpty
            withExtendedLifetime(rows) {}
        } else if mode == "navigate" {
            let owner = HitListController(); owner.hits = hits
            let rows = Rows(owner); owner.tableView.dataSource = rows
            owner.tableView.addTableColumn(NSTableColumn(identifier: .init("name")))
            owner.tableView.reloadData(); owner.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            let controller = owner.contentPreviewController
            controller.cliPath = arguments.last
            controller.view.toggle.state = .on; controller.view.syncVisibility(); controller.selectionChanged(force: true)
            report["initial"] = wait { !controller.view.navigationBar.isHidden && controller.view.nextButton.isEnabled && controller.view.textView.string.contains(tr("Zeile 1", "Line 1")) }
            controller.view.nextButton.performClick(nil)
            report["next"] = wait { !controller.isLoading && controller.view.textView.string.contains(tr("Zeile 3", "Line 3")) }
            controller.view.previousButton.performClick(nil)
            report["previous"] = wait { !controller.isLoading && controller.view.textView.string.contains(tr("Zeile 1", "Line 1")) }
            controller.view.contextButton.performClick(nil)
            report["context"] = wait { !controller.isLoading && controller.view.textView.string.contains(tr("Kontext · Zeile 2", "Context · Line 2")) }
            controller.view.nextButton.performClick(nil)
            controller.view.toggle.performClick(nil)
            report["offCancels"] = !controller.isLoading && controller.view.textView.string.isEmpty
            controller.view.toggle.performClick(nil)
            _ = wait { !controller.view.navigationBar.isHidden && controller.view.nextButton.isEnabled && controller.view.textView.string.contains(tr("Zeile 1", "Line 1")) }
            controller.view.nextButton.performClick(nil)
            controller.cancelLoad(message: tr("Nachladen abgebrochen.", "Reload cancelled."))
            report["cancel"] = !controller.isLoading && controller.view.statusLabel.stringValue.contains(tr("abgebrochen", "cancelled"))
            if hits.count > 1 {
                controller.view.nextButton.performClick(nil)
                owner.tableView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
                controller.selectionChanged()
                report["selectionCancels"] = !controller.isLoading && wait { controller.view.sourceLabel.stringValue == hits[1].path }
            }
            try Data("changed source".utf8).write(to: URL(fileURLWithPath: hits.last!.filesystemPath))
            report["changeClears"] = wait { controller.view.statusLabel.stringValue.contains(tr("verändert", "changed")) && controller.view.textView.string.isEmpty }
            withExtendedLifetime(rows) {}
        } else {
            guard hits.count == 2 else { exit(2) }
            let owner = HitListController()
            owner.hits = hits
            let rows = Rows(owner)
            owner.tableView.dataSource = rows
            owner.tableView.addTableColumn(NSTableColumn(identifier: .init("name")))
            owner.tableView.reloadData()
            let controller = owner.contentPreviewController
            controller.view.toggle.state = .on; controller.view.syncVisibility()
            for index in 0..<200 {
                owner.tableView.selectRowIndexes(IndexSet(integer: index % 2), byExtendingSelection: false)
                owner.refreshContentPreview()
            }
            report["latest_selection"] = wait { controller.view.textView.string.contains("second needle") }
            report["no_old_text"] = !controller.view.textView.string.contains("first needle")
            controller.view.textView.setSelectedRange(NSRange(location: 0, length: 1))
            let deadline = Date().addingTimeInterval(1.2)
            while Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
            report["selection_preserved"] = controller.view.textView.selectedRange() == NSRange(location: 0, length: 1)
            try Data("changed source".utf8).write(to: URL(fileURLWithPath: hits[1].filesystemPath))
            report["changed_source"] = wait { controller.view.statusLabel.stringValue.contains(tr("verändert", "changed")) }
            report["changed_text_cleared"] = controller.view.textView.string.isEmpty
            owner.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            owner.refreshContentPreview()
            controller.view.toggle.state = .off; controller.view.syncVisibility(); controller.selectionChanged(force: true)
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
            report["hidden_cancels"] = controller.view.body.isHidden && controller.view.textView.string.isEmpty
            report["off_arguments"] = owner.contentPreviewArguments(["cli", "--json"]) == ["cli", "--json"]
            controller.view.toggle.state = .on
            report["on_arguments"] = owner.contentPreviewArguments(["cli", "--json"]) == ["cli", "--json", "--content-preview"]
            if let arguments = SearchConfiguration(mode: .content).arguments(pattern: "needle", root: hits[0].filesystemPath) {
                report["real_arguments"] = runSearchSync(arguments: owner.contentPreviewArguments(arguments)).first?.contentPreview?.status == "ready"
            } else { report["real_arguments"] = false }
            withExtendedLifetime(rows) {}
        }
        let output = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        FileHandle.standardOutput.write(output)
    }
}
