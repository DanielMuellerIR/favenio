import AppKit
import CoreText
import ImageIO

enum ContentPreviewProbe {
    final class Rows: NSObject, NSTableViewDataSource {
        let owner: HitListController
        init(_ owner: HitListController) { self.owner = owner }
        func numberOfRows(in tableView: NSTableView) -> Int { owner.hits.count }
        func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? { nil }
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

    static func splitLayout() -> [String: Bool] {
        let suite = "org.favenio.preview-probe." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func views<T: NSView>(in view: NSView, of type: T.Type) -> [T] {
            let own = (view as? T).map { [$0] } ?? []
            return own + view.subviews.flatMap { views(in: $0, of: type) }
        }
        func install() -> (NSSplitView, NSPopUpButton, NSView, ContentPreviewView, FinderMetadataView)? {
            let content = ContentPreviewView(), finder = FinderMetadataView(), results = NSScrollView()
            content.toggle.state = .on
            content.syncVisibility()
            let layout = SearchResultsPreviewView(results: results, finderMetadata: finder, contentPreview: content,
                                                  compact: true, preferences: preferences)
            window.contentView = layout
            layout.layoutSubtreeIfNeeded()
            guard let split = views(in: layout, of: NSSplitView.self).first,
                  let menu = views(in: split, of: NSPopUpButton.self).first(where: { $0.numberOfItems == 2 })
            else { return nil }
            return (split, menu, results, content, finder)
        }
        guard let (split, menu, results, content, finder) = install() else { return ["controls": false] }
        var result: [String: Bool] = ["defaultBelow": !split.isVertical && results.frame.minY == 0]
        result["noMatchUsesStatusHeight"] = close(split.arrangedSubviews[1].frame.height, 64) && results.frame.height > 240
        finder.toggle.performClick(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        result["finderDisclosure"] = finder.enabled && !finder.scroll.isHidden
        func pick(_ index: Int) {
            menu.selectItem(at: index)
            _ = NSApp.sendAction(menu.action!, to: menu.target, from: menu)
            window.contentView?.layoutSubtreeIfNeeded()
        }
        func resize(_ position: CGFloat) {
            split.setPosition(position, ofDividerAt: 0)
        }
        func close(_ actual: CGFloat, _ expected: CGFloat) -> Bool { abs(actual - expected) < 2 }
        resize(110)
        let height = split.arrangedSubviews[1].frame.height
        pick(0)
        result["right"] = split.isVertical && results.frame.maxX < split.arrangedSubviews[1].frame.minX
        resize(346)
        let width = split.arrangedSubviews[1].frame.width
        result["manualSizes"] = close(width, 293) && close(height, 209)
        pick(1)
        result["restoredHeight"] = close(split.arrangedSubviews[1].frame.height, height)
        pick(0)
        result["restoredWidth"] = close(split.arrangedSubviews[1].frame.width, width)
        result["controls"] = finder.toggle.window === window && content.toggle.window === window
        pick(1)
        window.setContentSize(NSSize(width: 640, height: 116))
        window.contentView?.layoutSubtreeIfNeeded()
        result["shortWindowMovesPreviewRight"] = split.isVertical && results.frame.height >= 115
        result["temporaryPlacementRetainsPreference"] = preferences.string(forKey: "resultPreview.quick.placement") == "below"
        window.setContentSize(NSSize(width: 390, height: 116))
        window.contentView?.layoutSubtreeIfNeeded()
        let collapse = views(in: split, of: NSButton.self).first { $0.accessibilityIdentifier() == "resultPreviewCollapse" }
        result["narrowWindowKeepsResults"] = !split.isVertical && collapse?.isHidden == false && results.frame.height > 78
        collapse?.performClick(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        result["narrowWindowCanExpand"] = split.arrangedSubviews[1].frame.height > 48 && finder.scroll.window === window
        finder.toggle.performClick(nil)
        content.toggle.state = .off
        content.syncVisibility()
        window.contentView?.layoutSubtreeIfNeeded()
        result["disabledPreviewIsOneRow"] = !split.isVertical && split.arrangedSubviews[1].frame.height < 37
            && close(finder.toggle.frame.midY, content.toggle.frame.midY)
        window.setContentSize(NSSize(width: 640, height: 320))
        content.toggle.state = .on
        content.syncVisibility()
        pick(0)
        result["savedMenuPreference"] = preferences.string(forKey: "resultPreview.quick.placement") == "right"
        if let (restored, _, _, _, _) = install() {
            result["savedPlacement"] = restored.isVertical
            result["savedWidth"] = close(restored.arrangedSubviews[1].frame.width, width)
        }
        return result
    }

    static func visualEvidence() throws -> [String: Bool] {
        guard #available(macOS 13, *) else { return ["legacyTextOnly": true] }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = root.appendingPathComponent("two-pages.pdf")
        let scan = root.appendingPathComponent("scan.pdf")
        let picture = root.appendingPathComponent("rotated.jpg")
        var pageBox = CGRect(x: 0, y: 0, width: 300, height: 240)
        guard let pdfContext = CGContext(pdf as CFURL, mediaBox: &pageBox, nil),
              let bitmap = CGContext(data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 800,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let image = bitmap.makeImage(),
              let destination = CGImageDestinationCreateWithURL(picture as CFURL, "public.jpeg" as CFString, 1, nil)
        else { return ["fixtures": false] }
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let fontKey = NSAttributedString.Key(rawValue: kCTFontAttributeName as String)
        for (index, text) in ["needle elsewhere", "find needle here"].enumerated() {
            pdfContext.beginPDFPage(nil)
            pdfContext.textPosition = index == 0 ? CGPoint(x: 20, y: 28) : CGPoint(x: 180, y: 165)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [fontKey: font]))
            CTLineDraw(line, pdfContext)
            pdfContext.endPDFPage()
        }
        pdfContext.closePDF()
        try FileManager.default.copyItem(at: pdf, to: scan)
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return ["fixtures": false] }

        func hit(_ url: URL, text: String, kind: String, label: String, fields: [String: Any]) -> Hit? {
            let path = url.path
            guard let source = ContentSourceGeneration.current(path, localOnly: true),
                  let position = DocumentPosition.fromValidated(["kind": kind, "line": 1].merging(fields) { _, rhs in rhs })
            else { return nil }
            let range = (text as NSString).range(of: "needle")
            let snippet = ContentSnippet(line: 1, text: text, label: "needle", termIndex: 1, criterionID: nil,
                                         binding: "excerptUTF16", range: range, prefixTruncated: false, suffixTruncated: false,
                                         matchTruncated: false, excerptSHA256: "", query: nil, documentPosition: position)
            var result = Hit(path: path, kind: "file", line: 1, size: nil, filesystemPath: path, archiveMembers: [], isDirectory: false)
            result.contentPreview = ContentPreview(status: "ready", sourceGeneration: source, encoding: label, snippets: [snippet], omitted: 0)
            return result
        }
        let region = [0.2, 0.3, 0.4, 0.2]
        guard let pdfHit = hit(pdf, text: "find needle here", kind: "pdfPage", label: "pdfkit-text-v1", fields: ["page": 2]),
              let ocrHit = hit(picture, text: "needle from OCR", kind: "imageOCR", label: "vision-ocr-text-v1",
                               fields: ["block": 1, "region": region, "confidence": 0.8]),
              // PDFKit zentriert die 300 × 240 pt auf dem 625 × 500 OCR-Raster.
              let scanHit = hit(scan, text: "needle from PDF OCR", kind: "pdfOCR", label: "pdfkit-vision-text-v1",
                                fields: ["page": 2, "block": 1, "region": [0.356, 0.404, 0.144, 0.048], "confidence": 0.8])
        else { return ["evidence": false] }
        let owner = HitListController()
        owner.hits = [pdfHit, ocrHit, scanHit]
        let dataSource = Rows(owner)
        owner.tableView.dataSource = dataSource
        owner.tableView.addTableColumn(NSTableColumn(identifier: .init("name")))
        owner.tableView.reloadData()
        let preview = owner.contentPreviewController
        preview.view.toggle.state = .on; preview.view.syncVisibility()
        let scroll = NSScrollView(); scroll.documentView = owner.tableView
        let layout = SearchResultsPreviewView(results: scroll, finderMetadata: owner.finderMetadataView,
                                              contentPreview: preview.view, compact: true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 340),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = layout
        defer { window.close() }

        owner.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        owner.refreshContentPreview()
        let pdfReady = wait { preview.view.graphicView.graphic != nil }
        let page = preview.view.graphicView.graphic
        let pdfPosition = page?.highlight ?? .zero
        var report = ["pdfPage": pdfReady && page?.position.page == 2,
                      "pdfMark": pdfPosition.minX > 0.65 && pdfPosition.maxX < 0.90 && pdfPosition.midY > 0.65,
                      "pdfText": preview.view.textView.string.contains("find needle here")]
        if report["pdfMark"] == false {
            FileHandle.standardError.write(Data("PDF-Markierung: \(pdfPosition)\n".utf8))
        }
        owner.tableView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        owner.refreshContentPreview()
        report["selectionClears"] = preview.view.graphicView.graphic == nil
        let pictureReady = wait { preview.view.graphicView.graphic != nil }
        let graphic = preview.view.graphicView.graphic
        layout.layoutSubtreeIfNeeded()
        report["imageRotation"] = pictureReady && graphic?.image.width == 120 && graphic?.image.height == 200
        report["imageMark"] = graphic?.highlight == CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.2)
        report["imageWarning"] = !preview.view.warningLabel.isHidden && preview.view.warningLabel.stringValue.contains("OCR")
        report["imageText"] = preview.view.textView.string.contains("needle from OCR")
        report["imageLayout"] = preview.view.graphicView.frame.width > 80 && preview.view.graphicView.frame.height >= 82

        owner.tableView.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        owner.refreshContentPreview()
        let scanReady = wait { preview.view.graphicView.graphic?.position.kind == "pdfOCR" }
        let scanMark = preview.view.graphicView.graphic?.highlight ?? .zero
        report["pdfOCRRegion"] = scanReady && abs(scanMark.minX - 0.2) < 0.01 && abs(scanMark.minY - 0.3) < 0.01
            && abs(scanMark.width - 0.3) < 0.01 && abs(scanMark.height - 0.1) < 0.01
        try Data("source replaced".utf8).write(to: scan, options: .atomic)
        report["sourceChangeClears"] = wait { preview.view.graphicView.graphic == nil && preview.view.textView.string.isEmpty }
        withExtendedLifetime(dataSource) {}
        return report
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
        if mode == "split-layout" {
            report = splitLayout()
        } else if mode == "visual-evidence" {
            report = try visualEvidence()
        } else if mode == "parse" {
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
