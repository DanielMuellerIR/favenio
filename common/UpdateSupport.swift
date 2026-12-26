import AppKit
import Sparkle

/// Erzeugt pro App-Prozess genau einen langlebigen Sparkle-Controller.
/// Die aufrufenden Controller halten ihn als Feld über die gesamte Laufzeit.
func makeUpdaterController() -> SPUStandardUpdaterController {
    #if FAVENIO_SELFTEST
    let startingUpdater = false
    #else
    let startingUpdater = true
    #endif
    return SPUStandardUpdaterController(
        startingUpdater: startingUpdater,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )
}

/// Verdrahtet „Nach Updates suchen …" direkt auf Sparkle. Dadurch validiert
/// Sparkle den Eintrag auch während einer laufenden Suche oder Installation.
func installUpdateMenuItem(
    updaterController: SPUStandardUpdaterController
) {
    guard let appMenu = NSApp.mainMenu?.item(at: 0)?.submenu else { return }
    let identifier = NSUserInterfaceItemIdentifier("Favenio.CheckForUpdates")

    if let existing = appMenu.items.first(where: {
        $0.identifier == identifier
    }) {
        existing.action =
            #selector(SPUStandardUpdaterController.checkForUpdates(_:))
        existing.target = updaterController
        return
    }

    let item = NSMenuItem(
        title: tr("Nach Updates suchen …", "Check for Updates…"),
        action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
        keyEquivalent: ""
    )
    item.identifier = identifier
    item.target = updaterController

    let quitIndex = appMenu.items.firstIndex(where: {
        $0.action == #selector(NSApplication.terminate(_:))
    }) ?? appMenu.items.count
    appMenu.insertItem(item, at: quitIndex)
    appMenu.insertItem(.separator(), at: quitIndex + 1)
}

#if !FAVENIO_SELFTEST
func checkProductBundle(identifier: String, appName: String, helpers: [String]) -> Int32 {
    if let error = productBundleIssue(identifier: identifier, appName: appName, helpers: helpers) {
        fputs(tr("BUNDLE FEHLER: ", "BUNDLE ERROR: ") + "\(error)\n", stderr)
        return 1
    }
    print("BUNDLE OK — \(identifier)")
    return 0
}

private func productBundleIssue(identifier: String, appName: String, helpers: [String]) -> String? {
    let info = Bundle.main.infoDictionary ?? [:]
    guard Bundle.main.bundleIdentifier == identifier,
          info["CFBundleShortVersionString"] as? String == favenioVersion else {
        return tr("unerwartete Bundle-ID oder Produktversion", "unexpected bundle ID or product version")
    }
    let files = FileManager.default
    guard let core = Bundle.main.path(forResource: "favenio", ofType: "py"),
          files.isReadableFile(atPath: core),
          let icon = info["CFBundleIconFile"] as? String,
          Bundle.main.url(forResource: icon, withExtension: "icns") != nil else {
        return tr("Suchkern oder App-Icon fehlt im App-Bundle", "search engine or app icon missing from app bundle")
    }
    let helperDirectory = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
    for helper in helpers {
        guard files.isExecutableFile(atPath: helperDirectory.appendingPathComponent(helper).path) else {
            return tr("Helfer fehlt oder ist nicht ausführbar: ", "helper is missing or not executable: ") + helper
        }
    }
    guard let feed = info["SUFeedURL"] as? String,
          let feedURL = URL(string: feed),
          let scheme = feedURL.scheme, ["https", "http"].contains(scheme),
          feedURL.host != nil else {
        return tr("Sparkle-Feed ist keine gültige HTTP(S)-URL", "Sparkle feed is not a valid HTTP(S) URL")
    }
    if let expectedFeed = ProcessInfo.processInfo.environment["FAVENIO_EXPECTED_UPDATE_FEED"],
       feed != expectedFeed {
        return tr("Sparkle-Feed im Bundle weicht vom gewählten Update-Feed ab", "Sparkle feed in bundle differs from selected update feed")
    }
    guard info["SUPublicEDKey"] as? String == favenioSparklePublicKey,
          info["SUEnableAutomaticChecks"] as? Bool == true,
          info["SUAutomaticallyUpdate"] as? Bool == false,
          info["SUAllowsAutomaticUpdates"] as? Bool == false,
          info["SUEnableSystemProfiling"] as? Bool == false,
          info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
          info["SURequireSignedFeed"] as? Bool == true else {
        return tr("Sparkle-Signatur-, Update- oder Datenschutzwerte fehlen", "Sparkle signature, update, or privacy settings are missing")
    }
    guard let frameworks = Bundle.main.privateFrameworksURL,
          FileManager.default.fileExists(
              atPath: frameworks.appendingPathComponent(
                  "Sparkle.framework"
              ).path
          ) else {
        return tr("Sparkle.framework fehlt im App-Bundle", "Sparkle.framework is missing from app bundle")
    }

    _ = NSApplication.shared
    // Der Controller bleibt inaktiv, damit die Bundle-Prüfung keinen Feed abruft.
    let controller = SPUStandardUpdaterController(
        startingUpdater: false,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )
    installMainMenu(appName: appName)
    installUpdateMenuItem(updaterController: controller)
    guard let item = NSApp.mainMenu?.item(at: 0)?.submenu?.items.first(
        where: {
            $0.identifier
                == NSUserInterfaceItemIdentifier("Favenio.CheckForUpdates")
        }
    ),
    item.action == #selector(
        SPUStandardUpdaterController.checkForUpdates(_:)
    ),
    item.target === controller else {
        return tr("Update-Menüpunkt zielt nicht direkt auf Sparkle", "Update menu item does not target Sparkle directly")
    }
    return nil
}
#endif
