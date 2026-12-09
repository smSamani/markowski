import AppKit
import CryptoKit
import SwiftUI

/// Preview builds have monotonically increasing workflow numbers stamped into CFBundleVersion.
enum PreviewUpdates {
    private static let api = "https://api.github.com/repos/smSamani/markowski"
    static let repository = "https://github.com/smSamani/markowski"
    static let branch = "codex/ai-edit-review"

    struct Build: Decodable {
        let id: Int
        let run_number: Int
    }

    struct Package: Decodable {
        let name: String
        let browser_download_url: URL
        let digest: String?
    }

    enum Offer {
        case current
        case download(Int, Package)
        case artifact(Int, URL)
    }

    struct UpdateError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    private static func request<T: Decodable>(_ path: String, as type: T.Type, optional: Bool = false) async throws -> T? {
        var request = URLRequest(url: URL(string: api + path)!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if optional && status == 404 { return nil }
        guard status == 200 else { throw UpdateError("GitHub could not check for updates. Try again later.") }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func check(installed: Int) async throws -> Offer {
        struct Runs: Decodable { let workflow_runs: [Build] }
        struct Release: Decodable { let assets: [Package] }
        struct Artifact: Decodable { let id: Int; let name: String; let expired: Bool }
        struct Artifacts: Decodable { let artifacts: [Artifact] }
        let runs = try await request("/actions/workflows/checks.yml/runs?branch=codex%2Fai-edit-review&event=push&status=success&per_page=1", as: Runs.self)
        guard let build = runs?.workflow_runs.first else { throw UpdateError("No successful preview build is available yet.") }
        let number = build.run_number
        guard number > installed else { return .current }
        let tag = "markowski-preview-\(number)"
        if let release = try await request("/releases/tags/" + tag, as: Release.self, optional: true),
           let package = release.assets.first(where: { $0.name == "Markowski-Update.pkg" }),
           isOfficial(package, build: number) {
            return .download(number, package)
        }
        let files = try await request("/actions/runs/\(build.id)/artifacts", as: Artifacts.self)
        guard let artifact = files?.artifacts.first(where: { $0.name == "Markowski-Update" && !$0.expired }) else {
            throw UpdateError("The installation package is no longer available on GitHub.")
        }
        return .artifact(number, URL(string: "\(repository)/actions/runs/\(build.id)/artifacts/\(artifact.id)")!)
    }

    static func isOfficial(_ package: Package, build: Int) -> Bool {
        let expected = "\(repository)/releases/download/markowski-preview-\(build)/Markowski-Update.pkg"
        guard package.browser_download_url.absoluteString == expected,
              let digest = package.digest else { return false }
        return digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil
    }

    static func verifiedInstaller(_ package: Package, build: Int) async throws -> URL {
        guard isOfficial(package, build: build) else { throw UpdateError("Invalid update package.") }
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

struct PreviewUpdatesView: View {
    private enum State {
        case checking, offer(PreviewUpdates.Offer), downloading, opened, error(String)
    }

    @SwiftUI.State private var state = State.checking
    private var installed: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Markowski Preview").font(.title.bold())
            Text("Installed build \(installed)").foregroundStyle(.secondary)
            switch state {
            case .checking: ProgressView("Checking GitHub…")
            case .downloading: ProgressView("Downloading and verifying the update…")
            case .offer(.current):
                Text("You’re up to date.")
                Button("Check Again") { Task { await check() } }
            case .offer(.download(let number, let package)):
                Text("Build \(number) is available. macOS Installer will update Markowski in Applications.")
                Button("Download and Install…") {
                    state = .downloading
                    Task {
                        do {
                            let file = try await PreviewUpdates.verifiedInstaller(package, build: number)
                            guard NSWorkspace.shared.open(file) else { throw PreviewUpdates.UpdateError("Could not open macOS Installer.") }
                            state = .opened
                        } catch { state = .error(error.localizedDescription) }
                    }
                }
                .buttonStyle(.borderedProminent)
            case .offer(.artifact(let number, let link)):
                Text("Build \(number) is available on GitHub. Download the artifact, unzip it and open Markowski-Update.pkg to update your Applications copy.")
                Link("Download Update on GitHub", destination: link)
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
        do { state = .offer(try await PreviewUpdates.check(installed: installed)) }
        catch { state = .error(error.localizedDescription) }
    }
}
