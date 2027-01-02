// Nach dem Bau mit "swift tests/macos_accessibility_probe.swift" aufrufen.
// Liest nur die vier selbst gestarteten Testfenster. Kein Freigabedialog.
import AppKit
import ApplicationServices

guard AXIsProcessTrusted() else {
    print("AX SKIP — keine bestehende Freigabe für Bedienungshilfen")
    exit(77)
}

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}

func controlsAreAccessible(_ app: AXUIElement, language: String) -> Bool {
    var found = Set<String>()
    func visit(_ element: AXUIElement, depth: Int) {
        guard depth < 14, found.count < 3,
              let role = attribute(element, kAXRoleAttribute) as? String,
              !["AXTable", "AXOutline", "AXMenu", "AXList", "AXBrowser", "AXGrid"].contains(role)
        else { return }
        let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        if let identifier = attribute(element, kAXIdentifierAttribute) as? String,
           attribute(element, kAXEnabledAttribute) as? Bool == true {
            switch (identifier, role) {
            case ("searchTextMode", "AXRadioGroup"):
                let labels = children.flatMap { child in
                    [kAXDescriptionAttribute, kAXTitleAttribute].compactMap { attribute(child, $0) as? String }
                }
                if children.count == 4, labels.contains("Name"), labels.contains(language == "de" ? "Inhalt" : "Content") {
                    found.insert(identifier)
                }
            case ("searchArchives", "AXCheckBox"), ("resultPathFilter", "AXTextField"):
                found.insert(identifier)
            default: break
            }
        }
        for child in children { visit(child, depth: depth + 1) }
    }
    for window in attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] { visit(window, depth: 0) }
    return found.count == 3
}

func check(_ variant: String, language: String) throws -> Bool {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: output) }
    let binary = variant == "Main" ? "Favenio" : "FavenioQuick"
    let process = Process()
    process.executableURL = URL(fileURLWithPath:
        ".build/selftests/Favenio\(variant)SelfTest.app/Contents/MacOS/\(binary)")
    process.arguments = ["--inspect-layout", output.path]
    var environment = ProcessInfo.processInfo.environment
    environment["FAVENIO_LANG"] = language
    environment.removeValue(forKey: "FAVENIO_TEST_LIVE_FINDER")
    process.environment = environment
    try process.run()
    let deadline = ProcessInfo.processInfo.systemUptime + 90
    var passed = false
    while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
        if !passed {
            passed = controlsAreAccessible(AXUIElementCreateApplication(process.processIdentifier), language: language)
        }
        Thread.sleep(forTimeInterval: 0.04)
    }
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
    return passed && process.terminationReason == .exit && process.terminationStatus == 0
}

for language in ["de", "en"] {
    for variant in ["Main", "Quick"] {
        guard try check(variant, language: language) else {
            print("AX FEHLER", variant, language)
            exit(1)
        }
        print("AX OK", variant, language)
    }
}
