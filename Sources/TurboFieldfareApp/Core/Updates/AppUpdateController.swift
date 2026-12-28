import Foundation
import Observation

@MainActor
@Observable
public final class AppUpdateController {
    public enum State: Equatable {
        case idle
        case checking
        case upToDate(checkedAt: Date)
        case available(AppUpdateRelease)
        case downloading(AppUpdateRelease, receivedBytes: Int64, totalBytes: Int64?)
        case verifying(AppUpdateRelease)
        case readyToInstall(AppUpdateRelease, stagedAppURL: URL, stagingDirectory: URL)
        case installing(AppUpdateRelease)
        case failed(String, release: AppUpdateRelease?)
    }

    public static let defaultRepository = "isuyu/turbo-fieldfare"
    private static let autoCheckKey = "com.turbofieldfare.mac.updates.autoCheck"
    private static let skippedTagKey = "com.turbofieldfare.mac.updates.skippedTag"
    private static let lastCheckTimeKey = "com.turbofieldfare.mac.updates.lastCheckTime"
    private static let minimumAutomaticCheckInterval: TimeInterval = 4 * 60 * 60

    public let currentVersion: AppReleaseVersion
    public let repository: String
    public let installTarget: AppBundleInstallTarget?

    public private(set) var state: State = .idle
    public var isUpdateSheetPresented: Bool = false
    public var isBannerDismissed: Bool = false

    public var automaticallyChecksForUpdates: Bool {
        didSet {
            userDefaults.set(automaticallyChecksForUpdates, forKey: Self.autoCheckKey)
        }
    }

    public private(set) var skippedVersionTag: String? {
        didSet {
            if let skippedVersionTag {
                userDefaults.set(skippedVersionTag, forKey: Self.skippedTagKey)
            } else {
                userDefaults.removeObject(forKey: Self.skippedTagKey)
            }
        }
    }

    public var showsBanner: Bool {
        switch state {
        case .available(let release):
            return !isBannerDismissed && skippedVersionTag != release.tagName
        case .downloading, .verifying, .readyToInstall:
            return true
        case .idle, .checking, .upToDate, .installing, .failed:
            return false
        }
    }

    private let client: any AppUpdateClient
    private let userDefaults: UserDefaults
    private let stagingParentURL: URL
    private let runResourceSelfCheck: Bool
    private let launchCheckDelay: Duration
    private let now: @Sendable () -> Date
    private let launchHelper: @Sendable (URL) throws -> Void

    private var activeDownloadTask: Task<Void, Never>?
    private var activeCheckTask: Task<Void, Never>?
    private var isChecking = false
    private var hasAttemptedLaunchCheck = false

    public init(
        currentVersion: AppReleaseVersion,
        repository: String? = nil,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        installTarget: AppBundleInstallTarget? = AppBundleInstallTarget.detect(),
        client: (any AppUpdateClient)? = nil,
        userDefaults: UserDefaults = .standard,
        stagingParentURL: URL = AppUpdateInstaller.defaultStagingParentURL(),
        runResourceSelfCheck: Bool = true,
        launchCheckDelay: Duration = .seconds(2),
        now: @escaping @Sendable () -> Date = { Date() },
        launchHelper: @escaping @Sendable (URL) throws -> Void = { try AppUpdateInstaller.launchSwapHelper(scriptURL: $0) }
    ) {
        self.currentVersion = currentVersion
        self.repository = Self.resolveRepository(
            explicit: repository,
            infoDictionary: infoDictionary,
            environment: environment
        )
        self.installTarget = installTarget
        self.client = client ?? GitHubAppUpdateClient(appVersion: currentVersion.description)
        self.userDefaults = userDefaults
        self.stagingParentURL = stagingParentURL
        self.runResourceSelfCheck = runResourceSelfCheck
        self.launchCheckDelay = launchCheckDelay
        self.now = now
        self.launchHelper = launchHelper

        if userDefaults.object(forKey: Self.autoCheckKey) == nil {
            self.automaticallyChecksForUpdates = true
        } else {
            self.automaticallyChecksForUpdates = userDefaults.bool(forKey: Self.autoCheckKey)
        }
        self.skippedVersionTag = userDefaults.string(forKey: Self.skippedTagKey)
    }

    public static func resolveRepository(
        explicit: String? = nil,
        infoDictionary: [String: Any]? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let envValue = environment["TURBO_FIELDFARE_UPDATE_REPO"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envValue.isEmpty {
            return envValue
        }
        if let plistValue = (infoDictionary?["TurboFieldfareUpdateRepository"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !plistValue.isEmpty {
            return plistValue
        }
        return defaultRepository
    }

    public func performAutomaticLaunchCheckIfNeeded() async {
        guard !hasAttemptedLaunchCheck else { return }
        hasAttemptedLaunchCheck = true
        guard automaticallyChecksForUpdates else { return }

        let currentDate = now()
        if let lastTimestamp = userDefaults.object(forKey: Self.lastCheckTimeKey) as? TimeInterval {
            let elapsed = currentDate.timeIntervalSince1970 - lastTimestamp
            if elapsed >= 0 && elapsed < Self.minimumAutomaticCheckInterval {
                return
            }
        }

        if launchCheckDelay > .zero {
            do {
                try await Task.sleep(for: launchCheckDelay)
            } catch {
                return
            }
        }
        guard automaticallyChecksForUpdates else { return }
        await performCheck(userInitiated: false)
    }

    public func checkForUpdates(userInitiated: Bool) {
        if userInitiated {
            isUpdateSheetPresented = true
            isBannerDismissed = false
        }
        activeCheckTask?.cancel()
        activeCheckTask = Task { @MainActor [weak self] in
            await self?.performCheck(userInitiated: userInitiated)
        }
    }

    public func performCheck(userInitiated: Bool) async {
        guard !isChecking else { return }
        switch state {
        case .downloading, .verifying, .installing:
            return
        case .readyToInstall:
            if !userInitiated { return }
        case .idle, .checking, .upToDate, .available, .failed:
            break
        }

        isChecking = true
        defer { isChecking = false }

        if userInitiated {
            state = .checking
        }

        let repository = self.repository
        let client = self.client
        do {
            let latest = try await client.fetchLatestRelease(repository: repository)
            let checkedAt = now()
            userDefaults.set(checkedAt.timeIntervalSince1970, forKey: Self.lastCheckTimeKey)

            guard let latest, latest.version > currentVersion else {
                state = userInitiated ? .upToDate(checkedAt: checkedAt) : .idle
                return
            }

            if !userInitiated, skippedVersionTag == latest.tagName {
                state = .idle
                return
            }

            isBannerDismissed = false
            state = .available(latest)
        } catch is CancellationError {
            if case .checking = state {
                state = .idle
            }
        } catch {
            if userInitiated {
                state = .failed(error.localizedDescription, release: nil)
            } else {
                state = .idle
            }
        }
    }

    public func downloadAndInstall(
        release: AppUpdateRelease,
        isAppBusy: @escaping @MainActor () -> Bool = { false },
        requestTermination: @escaping @MainActor () -> Void
    ) {
        switch state {
        case .downloading, .verifying, .installing:
            return
        default:
            break
        }

        isBannerDismissed = false
        state = .downloading(release, receivedBytes: 0, totalBytes: release.archiveSizeBytes)

        let stagingDirectory = stagingParentURL
            .appendingPathComponent("\(release.tagName)-\(UUID().uuidString)", isDirectory: true)
        let archiveURL = stagingDirectory.appendingPathComponent(release.archiveAssetName)
        let client = self.client
        let runResourceSelfCheck = self.runResourceSelfCheck

        activeDownloadTask?.cancel()
        activeDownloadTask = Task { @MainActor [weak self] in
            defer { self?.activeDownloadTask = nil }
            do {
                let expectedSHA256 = try await client.fetchExpectedSHA256(from: release.checksumDownloadURL)
                try Task.checkCancellation()

                try await client.downloadArchive(from: release.archiveDownloadURL, to: archiveURL) { [weak self] received, total in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case .downloading(let activeRelease, _, _) = self.state,
                           activeRelease.id == release.id {
                            self.state = .downloading(activeRelease, receivedBytes: received, totalBytes: total ?? activeRelease.archiveSizeBytes)
                        }
                    }
                }
                try Task.checkCancellation()

                guard let self else { return }
                self.state = .verifying(release)

                let stagedAppURL = try await Task.detached(priority: .userInitiated) {
                    try AppUpdateInstaller.stageAndVerify(
                        archiveURL: archiveURL,
                        expectedSHA256: expectedSHA256,
                        stagingDirectory: stagingDirectory,
                        runResourceSelfCheck: runResourceSelfCheck
                    )
                }.value
                try Task.checkCancellation()

                self.state = .readyToInstall(release, stagedAppURL: stagedAppURL, stagingDirectory: stagingDirectory)
                if self.installTarget?.canInstallInPlace == true, !isAppBusy() {
                    self.installStagedUpdate(requestTermination: requestTermination)
                }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: stagingDirectory)
                guard let self else { return }
                self.state = .available(release)
            } catch {
                try? FileManager.default.removeItem(at: stagingDirectory)
                guard let self else { return }
                self.state = .failed(error.localizedDescription, release: release)
            }
        }
    }

    public func installStagedUpdate(requestTermination: @escaping @MainActor () -> Void) {
        guard case .readyToInstall(let release, let stagedAppURL, let stagingDirectory) = state else {
            return
        }
        guard let target = installTarget, target.canInstallInPlace else {
            state = .failed(
                AppUpdateError.unsupportedInstallLocation(
                    "TurboFieldfare cannot update itself at its current location. Open the release on GitHub to install manually."
                ).localizedDescription,
                release: release
            )
            return
        }

        do {
            let scriptURL = try AppUpdateInstaller.writeSwapHelperScript(
                targetAppURL: target.bundleURL,
                stagedAppURL: stagedAppURL,
                stagingDirectory: stagingDirectory,
                currentPID: ProcessInfo.processInfo.processIdentifier,
                relaunch: true
            )
            try launchHelper(scriptURL)
            state = .installing(release)
            requestTermination()
        } catch {
            state = .failed(error.localizedDescription, release: release)
        }
    }

    public func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
    }

    public func skipVersion(_ tag: String) {
        skippedVersionTag = tag
        isBannerDismissed = true
        isUpdateSheetPresented = false
        if case .available(let release) = state, release.tagName == tag {
            state = .idle
        }
    }

    public func dismissBanner() {
        isBannerDismissed = true
    }
}
