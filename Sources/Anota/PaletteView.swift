import AnotaCore
import SwiftUI

struct PaletteView: View {
    let ws: Workspace
    let mode: Workspace.PaletteMode
    @State private var query = ""
    @State private var selection = 0
    @State private var items: [Item] = []
    @FocusState private var focused: Bool

    private struct Item {
        let title: String
        let detail: String
        let shortcut: String
        let run: () -> Void
    }

    private var commands: [Item] {
        [Item(title: "New File", detail: "", shortcut: "⌘N", run: { ws.newFile() }),
         Item(title: "Open File or Folder…", detail: "", shortcut: "⌘O", run: { ws.openPanel() }),
         Item(title: "Save All", detail: "", shortcut: "⌥⌘S", run: { ws.saveAll() }),
         Item(title: "Close Saved Tabs", detail: "", shortcut: "", run: { ws.groups.forEach(ws.closeSaved) }),
         Item(title: "Toggle Word Wrap", detail: "", shortcut: "⌥Z", run: { ws.wrap.toggle() }),
         Item(title: "Toggle Sidebar", detail: "", shortcut: "⌃⌘B", run: { ws.sidebarVisible.toggle() }),
         Item(title: "Toggle Vertical Tabs", detail: "", shortcut: "⌥⌘T", run: { ws.verticalTabs.toggle() }),
         Item(title: "Split Right", detail: "", shortcut: "⌘\\", run: { ws.split(.right) }),
         Item(title: "Split Below", detail: "", shortcut: "⌥⌘\\", run: { ws.split(.bottom) }),
         Item(title: "Format Document", detail: "", shortcut: "⌥⇧F", run: { if let b = ws.active { Task { await ws.format(b) } } }),
         Item(title: "Go to Line", detail: "", shortcut: "⌃G", run: { ws.goToLine() }),
         Item(title: "Restart Language Server", detail: "", shortcut: "", run: { ws.restartLanguageServer() }),
         Item(title: "Go to Definition", detail: "", shortcut: "", run: { ws.goToDefinition() }),
         Item(title: "Export Markdown as HTML", detail: "", shortcut: "", run: { ws.exportMarkdown(pdf: false) }),
         Item(title: "Export Markdown as PDF", detail: "", shortcut: "", run: { ws.exportMarkdown(pdf: true) }),
         Item(title: "Check for Updates", detail: "", shortcut: "", run: { UpdateController.shared.check(userInitiated: true) })]
    }

    private func recompute() {
        if mode == .files {
            items = ws.rankedFiles(query).map { url in
                Item(title: url.lastPathComponent,
                     detail: ws.root.map { FileSearch.relativePath(url, root: $0) } ?? url.path,
                     shortcut: "", run: { ws.open(url) })
            }
        } else {
            items = commands.compactMap { item in FuzzyMatcher.score(query, in: item.title).map { (item, $0) } }
                .sorted { $0.1 > $1.1 }.map(\.0)
        }
        selection = min(selection, max(0, items.count - 1))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: mode == .files ? "doc.text.magnifyingglass" : "terminal")
                    .foregroundStyle(.secondary)
                TextField(mode == .files ? "Open a workspace file…" : "Type a command…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { run() }
                    .onKeyPress(.downArrow) { selection = min(max(0, items.count - 1), selection + 1); return .handled }
                    .onKeyPress(.upArrow) { selection = max(0, selection - 1); return .handled }
                Button { ws.palette = nil } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Palette")
                .help("Close (Esc)")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            Divider()
            ScrollViewReader { proxy in
                List(Array(items.enumerated()), id: \.offset) { i, item in
                    Button { selection = i; run() } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                if !item.detail.isEmpty {
                                    Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            if !item.shortcut.isEmpty {
                                Text(item.shortcut)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(i == selection ? Color.accentColor.opacity(0.16) : Color.clear)
                    .id(i)
                }
                .onChange(of: selection) { proxy.scrollTo(selection) }
            }
            if items.isEmpty {
                Text(mode == .files && ws.root == nil ? "Open a workspace folder first (⌘O)." : "No matching \(mode == .files ? "files" : "commands").")
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .frame(width: 580, height: 380)
        .onAppear {
            focused = true
            if mode == .files { ws.refreshIndex() }
            recompute()
        }
        .onChange(of: query) { selection = 0; recompute() }
        .onChange(of: ws.fileIndex) { if mode == .files { recompute() } }
        .onMoveCommand { direction in
            if direction == .down { selection = min(max(0, items.count - 1), selection + 1) }
            if direction == .up { selection = max(0, selection - 1) }
        }
        .onExitCommand { ws.palette = nil }
    }

    private func run() {
        guard items.indices.contains(selection) else { return }
        let action = items[selection].run
        ws.palette = nil
        DispatchQueue.main.async { action() }
    }
}
