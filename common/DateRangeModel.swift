import Foundation
import CoreFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct DateRangeSpec: Equatable {
    let kind: String
    let timeZone: String
    var preset: String? = nil
    var lower: String? = nil
    var upper: String? = nil
    static let presets = ["today", "last7CalendarDays", "thisMonth"]
    static let titles = [
        "today": tr("Heute", "Today"),
        "last7CalendarDays": tr("Letzte sieben Kalendertage", "Last 7 Calendar Days"),
        "thisMonth": tr("Dieser Monat", "This Month"),
    ]
    var object: [String: Any] {
        var value: [String: Any] = ["kind": kind, "timeZone": timeZone]
        if let preset { value["preset"] = preset }
        if let lower { value["lower"] = lower }
        if let upper { value["upper"] = upper }
        return value
    }
    var title: String { preset.flatMap { Self.titles[$0] } ?? tr("Fester Zeitraum", "Fixed Date Range") }
    static func parse(_ value: Any) -> Self? {
        guard RustConfiguration.value("dateRangeValid", ["value": value]) == true else { return nil }
        return fromValidatedObject(value)
    }
    static func fromValidatedObject(_ value: Any) -> Self? {
        guard let object = value as? [String: Any], let kind = object["kind"] as? String,
              let zone = object["timeZone"] as? String else { return nil }
        return Self(kind: kind, timeZone: zone, preset: object["preset"] as? String,
                    lower: object["lower"] as? String, upper: object["upper"] as? String)
    }

}

enum DateRangeTransport {
    static let maximumBytes = 65_536
    static func hasDuplicateKeys(_ data: Data) -> Bool {
        return RustConfiguration.hasDuplicateKeys(data)
    }
    static func text(_ object: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), data.count <= maximumBytes else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    static func ranges(_ text: String) -> [String: DateRangeSpec]? {
        guard let values: [String: Any] = RustConfiguration.value("dateRanges", ["text": text]) else { return nil }
        let ranges = values.compactMapValues(DateRangeSpec.fromValidatedObject)
        return ranges.count == values.count ? ranges : nil
    }
    static func integer(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite,
              n.doubleValue.rounded() == n.doubleValue, abs(n.doubleValue) < Double(Int.max) else { return nil }
        return n.intValue
    }
    static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }
    static func isISO(_ value: Any?) -> Bool {
        guard let text = value as? String else { return false }
        return RustConfiguration.value("dateISO", ["text": text]) == true
    }
    static func resolution(_ value: Any) -> Data? {
        guard let validated: String = RustConfiguration.value("dateResolution", ["proof": value]),
              let proof = preservedJSONObject(Data(validated.utf8)),
              let canonical = text(proof) else { return nil }
        return Data(canonical.utf8)
    }
    static func bound(_ data: Data, to configuration: SearchConfiguration) -> Bool {
        guard !hasDuplicateKeys(data), let proof = preservedJSONObject(data) else { return false }
        return RustConfiguration.value("dateBound",
            ["proof": proof, "options": RustConfiguration.options(configuration.queryItems)]) == true
    }
    static func referenceNow() -> String {
        return RustConfiguration.value("dateNow") ?? ""
    }
    static func referenceArguments(_ text: String?) -> [String] { text.map { ["--date-reference-time=" + $0] } ?? [] }
    static func frozenArguments(_ data: Data?) -> [String] { data.map { ["--date-resolution-json=" + String(decoding: $0, as: UTF8.self)] } ?? [] }
    static func criteriaHasRanges(_ text: String?) -> Bool {
        guard let text else { return false }
        return RustConfiguration.feature("dateRanges", options: [URLQueryItem(name: "criteria", value: text)])
    }
}
