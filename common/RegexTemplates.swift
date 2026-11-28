struct RegexTemplate {
    let name: String
    let category: String
    let regex: String
    let example: String
}

let regexTemplates: [RegexTemplate] = {
    let entries = RustConfiguration.catalog["regexTemplates"] as? [[String: String]] ?? []
    return entries.compactMap { entry in
        guard let name = entry["name"], let category = entry["category"],
              let regex = entry["regex"], let example = entry["example"] else { return nil }
        return RegexTemplate(name: name, category: category, regex: regex, example: example)
    }
}()
