import AppKit
import CryptoKit
import SwiftUI

enum SoftwareUpdates {
    private static let api = "https://api.github.com/repos/smSamani/markowski"
    static let repository = "https://github.com/smSamani/markowski"

    struct Package: Decodable {
        let name: String
        let browser_download_url: URL
        let digest: String?
    }

    enum Offer {
        case current
        case download(String, Package)
    }

    struct UpdateError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Package]

        func offer(installedVersion: String) throws -> Offer {
            guard !draft, !prerelease, SoftwareUpdates.isStableTag(tag_name) else {
                throw UpdateError("GitHub did not return a stable release.")
            }
            let version = String(tag_name.dropFirst())
            guard version.compare(installedVersion, options: .numeric) == .orderedDescending else { return .current }
            guard let package = assets.first(where: { SoftwareUpdates.isOfficial($0, tag: tag_name) }) else {
                throw UpdateError("The verified installer for this version is unavailable.")
            }
            return .download(tag_name, package)
        }
    }

    static func check(installedVersion: String) async throws -> Offer {
        var request = URLRequest(url: URL(string: api + "/releases/latest")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("GitHub could not check for updates. Try again later.")
        }
        return try JSONDecoder().decode(Release.self, from: data).offer(installedVersion: installedVersion)
    }

    static func isStableTag(_ tag: String) -> Bool {
        tag.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
    }

    static func isOfficial(_ package: Package, tag: String) -> Bool {
        let expected = "\(repository)/releases/download/\(tag)/Markowski-Update.pkg"
        guard isStableTag(tag), package.name == "Markowski-Update.pkg",
              package.browser_download_url.absoluteString == expected, let digest = package.digest else { return false }
        return digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil
    }

    static func verifiedInstaller(_ package: Package, tag: String) async throws -> URL {
        guard isOfficial(package, tag: tag) else { throw UpdateError("Invalid update package.") }
        let (temporary, response) = try await URLSession.shared.download(from: package.browser_download_url)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError("The download did not finish.") }
        let bytes = try Data(contentsOf: temporary, options: .mappedIfSafe)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard "sha256:" + digest == package.digest else {
            throw UpdateError("The downloaded package failed verification. Please retry.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let destination = directory.appendingPathComponent("Markowski-Update.pkg")
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }
}

struct SoftwareUpdatesView: View {
    private enum State {
        case checking, offer(SoftwareUpdates.Offer), downloading, opened, error(String)
    }

    @SwiftUI.State private var state = State.checking
    private var installedVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Markowski").font(.title.bold())
            Text("Installed version \(installedVersion)").foregroundStyle(.secondary)
            switch state {
            case .checking: ProgressView("Checking GitHub…")
            case .downloading: ProgressView("Downloading and verifying the update…")
            case .offer(.current):
                Text("You’re up to date.")
                Button("Check Again") { Task { await check() } }
            case .offer(.download(let tag, let package)):
                Text("Markowski \(tag.dropFirst()) is available. macOS Installer will update Markowski in Applications.")
                Button("Download and Install…") {
                    state = .downloading
                    Task {
                        do {
                            let file = try await SoftwareUpdates.verifiedInstaller(package, tag: tag)
                            guard NSWorkspace.shared.open(file) else { throw SoftwareUpdates.UpdateError("Could not open macOS Installer.") }
                            state = .opened
                        } catch { state = .error(error.localizedDescription) }
                    }
                }
                .buttonStyle(.borderedProminent)
            case .opened:
                Text("Finish the update in macOS Installer, then reopen Markowski from Applications.")
            case .error(let message):
                Text(message)
                Button("Try Again") { Task { await check() } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .frame(width: 430)
        .task { await check() }
    }

    @MainActor private func check() async {
        state = .checking
        do { state = .offer(try await SoftwareUpdates.check(installedVersion: installedVersion)) }
        catch { state = .error(error.localizedDescription) }
    }
}
