import SwiftUI
import SnowGlobe

struct ContentView: View {
    @ObservedObject var model: DemoModel
    @State private var tuning: DemoTuning
    @State private var motion = GlobeMotion()
    /// The app's one desktop capture, shared with the floating globe: two
    /// would run two captures.
    @ObservedObject var desktopGlass: DesktopGlassCapture
    /// The app's one Open at login, shared with the welcome.
    let login: OpenAtLogin
    /// Where the app's icon is, shared with the welcome.
    let icons: IconPlaceChoice
    /// The app's one model of the screen saver, shared with the menu and
    /// the question at start, so that they and the controls never disagree.
    @ObservedObject var screenSaver: ScreenSaverControlModel
    /// The app's menu, which a right-click on the globe opens, floating or here.
    let globeMenu: NSMenu
    /// Called each time the globe has floated onto the screen.
    let globeFloated: () -> Void
    /// Where the floating globe's center goes the first time it floats, if it
    /// has no place remembered (GlobeSurface.firstPanelCenter).
    let firstGlobeCenter: (CGFloat) -> NSPoint?

    init(model: DemoModel, tuning: DemoTuning, desktopGlass: DesktopGlassCapture, login: OpenAtLogin,
         icons: IconPlaceChoice, screenSaver: ScreenSaverControlModel, globeMenu: NSMenu,
         globeFloated: @escaping () -> Void, firstGlobeCenter: @escaping (CGFloat) -> NSPoint? = { _ in nil }) {
        self.model = model
        _tuning = State(initialValue: tuning)
        self.desktopGlass = desktopGlass
        self.login = login
        self.icons = icons
        self.screenSaver = screenSaver
        self.globeMenu = globeMenu
        self.globeFloated = globeFloated
        self.firstGlobeCenter = firstGlobeCenter
    }

    // What the globe shows, as the model has it.
    private var activity: Double { model.globe.effort }
    private var connected: Bool { model.globe.connected }

    private var palette: Palette { Palette(dark: tuning.dark) }
    private var foreground: Color { palette.foreground }
    private var secondary: Color { palette.secondary }
    private var stage: String {
        if !connected { return "AI not connected" }
        switch activity {
        case ..<0.08: return "At rest"
        case ..<0.38: return "Gathering energy"
        case ..<0.72: return "In the flow"
        case ..<0.92: return "Deep in thought"
        default: return "Full spectrum"
        }
    }

    private func tuningSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, readout: String) -> some View {
        VStack(spacing: 7) {
            HStack {
                Text(title).foregroundStyle(secondary).lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
                Text(readout).monospacedDigit().foregroundStyle(foreground.opacity(0.8))
            }
            .font(.system(size: 11, weight: .medium))
            Slider(value: value, in: range)
                .tint(palette.tint)
                .accessibilityLabel("Particle \(title.lowercased())")
                .accessibilityValue(readout)
        }
    }

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("SNOW GLOBE")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .tracking(3.2)
                            .foregroundStyle(foreground)
                        Text("A little atmosphere for a thinking machine.")
                            .font(.system(size: 12))
                            .foregroundStyle(secondary)
                    }
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.65)) { tuning.dark.toggle() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tuning.dark ? "moon.fill" : "sun.max.fill")
                                .font(.system(size: 12))
                            Text(tuning.dark ? "Dark" : "Light")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(foreground.opacity(0.78))
                        .padding(.horizontal, 15).padding(.vertical, 10)
                        .background(foreground.opacity(0.055), in: Capsule())
                        .overlay(Capsule().strokeBorder(foreground.opacity(0.09)))
                    }
                    .buttonStyle(.plain)
                    .help("Switch between light and dark appearance")
                    .accessibilityLabel("Dark appearance")
                    .accessibilityValue(tuning.dark ? "On" : "Off")
                }
                .padding(.horizontal, 36).padding(.top, 33)

                let mirrored = model.globe.mirrored
                GlobeSurface(globe: SnowGlobeView(activity: mirrored.activity, isConnected: mirrored.isConnected,
                                                   configuration: mirrored.configuration(basedOn: tuning.configuration),
                                                   glassBackdrop: desktopGlass.backdrop, motion: motion,
                                                   contextItems: mirrored.items, contextItemsDescription: model.globe.itemsDescription,
                                                   flurries: mirrored.flurries, accent: mirrored.accent,
                                                   isPaused: model.isWatched),
                             isFloating: tuning.floating, menu: globeMenu,
                             glassEffect: tuning.glassEffect,capture: desktopGlass, panelSize: tuning.globeSize,
                             panelResized: { tuning.globeSize = $0 }, floated: globeFloated,
                             firstPanelCenter: firstGlobeCenter)
                    .frame(maxWidth: .infinity, maxHeight: tuning.floating ? 0 : .infinity)
                    .frame(height: tuning.floating ? 0 : nil)
                    .accessibilityLabel("Animated particle snow globe")
                    .accessibilityValue(stage)

                VStack(spacing: 15) {
                    SourceControls(model: model, foreground: foreground, secondary: secondary, login: login, icons: icons)
                    HStack {
                        Toggle("Free-floating globe", isOn: $tuning.floating)
                            .toggleStyle(.switch).controlSize(.small)
                            .font(.system(size: 12, weight: .medium))
                            .help("Move the globe into a borderless desktop overlay and keep this window for controls.")
                        Spacer()
                        Text("Frame rate").font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
                        Picker("Frame rate", selection: $tuning.frameRate) {
                            Text("Display").tag(Int?.none)
                            Text("60").tag(Int?.some(60))
                            Text("30").tag(Int?.some(30))
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 170)
                        .help("Drawing rate. Lower rates save power; the snow moves at the same speed.")
                    }
                    if screenSaver.status != .unavailable {
                        ScreenSaverControls(screenSaver: screenSaver, screenSaverScale: $tuning.screenSaverScale,
                                            look: tuning.screenSaver, foreground: foreground, secondary: secondary)
                    }
                    HStack(alignment: .bottom, spacing: 18) {
                        tuningSlider("Motion sensitivity",value: $tuning.motionSensitivity,range: DemoTuning.motionSensitivityRange,
                                     readout: tuning.motionSensitivity < 0.005 ? "Off" : "\(Int((tuning.motionSensitivity*100).rounded()))%")
                            .help("Drag the globe or its window to stir the particles. Settled snow responds most strongly; AI currents reduce the influence.")
                        Button("Shake globe", systemImage: "hand.draw") { motion.shake() }
                            .controlSize(.small)
                            .disabled(tuning.motionSensitivity < 0.005)
                            .padding(.bottom, 2)
                    }
                    tuningSlider("Glass effect",value: $tuning.glassEffect,range: DemoTuning.glassEffectRange,
                                 readout: tuning.glassEffect < 0.005 ? "Off" : "\(Int((tuning.glassEffect*100).rounded()))%")
                        .accessibilityLabel("Glass effect")
                        .help("Bend particles, trails, and the desktop through curved glass. Desktop refraction needs Screen Recording access. The strongest lensing is near the edge.")
                    if tuning.floating {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text("Glass transparency")
                                Spacer()
                                Text("\(Int((tuning.transparency*100).rounded()))% transparent").monospacedDigit()
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(secondary)
                            Slider(value: $tuning.transparency, in: DemoTuning.transparencyRange)
                                .accessibilityLabel("Glass transparency")
                                .accessibilityValue("\(Int((tuning.transparency*100).rounded())) percent transparent")
                                .help("Adjust the glass tint from solid to clear. Particles and trails stay fully visible, and Glass effect controls refraction independently.")
                            tuningSlider("Globe size", value: $tuning.globeSize,
                                         range: GlobeSurface.smallestPanelSize...GlobeSurface.largestPanelSize(),
                                         readout: "\(Int(tuning.globeSize.rounded())) pt")
                                .help(GlobeSurface.sizeHelp)
                            Text(GlobeSurface.floatingHint)
                                .font(.system(size: 10)).foregroundStyle(secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if tuning.glassEffect > 0.0001 {
                            HStack(spacing: 12) {
                                Text(desktopGlass.message)
                                    .font(.system(size: 11))
                                    .foregroundStyle(desktopGlass.needsAction ? foreground.opacity(0.85) : secondary)
                                    .fixedSize(horizontal: false,vertical: true)
                                Spacer(minLength: 0)
                                if desktopGlass.needsAction {
                                    Button(desktopGlass.state == .permissionNeeded ? "Enable desktop refraction" : "Retry") { desktopGlass.enable() }
                                        .controlSize(.small)
                                        .help("Allow Snow Globe to read screen pixels for live refraction. Nothing is recorded or sent anywhere.")
                                }
                            }
                        }
                    }
                    Divider().overlay(foreground.opacity(0.05))
                    HStack {
                        Button {
                            model.toggleConnection()
                        } label: {
                            Label(connected ? "AI connected" : "AI not connected",
                                  systemImage: connected ? "wifi" : "wifi.slash")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(connected ? Color.green : secondary)
                        }
                        .buttonStyle(.bordered)
                        .disabled(following)
                        .help(connected ? "Simulate disconnecting: particles fall to the bottom." : "Simulate connecting: particles rise into the idle current.")
                        .accessibilityLabel("AI connection")
                        .accessibilityValue(connected ? "Connected" : "Not connected")
                        Spacer()
                        Picker("Flow shape", selection: $tuning.disc) {
                            Text("Ring").tag(false)
                            Text("Disc").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 165)
                        .help("Disc fills the center through 40% effort, then gradually releases particles toward the glass")
                    }

                    contextControls

                    HStack(alignment: .firstTextBaseline) {
                        HStack(spacing: 9) {
                            Circle().fill(connected ? Color(red: 0.43, green: 0.78, blue: 0.91) : Color.gray)
                                .frame(width: 5, height: 5)
                                .shadow(color: .cyan.opacity(tuning.dark ? 0.6 : 0), radius: 5)
                            Text(stage).font(.system(size: 14, weight: .medium))
                        }
                        Spacer()
                        Text("\(Int(activity * 100))")
                            .font(.system(size: 23, weight: .light, design: .rounded))
                            .monospacedDigit()
                        Text("%")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(secondary)
                    }
                    .foregroundStyle(foreground.opacity(0.88))

                    Slider(value: $model.effort, in: GlobeDisplay.effortRange)
                        .disabled(!connected || following)
                        .tint(tuning.dark ? Color(red: 0.60, green: 0.77, blue: 0.85)
                                  : Color(red: 0.28, green: 0.47, blue: 0.57))
                        .accessibilityLabel("AI activity")
                        .accessibilityValue("\(Int(activity * 100)) percent")

                    HStack {
                        Text("IDLE")
                        Spacer()
                        Text("ACTIVITY")
                        Spacer()
                        Text("MAX EFFORT")
                    }
                    .font(.system(size: 9, weight: .medium))
                    .tracking(1.8)
                    .foregroundStyle(secondary)

                    HStack(spacing: 20) {
                        tuningSlider("Particles", value: Binding(
                            get: { log10(tuning.particleLimit) },
                            set: { tuning.particleLimit = pow(10,$0).rounded().clamped(to: DemoTuning.particleLimitRange) }
                        ), range: log10(DemoTuning.particleLimitRange.lowerBound)...log10(DemoTuning.particleLimitRange.upperBound),
                                     readout: Int(tuning.particleLimit.rounded()).formatted())
                            .help("Particle limit at full effort. Lower effort admits fewer particles. The slider gives extra precision to small counts.")
                            .disabled(!connected)
                        tuningSlider("Size", value: $tuning.particleSize, range: DemoTuning.particleSizeRange,
                                     readout: String(format: "%.2f×", tuning.particleSize))
                    }
                    .padding(.top, 3)

                    HStack(spacing: 20) {
                        tuningSlider("Idle speed", value: $tuning.idleSpeed, range: DemoTuning.idleSpeedRange,
                                     readout: String(format: "%.2f×", tuning.idleSpeed))
                            .help("Minimum movement speed. 1× is the original idle pace; blends smoothly into activity-driven motion.")
                        tuningSlider("Trail length", value: $tuning.trailLength, range: DemoTuning.trailLengthRange,
                                     readout: tuning.trailLength < 0.005 ? "Off" : "\(Int((tuning.trailLength * 100).rounded()))%")
                            .help("How long a trail each particle draws. Zero turns trails off.")
                    }
                }
                .padding(.horizontal, 27).padding(.vertical, 24)
                .background(foreground.opacity(tuning.dark ? 0.027 : 0.035), in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(foreground.opacity(0.07)))
                .frame(maxWidth: 560)
                .padding(.horizontal, 36)
                .padding(.top, tuning.floating ? 24 : 0)
                .padding(.bottom, 30)
            }
            .modifier(ScrollsWhenShort(leastHeight: GlobeSurface.controlsMinimumHeight))
        }
        .frame(minWidth: 540, minHeight: GlobeSurface.controlsWindowMinimumHeight)
        .preferredColorScheme(tuning.dark ? .dark : .light)
        .onChange(of: tuning.dark) { _, value in
            // The welcome has the controls' appearance.
            for window in [NSApp.controlsWindow, NSApp.welcomeWindow] {
                window?.appearance = NSAppearance(named: value ? .darkAqua : .aqua)
            }
        }
        .onChange(of: desktopGlass.state) { _, _ in writeWindowInfo() }
        // A change made in System Settings while the app runs shows on return.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenSaver.refresh()   // the Screen Savers folder can change too
        }
        .onChange(of: tuning) { _, value in
            TuningSaver.shared.schedule(value)
            screenSaver.look = value.screenSaver
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now()+1) { writeWindowInfo() }
        }
    }

    private var pendingFiles: Int { model.globe.items.filter { $0.state == .pending }.count }

    /// Simulates files dropped into the chat, then sent with the user's turn.
    private var contextControls: some View {
        HStack(spacing: 8) {
            Button("Attach file", systemImage: "doc.badge.plus") {
                model.attachFile()
            }
            .help("Add a file the agent can see. Up to six appear as large particles.")
            Button("Remove", systemImage: "minus.circle") {
                model.removeFile()
            }
            .disabled(pendingFiles == 0)
            .help("Delete the most recent attached file. Its particle fades out.")
            Button("Send", systemImage: "paperplane") {
                model.sendFiles()
            }
            .disabled(pendingFiles == 0)
            .help("Complete the turn. Each file's particle breaks up into the stream.")
            Spacer()
            Text(model.source.pendingLine(pendingFiles))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(secondary)
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
        .disabled(following)
    }

    /// True while the globe follows Claude; the manual controls then show
    /// the live values and cannot be changed.
    private var following: Bool { model.source != .manual }

    /// Opt-in local QA metadata; never writes captured screen pixels.
    private func writeWindowInfo() {
        guard let path = LaunchOptions.current.value("--window-info"),
              let window = NSApp.controlsWindow else { return }
        var info: [String: Any] = ["windowNumber": window.windowNumber,
                                  "width": window.frame.width, "height": window.frame.height,
                                  "minWidth": window.contentMinSize.width, "minHeight": window.contentMinSize.height,
                                  "desktopRefraction": desktopGlass.message,
                                  "screenAccess": CGPreflightScreenCaptureAccess(),
                                  "launchProblems": LaunchOptions.current.problems,
                                  "controlsVisible": window.isVisible, "appActive": NSApp.isActive]
        if let panel = NSApp.floatingGlobeWindow {
            info["floatingWindowNumber"] = panel.windowNumber
            info["floatingVisible"] = panel.isVisible
        }
        if let data = try? JSONSerialization.data(withJSONObject: info, options: .prettyPrinted) {
            try? data.write(to: URL(fileURLWithPath: path),options: .atomic)
        }
    }
}

/// Keeps the content at least `leastHeight` high, and as high as the window
/// when that is taller, so an embedded globe takes what the controls leave.
/// In a window shorter than that, as on a small screen, the content scrolls
/// instead of being cut off.
private struct ScrollsWhenShort: ViewModifier {
    let leastHeight: CGFloat

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            ScrollView(.vertical) {
                content.frame(minHeight: max(proxy.size.height, leastHeight))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
