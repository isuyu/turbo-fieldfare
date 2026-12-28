import SwiftUI
import TurboFieldfareAppCore
import TurboFieldfareMacPresentation

struct UpdateBannerView: View {
    let updater: AppUpdateController

    var body: some View {
        if updater.showsBanner {
            HStack(spacing: 10) {
                icon
                textContent
                Spacer(minLength: 8)
                actionButton
                if case .available = updater.state {
                    Button {
                        updater.dismissBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss update notice")
                    .accessibilityLabel("Dismiss update notice")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(TurboFieldfareMacTheme.accentColor.opacity(0.45), lineWidth: 1)
                    }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch updater.state {
        case .downloading, .verifying:
            ProgressView()
                .controlSize(.small)
        case .readyToInstall:
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .foregroundStyle(TurboFieldfareMacTheme.accentColor)
                .accessibilityHidden(true)
        default:
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(TurboFieldfareMacTheme.accentColor)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var textContent: some View {
        switch updater.state {
        case .available(let release):
            Text("TurboFieldfare \(release.version.displayString) is available.")
                .font(.callout)
                .lineLimit(1)
        case .downloading(let release, let received, let total):
            if let total, total > 0 {
                let percent = Int((Double(received) / Double(total) * 100).rounded(.down))
                Text("Downloading \(release.version.displayString)… \(min(max(percent, 0), 100))%")
                    .font(.callout)
                    .lineLimit(1)
            } else {
                Text("Downloading \(release.version.displayString)…")
                    .font(.callout)
                    .lineLimit(1)
            }
        case .verifying(let release):
            Text("Verifying \(release.version.displayString)…")
                .font(.callout)
                .lineLimit(1)
        case .readyToInstall(let release, _, _):
            Text("TurboFieldfare \(release.version.displayString) is ready to install.")
                .font(.callout)
                .lineLimit(1)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch updater.state {
        case .readyToInstall:
            Button("Install & Restart") {
                updater.isUpdateSheetPresented = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .available, .downloading, .verifying:
            Button("Update…") {
                updater.isUpdateSheetPresented = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        default:
            EmptyView()
        }
    }
}
