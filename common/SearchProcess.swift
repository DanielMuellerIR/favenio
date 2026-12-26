import Foundation
import CoreFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

#if os(macOS)
let searchDeliveryQueue = DispatchQueue.main
#else
let searchDeliveryQueue = DispatchQueue(label: "favenio.delivery")
#endif

struct SearchExit {
    let status: Int32
    let reason: Process.TerminationReason
    /// Der Grund eines Fehlschlags, wie der Kern ihn auf stderr genannt hat.
    var errorMessage: String? = nil
    /// Wie viele Objekte der Lauf überspringen musste.
    var warningCount: Int = 0
    var report: SearchReportSnapshot? = nil
}

/// Der Satz, den die Oberfläche bei einem gescheiterten Lauf zeigt.
///
/// Der Kern sagt auf stderr, WAS schiefging — „--metadata braucht exiftool,
/// das nicht gefunden wurde" etwa, oder „ungültiger regulärer Ausdruck".
/// Bis 0.27.1 hing stderr auf `nullDevice`, und beide Apps rieten
/// stattdessen: Die Haupt-App zeigte nur „Suche fehlgeschlagen.", die
/// Schnellsuche riet zu einer Neuinstallation, die nichts half.
func searchFailureText(_ exit: SearchExit) -> String {
    if let message = exit.errorMessage, !message.isEmpty {
        return tr("Suche fehlgeschlagen: ", "Search failed: ") + message
    }
    if exit.reason != .exit {
        return L10n.isGerman
            ? "Suche abgebrochen (Signal \(exit.status))."
            : "Search aborted (signal \(exit.status))."
    }
    return L10n.isGerman
        ? "Suche fehlgeschlagen (Status \(exit.status))."
        : "Search failed (exit status \(exit.status))."
}

/// Zusatz für die Fußzeile, wenn der Lauf Objekte überspringen musste.
///
/// Ohne ihn sieht ein Lauf, der ein kaputtes Archiv oder einen gesperrten
/// Ordner auslassen musste, genauso vollständig aus wie einer, der alles
/// gelesen hat.
func skippedNote(_ count: Int) -> String {
    switch count {
    case 0: return ""
    case 1: return tr(" · 1 Warnung", " · 1 warning")
    default: return L10n.isGerman ? " · \(count) Warnungen" : " · \(count) warnings"
    }
}

/// grep-Semantik des Python-Kerns: Nur ein REGULÄRER Exit 0 (Treffer) oder 1
/// (keine Treffer) ist normal. Ein Signal ist unabhängig von seiner Nummer ein
/// Fehler und muss in beiden Frontends sichtbar werden.
func searchExitIsError(_ status: Int32,
                       reason: Process.TerminationReason) -> Bool {
    reason != .exit || (status != 0 && status != 1)
}

/// Führt eine Suche BLOCKIEREND aus und liefert Treffer.
///
/// Nur für den Headless-Selbsttest. Beide Oberflächen streamen stattdessen
/// über `runSearchStreaming` — die Schnellsuche seit ihrer Live-Trefferliste
/// ebenfalls. Diese Fassung verwirft nämlich das Prozessende: Ein Fehler
/// (Exit 2) und ein Signalabbruch kommen hier genauso an wie „keine Treffer".
/// Genau das musste in beiden Frontends behoben werden; ein sichtbarer
/// Suchlauf gehört deshalb nicht auf diesen Weg zurück.
func runSearchSync(arguments: [String]) -> [Hit] {
    var hits: [Hit] = []
    _ = runSearchStreaming(arguments: arguments, onHit: { hits.append($0) }, onProgress: { _ in })
    return hits
}

/// Synchroner Adapter für Headless-Diagnosen; beide Oberflächen verwenden
/// SearchRunner direkt. Auf Main wird beim Warten die Queue weiter bedient.
func runSearchStreaming(arguments: [String],
                        onHit: ((Hit) -> Void)? = nil,
                        onProgress: @escaping (String) -> Void) -> SearchExit {
    let runner = SearchRunner()
    let done = DispatchSemaphore(value: 0)
    var result: SearchExit?
    runner.start(arguments: arguments, onBatch: { hits, progress in
        for hit in hits { onHit?(hit) }
        if let progress { onProgress(progress) }
    }, completion: { exit in result = exit; done.signal() })
    if Thread.isMainThread {
        while done.wait(timeout: .now()) != .success {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        }
    } else { done.wait() }
    return result!
}

/// Synchron — NUR für den Headless-Selbsttest und Werkzeuge. Auf dem
/// Main-Thread dreht die RunLoop weiter, bis die Completion da ist; die
/// Apps rufen das aus keiner Aktion, dort gilt `request()`.
func materializeHit(_ hit: Hit) -> URL? {
    var result: MaterializationOutcome?
    let done = DispatchSemaphore(value: 0)
    MaterializationManager.shared.request(hit) {
        result = $0
        done.signal()
    }
    if Thread.isMainThread {
        while done.wait(timeout: .now()) != .success {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        }
    } else {
        done.wait()
    }
    if case .ready(let url)? = result { return url }
    return nil
}

func cleanupMaterializedHits() {
    MaterializationManager.shared.cleanup()
}

/// Serialisiert Treffer zu JSONL (eine Zeile pro Treffer), im selben Format,
/// das `parseHit` wieder liest. Damit reicht die Schnellsuche ihre schon
/// gefundenen Treffer als Datei an die große GUI weiter, ohne den
/// (abgebrochenen) Suchlauf-Rohstrom zu brauchen.
func jsonlData(for hits: [Hit]) -> Data {
    (try? rustExportData(for: hits, format: .jsonl)) ?? Data()
}

/// Nur die echten Zusatztasten eines Tastendrucks.
///
/// Caps Lock, Zehnerblock und das Funktionsbit hängen je nach Tastatur mit
/// dran und dürfen ein Kürzel nicht entwerten. Steht EINMAL hier: Die
/// Haupt-App normalisierte, die Schnellsuche prüfte gar nicht — dort lösten
/// deshalb auch ⇧⎋ und ⌥⎋ Abbruch beziehungsweise Beenden aus.
