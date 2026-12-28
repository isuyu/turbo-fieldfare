import AppKit
import SwiftUI
import TurboFieldfareAppCore
import TurboFieldfareMacPresentation

struct UpdateSheetView: View {
    let updater: AppUpdateController
    let model: AppModel

    private var isAppBusy: Bool {
        model.isRunning || model.isInstallingModel || model.isInstallingVisionPack
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 480)
    }

    private var header: some View {
        HStack(spacing: 14) {
            if let icon = MacAppIcon.load() {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle)
                    .font(.title3.weight(.semibold))
                Text("Current version: \(updater.currentVersion.displayString) · Source: \(updater.repository)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var headerTitle: String {
        switch updater.state {
        case .checking:
            return "Checking for Updates…"
        case .upToDate:
            return "You're Up to Date"
        case .available(let release):
            return "Update Available: \(release.version.displayString)"
        case .downloading(let release, _, _):
            return "Downloading \(release.version.displayString)…"
        case .verifying(let release):
            return "Verifying \(release.version.displayString)…"
        case .readyToInstall(let release, _, _):
            return "Ready to Install \(release.version.displayString)"
        case .installing(let release):
            return "Installing \(release.version.displayString)…"
        case .failed:
            return "Update Failed"
        case .idle:
            return "Software Update"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch updater.state {
        case .idle:
            Text("Check GitHub Releases for a newer macOS build of TurboFieldfare.")
                .font(.callout)
                .foregroundStyle(.secondary)

        case .checking:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Contacting GitHub Releases…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)

        case .upToDate(let checkedAt):
            VStack(alignment: .leading, spacing: 6) {
                Text("TurboFieldfare \(updater.currentVersion.displayString) is currently the newest release available.")
                    .font(.callout)
                Text("Last checked: \(checkedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)

        case .available(let release):
            VStack(alignment: .leading, spacing: 10) {
                releaseSummary(release)
                installLocationNotice
            }

        case .downloading(let release, let received, let total):
            VStack(alignment: .leading, spacing: 10) {
                Text(release.name)
                    .font(.callout.weight(.medium))
                if let total, total > 0 {
                    ProgressView(value: Double(min(received, total)), total: Double(total))
                    Text("\(Self.formatBytes(received)) of \(Self.formatBytes(total))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    ProgressView()
                    Text("\(Self.formatBytes(received)) downloaded")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.vertical, 4)

        case .verifying(let release):
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Verifying SHA-256 checksum, signature, and bundled resources for \(release.version.displayString)…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)

        case .readyToInstall(let release, _, _):
            VStack(alignment: .leading, spacing: 10) {
                Text("TurboFieldfare \(release.version.displayString) has been downloaded and verified.")
                    .font(.callout)
                if isAppBusy {
                    warningBox("A generation or model download is currently in progress. Finish or cancel it before restarting to install.")
                }
                installLocationNotice
            }

        case .installing(let release):
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Quitting to install \(release.version.displayString) and relaunch…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)

        case .failed(let message, let release):
            VStack(alignment: .leading, spacing: 10) {
                warningBox(message)
                if let release {
                    Text("Release: \(release.name)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func releaseSummary(_ release: AppUpdateRelease) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(release.name)
                    .font(.callout.weight(.semibold))
                Spacer()
                if let size = release.archiveSizeBytes {
                    Text(Self.formatBytes(size))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if !release.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollView {
                    Text(release.releaseNotes)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(minHeight: 80, maxHeight: 180)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
                        }
                }
            }
        }
    }

    @ViewBuilder
    private var installLocationNotice: some View {
        if let target = updater.installTarget {
            if target.isAppTranslocated {
                warningBox("TurboFieldfare is running from a translocated temporary path. Move it to /Applications and relaunch to enable in-app updates.")
            } else if !target.isWritable {
                warningBox("The current app location (\(target.bundleURL.path)) is not writable. Download the release from GitHub to replace it manually.")
            }
        } else {
            warningBox("TurboFieldfare is not running from a .app bundle. Open the release on GitHub to download and install the macOS app.")
        }
    }

    private func warningBox(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.orange.opacity(0.1))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 0.5)
                }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            switch updater.state {
            case .available(let release):
                Button("Skip This Version") {
                    updater.skipVersion(release.tagName)
                }
                Spacer()
                Button("Later") {
                    updater.isUpdateSheetPresented = false
                }
                if updater.installTarget?.canInstallInPlace == true {
                    Button("Download & Install") {
                        updater.downloadAndInstall(
                            release: release,
                            isAppBusy: { isAppBusy },
                            requestTermination: { NSApp.terminate(nil) }
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Open on GitHub") {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }

            case .downloading:
                Spacer()
                Button("Cancel") {
                    updater.cancelDownload()
                }

            case .verifying, .installing:
                Spacer()

            case .readyToInstall(let release, _, _):
                Button("Open on GitHub") {
                    NSWorkspace.shared.open(release.htmlURL)
                }
                Spacer()
                Button("Later") {
                    updater.isUpdateSheetPresented = false
                }
                if updater.installTarget?.canInstallInPlace == true {
                    Button("Install & Restart") {
                        updater.installStagedUpdate {
                            NSApp.terminate(nil)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isAppBusy)
                    .keyboardShortcut(.defaultAction)
                }

            case .upToDate, .idle:
                Spacer()
                Button("Check Again") {
                    updater.checkForUpdates(userInitiated: true)
                }
                Button("Done") {
                    updater.isUpdateSheetPresented = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

            case .checking:
                Spacer()
                Button("Close") {
                    updater.isUpdateSheetPresented = false
                }

            case .failed(_, let release):
                if let release {
                    Button("Open on GitHub") {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                }
                Spacer()
                Button("Check Again") {
                    updater.checkForUpdates(userInitiated: true)
                }
                Button("Close") {
                    updater.isUpdateSheetPresented = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
