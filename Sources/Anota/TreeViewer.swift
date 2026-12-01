import AppKit
import AnotaCore
import SwiftUI

/// Structured tree viewer for JSON / YAML / TOML / INI / .env / plist.
/// Virtualised with NSTableView over flattened visible rows so 50K+ node files open and expand without blocking.
struct TreeViewer: View {
    let ws: Workspace
    let buffer: Buffer
    @State private var tree: Result<TreeItem, ParseError>?
    @State private var shown: TreeItem?
    @State private var filter = ""
    @State private var expanded: Set<String> = []
    @State private var editing: TreeItem?
    @State private var editText = ""
    private var theme: String { EditorSettings.shared.theme }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Filter keys and values", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 120, idealWidth: 220, maxWidth: 280)
                Spacer()
                Button("Expand All") { if let s = shown { expanded = Set(s.containerIDs) } }
                Button("Collapse All") { expanded = shown.map { [$0.id] } ?? [] }
                if buffer.language == .json {
                    Button("Format") { Task { await ws.format(buffer) } }.help("Format Document (⌥⇧F)")
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            content
        }
        .background(Theme.surfaceColor)
        .task(id: buffer.revision) {
            let text = buffer.text, language = buffer.language, plist = buffer.isPlist, revision = buffer.revision
            let parsed = await Self.parse(text: text, language: language, plist: plist)
            guard !Task.isCancelled, buffer.revision == revision else { return }
            if tree == nil, case .success(let t) = parsed {
                // Open root and compact top-level containers; keep multi-thousand arrays collapsed by default.
                expanded = Set([t.id] + (t.children ?? []).filter { ($0.children?.count ?? 0) > 0 && ($0.children?.count ?? 0) <= 100 }.map(\.id))
            }
            tree = parsed
            if filter.trimmingCharacters(in: .whitespaces).isEmpty {
                shown = try? parsed.get()
            }
        }
        .task(id: FilterKey(treeReady: tree != nil, revision: buffer.revision, filter: filter)) {
            guard case .success(let root)? = tree else { shown = nil; return }
            let f = filter.trimmingCharacters(in: .whitespaces)
            if f.isEmpty { shown = root; return }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let filtered = await Task.detached { root.filtered(f) }.value
            guard !Task.isCancelled else { return }
            shown = filtered
        }
        .alert("Edit Value", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Value", text: $editText)
            Button("Save") { commitEdit() }
            Button("Cancel", role: .cancel) { editing = nil }
        } message: {
            Text(editing?.id ?? "")
        }
    }

    private struct FilterKey: Equatable {
        let treeReady: Bool
        let revision: Int
        let filter: String
    }

    static func parse(text: String, language: Language, plist: Bool) async -> Result<TreeItem, ParseError> {
        await Task.detached {
            Result { () throws -> Node in
                if plist { return try Plist.parse(text) }
                switch language {
                case .ini, .dotenv: return INI.parse(text)
                case .yaml: return try YAML.parse(text)
                case .toml: return try TOML.parse(text)
                default: return try JSON.parse(text)
                }
            }.map { TreeItem.build($0) }
             .mapError { $0 as? ParseError ?? ParseError(message: "\($0)", line: 1, column: 1) }
        }.value
    }

    @ViewBuilder private var content: some View {
        switch tree {
        case nil:
            ProgressView("Parsing \(buffer.language.displayName)…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failure(let e):
            ContentUnavailableView {
                Label("Can't parse \(buffer.language.displayName)", systemImage: "exclamationmark.triangle")
            } description: {
                Text(e.description)
            } actions: {
                Button("Show in Text") {
                    buffer.viewMode = .text
                    buffer.reveal = offset(line: e.line, column: e.column)
                }
            }
        case .success:
            let f = filter.trimmingCharacters(in: .whitespaces)
            if let root = shown {
                TreeTableView(root: root, expanded: $expanded, forceOpen: !f.isEmpty, theme: theme, actions: actions)
            } else if !f.isEmpty {
                ContentUnavailableView.search(text: filter)
            } else {
                ProgressView("Building tree…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var actions: TreeActions {
        TreeActions(
            copyValue: { item in
                let s = item.range.map { (buffer.text as NSString).substring(with: $0) } ?? item.displayValue
                copy(item.children == nil && buffer.language != .json ? unquoted(item) : s)
            },
            copyPath: { copy($0.id) },
            showInText: { item in
                guard let r = item.range else { return }
                buffer.viewMode = .text
                buffer.reveal = r
            },
            edit: buffer.language == .json ? { item in
                editText = unquoted(item)
                editing = item
            } : nil)
    }

    private func unquoted(_ item: TreeItem) -> String {
        if case .string(let s) = item.value { return s }
        return item.displayValue
    }

    private func commitEdit() {
        guard let item = editing, let range = item.range else { return }
        editing = nil
        let literal: String
        if case .string = item.value { literal = JSON.quote(editText) } else { literal = editText }
        guard (try? JSON.parse(literal)) != nil else { NSSound.beep(); return }
        buffer.replace(range, with: literal)
    }

    private func offset(line: Int, column: Int) -> NSRange {
        let ns = buffer.text as NSString
        var loc = 0
        for _ in 1..<max(line, 1) {
            let r = ns.lineRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(r)
        }
        return NSRange(location: min(loc + column - 1, ns.length), length: 0)
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

struct TreeActions {
    let copyValue: (TreeItem) -> Void
    let copyPath: (TreeItem) -> Void
    let showInText: (TreeItem) -> Void
    let edit: ((TreeItem) -> Void)?
}

struct FlatTreeRow {
    let item: TreeItem
    let depth: Int
    let isContainer: Bool
    let isExpanded: Bool
}

struct TreeTableView: NSViewRepresentable {
    let root: TreeItem
    @Binding var expanded: Set<String>
    let forceOpen: Bool
    let theme: String
    let actions: TreeActions

    func makeCoordinator() -> Coordinator { Coordinator(expanded: $expanded, actions: actions) }

    func makeNSView(context: Context) -> NSScrollView {
        let tv = TreeNSTableView()
        tv.headerView = nil
        tv.usesAlternatingRowBackgroundColors = true
        tv.style = .plain
        tv.rowHeight = 22
        tv.intercellSpacing = NSSize(width: 0, height: 0)
        tv.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let col = NSTableColumn(identifier: .init("tree"))
        col.resizingMask = .autoresizingMask
        tv.addTableColumn(col)
        tv.dataSource = context.coordinator
        tv.delegate = context.coordinator
        tv.coordinator = context.coordinator
        tv.target = context.coordinator
        tv.doubleAction = #selector(Coordinator.doubleClicked(_:))
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        context.coordinator.tableView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        scroll.appearance = Theme.appearance
        scroll.backgroundColor = Theme.backgroundColor
        context.coordinator.tableView?.backgroundColor = Theme.backgroundColor
        context.coordinator.expanded = $expanded
        context.coordinator.actions = actions
        context.coordinator.update(root: root, expandedSet: expanded, forceOpen: forceOpen, theme: theme)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var tableView: NSTableView?
        var expanded: Binding<Set<String>>
        var actions: TreeActions
        var rows: [FlatTreeRow] = []
        private var lastSignature: (rootID: String, count: Int, expanded: Set<String>, forceOpen: Bool, firstVal: String, theme: String)?

        init(expanded: Binding<Set<String>>, actions: TreeActions) {
            self.expanded = expanded
            self.actions = actions
        }

        func update(root: TreeItem, expandedSet: Set<String>, forceOpen: Bool, theme: String) {
            let sample = root.children?.first?.displayValue ?? root.displayValue
            let sig = (root.id, root.count, expandedSet, forceOpen, sample, theme)
            if let last = lastSignature,
               last.rootID == sig.0, last.count == sig.1, last.expanded == sig.2,
               last.forceOpen == sig.3, last.firstVal == sig.4, last.theme == sig.5,
               !rows.isEmpty { return }
            lastSignature = sig
            var built: [FlatTreeRow] = []
            func append(_ node: TreeItem, depth: Int) {
                let kids = node.children ?? []
                let hasKids = !kids.isEmpty
                let open = hasKids && (forceOpen || expandedSet.contains(node.id))
                built.append(FlatTreeRow(item: node, depth: depth, isContainer: hasKids, isExpanded: open))
                if open {
                    for child in kids { append(child, depth: depth + 1) }
                }
            }
            if let kids = root.children {
                for child in kids { append(child, depth: 0) }
            } else {
                append(root, depth: 0)
            }
            rows = built
            tableView?.reloadData()
        }

        func toggle(_ id: String) {
            var next = expanded.wrappedValue
            if next.contains(id) { next.remove(id) } else { next.insert(id) }
            expanded.wrappedValue = next
        }

        @objc func doubleClicked(_ sender: Any?) {
            guard let tv = tableView else { return }
            let r = tv.clickedRow >= 0 ? tv.clickedRow : tv.selectedRow
            guard rows.indices.contains(r) else { return }
            let row = rows[r]
            if row.isContainer {
                toggle(row.item.id)
            } else {
                actions.edit?(row.item)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tv: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row) else { return nil }
            let data = rows[row]
            let id = NSUserInterfaceItemIdentifier("treeCell")
            let cell = (tv.makeView(withIdentifier: id, owner: nil) as? TreeCellView) ?? TreeCellView(identifier: id)
            cell.configure(with: data) { [weak self] in self?.toggle(data.item.id) }
            return cell
        }
    }
}

final class TreeNSTableView: NSTableView {
    weak var coordinator: TreeTableView.Coordinator?

    override func accessibilityRows() -> [any NSAccessibilityRow]? {
        guard numberOfRows > 500 else { return super.accessibilityRows() }
        return super.accessibilityVisibleRows()
    }

    override func keyDown(with event: NSEvent) {
        guard let c = coordinator, selectedRow >= 0, c.rows.indices.contains(selectedRow) else {
            super.keyDown(with: event); return
        }
        let row = c.rows[selectedRow]
        switch event.keyCode {
        case 124 where row.isContainer && !row.isExpanded:  // Right arrow expands
            c.toggle(row.item.id)
        case 123 where row.isContainer && row.isExpanded:   // Left arrow collapses
            c.toggle(row.item.id)
        case 36, 76:                                         // Return / Enter toggles or edits
            if row.isContainer { c.toggle(row.item.id) } else { c.actions.edit?(row.item) }
        default:
            super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) {
        guard let c = coordinator, selectedRow >= 0, c.rows.indices.contains(selectedRow) else { return }
        c.actions.copyValue(c.rows[selectedRow].item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let r = row(at: p)
        guard let c = coordinator, r >= 0, c.rows.indices.contains(r) else { return nil }
        if !selectedRowIndexes.contains(r) { selectRowIndexes([r], byExtendingSelection: false) }
        let item = c.rows[r].item
        let menu = NSMenu()
        menu.addItem(menuItem("Copy Value") { c.actions.copyValue(item) })
        menu.addItem(menuItem("Copy Path") { c.actions.copyPath(item) })
        if item.range != nil { menu.addItem(menuItem("Show in Text") { c.actions.showInText(item) }) }
        if let edit = c.actions.edit, item.children == nil, item.range != nil {
            menu.addItem(.separator())
            menu.addItem(menuItem("Edit Value…") { edit(item) })
        }
        return menu
    }

    private func menuItem(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(TreeMenuTarget.fire), keyEquivalent: "")
        let t = TreeMenuTarget(run)
        i.target = t
        i.representedObject = t
        return i
    }
}

private final class TreeMenuTarget: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

private final class TreeCellView: NSTableCellView {
    private let toggleButton = NSButton()
    private let label = NSTextField(labelWithString: "")
    private var leadingConstraint: NSLayoutConstraint!
    private var onToggle: (() -> Void)?
    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        toggleButton.bezelStyle = .inline
        toggleButton.isBordered = false
        toggleButton.imagePosition = .imageOnly
        toggleButton.target = self
        toggleButton.action = #selector(tapped)
        toggleButton.translatesAutoresizingMaskIntoConstraints = false
        label.font = Self.font
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toggleButton)
        addSubview(label)
        leadingConstraint = toggleButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
        NSLayoutConstraint.activate([
            leadingConstraint,
            toggleButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggleButton.widthAnchor.constraint(equalToConstant: 16),
            toggleButton.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: toggleButton.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapped() { onToggle?() }

    func configure(with row: FlatTreeRow, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        leadingConstraint.constant = CGFloat(row.depth) * 16 + 8
        toggleButton.isHidden = !row.isContainer
        if row.isContainer {
            let symbol = row.isExpanded ? "chevron.down" : "chevron.right"
            toggleButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: row.isExpanded ? "Collapse" : "Expand")?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            toggleButton.contentTintColor = .secondaryLabelColor
        }
        let item = row.item
        let keyText: String = {
            if let k = item.key { return k + ": " }
            guard let open = item.id.lastIndex(of: "[") else { return "" }
            return String(item.id[item.id.index(after: open)...].dropLast()) + ": "
        }()
        let valColor: NSColor = switch item.value {
        case .object, .array: .secondaryLabelColor
        case .string: Theme.color(.string)
        case .number: Theme.color(.number)
        case .bool, .null: Theme.color(.keyword)
        }
        let attr = NSMutableAttributedString(
            string: keyText,
            attributes: [.font: Self.font, .foregroundColor: item.key == nil ? NSColor.secondaryLabelColor : Theme.color(.key)])
        attr.append(NSAttributedString(
            string: item.displayValue,
            attributes: [.font: Self.font, .foregroundColor: valColor]))
        label.attributedStringValue = attr
        toolTip = item.id
    }
}
