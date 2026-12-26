import Foundation

final class ContentPreviewLoad {
    enum Outcome { case ready(ContentPreview), sourceChanged, failed(String) }
    private var run: RustActionRun?
    private var completion: ((Outcome) -> Void)?
    private var closed = false
    var isLoading: Bool { !closed && completion != nil }

    func cancel() {
        closed = true; completion = nil
        run?.cancel(); run = nil
    }
    private func finish(_ outcome: Outcome) {
        guard !closed else { return }
        let callback = completion
        cancel()
        callback?(outcome)
    }
    func start(hit: Hit, queryIndex: Int, occurrence: Int, context: Bool, localOnly: Bool,
               cli: String, completion: @escaping (Outcome) -> Void) {
        guard !closed else { return }
        self.completion = completion
        let operation = RustActionRun()
        run = operation
        operation.start([
            "operation": "preview", "python": pythonPath, "script": cli,
            "localOnly": localOnly, "queryIndex": queryIndex, "occurrence": occurrence, "context": context,
        ], hits: [hit], materializer: .shared, receive: { [weak self] event in
            if let message = event["error"] as? String {
                let isSourceChanged = (event["sourceChanged"] as? Bool == true)
                    || message == "Quelle verändert. Bitte neu suchen."
                    || message == "Source changed. Please search again."
                self?.finish(isSourceChanged ? .sourceChanged : .failed(message))
            } else if let preview = ContentPreview.parse(event["result"], contentEncoding: hit.contentEncoding) {
                self?.finish(.ready(preview))
            }
        }, finished: { [weak self] in
            self?.finish(.failed(tr("Fundstelle konnte nicht geladen werden.", "Match context could not be loaded.")))
        })
    }
    deinit { run?.cancel() }
}
