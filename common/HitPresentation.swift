enum GermanHitPresentation {
    static let fieldNames = [
        "name": tr("Name", "Name"), "extension": tr("Endung", "Extension"), "relativePath": tr("Pfad", "Path"),
        "content": tr("Inhalt", "Content"), "metadata": tr("Metadaten", "Metadata"), "size": tr("Größe", "Size"),
        "modified": tr("Geändert", "Modified"), "created": tr("Erstellt", "Created"), "width": tr("Breite", "Width"), "height": tr("Höhe", "Height"),
        "finderTags": tr("Finder-Tags", "Finder Tags"), "finderComment": tr("Finder-Kommentar", "Finder Comment"),
    ]

    static func describesLocation(_ evidence: CriterionEvidence) -> Bool {
        evidence.field == "content" || evidence.field == "metadata"
    }

    static func describe(_ evidence: CriterionEvidence) -> String {
        let place = evidence.documentPosition.map { " " + $0.title }
            ?? evidence.line.map { L10n.isGerman ? " Zeile \($0)" : " line \($0)" } ?? ""
        let metadata = evidence.metadataField.map { " \($0)" } ?? ""
        let value = evidence.field == "content" && evidence.negated
            ? (L10n.isGerman ? "ohne „" + evidence.value + "“" : "without \"" + evidence.value + "\"")
            : evidence.value
        return (fieldNames[evidence.field] ?? evidence.field) + place + metadata + ": "
            + value + (evidence.valueTruncated ? "…" : "")
    }
}

extension Hit {
    var locationText: String {
        if terms.count > 1 {
            let lines = terms.compactMap { term in
                term.line.map { term.documentPosition?.title ?? String($0) }
            }
            if lines.count == terms.count { return lines.joined(separator: ", ") }
            let values = terms.compactMap { term in
                term.field.map { $0 + ": " + (term.value ?? "") }
            }
            if values.count == terms.count { return values.joined(separator: " | ") }
        }
        if let field, let value { return field + ": " + value }
        if let documentPosition { return documentPosition.title }
        if let line { return String(line) }
        let locations = criteriaEvidence.filter(GermanHitPresentation.describesLocation)
        let facts = criteriaEvidence.filter { !GermanHitPresentation.describesLocation($0) }
        var descriptions = (locations + facts).prefix(3).map(GermanHitPresentation.describe)
        if criteriaEvidence.count > 3 {
            let remaining = criteriaEvidence.count - 3
            descriptions.append(L10n.isGerman ? "+\(remaining) weitere" : "+\(remaining) more")
        }
        return descriptions.joined(separator: " | ")
    }
}
