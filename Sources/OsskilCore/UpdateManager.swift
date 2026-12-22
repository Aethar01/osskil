import AppKit
import CryptoKit
import Foundation

public enum SemVer {
    public static func normalize(_ raw: String) -> [Int] {
        let stripped = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop { $0 == "v" || $0 == "V" }
        let core = stripped.split(separator: "-", maxSplits: 1).first ?? Substring(stripped)
        return core.split(separator: ".").compactMap { Int($0) }
    }

    public static func isNewer(remote: String, than current: String) -> Bool {
        let r = normalize(remote)
        let c = normalize(current)
        let count = max(r.count, c.count)
        guard count > 0 else { return false }
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let cv = i < c.count ? c[i] : 0
            if rv != cv { return rv > cv }
        }
        return false
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: String
    public let releaseURL: URL
    public let zipAssetURL: URL?
    public let checksumsURL: URL?

    public init(tagName: String, version: String, releaseURL: URL, zipAssetURL: URL?, checksumsURL: URL? = nil) {
        self.tagName = tagName
        self.version = version
        self.releaseURL = releaseURL
        self.zipAssetURL = zipAssetURL
        self.checksumsURL = checksumsURL
    }
}

public enum UpdateState: Equatable, Sendable {
    case upToDate
    case checking
    case available(ReleaseInfo)
    case downloading(ReleaseInfo, Double)
    case installing(ReleaseInfo)
    case failed(String)

    public var availableRelease: ReleaseInfo? {
        switch self {
        case .available(let info), .downloading(let info, _), .installing(let info):
            return info
        default:
            return nil
        }
    }

    public var hasUpdate: Bool {
        availableRelease != nil
    }
}

/// Checks GitHub Releases for newer versions of Osskil, downloads the `.zip` artifact,
/// and atomically swaps + relaunches the `.app` bundle in place.
@MainActor
public final class UpdateManager: NSObject, ObservableObject {
    public static let defaultRepo = "Aethar01/osskil"

    @Published public private(set) var state: UpdateState = .upToDate

    public let currentVersion: String
    private let repo: String

    private var periodicTask: Task<Void, Never>?
    private var downloadSession: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var activeRelease: ReleaseInfo?

    public init(
        repo: String = UpdateManager.defaultRepo,
        currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    ) {
        self.repo = repo
        self.currentVersion = currentVersion
        super.init()
    }

    public func startBackgroundChecks() {
        periodicTask?.cancel()
        periodicTask = Task { @MainActor [weak self] in
            // Wait briefly after launch so startup stays instant.
            try? await Task.sleep(for: .seconds(4))
            while !Task.isCancelled {
                await self?.checkForUpdates(userInitiated: false)
                try? await Task.sleep(for: .seconds(12 * 3600))
            }
        }
    }

    public func checkForUpdates(userInitiated: Bool = true) async {
        switch state {
        case .downloading, .installing:
            return
        default:
            break
        }

        if userInitiated {
            state = .checking
        }

        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            if userInitiated { state = .failed("Invalid repository URL") }
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Osskil/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        struct GitHubAsset: Decodable {
            let name: String
            let browser_download_url: String
        }
        struct GitHubRelease: Decodable {
            let tag_name: String
            let html_url: String
            let draft: Bool?
            let prerelease: Bool?
            let assets: [GitHubAsset]
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                if userInitiated { state = .failed("Could not reach GitHub") }
                return
            }

            // 404 means the repository has no published releases yet -> treat as up to date.
            if http.statusCode == 404 {
                state = .upToDate
                return
            }

            guard (200..<300).contains(http.statusCode) else {
                if userInitiated { state = .failed("GitHub returned HTTP \(http.statusCode)") }
                return
            }

            let decoded = try JSONDecoder().decode(GitHubRelease.self, from: data)
            if decoded.draft == true || decoded.prerelease == true {
                state = .upToDate
                return
            }

            let remoteVersion = decoded.tag_name.hasPrefix("v") || decoded.tag_name.hasPrefix("V")
                ? String(decoded.tag_name.dropFirst())
                : decoded.tag_name

            guard SemVer.isNewer(remote: remoteVersion, than: currentVersion) else {
                state = .upToDate
                return
            }

            let releaseURL = URL(string: decoded.html_url)
                ?? URL(string: "https://github.com/\(repo)/releases/latest")!
            let zipAsset = decoded.assets.first(where: { $0.name.lowercased().hasSuffix(".zip") })
            let zipURL = zipAsset.flatMap { URL(string: $0.browser_download_url) }

            let checksums = decoded.assets.first(where: { $0.name == "SHA256SUMS.txt" })

            let info = ReleaseInfo(
                tagName: decoded.tag_name,
                version: remoteVersion,
                releaseURL: releaseURL,
                zipAssetURL: zipURL,
                checksumsURL: checksums.flatMap { URL(string: $0.browser_download_url) }
            )
            state = .available(info)
        } catch {
            if userInitiated {
                state = .failed("Update check failed")
            }
        }
    }

    public func installAvailableUpdate() {
        guard let info = state.availableRelease else { return }

        // If running outside a .app bundle (e.g. `swift run`) or no zip asset exists, open release page.
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app"), let zipURL = info.zipAssetURL else {
            NSWorkspace.shared.open(info.releaseURL)
            return
        }

        // Check now: once the app has quit for the swap, a failure can't be reported. macOS runs apps
        // opened straight from Downloads or a disk image from a read-only "translocated" copy.
        let parent = (bundlePath as NSString).deletingLastPathComponent
        guard !bundlePath.contains("/AppTranslocation/"), FileManager.default.isWritableFile(atPath: parent) else {
            state = .failed("Can't update in place. Move Osskil to Applications, or download the update manually.")
            NSWorkspace.shared.open(info.releaseURL)
            return
        }

        cancelDownload()
        activeRelease = info
        state = .downloading(info, 0)

        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        downloadSession = session
        let task = session.downloadTask(with: zipURL)
        downloadTask = task
        task.resume()
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        if let info = activeRelease {
            state = .available(info)
        }
        activeRelease = nil
    }

    private enum InstallError: LocalizedError {
        case missingChecksum
        case checksumMismatch
        case extractionFailed
        case invalidApp

        var errorDescription: String? {
            switch self {
            case .missingChecksum: "This release has no checksum to verify"
            case .checksumMismatch: "The download doesn't match its published checksum"
            case .extractionFailed: "Failed to extract update archive"
            case .invalidApp: "The update archive doesn't contain a valid Osskil.app"
            }
        }
    }

    /// Finds the SHA-256 for `filename` in `shasum -a 256` output.
    nonisolated static func checksum(for filename: String, in sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[0].count == 64 else { continue }
            if parts[1].drop(while: { $0 == "*" }) == filename {
                return parts[0].lowercased()
            }
        }
        return nil
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Verifies and unpacks the archive, returning the new app. Slow, so runs off the main thread.
    nonisolated private static func unpack(_ zip: URL, expectedSHA256: String, into stagingDir: URL) throws -> URL {
        let digest = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe))
        guard digest.map({ String(format: "%02x", $0) }).joined() == expectedSHA256 else {
            throw InstallError.checksumMismatch
        }
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        guard try run("/usr/bin/ditto", ["-xk", zip.path, stagingDir.path]) else {
            throw InstallError.extractionFailed
        }
        let app = stagingDir.appendingPathComponent("Osskil.app")
        guard Bundle(url: app)?.bundleIdentifier == "com.osskil.app",
              try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) else {
            throw InstallError.invalidApp
        }
        return app
    }

    private func finishInstall(downloadedZipURL: URL, release: ReleaseInfo) async {
        state = .installing(release)

        let targetAppPath = Bundle.main.bundlePath
        let pid = ProcessInfo.processInfo.processIdentifier
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("osskil-update-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: downloadedZipURL) }

        do {
            guard let sumsURL = release.checksumsURL, let zipName = release.zipAssetURL?.lastPathComponent else {
                throw InstallError.missingChecksum
            }
            let (sums, response) = try await URLSession.shared.data(from: sumsURL)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let expected = Self.checksum(for: zipName, in: String(decoding: sums, as: UTF8.self)) else {
                throw InstallError.missingChecksum
            }
            let extractedApp = try await Task.detached {
                try Self.unpack(downloadedZipURL, expectedSHA256: expected, into: stagingDir)
            }.value

            // Detached swap helper: waits for this PID to exit, swaps the bundle, and relaunches
            // (the old version if the swap failed).
            let script = """
            PID=$1
            SRC=$2
            DST=$3
            STAGE=$4
            while kill -0 "$PID" 2>/dev/null; do sleep 0.2; done
            xattr -dr com.apple.quarantine "$SRC" 2>/dev/null || true
            rm -rf "$DST.old" 2>/dev/null || true
            mv "$DST" "$DST.old" && mv "$SRC" "$DST" && rm -rf "$DST.old" || {
                [ -d "$DST.old" ] && mv "$DST.old" "$DST"
                rm -rf "$STAGE"
                open "$DST"
                exit 1
            }
            rm -rf "$STAGE"
            open "$DST"
            """

            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = ["-c", script, "_", "\(pid)", extractedApp.path, targetAppPath, stagingDir.path]
            try helper.run()

            NSApplication.shared.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            state = .failed("Update install failed: \(error.localizedDescription)")
        }
    }
}

extension UpdateManager: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in
            guard downloadTask === self.downloadTask, let info = self.activeRelease else { return }
            self.state = .downloading(info, min(max(fraction, 0), 1))
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let tempZip = FileManager.default.temporaryDirectory
            .appendingPathComponent("osskil-release-\(UUID().uuidString).zip")
        let result: Result<URL, Error>
        do {
            try validateDownload(downloadTask, at: location, minimumBytes: 1)
            try FileManager.default.moveItem(at: location, to: tempZip)
            result = .success(tempZip)
        } catch {
            result = .failure(error)
        }

        Task { @MainActor in
            guard downloadTask === self.downloadTask else {
                try? FileManager.default.removeItem(at: tempZip)
                return
            }
            let release = self.activeRelease
            self.downloadTask = nil
            self.downloadSession?.finishTasksAndInvalidate()
            self.downloadSession = nil
            self.activeRelease = nil

            guard let release else { return }
            switch result {
            case .success(let zipURL):
                await self.finishInstall(downloadedZipURL: zipURL, release: release)
            case .failure(let error):
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        Task { @MainActor in
            guard task === self.downloadTask else { return }
            self.downloadTask = nil
            self.downloadSession?.finishTasksAndInvalidate()
            self.downloadSession = nil
            self.activeRelease = nil
            self.state = .failed(error.localizedDescription)
        }
    }
}
