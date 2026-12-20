import SwiftUI

/// Activity source, what Claude's source sees with the key to its signs,
/// the login switch, and where the app's icon is.
struct SourceControls: View {
    @ObservedObject var model: DemoModel
    let foreground: Color
    let secondary: Color
    /// The app's one Open at login, shared with the welcome.
    @ObservedObject var login: OpenAtLogin
    /// Where the app's icon is, shared with the welcome.
    @ObservedObject var icons: IconPlaceChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Activity source").font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
                Picker("Activity source", selection: $model.source) {
                    ForEach(ActivitySource.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 158)
                .help("Manual: the sliders drive the globe. Claude: it follows the Claude Code sessions on this Mac (status files and transcript write times only; nothing is read from transcripts). With Manual chosen, Claude is not read or watched.")
                Spacer()
                Toggle("Open at login", isOn: Binding(get: { login.isOn }, set: { login.set($0) }))
                    .toggleStyle(.switch).controlSize(.small)
                    .font(.system(size: 11, weight: .medium))
                    .help("Start Snow Globe when you log in.")
            }
            if let monitor = model.monitor {
                ClaudeSummaryLine(monitor: monitor, color: secondary)
                SignsKey(differentiatesWithoutColor: $model.differentiatesWithoutColor, secondary: secondary)
            }
            if let error = login.error {
                Text(error).font(.system(size: 11)).foregroundStyle(.red)
            }
            if login.status == .requiresApproval {
                HStack(spacing: 8) {
                    Text(OpenAtLogin.waitingLine)
                        .font(.system(size: 11)).foregroundStyle(foreground.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Login Items") { login.openLoginItems() }
                        .controlSize(.small)
                }
            }
            IconPlaceRow(icons: icons, secondary: secondary).padding(.top, 9)
        }
    }
}

/// Show in: where the app's icon is, with the line under it.
struct IconPlaceRow: View {
    @ObservedObject var icons: IconPlaceChoice
    let secondary: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Show in").font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
                Picker("Show in", selection: $icons.place) {
                    ForEach(IconPlace.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 210)
                Spacer()
            }
            Text("Where Snow Globe's icon is. The globe has the menu in all three.")
                .font(.system(size: 11)).foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What Claude's source sees, kept current by observing the monitor itself
/// (the controls observe only the model, which does not change when this
/// does).
private struct ClaudeSummaryLine: View {
    @ObservedObject var monitor: ClaudeActivityMonitor
    let color: Color

    var body: some View {
        Text(monitor.state.summary)
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Claude activity")
            .accessibilityValue(monitor.state.summary)
    }
}
