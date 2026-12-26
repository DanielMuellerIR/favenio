import Foundation

final class ResultFilterRun {
    let runner = RustActionRun()
    func cancel() { runner.cancel() }
    func stopForTermination(deadline: TimeInterval) { runner.stopForTermination(deadline: deadline) }

    func start(_ hits: [Hit], query: String, root: String?, dateReferenceTime: String? = nil, frozenDateResolution: Data? = nil,
               onDateResolution: @escaping (Data) -> Void = { _ in },
               completion: @escaping (Set<HitIdentity>?, String?) -> Void) {
        guard let cli = findCLI() else {
            searchDeliveryQueue.async { completion(nil, tr("Der Suchkern wurde nicht gefunden.", "The search engine was not found.")) }
            return
        }
        var options: [String: Any] = ["operation": "filter", "python": pythonPath, "script": cli, "criteria": query]
        if let root { options["root"] = root }
        if let dateReferenceTime { options["reference"] = dateReferenceTime }
        if let frozenDateResolution { options["resolution"] = preservedJSONObject(frozenDateResolution) }
        var accepted: Set<HitIdentity>?
        var error: String?
        runner.start(options, hits: hits, receive: { event in
            switch event["kind"] as? String {
            case "dateResolution":
                if let value = event["result"], let proof = DateRangeTransport.text(value) { onDateResolution(Data(proof.utf8)) }
            case "result":
                if let fields = event["result"] as? [[String: Any]] {
                    accepted = Set(fields.compactMap(rustResultIdentity))
                }
            default: error = event["error"] as? String
            }
        }, finished: {
            completion(accepted, error ?? (accepted == nil ? tr("Ansichtsfilter abgebrochen oder fehlgeschlagen.", "View filter cancelled or failed.") : nil))
        })
    }
}

private func rustResultIdentity(_ fields: [String: Any]) -> HitIdentity? {
    guard let path = fields["filesystemPath"] as? String,
          let members = fields["archiveMembers"] as? [String],
          let bytes = fields["archiveMemberBytes"] as? [String] else { return nil }
    return HitIdentity(filesystemPath: path, archiveMembers: members, archiveMemberBytes: bytes,
                       filesystemPathBytes: (fields["filesystemPathBytes"] as? String).flatMap { Data(base64Encoded: $0) })
}
