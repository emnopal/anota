import Foundation

/// Semantic version comparison for release tags such as "v0.5", "0.5.1", "v0.6.0", and "v0.6.0-rc-20261201".
public struct SemanticVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public var description: String {
        "\(major).\(minor).\(patch)" + (prerelease.map { "-\($0)" } ?? "")
    }

    public init?(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        let parts = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let nums = parts[0].split(separator: ".")
        guard (2...3).contains(nums.count),
              let major = Int(nums[0]),
              let minor = Int(nums[1]) else { return nil }
        let patch = nums.count == 3 ? Int(nums[2]) : 0
        guard let patch else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
        if parts.count == 2 {
            let pre = String(parts[1])
            guard !pre.isEmpty else { return nil }
            self.prerelease = pre
        } else {
            self.prerelease = nil
        }
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if (lhs.major, lhs.minor, lhs.patch) != (rhs.major, rhs.minor, rhs.patch) {
            return (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
        }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (.some, nil): return true   // 0.6.0-rc < 0.6.0
        case (nil, .some): return false
        case let (a?, b?): return a < b
        }
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: SemanticVersion
    public let notes: String
    public let htmlURL: URL
    public let assetName: String?
    public let assetURL: URL?

    public init(tagName: String, version: SemanticVersion, notes: String, htmlURL: URL, assetName: String?, assetURL: URL?) {
        self.tagName = tagName
        self.version = version
        self.notes = notes
        self.htmlURL = htmlURL
        self.assetName = assetName
        self.assetURL = assetURL
    }
}

public enum GitHubUpdater {
    public static let repository = "emnopal/anota"
    public static let bundleIdentifier = "app.anota.Anota"
    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let releasesPageURL = URL(string: "https://github.com/\(repository)/releases")!

    public enum Failure: LocalizedError, Equatable {
        case invalidResponse
        case rateLimited
        case httpStatus(Int)
        case untrustedURL
        case noCompatibleAsset
        case invalidAppBundle(String)
        case installFailed(String)

        public var errorDescription: String? {
            switch self {
            case .invalidResponse: "GitHub returned an unreadable release response."
            case .rateLimited: "GitHub API rate limit reached. Try again in a few minutes."
            case .httpStatus(let code): "Update check failed with HTTP \(code)."
            case .untrustedURL: "Rejected an update URL outside trusted GitHub hosts."
            case .noCompatibleAsset: "No compatible macOS disk image was found on the release."
            case .invalidAppBundle(let reason): "Downloaded app failed verification: \(reason)"
            case .installFailed(let reason): "Could not install update: \(reason)"
            }
        }
    }

    public static var currentArchitecture: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "universal"
        #endif
    }

    /// Trust boundary: only allow HTTPS URLs hosted on GitHub or GitHub release asset domains.
    public static func isTrustedGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "github.com"
            || host == "api.github.com"
            || host == "objects.githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    /// Decode a GitHub `/releases/latest` JSON payload and select the best `.dmg` asset for `arch`.
    public static func parseRelease(data: Data, arch: String = currentArchitecture) throws -> ReleaseInfo {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["draft"] as? Bool != true,
              json["prerelease"] as? Bool != true,
              let tag = json["tag_name"] as? String,
              let version = SemanticVersion(tag),
              let htmlString = json["html_url"] as? String,
              let htmlURL = URL(string: htmlString),
              isTrustedGitHubURL(htmlURL) else {
            throw Failure.invalidResponse
        }
        let notes = (json["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let assets = (json["assets"] as? [[String: Any]]) ?? []
        let dmgs: [(name: String, url: URL)] = try assets.compactMap { item in
            guard let name = item["name"] as? String,
                  name.lowercased().hasSuffix(".dmg"),
                  let urlString = item["browser_download_url"] as? String,
                  let url = URL(string: urlString) else { return nil }
            guard isTrustedGitHubURL(url) else { throw Failure.untrustedURL }
            return (name, url)
        }
        let chosen = dmgs.first { $0.name.contains(arch) }
            ?? dmgs.first { $0.name.contains("+") || $0.name.lowercased().contains("universal") }
            ?? dmgs.first { !$0.name.contains("arm64") && !$0.name.contains("x86_64") }
        return ReleaseInfo(tagName: tag, version: version, notes: notes, htmlURL: htmlURL,
                           assetName: chosen?.name, assetURL: chosen?.url)
    }

    public static func fetchLatest(session: URLSession = .shared, arch: String = currentArchitecture) async throws -> ReleaseInfo {
        var request = URLRequest(url: latestReleaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Anota-Updater", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        if http.statusCode == 403 || http.statusCode == 429 { throw Failure.rateLimited }
        guard (200..<300).contains(http.statusCode) else { throw Failure.httpStatus(http.statusCode) }
        return try parseRelease(data: data, arch: arch)
    }

    /// Validate a staged `.app` bundle before replacing the running app: matching bundle ID, executable, and valid code signature.
    public static func verifyBundle(at appURL: URL, expectedBundleID: String = bundleIdentifier) throws {
        let infoURL = appURL.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Failure.invalidAppBundle("Missing Info.plist.")
        }
        guard plist["CFBundleIdentifier"] as? String == expectedBundleID else {
            throw Failure.invalidAppBundle("Bundle identifier mismatch.")
        }
        guard let executable = plist["CFBundleExecutable"] as? String, !executable.isEmpty,
              FileManager.default.isExecutableFile(atPath: appURL.appending(path: "Contents/MacOS/" + executable).path) else {
            throw Failure.invalidAppBundle("Missing executable binary.")
        }
        let proc = Process()
        let err = Pipe()
        proc.executableURL = URL(filePath: "/usr/bin/codesign")
        proc.arguments = ["--verify", "--deep", "--strict", appURL.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = err
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Invalid code signature."
            throw Failure.invalidAppBundle(msg.isEmpty ? "Invalid code signature." : msg)
        }
    }
}
