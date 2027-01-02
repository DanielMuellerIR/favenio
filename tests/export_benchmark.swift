// Identische Eingabe für beide Varianten. Die aufrufende Messung prüft
// die vollständige Datei außerhalb des gemessenen Intervalls.
import Foundation
import Darwin

enum ExportBenchmark {
    static func run(_ arguments: [String]) throws {
        guard arguments.count == 4, let format = HitExportFormat(rawValue: arguments[1]),
              ["before", "after"].contains(arguments[3]) else { exit(2) }
        let hits = (0..<100000).map { index in
            Hit(path: "/fixture/folder/file-\(index).txt", kind: "file", line: nil,
                size: 1000, filesystemPath: "/fixture/folder/file-\(index).txt",
                archiveMembers: [], isDirectory: false,
                modified: 1725500000, created: 1725400000)
        }
        let output = URL(fileURLWithPath: arguments[2])
        let start = ProcessInfo.processInfo.systemUptime
        var last = start
        var maxDelay = 0.0
        var ticks = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            maxDelay = max(maxDelay, now - last - 0.005)
            last = now
            ticks += 1
        }
        var completed = false
        var elapsed = 0.0
        let writer = arguments[3] == "before" ? ExportWriter(operation: {
            try exportData(for: $0, format: $1).write(to: $2, options: .atomic)
        }) : ExportWriter()
        writer.write(hits, format: format, to: output) { result in
            if case .failure(let error) = result { fatalError(error.localizedDescription) }
            elapsed = ProcessInfo.processInfo.systemUptime - start
            completed = true
        }
        while (!completed || ticks == 0) && ProcessInfo.processInfo.systemUptime - start < 120 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        }
        timer.invalidate()
        precondition(completed && ticks > 0)
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        let report: [String: Any] = ["format": format.rawValue, "hits": hits.count,
            "seconds": elapsed, "rss": usage.ru_maxrss, "max_delay": maxDelay,
            "bytes": attributes[.size]!, "ticks": ticks]
        print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
    }
}
