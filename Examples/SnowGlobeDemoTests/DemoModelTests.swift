import Combine
import SwiftUI
import XCTest
@testable import SnowGlobe

/// The app's model: the choice of source, Claude's monitor and what the globe
/// shows, tested with a fake source, settings of the tests' own and a mirror
/// that publishes only to the test.
@MainActor
final class DemoModelTests: XCTestCase {
    // MARK: The choice of source

    private func model(_ chosen: ActivitySource, claude: FakeSource, defaults: UserDefaults? = nil) -> DemoModel {
        DemoModel(source: chosen, claude: ClaudeActivityMonitor(source: claude), defaults: defaults, mirror: nil)
    }

    func testTheChoicesAreManualAndClaude() {
        XCTAssertEqual(ActivitySource.allCases.map(\.rawValue), ["manual", "claude"])
        XCTAssertEqual(ActivitySource.allCases.map(\.title), ["Manual", "Claude"])
    }

    /// The source to start with: the launch option's, else the remembered
    /// one, else Manual. A remembered name that is not a choice (such as
    /// "chatgpt") counts as none.
    func testTheSourceToStartWith() {
        XCTAssertEqual(DemoModel.chosenSource(launchOption: nil, remembered: nil), .manual)
        XCTAssertEqual(DemoModel.chosenSource(launchOption: nil, remembered: "claude"), .claude)
        XCTAssertEqual(DemoModel.chosenSource(launchOption: "manual", remembered: "claude"), .manual)
        XCTAssertEqual(DemoModel.chosenSource(launchOption: "claude", remembered: "manual"), .claude)
        XCTAssertEqual(DemoModel.chosenSource(launchOption: nil, remembered: "chatgpt"), .manual)
        XCTAssertEqual(DemoModel.chosenSource(launchOption: nil, remembered: "robot"), .manual)
    }

    func testWithManualChosenNothingRuns() {
        let claude = FakeSource()
        let model = model(.manual, claude: claude)
        XCTAssertFalse(claude.running, "With Manual chosen Claude's source runs")
        XCTAssertNil(model.monitor)
    }

    func testWithClaudeChosenItsMonitorRuns() {
        let claude = FakeSource()
        let model = model(.claude, claude: claude)
        XCTAssertTrue(claude.running)
        XCTAssertTrue(model.monitor === model.claude)
        XCTAssertEqual(model.claude.state.summary, "Looking for Claude…")
    }

    /// Choosing another source stops Claude's, and it forgets what it saw:
    /// choosing it again starts from nothing.
    func testSwitchingAwayStopsClaudeAndItForgets() {
        let claude = FakeSource()
        let model = model(.manual, claude: claude)
        model.source = .claude
        XCTAssertTrue(claude.running)
        claude.send(snapshot([session("a", .waiting)]))
        XCTAssertEqual(model.claude.state.contextItems.map(\.id), ["claude-1"])
        model.source = .manual
        XCTAssertFalse(claude.running, "Choosing Manual left Claude's source running")
        XCTAssertNil(model.monitor)
        XCTAssertEqual(model.claude.state, .initial)
        claude.send(snapshot([session("a", .waiting)]))
        XCTAssertEqual(model.claude.state, .initial, "A source not chosen was heard")
        model.source = .claude
        XCTAssertTrue(claude.running)
        XCTAssertEqual(model.claude.state, .initial)
    }

    func testTheLineUnderSendSaysWhatThePendingItemsAre() {
        XCTAssertEqual(ActivitySource.manual.pendingLine(0), "0 files attached")
        XCTAssertEqual(ActivitySource.manual.pendingLine(1), "1 file attached")
        XCTAssertEqual(ActivitySource.manual.pendingLine(3), "3 files attached")
        XCTAssertEqual(ActivitySource.claude.pendingLine(0), "0 particles")
        XCTAssertEqual(ActivitySource.claude.pendingLine(1), "1 particle")
        XCTAssertEqual(ActivitySource.claude.pendingLine(3), "3 particles")
    }

    func testTheChoiceIsRemembered() throws {
        let defaults = try scratchSettings().defaults
        let model = model(.manual, claude: FakeSource(), defaults: defaults)
        model.source = .claude
        XCTAssertEqual(defaults.string(forKey: DemoModel.sourceKey), "claude")
        model.source = .manual
        XCTAssertEqual(defaults.string(forKey: DemoModel.sourceKey), "manual")
    }

    /// The setting to differentiate without color is off when nothing is
    /// remembered, remembered under its own key, read back by the next
    /// model and given to its monitor; nothing is written while resetting.
    func testTheSettingToDifferentiateWithoutColorIsRemembered() throws {
        let defaults = try scratchSettings().defaults
        let first = model(.claude, claude: FakeSource(), defaults: defaults)
        XCTAssertFalse(first.differentiatesWithoutColor, "On with nothing remembered")
        XCTAssertFalse(first.claude.differentiatesWithoutColor)
        first.differentiatesWithoutColor = true
        XCTAssertEqual(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey) as? Bool, true)
        XCTAssertEqual(defaults.string(forKey: DemoModel.sourceKey), nil, "The setting wrote the source's key")
        let next = model(.manual, claude: FakeSource(), defaults: defaults)
        XCTAssertTrue(next.differentiatesWithoutColor, "Not read back")
        XCTAssertTrue(next.claude.differentiatesWithoutColor, "Read back, and not given to the monitor")
        next.differentiatesWithoutColor = false
        XCTAssertEqual(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey) as? Bool, false)
        XCTAssertFalse(model(.claude, claude: FakeSource(), defaults: defaults).differentiatesWithoutColor)

        DemoSettings.isResetting = true
        defer { DemoSettings.isResetting = false }
        next.differentiatesWithoutColor = true
        XCTAssertEqual(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey) as? Bool, false,
                       "Written while resetting")
    }

    /// A Mac whose "Differentiate without color" the test sets; word of a
    /// change comes through a center of the test's own, never the system's.
    private final class FakeMac {
        var on: Bool
        let center = NotificationCenter()
        init(_ on: Bool) { self.on = on }
        var options: MacDisplayOptions { MacDisplayOptions(differentiatesWithoutColor: { [unowned self] in self.on }, center: center) }
        func set(_ on: Bool) {
            self.on = on
            center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        }
    }

    private func model(_ chosen: ActivitySource, claude: FakeSource, defaults: UserDefaults?, mac: FakeMac) -> DemoModel {
        DemoModel(source: chosen, claude: ClaudeActivityMonitor(source: claude), defaults: defaults, mirror: nil, mac: mac.options)
    }

    /// With nothing remembered the setting is the Mac's own, given to the
    /// monitor, and following it writes nothing.
    func testWithNothingRememberedTheSettingIsTheMacs() throws {
        let defaults = try scratchSettings().defaults
        let on = model(.claude, claude: FakeSource(), defaults: defaults, mac: FakeMac(true))
        XCTAssertTrue(on.differentiatesWithoutColor, "The Mac's setting was not taken")
        XCTAssertTrue(on.claude.differentiatesWithoutColor, "The Mac's setting was not given to the monitor")
        XCTAssertNil(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey), "Following the Mac wrote the setting")
        let off = model(.claude, claude: FakeSource(), defaults: defaults, mac: FakeMac(false))
        XCTAssertFalse(off.differentiatesWithoutColor)
        XCTAssertFalse(off.claude.differentiatesWithoutColor)
        XCTAssertNil(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey))
    }

    /// While nothing is remembered a change of the Mac's setting is
    /// followed, both ways, given to the monitor and shown at its next
    /// reading, and nothing is written.
    func testTheMacsChangesAreFollowedWhileNothingIsRemembered() throws {
        let defaults = try scratchSettings().defaults
        let mac = FakeMac(false)
        let source = FakeSource()
        let model = model(.claude, claude: source, defaults: defaults, mac: mac)
        source.send(snapshot([session("a", .busy)]))
        source.send(snapshot([session("a", .idle)]))
        XCTAssertEqual(model.globe.items.map(\.form), [.large], "Precondition: a finished session")

        mac.set(true)
        XCTAssertTrue(model.differentiatesWithoutColor, "The Mac's change to on was not followed")
        XCTAssertTrue(model.claude.differentiatesWithoutColor, "The Mac's change to on did not reach the monitor")
        source.send(snapshot([session("a", .idle)]))
        XCTAssertEqual(model.globe.items.map(\.form), [.ring], "The Mac's change to on did not reach the globe")

        mac.set(false)
        XCTAssertFalse(model.differentiatesWithoutColor, "The Mac's change to off was not followed")
        XCTAssertFalse(model.claude.differentiatesWithoutColor, "The Mac's change to off did not reach the monitor")
        source.send(snapshot([session("a", .idle)]))
        XCTAssertEqual(model.globe.items.map(\.form), [.large])
        XCTAssertNil(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey), "Following the Mac wrote the setting")
    }

    /// Thrown in the app, the setting is remembered and given to the
    /// monitor, and later changes of the Mac's are ignored, also by the next
    /// model; Reset Settings forgets it, and the Mac is followed again.
    func testAChoiceInTheAppIsRememberedAndTheMacIsNoLongerFollowed() throws {
        let (defaults, domain) = try scratchSettings()
        let mac = FakeMac(false)
        let model = model(.claude, claude: FakeSource(), defaults: defaults, mac: mac)
        model.differentiatesWithoutColor = true
        XCTAssertEqual(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey) as? Bool, true, "The choice was not remembered")
        XCTAssertTrue(model.claude.differentiatesWithoutColor)
        mac.set(true)
        mac.set(false)
        XCTAssertTrue(model.differentiatesWithoutColor, "The Mac's change was followed after a choice in the app")
        XCTAssertTrue(model.claude.differentiatesWithoutColor, "The Mac's change reached the monitor after a choice in the app")
        XCTAssertEqual(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey) as? Bool, true)

        model.differentiatesWithoutColor = false
        XCTAssertFalse(model.claude.differentiatesWithoutColor, "The app's change did not reach the monitor")
        mac.set(true)
        XCTAssertFalse(model.differentiatesWithoutColor, "The Mac's change was followed after a choice in the app")
        XCTAssertEqual(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey) as? Bool, false)

        let next = self.model(.claude, claude: FakeSource(), defaults: defaults, mac: mac)
        XCTAssertFalse(next.differentiatesWithoutColor, "The next start asked the Mac over the remembered choice")
        mac.set(false)
        mac.set(true)
        XCTAssertFalse(next.differentiatesWithoutColor, "The next start followed the Mac over the remembered choice")

        DemoSettings.reset(defaults, domain: domain)
        let afterReset = self.model(.claude, claude: FakeSource(), defaults: defaults, mac: mac)
        XCTAssertTrue(afterReset.differentiatesWithoutColor, "After Reset Settings the Mac is not followed")
        mac.set(false)
        XCTAssertFalse(afterReset.differentiatesWithoutColor)
    }

    /// The welcome's pages, drawn and taken away again (in no window), write
    /// nothing, and the Mac is still followed; the switch sets the model's
    /// setting, and only that writes the choice and ends the following.
    func testTheWelcomeWritesNothingUntilItsSwitchIsFlipped() throws {
        let (defaults, domain) = try scratchSettings()
        let mac = FakeMac(false)
        let model = model(.claude, claude: FakeSource(), defaults: defaults, mac: mac)
        let login = OpenAtLogin(item: .standIn)
        let icons = IconPlaceChoice(defaults: defaults)
        let pages = WelcomePages(model: model, pager: WelcomePager(defaults: defaults), login: login, icons: icons,
                                 screenSaver: .standIn, done: {})
        var host: NSHostingView<WelcomePages>? = NSHostingView(rootView: pages)
        host?.frame = NSRect(origin: .zero, size: host?.fittingSize ?? .zero)
        host?.layoutSubtreeIfNeeded()
        XCTAssertNil(host?.window)
        XCTAssertGreaterThan(host?.fittingSize.height ?? 0, 300, "The pages were not drawn")
        host = nil
        XCTAssertTrue((defaults.persistentDomain(forName: domain) ?? [:]).isEmpty, "Showing the pages wrote a setting")
        mac.set(true)
        XCTAssertTrue(model.differentiatesWithoutColor, "Showing the pages ended the following of the Mac")

        WelcomeSwitch.differentiateWithoutColor.isOn(model: model, login: login, icons: icons).wrappedValue = false
        XCTAssertEqual(defaults.object(forKey: DemoModel.differentiatesWithoutColorKey) as? Bool, false)
        mac.set(true)
        XCTAssertFalse(model.differentiatesWithoutColor, "The Mac was followed after the switch was flipped")
    }

    /// Remembered off, the setting is off whatever the Mac's says.
    func testRememberedOffWithTheMacsOnIsOff() throws {
        let defaults = try scratchSettings().defaults
        defaults.set(false, forKey: DemoModel.differentiatesWithoutColorKey)
        let model = model(.claude, claude: FakeSource(), defaults: defaults, mac: FakeMac(true))
        XCTAssertFalse(model.differentiatesWithoutColor, "The Mac's setting was taken over the remembered choice")
        XCTAssertFalse(model.claude.differentiatesWithoutColor)
    }

    func testTheLaunchOptionOffersThePickersChoices() {
        guard case .choice(let names) = LaunchOptions.valueFlags["--activity-source"] else {
            return XCTFail("--activity-source is not a choice")
        }
        XCTAssertEqual(names, ActivitySource.allCases.map(\.rawValue), "The launch option does not offer the picker's choices")
    }

    // MARK: The key in the controls

    /// A glyph's color as Display P3 components, 0 to 255, and the hue,
    /// saturation and value of its light (linear) form.
    private func components(_ sign: Sign, dark: Bool) throws -> (p3: [Double], hue: Double, saturation: Double, value: Double) {
        let color = try XCTUnwrap(NSColor(sign.color(dark: dark)).usingColorSpace(.displayP3))
        let p3 = [color.redComponent, color.greenComponent, color.blueComponent].map { Double($0) }
        let linear = p3.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let high = linear.max()!, low = linear.min()!, span = high - low
        var hue: Double
        if high == linear[0] { hue = (linear[1] - linear[2]) / span } else if high == linear[1] {
            hue = 2 + (linear[2] - linear[0]) / span
        } else { hue = 4 + (linear[0] - linear[1]) / span }
        hue = (hue / 6 + 1).truncatingRemainder(dividingBy: 1)
        return (p3.map { $0 * 255 }, hue, span / high, high)
    }

    /// The key's glyphs take the globe's hues (ClaudeLook), written once. In
    /// the dark appearance they are, to within two levels, the colors a
    /// particle of each kind shows in the globe, read from its frames (a
    /// bead's from the shader's own arithmetic, a bead being too small to
    /// read off); in the light one the globe's pigment for a large
    /// particle, fully saturated, at a value it gives one (0.62 to 0.86), the
    /// bead's darker.
    func testTheKeysColorsAreTheGlobesHues() throws {
        let shownInTheGlobe: [Sign: [Double]] = [.working: [158, 212, 255], .needsYou: [243, 211, 144], .finished: [151, 250, 212]]
        let hues: [Sign: Float] = [.working: ClaudeLook.workingHue, .needsYou: ClaudeLook.needsYouHue,
                                   .finished: ClaudeLook.finishedHue]
        for sign in Sign.allCases {
            let dark = try components(sign, dark: true)
            for (got, wanted) in zip(dark.p3, shownInTheGlobe[sign]!) {
                XCTAssertEqual(got, wanted, accuracy: 2, "\(sign) in the dark appearance: \(dark.p3)")
            }
            let light = try components(sign, dark: false)
            // The dark bead's gain takes its blue past full, which is cut
            // off, as in the globe, and turns its hue a little.
            let shown = sign == .working ? [("light", light.hue)] : [("dark", dark.hue), ("light", light.hue)]
            for (name, hue) in shown {
                XCTAssertEqual(hue, Double(hues[sign]!), accuracy: 0.006, "\(sign) in the \(name) appearance is not the globe's hue")
            }
            XCTAssertEqual(light.saturation, 1, accuracy: 0.001, "\(sign) in the light appearance")
            let largeValue = sign == .working ? light.value / 0.55 : light.value
            XCTAssertTrue((0.62...0.86).contains(largeValue), "\(sign) in the light appearance: value \(light.value)")
        }
    }

    /// The key's help says what the row does not show, for the mode in force.
    func testTheKeysHelpFollowsTheMode() {
        XCTAssertEqual(Sign.help(differentiatingWithoutColor: false), "Working: a small blue bead. Needs you: amber, pulsing. Finished: mint, steady. The harder Claude works, the more snow flies. For a few seconds after a change, flecks of snow take its color. Violet in the crossing rings: sub-agents at work.")
        XCTAssertEqual(Sign.help(differentiatingWithoutColor: true), "Working: a small bead. Needs you: solid, with a ripple. Finished: an open ring. The harder Claude works, the more snow flies. After a change, one wide ripple leaves the session's particle, or the middle of the globe. A session's sub-agents at work are small dots behind its particle, up to four.")
        XCTAssertEqual(Sign.switchHelp, "Show what the globe says by shape as well as color: a session that needs you sends out a ripple, one that has finished is an open ring, a change sends one wide ripple, and sub-agents are dots behind their session's particle. The colors stay. Follows the setting of the same name in System Settings › Accessibility › Display until you change it here.")
        XCTAssertEqual(Sign.allCases.map(\.name), ["Working", "Needs you", "Finished"])
    }

    // MARK: What the globe shows

    private var center = NotificationCenter()
    private var clock: TimeInterval = 500
    /// What the model's mirror published.
    private var posted: [String] = []

    override func setUp() async throws {
        center = NotificationCenter()
        clock = 500
        posted = []
    }

    /// A mirror that listens and publishes only through the test's own
    /// center, on the test's own clock, and is not started.
    private func mirror() -> GlobeMirrorPublisher {
        GlobeMirrorPublisher(center: center, post: { [unowned self] in self.posted.append($0) },
                             now: { [unowned self] in self.clock },
                             leaveAppNap: { NSObject() }, allowAppNap: { _ in }, log: { _ in })
    }

    private func model(_ chosen: ActivitySource, monitor: ClaudeActivityMonitor, mirror: GlobeMirrorPublisher? = nil,
                       globe: GlobeDisplay = GlobeDisplay()) -> DemoModel {
        DemoModel(source: chosen, claude: monitor, defaults: nil, mirror: mirror, globe: globe)
    }

    /// A screen saver posts that it is watching (as the tests play it).
    private func screenSaverAsks() { center.post(name: GlobeMirror.watching, object: nil) }

    /// What the globe shows for this state of Claude's monitor.
    private func display(_ state: ClaudeGlobeState) -> GlobeDisplay {
        GlobeDisplay(effort: Double(state.activity), connected: state.connected, items: state.contextItems,
                     flurries: state.flurries, accent: state.accent, itemsDescription: state.summary,
                     snowSaturation: ClaudeLook.snowSaturation)
    }

    func testTheGlobeAtLaunch() {
        func launch(_ arguments: String...) -> GlobeDisplay {
            GlobeDisplay.atLaunch(LaunchOptions(["/path/to/Snow Globe"] + arguments))
        }
        XCTAssertEqual(launch(), GlobeDisplay(effort: 0, connected: true, items: []))
        XCTAssertEqual(launch("--preview-activity", "0.4"), GlobeDisplay(effort: 0.4, connected: true, items: []))
        XCTAssertEqual(launch("--preview-activity", "1.7").effort, 1)
        XCTAssertEqual(launch("--preview-activity", "-0.5").effort, 0)
        XCTAssertEqual(launch("--disconnected"), GlobeDisplay(effort: 0, connected: false, items: []))
        XCTAssertEqual(GlobeDisplay(), launch(), "The model's own start is the plain launch")
    }

    /// With Manual chosen nothing Claude's monitor shows is taken: neither its
    /// "Looking for Claude…" while it is stopped nor a reading.
    func testWithManualChosenTheMonitorIsIgnored() {
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source)
        monitor.start()
        source.send(snapshot([session("a", .busy)]))
        let start = GlobeDisplay(effort: 0.3, connected: true, items: [])
        let model = model(.manual, monitor: monitor, globe: start)
        XCTAssertEqual(monitor.state, .initial, "Precondition: choosing Manual stopped the monitor")
        XCTAssertEqual(model.globe, start, "The stopped monitor's state was taken at the start")
        // The monitor runs again behind the model's back: still ignored.
        monitor.start()
        source.send(snapshot([session("a", .busy), session("b", .waiting)]))
        XCTAssertTrue(monitor.state.connected, "Precondition: the monitor has something to say")
        XCTAssertEqual(model.globe, start, "A reading was taken while Manual is chosen")
    }

    /// With Claude chosen the globe shows the monitor's state from the start,
    /// and each reading whole.
    func testWithClaudeChosenTheGlobeShowsEachReadingWhole() {
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source)
        let model = model(.claude, monitor: monitor)
        XCTAssertEqual(model.globe, GlobeDisplay(effort: 0, connected: false, items: [], itemsDescription: "Looking for Claude…",
                                                 snowSaturation: ClaudeLook.snowSaturation),
                       "Looking for Claude: not connected")
        source.send(snapshot([session("a", .busy), session("b", .busy)], writing: 3))
        XCTAssertGreaterThan(model.globe.effort, 0)
        XCTAssertEqual(model.globe, display(monitor.state))
        source.send(snapshot([session("a", .idle), session("b", .waiting)]))
        XCTAssertEqual(model.globe.items.map(\.id), ["claude-2", "claude-1"])
        XCTAssertEqual(model.globe, display(monitor.state))
        source.send(snapshot([]))
        XCTAssertEqual(model.globe, GlobeDisplay(effort: 0, connected: false, items: [], itemsDescription: "No Claude sessions",
                                                 snowSaturation: ClaudeLook.snowSaturation))
    }

    func testChoosingManualKeepsTheEffortAndTheConnectionAndDropsTheParticles() {
        let source = FakeSource()
        let monitor = ClaudeActivityMonitor(source: source)
        let model = model(.claude, monitor: monitor)
        source.send(snapshot([session("a", .busy)]))
        source.send(snapshot([session("a", .waiting), session("b", .busy)]))
        let following = model.globe
        XCTAssertTrue(following.connected)
        XCTAssertGreaterThan(following.effort, 0)
        XCTAssertFalse(following.items.isEmpty)
        model.source = .manual
        XCTAssertEqual(model.globe, GlobeDisplay(effort: following.effort, connected: true, items: []))
    }

    func testChoosingClaudeDropsTheParticlesAndKeepsTheRestUntilTheFirstReading() {
        let source = FakeSource()
        let model = model(.manual, monitor: ClaudeActivityMonitor(source: source),
                          globe: GlobeDisplay(effort: 0.6, connected: true, items: []))
        model.attachFile()
        model.source = .claude
        XCTAssertEqual(model.globe, GlobeDisplay(effort: 0.6, connected: true, items: [], snowSaturation: ClaudeLook.snowSaturation),
                       "Before the first reading only the particles go, and the snow is quieter")
        source.send(snapshot([session("a", .idle, changed: Date())]))
        XCTAssertEqual(model.globe, display(model.claude.state))
        XCTAssertEqual(model.globe.effort, 0)
    }

    func testChoosingTheSourceAlreadyChosenChangesNothing() {
        let model = model(.manual, monitor: ClaudeActivityMonitor(source: FakeSource()),
                          globe: GlobeDisplay(effort: 0.6, connected: true, items: []))
        model.attachFile()
        let before = model.globe
        var changes = 0
        let counting = model.$globe.dropFirst().sink { _ in changes += 1 }
        model.source = .manual
        XCTAssertEqual(model.globe, before)
        XCTAssertEqual(changes, 0)

        let source = FakeSource()
        let following = self.model(.claude, monitor: ClaudeActivityMonitor(source: source))
        source.send(snapshot([session("a", .busy)]))
        source.send(snapshot([session("a", .idle)]))
        let shown = following.globe
        XCTAssertFalse(shown.items.isEmpty)
        following.source = .claude
        XCTAssertEqual(following.globe, shown)
        counting.cancel()
    }

    /// While Claude is chosen the snow's own colors are turned down, from
    /// the moment it is chosen (also at the start, before the first
    /// reading); with Manual they are the snow's own. The mirror is given
    /// the same.
    func testTheSnowIsQuieterWhileClaudeIsChosen() {
        let mirror = mirror()
        let following = model(.claude, monitor: ClaudeActivityMonitor(source: FakeSource()), mirror: mirror)
        XCTAssertEqual(following.globe.snowSaturation, ClaudeLook.snowSaturation, "Not quieter from the start")
        XCTAssertEqual(following.globe.mirrored.snowSaturation, ClaudeLook.snowSaturation)
        screenSaverAsks()
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last)?.snowSaturation, ClaudeLook.snowSaturation,
                       "The screen saver was not told")
        following.source = .manual
        XCTAssertEqual(following.globe.snowSaturation, 1)
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last)?.snowSaturation, 1)
        following.source = .claude
        XCTAssertEqual(following.globe.snowSaturation, ClaudeLook.snowSaturation)
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last)?.snowSaturation, ClaudeLook.snowSaturation)

        let manual = model(.manual, monitor: ClaudeActivityMonitor(source: FakeSource()),
                           globe: GlobeDisplay(effort: 0.2, connected: true, items: [], snowSaturation: 0.5))
        XCTAssertEqual(manual.globe.snowSaturation, 1, "The source decides it, not the display the model starts with")
        manual.attachFile()
        XCTAssertEqual(manual.globe.snowSaturation, 1)
        XCTAssertEqual(ClaudeLook.snowSaturation, 0)
    }

    /// The setting to differentiate without color reaches the globe's
    /// items and the screen saver at the monitor's next reading, both ways.
    func testTheSettingReachesTheGlobeAndTheMirrorAtTheNextReading() throws {
        let source = FakeSource()
        let model = model(.claude, monitor: ClaudeActivityMonitor(source: source), mirror: mirror())
        screenSaverAsks()
        let sessions = [session("a", .waiting), session("b", .idle)]
        source.send(snapshot([session("a", .busy), session("b", .busy)]))
        source.send(snapshot(sessions))
        XCTAssertEqual(model.globe.items.map(\.emphasis), [.attention, .normal])
        XCTAssertEqual(model.globe.items.map(\.form), [.large, .large])

        model.differentiatesWithoutColor = true
        source.send(snapshot(sessions))
        XCTAssertEqual(model.globe.items.map(\.emphasis), [.attentionWithRipple, .normal], "Switched on, the globe was not told")
        XCTAssertEqual(model.globe.items.map(\.form), [.large, .ring])
        let told = try XCTUnwrap(GlobeMirrorState(encoded: posted.last))
        XCTAssertEqual(told.items, model.globe.items, "Switched on, the screen saver was not told")

        model.differentiatesWithoutColor = false
        source.send(snapshot(sessions))
        XCTAssertEqual(model.globe.items.map(\.emphasis), [.attention, .normal], "Switched off, the globe was not told")
        XCTAssertEqual(model.globe.items.map(\.form), [.large, .large])
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last)?.items, model.globe.items, "Switched off, the screen saver was not told")
    }

    /// With Manual chosen an attached file is the large particle it always
    /// is, whatever the setting.
    func testWithManualAnAttachedFileIsALargeParticleWhateverTheSetting() {
        for setting in [false, true] {
            let model = model(.manual, monitor: ClaudeActivityMonitor(source: FakeSource()))
            model.differentiatesWithoutColor = setting
            model.attachFile()
            XCTAssertEqual(model.globe.items, [SnowGlobeContextItem(id: "file-1")], "Setting \(setting)")
            model.source = .claude
            model.source = .manual
            model.attachFile()
            XCTAssertEqual(model.globe.items, [SnowGlobeContextItem(id: "file-2")], "Setting \(setting), after Claude was chosen")
        }
    }

    /// The monitor's flurries reach the globe and the mirror; a change of
    /// source empties them, and Manual's controls make none.
    func testTheMonitorsFlurriesReachTheGlobeAndTheMirrorAndManualHasNone() {
        let source = FakeSource()
        let model = model(.claude, monitor: ClaudeActivityMonitor(source: source), mirror: mirror())
        screenSaverAsks()
        source.send(snapshot([session("a", .idle)]))
        source.send(snapshot([session("a", .busy)]))
        let flurries = model.claude.state.flurries
        XCTAssertEqual(flurries.map(\.hue), [ClaudeLook.workingHue], "Precondition: a session started work")
        XCTAssertEqual(model.globe.flurries, flurries, "The globe was not given the monitor's flurries")
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last)?.flurries, flurries, "The screen saver was not told")

        model.source = .manual
        XCTAssertEqual(model.globe.flurries, [], "Choosing Manual kept Claude's flurries")
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last)?.flurries, [])
        model.effort = 0.7
        model.attachFile()
        model.sendFiles()
        model.toggleConnection()
        XCTAssertEqual(model.globe.flurries, [], "Manual's controls made a flurry")
    }

    /// The monitor's accent reaches the globe and the mirror; a change of
    /// source removes it, and Manual's controls make none.
    func testTheMonitorsAccentReachesTheGlobeAndTheMirrorAndManualHasNone() {
        let source = FakeSource()
        let model = model(.claude, monitor: ClaudeActivityMonitor(source: source), mirror: mirror())
        screenSaverAsks()
        var helping = snapshot([session("a", .busy)], writing: 4)
        helping.helpersWriting = 3
        source.send(helping)
        let accent = SnowGlobeAccent(hue: ClaudeLook.helpersHue, share: 0.75)
        XCTAssertEqual(model.claude.state.accent, accent, "Precondition: sub-agents at work")
        XCTAssertEqual(model.globe.accent, accent, "The globe was not given the monitor's accent")
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last)?.accent, accent, "The screen saver was not told")

        model.source = .manual
        XCTAssertNil(model.globe.accent, "Choosing Manual kept Claude's accent")
        XCTAssertNil(GlobeMirrorState(encoded: posted.last)?.accent)
        model.effort = 0.7
        model.attachFile()
        model.toggleConnection()
        XCTAssertNil(model.globe.accent, "Manual's controls made an accent")
    }

    /// While Claude is chosen assistive technology is told what the monitor's
    /// summary says the particles are; Manual's particles are files and need
    /// no words, also after Claude was chosen.
    func testTheGlobeIsDescribedByTheMonitorsSummaryAndManualsIsNot() {
        let source = FakeSource()
        let model = model(.claude, monitor: ClaudeActivityMonitor(source: source))
        source.send(snapshot([session("a", .busy), session("b", .waiting)]))
        XCTAssertEqual(model.globe.itemsDescription, model.claude.state.summary)
        XCTAssertEqual(model.globe.itemsDescription, "2 sessions, 1 working, 1 needs you")
        source.send(snapshot([session("a", .idle), session("b", .waiting)]))
        XCTAssertEqual(model.globe.itemsDescription, model.claude.state.summary, "The description did not follow the summary")
        XCTAssertEqual(model.globe.itemsDescription, "2 sessions, 0 working, 1 needs you, 1 finished")

        model.source = .manual
        XCTAssertNil(model.globe.itemsDescription, "Choosing Manual kept Claude's description")
        model.attachFile()
        XCTAssertNil(model.globe.itemsDescription)
        XCTAssertNil(self.model(.manual, monitor: ClaudeActivityMonitor(source: FakeSource())).globe.itemsDescription)
    }

    /// The words go to the globe, not to the screen saver: a reading that
    /// changes only the summary changes nothing that is mirrored, so nothing
    /// is posted for it.
    func testAChangeOfTheSummaryAloneIsNotMirrored() {
        let source = FakeSource()
        let model = model(.claude, monitor: ClaudeActivityMonitor(source: source), mirror: mirror())
        screenSaverAsks()
        source.send(snapshot([session("a", .busy)]))
        let before = model.globe
        let postedBefore = posted.count
        source.send(snapshot([session("a", .busy)], unreadable: 1))
        XCTAssertNotEqual(model.globe.itemsDescription, before.itemsDescription, "Precondition: the summary changed")
        var unchanged = model.globe
        unchanged.itemsDescription = before.itemsDescription
        XCTAssertEqual(unchanged, before, "Precondition: only the summary changed")
        XCTAssertEqual(model.globe.mirrored, before.mirrored)
        XCTAssertEqual(posted.count, postedBefore, "A change of the words alone was posted")
    }

    func testManualsEffortAndConnection() {
        let model = model(.manual, monitor: ClaudeActivityMonitor(source: FakeSource()))
        model.effort = 0.55
        XCTAssertEqual(model.globe, GlobeDisplay(effort: 0.55, connected: true, items: []))
        model.toggleConnection()
        XCTAssertEqual(model.globe, GlobeDisplay(effort: 0, connected: false, items: []), "Disconnecting puts the effort to 0")
        model.effort = 0.3
        model.toggleConnection()
        XCTAssertEqual(model.globe, GlobeDisplay(effort: 0, connected: true, items: []), "Connecting puts the effort to 0")
    }

    func testAttachRemoveAndSend() {
        let model = model(.manual, monitor: ClaudeActivityMonitor(source: FakeSource()))
        func names() -> [String] { model.globe.items.map(\.id) }
        func states() -> [SnowGlobeContextItem.State] { model.globe.items.map(\.state) }
        model.attachFile()
        model.attachFile()
        XCTAssertEqual(names(), ["file-1", "file-2"])
        XCTAssertEqual(states(), [.pending, .pending])
        model.sendFiles()
        XCTAssertEqual(names(), ["file-1", "file-2"])
        XCTAssertEqual(states(), [.committed, .committed], "Send commits every one")
        model.attachFile()
        XCTAssertEqual(names(), ["file-3"], "The sent ones are dropped at the next Attach")
        model.attachFile()
        model.attachFile()
        model.removeFile()
        XCTAssertEqual(names(), ["file-3", "file-4"], "Remove takes the last one still pending")
        model.attachFile()
        XCTAssertEqual(names(), ["file-3", "file-4", "file-6"], "A number is never used twice")
        model.sendFiles()
        model.removeFile()
        XCTAssertEqual(states(), [.committed, .committed, .committed], "Nothing pending: Remove takes nothing")
        XCTAssertEqual(model.globe.items.first?.emphasis, .normal)
    }

    /// The mirror's first value is the display the globe shows, the
    /// source's saturation in it, also when the monitor's first state
    /// changes nothing of that display (here, launched disconnected).
    func testTheMirrorsFirstValueIsWhatTheGlobeShows() {
        let mirror = mirror()
        mirror.start()
        screenSaverAsks()
        posted = []
        let model = model(.claude, monitor: ClaudeActivityMonitor(source: FakeSource()), mirror: mirror,
                          globe: GlobeDisplay(effort: 0, connected: false, items: []))
        XCTAssertEqual(posted, [model.globe.mirrored.encoded], "The mirror was not given what the globe shows")
        XCTAssertEqual(GlobeMirrorState(encoded: posted.first)?.snowSaturation, ClaudeLook.snowSaturation)
    }

    /// The model starts its mirror itself, and a screen saver that asks is
    /// answered with what the globe shows.
    func testAScreenSaverThatAsksIsAnsweredWithWhatTheGlobeShows() {
        let mirror = mirror()
        let model = model(.manual, monitor: ClaudeActivityMonitor(source: FakeSource()), mirror: mirror,
                          globe: GlobeDisplay(effort: 0.25, connected: true, items: []))
        XCTAssertTrue(posted.isEmpty, "Posted with no screen saver watching")
        screenSaverAsks()
        XCTAssertEqual(posted, [GlobeMirrorState(activity: 0.25, isConnected: true, items: []).encoded],
                       "The answer is not what the globe showed from the start")
        model.attachFile()
        XCTAssertEqual(posted.count, 2)
        XCTAssertEqual(posted.last, model.globe.mirrored.encoded)
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last),
                       GlobeMirrorState(activity: 0.25, isConnected: true, items: [SnowGlobeContextItem(id: "file-1")]))
    }

    /// While a screen saver watches, each change is published once, and a
    /// reading that changes nothing is neither published nor redrawn.
    func testWhileWatchedEachChangeIsPublishedOnce() {
        let source = FakeSource()
        let mirror = mirror()
        let model = model(.claude, monitor: ClaudeActivityMonitor(source: source), mirror: mirror)
        var redrawn = 0
        let counting = model.$globe.dropFirst().sink { _ in redrawn += 1 }
        screenSaverAsks()
        XCTAssertEqual(posted.count, 1)
        func lastPublished() -> GlobeMirrorState? { GlobeMirrorState(encoded: posted.last) }

        source.send(snapshot([session("a", .busy)]))
        XCTAssertEqual(posted.count, 2, "A reading")
        XCTAssertEqual(lastPublished(), model.globe.mirrored)
        source.send(snapshot([session("a", .busy)]))
        XCTAssertEqual(posted.count, 2, "A reading that changes nothing was posted")
        XCTAssertEqual(redrawn, 1, "A reading that changes nothing was redrawn")
        source.send(snapshot([session("a", .idle)]))
        XCTAssertEqual(posted.count, 3, "A finished session")
        XCTAssertEqual(lastPublished()?.items.map(\.id), ["claude-1"])

        model.source = .manual
        XCTAssertEqual(posted.count, 4, "A change of source that drops the particles")
        XCTAssertEqual(lastPublished()?.items, [])
        model.effort = 0.8
        XCTAssertEqual(posted.count, 5, "The slider")
        XCTAssertEqual(lastPublished()?.activity, 0.8)
        model.attachFile()
        XCTAssertEqual(posted.count, 6, "Attach")
        model.removeFile()
        XCTAssertEqual(posted.count, 7, "Remove")
        model.attachFile()
        model.sendFiles()
        XCTAssertEqual(posted.count, 9, "Attach and Send")
        XCTAssertEqual(lastPublished()?.items.map(\.state), [.committed])
        model.toggleConnection()
        XCTAssertEqual(posted.count, 10, "The connection")
        XCTAssertEqual(lastPublished()?.isConnected, false)
        XCTAssertEqual(lastPublished(), model.globe.mirrored)
        counting.cancel()
    }

    /// The model says whether a screen saver is showing what the globe
    /// shows: from the first question until the watch ends. With no mirror
    /// it never is.
    func testTheModelSaysWhileAScreenSaverShowsTheGlobe() {
        let mirror = mirror()
        let model = model(.manual, monitor: ClaudeActivityMonitor(source: FakeSource()), mirror: mirror)
        XCTAssertFalse(model.isWatched)
        screenSaverAsks()
        XCTAssertTrue(model.isWatched, "A screen saver asked and the model did not say it is watched")
        clock += GlobeMirror.watchInterval
        screenSaverAsks()
        XCTAssertTrue(model.isWatched)
        clock += GlobeMirror.timeout + 1
        mirror.watchExpired()
        XCTAssertFalse(model.isWatched, "The watch ended and the model still says it is watched")
        screenSaverAsks()
        XCTAssertTrue(model.isWatched)

        let alone = self.model(.manual, monitor: ClaudeActivityMonitor(source: FakeSource()))
        screenSaverAsks()
        XCTAssertFalse(alone.isWatched, "A model with no mirror says it is watched")
    }

    /// While the model says it is watched, what reaches the screen saver is
    /// as before: a reading that changes the globe is posted.
    func testWhileWatchedTheScreenSaverIsStillToldEveryChange() {
        let source = FakeSource()
        let mirror = mirror()
        let model = model(.claude, monitor: ClaudeActivityMonitor(source: source), mirror: mirror)
        screenSaverAsks()
        XCTAssertTrue(model.isWatched)
        XCTAssertEqual(posted, [model.globe.mirrored.encoded])
        source.send(snapshot([session("a", .busy)]))
        XCTAssertEqual(posted.count, 2, "A reading that changes the globe was not posted while watched")
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last), model.globe.mirrored)
        source.send(snapshot([session("a", .idle)]))
        XCTAssertEqual(posted.count, 3)
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last), model.globe.mirrored)
        XCTAssertTrue(model.isWatched)
    }
}
