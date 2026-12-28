import Foundation
import Testing
@testable import TurboFieldfareAppCore

private actor MockUpdateClientState {
    var release: AppUpdateRelease?
    var checksum: String = String(repeating: "0", count: 64)
    var archiveData: Data = Data("zip-bytes".utf8)
    var checkError: (any Error)?
    var downloadDelay: Duration = .zero

    func setRelease(_ release: AppUpdateRelease?) { self.release = release }
    func setChecksum(_ checksum: String) { self.checksum = checksum }
    func setCheckError(_ error: (any Error)?) { self.checkError = error }
    func setDownloadDelay(_ delay: Duration) { self.downloadDelay = delay }
}

private final class MockAppUpdateClient: AppUpdateClient, Sendable {
    let storage = MockUpdateClientState()

    func fetchLatestRelease(repository: String) async throws -> AppUpdateRelease? {
        if let error = await storage.checkError {
            throw error
        }
        return await storage.release
    }

    func fetchExpectedSHA256(from url: URL) async throws -> String {
        await storage.checksum
    }

    func downloadArchive(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let delay = await storage.downloadDelay
        let data = await storage.archiveData
        onProgress(Int64(data.count / 2), Int64(data.count))
        if delay > .zero {
            try await Task.sleep(for: delay)
        }
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: destinationURL, options: .atomic)
        onProgress(Int64(data.count), Int64(data.count))
    }
}

@Suite struct AppUpdateControllerTests {
    private static func makeRelease(tag: String) -> AppUpdateRelease {
        AppUpdateRelease(
            tagName: tag,
            version: AppReleaseVersion(tag)!,
            name: "TurboFieldfare \(tag)",
            releaseNotes: "Release notes for \(tag)",
            htmlURL: URL(string: "https://github.com/isuyu/turbo-fieldfare/releases/tag/\(tag)")!,
            publishedAt: Date(timeIntervalSince1970: 1_700_000_000),
            archiveAssetName: "TurboFieldfare-\(tag)-arm64.zip",
            archiveDownloadURL: URL(string: "https://github.com/isuyu/turbo-fieldfare/releases/download/\(tag)/TurboFieldfare-\(tag)-arm64.zip")!,
            archiveSizeBytes: 9,
            checksumDownloadURL: URL(string: "https://github.com/isuyu/turbo-fieldfare/releases/download/\(tag)/TurboFieldfare-\(tag)-arm64.zip.sha256")!
        )
    }

    private static func makeDefaults() -> (UserDefaults, String) {
        let suite = "com.turbofieldfare.tests.updates.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    @MainActor
    @Test func reportsUpToDateAndAvailableStates() async {
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = MockAppUpdateClient()
        let current = AppReleaseVersion("0.11.0")!
        let controller = AppUpdateController(
            currentVersion: current,
            repository: "isuyu/turbo-fieldfare",
            installTarget: nil,
            client: client,
            userDefaults: defaults,
            runResourceSelfCheck: false,
            launchCheckDelay: .zero
        )

        await client.storage.setRelease(Self.makeRelease(tag: "v0.11.0"))
        await controller.performCheck(userInitiated: true)
        if case .upToDate = controller.state {
            // expected
        } else {
            Issue.record("Expected upToDate, got \(controller.state)")
        }
        #expect(!controller.showsBanner)

        let newer = Self.makeRelease(tag: "v0.12.0")
        await client.storage.setRelease(newer)
        await controller.performCheck(userInitiated: true)
        #expect(controller.state == .available(newer))
        #expect(controller.showsBanner)
    }

    @MainActor
    @Test func skippedVersionIsSuppressedOnlyForSilentChecks() async {
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = MockAppUpdateClient()
        let newer = Self.makeRelease(tag: "v0.12.0")
        await client.storage.setRelease(newer)

        let controller = AppUpdateController(
            currentVersion: AppReleaseVersion("0.11.0")!,
            repository: "isuyu/turbo-fieldfare",
            installTarget: nil,
            client: client,
            userDefaults: defaults,
            runResourceSelfCheck: false,
            launchCheckDelay: .zero
        )

        controller.skipVersion(newer.tagName)
        await controller.performCheck(userInitiated: false)
        #expect(controller.state == .idle)
        #expect(!controller.showsBanner)

        await controller.performCheck(userInitiated: true)
        #expect(controller.state == .available(newer))
    }

    @MainActor
    @Test func checksumMismatchFailsClosed() async throws {
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-update-ctrl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let client = MockAppUpdateClient()
        let newer = Self.makeRelease(tag: "v0.12.0")
        await client.storage.setChecksum(String(repeating: "f", count: 64))

        let controller = AppUpdateController(
            currentVersion: AppReleaseVersion("0.11.0")!,
            repository: "isuyu/turbo-fieldfare",
            installTarget: nil,
            client: client,
            userDefaults: defaults,
            stagingParentURL: tempRoot,
            runResourceSelfCheck: false,
            launchCheckDelay: .zero
        )

        var didTerminate = false
        controller.downloadAndInstall(
            release: newer,
            isAppBusy: { false },
            requestTermination: { didTerminate = true }
        )

        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if case .failed = controller.state { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        if case .failed(let message, let release) = controller.state {
            #expect(message.contains("SHA-256"))
            #expect(release == newer)
        } else {
            Issue.record("Expected failed state on checksum mismatch, got \(controller.state)")
        }
        #expect(!didTerminate)
    }

    @MainActor
    @Test func cancelDownloadReturnsToAvailableState() async throws {
        let (defaults, suite) = Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-update-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let client = MockAppUpdateClient()
        let newer = Self.makeRelease(tag: "v0.12.0")
        await client.storage.setDownloadDelay(.seconds(5))

        let controller = AppUpdateController(
            currentVersion: AppReleaseVersion("0.11.0")!,
            repository: "isuyu/turbo-fieldfare",
            installTarget: nil,
            client: client,
            userDefaults: defaults,
            stagingParentURL: tempRoot,
            runResourceSelfCheck: false,
            launchCheckDelay: .zero
        )

        controller.downloadAndInstall(
            release: newer,
            isAppBusy: { false },
            requestTermination: {}
        )
        try await Task.sleep(for: .milliseconds(50))
        controller.cancelDownload()

        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if controller.state == .available(newer) { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(controller.state == .available(newer))
    }
}
