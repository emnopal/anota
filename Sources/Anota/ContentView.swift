import AnotaCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var ws: Workspace

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { ws.sidebarVisible ? .all : .detailOnly },
            set: { ws.sidebarVisible = $0 != .detailOnly })) {
            Sidebar(ws: ws)
                .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 400)
        } detail: {
            VStack(spacing: 0) {
                UpdateBanner()
                PaneLayoutView(ws: ws, node: ws.paneLayout, selectionID: ws.active?.id)
                if ws.active != nil {
                    StatusBar(ws: ws).id(ws.active?.id)
                }
            }
        }
        .preferredColorScheme(["Dark", "Midnight"].contains(EditorSettings.shared.theme) ? .dark : ["Light", "Solarized"].contains(EditorSettings.shared.theme) ? .light : nil)
        .sheet(item: $ws.palette) { mode in PaletteView(ws: ws, mode: mode) }
        .navigationTitle(ws.active?.name ?? "Anota")
        .navigationSubtitle(subtitle)
        .toolbar {
            // Always present, content conditional: adding/removing the item itself, or changing the
            // segment count in place, left a stale glass capsule (e.g. 3 icons for a 2-mode file).
            ToolbarItem(placement: .principal) {
                if let b = ws.active, b.modes.count > 1 {
                    Picker("View", selection: Binding(get: { b.viewMode }, set: { b.viewMode = $0 })) {
                        ForEach(b.modes, id: \.self) { m in
                            Label(m.title, systemImage: m.symbol)
                                .accessibilityLabel(m.title)
                                .tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .help("View mode (⇧⌘V)")
                    .id(b.modes.map(\.rawValue).joined(separator: ","))
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { ws.verticalTabs.toggle() } label: {
                    Label("Tab Layout", systemImage: ws.verticalTabs ? "rectangle.topthird.inset.filled" : "list.bullet.rectangle")
                }
                .accessibilityLabel(ws.verticalTabs ? "Horizontal Tabs" : "Vertical Tabs")
                .help(ws.verticalTabs ? "Switch to horizontal tabs (⌥⌘T)" : "Switch to vertical tabs (⌥⌘T)")
                Toggle(isOn: $ws.wrap) { Label("Word Wrap", systemImage: "text.word.spacing") }
                    .help(ws.wrap ? "Turn off word wrap (⌥Z)" : "Wrap long lines (⌥Z)")
                Menu {
                    ForEach(SplitDirection.allCases) { direction in
                        Button("Split " + direction.title) { ws.split(direction) }
                    }
                } label: { Label("Split Editor", systemImage: "square.split.2x1") }
                .accessibilityLabel("Split Editor")
                .help("Split editor left, right, top, or bottom")
                Button {
                    if let b = ws.active { Task { await ws.format(b, selection: true) } }
                } label: { Label("Format", systemImage: "text.alignleft") }
                    .help("Format Document (⌥⇧F), or the selection if there is one")
                    .disabled(ws.active == nil || ws.active?.language.isBinaryData == true)
            }
        }
        .onChange(of: ws.active?.id, initial: true) {
            ws.find.attach(ws.active)
            let url = ws.active?.url
            ws.treeSelection = url.flatMap { ws.tree?.find($0) } != nil ? url : nil
        }
        .onChange(of: ws.active?.revision) { ws.find.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            ws.checkDisk()
        }
    }

    private var subtitle: String {
        guard let dir = ws.active?.url?.deletingLastPathComponent().path else { return "" }
        return (dir as NSString).abbreviatingWithTildeInPath
    }
}

// MARK: Sidebar

struct Sidebar: View {
    @Bindable var ws: Workspace

    var body: some View {
        VStack(spacing: 6) {
            Picker("Sidebar", selection: $ws.sidebarMode) {
                Label("Files", systemImage: "folder").labelStyle(.iconOnly).accessibilityLabel("Files").help("Files (⇧⌘E)").tag(Workspace.SidebarMode.files)
                Label("Search", systemImage: "magnifyingglass").labelStyle(.iconOnly).accessibilityLabel("Search").help("Search in Files (⇧⌘F)").tag(Workspace.SidebarMode.search)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.top, 2)
            if ws.verticalTabs {
                tabs
                Divider()
            }
            if ws.sidebarMode == .search {
                SearchPanel(ws: ws, search: ws.projectSearch)
            } else {
                files
            }
        }
    }

    /// Vertical tabs, pinned above both the file tree and the search panel.
    private var tabs: some View {
        let rows = ws.groups.reduce(0) { $0 + $1.tabs.count }
        return List {
            ForEach(Array(ws.groups.enumerated()), id: \.element.id) { i, g in
                Section {
                    ForEach(g.tabs) { b in VerticalTabRow(ws: ws, group: g, buffer: b) }
                        .onMove { from, to in g.tabs.move(fromOffsets: from, toOffset: to); ws.scheduleSave() }
                } header: {
                    HStack {
                        Text(ws.groups.count > 1 ? "Tabs · Group \(i + 1)" : "Tabs")
                        Spacer()
                        NewTabButton { ws.newFile(in: g) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .frame(height: min(max(CGFloat(rows) * 26 + CGFloat(ws.groups.count) * 28 + 8, 64), 260))
    }

    private var files: some View {
        VStack(spacing: 4) {
            TextField("Filter files", text: $ws.treeFilter)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)
            List(selection: $ws.treeSelection) {
                if let tree = ws.tree {
                    Section {
                        if ws.treeFilter.isEmpty {
                            ForEach(tree.children ?? []) { FileRow(ws: ws, node: $0) }
                        } else {
                            ForEach(ws.filteredFiles, id: \.self) { url in
                                Button { ws.open(url) } label: {
                                    Label(FileSearch.relativePath(url, root: tree.url), systemImage: Language.detect(url).symbol)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } header: {
                        HStack {
                            Text(tree.url.lastPathComponent)
                            Spacer()
                            Menu { FileContextMenu(ws: ws, url: tree.url) } label: {
                                Image(systemName: "ellipsis")
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .accessibilityLabel("Folder Actions")
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .onKeyPress(.return) {
                guard ws.renaming == nil, let url = ws.treeSelection else { return .ignored }
                if let node = ws.tree?.find(url), node.isDirectory {
                    node.expanded.toggle()
                } else {
                    ws.open(url)
                }
                return .handled
            }
            .overlay {
                if ws.tree == nil {
                    VStack(spacing: 8) {
                        Text("No Folder Open").foregroundStyle(.secondary)
                        Button("Open Folder…") { ws.openPanel() }
                    }
                }
            }
        }
    }
}

struct FileRow: View {
    @Bindable var ws: Workspace
    @Bindable var node: FileNode
    @FocusState private var renameFocused: Bool

    var body: some View {
        if node.isDirectory {
            DisclosureGroup(isExpanded: $node.expanded) {
                if let kids = node.children {
                    ForEach(kids) { FileRow(ws: ws, node: $0) }
                } else {
                    ProgressView().controlSize(.small)
                }
            } label: {
                if ws.renaming == node.url {
                    renameField
                } else {
                    Button {
                        node.expanded.toggle()
                    } label: {
                        Label(node.url.lastPathComponent, systemImage: "folder")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .tag(node.url)
            .contextMenu { FileContextMenu(ws: ws, url: node.url) }
            .onChange(of: node.expanded) { _, open in if open && node.children == nil { node.load() } }
        } else if ws.renaming == node.url {
            renameField
                .tag(node.url)
                .contextMenu { FileContextMenu(ws: ws, url: node.url) }
        } else {
            Button {
                ws.open(node.url)
            } label: {
                Label(node.url.lastPathComponent, systemImage: Language.detect(node.url).symbol)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tag(node.url)
            .contextMenu { FileContextMenu(ws: ws, url: node.url) }
            .onDrag { NSItemProvider(object: node.url as NSURL) }
        }
    }

    private var renameField: some View {
        TextField("Name", text: $ws.renameText)
            .focused($renameFocused)
            .onAppear { renameFocused = true }
            .onSubmit { ws.renameItem(node.url) }
            .onExitCommand { ws.renaming = nil }
    }
}

struct FileContextMenu: View {
    var ws: Workspace? = nil
    let url: URL
    var body: some View {
        if let ws {
            let directory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if directory {
                Button("New File") { ws.createItem(in: url, folder: false) }
                Button("New Folder") { ws.createItem(in: url, folder: true) }
            }
            Button("Rename…") { ws.renaming = url; ws.renameText = url.lastPathComponent }.disabled(url == ws.root)
            Button("Move to Trash", role: .destructive) { ws.trashItem(url) }.disabled(url == ws.root)
            Divider()
        }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        }
    }
}

struct VerticalTabRow: View {
    let ws: Workspace
    let group: EditorGroup
    let buffer: Buffer
    @State private var hover = false
    @GestureState private var dragActive = false

    var body: some View {
        let active = group.active === buffer
        HStack(spacing: 4) {
            Button {
                group.active = buffer
                ws.focusedID = group.id
            } label: {
                Label(buffer.name, systemImage: buffer.language.symbol)
                    .fontWeight(active ? .semibold : .regular)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(active ? .isSelected : [])
            CloseOrDirty(name: buffer.name, dirty: buffer.isDirty, visible: hover || active) { ws.close(buffer, in: group) }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .listRowBackground(active ? RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)).padding(.horizontal, 8) : nil)
        .contextMenu { TabContextMenu(ws: ws, group: group, buffer: buffer) }
        .onChange(of: dragActive) { _, active in
            if !active { ws.cancelTabDrag() }
        }
        .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($dragActive) { _, active, _ in active = true }
            .onChanged { value in
                if ws.draggingTabID != buffer.id || ws.draggingGroupID != group.id {
                    ws.cancelTabDrag()
                    ws.draggingTabID = buffer.id
                    ws.draggingGroupID = group.id
                }
                ws.dragTab(to: value.location)
            }
            .onEnded { value in ws.dragTab(to: value.location); ws.finishTabDrag() })
    }
}

// MARK: Tabs

struct TabBar: View {
    let ws: Workspace
    let group: EditorGroup
    var selectionID: UUID? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragActive = false
    @State private var width: CGFloat = 0
    @State private var dragging: UUID?
    @State private var pointerX: CGFloat = 0
    @State private var pointerY: CGFloat = 0
    @State private var grabX: CGFloat = 0
    @State private var dragWidth: CGFloat = 0

    var body: some View {
        let active = group.active
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(group.tabs) { b in
                            DraggableTab(ws: ws, group: group, buffer: b, selected: active === b)
                                .opacity(dragging == b.id ? 0 : 1)
                                .id(b.id)
                        }
                        Color.clear
                            .frame(minWidth: 20, maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { ws.newFile(in: group) }
                    }
                    .animation(reduceMotion ? nil : .smooth(duration: 0.12), value: group.tabs.map(\.id))
                    .padding(.leading, 6)
                    .padding(.trailing, 2)
                    .frame(minWidth: max(0, width - 34), maxHeight: .infinity, alignment: .leading)
                }
                .onChange(of: active?.id, initial: true) { _, id in
                    if let id {
                        Task { @MainActor in
                            await Task.yield()
                            guard group.active?.id == id else { return }
                            proxy.scrollTo(id)
                        }
                    }
                }
            }
            NewTabButton { ws.newFile(in: group) }
                .padding(.trailing, 6)
        }
        .frame(height: 34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topLeading) {
            if let id = dragging, let buffer = ws.allBuffers.first(where: { $0.id == id }) {
                TabItem(buffer: buffer, active: true, select: {}, close: {})
                    .frame(width: dragWidth, height: 34)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                    .offset(x: pointerX - grabX - (ws.tabStripFrames[group.id]?.minX ?? 0),
                            y: pointerY - (ws.tabStripFrames[group.id]?.midY ?? 0))
                    .allowsHitTesting(false)
                    .transaction { $0.animation = nil }
            }
        }
        .overlay(alignment: .bottom) {
            if ws.tabDrop?.groupID == group.id {
                Rectangle().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false)
            }
        }
        .onDrop(of: [UTType.fileURL], delegate: WorkspaceFileDrop(ws: ws, group: group, allowSplit: false))
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { ws.tabStripFrames[group.id] = $0 }
        .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($dragActive) { _, active, _ in active = true }
            .onChanged { value in
                if dragging == nil,
                   let tab = ws.tabFrames[group.id]?.first(where: { $0.value.contains(value.startLocation) }) {
                    ws.cancelTabDrag()
                    dragging = tab.key
                    grabX = value.startLocation.x - tab.value.minX
                    dragWidth = tab.value.width
                    ws.draggingTabID = tab.key
                    ws.draggingGroupID = group.id
                }
                pointerX = value.location.x
                pointerY = value.location.y
                ws.dragTab(to: value.location)
            }
            .onEnded { value in
                ws.dragTab(to: value.location)
                dragging = nil
                ws.finishTabDrag()
            })
        .onChange(of: dragActive) { _, active in
            if !active { dragging = nil; ws.cancelTabDrag() }
        }
    }
}

private struct DraggableTab: View {
    let ws: Workspace
    let group: EditorGroup
    let buffer: Buffer
    let selected: Bool

    var body: some View {
        TabItem(buffer: buffer, active: selected,
                select: { group.active = buffer; ws.focusedID = group.id },
                close: { ws.close(buffer, in: group) })
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { ws.tabFrames[group.id, default: [:]][buffer.id] = $0 }
            .contextMenu { TabContextMenu(ws: ws, group: group, buffer: buffer) }
    }
}

/// "New file" in a tab strip: pinned at the trailing edge so it never clips out of view.
struct NewTabButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).hitTarget(width: 26, height: 24)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel("New File")
        .help("New File (⌘N), or double-click empty tab bar space")
    }
}

struct TabItem: View {
    let buffer: Buffer
    let active: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: select) {
                HStack(spacing: 5) {
                    Image(systemName: buffer.language.symbol)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    if buffer.pinned { Image(systemName: "pin.fill").font(.system(size: 9)) }
                    Text(buffer.name).lineLimit(1)
                }
                .padding(.leading, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(active ? .isSelected : [])
            CloseOrDirty(name: buffer.name, dirty: buffer.isDirty, visible: hover || active, action: close)
                .padding(.trailing, 5)
        }
        .font(.system(size: 12))
        .foregroundStyle(active ? .primary : .secondary)
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(Color.primary.opacity(active ? 0.11 : hover ? 0.05 : 0)))
        .overlay {
            if active {
                RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
        }
        .onHover { hover = $0 }
        .help(buffer.url.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Untitled")
    }
}

/// Dirty dot that turns into a close button on hover.
struct CloseOrDirty: View {
    var name: String = ""
    let dirty: Bool
    let visible: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if dirty && !hover {
                    Circle().fill(.secondary).frame(width: 7, height: 7)
                } else {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .opacity(visible || hover ? 1 : 0)
                }
            }
            .frame(width: 16, height: 16)
            .background(Circle().fill(Color.primary.opacity(hover ? 0.12 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(dirty ? "Close \(name) (unsaved changes)" : (name.isEmpty ? "Close" : "Close \(name)"))
    }
}

struct TabContextMenu: View {
    let ws: Workspace
    let group: EditorGroup
    let buffer: Buffer

    var body: some View {
        Button("Close") { ws.close(buffer, in: group) }
        Button(buffer.pinned ? "Unpin Tab" : "Pin Tab") { ws.togglePin(buffer, in: group) }
        Button("Close Saved") { ws.closeSaved(in: group) }
        Button("Close Others") { ws.closeOthers(buffer, in: group) }
        Button("Close Tabs to the Left") { ws.closeTabs(to: .left, of: buffer, in: group) }
            .disabled(group.tabs.first === buffer)
        Button("Close Tabs to the Right") { ws.closeTabs(to: .right, of: buffer, in: group) }
            .disabled(group.tabs.last === buffer)
        Button("Close All") { ws.closeAll(in: group) }
        Divider()
        ForEach(SplitDirection.allCases) { direction in
            Button("Split " + direction.title) {
                group.active = buffer
                ws.split(direction, in: group)
            }
        }
        if let url = buffer.url {
            Divider()
            FileContextMenu(url: url)
        }
    }
}

// MARK: Editor group

struct GroupView: View {
    let ws: Workspace
    let group: EditorGroup
    let selectionID: UUID?

    init(ws: Workspace, group: EditorGroup) {
        self.ws = ws
        self.group = group
        self.selectionID = group.active?.id
    }

    var body: some View {
        let active = group.active
        return VStack(spacing: 0) {
            if !ws.verticalTabs && !group.tabs.isEmpty {
                TabBar(ws: ws, group: group, selectionID: active?.id)
                Divider()
            }
            if let b = active {
                if b.conflict { ConflictBanner(ws: ws, buffer: b) }
                Group {
                    switch b.viewMode {
                    case .tree: TreeViewer(ws: ws, buffer: b)
                    case .preview: MarkdownPreview(buffer: b, revision: b.revision)
                    case .split:
                        HSplitView {
                            editor(b)
                            MarkdownPreview(buffer: b, revision: b.revision)
                        }
                    case .text: editor(b)
                    case .grid: DataView(ws: ws, buffer: b)
                    }
                }
                .id(b.id)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { ws.paneFrames[group.id] = $0 }
                .overlay { splitPreview }
                .onDrop(of: [UTType.fileURL], delegate: WorkspaceFileDrop(ws: ws, group: group))
                .overlay(alignment: .topTrailing) {
                    if ws.find.visible && ws.focusedGroup === group && [.text, .split].contains(b.viewMode) {
                        FindBar(find: ws.find)
                    }
                }
            } else {
                EmptyEditor(ws: ws, group: group)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { ws.paneFrames[group.id] = $0 }
                    .overlay { splitPreview }
                    .onDrop(of: [UTType.fileURL], delegate: WorkspaceFileDrop(ws: ws, group: group))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if ws.groups.count > 1 && ws.focusedGroup === group {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
    }
}

extension GroupView {
    @ViewBuilder fileprivate var splitPreview: some View {
        if let drop = ws.splitDrop, drop.groupID == group.id {
            GeometryReader { geometry in
                let direction = drop.direction
                let width = geometry.size.width * (direction.horizontal ? 0.5 : 1)
                let height = geometry.size.height * (direction.horizontal ? 1 : 0.5)
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(0.18))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2))
                    .frame(width: width, height: height)
                    .position(x: direction == .right ? geometry.size.width - width / 2 : width / 2,
                              y: direction == .bottom ? geometry.size.height - height / 2 : height / 2)
            }
            .allowsHitTesting(false)
        } else if ws.tabDrop?.groupID == group.id {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.accentColor.opacity(0.12))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2))
                .allowsHitTesting(false)
        }
    }
}

extension GroupView {
    fileprivate func editor(_ b: Buffer) -> some View {
        EditorView(buffer: b, wrap: ws.wrap, reveal: b.reveal, syncFraction: b.syncScroll, isActive: { group.active === b && ws.focusedGroup === group }) { ws.focusedID = group.id; ws.find.highlight() }
            .frame(minWidth: 200)
    }
}

extension Buffer.ViewMode {
    var title: String {
        switch self { case .text: "Text"; case .tree: "Tree"; case .preview: "Preview"; case .split: "Split"; case .grid: "Grid" }
    }
    var symbol: String {
        switch self {
        case .text: "doc.plaintext"
        case .tree: "list.bullet.indent"
        case .preview: "eye"
        case .split: "rectangle.split.2x1"
        case .grid: "tablecells"
        }
    }
}

struct ConflictBanner: View {
    let ws: Workspace
    let buffer: Buffer

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text("“\(buffer.name)” changed on disk. You have unsaved changes.")
            Spacer()
            Button("Keep Mine") { ws.keepMine(buffer) }
            Button("Reload") { try? buffer.reload() }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.yellow.opacity(0.12))
    }
}

struct EmptyEditor: View {
    let ws: Workspace
    let group: EditorGroup
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            HStack(spacing: 10) {
                Button("New File") { ws.newFile(in: group) }.buttonStyle(.borderedProminent)
                Button("Open…") { ws.openPanel() }.buttonStyle(.bordered)
                if ws.root != nil {
                    Button("Quick Open…") { ws.palette = .files }.buttonStyle(.bordered)
                }
                if ws.groups.count > 1 {
                    Button("Close Pane") { ws.dropIfEmpty(group); ws.scheduleSave() }.buttonStyle(.bordered)
                }
            }
            .controlSize(.regular)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow { Text("New File"); Text("⌘N").monospaced() }
                GridRow { Text("Open File or Folder"); Text("⌘O").monospaced() }
                GridRow { Text("Quick Open"); Text("⌘P").monospaced() }
                GridRow { Text("Command Palette"); Text("⇧⌘P").monospaced() }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surfaceColor)
        .contentShape(Rectangle())
        .onTapGesture { ws.focusedID = group.id }
    }
}

// MARK: Status bar

struct StatusBar: View {
    let ws: Workspace
    private static let encodings: [String.Encoding] = [.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian, .isoLatin1, .windowsCP1252, .macOSRoman, .shiftJIS]

    var body: some View {
        HStack(spacing: 14) {
            if let b = ws.active {
                if !b.language.isBinaryData && [.text, .split].contains(b.viewMode) {
                    Text("Ln \(b.caretLine), Col \(b.caretColumn)").monospacedDigit()
                } else if b.language.isBinaryData {
                    Text("Read-only")
                } else {
                    Text(b.viewMode.title)
                }
                if let m = ws.statusMessage {
                    Text(m).lineLimit(1).truncationMode(.tail).help(m)
                }
                Spacer()
                if !b.language.isBinaryData {
                    statusMenu(b.indentUnit == "\t" ? "Tabs" : "Spaces: \(b.indentUnit.count)", label: "Indentation") {
                        Button("Use Settings Default") { b.indentOverride = nil }
                        Button("Detect from File") { b.indentOverride = Indentation.detect(b.text) }
                        Button("Tabs") { b.indentOverride = "\t" }
                        ForEach([2, 4, 8], id: \.self) { width in
                            Button("\(width) Spaces") { b.indentOverride = String(repeating: " ", count: width) }
                        }
                    }
                    statusMenu(b.lineEnding.label, label: "Line Ending") {
                        ForEach(LineEnding.allCases, id: \.self) { le in
                            Button(le.label) { b.lineEnding = le; b.markEdited() }
                        }
                    }
                    statusMenu(String.localizedName(of: b.encoding), label: "Encoding") {
                        Menu("Reopen with Encoding") {
                            ForEach(Self.encodings, id: \.rawValue) { e in
                                Button(String.localizedName(of: e)) { ws.reopen(b, encoding: e) }
                            }
                        }
                        Divider()
                        Text("Save with Encoding")
                        ForEach(Self.encodings, id: \.rawValue) { e in
                            Button(String.localizedName(of: e)) { b.encoding = e; b.markEdited() }
                        }
                    }
                    statusMenu(b.language.displayName, label: "Language") {
                        ForEach(Language.allCases) { l in
                            Button(l.displayName) { b.language = l; ws.scheduleSave() }
                        }
                    }
                } else {
                    Text(b.language.displayName)
                }
            }
        }
        .controlSize(.small)
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func statusMenu<Items: View>(_ title: String, label: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(label): \(title)")
    }
}

extension Language {
    var symbol: String {
        switch self {
        case .swift: "swift"
        case .json: "curlybraces"
        case .markdown: "doc.richtext"
        case .yaml, .toml, .ini: "gearshape"
        case .dotenv: "key"
        case .csv, .tsv, .excel: "tablecells"
        case .jsonl: "list.bullet.rectangle.portrait"
        case .sqlite: "cylinder.split.1x2"
        case .log: "list.bullet.rectangle"
        case .batch, .powershell: "terminal.fill"
        case .html, .xml: "chevron.left.forwardslash.chevron.right"
        case .shell: "terminal"
        case .css: "paintbrush"
        case .sql: "cylinder"
        case .plain: "doc.text"
        default: "doc.plaintext"
        }
    }
}
