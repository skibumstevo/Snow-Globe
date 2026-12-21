import SwiftUI
import XCTest
@testable import SnowGlobe

/// The welcome: its four cards, the page remembered while it is open, its
/// switches and its screen saver's row, its line about what the globe
/// follows, and where its window opens. Nothing here puts a window on
/// screen, registers a login item, or reaches the real Screen Savers folder.
@MainActor
final class WelcomeTests: XCTestCase {
    private func model(_ chosen: ActivitySource, claude: FakeSource) -> DemoModel {
        DemoModel(source: chosen, claude: ClaudeActivityMonitor(source: claude), defaults: nil, mirror: nil)
    }

    // MARK: Right now

    /// While Claude is followed the line is the monitor's own summary, as
    /// it changes; while it is not, it says so and where to choose Claude.
    func testRightNowIsWhatClaudesMonitorSays() {
        let claude = FakeSource()
        let model = model(.claude, claude: claude)
        XCTAssertEqual(Welcome.rightNow(model.monitor), "Looking for Claude…")
        claude.send(snapshot([session("a", .busy), session("b", .busy), session("c", .busy)]))
        XCTAssertEqual(Welcome.rightNow(model.monitor), "3 sessions, 3 working")
        claude.send(snapshot([session("a", .busy), session("b", .waiting), session("c", .idle)]))
        XCTAssertEqual(Welcome.rightNow(model.monitor), "3 sessions, 1 working, 1 needs you, 1 finished")
        XCTAssertEqual(Welcome.rightNow(model.monitor), model.claude.state.summary)
        claude.send(snapshot([]))
        XCTAssertEqual(Welcome.rightNow(model.monitor), "No Claude sessions")
        claude.send(ClaudeSnapshot(available: false, sessions: [], transcriptsWriting: 0))
        XCTAssertEqual(Welcome.rightNow(model.monitor), "Claude not found")

        model.source = .manual
        XCTAssertEqual(Welcome.rightNow(model.monitor), "not following Claude Code. Choose Claude in the globe's menu.")
        XCTAssertEqual(Welcome.rightNow(self.model(.manual, claude: FakeSource()).monitor), Welcome.notFollowing)
    }

    // MARK: Where it opens

    /// A screen of 1512 by 982 points, the menu bar's 33 off the top of its
    /// visible frame.
    private let visible = NSRect(x: 0, y: 0, width: 1512, height: 949)
    /// A window of the welcome's width, 663 points high (taller than the
    /// short screen below).
    private let card = NSSize(width: Welcome.width, height: 663)

    private func frame(_ globe: NSRect?, in visible: NSRect? = nil, card: NSSize? = nil,
                       file: StaticString = #filePath, line: UInt = #line) -> NSRect {
        let visible = visible ?? self.visible
        let frame = Welcome.frame(size: card ?? self.card, beside: globe.map { (frame: $0, visibleFrame: visible) }, mainVisibleFrame: self.visible)
        XCTAssertTrue(visible.contains(frame) || self.visible.contains(frame), "Not inside a visible frame: \(frame)",
                      file: file, line: line)
        return frame
    }

    /// Room on the left: to the globe's left, 24 points between them, the
    /// middles level.
    func testWithRoomOnTheLeftTheWelcomeStandsToTheGlobesLeft() {
        let globe = NSRect(x: 896, y: 325, width: 300, height: 300)
        let card = frame(globe)
        XCTAssertEqual(card, NSRect(x: 896 - 24 - 460, y: 475 - 331.5, width: 460, height: 663))
        XCTAssertEqual(card.midY, globe.midY)
        XCTAssertEqual(globe.minX - card.maxX, 24)
        XCTAssertEqual(frame(NSRect(x: 484, y: 325, width: 300, height: 300)).minX, 0, "Just room on the left")
    }

    func testWithRoomOnlyOnTheRightTheWelcomeStandsToTheGlobesRight() {
        let globe = NSRect(x: 100, y: 325, width: 300, height: 300)
        let card = frame(globe)
        XCTAssertEqual(card, NSRect(x: 424, y: 143.5, width: 460, height: 663))
        XCTAssertEqual(frame(NSRect(x: 483, y: 325, width: 300, height: 300)).minX, 807, "Almost room on the left")
    }

    /// No room on either side, no globe floating, or a globe on no screen:
    /// centered on the main screen's visible frame.
    func testWithRoomOnNeitherSideOrNoGlobeTheWelcomeIsCentered() {
        let centered = NSRect(x: 526, y: 143, width: 460, height: 663)
        XCTAssertEqual(frame(nil), centered)
        let narrow = NSRect(x: 0, y: 0, width: 900, height: 949)
        XCTAssertEqual(frame(NSRect(x: 300, y: 325, width: 300, height: 300), in: narrow), centered)
        let fullSize = NSRect(x: 281, y: 0, width: 949, height: 949)
        XCTAssertEqual(frame(fullSize), centered, "The globe at full size")
    }

    /// Near the top or the bottom of the screen the welcome stays inside the
    /// visible frame; near the left edge it goes right, near the right edge
    /// it stays left.
    func testNearAnEdgeTheWelcomeStaysOnScreen() {
        XCTAssertEqual(frame(NSRect(x: 896, y: 649, width: 300, height: 300)).maxY, 949, "Near the top")
        XCTAssertEqual(frame(NSRect(x: 896, y: 0, width: 300, height: 300)).minY, 0, "Near the bottom")
        XCTAssertEqual(frame(NSRect(x: 0, y: 325, width: 300, height: 300)).minX, 324, "Near the left edge")
        XCTAssertEqual(frame(NSRect(x: 1212, y: 325, width: 300, height: 300)).maxX, 1188, "Near the right edge")
        XCTAssertEqual(frame(NSRect(x: 1212, y: 0, width: 300, height: 300)), NSRect(x: 728, y: 0, width: 460, height: 663),
                       "In the corner")
    }

    /// The globe on another screen: the welcome stands beside it, inside that
    /// screen's visible frame.
    func testOnAnotherScreenTheWelcomeStandsBesideTheGlobeThere() {
        let other = NSRect(x: 1512, y: -200, width: 2560, height: 1410)
        let card = frame(NSRect(x: 3000, y: 400, width: 300, height: 300), in: other)
        XCTAssertEqual(card, NSRect(x: 2516, y: 218.5, width: 460, height: 663))
        XCTAssertTrue(other.contains(card))
    }

    /// On a screen shorter than the welcome, its window is as tall as the
    /// visible frame, its top at the top; it is cut to fit.
    func testOnAShortScreenTheWindowIsAsTallAsItCanBe() {
        let short = NSRect(x: 0, y: 0, width: 1024, height: 560)
        let beside = Welcome.frame(size: card, beside: (NSRect(x: 600, y: 100, width: 300, height: 300), short),
                                   mainVisibleFrame: short)
        XCTAssertEqual(beside, NSRect(x: 116, y: 0, width: 460, height: 560))
        let centered = Welcome.frame(size: card, beside: nil, mainVisibleFrame: short)
        XCTAssertEqual(centered, NSRect(x: 282, y: 0, width: 460, height: 560))
    }

    /// At a first launch the panel itself places a globe of 300 points where
    /// `firstGlobeCenter` asks, and the welcome then opens beside it. On
    /// screens of 1512 by 982 and 1280 by 800 points the welcome stands in
    /// the middle of the visible frame and the globe to its right, 24 points
    /// between them, their middles level. On one of 1024 by 768 the globe
    /// would reach past the right edge: the panel keeps it at that edge, and
    /// the welcome stands to its left, as near the middle as that leaves.
    /// (AppKit puts a window's origin on whole points, so on a visible frame
    /// of odd height the middles are half a point below the frame's.)
    func testAtAFirstLaunchTheWelcomeIsInTheMiddleAndTheGlobeToItsRight() {
        let screens: [(screen: NSRect, visible: NSRect, globe: NSRect, welcome: NSRect)] = [
            (NSRect(x: 0, y: 0, width: 1512, height: 982), visible,
             NSRect(x: 1010, y: 324, width: 300, height: 300), NSRect(x: 526, y: 142.5, width: 460, height: 663)),
            (NSRect(x: 0, y: 0, width: 1280, height: 800), NSRect(x: 0, y: 0, width: 1280, height: 776),
             NSRect(x: 894, y: 238, width: 300, height: 300), NSRect(x: 410, y: 56.5, width: 460, height: 663)),
            (NSRect(x: 0, y: 0, width: 1024, height: 768), NSRect(x: 0, y: 0, width: 1024, height: 744),
             NSRect(x: 724, y: 222, width: 300, height: 300), NSRect(x: 240, y: 40.5, width: 460, height: 663)),
        ]
        for (screen, visible, expectedGlobe, expectedWelcome) in screens {
            let fixture = PanelFixture(size: 300, screens: [GlobeScreen(frame: screen, visibleFrame: visible)],
                                       placed: false, closedAfter: self)
            fixture.panel.placeInitially(centeredAt: Welcome.firstGlobeCenter(side: fixture.panel.window.frame.width, in: visible))
            let globe = fixture.panel.window.frame
            let welcome = Welcome.frame(size: card, beside: (globe, visible), mainVisibleFrame: visible)
            XCTAssertEqual(globe, expectedGlobe, "\(screen.size)")
            XCTAssertEqual(welcome, expectedWelcome, "\(screen.size)")
            XCTAssertEqual(globe.minX - welcome.maxX, Welcome.gap, "\(screen.size)")
            XCTAssertEqual(globe.midY, welcome.midY, "\(screen.size)")
            XCTAssertTrue(visible.contains(globe) && visible.contains(welcome), "\(screen.size)")
            if screen.width > 1024 {
                XCTAssertEqual(welcome.midX, visible.midX, "\(screen.size)")
                XCTAssertEqual(welcome.midY, visible.midY, accuracy: 0.5, "\(screen.size)")
            }
        }
    }

    /// As the pages change height its window follows, its top edge kept,
    /// no taller than the visible frame and moved up to stay inside it.
    func testTheWindowFollowsTheWelcomesHeight() {
        let open = NSRect(x: 412, y: 143.5, width: 460, height: 663)
        XCTAssertEqual(Welcome.frame(open, resizedTo: 678, in: visible), NSRect(x: 412, y: 128.5, width: 460, height: 678))
        XCTAssertEqual(Welcome.frame(open, resizedTo: 663, in: visible), open)
        let low = NSRect(x: 412, y: 0, width: 460, height: 663)
        XCTAssertEqual(Welcome.frame(low, resizedTo: 700, in: visible), NSRect(x: 412, y: 0, width: 460, height: 700),
                       "Moved up to stay inside")
        XCTAssertEqual(Welcome.frame(open, resizedTo: 1200, in: visible), NSRect(x: 412, y: 0, width: 460, height: 949))
    }

    // MARK: The pages

    private func scratchDefaults() throws -> UserDefaults {
        let name = "WelcomeTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testThePagesTurnAndStopAtTheEnds() throws {
        let pager = WelcomePager(defaults: try scratchDefaults())
        XCTAssertEqual(pager.page, 1)
        pager.back()
        XCTAssertEqual(pager.page, 1, "Back from the first page")
        pager.next(); XCTAssertEqual(pager.page, 2)
        pager.next(); XCTAssertEqual(pager.page, 3)
        pager.next(); XCTAssertEqual(pager.page, 4)
        pager.next()
        XCTAssertEqual(pager.page, 4, "Continue from the last page")
        pager.back(); XCTAssertEqual(pager.page, 3)
    }

    /// A dot goes straight to its page; there is no page beyond the dots.
    func testTheDotsGoStraightToAnyPage() throws {
        let pager = WelcomePager(defaults: try scratchDefaults())
        pager.turn(to: 4); XCTAssertEqual(pager.page, 4)
        pager.turn(to: 3); XCTAssertEqual(pager.page, 3)
        pager.turn(to: 1); XCTAssertEqual(pager.page, 1)
        pager.turn(to: 0); XCTAssertEqual(pager.page, 1)
        pager.turn(to: 5); XCTAssertEqual(pager.page, 1)
        XCTAssertEqual(WelcomePager.pageCount, 4)
    }

    // MARK: The page remembered

    /// Opening and turning write the page down; a start that finds it (after
    /// any quit: a new pager on the same defaults) opens the welcome there.
    func testTheOpenWelcomesPageIsRememberedAcrossAQuit() throws {
        let defaults = try scratchDefaults()
        XCTAssertNil(WelcomePager.rememberedPage(in: defaults), "Nothing remembered at first")
        let pager = WelcomePager(defaults: defaults)
        pager.open(at: 1)
        XCTAssertEqual(WelcomePager.rememberedPage(in: defaults), 1)
        pager.next(); pager.next()
        XCTAssertEqual(WelcomePager.rememberedPage(in: defaults), 3)
        pager.next()
        XCTAssertEqual(WelcomePager.rememberedPage(in: defaults), 4)
        pager.turn(to: 2)
        XCTAssertEqual(WelcomePager.rememberedPage(in: defaults), 2)

        // The app quits, whoever quits it: nothing is forgotten.
        let next = WelcomePager(defaults: defaults)
        XCTAssertEqual(WelcomePager.rememberedPage(in: defaults), 2)
        next.open(at: WelcomePager.rememberedPage(in: defaults)!)
        XCTAssertEqual(next.page, 2)
    }

    /// Only the person's closing forgets the page.
    func testThePersonsClosingForgetsThePage() throws {
        let defaults = try scratchDefaults()
        let pager = WelcomePager(defaults: defaults)
        pager.open(at: 3)
        pager.closedByPerson()
        XCTAssertNil(WelcomePager.rememberedPage(in: defaults))
        XCTAssertEqual(WelcomePager(defaults: defaults).page, 1, "A new pager starts at the first page")
        pager.open(at: 1)
        XCTAssertEqual(WelcomePager.rememberedPage(in: defaults), 1, "Opened from the menu")
    }

    /// A page that is no page is not remembered; each of the four is, so a
    /// page remembered by an older build (1 to 3) still opens.
    func testOnlyARealPageIsRemembered() throws {
        let defaults = try scratchDefaults()
        for page in 1...4 {
            defaults.set(page, forKey: WelcomePager.key)
            XCTAssertEqual(WelcomePager.rememberedPage(in: defaults), page)
        }
        for value: Any in [0, 5, -1, "3", 2.5] {
            defaults.set(value, forKey: WelcomePager.key)
            XCTAssertNil(WelcomePager.rememberedPage(in: defaults), "\(value)")
        }
    }

    /// A first launch writes the first page down, so the start opens the
    /// welcome; a start with saved settings and no page opens nothing; the
    /// reset forgets the page, and the first launch after it writes it again.
    func testAFirstLaunchIsAWelcomeRememberedAtItsFirstPage() throws {
        let name = "WelcomeTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(DemoSettings.beginFirstLaunch(defaults))
        XCTAssertEqual(WelcomePager.rememberedPage(in: defaults), 1)

        WelcomePager(defaults: defaults).closedByPerson()
        XCTAssertFalse(DemoSettings.beginFirstLaunch(defaults))
        XCTAssertNil(WelcomePager.rememberedPage(in: defaults), "Saved settings and no page: nothing opens")

        WelcomePager.remember(3, in: defaults)
        DemoSettings.reset(defaults, domain: name)
        XCTAssertNil(WelcomePager.rememberedPage(in: defaults), "The reset kept the page")
        XCTAssertTrue(DemoSettings.beginFirstLaunch(defaults))
        XCTAssertEqual(WelcomePager.rememberedPage(in: defaults), 1)
    }

    /// The person's closing asks windowShouldClose first: performClose does
    /// (Done, the close button, Close in the Window menu), and Escape goes
    /// through it; the window going away (as when the app quits) does not.
    func testOnlyThePersonsClosingIsTold() {
        let window = WelcomeWindow(contentRect: NSRect(x: 0, y: 0, width: Welcome.width, height: 400),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        XCTAssertTrue(window.delegate === window)
        var told = 0
        window.closedByPerson = { told += 1 }
        window.close()
        XCTAssertEqual(told, 0, "The window going away was taken for the person's closing")
        window.performClose(nil)
        XCTAssertEqual(told, 1)
        window.cancelOperation(nil)
        XCTAssertEqual(told, 2, "Escape")
        XCTAssertTrue(window.windowShouldClose(window))
        XCTAssertEqual(told, 3)
        XCTAssertFalse(window.isVisible)
    }

    // MARK: Open at login

    func testOpenAtLoginShowsWhatTheSystemAnswers() {
        let fake = FakeLoginItem()
        let center = NotificationCenter()
        let login = OpenAtLogin(item: fake.item, notificationCenter: center)
        XCTAssertFalse(login.isOn)
        login.set(true)
        XCTAssertEqual(fake.registered, 1)
        XCTAssertTrue(login.isOn)
        XCTAssertNil(login.error)
        login.set(false)
        XCTAssertFalse(login.isOn)

        fake.needsApproval = true
        login.set(true)
        XCTAssertEqual(login.status, .requiresApproval)
        XCTAssertTrue(login.isOn, "Waiting for approval shows the switch on")
        login.openLoginItems()
        XCTAssertEqual(fake.settingsOpened, 1)

        // Approved in System Settings: seen when the app becomes active.
        fake.status = .enabled
        XCTAssertEqual(login.status, .requiresApproval)
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(login.status, .enabled)

        fake.failure = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not allowed."])
        login.set(false)
        XCTAssertEqual(login.error, "Could not change Open at login: Not allowed.")
        XCTAssertTrue(login.isOn)
    }

    // MARK: The switches

    /// Differentiate without color shows and sets the model's setting, and
    /// leaves Open at login alone.
    func testDifferentiateWithoutColorSetsTheModels() {
        let fake = FakeLoginItem()
        let login = OpenAtLogin(item: fake.item, notificationCenter: NotificationCenter())
        let model = model(.claude, claude: FakeSource())
        let icons = IconPlaceChoice(defaults: nil)
        let color = WelcomeSwitch.differentiateWithoutColor.isOn(model: model, login: login, icons: icons)
        model.differentiatesWithoutColor = false
        XCTAssertFalse(color.wrappedValue)
        color.wrappedValue = true
        XCTAssertTrue(model.differentiatesWithoutColor)
        color.wrappedValue = false
        XCTAssertFalse(model.differentiatesWithoutColor)
        XCTAssertEqual(fake.registered, 0)
        XCTAssertFalse(login.isOn)
        XCTAssertEqual(icons.place, .both)
    }

    /// Open at login shows and sets the app's one Open at login, waiting
    /// for approval included, and leaves the model's setting alone.
    func testOpenAtLoginSetsTheSharedOne() {
        let fake = FakeLoginItem()
        let login = OpenAtLogin(item: fake.item, notificationCenter: NotificationCenter())
        let model = model(.claude, claude: FakeSource())
        model.differentiatesWithoutColor = false
        let icons = IconPlaceChoice(defaults: nil)
        let atLogin = WelcomeSwitch.openAtLogin.isOn(model: model, login: login, icons: icons)
        XCTAssertFalse(atLogin.wrappedValue)
        atLogin.wrappedValue = true
        XCTAssertEqual(fake.registered, 1)
        XCTAssertTrue(login.isOn)
        XCTAssertTrue(atLogin.wrappedValue)
        atLogin.wrappedValue = false
        XCTAssertFalse(login.isOn)
        fake.needsApproval = true
        atLogin.wrappedValue = true
        XCTAssertEqual(login.status, .requiresApproval)
        XCTAssertTrue(atLogin.wrappedValue, "Waiting for approval shows the switch on")
        XCTAssertFalse(model.differentiatesWithoutColor)
        XCTAssertEqual(icons.place, .both)
    }

    // MARK: The key

    /// The key's last two rows say what the snow shows after a change and
    /// while sub-agents work, in the mode in force; the first four are the
    /// same in both.
    func testTheKeysLastRowsFollowTheSwitch() {
        func rows(_ shaped: Bool) -> [String] {
            KeyRow.allCases.map { "\($0.name(differentiatingWithoutColor: shaped)): \($0.meaning(differentiatingWithoutColor: shaped))" }
        }
        let common = ["Working: a session is at work", "Needs you: a session is waiting for you",
                      "Finished: a session is done", "More snow: Claude is working harder"]
        XCTAssertEqual(rows(false), common + ["Flecks of color: something just changed", "Violet in the rings: sub-agents are at work"])
        XCTAssertEqual(rows(true), common + ["A wide ripple: something just changed", "Trailing dots: a session's sub-agents are at work"])
    }

    /// The width of `text` on one line, as SwiftUI sets it off screen.
    private func lineWidth(_ text: Text) -> CGFloat {
        let host = NSHostingView(rootView: text.fixedSize())
        XCTAssertNil(host.window)
        return host.fittingSize.width
    }

    /// `view`'s size as it fits, off screen.
    private func fitted(_ view: some View) -> NSSize {
        let host = NSHostingView(rootView: view)
        XCTAssertNil(host.window)
        return host.fittingSize
    }

    /// The room a card gives its words: the window less its margins.
    private var cardWidth: CGFloat { Welcome.width - 2 * 24 }

    /// The width of a small switch, as the rows draw it.
    private var switchWidth: CGFloat {
        fitted(Toggle("", isOn: .constant(true)).toggleStyle(.switch).controlSize(.small).labelsHidden().fixedSize()).width
    }

    /// Every name of the key fits the names' column (118 points) in either
    /// mode.
    func testTheKeysNamesFitTheirColumn() {
        for shaped in [false, true] {
            for row in KeyRow.allCases {
                let name = row.name(differentiatingWithoutColor: shaped)
                XCTAssertLessThanOrEqual(lineWidth(Text(name).font(.system(size: 13, weight: .medium))), 118, name)
            }
        }
    }

    /// The line under each switch, and the screen saver's, stands on one
    /// line beside its control: the card's width less the 12 points kept
    /// between the words and the control.
    func testEachRowsWordsAreOneLine() throws {
        let savers = try StandInScreenSavers()
        defer { savers.remove() }
        let button = fitted(WelcomeScreenSaverButton(screenSaver: try savers.model()).fixedSize()).width
        let rows: [(words: String, control: CGFloat)] = [WelcomeSwitch.differentiateWithoutColor, .openAtLogin, .menuBarIcon]
            .map { ($0.words, switchWidth) } + [(WelcomeScreenSaverRow.words, button)]
        for (words, control) in rows {
            XCTAssertLessThanOrEqual(lineWidth(Text(words).font(.system(size: 11))), cardWidth - 12 - control, words)
        }
    }

    // MARK: The gestures

    /// Three gestures side by side; each caption is at most two lines, broken
    /// where it is written to be and nowhere else in its column, and is
    /// heard as one sentence.
    func testTheCaptionsAreAtMostTwoLinesInTheirColumns() {
        XCTAssertEqual(GlobeGesture.allCases, [.drag, .resize, .doubleClick])
        let column = (cardWidth - 2 * GlobeGesture.spacing) / 3
        XCTAssertGreaterThanOrEqual(column, GlobeGesture.drawingSide)
        for gesture in GlobeGesture.allCases {
            let lines = gesture.caption.split(separator: "\n").map(String.init)
            XCTAssertLessThanOrEqual(lines.count, 2, gesture.caption)
            XCTAssertEqual(lines.joined(separator: " "), gesture.words)
            for line in lines {
                XCTAssertLessThanOrEqual(lineWidth(Text(line).font(.system(size: GlobeGesture.captionSize))), column, line)
            }
        }
    }

    // MARK: The screen saver's row

    /// The row as card 4 draws it, room above it included, at the card's width.
    private func rowHeight(_ screenSaver: ScreenSaverControlModel) -> CGFloat {
        fitted(WelcomeScreenSaverRow(screenSaver: screenSaver, look: WelcomeLook(dark: true)).frame(width: cardWidth)).height
    }

    private func buttonWidth(_ screenSaver: ScreenSaverControlModel) -> CGFloat {
        fitted(WelcomeScreenSaverButton(screenSaver: screenSaver).fixedSize()).width
    }

    /// Install installs, with the look the app holds, and the button then
    /// reads a gray Installed; the line on where to switch it on appears
    /// only while a Snow Globe screen saver is installed; a copy of another
    /// build reads Update; a problem is said under the row. The button has
    /// one width whatever it says.
    func testTheScreenSaversRowInstallsAndSaysWhereToSwitchItOn() throws {
        let savers = try StandInScreenSavers()
        defer { savers.remove() }
        let screenSaver = try savers.model()
        screenSaver.look.scale = 1.3
        func line() -> ScreenSaverLine { ScreenSaverLine(status: screenSaver.status, problem: screenSaver.problem) }
        XCTAssertEqual(screenSaver.status, .notInstalled)
        XCTAssertEqual(line().title, "Install")
        XCTAssertTrue(line().isEnabled)
        let before = rowHeight(screenSaver)
        let width = buttonWidth(screenSaver)

        // What the button does.
        screenSaver.install(look: screenSaver.look)
        XCTAssertEqual(screenSaver.status, .installed)
        XCTAssertNil(screenSaver.problem)
        XCTAssertEqual(ScreenSaverSettings.read(from: savers.folder.appendingPathComponent("look.json")).scale, 1.3)
        XCTAssertEqual(line().title, "Installed")
        XCTAssertFalse(line().isEnabled)
        let installed = rowHeight(screenSaver)
        XCTAssertGreaterThan(installed, before + 10, "No line on where to switch it on")
        XCTAssertEqual(buttonWidth(screenSaver), width, "Installed")

        // A copy of another build: Update, and still where to switch it on.
        let folder = savers.folder.appendingPathComponent("Library/Screen Savers/\(ScreenSaverInstaller.bundleName)")
        try FileManager.default.removeItem(at: folder)
        try makeSaver(at: folder, program: "another build")
        screenSaver.refresh()
        XCTAssertEqual(screenSaver.status, .otherBuild)
        XCTAssertEqual(line().title, "Update")
        XCTAssertTrue(line().isEnabled)
        XCTAssertEqual(rowHeight(screenSaver), installed)
        XCTAssertEqual(buttonWidth(screenSaver), width, "Update")

        // Something else in the way: a gray Install, and the reason under it.
        try FileManager.default.removeItem(at: folder)
        try makeSaver(at: folder, principalClass: "SomeoneElsesView", program: "theirs")
        screenSaver.refresh()
        XCTAssertEqual(screenSaver.status, .blocked)
        XCTAssertEqual(line().note, .reason(ScreenSaverInstaller.Status.blocked.detail))
        XCTAssertGreaterThan(rowHeight(screenSaver), before + 10, "No reason under the row")
        XCTAssertEqual(buttonWidth(screenSaver), width, "Install, gray")
        screenSaver.install(look: screenSaver.look)
        XCTAssertNotNil(screenSaver.problem)
        XCTAssertEqual(line().note, .problem(try XCTUnwrap(screenSaver.problem)))
        XCTAssertGreaterThan(rowHeight(screenSaver), before + 10, "No problem under the row")

        XCTAssertEqual(Set(ScreenSaverLine.titles), ["Install", "Update", "Installed"])
    }

    /// The line names the place for this Mac's macOS, with no full stop
    /// after the place's own "…".
    func testTheLineOnWhereToSwitchItOn() {
        XCTAssertEqual(WelcomeScreenSaverRow.whereToChoose(macOS: 27),
                       "To use it, choose Snow Globe in System Settings › Wallpaper › Screen Saver…")
        XCTAssertEqual(WelcomeScreenSaverRow.whereToChoose(macOS: 15), "To use it, choose Snow Globe in System Settings › Screen Saver")
    }

    /// A build without the screen saver shows no row at all.
    func testNoRowWithoutAScreenSaverInTheBuild() throws {
        let savers = try StandInScreenSavers()
        defer { savers.remove() }
        let screenSaver = try savers.model(bundling: nil)
        XCTAssertEqual(screenSaver.status, .unavailable)
        XCTAssertEqual(rowHeight(screenSaver), 0)
        XCTAssertEqual(ScreenSaverControlModel.standIn.status, .unavailable)
    }

    // MARK: One height

    private func pages(_ pager: WelcomePager, login: OpenAtLogin, screenSaver: ScreenSaverControlModel,
                       dark: Bool = true, shaped: Bool = false) -> some View {
        let model = DemoModel(source: .claude, claude: ClaudeActivityMonitor(source: FakeSource()), defaults: nil, mirror: nil)
        model.differentiatesWithoutColor = shaped
        return WelcomePages(model: model, pager: pager, login: login, icons: IconPlaceChoice(defaults: nil),
                            screenSaver: screenSaver, done: {})
            .environment(\.colorScheme, dark ? .dark : .light)
    }

    /// Measured off screen, the four cards are one height and the welcome's
    /// width, in either appearance, with Differentiate without color on or
    /// off (its key changes words), and with card 4 before Install, after
    /// it, and after it with Open at login waiting for approval: so the
    /// window does not jump from card to card, as the switch is flipped, or
    /// as Install is pressed. Card 4 grows by a line in each of those states;
    /// that the height stays the same shows it never becomes the tallest.
    func testTheCardsAreOneHeight() throws {
        enum Options: CaseIterable { case beforeInstall, afterInstall, afterInstallWaiting }
        var heights: [CGFloat] = []
        for dark in [true, false] {
            for shaped in [false, true] {
                for options in Options.allCases {
                    let savers = try StandInScreenSavers()
                    defer { savers.remove() }
                    let screenSaver = try savers.model()
                    let pager = WelcomePager(defaults: try scratchDefaults())
                    let fake = FakeLoginItem()
                    let login = OpenAtLogin(item: fake.item, notificationCenter: NotificationCenter())
                    if options != .beforeInstall { screenSaver.install(look: screenSaver.look) }
                    if options == .afterInstallWaiting { fake.needsApproval = true; login.set(true) }
                    XCTAssertEqual(screenSaver.status, options == .beforeInstall ? .notInstalled : .installed)
                    let host = NSHostingView(rootView: pages(pager, login: login, screenSaver: screenSaver, dark: dark, shaped: shaped))
                    for page in 1...WelcomePager.pageCount {
                        pager.turn(to: page)
                        host.layoutSubtreeIfNeeded()
                        heights.append(host.fittingSize.height)
                    }
                    XCTAssertNil(host.window)
                    XCTAssertEqual(host.fittingSize.width, Welcome.width)
                }
            }
        }
        XCTAssertEqual(Set(heights).count, 1, "Heights \(heights)")
        XCTAssertGreaterThan(heights[0], 250)
    }
}
