import AppKit
import AnotaCore
import Foundation
import Observation
import SwiftUI

@Observable
final class UpdateController {
    static let shared = UpdateController()

    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(ReleaseInfo)
        case downloading(ReleaseInfo)
        case ready(ReleaseInfo, URL)
        case failed(String)
    }

    var state: State = .idle
    var bannerDismissedForTag: String?
    @ObservationIgnored private var stagedRoot: URL?
    @ObservationIgnored private var activeTask: Task<Void, Never>?

    var currentVersionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.6.0"
    }

    var currentVersion: SemanticVersion {
        SemanticVersion(currentVersionString) ?? SemanticVersion("0.6.0")!
    }

    var canReplaceRunningBundle: Bool {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else { return false }
        let parent = bundleURL.deletingLastPathComponent().path
        return FileManager.default.isWritableFile(atPath: parent)
    }

    var bannerRelease: (info: ReleaseInfo, readyToRestart: Bool)? {
        switch state {
        case .ready(let info, _) where bannerDismissedForTag != info.tagName:
            return (info, true)
        case .available(let info) where bannerDismissedForTag != info.tagName:
            return (info, false)
        default:
            return nil
        }
    }

    /// Automatic launch check: runs at most once every 12 hours when enabled and running inside `Anota.app`.
    func checkAutomaticallyIfNeeded() {
        guard EditorSettings.shared.autoCheckUpdates,
              Bundle.main.bundleIdentifier == GitHubUpdater.bundleIdentifier,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let last = UserDefaults.standard.double(forKey: "lastUpdateCheckTime")
        let now = Date().timeIntervalSince1970
        guard now - last >= 12 * 3600 else { return }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool) {
        activeTask?.cancel()
        state = .checking
        let current = currentVersion
        let currentDisplay = currentVersionString
        let autoDownload = EditorSettings.shared.autoDownloadUpdates && canReplaceRunningBundle
        activeTask = Task {
            do {
                let latest = try await GitHubUpdater.fetchLatest()
                guard !Task.isCancelled else { return }
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheckTime")
                if latest.version > current {
                    bannerDismissedForTag = nil
                    state = .available(latest)
                    if userInitiated {
                        presentUpdateAlert(latest)
                    } else if autoDownload, latest.assetURL != nil {
                        await downloadAndStage(latest, installImmediately: false)
                    }
                } else {
                    state = .upToDate(currentDisplay)
                    if userInitiated {
                        WindowWorkspaces.shared.activeWorkspace?.flash("Anota \(currentDisplay) is up to date.")
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                state = .failed(message)
                if userInitiated {
                    let alert = NSAlert()
                    alert.messageText = "Update Check Failed"
                    alert.informativeText = message
                    alert.addButton(withTitle: "OK")
                    alert.addButton(withTitle: "Open Releases Page")
                    if alert.runModal() == .alertSecondButtonReturn {
                        NSWorkspace.shared.open(GitHubUpdater.releasesPageURL)
                    }
                }
            }
        }
    }

    func presentUpdateAlert(_ release: ReleaseInfo) {
        let alert = NSAlert()
        alert.messageText = "Anota \(release.version.description) is available"
        let summary = release.notes.isEmpty
            ? "You are currently running Anota \(currentVersionString)."
            : String(release.notes.prefix(600)) + (release.notes.count > 600 ? "…" : "")
        alert.informativeText = summary
        let canAutoInstall = canReplaceRunningBundle && release.assetURL != nil
        alert.addButton(withTitle: canAutoInstall ? "Install and Relaunch" : "Open Release Page")
        alert.addButton(withTitle: "Later")
        if canAutoInstall {
            alert.addButton(withTitle: "Release Notes")
        }
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            if canAutoInstall {
                install(release)
            } else {
                NSWorkspace.shared.open(release.htmlURL)
            }
        } else if response == .alertThirdButtonReturn {
            NSWorkspace.shared.open(release.htmlURL)
        }
    }

    func install(_ release: ReleaseInfo) {
        if case .ready(let readyInfo, let stagedApp) = state, readyInfo == release,
           FileManager.default.fileExists(atPath: stagedApp.path) {
            applyStagedUpdateAndRelaunch(stagedApp: stagedApp)
            return
        }
        guard canReplaceRunningBundle, release.assetURL != nil else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }
        activeTask?.cancel()
        activeTask = Task {
            await downloadAndStage(release, installImmediately: true)
        }
    }

    private func downloadAndStage(_ release: ReleaseInfo, installImmediately: Bool) async {
        guard let assetURL = release.assetURL, GitHubUpdater.isTrustedGitHubURL(assetURL) else {
            state = .failed(GitHubUpdater.Failure.noCompatibleAsset.localizedDescription)
            return
        }
        state = .downloading(release)
        do {
            let stagedApp = try await Task.detached {
                try await Self.stageDMG(from: assetURL)
            }.value
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: stagedApp.deletingLastPathComponent())
                return
            }
            if let old = stagedRoot { try? FileManager.default.removeItem(at: old) }
            stagedRoot = stagedApp.deletingLastPathComponent()
            state = .ready(release, stagedApp)
            if installImmediately {
                applyStagedUpdateAndRelaunch(stagedApp: stagedApp)
            }
        } catch is CancellationError {
            return
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            state = .failed(message)
            if installImmediately {
                let alert = NSAlert()
                alert.messageText = "Automatic Update Failed"
                alert.informativeText = message
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(release.htmlURL)
                }
            }
        }
    }

    nonisolated private static func stageDMG(from assetURL: URL) async throws -> URL {
        var request = URLRequest(url: assetURL)
        request.setValue("Anota-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 120
        let (tempDownload, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let finalURL = http.url, GitHubUpdater.isTrustedGitHubURL(finalURL) else {
            throw GitHubUpdater.Failure.invalidResponse
        }
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appending(path: "anota-update-" + UUID().uuidString)
        let dmgURL = workDir.appending(path: "update.dmg")
        let mountURL = workDir.appending(path: "mount")
        let stagedApp = workDir.appending(path: "Anota.app")
        try fm.createDirectory(at: mountURL, withIntermediateDirectories: true)
        do {
            try fm.moveItem(at: tempDownload, to: dmgURL)
            try runTool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noverify", "-mountpoint", mountURL.path, dmgURL.path])
            defer {
                _ = try? runTool("/usr/bin/hdiutil", ["detach", mountURL.path, "-force"])
                try? fm.removeItem(at: dmgURL)
                try? fm.removeItem(at: mountURL)
            }
            let mountedApp = mountURL.appending(path: "Anota.app")
            guard fm.fileExists(atPath: mountedApp.path) else {
                throw GitHubUpdater.Failure.invalidAppBundle("Anota.app not found inside disk image.")
            }
            try runTool("/usr/bin/ditto", [mountedApp.path, stagedApp.path])
            try GitHubUpdater.verifyBundle(at: stagedApp)
            return stagedApp
        } catch {
            try? fm.removeItem(at: workDir)
            throw error
        }
    }

    @discardableResult
    nonisolated private static func runTool(_ path: String, _ arguments: [String]) throws -> String {
        let proc = Process()
        let err = Pipe()
        proc.executableURL = URL(filePath: path)
        proc.arguments = arguments
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = err
        try proc.run()
        proc.waitUntilExit()
        let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard proc.terminationStatus == 0 else {
            throw GitHubUpdater.Failure.installFailed(stderr.isEmpty ? "\(URL(filePath: path).lastPathComponent) exited with \(proc.terminationStatus)." : stderr)
        }
        return stderr
    }

    private func applyStagedUpdateAndRelaunch(stagedApp: URL) {
        let targetApp = Bundle.main.bundleURL
        guard canReplaceRunningBundle else {
            NSWorkspace.shared.open(GitHubUpdater.releasesPageURL)
            return
        }
        // Persist every workspace's hot-exit recovery session before replacing the app bundle.
        let workspaces = WindowWorkspaces.shared.workspaces.isEmpty ? [Workspace.shared] : Array(WindowWorkspaces.shared.workspaces.values)
        for ws in workspaces where !ws.saveSession() {
            state = .failed("Could not save open documents before restarting. Free disk space and try again.")
            return
        }
        WindowWorkspaces.shared.persistWindows()

        let pid = "\(ProcessInfo.processInfo.processIdentifier)"
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        rm -rf "$3.old"
        if mv "$3" "$3.old" && mv "$2" "$3"; then
          rm -rf "$3.old"
          rm -rf "$4"
          open "$3"
        else
          [ -d "$3.old" ] && [ ! -d "$3" ] && mv "$3.old" "$3"
          open "$3"
        fi
        """
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/sh")
        helper.arguments = ["-c", script, "--", pid, stagedApp.path, targetApp.path, stagedApp.deletingLastPathComponent().path]
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
            NSApp.terminate(nil)
        } catch {
            state = .failed("Could not start update installer: \(error.localizedDescription)")
        }
    }
}

struct UpdateBanner: View {
    @Bindable var updater = UpdateController.shared

    var body: some View {
        if let banner = updater.bannerRelease {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(banner.readyToRestart
                     ? "Anota \(banner.info.version.description) has been downloaded and verified."
                     : "Anota \(banner.info.version.description) is available.")
                Spacer()
                Button("Release Notes") {
                    NSWorkspace.shared.open(banner.info.htmlURL)
                }
                .buttonStyle(.borderless)
                Button(banner.readyToRestart ? "Restart to Update" : (updater.canReplaceRunningBundle && banner.info.assetURL != nil ? "Install and Relaunch" : "Download")) {
                    updater.install(banner.info)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    updater.bannerDismissedForTag = banner.info.tagName
                } label: {
                    Image(systemName: "xmark").hitTarget(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss Update Banner")
            }
            .controlSize(.small)
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}
