import AppKit

final class DateRangeEditor: NSObject, NSTextFieldDelegate {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 650, height: 470), styleMask: [.titled],
        backing: .buffered, defer: false)
    let choice = NSPopUpButton()
    let from = NSDatePicker()
    let to = NSDatePicker()
    let zone = NSTextField(string: TimeZone.current.identifier)
    let fromFold = NSPopUpButton()
    let toFold = NSPopUpButton()
    let proofLabel = NSTextField(wrappingLabelWithString: "")
    let applyButton = NSButton(title: tr("Übernehmen", "Apply"), target: nil, action: nil)
    let fixedButton = NSButton(
        title: tr("Aufgelöste Grenzen als festen Zeitraum übernehmen", "Apply Resolved Bounds as Fixed Date Range"), target: nil, action: nil)
    // Die Picker speichern Ortszeiten als UTC-Werte, damit der Suchkern
    // die Grenzen einschließlich fehlender und doppelter Stunden auflöst.
    private static let utc = TimeZone(secondsFromGMT: 0)!
    private let wallFormatter = DateRangeEditor.makeWallFormatter(in: DateRangeEditor.utc)
    private lazy var fractionalISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private lazy var wholeSecondISOFormatter = ISO8601DateFormatter()
    private var request: SearchRunner?
    private var deadlineTask: DispatchWorkItem?
    private var calendarRow: NSStackView?
    private var foldRow: NSStackView?
    private var generation = UUID()
    private var resolved: (DateRangeSpec, Data)?
    private var completion: (((DateRangeSpec?, Data?)?) -> Void)?

    init(spec: DateRangeSpec?, title: String) {
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        choice.addItem(withTitle: tr("Fester Zeitraum · Kalender und Uhrzeit", "Fixed Date Range · Calendar and Time"))
        for key in DateRangeSpec.presets {
            choice.addItem(withTitle: DateRangeSpec.titles[key]!)
            choice.lastItem?.representedObject = key
        }
        choice.target = self
        choice.action = #selector(changed)
        choice.setAccessibilityIdentifier("date-range-choice")
        if let spec {
            zone.stringValue = spec.timeZone
            if let preset = spec.preset {
                choice.selectItem(withTitle: DateRangeSpec.titles[preset]!)
            }
        }
        zone.delegate = self
        zone.setAccessibilityLabel(tr("IANA-Zeitzone", "IANA Time Zone"))
        zone.setAccessibilityIdentifier("date-range-zone")
        let displayFormatter = TimeZone(identifier: zone.stringValue).map(Self.makeWallFormatter)
        let now = Date()
        let initialWall = displayFormatter.flatMap {
            wallFormatter.date(from: $0.string(from: now))
        } ?? now
        for (picker, id) in [(from, "date-range-from"), (to, "date-range-to")] {
            picker.locale = Locale(identifier: L10n.languageCode)
            picker.datePickerStyle = .clockAndCalendar
            picker.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
            picker.timeZone = Self.utc
            picker.calendar = Calendar(identifier: .gregorian)
            picker.dateValue = initialWall
            picker.target = self
            picker.action = #selector(changed)
            picker.setAccessibilityIdentifier(id)
        }
        if let spec, spec.kind == "fixed", let displayFormatter {
            for (picker, raw) in [(from, spec.lower), (to, spec.upper)] {
                guard let raw, let instant = isoDate(raw),
                      let wall = wallFormatter.date(from: displayFormatter.string(from: instant))
                else { continue }
                picker.dateValue = wall
            }
        }
        for (popup, key) in [(fromFold, "from"), (toFold, "to")] {
            popup.addItems(withTitles: [
                tr("Eindeutige Ortszeit", "Unambiguous local time"),
                tr("Frühere Ortszeit (fold 0)", "Earlier local time (fold 0)"),
                tr("Spätere Ortszeit (fold 1)", "Later local time (fold 1)"),
            ])
            popup.target = self
            popup.action = #selector(changed)
            popup.setAccessibilityIdentifier("date-range-fold-" + key)
        }
        let calendars = NSStackView(views: [
            Self.column(tr("Von (inklusive)", "From (inclusive)"), from),
            Self.column(tr("Bis (ganze Sekunde inklusive)", "To (whole second inclusive)"), to),
        ])
        calendarRow = calendars
        calendars.spacing = 24
        calendars.alignment = .top
        let zoneRow = NSStackView(views: [NSTextField(labelWithString: tr("Zeitzone", "Time Zone")), zone])
        zoneRow.spacing = 8
        let folds = NSStackView(views: [
            NSTextField(labelWithString: tr("Von", "From")), fromFold, NSTextField(labelWithString: tr("Bis", "To")),
            toFold,
        ])
        folds.spacing = 8
        foldRow = folds
        let hint = NSTextField(
            wrappingLabelWithString: tr(
                "Relative Vorlagen werden bei jedem neuen Start aufgelöst. Kalenderwerte gelten in der angegebenen Zeitzone. Fehlende oder zweideutige Ortszeiten werden vom Suchkern geprüft.",
                "Relative presets are resolved on each new search start. Calendar values use the specified time zone. Missing or ambiguous local times are verified by the search engine."
            )
        )
        hint.font = .systemFont(ofSize: 11)
        proofLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        proofLabel.setAccessibilityIdentifier("date-range-proof")
        let check = NSButton(title: tr("Grenzen prüfen", "Check Bounds"), target: self, action: #selector(validate))
        check.setAccessibilityIdentifier("date-range-check")
        let raw = NSButton(title: tr("Rohe ISO-Eingabe", "Raw ISO Input"), target: self, action: #selector(useRaw))
        let cancel = NSButton(title: tr("Abbrechen", "Cancel"), target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        applyButton.target = self
        applyButton.action = #selector(apply)
        applyButton.keyEquivalent = "\r"
        applyButton.setAccessibilityIdentifier("date-range-apply")
        fixedButton.target = self
        fixedButton.action = #selector(applyFixed)
        fixedButton.setAccessibilityIdentifier("date-range-fixed")
        let footer = NSStackView(views: [raw, check, cancel, applyButton])
        footer.spacing = 8
        let stack = NSStackView(views: [
            choice, calendars, zoneRow, folds, hint, proofLabel, fixedButton, footer,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(
                equalTo: window.contentView!.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(
                equalTo: window.contentView!.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -20),
            zone.widthAnchor.constraint(greaterThanOrEqualToConstant: 300),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor),
            proofLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        refresh()
    }
    private static func column(_ title: String, _ view: NSView) -> NSStackView {
        let stack = NSStackView(views: [NSTextField(labelWithString: title), view])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }
    private static func makeWallFormatter(in timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }

    private func isoDate(_ value: String) -> Date? {
        fractionalISOFormatter.date(from: value) ?? wholeSecondISOFormatter.date(from: value)
    }

    func present(on parent: NSWindow, completion: @escaping (((DateRangeSpec?, Data?)?) -> Void)) {
        self.completion = completion
        parent.beginSheet(window)
        validate()
    }
    private func refresh() {
        let fixed = choice.selectedItem?.representedObject == nil
        from.isEnabled = fixed
        to.isEnabled = fixed
        fromFold.isEnabled = fixed
        toFold.isEnabled = fixed
        calendarRow?.isHidden = !fixed
        foldRow?.isHidden = !fixed
        applyButton.isEnabled = resolved != nil
        fixedButton.isEnabled = resolved?.0.kind == "relative"
        window.setContentSize(NSSize(width: 650, height: fixed ? 510 : 330))
    }
    func controlTextDidChange(_ notification: Notification) { invalidate() }
    private func invalidate() {
        generation = UUID()
        deadlineTask?.cancel()
        deadlineTask = nil
        request?.cancel()
        request = nil
        resolved = nil
        proofLabel.stringValue = tr("Grenzen erneut prüfen.", "Check bounds again.")
        refresh()
    }
    @objc private func changed() {
        invalidate()
        validate()
    }
    @objc func validate() {
        invalidate()
        guard let cli = findCLI() else {
            proofLabel.stringValue = tr("Suchkern nicht gefunden.", "Search engine not found.")
            return
        }
        let timeZone = zone.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = choice.selectedItem?.representedObject as? String
        var question: [String: Any]
        if let preset {
            question = DateRangeSpec(kind: "relative", timeZone: timeZone, preset: preset).object
        } else {
            question = [
                "kind": "calendar", "timeZone": timeZone,
                "fromLocal": wallFormatter.string(from: from.dateValue),
                "toLocal": wallFormatter.string(from: to.dateValue),
            ]
            if fromFold.indexOfSelectedItem > 0 {
                question["fromFold"] = fromFold.indexOfSelectedItem - 1
            }
            if toFold.indexOfSelectedItem > 0 {
                question["toFold"] = toFold.indexOfSelectedItem - 1
            }
        }
        guard let text = DateRangeTransport.text(question) else {
            proofLabel.stringValue = tr("Datumsauftrag ist zu groß.", "Date range request is too large.")
            return
        }
        let token = generation
        let runner = SearchRunner()
        request = runner
        var answer: Data?
        var timedOut = false
        let deadlineTask = DispatchWorkItem { [weak self, weak runner] in
            guard let self, let runner, self.generation == token, self.request === runner else {
                return
            }
            timedOut = true
            runner.cancel()
        }
        self.deadlineTask = deadlineTask
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: deadlineTask)
        proofLabel.stringValue = tr("Kalendergrenzen werden im Suchkern geprüft…", "Checking calendar bounds in search engine…")
        runner.start(
            arguments: ["-u", cli, "--resolve-date-range=" + text]
                + DateRangeTransport.referenceArguments(DateRangeTransport.referenceNow()),
            onBatch: { _, _ in }, onDateResolution: { answer = $0 },
            completion: { [weak self, weak runner] exit in
                guard let self, let runner, self.request === runner, self.generation == token else {
                    return
                }
                self.request = nil
                self.deadlineTask?.cancel()
                self.deadlineTask = nil
                guard exit.reason == .exit, exit.status == 0, let answer,
                    let object = preservedJSONObject(answer) as? [String: Any],
                    let entry = (object["entries"] as? [[String: Any]])?.first,
                    let lower = entry["lowerISO"] as? String,
                    let upper = entry["upperISO"] as? String
                else {
                    self.proofLabel.stringValue =
                        timedOut
                        ? tr("Kalenderprüfung überschreitet acht Sekunden.", "Calendar check exceeded 8 seconds.")
                        : (exit.errorMessage ?? tr("Der Suchkern lieferte keinen gültigen Datumsbeleg.", "The search engine did not return a valid date proof."))
                    self.refresh()
                    return
                }
                let spec =
                    preset.map { DateRangeSpec(kind: "relative", timeZone: timeZone, preset: $0) }
                    ?? DateRangeSpec(kind: "fixed", timeZone: timeZone, lower: lower, upper: upper)
                self.resolved = (spec, answer)
                let reference = object["referenceISO"] as? String ?? tr("fest", "fixed")
                self.proofLabel.stringValue = L10n.isGerman
                    ? "Ab: \(lower)\nBis: \(upper) (inklusive)\nZone: \(timeZone) · Bezug: \(reference)"
                    : "From: \(lower)\nTo: \(upper) (inclusive)\nZone: \(timeZone) · Reference: \(reference)"
                self.refresh()
            })
    }
    private func finish(_ value: (DateRangeSpec?, Data?)?) {
        deadlineTask?.cancel()
        deadlineTask = nil
        request?.cancel()
        request = nil
        generation = UUID()
        let callback = completion
        completion = nil
        window.sheetParent?.endSheet(window)
        window.orderOut(nil)
        callback?(value)
    }
    @objc private func useRaw() { finish((nil, nil)) }
    @objc private func cancel() { finish(nil) }
    @objc private func apply() {
        guard let resolved else { return }
        finish((resolved.0, resolved.1))
    }
    func stopForTermination() {
        deadlineTask?.cancel()
        request?.stopForTermination(deadline: ProcessInfo.processInfo.systemUptime + 0.5)
        request = nil
    }
    deinit {
        deadlineTask?.cancel()
        request?.cancel()
    }
    @objc private func applyFixed() {
        guard let resolved, resolved.0.kind == "relative",
            let object = preservedJSONObject(resolved.1) as? [String: Any],
            let entry = (object["entries"] as? [[String: Any]])?.first,
            let lower = entry["lowerISO"] as? String, let upper = entry["upperISO"] as? String
        else { return }
        finish(
            (
                DateRangeSpec(
                    kind: "fixed", timeZone: resolved.0.timeZone, lower: lower, upper: upper),
                resolved.1
            ))
    }
}
