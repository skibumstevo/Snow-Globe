import AppKit
import XCTest

/// Where the app's icon is: the three places and what each shows, how the
/// choice is remembered, started and forgotten, and the welcome's switch for
/// the snowflake. Nothing here changes this Mac's Dock or menu bar.
@MainActor
final class IconPlaceTests: XCTestCase {
    private var waiting: UpdateSign {
        var sign = UpdateSign()
        sign.updateFound(displayVersion: "1.4.1", userInitiated: false)
        return sign
    }

    // MARK: The three places

    func testThePlacesAreTheDockTheMenuBarAndBoth() {
        XCTAssertEqual(IconPlace.allCases, [.dock, .menuBar, .both])
        XCTAssertEqual(IconPlace.allCases.map(\.rawValue), ["dock", "menuBar", "both"])
        XCTAssertEqual(IconPlace.allCases.map(\.title), ["Dock", "Menu bar", "Both"])
    }

    /// Each place shows one icon at least, so the menu and Quit are always
    /// within reach.
    func testWhatEachPlaceShows() {
        let shown: [IconPlace: (dock: Bool, menuBar: Bool, policy: NSApplication.ActivationPolicy)] = [
            .dock: (true, false, .regular), .menuBar: (false, true, .accessory), .both: (true, true, .regular),
        ]
        for place in IconPlace.allCases {
            let expected = shown[place]!
            XCTAssertEqual(place.showsDockIcon, expected.dock, "\(place)")
            XCTAssertEqual(place.showsMenuBarIcon, expected.menuBar, "\(place)")
            XCTAssertEqual(place.activationPolicy, expected.policy, "\(place)")
            XCTAssertTrue(place.showsDockIcon || place.showsMenuBarIcon, "\(place) shows no icon")
        }
    }

    /// While an update waits: the badge where the Dock icon is, the dot where
    /// the snowflake is, both where both are; while none waits, no badge and
    /// the plain snowflake.
    func testTheSignOfAWaitingUpdateIsOnEveryIconShown() {
        let plain = UpdateSign().statusImage!, dotted = waiting.statusImage!
        for place in IconPlace.allCases {
            XCTAssertEqual(place.dockBadge(for: waiting), place.showsDockIcon ? "1" : nil, "\(place)")
            XCTAssertNil(place.dockBadge(for: UpdateSign()), "\(place)")
            let withUpdate = place.menuBarImage(for: waiting), without = place.menuBarImage(for: UpdateSign())
            if place.showsMenuBarIcon {
                XCTAssertEqual(withUpdate?.accessibilityDescription, dotted.accessibilityDescription, "\(place)")
                XCTAssertEqual(without?.accessibilityDescription, plain.accessibilityDescription, "\(place)")
            } else {
                XCTAssertNil(withUpdate, "\(place)")
                XCTAssertNil(without, "\(place)")
            }
        }
        XCTAssertEqual(waiting.dockBadgeLabel, "1")
        XCTAssertNil(UpdateSign().dockBadgeLabel)
    }

    // MARK: Remembered

    /// A Mac that used Snow Globe before there was a choice keeps both
    /// icons; so does a value that is no place.
    func testNothingRememberedReadsAsBoth() throws {
        let defaults = try scratchSettings().defaults
        XCTAssertEqual(IconPlace.remembered(in: defaults), .both)
        XCTAssertEqual(IconPlaceChoice(defaults: defaults).place, .both)
        for junk: Any in ["neither", "", 3, true] {
            defaults.set(junk, forKey: IconPlace.key)
            XCTAssertEqual(IconPlace.remembered(in: defaults), .both, "\(junk)")
        }
        XCTAssertEqual(IconPlaceChoice(defaults: nil).place, .both)
    }

    /// A first launch writes the Dock; a start that finds saved settings
    /// writes nothing, so a Mac that used Snow Globe before keeps both.
    func testAFirstLaunchWritesTheDock() throws {
        let defaults = try scratchSettings().defaults
        XCTAssertTrue(DemoSettings.beginFirstLaunch(defaults))
        XCTAssertEqual(defaults.string(forKey: IconPlace.key), "dock")
        XCTAssertEqual(IconPlace.remembered(in: defaults), .dock)

        let earlier = try scratchSettings().defaults
        DemoTuning().save(to: earlier)
        XCTAssertFalse(DemoSettings.beginFirstLaunch(earlier))
        XCTAssertNil(earlier.object(forKey: IconPlace.key))
        XCTAssertEqual(IconPlace.remembered(in: earlier), .both)
    }

    func testAChoiceIsRememberedAtOnceAndComesBack() throws {
        let defaults = try scratchSettings().defaults
        for place in IconPlace.allCases {
            IconPlaceChoice(defaults: defaults).place = place
            XCTAssertEqual(defaults.string(forKey: IconPlace.key), place.rawValue)
            XCTAssertEqual(IconPlaceChoice(defaults: defaults).place, place, "Not read back")
        }
    }

    /// The reset forgets the choice; the start after it is a first launch,
    /// with the Dock.
    func testTheResetForgetsTheChoice() throws {
        let (defaults, domain) = try scratchSettings()
        IconPlaceChoice(defaults: defaults).place = .menuBar
        DemoSettings.reset(defaults, domain: domain)
        XCTAssertNil(defaults.object(forKey: IconPlace.key))
        XCTAssertTrue(DemoSettings.beginFirstLaunch(defaults))
        XCTAssertEqual(IconPlaceChoice(defaults: defaults).place, .dock)
    }

    // MARK: The welcome's switch

    /// Menu bar icon shows whether the snowflake is shown. On adds it beside
    /// the Dock icon; off leaves the Dock icon, from the menu bar alone too.
    /// A switch set to what it shows already changes nothing.
    func testTheWelcomesSwitchFromEachPlace() {
        let login = OpenAtLogin(item: FakeLoginItem().item, notificationCenter: NotificationCenter())
        let model = DemoModel(source: .claude, claude: ClaudeActivityMonitor(source: FakeSource()), defaults: nil, mirror: nil)
        let expected: [IconPlace: (shown: Bool, on: IconPlace, off: IconPlace)] = [
            .dock: (false, .both, .dock), .menuBar: (true, .menuBar, .dock), .both: (true, .both, .dock),
        ]
        for place in IconPlace.allCases {
            let wanted = expected[place]!
            for turnedOn in [true, false] {
                let icons = IconPlaceChoice(defaults: nil)
                icons.place = place
                let snowflake = WelcomeSwitch.menuBarIcon.isOn(model: model, login: login, icons: icons)
                XCTAssertEqual(snowflake.wrappedValue, wanted.shown, "\(place)")
                snowflake.wrappedValue = turnedOn
                XCTAssertEqual(icons.place, turnedOn ? wanted.on : wanted.off, "\(place), turned \(turnedOn ? "on" : "off")")
                XCTAssertEqual(snowflake.wrappedValue, turnedOn, "\(place)")
            }
        }
        XCTAssertEqual(WelcomeSwitch.menuBarIcon.name, "Menu bar icon")
        XCTAssertEqual(WelcomeSwitch.menuBarIcon.words, "Adds a snowflake to the menu bar, with the globe's menu.")
        XCTAssertNil(WelcomeSwitch.menuBarIcon.help)
    }
}

/// Keeping the app in front when its Dock icon goes: within the span after a
/// change to the accessory policy made while the app was active, the first
/// loss of the front is taken back once; nothing else is. A stand-in app and
/// a notification center of its own: nothing here changes which app is
/// active or shows a window.
@MainActor
final class FrontKeeperTests: XCTestCase {
    private final class StandIn {
        var isActive = true
        var activations = 0
        var broughtForward: [NSWindow] = []
        var waits: [(seconds: TimeInterval, block: () -> Void)] = []

        var app: FrontKeeper.App {
            FrontKeeper.App(isActive: { self.isActive }, activate: { self.activations += 1 },
                            bringForward: { self.broughtForward.append($0) },
                            after: { self.waits.append(($0, $1)) })
        }
    }

    private let center = NotificationCenter()
    private let standIn = StandIn()
    private lazy var keeper = FrontKeeper(app: standIn.app, notificationCenter: center)
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                                  backing: .buffered, defer: true)

    private func resignActive() {
        center.post(name: NSApplication.didResignActiveNotification, object: nil)
    }

    func testTheFirstLossOfTheFrontIsTakenBackOnce() {
        keeper.policyWillChange(to: .accessory, keyWindow: window)
        XCTAssertEqual(standIn.activations, 0, "Nothing is done before the front is lost")
        XCTAssertEqual(standIn.waits.map(\.seconds), [FrontKeeper.span])
        XCTAssertEqual(FrontKeeper.span, 1)
        resignActive()
        XCTAssertEqual(standIn.activations, 1)
        XCTAssertEqual(standIn.broughtForward, [window])
        resignActive()
        XCTAssertEqual(standIn.activations, 1, "A second loss within the span was fought")
        XCTAssertEqual(standIn.broughtForward, [window])
    }

    func testAfterTheSpanNothingIsWatched() {
        keeper.policyWillChange(to: .accessory, keyWindow: window)
        standIn.waits[0].block()
        resignActive()
        XCTAssertEqual(standIn.activations, 0)
        XCTAssertEqual(standIn.broughtForward, [])
    }

    func testWithoutAKeyWindowTheAppIsStillMadeActive() {
        keeper.policyWillChange(to: .accessory, keyWindow: nil)
        resignActive()
        XCTAssertEqual(standIn.activations, 1)
        XCTAssertEqual(standIn.broughtForward, [])
    }

    func testAnAppThatWasNotActiveIsLeftAlone() {
        standIn.isActive = false
        keeper.policyWillChange(to: .accessory, keyWindow: window)
        resignActive()
        XCTAssertEqual(standIn.activations, 0)
        XCTAssertEqual(standIn.waits.count, 0)
    }

    func testAChangeToADockIconIsLeftAlone() {
        keeper.policyWillChange(to: .regular, keyWindow: window)
        resignActive()
        XCTAssertEqual(standIn.activations, 0)
        XCTAssertEqual(standIn.waits.count, 0)
    }

    /// A change within an earlier span starts a span of its own, which the
    /// end of the earlier one does not end; a change to a Dock icon ends a
    /// span at once.
    func testEachChangeHasASpanOfItsOwn() {
        keeper.policyWillChange(to: .accessory, keyWindow: window)
        keeper.policyWillChange(to: .accessory, keyWindow: window)
        standIn.waits[0].block()
        resignActive()
        XCTAssertEqual(standIn.activations, 1, "The earlier span's end ended the later span")

        keeper.policyWillChange(to: .accessory, keyWindow: window)
        keeper.policyWillChange(to: .regular, keyWindow: window)
        resignActive()
        XCTAssertEqual(standIn.activations, 1, "A change to a Dock icon left the watch on")
    }
}
