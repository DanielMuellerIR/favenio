import AppKit

final class CriteriaValueView: NSStackView, NSTextFieldDelegate {
    let nodeID: String
    let fieldPopup = NSPopUpButton()
    let operatorPopup = NSPopUpButton()
    let metadataPopup = NSPopUpButton()
    let valueField = NSTextField(string: "")
    let caseButton = NSButton(checkboxWithTitle: tr("Groß/klein", "Case"), target: nil, action: nil)
    let dateButton = NSButton(title: tr("Datum…", "Date…"), target: nil, action: nil)
    private var dateRange: DateRangeSpec?
    private var dateEditor: DateRangeEditor?
    var onChange: (() -> Void)?
    var onFieldChange: (() -> Void)?

    init(id: String, field: String = "name", op: String = "contains",
         value: String = "", caseSensitive: Bool = false, negate: Bool = false,
         metadataField: String? = nil, allowedFields: [String] = CriteriaEditorView.fields,
         dateRange: DateRangeSpec? = nil) {
        nodeID = id
        self.dateRange = dateRange
        super.init(frame: NSRect(x: 0, y: 0, width: 650, height: 26))
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        for key in allowedFields {
            fieldPopup.addItem(withTitle: CriteriaEditorView.labels[key] ?? key)
            fieldPopup.lastItem?.representedObject = key
        }
        fieldPopup.selectItem(withTitle: CriteriaEditorView.labels[field]!)
        fieldPopup.target = self
        fieldPopup.action = #selector(fieldChanged)
        operatorPopup.target = self
        operatorPopup.action = #selector(changed)
        metadataPopup.addItem(withTitle: tr("Alle Textfelder", "All text fields"))
        for tag in metadataFieldList() {
            metadataPopup.addItem(withTitle: tag)
            metadataPopup.lastItem?.representedObject = tag
        }
        if let metadataField { metadataPopup.selectItem(withTitle: metadataField) }
        metadataPopup.target = self
        metadataPopup.action = #selector(changed)
        metadataPopup.toolTip = tr("Metadatenfeld; die Liste stammt aus dem Suchkern", "Metadata field; list provided by search engine")
        let fieldFont = fieldPopup.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let fieldLabelWidth = fieldPopup.itemTitles.map {
            ($0 as NSString).size(withAttributes: [.font: fieldFont]).width
        }.max() ?? 0
        fieldPopup.widthAnchor.constraint(equalToConstant: max(125, ceil(fieldLabelWidth) + 34)).isActive = true
        operatorPopup.widthAnchor.constraint(equalToConstant: 175).isActive = true
        metadataPopup.widthAnchor.constraint(equalToConstant: 160).isActive = true
        valueField.stringValue = value
        valueField.identifier = NSUserInterfaceItemIdentifier("criteria-value-" + id)
        valueField.font = .systemFont(ofSize: NSFont.systemFontSize)
        valueField.widthAnchor.constraint(equalToConstant: 210).isActive = true
        valueField.delegate = self
        (valueField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        caseButton.state = caseSensitive ? .on : .off
        caseButton.toolTip = tr("Groß-/Kleinschreibung für diese Bedingung beachten", "Match case for this condition")
        caseButton.target = self
        caseButton.action = #selector(changed)
        addArrangedSubview(fieldPopup)
        addArrangedSubview(metadataPopup)
        addArrangedSubview(operatorPopup)
        addArrangedSubview(valueField)
        dateButton.target = self; dateButton.action = #selector(editDate)
        dateButton.setAccessibilityIdentifier("criteria-date-" + id)
        addArrangedSubview(dateButton)
        addArrangedSubview(caseButton)
        refreshField(selectedOperator: (negate ? "not-" : "") + op)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    func controlTextDidChange(_ notification: Notification) { onChange?() }
    var node: CriteriaNode {
        let op = operatorPopup.selectedItem?.representedObject as? String ?? "contains"
        let field = fieldPopup.selectedItem?.representedObject as? String ?? "name"
        return CriteriaNode(id: nodeID, field: field,
                            matchOperator: op.hasPrefix("not-") ? String(op.dropFirst(4)) : op,
                            value: valueField.stringValue,
                            caseSensitive: !CriteriaEditorView.numericFields.contains(field) && caseButton.state == .on,
                            negate: op.hasPrefix("not-"),
                            metadataField: field == "metadata" ? metadataPopup.selectedItem?.representedObject as? String : nil,
                            dateRange: ["modified", "created"].contains(field) ? dateRange : nil)
    }
    private func refreshField(selectedOperator: String) {
        let field = fieldPopup.selectedItem?.representedObject as? String ?? "name"
        let operators = CriteriaEditorView.operators(for: field)
        let choices = operators + operators.map { "not-" + $0 }
        let fallback = (selectedOperator.hasPrefix("not-") ? "not-" : "") + operators[0]
        operatorPopup.removeAllItems()
        for key in choices {
            operatorPopup.addItem(withTitle: CriteriaEditorView.operatorTitle(key, field: field))
            operatorPopup.lastItem?.representedObject = key
        }
        let selected = choices.contains(selectedOperator) ? selectedOperator : fallback
        operatorPopup.selectItem(withTitle: CriteriaEditorView.operatorTitle(selected, field: field))
        metadataPopup.isHidden = field != "metadata"
        caseButton.isHidden = CriteriaEditorView.numericFields.contains(field)
        dateButton.isHidden = !["modified", "created"].contains(field)
        valueField.isEnabled = dateRange == nil
        if let dateRange { valueField.stringValue = dateRange.title; valueField.toolTip = dateRange.timeZone }
        setFrameSize(NSSize(width: field == "metadata" ? 810 : dateButton.isHidden ? 650 : 730, height: 26))
        let placeholders = [
            "extension": tr("z. B. pdf (ohne Punkt)", "e.g. pdf (without dot)"),
            "relativePath": tr("z. B. Dokumente/*.txt", "e.g. Documents/*.txt"),
            "size": tr("z. B. 2 MiB", "e.g. 2 MiB"),
            "modified": "2026-01-01T00:00:00Z",
            "created": "2026-01-01T00:00:00Z",
            "width": tr("Pixel", "Pixels"),
            "height": tr("Pixel", "Pixels"),
        ]
        valueField.placeholderString = placeholders[field] ?? tr("Suchtext", "Search text")
        valueField.toolTip = dateRange.map {
            $0.title + " · " + $0.timeZone + tr(". Verwendete ISO-Grenzen: Suchbericht.", ". Applied ISO bounds: Search Report.")
        } ?? (["modified", "created"].contains(field)
            ? tr(
                "ISO-Zeitpunkt mit Z oder Offset. Gleichheit und Obergrenze schließen die genannte Sekunde bzw. Minute ein.",
                "ISO timestamp with Z or offset. Equality and upper bound include the specified second or minute."
            )
            : nil)
    }
    @objc private func fieldChanged() {
        let field = fieldPopup.selectedItem?.representedObject as? String ?? "name"
        if !["modified", "created"].contains(field), dateRange != nil { dateRange = nil; valueField.stringValue = "" }
        let selected = operatorPopup.selectedItem?.representedObject as? String ?? "contains"
        refreshField(selectedOperator: selected)
        onFieldChange?()
        onChange?()
    }
    @objc private func changed() { onChange?() }
    @objc private func editDate() {
        guard let window, window.attachedSheet == nil, dateEditor == nil else { return }
        let editor = DateRangeEditor(spec: dateRange, title: tr("Datum der Bedingung", "Condition Date"))
        dateEditor = editor
        editor.present(on: window) { [weak self] result in
            guard let self else { return }; self.dateEditor = nil
            guard let result else { return }
            self.dateRange = result.0; self.valueField.stringValue = ""
            self.refreshField(selectedOperator: self.operatorPopup.selectedItem?.representedObject as? String ?? "equals")
            self.onChange?()
        }
    }
    func stopDateEditorForTermination() { dateEditor?.stopForTermination() }
}

final class CriteriaGroupView: NSPopUpButton {
    let nodeID: String
    var onChange: (() -> Void)?
    init(id: String, op: String = "and") {
        nodeID = id
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 26), pullsDown: false)
        for key in ["and", "or"] {
            addItem(withTitle: CriteriaEditorView.labels[key]!)
            lastItem?.representedObject = key
        }
        selectItem(withTitle: CriteriaEditorView.labels[op]!)
        target = self
        action = #selector(changed)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    var groupOperator: String { selectedItem?.representedObject as? String ?? "and" }
    @objc private func changed() { onChange?() }
}

final class CriteriaEditorView: NSStackView, NSRuleEditorDelegate {
    var allowedFields = CriteriaEditorView.fields
    let editor = NSRuleEditor(frame: NSRect(x: 0, y: 0, width: 850, height: 64))
    let scroll = NSScrollView()
    let issueLabel = NSTextField(wrappingLabelWithString: "")
    let addButton = NSButton(title: tr("Bedingung hinzufügen", "Add Condition"), target: nil, action: nil)
    let groupButton = NSButton(title: tr("Gruppe hinzufügen", "Add Group"), target: nil, action: nil)
    let replaceButton = NSButton(title: tr("Neue Kriterien anlegen", "Create New Criteria"), target: nil, action: nil)
    var onChange: (() -> Void)?
    private var updating = false
    private var changeScheduled = false
    private var freshIDs: [Int: String] = [:]
    private var wrapperID = UUID().uuidString
    private var originalJSON: String?
    private var unsupportedJSON: String?
    private var validationMessage: String?
    private var editingAllowed = true

    func stopDateEditorsForTermination() {
        for row in 0..<editor.numberOfRows {
            editor.displayValues(forRow: row).compactMap { $0 as? CriteriaValueView }.forEach { $0.stopDateEditorForTermination() }
        }
    }
    static let fields = CriteriaCatalog.fields
    static let numericFields = CriteriaCatalog.numericFields
    static let labels = CriteriaCatalog.labels
    static func operators(for field: String) -> [String] { CriteriaCatalog.operators(for: field) }
    static func operatorTitle(_ key: String, field: String) -> String { CriteriaCatalog.operatorTitle(key, field: field) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        editor.delegate = self
        editor.nestingMode = .compound
        editor.canRemoveAllRows = false
        editor.rowHeight = 34
        editor.autoresizingMask = [.width]
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addButton.target = self
        addButton.action = #selector(addCondition)
        groupButton.target = self
        groupButton.action = #selector(addGroup)
        groupButton.toolTip = tr(
            "Eine UND-/ODER-Untergruppe hinzufügen; in einer Zeile geht auch ⌥+",
            "Add an AND/OR subgroup; inside a row you can also press ⌥+"
        )
        replaceButton.target = self
        replaceButton.action = #selector(replaceUnsupported)
        let buttons = NSStackView(views: [addButton, groupButton, replaceButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        issueLabel.textColor = .systemRed
        addArrangedSubview(buttons)
        addArrangedSubview(scroll)
        addArrangedSubview(issueLabel)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            issueLabel.widthAnchor.constraint(equalTo: widthAnchor),
            issueLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),
        ])
        replaceButton.isHidden = true
        loadJSON(nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        var requiredWidth: CGFloat = 740
        for row in 0..<editor.numberOfRows {
            var parent = editor.parentRow(forRow: row)
            var rowDepth = 0
            while parent >= 0 { rowDepth += 1; parent = editor.parentRow(forRow: parent) }
            let metadata = editor.displayValues(forRow: row).compactMap { $0 as? CriteriaValueView }
                .contains { $0.node.field == "metadata" }
            requiredWidth = max(requiredWidth, 740 + (metadata ? 160 : 0) + CGFloat(rowDepth) * 30)
        }
        editor.setFrameSize(NSSize(width: max(requiredWidth, scroll.contentSize.width),
                                   height: max(64, CGFloat(editor.numberOfRows) * editor.rowHeight)))
    }

    func loadJSON(_ text: String?) {
        originalJSON = text
        unsupportedJSON = nil
        validationMessage = nil
        if let text, let node = CriteriaNode.fromJSON(text) {
            rebuild(node)
        } else if text != nil {
            unsupportedJSON = text
            rebuild(CriteriaNode(groupOperator: "and", children: [CriteriaNode()]))
        } else {
            rebuild(CriteriaNode(groupOperator: "and", children: [CriteriaNode()]))
        }
        allowEditing(unsupportedJSON == nil)
        replaceButton.isHidden = unsupportedJSON == nil
        refreshIssue()
    }

    private func rebuild(_ node: CriteriaNode) {
        updating = true
        defer { updating = false; needsLayout = true }
        if editor.numberOfRows > 0 {
            editor.removeRows(at: IndexSet(integersIn: 0..<editor.numberOfRows), includeSubrows: true)
        }
        freshIDs.removeAll()
        append(node, parent: -1)
    }

    private func valueView(_ node: CriteriaNode) -> CriteriaValueView {
        let view = CriteriaValueView(id: node.id, field: node.field, op: node.matchOperator,
                                     value: node.value, caseSensitive: node.caseSensitive, negate: node.negate,
                                     metadataField: node.metadataField, allowedFields: allowedFields, dateRange: node.dateRange)
        view.onFieldChange = { [weak self, weak view] in
            guard let self, let view,
                  let row = (0..<self.editor.numberOfRows).first(where: {
                      self.editor.displayValues(forRow: $0).contains { ($0 as? CriteriaValueView) === view }
                  }) else { return }
            self.updating = true
            self.editor.setCriteria(["condition"], andDisplayValues: [view], forRowAt: row)
            self.updating = false
        }
        view.onChange = { [weak self] in self?.changed() }
        return view
    }

    private func groupView(_ node: CriteriaNode) -> CriteriaGroupView {
        let view = CriteriaGroupView(id: node.id, op: node.groupOperator ?? "and")
        view.onChange = { [weak self] in self?.changed() }
        return view
    }

    private func append(_ node: CriteriaNode, parent: Int) {
        let row = editor.numberOfRows
        if node.groupOperator != nil {
            editor.insertRow(at: row, with: .compound, asSubrowOfRow: parent, animate: false)
            editor.setCriteria(["group"], andDisplayValues: [groupView(node)], forRowAt: row)
            for child in node.children { append(child, parent: row) }
        } else {
            editor.insertRow(at: row, with: .simple, asSubrowOfRow: parent, animate: false)
            editor.setCriteria(["condition"], andDisplayValues: [valueView(node)], forRowAt: row)
        }
    }

    // AppKit verschiebt Zeilenindizes. Die Kennung liegt deshalb an den
    // individuellen Zeilenansichten. Eigene Popups liegen innerhalb dieser
    // Ansichten; AppKit verwaltet nur Hierarchie, Einrückung und +/-.
    func identifier(forRow row: Int) -> String {
        if row >= 0 && row < editor.numberOfRows {
            for value in editor.displayValues(forRow: row) {
                if let view = value as? CriteriaGroupView { return view.nodeID }
                if let view = value as? CriteriaValueView { return view.nodeID }
            }
        }
        if let id = freshIDs[row] { return id }
        let id = UUID().uuidString
        freshIDs[row] = id
        return id
    }

    func node(at row: Int) -> CriteriaNode? {
        let id = identifier(forRow: row)
        if editor.rowType(forRow: row) == .compound {
            guard let view = editor.displayValues(forRow: row).compactMap({ $0 as? CriteriaGroupView }).first
            else { return nil }
            let indices = editor.subrowIndexes(forRow: row)
            let children = indices.compactMap { node(at: $0) }
            guard children.count == indices.count else { return nil }
            return CriteriaNode(id: id, groupOperator: view.groupOperator, children: children)
        }
        guard let view = editor.displayValues(forRow: row).compactMap({ $0 as? CriteriaValueView }).first
        else { return nil }
        return view.node
    }

    var root: CriteriaNode? {
        let indices = editor.subrowIndexes(forRow: -1)
        let children = indices.compactMap { node(at: $0) }
        guard !children.isEmpty, children.count == indices.count else { return nil }
        return children.count == 1 ? children[0]
            : CriteriaNode(id: wrapperID, groupOperator: "and", children: children)
    }

    var queryJSON: String { unsupportedJSON ?? originalJSON ?? root?.json ?? "{}" }

    var inputIssue: String? {
        if unsupportedJSON != nil {
            return tr(
                "Diese Kriterien lassen sich hier nicht bearbeiten. Sie bleiben vollständig erhalten.",
                "These criteria cannot be edited here. They are preserved intact."
            )
        }
        guard let root else { return tr("Die Kriterien konnten nicht vollständig gelesen werden.", "The criteria could not be read completely.") }
        if root.identifiers.count > 256 {
            return tr(
                "Die Kriterien sind insgesamt zu umfangreich. Bitte weniger oder kürzere Bedingungen verwenden.",
                "The criteria are too large overall. Please use fewer or shorter conditions."
            )
        }
        var number = 0
        func issue(_ node: CriteriaNode, depth: Int) -> String? {
            if depth > 16 { return tr("Die Kriterien dürfen höchstens 16 Ebenen enthalten.", "Criteria may contain at most 16 nesting levels.") }
            if node.groupOperator != nil {
                if node.children.isEmpty { return tr("Eine Gruppe enthält noch keine Bedingung.", "A group does not yet contain any condition.") }
                for child in node.children { if let result = issue(child, depth: depth + 1) { return result } }
                return nil
            }
            number += 1
            if number > 128 { return tr("Höchstens 128 Bedingungen sind möglich.", "At most 128 conditions are allowed.") }
            if node.value.isEmpty && !(node.field == "extension" && node.matchOperator == "equals") {
                return L10n.isGerman ? "Bedingung \(number): Wert fehlt." : "Condition \(number): Value is missing."
            }
            if node.value.utf8.count > 4096 || node.value.utf8.contains(0) {
                return L10n.isGerman
                    ? "Bedingung \(number): Der Wert ist zu lang oder enthält ein NUL-Zeichen."
                    : "Condition \(number): Value is too long or contains a NUL byte."
            }
            return nil
        }
        if let issue = issue(root, depth: 1) { return issue }
        return root.json.utf8.count > 64 * 1024
            ? tr(
                "Die Kriterien sind insgesamt zu umfangreich. Bitte weniger oder kürzere Bedingungen verwenden.",
                "The criteria are too large overall. Please use fewer or shorter conditions."
            )
            : nil
    }

    private func refreshIssue() {
        issueLabel.stringValue = inputIssue ?? validationMessage ?? ""
        needsLayout = true
    }

    private func changed() {
        guard !updating else { return }
        originalJSON = nil
        validationMessage = nil
        refreshIssue()
        onChange?()
    }

    private func insertionParent() -> Int {
        let selected = editor.selectedRowIndexes.first ?? 0
        guard selected < editor.numberOfRows else { return -1 }
        return editor.rowType(forRow: selected) == .compound
            ? selected : editor.parentRow(forRow: selected)
    }

    private func insertionIndex(parent: Int) -> Int {
        guard parent >= 0 else { return editor.numberOfRows }
        var index = parent + 1
        while index < editor.numberOfRows {
            var ancestor = editor.parentRow(forRow: index)
            while ancestor >= 0 && ancestor != parent { ancestor = editor.parentRow(forRow: ancestor) }
            if ancestor != parent { break }
            index += 1
        }
        return index
    }

    @objc func addCondition(_ sender: Any?) {
        let parent = insertionParent()
        let index = insertionIndex(parent: parent)
        editor.insertRow(at: index, with: .simple, asSubrowOfRow: parent, animate: true)
        editor.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }

    @objc func addGroup(_ sender: Any?) {
        let parent = insertionParent()
        let index = insertionIndex(parent: parent)
        updating = true
        editor.insertRow(at: index, with: .compound, asSubrowOfRow: parent, animate: false)
        editor.insertRow(at: index + 1, with: .simple, asSubrowOfRow: index, animate: false)
        updating = false
        editor.selectRowIndexes(IndexSet(integer: index + 1), byExtendingSelection: false)
        freshIDs.removeAll()
        changed()
    }

    @objc private func replaceUnsupported() { loadJSON(nil); changed() }

    func allowEditing(_ allowed: Bool) {
        let allowed = allowed && unsupportedJSON == nil
        editingAllowed = allowed
        if editor.isEditable != allowed { editor.isEditable = allowed }
        addButton.isEnabled = allowed
        groupButton.isEnabled = allowed
        for row in 0..<editor.numberOfRows {
            for value in editor.displayValues(forRow: row) {
                if let view = value as? CriteriaValueView {
                    view.fieldPopup.isEnabled = allowed
                    view.operatorPopup.isEnabled = allowed
                    view.valueField.isEnabled = allowed
                    view.caseButton.isEnabled = allowed
                } else if let view = value as? CriteriaGroupView { view.isEnabled = allowed }
            }
        }
    }

    func showValidationIssue(_ message: String?) {
        var friendly = message
        var condition = 0
        for row in 0..<editor.numberOfRows where editor.rowType(forRow: row) == .simple {
            condition += 1
            let rowID = identifier(forRow: row)
            let replacement = L10n.isGerman ? "Bedingung \(condition):" : "Condition \(condition):"
            friendly = friendly?
                .replacingOccurrences(of: "Bedingung " + rowID + ":", with: replacement)
                .replacingOccurrences(of: "Condition " + rowID + ":", with: replacement, options: .caseInsensitive)
        }
        validationMessage = friendly
        refreshIssue()
    }

    func preserveUnsupported(_ text: String) {
        unsupportedJSON = text
        allowEditing(false)
        replaceButton.isHidden = false
        refreshIssue()
    }

    func ruleEditor(_ editor: NSRuleEditor, numberOfChildrenForCriterion criterion: Any?,
                    with rowType: NSRuleEditor.RowType) -> Int { criterion == nil ? 1 : 0 }
    func ruleEditor(_ editor: NSRuleEditor, child index: Int, forCriterion criterion: Any?,
                    with rowType: NSRuleEditor.RowType) -> Any { rowType == .compound ? "group" : "condition" }
    func ruleEditor(_ editor: NSRuleEditor, displayValueForCriterion criterion: Any, inRow row: Int) -> Any {
        let id = identifier(forRow: row)
        return editor.rowType(forRow: row) == .compound
            ? groupView(CriteriaNode(id: id, groupOperator: "and")) : valueView(CriteriaNode(id: id))
    }
    func ruleEditorRowsDidChange(_ notification: Notification) {
        guard !updating, !changeScheduled else { return }
        changeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.changeScheduled = false
            self.freshIDs.removeAll()
            self.allowEditing(self.editingAllowed)
            self.changed()
        }
    }
}

final class CriteriaControl: NSStackView {
    var isResultFilter = false
    let enabledButton = NSButton(checkboxWithTitle: tr("Zusätzliche Kriterien", "Additional Criteria"), target: nil, action: nil)
    let editButton = NSButton(title: tr("Bearbeiten…", "Edit…"), target: nil, action: nil)
    let summaryLabel = NSTextField(labelWithString: "")
    var onChange: (() -> Void)?
    private var storedJSON: String?
    private(set) var sheet: NSWindow?
    private(set) var editingView: CriteriaEditorView?
    private var applyButton: NSButton?
    private var validationRun: SearchRunner?
    private var validationTask: DispatchWorkItem?
    private var validationGeneration = UUID()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        enabledButton.target = self
        enabledButton.action = #selector(toggleEnabled)
        editButton.target = self
        editButton.action = #selector(edit)
        summaryLabel.textColor = .secondaryLabelColor
        addArrangedSubview(enabledButton)
        addArrangedSubview(editButton)
        addArrangedSubview(summaryLabel)
        refreshSummary()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    var queryJSON: String? { enabledButton.state == .on ? storedJSON : nil }
    var isEditing: Bool { sheet != nil }

    func applyJSON(_ text: String?) {
        cancelValidation()
        if let sheet, let parent = sheet.sheetParent { parent.endSheet(sheet, returnCode: .cancel) }
        storedJSON = text
        enabledButton.state = text == nil ? .off : .on
        refreshSummary()
    }

    private func refreshSummary() {
        if let text = queryJSON {
            summaryLabel.stringValue = CriteriaNode.fromJSON(text).map {
                let count = $0.conditionCount
                return L10n.isGerman
                    ? "\(count) Bedingung\(count == 1 ? "" : "en")"
                    : (count == 1 ? "1 condition" : "\(count) conditions")
            } ?? tr("Nicht darstellbar", "Not representable")
        } else { summaryLabel.stringValue = "" }
    }

    @objc private func toggleEnabled() {
        if enabledButton.state == .on && storedJSON == nil { edit(nil); return }
        refreshSummary()
        onChange?()
    }

    @objc func edit(_ sender: Any?) {
        guard let parent = window, sheet == nil else { return }
        let view = CriteriaEditorView()
        if isResultFilter { view.allowedFields = CriteriaEditorView.fields.filter { !["content", "metadata"].contains($0) } }
        view.loadJSON(storedJSON)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 360),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = isResultFilter
            ? tr("Trefferliste filtern", "Filter Hit List")
            : tr("Zusätzliche Suchkriterien", "Additional Search Criteria")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 760, height: 300)
        let help = NSTextField(wrappingLabelWithString: isResultFilter
            ? tr(
                "Filtert nur die vorhandenen Treffer, ohne Dateien erneut zu lesen. Fehlende Fakten erfüllen auch negative Bedingungen nicht. Ein neuer Suchlauf setzt den Ansichtsfilter zurück.",
                "Filters only the existing hits without re-reading files. Missing facts do not satisfy negated conditions either. A new search run resets the view filter."
            )
            : tr(
                "Diese Bedingungen gelten zusätzlich zur Suche oben. + fügt eine Bedingung hinzu, ⌥+ eine Gruppe. Fehlende oder nicht lesbare Werte erfüllen auch negative Bedingungen nicht.",
                "These conditions apply in addition to the search above. + adds a condition, ⌥+ adds a group. Missing or unreadable values do not satisfy negated conditions either."
            ))
        let cancel = NSButton(title: tr("Abbrechen", "Cancel"), target: self, action: #selector(cancelEditing))
        cancel.keyEquivalent = "\u{1b}"
        let apply = NSButton(title: tr("Übernehmen", "Apply"), target: self, action: #selector(applyEditing))
        apply.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, apply])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let stack = NSStackView(views: [help, view, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            help.widthAnchor.constraint(equalTo: stack.widthAnchor),
            view.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
        ])
        editingView = view
        applyButton = apply
        apply.isEnabled = false
        view.onChange = { [weak self] in self?.validateDraft() }
        sheet = window
        parent.beginSheet(window) { [weak self, weak view] response in
            guard let self else { return }
            self.cancelValidation()
            if response == .OK, let view {
                self.storedJSON = view.queryJSON
                self.enabledButton.state = .on
                self.onChange?()
            } else if self.storedJSON == nil { self.enabledButton.state = .off }
            self.sheet = nil
            self.editingView = nil
            self.applyButton = nil
            self.refreshSummary()
        }
        validateDraft(initial: storedJSON != nil)
    }

    private func cancelValidation() {
        validationGeneration = UUID()
        validationTask?.cancel()
        validationTask = nil
        validationRun?.cancel()
        validationRun = nil
    }

    func stopForTermination() {
        editingView?.stopDateEditorsForTermination()
        validationRun?.stopForTermination(deadline: ProcessInfo.processInfo.systemUptime + 0.5)
        cancelValidation()
    }

    private func validateDraft(initial: Bool = false) {
        cancelValidation()
        applyButton?.isEnabled = false
        guard let view = editingView else { return }
        view.showValidationIssue(nil)
        if !initial, view.inputIssue != nil { return }
        let text = view.queryJSON
        guard let cli = findCLI() else {
            view.showValidationIssue(tr("Der Suchkern wurde nicht gefunden.", "The search engine was not found."))
            return
        }
        if initial { view.allowEditing(false) }
        view.showValidationIssue(tr("Kriterien werden geprüft…", "Validating criteria…"))
        let generation = validationGeneration
        let task = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, generation == self.validationGeneration else { return }
            let run = SearchRunner()
            self.validationRun = run
            run.start(arguments: ["-u", cli, self.isResultFilter ? "--validate-result-filter" : "--validate-criteria", "--criteria-json=" + text]
                      + DateRangeTransport.referenceArguments(DateRangeTransport.criteriaHasRanges(text) ? DateRangeTransport.referenceNow() : nil),
                      onBatch: { _, _ in }, completion: { [weak self, weak view] exit in
                guard let self, let view, generation == self.validationGeneration else { return }
                self.validationRun = nil
                let valid = exit.reason == .exit && exit.status == 0
                // Foundation verwirft doppelte JSON-Schlüssel beim Lesen. Ein
                // solcher Altstand darf deshalb nicht unbemerkt editierbar werden.
                let hasDuplicateKey = exit.errorMessage?.contains("doppeltes JSON-Feld:") == true
                    || exit.errorMessage?.localizedCaseInsensitiveContains("duplicate json") == true
                if initial && hasDuplicateKey {
                    view.preserveUnsupported(text)
                } else if initial { view.allowEditing(true) }
                view.showValidationIssue(valid ? nil : (exit.errorMessage ?? tr("Die Kriterien konnten nicht geprüft werden.", "Criteria could not be validated.")))
                self.applyButton?.isEnabled = valid && view.inputIssue == nil
            })
        }
        validationTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: task)
    }

    @objc private func cancelEditing() {
        if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    }
    @objc private func applyEditing() {
        guard applyButton?.isEnabled == true, editingView?.inputIssue == nil else { return }
        if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .OK) }
    }
}
