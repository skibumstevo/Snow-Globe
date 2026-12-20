import SwiftUI
import ServiceManagement

/// Activity source, what Claude's source sees with the key to its signs,
/// and the login switch.
struct SourceControls: View {
    @ObservedObject var model: DemoModel
    let foreground: Color
    let secondary: Color
    /// Made once: the system is asked when the controls are made, not at
    /// every change of the view around it.
    @StateObject private var login = OpenAtLogin()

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
                    Text("Open at login is waiting for your approval in System Settings › General › Login Items.")
                        .font(.system(size: 11)).foregroundStyle(foreground.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                        .controlSize(.small)
                }
            }
        }
        // A change made in System Settings while the app runs shows on return.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
    }
}

/// Open at login, as the system has it.
@MainActor
final class OpenAtLogin: ObservableObject {
    @Published private(set) var status = SMAppService.mainApp.status
    /// What went wrong the last time the switch was used.
    @Published private(set) var error: String?

    /// The switch is on while the login item is registered, approved or not;
    /// a pending approval shows a line pointing to where to approve it.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    /// Register or unregister, then show what the system answered. Runs only
    /// from the switch.
    func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            self.error = nil
        } catch {
            self.error = "Could not change Open at login: \(error.localizedDescription)"
        }
        refresh()
    }

    /// Ask the system again; a changed answer updates the view.
    func refresh() {
        let current = SMAppService.mainApp.status
        if current != status { status = current }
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
