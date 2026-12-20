import SwiftUI

/// One line in the controls; installing, the size and the explanation
/// are in its panel.
struct ScreenSaverControls: View {
    @ObservedObject var screenSaver: ScreenSaverControlModel
    @Binding var screenSaverScale: Double
    /// The look to install: the snow as the globe has it.
    let look: ScreenSaverSettings
    let foreground: Color
    let secondary: Color
    @State private var showingScreenSaver = false

    var body: some View {
        HStack(spacing: 10) {
            Text("Screen saver").font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
            Text(screenSaver.status.summary).font(.system(size: 11)).foregroundStyle(foreground.opacity(0.8))
                .lineLimit(1)
                .accessibilityLabel("Screen saver status")
                .accessibilityValue(screenSaver.status.summary)
            Spacer()
            Button(screenSaver.status.action) {
                screenSaver.refresh()
                showingScreenSaver = true
            }
            .controlSize(.small)
            .help("Snow Globe as a screen saver: the snow alone, filling the screen, with no glass and no edge.")
            .popover(isPresented: $showingScreenSaver, arrowEdge: .trailing) { screenSaverPanel }
        }
    }

    /// Install, update or remove the screen saver that travels inside the
    /// app, set its size, and where to switch it on.
    private var screenSaverPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Snow Globe as a screen saver").font(.headline)
            Text("The snow alone, filling the screen: no glass and no edge, fading into black. It shows what this globe shows, for as long as Snow Globe is running; without it, a calm cloud.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(screenSaver.status.detail).font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                switch screenSaver.status {
                case .notInstalled:
                    Button("Install") { screenSaver.install(look: look) }
                        .buttonStyle(.borderedProminent)
                case .otherBuild:
                    Button("Update") { screenSaver.install(look: look) }
                        .buttonStyle(.borderedProminent)
                        .help("Replace the installed copy with the one inside this app.")
                    Button("Remove") { screenSaver.remove() }
                        .help("Move the installed screen saver to the Trash.")
                case .installed:
                    Button("Remove") { screenSaver.remove() }
                        .help("Move the installed screen saver to the Trash.")
                case .blocked, .unavailable:
                    EmptyView()
                }
            }
            if let problem = screenSaver.problem {
                Text(problem).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if screenSaver.status.isInstalled {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Size")
                        Spacer()
                        Text("\(Int((screenSaverScale*100).rounded()))%").monospacedDigit()
                    }
                    .font(.system(size: 11, weight: .medium))
                    Slider(value: $screenSaverScale, in: ScreenSaverSettings.scaleRange)
                        .accessibilityLabel("Screen saver size")
                        .accessibilityValue("\(Int((screenSaverScale*100).rounded())) percent")
                    Text("At 100% the whole cloud fits the height of the screen. Larger sizes run off its edges. It takes the globe's shape, particles, size, idle speed, trails and frame rate. Changes show the next time the screen saver starts.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("To use it, choose Snow Globe in \(ScreenSaverInstaller.settingsPath(macOS: ScreenSaverInstaller.macOS)). If it is not in the list, quit System Settings and open it again.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Open System Settings") { ScreenSaverInstaller.openSystemSettings() }
                        .help("Opens the settings where the screen saver is chosen. Snow Globe changes nothing there; you choose it.")
                }
            }
        }
        .padding(18)
        .frame(width: 400)
    }
}
