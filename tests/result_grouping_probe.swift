import AppKit

enum ResultGroupingProbe {
    final class LiveOwner: HitListController, NSTableViewDataSource {
        func numberOfRows(in tableView: NSTableView) -> Int { resultTableRowCount }
    }
    final class HeaderRows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let owner: LiveOwner
        init(_ owner: LiveOwner) { self.owner = owner }
        func numberOfRows(in tableView: NSTableView) -> Int { owner.resultTableRowCount }
        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
            owner.resultGrouping.projection.group(at: row) != nil
        }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 24 }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            owner.resultGrouping.header(at: row) ?? NSTextField(labelWithString: "normal")
        }
    }
    static func hit(_ path: String, members: [String] = [], bytes: [Data] = [], directory: Bool = false) -> Hit {
        Hit(path: ([path] + members).joined(separator: "!/"), kind: members.isEmpty ? "file" : "member",
            line: nil, size: 5, filesystemPath: path, archiveMembers: members,
            archiveMemberBytes: bytes.map { $0.base64EncodedString() }, isDirectory: directory)
    }
    static func run(_ arguments: [String]) throws {
        let mode = arguments.dropFirst().first ?? "roundtrip"
        var report: [String: Any] = [:]
        switch mode {
        case "merge":
            for ascending in [true, false] {
                let compare: ((Int, Int), (Int, Int)) -> Bool = { ascending ? $0.0 < $1.0 : $0.0 > $1.0 }
                var values: [(Int, Int)] = []
                let all = (0..<1000).map { (($0 * 37) % 41, $0) }
                for start in stride(from: 0, to: all.count, by: 23) {
                    values = mergingSortedValues(values, Array(all[start..<min(start+23, all.count)]), using: compare)
                }
                let expected = all.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : compare($0, $1) }
                report[ascending ? "ascendingStable" : "descendingStable"] = zip(values, expected).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            }
        case "header-layout":
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            let owner = LiveOwner(), table = owner.tableView
            for index in 0..<3 {
                let column = NSTableColumn(identifier: .init("column-\(index)"))
                column.width = 300; table.addTableColumn(column)
            }
            table.columnAutoresizingStyle = .noColumnAutoresizing
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 180))
            scroll.hasHorizontalScroller = true; scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay; scroll.autohidesScrollers = false
            scroll.documentView = table
            let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = scroll
            owner.hits = (0..<20).map { hit("/root/folder-\($0)-" + String(repeating: "long-", count: 100) + "/a.txt") }
            owner.resultGrouping.setMode(.folder)
            let rows = HeaderRows(owner)
            table.dataSource = rows; table.delegate = rows; table.reloadData()
            window.contentView!.layoutSubtreeIfNeeded()
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let row = table.rowView(atRow: 0, makeIfNecessary: true)!
            let header = descendants(row).first { $0 is ResultGroupHeaderView }!
            func countVisible(_ name: String) -> Bool {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
                header.layoutSubtreeIfNeeded()
                let count = descendants(header).compactMap { $0 as? NSTextField }.first { $0.stringValue == tr("1 Treffer", "1 match") }!
                let frame = count.convert(count.bounds, to: table)
                report[name + "CountFrame"] = NSStringFromRect(frame)
                report[name + "Visible"] = NSStringFromRect(table.visibleRect)
                let right = min(table.visibleRect.maxX, scroll.verticalScroller!.convert(scroll.verticalScroller!.bounds, to: table).minX)
                report[name + "FillsWidth"] = abs(frame.maxX - right) < 1
                return frame.minX >= table.visibleRect.minX && frame.maxX <= right
            }
            report["overlayStyle"] = scroll.scrollerStyle == .overlay
            report["verticalOverflow"] = table.bounds.height > scroll.contentView.bounds.height && scroll.verticalScroller?.isEnabled == true
            report["countVisible"] = countVisible("initial")
            let initialX = scroll.contentView.bounds.minX
            scroll.contentView.scroll(to: NSPoint(x: 200, y: 0))
            NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            report["clipMoved"] = initialX == 0 && scroll.contentView.bounds.minX == 200
            report["horizontalScroll"] = countVisible("scrolled")
            scroll.setFrameSize(NSSize(width: 380, height: 180))
            NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: scroll.contentView)
            report["resize"] = countVisible("resized")
            scroll.scrollerStyle = .legacy
            window.contentView!.layoutSubtreeIfNeeded()
            NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: scroll.contentView)
            report["legacyScrollers"] = countVisible("legacy")
            report["compactToolbar"] = owner.resultGrouping.view.fittingSize.width <= 496
            weak var released: NSView?
            autoreleasepool {
                var transient = owner.resultGrouping.header(at: 0)
                let parent = NSView()
                parent.addSubview(transient!)
                transient!.removeFromSuperview()
                released = transient; transient = nil
            }
            report["headerReleased"] = released == nil
            weak var attached: NSView?
            autoreleasepool {
                let parent = NSView()
                var transient = owner.resultGrouping.header(at: 0)
                parent.addSubview(transient!)
                attached = transient; transient = nil
            }
            report["attachedHeaderReleased"] = attached == nil
            report["backgroundOnly"] = !window.isVisible
            window.close()
        case "chain-view":
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            let long = hit("/root/source!.zip", members: (0..<32).map { "stage-\($0)-" + String(repeating: "x", count: 5000) })
            let alert = makeArchiveChainAlert(for: long)
            alert.layout()
            let scroll = alert.accessoryView as! NSScrollView
            let text = scroll.documentView as! NSTextView
            report["boundedWindow"] = alert.window.frame.height <= NSScreen.main!.visibleFrame.height
                && alert.window.frame.width <= NSScreen.main!.visibleFrame.width
            report["scrollableSelection"] = scroll.hasVerticalScroller && text.isSelectable && !text.isEditable
            report["stages"] = text.string.contains(tr("Archivstufe 31:", "Archive level 31:")) && text.string.contains(tr("Treffer: stage-31-", "Hit: stage-31-"))
                && text.string.contains("…") && text.string.utf8.count < 140_000
        case "controller":
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            let owner = LiveOwner()
            owner.tableView.dataSource = owner
            owner.tableView.addTableColumn(NSTableColumn(identifier: .init("name")))
            let error = resultGroupingListSelfTest(owner)
            report["controller"] = error == nil
            if let error { fputs(error + "\n", stderr) }
        case "roundtrip":
            let hits = [hit("/root/b/a.txt"), hit("/root/a/b.TXT"), hit("/root/noext"),
                        hit("/root/d.txt", directory: true), hit("/root/a.zip", members: ["docs/c.txt"])]
            for mode in ResultGroupingMode.allCases {
                let projection = ResultProjection(hits: hits, mode: mode, root: "/root")
                report[mode.rawValue] = projection.displayedHitCount == hits.count
                    && Set((0..<projection.rowCount).compactMap { projection.hitIndex(at: $0) }) == Set(hits.indices)
                    && hits.indices.allSatisfy { projection.tableRow(for: $0).flatMap { projection.hitIndex(at: $0) } == $0 }
                let collapsed = ResultProjection(hits: hits, mode: mode,
                    collapsed: Set(projection.groups.map { $0.key }), root: "/root")
                report[mode.rawValue + "Collapse"] = mode == .none || (collapsed.rowCount == projection.groups.count
                    && collapsed.displayedHitCount == 0 && hits.indices.allSatisfy { collapsed.tableRow(for: $0) == nil })
                report[mode.rawValue + "Headers"] = (0..<projection.rowCount).allSatisfy {
                    projection.group(at: $0) == nil || projection.hitIndex(at: $0) == nil
                }
            }
            let projection = ResultProjection(hits: hits, mode: .fileExtension)
            report["extensionCase"] = projection.groups.first { $0.title == ".txt" }?.hitIndices.count == 3
            report["invalidRows"] = projection.hitIndex(at: -1) == nil && projection.hitIndex(at: 999) == nil
                && projection.tableRow(for: -1) == nil && projection.tableRow(for: 999) == nil
        case "identity":
            let hits = [hit("/root/source.zip", members: ["a.zip!/folder/x.txt"]),
                        hit("/root/source.zip", members: ["a.zip", "folder/x.txt"]),
                        hit("/root/source.zip", members: ["bad-�/x.txt"], bytes: [Data([98,97,100,45,255,47,120,46,116,120,116])]),
                        hit("/root/source.zip", members: ["bad-�/x.txt"], bytes: [Data([98,97,100,45,254,47,120,46,116,120,116])]),
                        hit("/root/source.zip", members: ["é/x.txt"]),
                        hit("/root/source.zip", members: ["e\u{301}/x.txt"]),
                        hit("/root/source.zip", members: ["\u{feff}folder/x.txt"]),
                        hit("/root/source.zip", members: ["folder/x.txt"])]
            let folders = ResultProjection(hits: hits, mode: .folder)
            report["distinctFolders"] = folders.groups.count == hits.count
            report["originalIdentities"] = (0..<folders.rowCount).compactMap { folders.hitIndex(at: $0) }
                .map { hits[$0].identity }.count == Set(hits.map { $0.identity }).count
            let archives = ResultProjection(hits: hits + [hit("/root/outside.txt")], mode: .archive)
            report["structuredOuter"] = archives.groups.count == 2
                && archives.groups.first { $0.key.components == [Data("/root/source.zip".utf8)] }?.hitIndices.count == 8
            let rawPaths = [Data("/tmp/".utf8) + Data([255]) + Data("/a.txt".utf8),
                            Data("/tmp/".utf8) + Data([254]) + Data("/b.txt".utf8)]
            let rawHits = rawPaths.map { raw -> Hit in
                var value = hit(String(decoding: raw, as: UTF8.self))
                value.filesystemPathBytes = raw
                return value
            } + [hit("/tmp/é/a.txt"), hit("/tmp/e\u{301}/b.txt"), hit("/a.txt")]
            let rawFolders = ResultProjection(hits: rawHits, mode: .folder)
            report["rawFilesystemFolders"] = rawFolders.groups.count == rawHits.count
            report["rootFolderKey"] = rawFolders.groups.contains { $0.key.components == [Data("/".utf8)] }
            let collapsedKey = rawFolders.groups.first { $0.hitIndices.contains(0) }!.key
            let collapsedRaw = ResultProjection(hits: rawHits, mode: .folder, collapsed: [collapsedKey])
            report["independentRawCollapse"] = collapsedRaw.tableRow(for: 0) == nil
                && (1..<rawHits.count).allSatisfy { collapsedRaw.tableRow(for: $0) != nil }
            let longDirectory = "/fixture/" + String(repeating: "directory/", count: 12)
            let filesystemIdentities = (0..<1024).map {
                hit(longDirectory + String(format: "%04d.txt", $0)).identity
            }
            report["longCommonPrefix"] = Set(filesystemIdentities.map(\.hashValue)).count > 1000
            let visiblePath = longDirectory + "Bericht.txt"
            let legacy = HitIdentity(filesystemPath: visiblePath, archiveMembers: [])
            let bytewise = HitIdentity(filesystemPath: visiblePath, archiveMembers: [],
                                       filesystemPathBytes: Data(visiblePath.utf8))
            report["equalAcrossWireVersions"] = legacy == bytewise && Set([legacy, bytewise]).count == 1
        case "stream":
            let hits = (0..<100_000).map { hit("/root/folder-\($0 % 100)/file-\($0).txt") }
            let batchSize = 2_500
            let root = "/root"
            let collapsed = Set(RustHits.groups(for: hits, mode: .folder, root: root).prefix(10).map(\.key))
            let start = ProcessInfo.processInfo.systemUptime
            var streamed = ResultProjection(hits: [], mode: .folder, collapsed: collapsed, root: root)
            for head in stride(from: 0, to: hits.count, by: batchSize) {
                streamed.append(Array(hits[head..<min(head + batchSize, hits.count)]))
            }
            report["streamSeconds"] = ProcessInfo.processInfo.systemUptime - start
            let baselineStart = ProcessInfo.processInfo.systemUptime
            var full = ResultProjection(hits: [], mode: .folder)
            for end in stride(from: batchSize, through: hits.count, by: batchSize) {
                full = ResultProjection(hits: Array(hits.prefix(end)), mode: .folder, collapsed: collapsed, root: root)
            }
            report["rebuildSeconds"] = ProcessInfo.processInfo.systemUptime - baselineStart
            report["identicalRows"] = streamed.rowCount == full.rowCount
                && (0..<full.rowCount).allSatisfy {
                    streamed.hitIndex(at: $0) == full.hitIndex(at: $0)
                    && streamed.group(at: $0)?.key == full.group(at: $0)?.key
                }
            report["identicalInverse"] = hits.indices.allSatisfy { streamed.tableRow(for: $0) == full.tableRow(for: $0) }
        case "sorted-stream":
            var raw = hit("/root/�/raw.txt")
            raw.filesystemPathBytes = Data("/root/".utf8) + Data([255]) + Data("/raw.txt".utf8)
            let hits = ["b2/zzz.txt", "a/c.txt", "b10/a.txt", "b2/a.txt", "é/e.txt", "e\u{301}/d.txt",
                        "b10", "b10/b.txt", "b02/p.md"].map { hit("/root/" + $0) } + [raw]
            for mode in [ResultGroupingMode.folder, .fileExtension, .archive] {
                for ascending in [true, false] {
                    let compare: (Hit, Hit) -> Bool = { compareHits($0, $1, key: "name", ascending: ascending) }
                    let groups = RustHits.groups(for: hits, mode: mode, root: "/root")
                    let collapsed = Set(groups.dropFirst().prefix(1).map(\.key))
                    var partial: [Hit] = []
                    var projection = ResultProjection(hits: [], mode: mode, collapsed: collapsed, root: "/root")
                    for i in stride(from: 0, to: hits.count, by: 2) {
                        let fresh = hits[i..<min(i + 2, hits.count)].sorted(by: compare)
                        var old = Array(repeating: 0, count: partial.count)
                        var new = Array(repeating: 0, count: fresh.count)
                        partial = mergeOrderedValues(partial, fresh, using: compare) { index, isNew, position in
                            if isNew { new[index] = position } else { old[index] = position }
                        }
                        projection.merge(fresh, oldPositions: old, newPositions: new)
                    }
                    let expected = hits.sorted(by: compare)
                    let rebuilt = ResultProjection(hits: expected, mode: mode, collapsed: collapsed, root: "/root")
                    report[mode.rawValue + String(ascending)] = partial == expected && projection.rowCount == rebuilt.rowCount
                        && expected.indices.allSatisfy { projection.tableRow(for: $0) == rebuilt.tableRow(for: $0) }
                        && zip(projection.groups, rebuilt.groups).allSatisfy { $0.key == $1.key && $0.hitIndices == $1.hitIndices }
                }
            }
        case "large":
            let hits = (0..<100_000).map { hit("/root/folder-\($0 % 100)/file-\($0).txt") }
            let start = ProcessInfo.processInfo.systemUptime
            let projection = ResultProjection(hits: hits, mode: .folder, root: "/root")
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            report["fullCount"] = projection.groups.count == 100 && projection.rowCount == 100_100
                && projection.displayedHitCount == 100_000
            report["inverse"] = hits.indices.allSatisfy { projection.tableRow(for: $0).flatMap { projection.hitIndex(at: $0) } == $0 }
            report["seconds"] = elapsed
        default: exit(2)
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
        if report.values.contains(where: { ($0 as? Bool) == false }) { exit(1) }
    }
}
