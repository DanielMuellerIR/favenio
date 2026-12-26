import Foundation
import FavenioRust

/// Zentrale Sprachauflösung für macOS-Apps, Helfer und Headless-Proben.
/// Reihenfolge: FAVENIO_LANG → Bundle-Sprache (en.lproj/de.lproj inkl. macOS
/// App-Sprache) → POSIX-Umgebungsvariablen → Englisch.
enum L10n {
    private static let overrideCode: String? = {
        let explicit = ProcessInfo.processInfo.environment["FAVENIO_LANG"] ?? ""
        let code = primaryCode(explicit.trimmingCharacters(in: .whitespacesAndNewlines))
        return ["de", "en"].contains(code) ? code : nil
    }()

    private static let resolvedGerman: Bool = {
        if let overrideCode { return overrideCode == "de" }
        let env = ProcessInfo.processInfo.environment
        if Bundle.main.bundlePath.hasSuffix(".app"),
           let preferred = Bundle.main.preferredLocalizations.first,
           !preferred.isEmpty {
            return primaryCode(preferred) == "de"
        }
        for key in ["LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"] {
            if let raw = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                let first = key == "LANGUAGE"
                    ? String(raw.prefix { $0 != ":" }).trimmingCharacters(in: .whitespacesAndNewlines)
                    : raw
                if first.isEmpty { continue }
                return primaryCode(first) == "de"
            }
        }
        return false
    }()

    private static func primaryCode(_ value: String) -> String {
        value
            .lowercased()
            .split(omittingEmptySubsequences: false, whereSeparator: { $0 == "_" || $0 == "-" || $0 == "." || $0 == "@" })
            .first
            .map(String.init) ?? ""
    }

    static var isGerman: Bool { resolvedGerman }
    static var languageCode: String { resolvedGerman ? "de" : "en" }

    /// Synchronisiert die ermittelte UI-Sprache mit dem Rust-Kern und allen
    /// daraus gestarteten Python-Unterprozessen.
    static func syncCoreLanguage() {
        // Vor NSApplication.shared auch AppKits eigene Beschriftungen (z. B.
        // die Suchtaste für VoiceOver) umstellen. Die Argumentdomäne gilt
        // nur im aktuellen Prozess und ändert keine gespeicherte App-Sprache.
        if let overrideCode {
            let defaults = UserDefaults.standard
            var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments["AppleLanguages"] = [overrideCode]
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        languageCode.withCString { favenio_set_language($0) }
    }

    static func processEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        env["FAVENIO_LANG"] = languageCode
        return env
    }
}

func tr(_ de: String, _ en: String) -> String {
    L10n.isGerman ? de : en
}
