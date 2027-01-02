import AppKit

extension MainController {
    func restoreSearchSnapshot(_ snapshot: PreviousSearchSnapshot) {
        let query = snapshot.query
        setSearchRoots(query.roots)
        searchField.stringValue = query.pattern
        applyConfiguration(query.configuration)
        showSearchColumns(query.configuration, query: query.pattern)
        replaceSearchResults([])
        let input = ControlSearchInput(pattern: query.pattern, roots: query.roots, options: query.configuration)
        searchControl.imported(input)
        searchControl.run?.origin = "session"
        searchControl.run?.warningCount = snapshot.warningCount
        skippedCount = snapshot.warningCount
        let report = snapshot.report ?? .pending(configuration: input.object, state: "recorded")
        if ["failed", "cancelled"].contains(report.state) {
            searchControl.run?.state = report.state
            searchControl.run?.error = report.object["error"] as? String
        }
        searchReportController.accept(report)
        seenHitIdentities = Set(snapshot.source.map(\.identity))
        resultFilter.restore(snapshot)
        searchPhase = .restored(snapshot.note)
        exportStatus = nil
        refreshStatus()
    }
}
