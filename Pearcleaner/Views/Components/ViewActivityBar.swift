import SwiftUI
import AlinFoundation

/// Temporary bottom bar listing every page working in the background.
/// Appears when the first activity begins and disappears when the last one
/// ends. Clicking an item switches to that page.
struct ViewActivityBar: View {
    @ObservedObject private var activityManager = ViewActivityManager.shared
    @EnvironmentObject var appState: AppState
    @Environment(\.colorScheme) var colorScheme
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true

    var body: some View {
        if !activityManager.isEmpty {
            HStack(spacing: 12) {
                ForEach(activityManager.activePages.compactMap { activityManager.activity(for: $0) }) { activity in
                    activityItem(activity)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(ThemeColors.shared(for: colorScheme).secondaryBG.opacity(0.6))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func activityItem(_ activity: PageActivity) -> some View {
        Button {
            appState.currentPage = activity.id
        } label: {
            HStack(spacing: 6) {
                Image(systemName: activity.id.icon)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)

                Text(verbatim: "\(activity.id.title): \(activity.label)")
                    .font(.caption)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                if let progress = activity.progress {
                    Text(verbatim: "\(Int((progress * 100).rounded()))%")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Switch to \(activity.id.title)"))
    }
}