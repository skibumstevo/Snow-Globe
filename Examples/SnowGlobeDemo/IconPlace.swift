// Where Snow Globe's icon is: in the Dock, in the menu bar, or in both. The
// globe has the app's menu on a right-click in all three, and one of the two
// icons is always there, so that the menu and Quit are always within reach
// even when the globe is not floating.

import AppKit
import Combine

/// Where Snow Globe's icon is. There is no place for neither.
enum IconPlace: String, CaseIterable {
    /// The Dock icon alone, as a first launch starts.
    case dock
    /// The snowflake in the menu bar alone: no Dock icon, no place in the
    /// app switcher, and no menu bar of the app's own while it is active.
    case menuBar
    /// The Dock icon and the snowflake.
    case both

    /// The key it is remembered under in the defaults.
    static let key = "IconPlace"

    /// What a first launch writes down.
    static let firstLaunch = IconPlace.dock

    /// The name in the controls.
    var title: String {
        switch self {
        case .dock: return "Dock"
        case .menuBar: return "Menu bar"
        case .both: return "Both"
        }
    }

    var showsDockIcon: Bool { self != .menuBar }
    var showsMenuBarIcon: Bool { self != .dock }

    /// A regular app has a Dock icon; an accessory has none.
    var activationPolicy: NSApplication.ActivationPolicy { showsDockIcon ? .regular : .accessory }

    /// The badge on the Dock icon while `sign` stands; none without a Dock
    /// icon.
    func dockBadge(for sign: UpdateSign) -> String? { showsDockIcon ? sign.dockBadgeLabel : nil }

    /// The snowflake's image while `sign` stands, with its dot while an
    /// update waits; none without the snowflake.
    func menuBarImage(for sign: UpdateSign) -> NSImage? { showsMenuBarIcon ? sign.statusImage : nil }

    /// The place remembered in `defaults`. Where none is (a Mac that used
    /// Snow Globe before there was a choice), or what is there is no place,
    /// it is both, as the app was before.
    static func remembered(in defaults: UserDefaults = .standard) -> IconPlace {
        defaults.string(forKey: key).flatMap(IconPlace.init(rawValue:)) ?? .both
    }
}

/// The app's one choice of where its icon is, shared by the controls, the
/// welcome and the app, which shows the icons it names. Each change is
/// remembered at once.
@MainActor
final class IconPlaceChoice: ObservableObject {
    @Published var place: IconPlace {
        didSet {
            if let defaults, !DemoSettings.isResetting { defaults.set(place.rawValue, forKey: IconPlace.key) }
        }
    }
    /// Where the choice is remembered; nil in tests that remember nothing.
    private let defaults: UserDefaults?

    /// The place remembered in `defaults` (`IconPlace.remembered`); without
    /// defaults, both.
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        place = defaults.map { IconPlace.remembered(in: $0) } ?? .both
    }

    /// The welcome's switch for the snowflake: on while the snowflake is
    /// shown. Turned on it adds the snowflake to the Dock icon; turned off it
    /// leaves the Dock icon alone, so from the menu bar alone the Dock icon
    /// comes back.
    var showsMenuBarIcon: Bool {
        get { place.showsMenuBarIcon }
        set {
            guard newValue != place.showsMenuBarIcon else { return }
            place = newValue ? .both : .dock
        }
    }
}

/// Keeps the app in front when it gives up its Dock icon. Right after a
/// change to the accessory policy the app is still active, but a moment
/// later macOS may make another app active, leaving the app's windows behind
/// that app's. So for a short span after such a change, the first time the
/// app stops being active it is made active again and the window that was key
/// is brought back to the front. After the span, or once that has been done,
/// nothing is watched, so a person who goes to another app is never held
/// back.
@MainActor
final class FrontKeeper {
    /// The calls into the app it makes.
    struct App {
        var isActive: () -> Bool
        var activate: () -> Void
        var bringForward: (NSWindow) -> Void
        /// Runs the block on the main queue once the seconds have passed.
        var after: (TimeInterval, @escaping () -> Void) -> Void

        static let shared = App(isActive: { NSApp.isActive },
                                activate: { NSApp.activate(ignoringOtherApps: true) },
                                bringForward: { $0.makeKeyAndOrderFront(nil) },
                                after: { seconds, block in
                                    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: block)
                                })
    }

    /// How long after the change a loss of the front is taken back.
    static let span: TimeInterval = 1

    private let app: App
    private let notificationCenter: NotificationCenter
    private var observer: NSObjectProtocol?
    private weak var window: NSWindow?
    /// Counts the spans, so that the end of an earlier one does not end a
    /// later one.
    private var spans = 0

    init(app: App = .shared, notificationCenter: NotificationCenter = .default) {
        self.app = app
        self.notificationCenter = notificationCenter
    }

    /// Called just before the activation policy changes to `policy`, with
    /// the window that is key. Watches only for a change to the accessory
    /// policy made while the app is active; any change ends an earlier
    /// span.
    func policyWillChange(to policy: NSApplication.ActivationPolicy, keyWindow: NSWindow?) {
        stopWatching()
        guard policy == .accessory, app.isActive() else { return }
        window = keyWindow
        spans += 1
        let span = spans
        observer = notificationCenter.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                                  queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.takeBackTheFront() }
        }
        app.after(Self.span) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.spans == span else { return }
                self.stopWatching()
            }
        }
    }

    private func takeBackTheFront() {
        let window = self.window
        stopWatching()
        app.activate()
        if let window { app.bringForward(window) }
    }

    private func stopWatching() {
        if let observer { notificationCenter.removeObserver(observer) }
        observer = nil
        window = nil
    }
}
