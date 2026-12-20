import SwiftUI

/// One line in the controls: a button that installs the screen saver and
/// says whether it is installed, and Options…, which opens its panel.
struct ScreenSaverControls: View {
    @ObservedObject var screenSaver: ScreenSaverControlModel
    @Binding var screenSaverScale: Double
    /// The look to install: the snow as the globe has it.
    let look: ScreenSaverSettings
    let foreground: Color
    let secondary: Color
    @State private var showingScreenSaver = false

    private static let installHelp = "Snow Globe as a screen saver: the snow alone, filling the screen, with no glass and no edge."
    private static let updateHelp = "Replace the installed copy with the one inside this app."

    var body: some View {
        let line = ScreenSaverLine(status: screenSaver.status, problem: screenSaver.problem)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Text("Screen saver").font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
                    .accessibilityHidden(true)
                installButton(line)
                Spacer()
                Button("Options…") {
                    screenSaver.refresh()
                    showingScreenSaver = true
                }
                .controlSize(.small)
                .disabled(!line.optionsEnabled)
                .help("The screen saver's size, where to choose it, and Remove.")
                .accessibilityLabel("Screen saver options")
                .popover(isPresented: $showingScreenSaver, arrowEdge: .trailing) { screenSaverPanel }
            }
            switch line.note {
            case .problem(let problem):
                Text(problem).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .reason(let reason):
                Text(reason).font(.system(size: 11)).foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case nil:
                EmptyView()
            }
        }
        .onChange(of: line.optionsEnabled) { _, enabled in
            if !enabled { showingScreenSaver = false }
        }
    }

    /// Install, Update or Installed; VoiceOver hears the label first, so
    /// that "Installed" is not heard alone.
    @ViewBuilder private func installButton(_ line: ScreenSaverLine) -> some View {
        let button = Button(line.title) {
            if screenSaver.installFromTheLine(look: look) { showingScreenSaver = true }
        }
        .controlSize(.small)
        .disabled(!line.isEnabled)
        .help(screenSaver.status == .otherBuild ? Self.updateHelp : Self.installHelp)
        .accessibilityLabel("Screen saver, \(line.title)")
        if line.isEnabled {
            button.buttonStyle(.borderedProminent)
        } else {
            button
        }
    }

    /// The installed screen saver: Remove, its size, and where to switch it
    /// on. Installing and updating are on the line.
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
                if screenSaver.status.isInstalled {
                    Button("Remove") { screenSaver.remove() }
                        .help("Move the installed screen saver to the Trash.")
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
