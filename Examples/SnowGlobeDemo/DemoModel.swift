// Which source drives the globe, the sliders or Claude, and what the globe shows.

import Combine
import SwiftUI
import SnowGlobe

/// Where the globe's activity comes from.
enum ActivitySource: String, CaseIterable {
    case manual, claude

    var title: String {
        switch self {
        case .manual: return "Manual"
        case .claude: return "Claude"
        }
    }

    /// How strongly the snow's own colors show while this source drives the
    /// globe: none while Claude is followed, so that color in the snow
    /// comes only with a flurry; the snow's own with Manual.
    var snowSaturation: Float {
        switch self {
        case .manual: return 1
        case .claude: return ClaudeLook.snowSaturation
        }
    }

    /// The line under the Send button, for this many pending items: Manual's
    /// are attached files, Claude's are particles.
    func pendingLine(_ pending: Int) -> String {
        switch self {
        case .manual: return pending == 1 ? "1 file attached" : "\(pending) files attached"
        case .claude: return pending == 1 ? "1 particle" : "\(pending) particles"
        }
    }
}

/// What the globe shows: the effort, whether the snow is up, the particles,
/// the flurries, the accent, and how strongly the snow's own colors show.
struct GlobeDisplay: Equatable {
    /// Within `effortRange`. A Double, as the effort slider has it: as a
    /// Float the percentage under the slider would differ by one at some
    /// positions.
    var effort: Double = 0
    var connected = true
    var items: [SnowGlobeContextItem] = []
    /// Claude's monitor lists them; Manual has none.
    var flurries: [SnowGlobeFlurry] = []
    /// Claude's monitor gives one while sub-agents are at work; Manual has none.
    var accent: SnowGlobeAccent?
    /// What the particles are, in words, for assistive technology; Manual's
    /// are files and need none.
    var itemsDescription: String?
    /// The chosen source's (`ActivitySource.snowSaturation`).
    var snowSaturation: Float = 1

    /// The effort's range: the slider's, and `--preview-activity`'s.
    static let effortRange: ClosedRange<Double> = 0...1

    /// At launch: `--preview-activity`'s effort, else none; the snow up
    /// unless `--disconnected`; no particles.
    static func atLaunch(_ options: LaunchOptions) -> GlobeDisplay {
        GlobeDisplay(effort: options.number("--preview-activity").map { $0.clamped(to: effortRange) } ?? 0,
                     connected: !options.has("--disconnected"))
    }

    /// What is published to a screen saver that mirrors the globe (GlobeMirror).
    var mirrored: GlobeMirrorState {
        GlobeMirrorState(activity: Float(effort), isConnected: connected, items: items, flurries: flurries, accent: accent,
                         snowSaturation: snowSaturation)
    }
}

/// The Mac's own "Differentiate without color" (System Settings ›
/// Accessibility › Display), and where word comes when it changes.
struct MacDisplayOptions {
    /// The setting as the Mac has it now.
    let differentiatesWithoutColor: () -> Bool
    /// Posts `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`
    /// when the Mac's display options change.
    let center: NotificationCenter

    /// This Mac's.
    static var system: MacDisplayOptions {
        MacDisplayOptions(differentiatesWithoutColor: { NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor },
                          center: NSWorkspace.shared.notificationCenter)
    }
}

/// State shared by the controls window and the menu-bar item: the chosen
/// source, Claude's monitor, and what the globe shows.
///
/// Claude's monitor runs while Claude is chosen, and the globe then shows
/// what it says. With Manual chosen the monitor is stopped, which stops its
/// reading and watching and makes it forget what it had seen, and the
/// controls drive the globe.
@MainActor
final class DemoModel: ObservableObject {
    static let sourceKey = "ActivitySource"
    @Published var source: ActivitySource {
        didSet {
            if let defaults, !DemoSettings.isResetting { defaults.set(source.rawValue, forKey: Self.sourceKey) }
            // One source's particles, flurries and accent do not belong to another.
            // Nothing else changes until the chosen monitor's first reading
            // (so the globe does not flash "disconnected"), and Manual keeps
            // the last effort and connection.
            if source != oldValue {
                change { globe in
                    globe.items = []
                    globe.flurries = []
                    globe.accent = nil
                    globe.itemsDescription = nil
                }
            }
            updateMonitor()
        }
    }
    static let differentiatesWithoutColorKey = "DifferentiateWithoutColor"
    /// Whether Claude's particles differ in shape as well as in color (see
    /// ClaudeActivityMapper). While nothing is remembered it is the Mac's own
    /// setting of that name, followed as it changes and not written down;
    /// set here (by the switch in the controls) it is remembered, and the
    /// Mac's is no longer asked. Given to Claude's monitor, so it shows at its
    /// next reading. Manual's particles are attached files and are not
    /// touched by it.
    @Published var differentiatesWithoutColor: Bool {
        didSet {
            if !isTakingTheMacs {
                stopFollowingTheMac()
                if let defaults, !DemoSettings.isResetting {
                    defaults.set(differentiatesWithoutColor, forKey: Self.differentiatesWithoutColorKey)
                }
            }
            claude.differentiatesWithoutColor = differentiatesWithoutColor
        }
    }
    /// The Mac's setting, while the model follows it; nil once a choice is
    /// remembered.
    private var mac: MacDisplayOptions?
    private var macObserver: NSObjectProtocol?
    /// True while the Mac's setting is being taken, which is not a choice.
    private var isTakingTheMacs = false
    let claude: ClaudeActivityMonitor
    /// What the globe shows, and what is published to a screen saver.
    @Published private(set) var globe: GlobeDisplay
    /// True while a screen saver is showing what the globe shows; the globe
    /// itself is then behind it and stops drawing.
    @Published private(set) var isWatched = false
    /// Where the choice is remembered; nil in tests that remember nothing.
    private let defaults: UserDefaults?
    private let mirror: GlobeMirrorPublisher?
    private var nextFile = 1
    private var monitorSubscription: AnyCancellable?

    /// The app's own: the source from the launch options, else the one
    /// remembered, else Manual; Claude's real source; the real mirror.
    convenience init() {
        let options = LaunchOptions.current
        let settle = options.number("--settle-after").map { max(0, $0) } ?? 600
        let monitor = ClaudeActivityMonitor(source: ClaudeFileSource(), settleAfter: settle,
                                            logURL: options.value("--activity-log").map { URL(fileURLWithPath: $0) })
        self.init(source: Self.chosenSource(launchOption: options.value("--activity-source"),
                                            remembered: UserDefaults.standard.string(forKey: Self.sourceKey)),
                  claude: monitor, defaults: .standard, mirror: .shared, mac: .system, globe: GlobeDisplay.atLaunch(options))
    }

    /// The source to start with: the launch option's, else the remembered
    /// one, else Manual. A name that is not one of the choices counts as
    /// none.
    static func chosenSource(launchOption: String?, remembered: String?) -> ActivitySource {
        launchOption.flatMap(ActivitySource.init(rawValue:)) ?? remembered.flatMap(ActivitySource.init(rawValue:)) ?? .manual
    }

    /// The setting to differentiate without color is read from `defaults`,
    /// and while nothing is remembered there, from `mac`.
    ///
    /// - Parameters:
    ///   - mirror: Started here, and given what the globe shows now and at
    ///     every change; its watch sets `isWatched`. Nil publishes nothing.
    ///   - mac: The Mac's own setting, followed while nothing is remembered.
    ///     Nil asks nothing, and the setting is off until it is set.
    ///   - globe: What the globe shows until something changes it.
    init(source: ActivitySource, claude: ClaudeActivityMonitor, defaults: UserDefaults?, mirror: GlobeMirrorPublisher?,
         mac: MacDisplayOptions? = nil, globe: GlobeDisplay = GlobeDisplay()) {
        self.source = source
        self.claude = claude
        self.defaults = defaults
        let remembered = defaults?.object(forKey: Self.differentiatesWithoutColorKey) as? Bool
        let setting = remembered ?? mac?.differentiatesWithoutColor() ?? false
        differentiatesWithoutColor = setting
        claude.differentiatesWithoutColor = setting
        self.mirror = mirror
        self.globe = Self.shown(globe, by: source)
        mirror?.onWatchChange = { [weak self] watched in self?.isWatched = watched }
        mirror?.start()
        mirror?.update(self.globe.mirrored)
        updateMonitor()
        // The monitor's present state at once, then each reading; taken only
        // while Claude is the chosen source.
        monitorSubscription = claude.$state.sink { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.source == .claude else { return }
                self.show(GlobeDisplay(effort: Double(state.activity), connected: state.connected, items: state.contextItems,
                                       flurries: state.flurries, accent: state.accent, itemsDescription: state.summary))
            }
        }
        if remembered == nil, let mac {
            self.mac = mac
            macObserver = mac.center.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                 object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.followTheMac() }
            }
        }
    }

    /// Takes the Mac's setting, writing nothing.
    private func followTheMac() {
        guard let mac else { return }
        let setting = mac.differentiatesWithoutColor()
        guard setting != differentiatesWithoutColor else { return }
        isTakingTheMacs = true
        differentiatesWithoutColor = setting
        isTakingTheMacs = false
    }

    private func stopFollowingTheMac() {
        if let macObserver { mac?.center.removeObserver(macObserver) }
        macObserver = nil
        mac = nil
    }

    /// Claude's monitor while Claude is chosen.
    var monitor: ClaudeActivityMonitor? { source == .claude ? claude : nil }

    private func updateMonitor() {
        if source == .claude { claude.start() } else { claude.stop() }
    }

    // MARK: Manual's controls

    /// The effort slider.
    var effort: Double {
        get { globe.effort }
        set { change { $0.effort = newValue } }
    }

    /// Connect or disconnect; either way the effort starts again from nothing.
    func toggleConnection() {
        change { globe in
            globe.connected.toggle()
            globe.effort = 0
        }
    }

    /// A file dropped into the chat.
    func attachFile() {
        change { globe in
            // The host drops committed items whenever it likes; the globe keeps animating.
            globe.items.removeAll { $0.state == .committed }
            globe.items.append(SnowGlobeContextItem(id: "file-\(nextFile)"))
        }
        nextFile += 1
    }

    /// The most recent file still waiting to be sent is taken back.
    func removeFile() {
        change { globe in
            if let index = globe.items.lastIndex(where: { $0.state == .pending }) { globe.items.remove(at: index) }
        }
    }

    /// The turn is sent with every file attached.
    func sendFiles() {
        change { globe in
            for index in globe.items.indices { globe.items[index].state = .committed }
        }
    }

    // MARK: Changing what the globe shows

    private func change(_ edit: (inout GlobeDisplay) -> Void) {
        var display = globe
        edit(&display)
        show(display)
    }

    /// Each change is one assignment, so a screen saver is never sent a
    /// half-made value; one that changes nothing is not made, so nothing is
    /// redrawn for it.
    private func show(_ display: GlobeDisplay) {
        let display = Self.shown(display, by: source)
        guard display != globe else { return }
        globe = display
        mirror?.update(display.mirrored)
    }

    /// `display` as the globe shows it while `source` is chosen.
    private static func shown(_ display: GlobeDisplay, by source: ActivitySource) -> GlobeDisplay {
        var shown = display
        shown.snowSaturation = source.snowSaturation
        return shown
    }
}
