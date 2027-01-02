import AppKit

final class ContentPreviewView: NSStackView {
    private static let enabledKey = "contentPreview.enabled"
    let toggle = NSButton(checkboxWithTitle: tr("Fundstellenvorschau", "Match Preview"), target: nil, action: nil)
    let sourceLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(wrappingLabelWithString: tr("Treffer auswählen.", "Select a hit."))
    let warningLabel = NSTextField(wrappingLabelWithString: "")
    let textView = NSTextView()
    let graphicView = ContentPreviewGraphicView(frame: .zero)
    let restartButton = NSButton(title: tr("Mit Vorschau neu suchen", "Search Again with Preview"), target: nil, action: nil)
    let body = NSStackView()
    let queryMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let previousButton = NSButton(title: tr("Vorherige", "Previous"), target: nil, action: nil)
    let nextButton = NSButton(title: tr("Nächste", "Next"), target: nil, action: nil)
    let contextButton = NSButton(title: tr("Mehr Kontext", "More Context"), target: nil, action: nil)
    let cancelButton = NSButton(title: tr("Abbrechen", "Cancel"), target: nil, action: nil)
    let navigationBar = NSStackView()
    let detailsButton = NSButton(title: tr("Technische Angaben", "Technical Details"), target: nil, action: nil)
    private let details = NSPopover()
    private let detailsText = NSTextView()
    private let matchBody = NSStackView()
    private let textScroll = NSScrollView()
    private var graphicBesideText = false
    private var graphicConstraints: [NSLayoutConstraint] = []
    private var technicalNotes: [String] = []
    var onNavigate: ((Int, Bool) -> Void)?
    var onQueryChange: (() -> Void)?
    var onCancel: (() -> Void)?
    var onToggle: (() -> Void)?
    var onRestart: (() -> Void)?
    var onPresentationChange: (() -> Void)?
    var enabled: Bool { toggle.state == .on }
    var showsMatchBody: Bool { enabled && !matchBody.isHidden }
    // Bei einer reinen Namenssuche gibt es keinen Textausschnitt. Die Liste
    // soll in diesem Fall auch bei gewählter Seitenvorschau die Breite nutzen.
    var expectsMatchBody = false {
        didSet { if oldValue != expectsMatchBody { onPresentationChange?() } }
    }
    var statusPaneHeight: CGFloat { restartButton.isHidden ? 64 : 90 }
    private var bodyHeight: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 6
        let initiallyEnabled = favenioPreferences.object(forKey: Self.enabledKey) as? Bool ?? true
        toggle.state = initiallyEnabled ? .on : .off
        toggle.target = self; toggle.action = #selector(toggled)
        toggle.setAccessibilityIdentifier("contentPreviewToggle")
        toggle.toolTip = tr(
            "Erfasst begrenzte Fundzeilenausschnitte ab dem nächsten Suchlauf. Die Leertaste öffnet weiterhin Quick Look.",
            "Captures bounded match line excerpts starting with the next search run. Spacebar still opens Quick Look."
        )
        toggle.controlSize = .small
        toggle.font = .systemFont(ofSize: 11)
        restartButton.target = self; restartButton.action = #selector(restart)
        for (button, action, identifier) in [
            (previousButton, #selector(previous), "contentPreviewPrevious"),
            (nextButton, #selector(next), "contentPreviewNext"),
            (contextButton, #selector(context), "contentPreviewContext"),
            (cancelButton, #selector(cancel), "contentPreviewCancel")] {
            button.target = self; button.action = action
            button.controlSize = .small; button.font = .systemFont(ofSize: 11)
            button.setAccessibilityIdentifier(identifier)
        }
        queryMenu.target = self; queryMenu.action = #selector(queryChanged)
        queryMenu.controlSize = .small; queryMenu.font = .systemFont(ofSize: 11)
        queryMenu.setAccessibilityIdentifier("contentPreviewQuery")
        queryMenu.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        queryMenu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        navigationBar.orientation = .horizontal; navigationBar.spacing = 4
        for control in [queryMenu, previousButton, nextButton, contextButton, cancelButton] { navigationBar.addArrangedSubview(control) }
        for (button, symbol) in [(previousButton, "chevron.left"), (nextButton, "chevron.right"), (cancelButton, "xmark")] {
            button.setAccessibilityLabel(button.title)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: button.title)
            button.imagePosition = .imageOnly
        }
        previousButton.toolTip = tr(
            "Vorherige Fundstelle des ausgewählten Begriffs oder Inhaltskriteriums.",
            "Previous occurrence of the selected term or content criterion."
        )
        nextButton.toolTip = tr(
            "Nächste Fundstelle in dieser Quelle; höchstens 64 MiB erneut lesen und fünf Sekunden einschließlich Auspacken.",
            "Next occurrence in this source; reads at most 64 MiB and up to five seconds including extraction."
        )
        contextButton.toolTip = tr(
            "Bis zu drei Zeilen davor und danach sowie mehr Text der Fundzeile laden.",
            "Load up to three surrounding lines and more text of the matching line."
        )
        for label in [statusLabel, warningLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.font = .systemFont(ofSize: 11)
        }
        statusLabel.textColor = .secondaryLabelColor
        warningLabel.setAccessibilityIdentifier("contentPreviewWarning")
        sourceLabel.setAccessibilityIdentifier("contentPreviewSource")
        statusLabel.setAccessibilityIdentifier("contentPreviewStatus")
        detailsButton.controlSize = .small
        detailsButton.font = .systemFont(ofSize: 11)
        detailsButton.bezelStyle = .inline
        detailsButton.target = self; detailsButton.action = #selector(toggleDetails)
        detailsButton.setAccessibilityIdentifier("contentPreviewDetails")
        let detailsController = NSViewController()
        let detailsScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 184))
        detailsScroll.hasVerticalScroller = true; detailsScroll.autohidesScrollers = true
        detailsScroll.documentView = detailsText
        detailsText.isEditable = false; detailsText.isSelectable = true
        detailsText.isHorizontallyResizable = false; detailsText.isVerticallyResizable = true
        detailsText.autoresizingMask = [.width]
        detailsText.textContainer?.widthTracksTextView = true
        detailsText.textContainerInset = NSSize(width: 8, height: 8)
        detailsText.font = .systemFont(ofSize: 12)
        detailsText.setAccessibilityIdentifier("contentPreviewTechnicalText")
        detailsController.view = detailsScroll
        details.contentViewController = detailsController
        details.contentSize = detailsScroll.frame.size
        details.behavior = .transient
        textView.isEditable = false; textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .labelColor; textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 8, height: 6)
        textView.isHorizontallyResizable = false; textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityIdentifier("contentPreviewText")
        textScroll.documentView = textView; textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true; textScroll.borderType = .bezelBorder
        matchBody.spacing = 6
        matchBody.addArrangedSubview(graphicView); matchBody.addArrangedSubview(textScroll)
        graphicView.isHidden = true
        layoutGraphic()
        body.orientation = .vertical; body.alignment = .leading; body.spacing = 4
        let statusRow = NSStackView(views: [statusLabel, detailsButton])
        statusRow.orientation = .horizontal; statusRow.alignment = .top; statusRow.spacing = 4
        for view in [statusRow, warningLabel, navigationBar, matchBody, restartButton] { body.addArrangedSubview(view) }
        addArrangedSubview(toggle); addArrangedSubview(body)
        for view in [body, statusRow, warningLabel, navigationBar, matchBody] {
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        textScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        textScroll.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        bodyHeight = body.heightAnchor.constraint(equalToConstant: 168)
        bodyHeight.priority = .defaultHigh
        bodyHeight.isActive = true
        navigationBar.isHidden = true; cancelButton.isHidden = true
        syncVisibility()
        show(tr("Treffer auswählen.", "Select a hit."))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    func compact() { bodyHeight.constant = 140 }
    func useResizablePane() {
        bodyHeight.isActive = false
        removeArrangedSubview(toggle)
        toggle.removeFromSuperview()
    }
    func syncVisibility() {
        body.isHidden = !enabled
        onPresentationChange?()
    }

    func setGraphicBesideText(_ beside: Bool) {
        graphicBesideText = beside
        layoutGraphic()
    }

    private func layoutGraphic() {
        NSLayoutConstraint.deactivate(graphicConstraints)
        let visible = !graphicView.isHidden
        let sideBySide = visible && graphicBesideText
        matchBody.orientation = sideBySide ? .horizontal : .vertical
        matchBody.alignment = sideBySide ? .top : .leading
        if sideBySide {
            graphicConstraints = [
                graphicView.widthAnchor.constraint(equalTo: matchBody.widthAnchor, multiplier: 0.36),
                graphicView.heightAnchor.constraint(equalTo: matchBody.heightAnchor),
                textScroll.heightAnchor.constraint(equalTo: matchBody.heightAnchor),
                graphicView.heightAnchor.constraint(greaterThanOrEqualToConstant: 82),
            ]
        } else {
            graphicConstraints = [textScroll.widthAnchor.constraint(equalTo: matchBody.widthAnchor)]
            if visible {
                let preferredHeight = graphicView.heightAnchor.constraint(equalToConstant: 196)
                preferredHeight.priority = .defaultHigh
                graphicConstraints += [graphicView.widthAnchor.constraint(equalTo: matchBody.widthAnchor),
                                       graphicView.heightAnchor.constraint(greaterThanOrEqualToConstant: 92), preferredHeight]
            }
        }
        NSLayoutConstraint.activate(graphicConstraints)
    }

    func displayGraphic(_ graphic: ContentPreviewGraphic?) {
        guard graphicView.graphic != nil || graphic != nil else { return }
        NSLayoutConstraint.deactivate(graphicConstraints)
        graphicView.graphic = graphic
        layoutGraphic()
    }

    func addWarning(_ message: String) {
        if !warningLabel.stringValue.isEmpty { warningLabel.stringValue += "\n" }
        warningLabel.stringValue += message
        warningLabel.isHidden = false
    }
    @objc private func toggled() {
        favenioPreferences.set(enabled, forKey: Self.enabledKey)
        syncVisibility()
        onToggle?()
    }
    @objc private func restart() { onRestart?() }
    @objc private func previous() { onNavigate?(-1, false) }
    @objc private func next() { onNavigate?(1, false) }
    @objc private func context() { onNavigate?(0, true) }
    @objc private func cancel() { onCancel?() }
    @objc private func queryChanged() { onQueryChange?() }
    @objc private func toggleDetails(_ sender: NSButton) {
        if details.isShown { details.performClose(sender); return }
        guard sender.window != nil else { return }
        detailsText.string = ([sourceLabel.stringValue] + technicalNotes).filter { !$0.isEmpty }.joined(separator: "\n\n")
        detailsText.scrollRangeToVisible(NSRange(location: 0, length: 0))
        details.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    func navigation(queries: [ContentSnippet], occurrence: Int, loading: Bool = false, next: Bool = true) {
        navigationBar.isHidden = queries.allSatisfy { $0.query == nil }
        if queryMenu.numberOfItems != queries.count {
            queryMenu.removeAllItems()
            for snippet in queries {
                let prefix = snippet.termIndex.map { L10n.isGerman ? "Begriff \($0)" : "Term \($0)" } ?? tr("Bedingung", "Condition")
                queryMenu.addItem(withTitle: prefix + ": " + snippet.label)
            }
        }
        let canLoad = queries.indices.contains(queryMenu.indexOfSelectedItem) && queries[queryMenu.indexOfSelectedItem].query != nil
        previousButton.isEnabled = !loading && canLoad && occurrence > 0
        nextButton.isEnabled = !loading && canLoad && next
        contextButton.isEnabled = !loading && canLoad
        queryMenu.isEnabled = !loading
        cancelButton.isHidden = !loading
    }

    func show(_ message: String, source: String = "", restart: Bool = false, matches: Bool = false) {
        details.performClose(nil)
        displayGraphic(nil)
        if let pane = enclosingScrollView {
            pane.contentView.scroll(to: .zero)
            pane.reflectScrolledClipView(pane.contentView)
        }
        detailsButton.isHidden = source.isEmpty
        technicalNotes = []
        sourceLabel.stringValue = source; sourceLabel.toolTip = source
        statusLabel.stringValue = message; statusLabel.toolTip = message
        warningLabel.stringValue = ""; warningLabel.isHidden = true
        textView.textStorage?.setAttributedString(NSAttributedString(string: ""))
        matchBody.isHidden = !matches
        restartButton.isHidden = !restart
        navigationBar.isHidden = true
        onPresentationChange?()
    }

    func render(_ preview: ContentPreview, hit: Hit, snippetIndex: Int = 0) {
        show(tr("Quellstand geprüft", "Source verified"), source: hit.path, matches: !preview.snippets.isEmpty)
        if let encoding = preview.encoding {
            technicalNotes.append(tr("Textformat · ", "Text format · ") + encoding)
        }
        let result = NSMutableAttributedString(string: "")
        var notes: [String] = []
        if preview.snippets.contains(where: { $0.documentPosition?.kind == "imageOCR" }) {
            notes.append(tr(
                "OCR: erkannter Text, kein garantierter Originaltext; Bildbereiche sind ungefähr.",
                "OCR: recognized text, not guaranteed original text; image regions are approximate."
            ))
        }
        if preview.snippets.contains(where: { $0.documentPosition?.kind == "pdfOCR" }) {
            notes.append(tr(
                "PDF-OCR: Erkannter Text kann vom Original abweichen. Die Region auf der Seite ist ungefähr.",
                "PDF OCR: Recognized text may differ from the original. The region on the page is approximate."
            ))
        }
        if preview.snippets.contains(where: { $0.documentPosition?.kind == "pptxOCR" }) {
            notes.append(tr(
                "PPTX-Bild-OCR: Erkannter Text kann vom Original abweichen. Regionen beziehen sich auf das eingebettete Bild.",
                "PPTX image OCR: recognized text may differ from original. Regions refer to the embedded image."
            ))
        }
        var selectedMatch: NSRange?
        func appendContext(_ line: ContentPreviewNavigation.ContextLine) {
            let location = line.documentPosition?.title ?? (L10n.isGerman ? "Zeile \(line.line)" : "Line \(line.line)")
            let truncated = line.truncated ? tr(" · gekürzt", " · truncated") : ""
            result.append(NSAttributedString(string: tr("Kontext · ", "Context · ") + location + truncated + "\n" + line.text + "\n\n",
                attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        for line in preview.navigation?.contextLines ?? [] where line.line < (preview.snippets.first?.line ?? 0) { appendContext(line) }
        for (index, snippet) in preview.snippets.enumerated() {
            let label = snippet.termIndex.map { L10n.isGerman ? "Begriff \($0)" : "Term \($0)" } ?? tr("Inhaltsbedingung", "Content condition")
            let location = snippet.documentPosition?.title ?? (L10n.isGerman ? "Zeile \(snippet.line)" : "Line \(snippet.line)")
            var title = label + " · " + snippet.label + " · " + location
            if snippet.prefixTruncated || snippet.suffixTruncated { title += tr(" · gekürzt", " · truncated") }
            if snippet.range?.length == 0 { title += tr(" · leerer Treffer", " · empty match") }
            result.append(NSAttributedString(string: title + "\n", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]))
            if let position = snippet.documentPosition, let confidence = position.ocrConfidence, let region = position.ocrRegion {
                let bounds = region.map { String(format: "%.3f", $0) }.joined(separator: ", ")
                let scoreText = String(format: tr("OCR-Modellwert %.2f · ", "OCR score %.2f · "), confidence)
                let regionLabel = position.kind == "pdfOCR" ? tr("Seitenregion [", "Page region [") : tr("Bildregion [", "Image region [")
                let originNote = tr("] (x, y, Breite, Höhe, Ursprung unten links)", "] (x, y, width, height, bottom-left origin)")
                technicalNotes.append(location + "\n" + scoreText + regionLabel + bounds + originNote)
            }
            let offset = result.length
            result.append(NSAttributedString(string: snippet.text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor]))
            if index == snippetIndex {
                selectedMatch = NSRange(location: offset + (snippet.range?.location ?? 0), length: snippet.range?.length ?? 0)
            }
            if let range = snippet.range, range.length > 0 {
                result.addAttributes([.backgroundColor: NSColor.selectedTextBackgroundColor.withAlphaComponent(0.35),
                                      .underlineStyle: NSUnderlineStyle.single.rawValue],
                                     range: NSRange(location: offset + range.location, length: range.length))
            }
            if snippet.binding == "invalidDecoding" { notes.append(tr("Ersatzzeichen: keine exakte Hervorhebung.", "Replacement characters: exact highlighting unavailable.")) }
            if snippet.binding == "unavailable" { notes.append(tr("Fundposition nicht begrenzt belegbar.", "Match position cannot be proven within bounds.")) }
            if snippet.matchTruncated { notes.append(tr("Langer Fundtext gekürzt.", "Long match text truncated.")) }
            result.append(NSAttributedString(string: "\n\n"))
        }
        if let omitted = preview.omitted, omitted > 0 {
            notes.append(L10n.isGerman
                ? "\(omitted) Belege wegen Vorschaugrenzen nicht gespeichert."
                : (omitted == 1 ? "1 excerpt omitted due to preview limits." : "\(omitted) excerpts omitted due to preview limits."))
        }
        warningLabel.stringValue = Array(Set(notes)).sorted().joined(separator: "\n")
        warningLabel.isHidden = notes.isEmpty
        for line in preview.navigation?.contextLines ?? [] where line.line > (preview.snippets.last?.line ?? 0) { appendContext(line) }
        textView.textStorage?.setAttributedString(result)
        textView.scrollRangeToVisible(selectedMatch ?? NSRange(location: 0, length: 0))
    }
}

final class SearchResultsPreviewView: NSView, NSSplitViewDelegate {
    private enum Placement: String, CaseIterable {
        case right, below

        var title: String {
            switch self {
            case .right: return tr("Rechts", "Right")
            case .below: return tr("Unten", "Below")
            }
        }
    }

    private final class SplitView: NSSplitView {
        override var isFlipped: Bool { true }
    }

    private final class PreviewDocument: NSView {
        override var isFlipped: Bool { true }
    }

    private let split = SplitView()
    private let previewPane = NSScrollView()
    private let placementMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let collapseButton = NSButton()
    private let toggles = NSStackView()
    private let sections = NSStackView()
    private let results: NSView
    private let compact: Bool
    private let contentPreview: ContentPreviewView
    private let finderMetadata: FinderMetadataView
    private let preferences: UserDefaults
    private let preferencesKey: String
    private var placement: Placement
    private var preferredWidth: CGFloat
    private var preferredHeight: CGFloat
    private var fixedPaneHeight: CGFloat?
    private var positionInProgress = false
    private var collapsed = false

    init(results: NSView, finderMetadata: FinderMetadataView, contentPreview: ContentPreviewView, compact: Bool,
         preferences: UserDefaults = favenioPreferences) {
        self.results = results
        self.compact = compact
        self.contentPreview = contentPreview
        self.finderMetadata = finderMetadata
        self.preferences = preferences
        preferencesKey = compact ? "resultPreview.quick" : "resultPreview.main"
        placement = preferences.string(forKey: preferencesKey + ".placement")
            .flatMap(Placement.init(rawValue:)) ?? (compact ? .below : .right)
        preferredWidth = Self.savedSize(preferences, key: preferencesKey + ".right.size", fallback: compact ? 266 : 322)
        preferredHeight = Self.savedSize(preferences, key: preferencesKey + ".below.size", fallback: compact ? 204 : 220)
        super.init(frame: .zero)
        setContentHuggingPriority(.init(1), for: .vertical)
        split.dividerStyle = .thin
        split.setAccessibilityIdentifier("resultPreviewSplit")
        split.translatesAutoresizingMaskIntoConstraints = false
        addSubview(split)
        split.addArrangedSubview(results)
        split.addArrangedSubview(previewPane)
        split.delegate = self

        placementMenu.controlSize = .small
        placementMenu.font = .systemFont(ofSize: 11)
        placementMenu.addItems(withTitles: Placement.allCases.map(\.title))
        placementMenu.setAccessibilityIdentifier("resultPreviewPlacement")
        placementMenu.setAccessibilityLabel(tr("Vorschau anordnen", "Preview Placement"))
        placementMenu.target = self; placementMenu.action = #selector(changePlacement)
        collapseButton.controlSize = .small
        collapseButton.imagePosition = .imageOnly
        collapseButton.target = self; collapseButton.action = #selector(toggleCollapsed)
        collapseButton.setAccessibilityIdentifier("resultPreviewCollapse")

        finderMetadata.useResizablePane()
        contentPreview.useResizablePane()
        toggles.spacing = 4
        toggles.addArrangedSubview(contentPreview.toggle); toggles.addArrangedSubview(finderMetadata.toggle)
        let controls = NSStackView(views: [toggles, NSView(), collapseButton, placementMenu])
        controls.orientation = .horizontal; controls.alignment = .centerY; controls.spacing = 4
        collapseButton.isHidden = true
        sections.orientation = .vertical; sections.alignment = .leading; sections.spacing = 4
        sections.addArrangedSubview(contentPreview); sections.addArrangedSubview(finderMetadata)
        let filler = NSView()
        let previewStack = NSStackView(views: [controls, sections, filler])
        previewStack.orientation = .vertical; previewStack.alignment = .leading; previewStack.spacing = 4
        contentPreview.syncVisibility()
        finderMetadata.syncVisibility()
        previewPane.hasVerticalScroller = true; previewPane.autohidesScrollers = true
        previewPane.verticalScrollElasticity = .none
        let document = PreviewDocument()
        previewPane.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        previewStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(previewStack)
        let clip = previewPane.contentView
        let minimumHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: compact ? 92 : 116)
        minimumHeight.priority = .defaultHigh
        let compactFiller = filler.heightAnchor.constraint(equalToConstant: 0)
        compactFiller.priority = .init(100)
        NSLayoutConstraint.activate([
            minimumHeight, compactFiller,
            split.topAnchor.constraint(equalTo: topAnchor), split.bottomAnchor.constraint(equalTo: bottomAnchor),
            split.leadingAnchor.constraint(equalTo: leadingAnchor), split.trailingAnchor.constraint(equalTo: trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor), document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor), document.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor),
            previewStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 4),
            previewStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -4),
            previewStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 6),
            previewStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -6),
            controls.widthAnchor.constraint(equalTo: previewStack.widthAnchor),
            sections.widthAnchor.constraint(equalTo: previewStack.widthAnchor),
            finderMetadata.widthAnchor.constraint(equalTo: sections.widthAnchor),
            contentPreview.widthAnchor.constraint(equalTo: sections.widthAnchor),
        ])
        contentPreview.onPresentationChange = { [weak self] in self?.positionPanes() }
        finderMetadata.onVisibilityChange = { [weak self] in self?.positionPanes() }
        placementMenu.selectItem(withTitle: placement.title)
        contentPreview.setGraphicBesideText(true)
        positionPanes()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private static func savedSize(_ preferences: UserDefaults, key: String, fallback: CGFloat) -> CGFloat {
        let value = CGFloat(preferences.double(forKey: key))
        return value.isFinite && value > 0 ? value : fallback
    }

    @objc private func changePlacement() {
        guard let placement = Placement.allCases.first(where: { $0.title == placementMenu.titleOfSelectedItem }),
              placement != self.placement else { return }
        self.placement = placement
        preferences.set(placement.rawValue, forKey: preferencesKey + ".placement")
        positionPanes()
    }

    private var paneSpace: CGFloat {
        max(0, (split.isVertical ? split.bounds.width : split.bounds.height) - split.dividerThickness)
    }

    private var firstMinimum: CGFloat { min(split.isVertical ? 180 : 94, paneSpace * 0.4) }
    private var previewMinimum: CGFloat { min(split.isVertical ? 240 : 124, paneSpace * 0.6) }

    private func positionPanes() {
        guard !positionInProgress, split.bounds.width > 0 else { return }
        positionInProgress = true
        defer { positionInProgress = false }
        updatePresentation()
        let preferred = split.isVertical ? preferredWidth : preferredHeight
        let previewExtent = fixedPaneHeight.map { min($0, paneSpace) }
            ?? min(max(preferred, previewMinimum), paneSpace - firstMinimum)
        let first = paneSpace - previewExtent
        let dividerEnd = first + split.dividerThickness
        if split.isVertical {
            results.frame = NSRect(x: 0, y: 0, width: first, height: split.bounds.height)
            previewPane.frame = NSRect(x: dividerEnd, y: 0, width: previewExtent, height: split.bounds.height)
        } else {
            results.frame = NSRect(x: 0, y: 0, width: split.bounds.width, height: first)
            previewPane.frame = NSRect(x: 0, y: dividerEnd, width: split.bounds.width, height: previewExtent)
        }
    }

    private func updatePresentation() {
        let enabled = contentPreview.enabled || finderMetadata.enabled
        let detailed = contentPreview.showsMatchBody || finderMetadata.enabled
        let short = split.bounds.height < 116 + (detailed ? 126 : contentPreview.statusPaneHeight)
        // Die Ausweichposition hält die Trefferfläche bei kleinen Fenstern frei.
        // Die Menüwahl und die Maße beider Anordnungen bleiben getrennt gespeichert.
        let needsSidePane = detailed || contentPreview.expectsMatchBody || compact
        let sideBySide = enabled && needsSidePane && split.bounds.width >= 460
            && (placement == .right || (compact && short))
        let canCollapse = compact && enabled && short && !sideBySide
        if canCollapse && collapseButton.isHidden { collapsed = true }
        else if !canCollapse { collapsed = false }
        collapseButton.isHidden = !canCollapse
        if canCollapse { updateCollapseButton() }
        sections.isHidden = !enabled || collapsed
        contentPreview.isHidden = !contentPreview.enabled
        finderMetadata.isHidden = !finderMetadata.enabled
        if !enabled || collapsed { fixedPaneHeight = 32 }
        else if sideBySide || detailed { fixedPaneHeight = nil }
        else { fixedPaneHeight = contentPreview.statusPaneHeight }
        if split.isVertical != sideBySide {
            split.isVertical = sideBySide
            contentPreview.setGraphicBesideText(!sideBySide)
        }
        toggles.orientation = sideBySide ? .vertical : .horizontal
        toggles.alignment = sideBySide ? .leading : .centerY
        if placement == .right && !needsSidePane {
            placementMenu.toolTip = tr("Die Vorschau öffnet sich rechts, sobald es eine Fundstelle gibt.",
                                       "The preview opens on the right when a match has a passage.")
            return
        }
        placementMenu.toolTip = sideBySide && placement == .below
            ? tr("Bei geringer Fensterhöhe steht die Vorschau rechts.", "The preview moves to the right in a short window.")
            : tr("Vorschau rechts oder unter den Treffern anzeigen", "Show the preview to the right of or below the results")
    }

    private func updateCollapseButton() {
        let title = collapsed ? tr("Vorschau aufklappen", "Expand Preview") : tr("Vorschau einklappen", "Collapse Preview")
        collapseButton.image = NSImage(systemSymbolName: collapsed ? "chevron.down" : "chevron.up", accessibilityDescription: title)
        collapseButton.setAccessibilityLabel(title)
        collapseButton.toolTip = title
    }

    @objc private func toggleCollapsed() {
        collapsed.toggle()
        positionPanes()
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { positionPanes() }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if let fixedPaneHeight { return max(proposedMinimumPosition, paneSpace - fixedPaneHeight) }
        return max(proposedMinimumPosition, firstMinimum)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if let fixedPaneHeight { return min(proposedMaximumPosition, max(0, paneSpace - fixedPaneHeight)) }
        return min(proposedMaximumPosition, paneSpace - previewMinimum)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !positionInProgress, fixedPaneHeight == nil, notification.userInfo?["NSSplitViewDividerIndex"] != nil else { return }
        let extent = split.isVertical ? previewPane.frame.width : previewPane.frame.height
        let preferred = split.isVertical ? preferredWidth : preferredHeight
        guard extent > 0, abs(extent - preferred) >= 1 else { return }
        if split.isVertical { preferredWidth = extent }
        else { preferredHeight = extent }
        let key = preferencesKey + (split.isVertical ? ".right.size" : ".below.size")
        preferences.set(Double(extent), forKey: key)
    }
}

final class SearchWindowViewport {
    private weak var window: NSWindow?
    private let heightLimit: NSLayoutConstraint
    private var observers: [NSObjectProtocol] = []
    private var updateScheduled = false

    init?(window: NSWindow) {
        guard let content = window.contentView else { return nil }
        self.window = window
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        heightLimit = content.heightAnchor.constraint(lessThanOrEqualToConstant: max(1, window.contentRect(forFrameRect: visible).height))
        heightLimit.isActive = true
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didResizeNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in self?.scheduleUpdate() })
        }
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                             object: nil, queue: .main) { [weak self] _ in self?.scheduleUpdate() })
        observers.append(center.addObserver(forName: NSWindow.willEnterFullScreenNotification,
                                             object: window, queue: .main) { [weak self] _ in self?.heightLimit.isActive = false })
        observers.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification,
                                             object: window, queue: .main) { [weak self] _ in
            self?.heightLimit.isActive = true
            self?.scheduleUpdate()
        })
        update()
    }

    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    private func scheduleUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.updateScheduled = false
            self?.update()
        }
    }

    private func update() {
        guard heightLimit.isActive, let window, !window.styleMask.contains(.fullScreen),
              let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        // Weiche Vorschauhöhen allein verkleinern AppKits Fenster-Minimum nicht.
        let maximumHeight = max(1, window.contentRect(forFrameRect: visible).height)
        if heightLimit.constant != maximumHeight { heightLimit.constant = maximumHeight }
        var frame = window.frame
        frame.size.height = min(frame.height, visible.height)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        if frame != window.frame { window.setFrame(frame, display: window.isVisible) }
    }
}

final class FinderMetadataView: NSStackView {
    let toggle = NSButton(checkboxWithTitle: tr("Finder-Eigenschaften", "Finder Properties"), target: nil, action: nil)
    let textView = NSTextView()
    let scroll = NSScrollView()
    private var hit: Hit?
    var onVisibilityChange: (() -> Void)?
    var enabled: Bool { toggle.state == .on }

    init() {
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 6
        toggle.target = self; toggle.action = #selector(toggled)
        toggle.setAccessibilityIdentifier("finderMetadataToggle")
        toggle.toolTip = tr(
            "Zeigt die erfassten Tags und den Kommentar dieses Suchstands. Die Quelle wird dabei nicht erneut gelesen.",
            "Shows captured tags and comment from this search run without re-reading the source."
        )
        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = true
        textView.isHorizontallyResizable = false; textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.setAccessibilityIdentifier("finderMetadataText")
        scroll.documentView = textView; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        addArrangedSubview(toggle); addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        let preferredHeight = scroll.heightAnchor.constraint(equalToConstant: 130)
        preferredHeight.priority = NSLayoutConstraint.Priority(749)
        preferredHeight.isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        syncVisibility()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    @objc private func toggled() { syncVisibility(); render(hit) }
    func syncVisibility() {
        scroll.isHidden = !enabled
        onVisibilityChange?()
    }
    func useResizablePane() {
        removeArrangedSubview(toggle)
        toggle.removeFromSuperview()
        toggle.controlSize = .small
        toggle.font = .systemFont(ofSize: 11)
    }
    static let colorNames = [
        tr("Ohne Farbe", "No Color"), tr("Grau", "Gray"), tr("Grün", "Green"), tr("Violett", "Purple"),
        tr("Blau", "Blue"), tr("Gelb", "Yellow"), tr("Rot", "Red"), tr("Orange", "Orange"),
    ]
    static let colors: [NSColor] = [.secondaryLabelColor, .systemGray, .systemGreen, .systemPurple, .systemBlue, .systemYellow, .systemRed, .systemOrange]
    static func singleLineSummary(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines).joined(separator: " ↵ ")
    }
    static func tags(_ snapshot: FinderMetadataSnapshot?, textColor: NSColor = .labelColor,
                     compact: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        guard let values = snapshot?.tags, !values.isEmpty else {
            return NSAttributedString(string: snapshot?.tagsText ?? tr("Nicht erfasst", "Not captured"), attributes: [.foregroundColor: textColor])
        }
        for (index, tag) in values.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: ", ", attributes: [.foregroundColor: textColor])) }
            result.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: colors[tag.color ?? 0]]))
            result.append(NSAttributedString(string: compact ? singleLineSummary(tag.name) : tag.name,
                                             attributes: [.foregroundColor: textColor]))
        }
        return result
    }
    func render(_ hit: Hit?) {
        self.hit = hit
        let result = NSMutableAttributedString(string: "")
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]
        let heading: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
        if let hit {
            result.append(NSAttributedString(string: tr(
                "Erfasster Suchstand · keine erneute Quellenabfrage\n\nFinder-Tags\n",
                "Captured search state · no source re-read\n\nFinder Tags\n"
            ), attributes: heading))
            let tags = NSMutableAttributedString(attributedString: Self.tags(hit.finderMetadata))
            tags.addAttribute(.font, value: NSFont.systemFont(ofSize: 12), range: NSRange(location: 0, length: tags.length))
            result.append(tags)
            result.append(NSAttributedString(string: tr("\n\nFinder-Kommentar\n", "\n\nFinder Comment\n"), attributes: heading))
            result.append(NSAttributedString(string: hit.finderMetadata?.commentText ?? tr(
                "Nicht erfasst. Vor der nächsten Suche unter Weitere Filter die Finder-Eigenschaften einschalten.",
                "Not captured. Enable Finder Properties under More Filters before the next search."
            ), attributes: body))
        } else { result.append(NSAttributedString(string: tr("Treffer auswählen.", "Select a hit."), attributes: body)) }
        textView.textStorage?.setAttributedString(result)
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }
}

// Attributierte Tag-Namen übernehmen AppKits Auswahlfarbe nicht automatisch.
final class FinderTagsCellView: NSTableCellView {
    var snapshot: FinderMetadataSnapshot? { didSet { renderTags() } }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { renderTags() } }
    private func renderTags() {
        let color: NSColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
        textField?.attributedStringValue = FinderMetadataView.tags(snapshot, textColor: color, compact: true)
    }
}

final class ContentPreviewController {
    weak var owner: HitListController?
    let view = ContentPreviewView()
    private let queue = OperationQueue()
    private let graphicQueue = OperationQueue()
    private var check: BlockOperation?
    private var graphicCheck: BlockOperation?
    private var generation = 0
    private var selected: Hit?
    private var timer: Timer?
    private var displayed = false
    private var occurrence = 0
    private var requestEpoch = 0
    private var load: ContentPreviewLoad?
    var cliPath: String?
    var isLoading: Bool { load?.isLoading == true }

    func cancelLoad(message: String? = nil) {
        requestEpoch += 1
        load?.cancel(); load = nil
        if let message { view.statusLabel.stringValue = message; view.statusLabel.toolTip = message }
        if displayed, let preview = selected?.contentPreview {
            view.navigation(queries: preview.snippets, occurrence: occurrence)
        }
    }

    private func navigate(delta: Int, context: Bool) {
        guard view.enabled, displayed, let hit = selected, let original = hit.contentPreview,
              original.sourceGeneration != nil,
              original.snippets.indices.contains(view.queryMenu.indexOfSelectedItem),
              original.snippets[view.queryMenu.indexOfSelectedItem].query != nil,
              let cli = cliPath ?? findCLI() else { return }
        cancelLoad()
        let epoch = requestEpoch
        let index = view.queryMenu.indexOfSelectedItem
        let target = max(0, occurrence + delta)
        let localOnly = owner?.localOnlyContent == true
        view.statusLabel.stringValue = tr("Fundstelle wird geladen…", "Loading match context…")
        view.navigation(queries: original.snippets, occurrence: occurrence, loading: true)
        let load = ContentPreviewLoad(); self.load = load
        load.start(hit: hit, queryIndex: index, occurrence: target, context: context, localOnly: localOnly, cli: cli) { [weak self] outcome in
            guard let self, self.requestEpoch == epoch else { return }
            self.load = nil
            let response: ContentPreview
            switch outcome {
            case .sourceChanged: self.invalidateSource(hit); return
            case .failed(let message): self.cancelLoad(message: message); return
            case .ready(let preview): response = preview
            }
            guard let navigation = response.navigation else { self.cancelLoad(message: tr("Ungültige Nachladeantwort.", "Invalid reload response.")); return }
            if response.status == "ready" {
                self.occurrence = target
                self.render(response, hit: hit)
                self.view.statusLabel.stringValue += L10n.isGerman ? " · Fundstelle \(target + 1)" : " · Occurrence \(target + 1)"
            }
            let reason = navigation.reason
            if reason == "end" { self.view.statusLabel.stringValue = tr("Keine weitere Fundstelle für diesen Begriff oder diese Bedingung.", "No further occurrence for this term or condition.") }
            if reason == "readLimit" { self.view.statusLabel.stringValue = tr("Nachladegrenze erreicht: höchstens 64 MiB / drei Sekunden im Leser.", "Reload limit reached: at most 64 MiB / three seconds in reader.") }
            if reason == "positionLimit" { self.view.statusLabel.stringValue = tr("Lange Zeile: weitere Positionen nicht begrenzt belegbar.", "Long line: further positions cannot be proven within bounds.") }
            if reason == "documentUnavailable" {
                let summary = response.status == "ready"
                    ? tr("Kontext unvollständig: ", "Incomplete context: ")
                    : tr("Dokument nicht nachladbar: ", "Document cannot be reloaded: ")
                self.view.statusLabel.stringValue = summary + (navigation.documentMessage ?? tr("Dokumentleser nicht verfügbar", "Document reader unavailable")) + "."
            }
            self.view.statusLabel.toolTip = self.view.statusLabel.stringValue
            self.view.navigation(queries: original.snippets, occurrence: self.occurrence, next: reason == "ready")
        }
    }

    private func invalidateSource(_ hit: Hit) {
        cancelLoad(); displayed = false
        cancelGraphic()
        view.show(tr("Quelle wurde verändert oder ist nicht mehr verfügbar. Bitte neu suchen.", "Source has changed or is no longer available. Please search again."), source: hit.path, restart: true)
    }

    init(owner: HitListController) {
        self.owner = owner
        queue.maxConcurrentOperationCount = 1; queue.qualityOfService = .utility
        graphicQueue.maxConcurrentOperationCount = 1; graphicQueue.qualityOfService = .utility
        view.onNavigate = { [weak self] delta, context in self?.navigate(delta: delta, context: context) }
        view.onCancel = { [weak self] in self?.cancelLoad(message: tr("Nachladen abgebrochen.", "Reload cancelled.")) }
        view.onQueryChange = { [weak self] in
            guard let self, let hit = self.selected, let preview = hit.contentPreview else { return }
            self.cancelLoad(); self.occurrence = 0
            self.render(preview, hit: hit, snippetIndex: max(0, self.view.queryMenu.indexOfSelectedItem))
            self.view.navigation(queries: preview.snippets, occurrence: 0)
        }
        view.onToggle = { [weak self] in self?.selectionChanged(force: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.verifySource() }
    }

    deinit { timer?.invalidate(); queue.cancelAllOperations(); graphicQueue.cancelAllOperations(); load?.cancel() }

    func selectionChanged(force: Bool = false) {
        let hit = owner.flatMap { owner in owner.selectedHitIndices.first.map { owner.hits[$0] } }
        if !force, hit == selected { return }
        cancelLoad(); occurrence = 0
        cancelGraphic()
        view.queryMenu.removeAllItems()
        generation += 1; check?.cancel(); check = nil; queue.cancelAllOperations()
        displayed = false
        selected = hit
        guard view.enabled else { view.show(tr("Treffer auswählen.", "Select a hit.")); return }
        guard let hit else { view.show(tr("Treffer auswählen.", "Select a hit.")); return }
        guard let preview = hit.contentPreview else {
            view.show(tr("Für diesen Suchlauf wurde keine Vorschau erfasst.", "No preview was captured for this search run."), source: hit.path, restart: true); return
        }
        switch preview.status {
        case "ready": view.show(tr("Quellstand wird geprüft…", "Checking source state…"), source: hit.path); verifySource()
        case "noContentEvidence": view.show(tr("Kein positiver Inhaltsbeleg für diesen Treffer.", "No positive content evidence for this hit."), source: hit.path)
        case "sourceChanged": view.show(tr("Quelle wurde verändert oder ist nicht mehr verfügbar. Bitte neu suchen.", "Source has changed or is no longer available. Please search again."), source: hit.path, restart: true)
        case "budgetExceeded": view.show(tr("Vorschaubudget dieses Suchlaufs ausgeschöpft (8 MiB).", "Preview budget for this search run exhausted (8 MiB)."), source: hit.path)
        default: view.show(tr("Vorschaubeleg ist ungültig oder wird nicht unterstützt.", "Preview evidence is invalid or unsupported."), source: hit.path)
        }
    }

    private func cancelGraphic() {
        graphicCheck?.cancel()
        graphicCheck = nil
    }

    private func render(_ preview: ContentPreview, hit: Hit, snippetIndex: Int = 0) {
        cancelGraphic()
        view.render(preview, hit: hit, snippetIndex: snippetIndex)
        guard preview.snippets.indices.contains(snippetIndex),
              let position = preview.snippets[snippetIndex].documentPosition,
              let expected = preview.sourceGeneration,
              ["imageOCR", "pdfPage", "pdfTextPage", "pdfOCR"].contains(position.kind) else { return }
        guard !hit.isDirectory else { return }
        guard !hit.isMember else {
            view.addWarning(tr("Für Archivtreffer ist hier der erfasste Text verfügbar.", "The captured text is available here for archive matches."))
            return
        }
        let snippet = preview.snippets[snippetIndex]
        let path = hit.filesystemPathData
        let operation = BlockOperation()
        graphicCheck = operation
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let result = ContentPreviewGraphic.load(path: path, expected: expected, snippet: snippet,
                                                    position: position, cancelled: { operation.isCancelled })
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, let operation, self.graphicCheck === operation, !operation.isCancelled else { return }
                self.graphicCheck = nil
                switch result {
                case .success(let graphic):
                    self.view.displayGraphic(graphic)
                    if graphic.highlight == nil {
                        self.view.addWarning(tr("Die Fundstelle lässt sich auf der Vorschau nicht eindeutig markieren.",
                                                "The match cannot be highlighted reliably on the preview."))
                    }
                case .failure(.sourceChanged): self.invalidateSource(hit)
                case .failure(.localUnavailable):
                    self.view.addWarning(tr("Bildvorschau erfordert eine verifizierte lokale Datei und macOS 13 oder neuer.",
                                            "A visual preview requires a verified local file and macOS 13 or later."))
                case .failure(.limit):
                    self.view.addWarning(tr("Die Zeit- oder Größengrenze der Bildvorschau wurde erreicht.",
                                            "The visual preview reached its time or size limit."))
                case .failure(.unreadable):
                    self.view.addWarning(tr("Die Bildvorschau konnte nicht dargestellt werden.", "The visual preview could not be displayed."))
                case .failure(.cancelled): break
                }
            }
        }
        graphicQueue.addOperation(operation)
    }

    private func verifySource() {
        guard view.enabled, check == nil, let hit = selected, let preview = hit.contentPreview,
              preview.status == "ready", let expected = preview.sourceGeneration else { return }
        let epoch = generation
        let localOnly = owner?.localOnlyContent == true
        let operation = BlockOperation()
        check = operation
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false else { return }
            let actual = ContentSourceGeneration.current(hit.filesystemPathData, localOnly: localOnly)
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, operation?.isCancelled == false, self.generation == epoch else { return }
                self.check = nil
                if actual == expected {
                    if !self.displayed {
                        self.render(preview, hit: hit)
                        self.view.navigation(queries: preview.snippets, occurrence: 0)
                        self.displayed = true
                    }
                } else {
                    self.invalidateSource(hit)
                }
            }
        }
        queue.addOperation(operation)
    }
}
