import AnotaCore
import AppKit
import Observation
import SwiftUI

@main
struct AnotaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        WindowGroup("Anota", id: "workspace", for: String.self) { $id in
            WorkspaceWindow(restoredID: id)
        } defaultValue: {
            WindowWorkspaces.shared.newID()
        }
        .handlesExternalEvents(matching: [])
        .restorationBehavior(.disabled)
        .commands { WindowCommands() }
        Settings { SettingsView() }
    }
}

private struct WorkspaceKey: FocusedValueKey { typealias Value = Workspace }
extension FocusedValues {
    var workspace: Workspace? {
        get { self[WorkspaceKey.self] }
        set { self[WorkspaceKey.self] = newValue }
    }
}

@Observable final class WindowWorkspaces {
    static let shared = WindowWorkspaces()
    var workspaces: [String: Workspace] = [:]
    var lastActiveID: String?
    private var recoveryIDs = Set<String>()
    private var unclaimedRestoreIDs = Set<String>()
    var quitting = false
    var restored = false
    var pendingNewFile = false
    var pendingOpen = false
    var pendingURLs: [URL] = []
    var openWindowAction: (() -> Void)?
    let restoreIDs = UserDefaults.standard.stringArray(forKey: "workspaceWindows") ?? []
    init() { unclaimedRestoreIDs = Set(restoreIDs) }

    var activeWorkspace: Workspace? {
        if let id = lastActiveID, let ws = workspaces[id] { return ws }
        return workspaces.values.first
    }

    func openURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let ws = activeWorkspace {
            urls.forEach(ws.open)
        } else {
            pendingURLs.append(contentsOf: urls)
            openWindowAction?()
        }
    }

    func newID() -> String {
        if workspaces.isEmpty { return (!restored ? restoreIDs.first : recoveryIDs.first) ?? UUID().uuidString }
        return UUID().uuidString
    }
    func persistWindows() { UserDefaults.standard.set(Set(workspaces.keys).union(recoveryIDs).union(unclaimedRestoreIDs).sorted(), forKey: "workspaceWindows") }
    func close(_ id: String) {
        guard !quitting else { return }
        if workspaces[id]?.allBuffers.contains(where: \.isDirty) == true { recoveryIDs.insert(id) }
        else { recoveryIDs.remove(id) }
        workspaces[id]?.languageServer?.stop()
        workspaces.removeValue(forKey: id)
        if lastActiveID == id { lastActiveID = workspaces.keys.first }
        persistWindows()
    }
    func workspace(_ id: String) -> Workspace {
        if let ws = workspaces[id] { return ws }
        let store = SessionStore(dir: SessionStore.standard.dir.appending(path: "windows/" + id))
        if !UserDefaults.standard.bool(forKey: "migratedWindowSessions"), let (session, texts) = SessionStore.standard.load() {
            do {
                try store.save(session, changed: texts)
                UserDefaults.standard.set(true, forKey: "migratedWindowSessions")
            } catch { return Workspace.shared }
        }
        let ws = Workspace(store: store)
        recoveryIDs.remove(id)
        unclaimedRestoreIDs.remove(id)
        workspaces[id] = ws
        lastActiveID = id
        persistWindows()
        return ws
    }
}

struct WorkspaceWindow: View {
    let restoredID: String?
    @SceneStorage("workspaceID") private var sceneID = WindowWorkspaces.shared.newID()
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let id = restoredID ?? sceneID
        let registry = WindowWorkspaces.shared
        let ws = registry.workspace(id)
        ContentView(ws: ws)
            .frame(minWidth: 720, minHeight: 420)
            .focusedSceneValue(\.workspace, ws)
            .task {
                registry.openWindowAction = { openWindow(id: "workspace") }
                registry.lastActiveID = id
                if !registry.pendingURLs.isEmpty {
                    let queued = registry.pendingURLs
                    registry.pendingURLs.removeAll()
                    queued.forEach(ws.open)
                }
                if registry.pendingNewFile { registry.pendingNewFile = false; ws.newFile() }
                if registry.pendingOpen { registry.pendingOpen = false; DispatchQueue.main.async { ws.openPanel() } }
                if !registry.restored {
                    registry.restored = true
                    for other in registry.restoreIDs where other != id { openWindow(id: "workspace", value: other) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                registry.lastActiveID = id
            }
            .onDisappear {
                if ws.saveSession() { registry.close(id) }
            }
    }
}

struct WindowCommands: Commands {
    @FocusedValue(\.workspace) var focused
    @Environment(\.openWindow) var openWindow
    var body: some Commands {
        let _ = { WindowWorkspaces.shared.openWindowAction = { openWindow(id: "workspace") } }()
        AppCommands(ws: focused ?? WindowWorkspaces.shared.activeWorkspace,
                    openNewWindow: { openWindow(id: "workspace") })
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var workspace: Workspace?
    var presentAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)  // needed when launched as a bare SwiftPM binary
        NSApp.activate()
        DispatchQueue.main.async {
            if WindowWorkspaces.shared.workspaces.isEmpty, WindowWorkspaces.shared.pendingURLs.isEmpty {
                WindowWorkspaces.shared.openWindowAction?()
            }
        }
        Task.detached { _ = CodeFormatter.loginShellPath }  // runs the login shell once, off the main thread
        UpdateController.shared.checkAutomaticallyIfNeeded()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        WindowWorkspaces.shared.openURLs(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WindowWorkspaces.shared.openWindowAction?() }
        return true
    }

    /// Persist recovery data before quitting; keep the app open if it fails.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let workspaces = workspace.map { [$0] } ?? (WindowWorkspaces.shared.workspaces.isEmpty ? [Workspace.shared] : Array(WindowWorkspaces.shared.workspaces.values))
        for ws in workspaces {
            while !ws.saveSession() {
                let alert = NSAlert()
                alert.messageText = "Couldn't save recovery data"
                alert.informativeText = "Anota will stay open unless recovery succeeds. Free disk space and retry, or save your unsaved documents elsewhere."
                alert.addButton(withTitle: "Retry")
                alert.addButton(withTitle: "Save As…")
                alert.addButton(withTitle: "Cancel Quit")
                switch presentAlert(alert) {
                case .alertFirstButtonReturn: continue
                case .alertSecondButtonReturn:
                    for buffer in ws.allBuffers where buffer.isDirty {
                        guard ws.saveAs(buffer) else { return .terminateCancel }
                    }
                    if !ws.saveSession() { return .terminateCancel }
                    break
                default: return .terminateCancel
                }
            }
        }
        WindowWorkspaces.shared.quitting = true
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct AppCommands: Commands {
    let ws: Workspace?
    let openNewWindow: () -> Void

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                UpdateController.shared.check(userInitiated: true)
            }
            .disabled(UpdateController.shared.state == .checking)
        }
        CommandGroup(replacing: .newItem) {
            Button("New File") {
                if let ws { ws.newFile() }
                else { WindowWorkspaces.shared.pendingNewFile = true; openNewWindow() }
            }.keyboardShortcut("n")
            Button("New Window") { openNewWindow() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Menu("Open Recent") {
                ForEach(NSDocumentController.shared.recentDocumentURLs, id: \.self) { url in
                    Button(url.path) { WindowWorkspaces.shared.openURLs([url]) }
                }
                Divider()
                Button("Clear Menu") { NSDocumentController.shared.clearRecentDocuments(nil) }
            }
            Button("Quick Open…") { ws?.palette = .files }.keyboardShortcut("p").disabled(ws == nil)
            Button("Command Palette…") { ws?.palette = .commands }.keyboardShortcut("p", modifiers: [.command, .shift]).disabled(ws == nil)
            Button("Open…") {
                if let ws { ws.openPanel() }
                else { WindowWorkspaces.shared.pendingOpen = true; openNewWindow() }
            }.keyboardShortcut("o")
            Divider()
            Button("Reopen Closed Tab") { ws?.reopenClosed() }.keyboardShortcut("t", modifiers: [.command, .shift]).disabled(ws == nil)
            Divider()
            Button("Close Tab") { ws?.closeActive() }.keyboardShortcut("w").disabled(ws == nil)
            Button("Close Saved") { if let ws { ws.groups.forEach(ws.closeSaved) } }.disabled(ws == nil)
            Button("Close All Tabs") { if let ws { ws.groups.forEach(ws.closeAll) } }.keyboardShortcut("w", modifiers: [.command, .option]).disabled(ws == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { if let ws, let b = ws.active { ws.saveCommand(b) } }.keyboardShortcut("s").disabled(ws?.active == nil)
            Button("Save As…") { if let ws, let b = ws.active { ws.saveAs(b) } }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(ws?.active == nil)
            Button("Export Markdown as HTML…") { ws?.exportMarkdown(pdf: false) }.disabled(ws?.active?.language != .markdown)
            Button("Export Markdown as PDF…") { ws?.exportMarkdown(pdf: true) }.disabled(ws?.active?.language != .markdown)
            Button("Save All") { ws?.saveAll() }.keyboardShortcut("s", modifiers: [.command, .option]).disabled(ws == nil)
        }
        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find…") { if let ws { ws.find.open(replace: false, buffer: ws.active) } }.keyboardShortcut("f").disabled(ws == nil)
            Button("Find and Replace…") { if let ws { ws.find.open(replace: true, buffer: ws.active) } }.keyboardShortcut("f", modifiers: [.command, .option]).disabled(ws == nil)
            Button("Find Next") { ws?.find.step(true) }.keyboardShortcut("g").disabled(ws == nil)
            Button("Find Previous") { ws?.find.step(false) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(ws == nil)
            Button("Use Selection for Find") { if let ws { ws.find.useSelection(ws.active) } }.keyboardShortcut("e").disabled(ws?.active == nil)
            Button("Find in Files…") {
                guard let ws else { return }
                ws.sidebarVisible = true
                ws.sidebarMode = .search
                ws.projectSearch.focusToken += 1
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(ws == nil)
            Divider()
            Button("Format Document") {
                if let ws, let b = ws.active { Task { await ws.format(b) } }
            }
            .keyboardShortcut("f", modifiers: [.option, .shift])
            .disabled(ws?.active == nil)
            Button("Format Selection") {
                if let ws, let b = ws.active { Task { await ws.format(b, selection: true) } }
            }
            .keyboardShortcut("f", modifiers: [.command, .option, .shift])
            .disabled(ws?.active == nil)
            Toggle("Format on Save", isOn: Binding(get: { ws?.formatOnSave ?? false }, set: { ws?.formatOnSave = $0 }))
                .disabled(ws == nil)
            Button("Minify JSON") { ws?.minifyJSON() }.disabled(ws?.active?.language != .json)
        }
        CommandGroup(after: .sidebar) {
            Button("Toggle Sidebar") { ws?.sidebarVisible.toggle() }.keyboardShortcut("b", modifiers: [.command, .control]).disabled(ws == nil)
            Button("Show Explorer") { ws?.sidebarVisible = true; ws?.sidebarMode = .files }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(ws == nil)
            Divider()
            Toggle("Vertical Tabs", isOn: Binding(get: { ws?.verticalTabs ?? false }, set: { ws?.verticalTabs = $0 }))
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(ws == nil)
            Toggle("Word Wrap", isOn: Binding(get: { ws?.wrap ?? false }, set: { ws?.wrap = $0 }))
                .keyboardShortcut("z", modifiers: .option)
                .disabled(ws == nil)
            Button("Split Editor") { ws?.split() }.keyboardShortcut("\\").disabled(ws == nil)
            Button("Split Editor Below") { ws?.split(.bottom) }.keyboardShortcut("\\", modifiers: [.command, .option]).disabled(ws == nil)
            Button("Cycle View Mode") {
                guard let b = ws?.active, let i = b.modes.firstIndex(of: b.viewMode) else { return }
                b.viewMode = b.modes[(i + 1) % b.modes.count]
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled((ws?.active?.modes.count ?? 0) <= 1)
            Divider()
        }
        // VS Code editing shortcuts. Sent down the responder chain to the focused editor (CodeTextView).
        CommandMenu("Selection") {
            line("Complete", #selector(NSTextView.complete(_:)), " ", .control)
            line("Bold", #selector(CodeTextView.markdownBold(_:)), "b")
            line("Italic", #selector(CodeTextView.markdownItalic(_:)), "i")
            line("Add Cursor Above", #selector(CodeTextView.addCursorAbove(_:)), .upArrow, [.command, .option])
            line("Add Cursor Below", #selector(CodeTextView.addCursorBelow(_:)), .downArrow, [.command, .option])
            line("Toggle Line Comment", #selector(CodeTextView.toggleLineComment(_:)), "/")
            Divider()
            line("Expand Line Selection", #selector(CodeTextView.expandLineSelection(_:)), "l")
            line("Select Next Occurrence", #selector(CodeTextView.selectNextOccurrence(_:)), "d")
            Divider()
            line("Copy Line Up", #selector(CodeTextView.copyLinesUp(_:)), .upArrow, [.option, .shift])
            line("Copy Line Down", #selector(CodeTextView.copyLinesDown(_:)), .downArrow, [.option, .shift])
            line("Move Line Up", #selector(CodeTextView.moveLinesUp(_:)), .upArrow, .option)
            line("Move Line Down", #selector(CodeTextView.moveLinesDown(_:)), .downArrow, .option)
            line("Delete Line", #selector(CodeTextView.deleteLines(_:)), "k", [.command, .shift])
            Divider()
            line("Insert Line Below", #selector(CodeTextView.insertLineBelow(_:)), .return)
            line("Insert Line Above", #selector(CodeTextView.insertLineAbove(_:)), .return, [.command, .shift])
            line("Indent Line", #selector(CodeTextView.indentLines(_:)), "]")
            line("Outdent Line", #selector(CodeTextView.outdentLines(_:)), "[")
        }
        CommandMenu("Go") {
            Button("Go to Definition") { ws?.goToDefinition() }.disabled(ws?.active == nil)
            Divider()
            Button("Go to Line…") { ws?.goToLine() }.keyboardShortcut("g", modifiers: .control).disabled(ws?.active == nil)
            Divider()
            Button("Next Tab") { ws?.cycleTab(1) }.keyboardShortcut(.tab, modifiers: .control).disabled(ws == nil)
            Button("Previous Tab") { ws?.cycleTab(-1) }.keyboardShortcut(.tab, modifiers: [.control, .shift]).disabled(ws == nil)
            Button("Select Right Tab") { ws?.cycleTab(1) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(ws == nil)
            Button("Select Left Tab") { ws?.cycleTab(-1) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(ws == nil)
            Divider()
            ForEach(1...3, id: \.self) { n in
                Button("Focus Editor Group \(n)") { ws?.focusGroup(n) }.keyboardShortcut(KeyEquivalent(Character("\(n)"))).disabled(ws == nil)
            }
        }
    }

    private func line(_ title: String, _ action: Selector, _ key: KeyEquivalent,
                      _ modifiers: EventModifiers = .command) -> some View {
        Button(title) { NSApp.sendAction(action, to: nil, from: nil) }
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(ws?.active == nil)
    }
}
