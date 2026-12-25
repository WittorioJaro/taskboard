import AppKit
import CryptoKit
import Security
import SwiftUI

/// Updates the app from the project's GitHub releases.
@MainActor
@Observable
final class AppUpdater {
    static let shared = AppUpdater()

    struct Release: Decodable, Equatable, Sendable {
        struct Asset: Decodable, Equatable, Sendable {
            let name: String
            let browserDownloadURL: URL
            /// GitHub's own checksum of the uploaded file, as `sha256:…`.
            let digest: String?

            enum CodingKeys: String, CodingKey {
                case name, digest
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case assets
            case tagName = "tag_name"
        }

        var version: String { tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName }
        var archive: Asset? { assets.first { $0.name == "taskboard.zip" } }

        func isNewer(than current: String) -> Bool {
            archive != nil && version.compare(current, options: .numeric) == .orderedDescending
        }
    }

    enum State: Equatable {
        case idle, checking, upToDate, installing
        case available(Release)
        case failed(String)
    }

    enum UpdateError: LocalizedError {
        case server, damaged, unexpectedApp, notInstalled

        var errorDescription: String? {
            switch self {
            case .server: "GitHub did not return the update. Try again later."
            case .damaged: "The download was damaged and was not installed. Try again."
            case .unexpectedApp: "The download is not a valid taskboard update and was not installed."
            case .notInstalled: "Move taskboard to the Applications folder first."
            }
        }
    }

    static let latestReleaseURL = URL(string: "https://api.github.com/repos/WittorioJaro/taskboard/releases/latest")!

    private(set) var state = State.idle
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var isBusy: Bool { state == .checking || state == .installing }

    var actionTitle: String {
        switch state {
        case let .available(release): "Update to \(release.version) and Relaunch"
        case .checking: "Checking for Updates…"
        case .installing: "Installing Update…"
        default: "Check for Updates"
        }
    }

    var statusText: String {
        switch state {
        case let .available(release): "Version \(release.version) is available. You have \(currentVersion)."
        case .installing: "Downloading and installing. taskboard will relaunch."
        case .upToDate: "Version \(currentVersion) is the latest."
        case let .failed(message): message
        case .idle, .checking: "Version \(currentVersion)"
        }
    }

    /// Looks for an update now and every few hours. Unbundled builds never update.
    func startChecking() {
        guard checkTask == nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        checkTask = Task {
            while !Task.isCancelled {
                if !isBusy { await check(quietly: true) }
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    func checkOrInstall() {
        guard !isBusy else { return }
        if case let .available(release) = state {
            Task { await install(release) }
        } else {
            Task {
                await check(quietly: false)
                report()
            }
        }
    }

    private func check(quietly: Bool) async {
        let previous = state
        state = .checking
        do {
            var request = URLRequest(url: Self.latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.server }
            let release = try JSONDecoder().decode(Release.self, from: data)
            state = release.isNewer(than: currentVersion) ? .available(release) : .upToDate
        } catch {
            state = quietly ? previous : .failed(error.localizedDescription)
        }
    }

    /// The menu command has no other place to show its result.
    private func report() {
        let alert = NSAlert()
        alert.messageText = statusText
        if case .available = state {
            alert.addButton(withTitle: actionTitle)
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn { checkOrInstall() }
        } else {
            alert.runModal()
        }
    }

    private func install(_ release: Release) async {
        state = .installing
        do {
            let installed = Bundle.main.bundleURL
            guard let archive = release.archive, let digest = archive.digest else { throw UpdateError.server }
            guard installed.pathExtension == "app", !installed.path.contains("/AppTranslocation/") else {
                throw UpdateError.notInstalled
            }
            let (download, response) = try await URLSession.shared.download(from: archive.browserDownloadURL)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.server }
            // On the same volume as the app, so replacing it is a single move.
            let staging = try FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            let update = try await Task.detached {
                try Self.unpack(download, digest: digest, version: release.version,
                                bundleIdentifier: Bundle.main.bundleIdentifier, into: staging)
            }.value
            _ = try FileManager.default.replaceItemAt(installed, withItemAt: update)
            try relaunch(installed)
        } catch {
            state = .failed(error.localizedDescription)
            report()
        }
    }

    /// Returns the verified app inside a downloaded archive.
    nonisolated static func unpack(
        _ archive: URL, digest: String, version: String, bundleIdentifier: String?, into directory: URL
    ) throws -> URL {
        let hash = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        guard digest == "sha256:\(hash)" else { throw UpdateError.damaged }

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, directory.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw UpdateError.damaged }

        let app = directory.appendingPathComponent("taskboard.app", isDirectory: true)
        guard let bundle = Bundle(url: app),
              bundle.bundleIdentifier == bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
            throw UpdateError.unexpectedApp
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess else {
            throw UpdateError.damaged
        }
        return app
    }

    private func relaunch(_ app: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$1\"",
                             "\(ProcessInfo.processInfo.processIdentifier)", app.path]
        try process.run()
        NSApp.terminate(nil)
    }
}

/// Appears in the window header only while an update is waiting.
struct UpdateButton: View {
    private var updater: AppUpdater { .shared }

    var body: some View {
        switch updater.state {
        case .available:
            Button { updater.checkOrInstall() } label: {
                Text("Update")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 9)
                    .frame(height: 20)
                    .background(Color.blue, in: Capsule())
            }
            .buttonStyle(.plain)
            .help(updater.actionTitle)
        case .installing:
            ProgressView().controlSize(.mini)
        default:
            EmptyView()
        }
    }
}
