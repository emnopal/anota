import AppKit
import AnotaCore
import SwiftUI
import Observation

@Observable final class EditorSettings {
    static let shared = EditorSettings()
    var fontName = UserDefaults.standard.string(forKey: "editorFont") ?? "Menlo" { didSet { save(fontName, "editorFont") } }
    var fontSize = UserDefaults.standard.double(forKey: "editorSize").nonzeroOr(13) { didSet { save(fontSize, "editorSize") } }
    var tabWidth = max(1, UserDefaults.standard.integer(forKey: "tabWidth").nonzeroOr(4)) { didSet { save(tabWidth, "tabWidth") } }
    var spaces = UserDefaults.standard.object(forKey: "indentSpaces") as? Bool ?? true { didSet { save(spaces, "indentSpaces") } }
    var wrap = UserDefaults.standard.bool(forKey: "wrapDefault") { didSet { save(wrap, "wrapDefault") } }
    var theme = UserDefaults.standard.string(forKey: "editorTheme") ?? "System" { didSet { save(theme, "editorTheme") } }
    var lspCommand = UserDefaults.standard.string(forKey: "lspCommand") ?? "" { didSet { save(lspCommand, "lspCommand") } }
    var autoCheckUpdates = UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true { didSet { save(autoCheckUpdates, "autoCheckUpdates") } }
    var autoDownloadUpdates = UserDefaults.standard.object(forKey: "autoDownloadUpdates") as? Bool ?? true { didSet { save(autoDownloadUpdates, "autoDownloadUpdates") } }
    var unit: String { spaces ? String(repeating: " ", count: min(16, max(1, tabWidth))) : "\t" }
    private func save(_ value: Any, _ key: String) { UserDefaults.standard.set(value, forKey: key) }
}
private extension Double { func nonzeroOr(_ fallback: Double) -> Double { self == 0 ? fallback : self } }
private extension Int { func nonzeroOr(_ fallback: Int) -> Int { self == 0 ? fallback : self } }

struct SettingsView: View {
    @Bindable var settings = EditorSettings.shared
    @Bindable var updater = UpdateController.shared

    var body: some View {
        Form {
            Section("Appearance & Typography") {
                Picker("Theme", selection: $settings.theme) {
                    ForEach(["System", "Light", "Dark", "Solarized", "Midnight"], id: \.self) { Text($0).tag($0) }
                }
                Picker("Editor font", selection: $settings.fontName) {
                    ForEach(NSFontManager.shared.availableFontFamilies.sorted(), id: \.self) { Text($0).tag($0) }
                }
                Stepper(value: $settings.fontSize, in: 9...36) {
                    HStack { Text("Font size"); Spacer(); Text("\(Int(settings.fontSize)) pt").monospacedDigit().foregroundStyle(.secondary) }
                }
            }
            Section("Editing") {
                Stepper(value: $settings.tabWidth, in: 1...16) {
                    HStack { Text("Tab width"); Spacer(); Text("\(settings.tabWidth)").monospacedDigit().foregroundStyle(.secondary) }
                }
                Toggle("Indent using spaces", isOn: $settings.spaces)
                Toggle("Wrap new workspaces by default", isOn: $settings.wrap)
            }
            Section {
                TextField("LSP server command", text: $settings.lspCommand, prompt: Text(verbatim: "sourcekit-lsp"))
            } header: {
                Text("Language Server")
            } footer: {
                Text("Executable and arguments for the workspace language server. Run Restart Language Server from the command palette (⇧⌘P) after changing this.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Updates") {
                Toggle("Automatically check for updates", isOn: $settings.autoCheckUpdates)
                Toggle("Automatically download updates in background", isOn: $settings.autoDownloadUpdates)
                    .disabled(!settings.autoCheckUpdates)
                HStack(spacing: 8) {
                    updateStatusView
                    Spacer()
                    updateActionButton
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 610)
    }

    @ViewBuilder private var updateStatusView: some View {
        switch updater.state {
        case .idle:
            Text("Installed version: \(updater.currentVersionString)")
                .font(.caption).foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking GitHub releases…").font(.caption).foregroundStyle(.secondary)
            }
        case .upToDate(let v):
            Text("Anota \(v) is up to date.")
                .font(.caption).foregroundStyle(.secondary)
        case .available(let info):
            Text("Version \(info.version.description) is available.")
                .font(.caption)
        case .downloading(let info):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Downloading Anota \(info.version.description)…").font(.caption).foregroundStyle(.secondary)
            }
        case .ready(let info, _):
            Text("Anota \(info.version.description) is ready to install.")
                .font(.caption)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(Color(nsColor: Theme.color(.error)))
                .lineLimit(2)
        }
    }

    @ViewBuilder private var updateActionButton: some View {
        switch updater.state {
        case .checking, .downloading:
            Button("Checking…") {}.disabled(true)
        case .available(let info):
            Button(updater.canReplaceRunningBundle && info.assetURL != nil ? "Install and Relaunch" : "Open Release Page") {
                updater.install(info)
            }
            .buttonStyle(.borderedProminent)
        case .ready(let info, _):
            Button("Restart to Update") {
                updater.install(info)
            }
            .buttonStyle(.borderedProminent)
        default:
            Button("Check Now") {
                updater.check(userInitiated: false)
            }
        }
    }
}
