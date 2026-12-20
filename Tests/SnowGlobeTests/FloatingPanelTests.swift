#if os(macOS)
import XCTest
import MetalKit
@testable import SnowGlobe

/// One floating panel as the tests use it, with everything a test stands in
/// for: the screens, the hold's clock, resizes applied when the test says so
/// (`frame()`, a display frame passing) instead of on display frames, and the
/// hold's catcher kept off screen. Nothing here puts a window on screen.
@MainActor
final class PanelFixture {
    /// A screen of 2560 x 1440 points, the menu bar's 30 points off
    /// the top of its visible frame.
    static let screen = GlobeScreen(frame: NSRect(x: 0, y: 0, width: 2560, height: 1440),
                                    visibleFrame: NSRect(x: 0, y: 0, width: 2560, height: 1410))

    let panel: FloatingSnowGlobePanel
    /// What the panel's stand-ins read, so that a test can change it.
    private final class World {
        var screens: [GlobeScreen] = []
        var now: TimeInterval = 1000
    }
    private let world = World()
    /// The displays the panel sees; a test may change them (a display unplugged).
    var screens: [GlobeScreen] {
        get { world.screens }
        set { world.screens = newValue }
    }
    /// The hold's clock, in seconds.
    var now: TimeInterval {
        get { world.now }
        set { world.now = newValue }
    }
    /// Every size the panel reported through `userDidResize`, and what the
    /// panel itself held (its size, its window's width) at each report.
    private(set) var reports: [CGFloat] = []
    private(set) var heldWhenReported: [CGFloat] = []
    private(set) var widthWhenReported: [CGFloat] = []
    /// Runs after each report is recorded: a host's own response, such as
    /// storing the size and setting it back.
    var host: ((CGFloat) -> Void)?

    /// A panel with `options`, on `screens`, placed as on its first showing
    /// unless `placed` is false, saving its place (when it has a name) in
    /// `defaults`; closed when `test` ends (if given).
    init(_ options: FloatingSnowGlobePanel.Options, screens: [GlobeScreen] = [PanelFixture.screen],
         defaults: UserDefaults = .standard, placed: Bool = true, closedAfter test: XCTestCase?) {
        world.screens = screens
        let world = world
        panel = FloatingSnowGlobePanel(options: options, capture: nil, environment: .init(
            screens: { world.screens },
            visibleFrame: { _ in world.screens.first?.visibleFrame },
            mainVisibleFrame: { world.screens.first?.visibleFrame },
            now: { world.now },
            resizesOnFrames: false, putsCatcherOnScreen: false, defaults: defaults))
        panel.userDidResize = { [weak self, weak panel] size in
            guard let self, let panel else { return }
            reports.append(size)
            heldWhenReported.append(panel.options.size)
            widthWhenReported.append(panel.window.frame.width)
            host?(size)
        }
        if let test { test.addTeardownBlock { [panel] in panel.close() } }
        if placed { panel.placeInitially(beside: nil) }
    }

    /// The floating globe as the app has it: it resizes by scroll and pinch
    /// from `smallest` up to what fits (or `largest`), and a double-click
    /// takes it out to the center at full size and back to its place and size.
    convenience init(size: CGFloat = 400, smallest: CGFloat = 160,
                     largest: CGFloat = FloatingSnowGlobePanel.Options.sizeRange.upperBound,
                     name: String? = nil, screens: [GlobeScreen] = [PanelFixture.screen],
                     defaults: UserDefaults = .standard, placed: Bool = true, closedAfter test: XCTestCase?) {
        self.init(.init(size: size, frameAutosaveName: name, gestureSizeRange: smallest...largest),
                  screens: screens, defaults: defaults, placed: placed, closedAfter: test)
    }

    /// The view over the sphere that takes the mouse, scroll and pinch.
    var gestureView: NSView { panel.gestureView }
    /// The hold's catcher window, once there has been a hold.
    var catcher: GlobeCatcherWindow? { panel.hold.catcher }
    /// Whether a hold is on now (by `now`).
    var isHolding: Bool { panel.hold.checkActive() }
    /// A display frame passes: what scrolling and pinching gathered is applied.
    func frame() { panel.applyPendingResize() }

    func forgetReports() { reports = []; heldWhenReported = []; widthWhenReported = [] }

    var center: NSPoint { NSPoint(x: panel.window.frame.midX, y: panel.window.frame.midY) }

    /// Press on the sphere, move the pointer by each step in turn, release.
    func press(clicks: Int = 1, moves: [CGVector] = []) {
        var point = center
        gestureView.mouseDown(with: GestureEvents.mouse(.leftMouseDown, at: point, clicks: clicks))
        for move in moves {
            point.x += move.dx
            point.y += move.dy
            gestureView.mouseDragged(with: GestureEvents.mouse(.leftMouseDragged, at: point, clicks: clicks))
        }
        gestureView.mouseUp(with: GestureEvents.mouse(.leftMouseUp, at: point, clicks: clicks))
    }

    /// Drag the globe so its frame's origin lands on `origin`.
    func drag(to origin: NSPoint, file: StaticString = #filePath, line: UInt = #line) {
        let frame = panel.window.frame
        let half = CGVector(dx: (origin.x - frame.minX) / 2, dy: (origin.y - frame.minY) / 2)
        press(moves: [half, half])
        XCTAssertEqual(panel.window.frame.origin, origin, "The drag did not land where meant", file: file, line: line)
    }

    /// Two quick clicks, as AppKit reports them; the first may slip.
    func doubleClick(slip: CGVector? = nil) {
        press(clicks: 1, moves: slip.map { [$0] } ?? [])
        press(clicks: 2)
    }

    /// One scroll gesture over the sphere: `steps` events of `delta`, a frame after each.
    func scroll(_ delta: Int32, steps: Int) {
        gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .began))
        for _ in 0..<steps {
            gestureView.scrollWheel(with: GestureEvents.scroll(delta, phase: .changed))
            frame()
        }
        gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .ended))
    }

    /// A whole swipe of `delta` points at `point`, through `send`.
    func swipe(_ delta: Int32, at point: NSPoint, _ send: (NSEvent) -> Void) {
        send(GestureEvents.scroll(0, phase: .began, at: point))
        send(GestureEvents.scroll(delta, phase: .changed, at: point))
        send(GestureEvents.scroll(0, phase: .ended, at: point))
    }

    /// What AppKit itself reports for the panel's frame while `body` runs:
    /// "resize" for a frame given a new size (wherever it then is), "move"
    /// for one that only moved. Two entries are two steps on screen.
    func frameChanges(during body: () -> Void) -> [String] {
        final class Seen { var changes: [String] = [] }
        let seen = Seen()
        let center = NotificationCenter.default
        let tokens = [(NSWindow.didMoveNotification, "move"), (NSWindow.didResizeNotification, "resize")].map { name, word in
            center.addObserver(forName: name, object: panel.window, queue: nil) { _ in seen.changes.append(word) }
        }
        body()
        tokens.forEach(center.removeObserver)
        return seen.changes
    }
}

/// The floating panel: what a user or the host sees of it (its window's
/// frame, its size, what it reports, whether and where the hold's catcher is
/// up) and what it saves.
@MainActor
final class FloatingPanelTests: XCTestCase {
    /// Settings of the test's own, where its panels save their place.
    private var store: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // Pacing must not depend on whether this Mac's display is asleep.
        screensAreAwakeForThisTest()
        store = try scratchSettings().defaults
    }

    typealias Panel = FloatingSnowGlobePanel

    /// The smallest globes in the bottom-right corner of the screen's visible frame.
    static let corner = NSRect(x: 2400, y: 0, width: 160, height: 160)
    static let corner80 = NSRect(x: 2480, y: 0, width: 80, height: 80)
    /// The largest globe that fits the screen, centered on it.
    static let full: CGFloat = 1410
    static let centered = NSRect(x: 575, y: 0, width: 1410, height: 1410)
    /// The center of the screen's visible frame.
    static let middle = NSPoint(x: 1280, y: 705)
    /// A globe dropped against the right edge and over the menu bar: 9
    /// points past the edge, 39 over the top.
    static let snug = NSRect(x: 2409, y: 1289, width: 160, height: 160)
    static let snug80 = NSRect(x: 2489, y: 1369, width: 80, height: 80)
    /// With a 400-point globe dropped at (1000, 500): its sphere's center,
    /// and a point in its window's see-through corner. Both are far from
    /// (0, 0)...(400, 400), where an event built with no window would land in
    /// the panel's own coordinates.
    static let sphereCenter = NSPoint(x: 1200, y: 700)
    static let panelCorner = NSPoint(x: 1010, y: 510)

    private func center(of frame: NSRect) -> NSPoint { NSPoint(x: frame.midX, y: frame.midY) }

    /// A frame autosave name of the test's own. AppKit saves the frame under
    /// it in the standard settings; that entry is removed afterwards.
    private func autosaveName() -> String {
        let name = "SnowGlobeTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(name)") }
        return name
    }

    /// What is saved under `name`, decoded.
    private func savedPlace(_ name: String) -> GlobeSavedPlace? {
        store.data(forKey: Panel.homeDefaultsKey(forFrameAutosaveName: name))
            .flatMap { try? JSONDecoder().decode(GlobeSavedPlace.self, from: $0) }
    }

    // MARK: The window

    func testTheWindowFloatsAndNeverTakesFocus() {
        let fixture = PanelFixture(.init(size: 300), placed: false, closedAfter: self)
        let window = fixture.panel.window
        XCTAssertEqual(window.identifier?.rawValue, "snow-globe-floating")
        XCTAssertEqual(window.frame.size, NSSize(width: 300, height: 300))
        XCTAssertEqual(window.level, .floating)
        XCTAssertEqual(window.collectionBehavior, [.fullScreenAuxiliary])
        XCTAssertFalse(window.canBecomeKey, "The panel must not take focus from the user's app")
        XCTAssertFalse(window.canBecomeMain)
    }

    func testTheOptionsSetTheSpacesAndTheLevel() {
        let fixture = PanelFixture(.init(size: 300), placed: false, closedAfter: self)
        fixture.panel.options.appearsOnAllSpaces = true
        XCTAssertEqual(fixture.panel.window.collectionBehavior, [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary])
        fixture.panel.options.level = .statusBar
        XCTAssertEqual(fixture.panel.window.level, .statusBar)
    }

    /// The panel's side stays within 64 and 3,000 points, whether asked for
    /// at the start or afterwards.
    func testTheSideStaysWithinTheLibrarysRange() {
        let cases: [(asked: CGFloat, side: CGFloat)] = [(5, 64), (40, 64), (64, 64), (80, 80), (3000, 3000), (5000, 3000)]
        for (asked, side) in cases {
            let fixture = PanelFixture(.init(size: asked), placed: false, closedAfter: self)
            XCTAssertEqual(fixture.panel.window.frame.width, side, "A panel asked for \(asked) points")
            fixture.panel.options.size = 200
            fixture.panel.options.size = asked
            XCTAssertEqual(fixture.panel.window.frame.width, side, "A panel set to \(asked) points afterwards")
        }
    }

    /// Before the panel has been placed it resizes around its center.
    func testBeforeItIsPlacedAResizeKeepsTheCenter() {
        let fixture = PanelFixture(.init(size: 300), placed: false, closedAfter: self)
        fixture.panel.window.setFrameOrigin(NSPoint(x: 200, y: 200))
        fixture.panel.options.size = 200
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 250, y: 250, width: 200, height: 200))
    }

    func testShowingTheSameContentAgainChangesNothing() {
        let fixture = PanelFixture(.init(size: 240), placed: false, closedAfter: self)
        let container = fixture.panel.window.contentView!
        let content = NSView(frame: .zero)
        fixture.panel.place(content)
        fixture.panel.place(content)
        XCTAssertEqual(container.subviews.count, 2, "Only the drag handle and the content belong in the panel")
        XCTAssertTrue(container.subviews.first === content, "The content must sit under the drag handle")
    }

    /// A view shown before and since moved to another window (as the demo
    /// moves the globe back into its controls) stays there when another view
    /// is shown, and can come back, which lets go of the other.
    func testContentMovedElsewhereIsLeftThereAndCanComeBack() {
        let fixture = PanelFixture(.init(size: 240), placed: false, closedAfter: self)
        let container = fixture.panel.window.contentView!
        let moved = NSView(frame: .zero)
        fixture.panel.place(moved)
        let elsewhere = NSView(frame: .zero)
        elsewhere.addSubview(moved)
        let other = NSView(frame: .zero)
        fixture.panel.place(other)
        XCTAssertTrue(moved.superview === elsewhere, "A view shown elsewhere was taken away")
        XCTAssertEqual(container.subviews.count, 2)
        fixture.panel.place(moved)
        XCTAssertTrue(moved.superview === container)
        XCTAssertNil(other.superview)
        XCTAssertEqual(container.subviews.count, 2)
    }

    func testTheFrameIsSavedAndRestored() {
        let name = autosaveName()
        let first = PanelFixture(.init(size: 260, frameAutosaveName: name), placed: false, closedAfter: nil)
        first.panel.window.setFrameOrigin(NSPoint(x: 123, y: 345))
        first.panel.window.saveFrame(usingName: name)
        first.panel.close()
        XCTAssertNotNil(UserDefaults.standard.string(forKey: "NSWindow Frame \(name)"), "The frame was not saved")
        let second = PanelFixture(.init(size: 260, frameAutosaveName: name), placed: false, closedAfter: self)
        XCTAssertTrue(second.panel.window.setFrameUsingName(name))
        XCTAssertEqual(second.panel.window.frame.origin.x, 123, accuracy: 0.5)
        XCTAssertEqual(second.panel.window.frame.origin.y, 345, accuracy: 0.5)
    }

    // MARK: Dragging and clicks

    /// The panel finds the globe in its window through the library's registry,
    /// and the renderer presents a drag itself: transaction mode on during
    /// the drag, restored after, the last wanted origin applied; a paused
    /// globe presents none. (One scene after another on the same renderer.)
    func testADragIsPresentedByTheGlobeFoundThroughTheRegistry() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let renderer = try ParticleRenderer()
        let view = PacedMTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: renderer.device)
        view.delegate = renderer
        let pacer = FramePacer()
        pacer.attach(view: view, renderer: renderer)
        addTeardownBlock { pacer.detach() }
        let fixture = PanelFixture(.init(size: 240), placed: false, closedAfter: self)
        let window = fixture.panel.window
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 240, height: 240))
        host.addSubview(view)
        window.contentView!.addSubview(host)
        XCTAssertTrue(PacedMTKView.globe(in: window) === view, "The registry did not find the globe in its window")
        XCTAssertTrue(view.pacer === pacer)
        XCTAssertFalse(view.presentsWithTransaction)

        XCTAssertTrue(renderer.beginDragPresentation(in: window, view: view))
        XCTAssertTrue(view.presentsWithTransaction)
        renderer.dragPresentation?.pendingOrigin = NSPoint(x: 410, y: 220)
        renderer.endDragPresentation()
        XCTAssertFalse(renderer.isDragPresenting)
        XCTAssertFalse(view.presentsWithTransaction, "Transaction mode was not restored")
        XCTAssertEqual(window.frame.origin, NSPoint(x: 410, y: 220), "The last wanted origin was lost")

        // A paused view is not drawing, so the drag moves the window directly.
        pacer.hostPaused = true
        XCTAssertFalse(renderer.beginDragPresentation(in: window, view: view))
        pacer.hostPaused = false

        // Moving the view out of the window removes it from the registry.
        host.removeFromSuperview()
        XCTAssertNil(PacedMTKView.globe(in: window))
    }

    /// At its first showing the globe gets a home: here placed against the
    /// right edge of a small screen, it grows inward from there and comes
    /// back to exactly that place.
    func testTheFirstShowingSetsTheHome() {
        let small = GlobeScreen(frame: NSRect(x: 0, y: 0, width: 1000, height: 700),
                                visibleFrame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        let fixture = PanelFixture(size: 300, screens: [small], closedAfter: self)
        let first = fixture.panel.window.frame
        XCTAssertEqual(first, NSRect(x: 700, y: 200, width: 300, height: 300))
        fixture.panel.options.size = 600
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 400, y: 50, width: 600, height: 600))
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame, first, "Not back at the place of its first showing")
    }

    /// Given a place for its first showing, with nothing saved, the globe is
    /// centered there, and that is its home: saved, grown from and shrunk
    /// back to, and gone back to after a double-click out to the center.
    func testWithNothingSavedTheFirstShowingIsCenteredWhereTheHostAsks() {
        let name = autosaveName()
        let fixture = PanelFixture(size: 300, name: name, defaults: store, placed: false, closedAfter: self)
        fixture.panel.placeInitially(centeredAt: NSPoint(x: 1500, y: 700))
        let first = NSRect(x: 1350, y: 550, width: 300, height: 300)
        XCTAssertEqual(fixture.panel.window.frame, first)
        XCTAssertEqual(savedPlace(name), GlobeSavedPlace(home: GlobeHome(frame: first), wayBack: nil))
        fixture.panel.options.size = 600
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 1200, y: 400, width: 600, height: 600))
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame, first, "Not back at the place of its first showing")
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, first, "The double-click did not come back to the first place")
    }

    /// A first place that would reach past the visible frame is moved the
    /// least distance that keeps the globe inside it, on the screen that
    /// holds the point asked for; that is its home.
    func testAFirstPlacePastTheEdgeIsKeptInsideTheVisibleFrame() {
        let left = GlobeScreen(frame: NSRect(x: -1280, y: 0, width: 1280, height: 800),
                               visibleFrame: NSRect(x: -1280, y: 0, width: 1280, height: 770))
        let fixture = PanelFixture(size: 300, screens: [PanelFixture.screen, left], placed: false, closedAfter: self)
        fixture.panel.placeInitially(centeredAt: NSPoint(x: 2500, y: 1400))
        let first = NSRect(x: 2260, y: 1110, width: 300, height: 300)
        XCTAssertEqual(fixture.panel.window.frame, first)
        fixture.panel.options.size = 600
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame, first)

        let other = PanelFixture(size: 300, screens: [PanelFixture.screen, left], placed: false, closedAfter: self)
        other.panel.placeInitially(centeredAt: NSPoint(x: -100, y: 790))
        XCTAssertEqual(other.panel.window.frame, NSRect(x: -300, y: 470, width: 300, height: 300),
                       "Not kept inside the visible frame of the screen that holds the point")
    }

    /// A saved place wins over the place the host asks for at the first showing.
    func testASavedPlaceWinsOverTheFirstPlaceAsked() {
        let name = autosaveName()
        let first = PanelFixture(size: 160, name: name, defaults: store, closedAfter: nil)
        first.drag(to: Self.corner.origin)
        first.panel.window.saveFrame(usingName: name)
        first.panel.close()

        let next = PanelFixture(size: 160, name: name, defaults: store, placed: false, closedAfter: self)
        next.panel.placeInitially(centeredAt: Self.middle)
        XCTAssertEqual(next.panel.window.frame, Self.corner, "The first place asked moved a globe that had a place")
        XCTAssertEqual(savedPlace(name), GlobeSavedPlace(home: GlobeHome(frame: Self.corner), wayBack: nil))
    }

    /// Where a drag drops the globe is where it grows from and shrinks back to.
    func testADragThatMovesTheGlobeSetsItsHome() {
        let fixture = PanelFixture(size: 300, closedAfter: self)
        fixture.drag(to: NSPoint(x: 1000, y: 500))
        fixture.panel.options.size = 800
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 750, y: 250, width: 800, height: 800))
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 1000, y: 500, width: 300, height: 300))
    }

    /// Grown and shifted inward from the right edge, a click, or a drag that
    /// ends where it began, leaves the globe where it is, and back at its old
    /// size it is exactly where it was dropped.
    func testAClickOrADragThatEndsWhereItBeganLeavesTheHome() {
        let fixture = PanelFixture(size: 300, closedAfter: self)
        fixture.drag(to: NSPoint(x: 2260, y: 500))
        fixture.panel.options.size = 800
        let grown = NSRect(x: 1760, y: 250, width: 800, height: 800)
        XCTAssertEqual(fixture.panel.window.frame, grown)
        fixture.press()
        fixture.press(moves: [CGVector(dx: -60, dy: 30), CGVector(dx: 60, dy: -30)])
        XCTAssertEqual(fixture.panel.window.frame, grown)
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 2260, y: 500, width: 300, height: 300),
                       "A press that moved nothing moved the home")
    }

    /// A resize in the middle of a drag grows around where the globe is now,
    /// not around the home the drag is leaving; where it is dropped, at its
    /// size then, is its home.
    func testAResizeDuringADragGrowsAroundWhereTheGlobeIsNow() {
        let fixture = PanelFixture(size: 300, closedAfter: self)
        fixture.drag(to: NSPoint(x: 2260, y: 500))
        let view = fixture.gestureView
        view.mouseDown(with: GestureEvents.mouse(.leftMouseDown, at: NSPoint(x: 2410, y: 650), clicks: 1))
        view.mouseDragged(with: GestureEvents.mouse(.leftMouseDragged, at: NSPoint(x: 1410, y: 650), clicks: 1))
        fixture.panel.options.size = 320
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 1250, y: 490, width: 320, height: 320))
        view.mouseUp(with: GestureEvents.mouse(.leftMouseUp, at: NSPoint(x: 1410, y: 650), clicks: 1))
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 1260, y: 500, width: 320, height: 320))
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 1270, y: 510, width: 300, height: 300),
                       "The home is not the center where it was dropped")
    }

    /// A press that ends within three points of where it began is a click:
    /// the globe follows the pointer and goes back, and its home stays.
    func testAPressThatEndsWithinThreePointsIsAClick() {
        let fixture = PanelFixture(size: 300, closedAfter: self)
        fixture.drag(to: NSPoint(x: 300, y: 200))
        let placed = fixture.panel.window.frame
        for slip in [CGVector(dx: 1, dy: 0), CGVector(dx: -1, dy: 2), CGVector(dx: 0, dy: -3), CGVector(dx: 3, dy: 0)] {
            XCTAssertEqual(fixture.frameChanges { fixture.press(moves: [slip]) }, ["move", "move"],
                           "It follows the pointer, and goes back")
            XCTAssertEqual(fixture.panel.window.frame, placed, "A click that slipped by \(slip) left the globe moved")
        }
        fixture.panel.options.size = 600
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame, placed, "A click that slipped moved the home")
    }

    /// A move of four points is a drag: the globe stays where it was dropped,
    /// and that is its home.
    func testAMoveOfMoreThanThreePointsIsADrag() {
        let fixture = PanelFixture(size: 300, closedAfter: self)
        fixture.drag(to: NSPoint(x: 300, y: 200))
        fixture.press(moves: [CGVector(dx: 0, dy: 4)])
        let dropped = NSRect(x: 300, y: 204, width: 300, height: 300)
        XCTAssertEqual(fixture.panel.window.frame, dropped)
        fixture.panel.options.size = 600
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame, dropped)
    }

    /// A drag that wanders off and ends within three points of where it began is no drag either.
    func testADragThatWandersAndEndsWithinThreePointsIsAClick() {
        let fixture = PanelFixture(size: 300, closedAfter: self)
        fixture.drag(to: NSPoint(x: 300, y: 200))
        fixture.press(moves: [CGVector(dx: 200, dy: 90), CGVector(dx: -199, dy: -88)])
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 300, y: 200, width: 300, height: 300))
    }

    /// An event's own position is turned from Quartz's coordinates (origin at
    /// the top-left of the primary screen, y down) into AppKit's (origin at
    /// its bottom-left, y up), on the primary screen and on one above it.
    func testAnEventsQuartzPositionIsTurnedIntoAppKits() {
        XCTAssertEqual(GlobeEventLocation.appKitPoint(fromQuartz: CGPoint(x: 300, y: 40), primaryScreenHeight: 1440),
                       NSPoint(x: 300, y: 1400))
        XCTAssertEqual(GlobeEventLocation.appKitPoint(fromQuartz: CGPoint(x: -120, y: -500), primaryScreenHeight: 1440),
                       NSPoint(x: -120, y: 1940))
    }

    /// Only the sphere is the handle, at the smallest size too: at 80 points
    /// its radius is 35.6, so a press 35 points from the center is the
    /// globe's and one 37 points from it is not, in every direction.
    func testOnlyTheSphereIsTheHandle() {
        let fixture = PanelFixture(.init(size: 80), placed: false, closedAfter: self)
        XCTAssertEqual(fixture.panel.window.frame.width, 80)
        XCTAssertEqual(80 * CGFloat(ParticleRenderer.globeRadiusFraction), 35.6, accuracy: 1e-5)
        let view = fixture.gestureView
        let middle = NSPoint(x: view.frame.midX, y: view.frame.midY)
        let directions: [CGVector] = [CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0),
                                      CGVector(dx: 0, dy: -1), CGVector(dx: 0.6, dy: 0.8), CGVector(dx: -0.8, dy: -0.6)]
        for d in directions {
            XCTAssertTrue(view.hitTest(NSPoint(x: middle.x + 35 * d.dx, y: middle.y + 35 * d.dy)) === view,
                          "A press 35 points from the center (\(d)) is not the globe's")
            XCTAssertNil(view.hitTest(NSPoint(x: middle.x + 37 * d.dx, y: middle.y + 37 * d.dy)),
                         "A press 37 points from the center (\(d)) is the globe's")
        }
    }

    // MARK: Resizing by scroll and pinch

    /// Finger up is a positive amount under either Natural scrolling setting:
    /// with it on, macOS flips the delta and marks the event, and the flip is undone.
    func testTheScrollsSignIsUndoneForNaturalScrolling() {
        let tuning = GlobeResizeTuning.self
        let travel = tuning.pointsPerDoubling
        XCTAssertEqual(tuning.doublings(scrollDeltaY: travel, precise: true, invertedFromDevice: false), 1, accuracy: 1e-12)
        XCTAssertEqual(tuning.doublings(scrollDeltaY: -travel, precise: true, invertedFromDevice: false), -1, accuracy: 1e-12)
        XCTAssertEqual(tuning.doublings(scrollDeltaY: -travel, precise: true, invertedFromDevice: true), 1, accuracy: 1e-12)
        XCTAssertEqual(tuning.doublings(scrollDeltaY: travel, precise: true, invertedFromDevice: true), -1, accuracy: 1e-12)
    }

    /// Sizes multiply: the same scroll is the same proportion small and
    /// large. The limits hold at both ends, for the library's tests' range
    /// and for the app's, which reaches exactly 80; a globe already above the
    /// top grows no further and shrinks to the top.
    func testSizesMultiplyAndStayWithinTheLimits() {
        let tuning = GlobeResizeTuning.self
        for limits: ClosedRange<CGFloat> in [160...1410, 80...1410] {
            let low = limits.lowerBound
            XCTAssertEqual(tuning.size(from: 200, doublings: 0.25, within: limits) / 200,
                           tuning.size(from: 800, doublings: 0.25, within: limits) / 800, accuracy: 1e-12)
            XCTAssertEqual(tuning.size(from: 600, doublings: -1, within: limits), 300, accuracy: 1e-9)
            XCTAssertEqual(tuning.size(from: 1000, doublings: 5, within: limits), 1410)
            XCTAssertEqual(tuning.size(from: 300, doublings: -5, within: limits), low)
            XCTAssertEqual(tuning.size(from: 2 * low, doublings: -1, within: limits), low)
            XCTAssertEqual(tuning.size(from: low, doublings: 1, within: limits), 2 * low)
            XCTAssertEqual(tuning.size(from: 1800, doublings: 0.1, within: limits), 1800)
            XCTAssertEqual(tuning.size(from: 1800, doublings: -0.1, within: limits), 1410)
        }
    }

    func testAPinchToTwiceTheSpreadIsPinchStrengthDoublings() {
        XCTAssertEqual(GlobeResizeTuning.doublings(magnification: 1), GlobeResizeTuning.pinchStrength, accuracy: 1e-12)
        XCTAssertLessThan(GlobeResizeTuning.doublings(magnification: -0.2), 0)
    }

    /// Finger up grows the globe, by the same amount under either Natural scrolling setting.
    func testFingerUpGrowsTheGlobeUnderEitherNaturalScrollingSetting() {
        for inverted in [false, true] {
            let fixture = PanelFixture(size: 400, closedAfter: self)
            fixture.gestureView.scrollWheel(with: GestureEvents.scroll(inverted ? -30 : 30, phase: .began, inverted: inverted))
            fixture.frame()
            XCTAssertEqual(fixture.panel.options.size, 400 * pow(2, 30 / GlobeResizeTuning.pointsPerDoubling), accuracy: 1e-9,
                           "Finger up must grow the globe (Natural scrolling \(inverted ? "on" : "off"))")
        }
    }

    func testFingerDownShrinksTheGlobeUnderEitherNaturalScrollingSetting() {
        for inverted in [false, true] {
            let fixture = PanelFixture(size: 400, closedAfter: self)
            fixture.gestureView.scrollWheel(with: GestureEvents.scroll(inverted ? 30 : -30, phase: .began, inverted: inverted))
            fixture.frame()
            XCTAssertEqual(fixture.panel.options.size, 400 * pow(2, -30 / GlobeResizeTuning.pointsPerDoubling), accuracy: 1e-9,
                           "Finger down must shrink the globe (Natural scrolling \(inverted ? "on" : "off"))")
        }
    }

    /// A mouse wheel sends no phases; a notch away from the user is one step up.
    func testAWheelNotchIsOneStep() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(1, precise: false))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, 400 * pow(2, 1 / GlobeResizeTuning.linesPerDoubling), accuracy: 1e-9)
    }

    /// A pinch over the sphere resizes by the spread of the fingers; the
    /// amounts of one frame add up.
    func testAPinchOverTheSphereResizes() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.gestureView.magnify(with: GestureEvents.pinch(0.25, phase: .began))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, 400 * pow(1.25, GlobeResizeTuning.pinchStrength), accuracy: 1e-9)
        fixture.gestureView.magnify(with: GestureEvents.pinch(-0.125, phase: .changed))
        fixture.gestureView.magnify(with: GestureEvents.pinch(0, phase: .ended))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, 400 * pow(1.25 * 0.875, GlobeResizeTuning.pinchStrength), accuracy: 1e-9)
    }

    /// The size stays where the finger lifted: the glide macOS sends after a
    /// flick changes nothing.
    func testTheGlideAfterAFlickChangesNothing() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(20, phase: .began))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(40, phase: .changed))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .ended))
        fixture.frame()
        let lifted = fixture.panel.options.size
        XCTAssertGreaterThan(lifted, 400)
        for (delta, phase) in [(Int32(60), NSEvent.Phase.began), (50, .changed), (20, .changed), (0, .ended)] {
            fixture.gestureView.scrollWheel(with: GestureEvents.scroll(delta, momentum: phase))
        }
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, lifted, "The glide after the finger lifted changed the size")
    }

    /// A scroll or pinch that began over another window and drifts onto the globe changes nothing.
    func testAGestureThatBeganElsewhereDoesNothing() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(40, phase: .changed))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(40, phase: .changed))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .ended))
        fixture.gestureView.magnify(with: GestureEvents.pinch(0.375, phase: .changed))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, 400, "A gesture that began elsewhere resized the globe")
        XCTAssertEqual(fixture.reports, [])
    }

    /// A scroll whose beginning (fingers touching, then moving) the globe saw counts.
    func testAScrollThatBeganOnTheGlobeCounts() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .mayBegin))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(30, phase: .began))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(30, phase: .changed))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, 400 * pow(2, 60 / GlobeResizeTuning.pointsPerDoubling), accuracy: 1e-9)
    }

    /// Many events in one frame make one change of the frame and one report,
    /// of the size clamped to the screen, which the panel and its window
    /// already hold; a host that stores it and sets it back changes nothing more.
    func testOneFrameMakesOneResizeAndOneReportOfTheClampedSize() {
        let screen = GlobeScreen(frame: NSRect(x: 0, y: 0, width: 1000, height: 700),
                                 visibleFrame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        let fixture = PanelFixture(size: 400, screens: [screen], closedAfter: self)
        fixture.host = { [unowned fixture] in fixture.panel.options.size = $0 }
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(5, phase: .began))
        for _ in 0..<12 { fixture.gestureView.scrollWheel(with: GestureEvents.scroll(120, phase: .changed)) }
        XCTAssertEqual(fixture.panel.options.size, 400, "Nothing may change before the frame")
        XCTAssertEqual(fixture.frameChanges { fixture.frame() }, ["resize"], "One change of the frame for the whole frame")
        XCTAssertEqual(fixture.reports, [700], "One report, of the size clamped to the screen")
        XCTAssertEqual(fixture.heldWhenReported, [700])
        XCTAssertEqual(fixture.widthWhenReported, [700])
    }

    /// At the top, scrolling further up changes nothing and reports nothing.
    func testAtTheTopScrollingFurtherUpChangesNothing() {
        let fixture = PanelFixture(size: 1410, closedAfter: self)
        let top = fixture.panel.window.frame
        XCTAssertEqual(fixture.frameChanges { fixture.scroll(120, steps: 3) }, [])
        XCTAssertEqual(fixture.panel.window.frame, top)
        XCTAssertEqual(fixture.reports, [])
    }

    /// A size set by the host is not reported back to it.
    func testASizeSetByTheHostIsNotReported() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame.width, 300)
        XCTAssertEqual(fixture.reports, [])
    }

    /// The largest size is the shorter side of a visible frame, within the library's range.
    func testTheLargestSizeIsTheShorterSideOfTheVisibleFrame() {
        XCTAssertEqual(Panel.largestSize(fitting: NSRect(x: 0, y: 25, width: 2560, height: 1410)), 1410)
        XCTAssertEqual(Panel.largestSize(fitting: NSRect(x: 0, y: 0, width: 1200, height: 1900)), 1200)
        XCTAssertEqual(Panel.largestSize(fitting: NSRect(x: 0, y: 0, width: 4000, height: 2100)), 2100,
                       "A 32-inch 4K display at full resolution must fit")
        XCTAssertEqual(Panel.largestSize(fitting: NSRect(x: 0, y: 0, width: 9000, height: 5000)), 3000)
        XCTAssertEqual(Panel.largestSize(fitting: nil), 3000)
    }

    func testScrollingUpStopsAtWhatFitsTheScreen() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        XCTAssertEqual(fixture.panel.largestSize, 1410)
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(3000, phase: .began))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, 1410)
        XCTAssertEqual(fixture.panel.window.frame.width, 1410)
    }

    /// On a smaller screen the globe grows only to what fits there.
    func testOnASmallerScreenTheGlobeGrowsOnlyToWhatFitsThere() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.screens = [GlobeScreen(frame: NSRect(x: 0, y: 0, width: 1440, height: 875),
                                       visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875))]
        XCTAssertEqual(fixture.panel.largestSize, 875)
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(3000, phase: .began))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, 875)
    }

    /// Scrolling down stops at exactly the host's smallest size (the app's
    /// is 80) and tells the host once; more scrolling down changes nothing
    /// and tells nothing; one doubling up is twice the smallest again.
    func testScrollingDownStopsAtExactlyTheHostsSmallestSize() {
        let doubling = Int32(GlobeResizeTuning.pointsPerDoubling)
        for smallest: CGFloat in [160, 80] {
            let fixture = PanelFixture(size: 2 * smallest, smallest: smallest, closedAfter: self)
            fixture.scroll(-doubling, steps: 3)   // three halvings asked for; one is allowed
            XCTAssertEqual(fixture.panel.options.size, smallest, "Scrolling down did not stop at exactly \(smallest)")
            XCTAssertEqual(fixture.panel.window.frame.width, smallest)
            XCTAssertEqual(fixture.reports, [smallest], "The host was not told \(smallest), once")
            XCTAssertEqual(fixture.frameChanges { fixture.scroll(-doubling, steps: 2) }, [],
                           "More scrolling down at the bottom changed the frame")
            XCTAssertEqual(fixture.reports, [smallest], "More scrolling down at the bottom told the host something")
            fixture.scroll(doubling, steps: 1)
            XCTAssertEqual(fixture.panel.options.size, 2 * smallest)
            XCTAssertEqual(fixture.reports, [smallest, 2 * smallest])
        }
    }

    // MARK: The home and where the panel is placed

    /// Grown out of a corner until it shifts inward, then shrunk in many
    /// small steps of another size, the globe is in its corner exactly: by
    /// scroll, by the slider's path (`options.size`), and grown by one and
    /// shrunk by the other. At the library's tests' smallest size and at the app's.
    func testShrinkingAfterGrowingFromACornerReturnsToTheExactFrame() {
        for (smallest, corner) in [(CGFloat(160), Self.corner), (80, Self.corner80)] {
            let fixture = PanelFixture(size: smallest, smallest: smallest, closedAfter: self)
            fixture.drag(to: corner.origin)

            // By scroll: 7 points at a time up to the top, 5 at a time down to the bottom.
            var shifted = false
            fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .began))
            for _ in 0..<200 {
                fixture.gestureView.scrollWheel(with: GestureEvents.scroll(7, phase: .changed))
                fixture.frame()
                let frame = fixture.panel.window.frame
                XCTAssertTrue(PanelFixture.screen.visibleFrame.contains(frame), "Off the visible frame at \(frame.width)")
                if center(of: frame) != center(of: corner) { shifted = true }
            }
            fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .ended))
            XCTAssertTrue(shifted, "The on-screen shift never acted (from \(smallest))")
            XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 2560 - 1410, y: 0, width: 1410, height: 1410))
            fixture.scroll(-5, steps: 400)
            XCTAssertEqual(fixture.panel.options.size, smallest)
            XCTAssertEqual(fixture.panel.window.frame, corner, "Shrinking did not come back to the corner (from \(smallest))")

            // By the slider's path, up and back down in uneven steps.
            for side in stride(from: 171.3, through: 1400, by: 9.7) { fixture.panel.options.size = side }
            XCTAssertNotEqual(fixture.center, center(of: corner))
            for side in stride(from: 1393.1, through: 165, by: -13.3) { fixture.panel.options.size = side }
            fixture.panel.options.size = smallest
            XCTAssertEqual(fixture.panel.window.frame, corner, "The slider did not bring it back to the corner (from \(smallest))")

            // Grown by the slider, shrunk by scroll.
            fixture.panel.options.size = 1200
            fixture.scroll(-9, steps: 300)
            XCTAssertEqual(fixture.panel.window.frame, corner)
        }
    }

    /// Smaller than when its home was set, the globe is the square centered on
    /// that home; larger again it is back in its corner exactly, by the
    /// slider's path and by scroll.
    func testBelowItsHomesSideTheGlobeIsCenteredOnItsHome() {
        let fixture = PanelFixture(size: 160, smallest: 80, closedAfter: self)
        fixture.drag(to: Self.corner.origin)
        let small = NSRect(x: 2440, y: 40, width: 80, height: 80)
        let route: [(CGFloat, NSRect)] = [(80, small), (160, Self.corner), (400, NSRect(x: 2160, y: 0, width: 400, height: 400)),
                                          (80, small), (160, Self.corner)]
        for (side, frame) in route {
            fixture.panel.options.size = side
            XCTAssertEqual(fixture.panel.window.frame, frame, "At \(side)")
        }
        fixture.scroll(-Int32(GlobeResizeTuning.pointsPerDoubling), steps: 1)
        XCTAssertEqual(fixture.panel.window.frame, small, "Scrolled to 80, not the square centered on the home")
        fixture.scroll(Int32(GlobeResizeTuning.pointsPerDoubling), steps: 1)
        XCTAssertEqual(fixture.panel.window.frame, Self.corner, "Scrolled back to 160, not exactly the corner")
    }

    /// A globe dropped reaching past the visible frame (against the screen's
    /// edge and over the menu bar, as a sphere pushed snug into a corner is)
    /// keeps that reach at every larger size, and comes back to exactly that
    /// spot, by the slider's path and by scroll.
    func testAGlobeDroppedPastTheEdgeKeepsThatReachAndComesBackExactly() {
        let cases: [(CGFloat, NSRect, [CGFloat])] = [(160, Self.snug, [200, 400, 1410, 700, 160]),
                                                    (80, Self.snug80, [120, 160, 400, 1410, 700, 160, 100, 80])]
        for (smallest, snug, sides) in cases {
            let fixture = PanelFixture(size: smallest, smallest: smallest, closedAfter: self)
            fixture.drag(to: snug.origin)
            for side in sides {
                fixture.panel.options.size = side
                XCTAssertEqual(fixture.panel.window.frame.width, side)
                XCTAssertEqual(fixture.panel.window.frame.maxX, snug.maxX, "Lost its reach past the right edge at \(side)")
                XCTAssertEqual(fixture.panel.window.frame.maxY, snug.maxY, "Lost its reach over the top at \(side)")
            }
            XCTAssertEqual(fixture.panel.window.frame, snug, "Not back where it was dropped")
            fixture.scroll(11, steps: 200)
            XCTAssertEqual(fixture.panel.options.size, 1410)
            fixture.scroll(-6, steps: 500)
            XCTAssertEqual(fixture.panel.options.size, smallest)
            XCTAssertEqual(fixture.panel.window.frame, snug, "Scrolled up and down again, not back where it was dropped")
        }
    }

    /// A home on no screen (its display unplugged) still gives a frame fully
    /// inside the visible frame of the nearest screen.
    func testAHomeOnNoScreenGivesAFrameOnTheNearestScreen() {
        let left = GlobeScreen(frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                               visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875))
        let right = GlobeScreen(frame: NSRect(x: 1440, y: 0, width: 2560, height: 1440),
                                visibleFrame: NSRect(x: 1440, y: 0, width: 2560, height: 1410))
        let cases: [(NSPoint, GlobeScreen)] = [(NSPoint(x: 5000, y: 700), right), (NSPoint(x: -800, y: 300), left),
                                               (NSPoint(x: 3000, y: 2600), right), (NSPoint(x: 700, y: -2000), left)]
        for (center, nearest) in cases {
            let frame = GlobeHome(center: center, side: 160).frame(side: 400, screens: [left, right])
            XCTAssertEqual(frame.size, NSSize(width: 400, height: 400))
            XCTAssertTrue(nearest.visibleFrame.contains(frame), "\(frame) for a home at \(center) is not on the nearest screen")
        }
    }

    /// With its display unplugged the globe goes fully onto the other one,
    /// and back to its place when the display comes back.
    func testWhenItsDisplayIsUnpluggedTheGlobeGoesOnTheOtherAndComesBack() {
        let left = GlobeScreen(frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                               visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875))
        let right = GlobeScreen(frame: NSRect(x: 1440, y: 0, width: 2560, height: 1440),
                                visibleFrame: NSRect(x: 1440, y: 0, width: 2560, height: 1410))
        let fixture = PanelFixture(size: 300, screens: [left, right], closedAfter: self)
        fixture.drag(to: NSPoint(x: 3000, y: 600))
        fixture.screens = [left]
        fixture.panel.options.size = 320
        XCTAssertTrue(left.visibleFrame.contains(fixture.panel.window.frame), "Not fully on the remaining screen")
        fixture.screens = [left, right]
        fixture.panel.options.size = 300
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 3000, y: 600, width: 300, height: 300))
    }

    // MARK: The double-click

    /// Out: one double-click takes the globe to the center of its screen at
    /// the largest size that fits, in one change of its frame, and tells the
    /// host the new size once, when the panel and its window already have it.
    /// Back: the next puts it where it was at the size it had, the same way.
    /// And out again. From the library's tests' smallest size and from the app's.
    func testADoubleClickGoesOutToTheCenterAtFullSizeAndBackInOneStepEach() {
        for (size, corner) in [(CGFloat(160), Self.corner), (80, Self.corner80)] {
            let fixture = PanelFixture(size: size, smallest: size, closedAfter: self)
            fixture.drag(to: corner.origin)
            XCTAssertEqual(fixture.panel.largestSize, Self.full)

            XCTAssertEqual(fixture.frameChanges { fixture.doubleClick() }, ["resize"], "Out: the frame must change once")
            XCTAssertEqual(fixture.panel.window.frame, Self.centered, "Not at the center at full size (from \(size))")
            XCTAssertEqual(fixture.panel.options.size, Self.full)
            XCTAssertEqual(fixture.reports, [Self.full], "The host was not told the full size, once")

            XCTAssertEqual(fixture.frameChanges { fixture.doubleClick() }, ["resize"], "Back: the frame must change once")
            XCTAssertEqual(fixture.panel.window.frame, corner, "Not back in its place at its size (from \(size))")
            XCTAssertEqual(fixture.panel.options.size, size)
            XCTAssertEqual(fixture.reports, [Self.full, size], "The host was not told the earlier size, once")

            fixture.doubleClick()
            XCTAssertEqual(fixture.panel.window.frame, Self.centered)
            XCTAssertEqual(fixture.reports, [Self.full, size, Self.full])
            XCTAssertEqual(fixture.heldWhenReported, fixture.reports, "The host was told before the panel held the new size")
            XCTAssertEqual(fixture.widthWhenReported, fixture.reports, "The host was told before the window had the new size")
        }
    }

    /// The size to go back to is the size the globe has at the double-click,
    /// not the side it had when its home was set; and a resize leaves the home.
    func testTheSizeToGoBackToIsTheSizeAtTheDoubleClick() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: Self.corner.origin)
        fixture.panel.options.size = 400
        let resized = NSRect(x: 2160, y: 0, width: 400, height: 400)
        XCTAssertEqual(fixture.panel.window.frame, resized)
        fixture.doubleClick()
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, resized, "Back at the home's old side, not at the size it had")
        XCTAssertEqual(fixture.panel.options.size, 400)
        fixture.panel.options.size = 160
        XCTAssertEqual(fixture.panel.window.frame, Self.corner, "A resize moved the home")
    }

    /// Whatever is done to the size while the globe is out (scroll, the
    /// slider's path, pinch), back restores the size at the first
    /// double-click exactly, to the last digit, and the frame it had. Resized
    /// at the center, it stays centered.
    func testBackRestoresTheSizeAtTheFirstDoubleClickWhateverWasDoneSince() {
        let awkward: CGFloat = 523.370000000001
        let fixture = PanelFixture(size: awkward, closedAfter: self)
        fixture.drag(to: NSPoint(x: 300, y: 200))
        let before = fixture.panel.window.frame
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)

        fixture.scroll(-40, steps: 6)
        XCTAssertLessThan(fixture.panel.options.size, Self.full)
        XCTAssertEqual(fixture.center, Self.middle, "Resized at the center, it stays there")
        fixture.panel.options.size = 700
        fixture.gestureView.magnify(with: GestureEvents.pinch(0.25, phase: .began))
        fixture.gestureView.magnify(with: GestureEvents.pinch(0, phase: .ended))
        fixture.frame()

        fixture.forgetReports()
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.options.size, awkward, "Not back at the size it had, exactly")
        XCTAssertEqual(fixture.reports, [awkward])
        XCTAssertEqual(fixture.panel.window.frame, before, "Not back in the frame it had")
        fixture.panel.options.size = 900
        fixture.panel.options.size = awkward
        XCTAssertEqual(fixture.panel.window.frame, before, "The home did not come back as it was")
    }

    /// A drag while the globe is out forgets the way back: where it is
    /// dropped, at its size then, is where the next double-click goes out
    /// from and comes back to.
    func testADragWhileOutForgetsTheWayBack() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: Self.corner.origin)
        fixture.doubleClick()
        fixture.panel.options.size = 600
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 980, y: 405, width: 600, height: 600))
        fixture.drag(to: NSPoint(x: 100, y: 300))
        fixture.forgetReports()
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, Self.centered, "After a drag a double-click goes out again")
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 100, y: 300, width: 600, height: 600),
                       "Back must be where it was dropped at the size it had then, not the corner at 160")
        XCTAssertEqual(fixture.reports, [Self.full, 600])
    }

    /// Already at the center but smaller: the globe grows where it is, and shrinks back.
    func testAtTheCenterButSmallerTheGlobeGrowsWhereItIsAndShrinksBack() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        let small = NSRect(x: 1200, y: 625, width: 160, height: 160)
        fixture.drag(to: small.origin)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, Self.centered, "Did not grow where it is")
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, small, "Did not shrink back")
        XCTAssertEqual(fixture.reports, [Self.full, 160])
    }

    /// Already at the center at full size, a double-click does nothing, and
    /// keeps nothing to come back to: after a resize the next double-click
    /// goes out to full size, and the one after back to that size.
    func testAtTheCenterAtFullSizeADoubleClickDoesNothing() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: NSPoint(x: 1200, y: 625))
        fixture.panel.options.size = Self.full
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        for _ in 0..<2 {
            XCTAssertEqual(fixture.frameChanges { fixture.doubleClick() }, [], "The frame changed at the center at full size")
        }
        XCTAssertEqual(fixture.reports, [], "A size was reported although none changed")
        fixture.panel.options.size = 400
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 1080, y: 505, width: 400, height: 400),
                       "Something was kept to come back to although nothing changed")
    }

    /// A hair below full size (less than half a point) counts as full size.
    func testAHairBelowFullSizeCountsAsFullSize() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: NSPoint(x: 1200, y: 625))
        fixture.panel.options.size = Self.full - 0.2
        let placed = fixture.panel.window.frame
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.options.size, Self.full - 0.2)
        XCTAssertEqual(fixture.panel.window.frame, placed)
        XCTAssertEqual(fixture.reports, [])
    }

    /// At full size against the left edge: a double-click only moves it to
    /// the center, and back, and reports no size.
    func testAtFullSizeOffTheCenterADoubleClickOnlyMovesIt() {
        let fixture = PanelFixture(size: Self.full, closedAfter: self)
        let left = NSRect(x: 0, y: 0, width: 1410, height: 1410)
        fixture.drag(to: left.origin)
        XCTAssertEqual(fixture.frameChanges { fixture.doubleClick() }, ["move"])
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, left)
        XCTAssertEqual(fixture.reports, [], "A move at the same size is not a resize")
    }

    /// Full size is what fits the screen the globe is on, whose center it goes to.
    func testFullSizeIsWhatFitsTheScreenTheGlobeIsOn() {
        let left = GlobeScreen(frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                               visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 876))
        let right = GlobeScreen(frame: NSRect(x: 1440, y: 0, width: 2560, height: 1440),
                                visibleFrame: NSRect(x: 1440, y: 0, width: 2560, height: 1410))
        let fixture = PanelFixture(size: 160, screens: [left, right], closedAfter: self)
        fixture.drag(to: NSPoint(x: 100, y: 100))
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 282, y: 0, width: 876, height: 876), "Not the left screen's center at its full size")
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 100, y: 100, width: 160, height: 160))
        fixture.drag(to: NSPoint(x: 3000, y: 600))
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 2015, y: 0, width: 1410, height: 1410), "Not the right screen's center at its full size")
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 3000, y: 600, width: 160, height: 160))
        XCTAssertEqual(fixture.reports, [876, 160, 1410, 160])
    }

    /// A host that lets gestures reach 800 points at most: full size is 800.
    func testFullSizeIsTheTopOfTheHostsRangeWhenThatIsSmaller() {
        let fixture = PanelFixture(size: 200, largest: 800, closedAfter: self)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 880, y: 305, width: 800, height: 800))
    }

    /// A globe larger than fits its screen is brought down to what fits, and goes back to what it was.
    func testAGlobeLargerThanFitsIsBroughtDownToWhatFitsAndBack() {
        let fixture = PanelFixture(size: 1800, closedAfter: self)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.options.size, Self.full, "Full size is the largest that fits, also coming from above")
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.options.size, 1800)
        XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 760, y: -390, width: 1800, height: 1800))
    }

    /// Out to full size and back, a globe dropped reaching past the visible
    /// frame sits exactly where it was dropped.
    func testAGlobeDroppedPastTheEdgeGoesOutAndComesBackToExactlyThatSpot() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: Self.snug.origin)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, Self.snug, "Not back where it was dropped")
    }

    /// The first click of a pair changes nothing, even if the pointer
    /// slipped: out is one change of the frame, and back is to the place
    /// before the slip.
    func testTheFirstClickOfAPairChangesNothingEvenIfItSlips() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: Self.corner.origin)
        fixture.press(moves: [CGVector(dx: 1, dy: -1)])
        XCTAssertEqual(fixture.frameChanges { fixture.press(clicks: 2) }, ["resize"])
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        fixture.doubleClick(slip: CGVector(dx: -2, dy: 1))
        XCTAssertEqual(fixture.panel.window.frame, Self.corner, "The slip of a first click became the place to go back to")
    }

    func testTwoSlowClicksAreTwoClicks() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: Self.corner.origin)
        fixture.press()
        fixture.press()
        XCTAssertEqual(fixture.panel.window.frame, Self.corner, "Two slow clicks acted as a double-click")
        XCTAssertEqual(fixture.reports, [])
    }

    func testAThirdClickNeitherDragsNorJumps() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: Self.corner.origin)
        fixture.press(clicks: 3, moves: [CGVector(dx: 30, dy: 30)])
        XCTAssertEqual(fixture.panel.window.frame, Self.corner, "A triple-click did something")
        XCTAssertEqual(fixture.reports, [])
    }

    /// A second double-click straight after the first is, to AppKit, clicks
    /// three and four of one series (after a jump out the pointer is still
    /// over the globe). It acts: out, and back at once. An odd click of a
    /// series does nothing and drags nothing. (One series of clicks.)
    func testASecondDoubleClickStraightAfterTheFirstActsToo() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: Self.corner.origin)
        fixture.press(clicks: 1)
        fixture.press(clicks: 2)                                      // out
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        fixture.press(clicks: 3, moves: [CGVector(dx: 200, dy: 0)])   // the third click, even dragged
        XCTAssertEqual(fixture.panel.window.frame, Self.centered, "The third click of a series did something")
        fixture.press(clicks: 4)                                      // back, at once
        XCTAssertEqual(fixture.panel.window.frame, Self.corner, "A second double-click straight after the first did nothing")
        fixture.press(clicks: 5)
        XCTAssertEqual(fixture.panel.window.frame, Self.corner)
        fixture.press(clicks: 6, moves: [CGVector(dx: 50, dy: 50)])   // and out again; an even click drags nothing
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        XCTAssertEqual(fixture.reports, [Self.full, 160, Self.full])
    }

    /// A double-click whose first click missed the sphere reaches the panel
    /// as a second click with none before it. It goes out from where the
    /// globe is: the drag just before it stands.
    func testADoubleClickDoesNotUndoAnEarlierDrag() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: Self.corner.origin)
        fixture.press(moves: [CGVector(dx: -400, dy: 300)])
        let dropped = fixture.panel.window.frame
        XCTAssertEqual(dropped, NSRect(x: 2000, y: 300, width: 160, height: 160))
        fixture.press(clicks: 2)
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, dropped, "Not back where the drag dropped it")
    }

    /// A click on the big globe whose pointer slips by up to three points,
    /// or a drag that wanders and ends within three points of where it began,
    /// keeps the way back.
    func testAClickThatSlipsKeepsTheWayBack() {
        let fixture = PanelFixture(size: 160, closedAfter: self)
        fixture.drag(to: Self.corner.origin)
        fixture.doubleClick()
        for slip in [CGVector(dx: 1, dy: 0), CGVector(dx: -2, dy: 2), CGVector(dx: 0, dy: -3), CGVector(dx: 3, dy: 0)] {
            fixture.press(moves: [slip])
            XCTAssertEqual(fixture.panel.window.frame, Self.centered, "A click that slipped by \(slip) left the globe moved")
        }
        fixture.press(moves: [CGVector(dx: 200, dy: 90), CGVector(dx: -199, dy: -88)])
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        fixture.doubleClick(slip: CGVector(dx: 2, dy: -2))
        XCTAssertEqual(fixture.panel.window.frame, Self.corner, "After clicks that slipped the globe no longer goes back")
        XCTAssertEqual(fixture.reports, [Self.full, 160])
    }

    /// A double-click during a hold, with a scroll not yet applied: the globe
    /// goes out to full size, no hold and no catcher are left, the scroll
    /// that had not shown changes nothing afterwards, and back is to the
    /// size that was on screen. Once as a real press arrives (the window sees
    /// each press first, which ends the hold, and then the sphere gets it),
    /// and once with the sphere alone. (A window that is never shown hands no
    /// press on to its views, so the test takes that step, in AppKit's order.)
    func testADoubleClickDuringAHoldLeavesNoHoldAndDropsAScrollNotYetShown() throws {
        for throughTheWindow in [true, false] {
            let fixture = PanelFixture(size: 400, closedAfter: self)
            fixture.drag(to: NSPoint(x: 1000, y: 500))
            fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .began, at: Self.sphereCenter))
            fixture.gestureView.scrollWheel(with: GestureEvents.scroll(-90, phase: .changed, at: Self.sphereCenter))
            XCTAssertTrue(fixture.isHolding)
            let catcher = try XCTUnwrap(fixture.catcher)
            XCTAssertTrue(catcher.isPlaced)
            if throughTheWindow {
                for clicks in [1, 2] {
                    let down = GestureEvents.mouse(.leftMouseDown, at: Self.sphereCenter, clicks: clicks)
                    fixture.panel.window.sendEvent(down)
                    XCTAssertFalse(fixture.isHolding, "The press did not end the hold before it reached the sphere")
                    fixture.gestureView.mouseDown(with: down)
                    fixture.gestureView.mouseUp(with: GestureEvents.mouse(.leftMouseUp, at: Self.sphereCenter, clicks: clicks))
                }
                XCTAssertFalse(fixture.panel.window.isVisible, "The window's own dispatch put the panel on screen")
            } else {
                fixture.doubleClick()
            }
            let how = throughTheWindow ? "through the window" : "on the sphere"
            XCTAssertEqual(fixture.panel.window.frame, Self.centered, "The double-click did not go out to full size (\(how))")
            XCTAssertFalse(fixture.isHolding, "A hold was left behind (\(how))")
            XCTAssertFalse(catcher.isPlaced, "The catcher was left behind (\(how))")
            fixture.frame()
            XCTAssertEqual(fixture.panel.options.size, Self.full, "A scroll that had not shown changed the size after the jump (\(how))")
            fixture.doubleClick()
            XCTAssertEqual(fixture.panel.window.frame, NSRect(x: 1000, y: 500, width: 400, height: 400))
            XCTAssertEqual(fixture.reports, [Self.full, 400])
        }
    }

    /// With the globe's renderer drawing: the first click begins a drag
    /// presentation (the window moves inside the frame's Core Animation
    /// transaction); the second click of the pair ends it at once, starts
    /// none, and moving the pointer before releasing moves nothing; the slip
    /// of the first click is not where the way back goes. An ordinary drag,
    /// and a click that slips, still work through the presentation. (One
    /// scene after another on the same renderer.)
    func testADoubleClickLeavesNoDragInProgress() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let renderer = try ParticleRenderer()
        let view = PacedMTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: renderer.device)
        view.delegate = renderer
        let pacer = FramePacer()
        pacer.attach(view: view, renderer: renderer)
        addTeardownBlock { pacer.detach() }
        let fixture = PanelFixture(size: 240, closedAfter: self)
        let placed = NSRect(x: 2320, y: 0, width: 240, height: 240)
        fixture.drag(to: placed.origin)
        fixture.panel.window.contentView!.addSubview(view)
        XCTAssertTrue(PacedMTKView.globe(in: fixture.panel.window) === view)
        let gesture = fixture.gestureView
        var point = fixture.center

        gesture.mouseDown(with: GestureEvents.mouse(.leftMouseDown, at: point, clicks: 1))
        XCTAssertTrue(renderer.isDragPresenting)
        point.x += 1
        gesture.mouseDragged(with: GestureEvents.mouse(.leftMouseDragged, at: point, clicks: 1))
        gesture.mouseUp(with: GestureEvents.mouse(.leftMouseUp, at: point, clicks: 1))
        XCTAssertTrue(renderer.isDragPresenting, "Ends after the next frame, which has not come")

        gesture.mouseDown(with: GestureEvents.mouse(.leftMouseDown, at: point, clicks: 2))
        XCTAssertFalse(renderer.isDragPresenting, "A drag presentation is still in progress")
        XCTAssertFalse(view.presentsWithTransaction, "Transaction mode was not restored")
        XCTAssertEqual(fixture.panel.window.frame, Self.centered)
        point.x += 40
        gesture.mouseDragged(with: GestureEvents.mouse(.leftMouseDragged, at: point, clicks: 2))
        gesture.mouseUp(with: GestureEvents.mouse(.leftMouseUp, at: point, clicks: 2))
        XCTAssertFalse(renderer.isDragPresenting)
        XCTAssertEqual(fixture.panel.window.frame, Self.centered, "The second click dragged the globe")
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, placed, "The slip of the first click became the way back")

        // An ordinary drag, through the presentation.
        point = fixture.center
        gesture.mouseDown(with: GestureEvents.mouse(.leftMouseDown, at: point, clicks: 1))
        XCTAssertTrue(renderer.isDragPresenting)
        point.y += 50
        gesture.mouseDragged(with: GestureEvents.mouse(.leftMouseDragged, at: point, clicks: 1))
        gesture.mouseUp(with: GestureEvents.mouse(.leftMouseUp, at: point, clicks: 1))
        renderer.endDragPresentation()
        let dropped = NSRect(x: 2320, y: 50, width: 240, height: 240)
        XCTAssertEqual(fixture.panel.window.frame, dropped)

        // A click that slips, through the presentation: the window is put
        // back by the same frame that would have moved it, and the home stays.
        point = fixture.center
        gesture.mouseDown(with: GestureEvents.mouse(.leftMouseDown, at: point, clicks: 1))
        point.x -= 2
        gesture.mouseDragged(with: GestureEvents.mouse(.leftMouseDragged, at: point, clicks: 1))
        gesture.mouseUp(with: GestureEvents.mouse(.leftMouseUp, at: point, clicks: 1))
        renderer.endDragPresentation()
        XCTAssertEqual(fixture.panel.window.frame, dropped, "A click that slipped was not put back through the presentation")
        fixture.panel.options.size = 300
        fixture.panel.options.size = 240
        XCTAssertEqual(fixture.panel.window.frame, dropped, "A click that slipped changed the home")
    }

    // MARK: The hold and the catcher

    /// A 400-point globe dropped at (1000, 500), for the hold's tests.
    private func heldGlobe() -> PanelFixture {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.drag(to: NSPoint(x: 1000, y: 500))
        return fixture
    }

    /// After a scroll over the sphere, a new swipe or pinch that begins in
    /// the panel's see-through corner counts, through the window's own dispatch.
    func testDuringTheHoldAGestureInTheCornerCounts() {
        let fixture = heldGlobe()
        XCTAssertFalse(fixture.isHolding)
        fixture.swipe(-60, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        fixture.frame()
        let afterFirst = fixture.panel.options.size
        XCTAssertEqual(afterFirst, 400 * pow(2, -60 / GlobeResizeTuning.pointsPerDoubling), accuracy: 1e-9)
        XCTAssertTrue(fixture.isHolding, "No hold after a scroll over the sphere")

        fixture.now += GlobeResizeTuning.holdSeconds - 0.05
        fixture.swipe(-60, at: Self.panelCorner) { fixture.panel.window.sendEvent($0) }
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, afterFirst * pow(2, -60 / GlobeResizeTuning.pointsPerDoubling), accuracy: 1e-9,
                       "A swipe in the corner during the hold did not count")
        let afterSecond = fixture.panel.options.size
        fixture.panel.window.sendEvent(GestureEvents.pinch(-0.2, phase: .began, at: Self.panelCorner))
        fixture.panel.window.sendEvent(GestureEvents.pinch(0, phase: .ended, at: Self.panelCorner))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, afterSecond * pow(0.8, GlobeResizeTuning.pinchStrength), accuracy: 1e-3,
                       "A pinch in the corner during the hold did not count")   // a pinch's amount is single precision
    }

    /// Once the hold has run out, its catcher is gone and a gesture in the corner does nothing.
    func testOnceTheHoldRunsOutAGestureInTheCornerDoesNothing() {
        let fixture = heldGlobe()
        fixture.swipe(-60, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        fixture.frame()
        let held = fixture.panel.options.size
        fixture.now += GlobeResizeTuning.holdSeconds
        XCTAssertFalse(fixture.isHolding, "The hold did not run out")
        XCTAssertEqual(fixture.catcher?.isPlaced, false, "The catcher outlived the hold")
        fixture.swipe(-60, at: Self.panelCorner) { fixture.panel.window.sendEvent($0) }
        fixture.panel.window.sendEvent(GestureEvents.pinch(-0.2, phase: .began, at: Self.panelCorner))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, held, "A gesture in the corner counted after the hold")
        XCTAssertFalse(fixture.isHolding)
    }

    /// Fingers resting on the trackpad over the sphere, then lifted without
    /// moving, ask for no change of size: no hold begins, so no catcher is
    /// up to take a click meant for what is under it.
    func testFingersRestingWithoutMovingStartNoHold() {
        let fixture = heldGlobe()
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .mayBegin, at: Self.sphereCenter))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .cancelled, at: Self.sphereCenter))
        fixture.frame()
        XCTAssertTrue(fixture.reports.isEmpty)
        XCTAssertFalse(fixture.isHolding, "Fingers resting on the sphere started a hold")
        XCTAssertNil(fixture.catcher, "Fingers resting on the sphere put up a catcher")
    }

    /// A whole swipe from the touch to the lift: the hold lasts from its last
    /// event, the lift included, though the lift asks for no change of size.
    func testASwipeHoldsFromItsLastEventTheLiftIncluded() {
        let fixture = heldGlobe()
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .mayBegin, at: Self.sphereCenter))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .began, at: Self.sphereCenter))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(-30, phase: .changed, at: Self.sphereCenter))
        XCTAssertTrue(fixture.isHolding, "A swipe that resized the globe started no hold")
        fixture.now += 1
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .ended, at: Self.sphereCenter))
        fixture.now += GlobeResizeTuning.holdSeconds - 0.05
        XCTAssertTrue(fixture.isHolding, "The lift did not keep the hold")
        XCTAssertEqual(fixture.catcher?.isPlaced, true)
        fixture.now += 0.05
        XCTAssertFalse(fixture.isHolding)
        XCTAssertEqual(fixture.catcher?.isPlaced, false)
        fixture.frame()
        XCTAssertEqual(fixture.reports, [400 * pow(2, -30 / GlobeResizeTuning.pointsPerDoubling)])
    }

    /// When the hold's time is up its own timer takes the catcher away, with
    /// no further event and nothing asking whether the hold is on (that
    /// question would itself end it). The fixture's clock is moved on at
    /// once; the real timer then fires on the main run loop.
    func testTheHoldsTimerTakesTheCatcherAwayByItself() async throws {
        let fixture = heldGlobe()
        fixture.swipe(-30, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        let catcher = try XCTUnwrap(fixture.catcher)
        XCTAssertTrue(catcher.isPlaced)
        fixture.now += GlobeResizeTuning.holdSeconds + 1
        let giveUp = ProcessInfo.processInfo.systemUptime + 5
        while catcher.isPlaced && ProcessInfo.processInfo.systemUptime < giveUp {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(catcher.isPlaced, "The catcher outlived the hold with nothing else happening")
    }

    /// Every event acted on restarts the hold.
    func testEveryEventActedOnRestartsTheHold() {
        let fixture = heldGlobe()
        fixture.swipe(-30, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        for _ in 0..<4 {
            fixture.now += 1.0
            XCTAssertTrue(fixture.isHolding, "The hold did not last from the last event")
            fixture.panel.window.sendEvent(GestureEvents.scroll(-5, phase: .began, at: Self.panelCorner))
            fixture.panel.window.sendEvent(GestureEvents.scroll(0, phase: .ended, at: Self.panelCorner))
        }
    }

    /// The glide after a flick, during a hold: swallowed, no resize, and it keeps the hold.
    func testDuringAHoldTheGlideIsSwallowedAndKeepsTheHold() {
        let fixture = heldGlobe()
        fixture.swipe(-30, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        fixture.frame()
        let lifted = fixture.panel.options.size
        for phase in [NSEvent.Phase.began, .changed, .changed, .ended] {
            fixture.now += 1.0
            let glide = GestureEvents.scroll(-40, momentum: phase, at: Self.panelCorner)
            XCTAssertTrue(fixture.panel.gestureDuringHold(glide), "The glide during a hold was not swallowed")
        }
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, lifted, "The glide resized the globe")
        fixture.now += 1.0
        XCTAssertTrue(fixture.isHolding, "The glide did not keep the hold")
    }

    /// Any button pressed in the window ends the hold, before the press goes
    /// on; a gesture in the corner then does nothing.
    func testAMousePressInTheWindowEndsTheHold() {
        let fixture = heldGlobe()
        for type in [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            fixture.swipe(-5, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
            XCTAssertTrue(fixture.isHolding)
            fixture.panel.window.sendEvent(GestureEvents.press(type, at: Self.panelCorner))
            XCTAssertFalse(fixture.isHolding, "A press (\(type.rawValue)) did not end the hold")
            XCTAssertEqual(fixture.catcher?.isPlaced, false)
        }
        fixture.frame()
        let after = fixture.panel.options.size
        fixture.swipe(-60, at: Self.panelCorner) { fixture.panel.window.sendEvent($0) }
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, after, "A gesture in the corner counted after a press")
    }

    /// A press on the catcher ends the hold at once and takes it away.
    func testAPressOnTheCatcherEndsTheHold() throws {
        let fixture = heldGlobe()
        fixture.swipe(-30, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        let catcher = try XCTUnwrap(fixture.catcher)
        catcher.sendEvent(GestureEvents.press(.leftMouseDown, at: Self.sphereCenter))
        XCTAssertFalse(fixture.isHolding, "A press on the catcher did not end the hold")
        XCTAssertFalse(catcher.isPlaced, "A press on the catcher left it there")
        fixture.frame()
        let size = fixture.panel.options.size
        fixture.swipe(-60, at: Self.panelCorner) { fixture.panel.window.sendEvent($0) }
        fixture.swipe(-60, at: Self.sphereCenter) { catcher.sendEvent($0) }
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, size, "A gesture counted after the hold ended")
    }

    func testHidingEndsTheHold() throws {
        let fixture = heldGlobe()
        fixture.swipe(-30, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        let catcher = try XCTUnwrap(fixture.catcher)
        XCTAssertTrue(catcher.isPlaced)
        fixture.panel.hide()
        XCTAssertFalse(fixture.isHolding, "Hiding did not end the hold")
        XCTAssertFalse(catcher.isPlaced, "Hiding left the catcher")
    }

    func testClosingEndsTheHold() throws {
        let fixture = heldGlobe()
        fixture.swipe(-30, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        let catcher = try XCTUnwrap(fixture.catcher)
        fixture.panel.close()
        XCTAssertFalse(fixture.isHolding, "Closing did not end the hold")
        XCTAssertFalse(catcher.isPlaced, "Closing left the catcher")
        XCTAssertNil(fixture.catcher)
    }

    /// During a hold a catcher sits at the pointer, behind the globe, at its
    /// level and on its Spaces, unable to become key or main or to activate
    /// the app, filled too faintly to see but not clear. Before any hold and
    /// after one there is none.
    func testDuringAHoldACatcherSitsAtThePointerBehindTheGlobe() throws {
        let fixture = heldGlobe()
        fixture.panel.options.appearsOnAllSpaces = true
        XCTAssertNil(fixture.catcher, "A catcher before any hold")
        fixture.swipe(-30, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        let catcher = try XCTUnwrap(fixture.catcher, "No catcher during a hold")
        XCTAssertTrue(catcher.isPlaced)
        XCTAssertEqual(catcher.frame, NSRect(x: 1100, y: 600, width: 200, height: 200), "Not centered on the pointer")
        XCTAssertEqual(catcher.orderedBelow, fixture.panel.window.windowNumber, "Not ordered behind the globe")
        XCTAssertEqual(catcher.level, fixture.panel.window.level)
        XCTAssertTrue(catcher.collectionBehavior.isSuperset(of: fixture.panel.window.collectionBehavior), "Not on the globe's Spaces")
        XCTAssertFalse(catcher.canBecomeKey)
        XCTAssertFalse(catcher.canBecomeMain)
        XCTAssertTrue(catcher.styleMask.contains(.nonactivatingPanel), "It could activate the app")
        XCTAssertFalse(catcher.ignoresMouseEvents)
        XCTAssertFalse(catcher.isOpaque)
        let alpha = try XCTUnwrap(catcher.backgroundColor?.alphaComponent)
        XCTAssertGreaterThan(alpha, 0, "A fully clear catcher may let events through")
        XCTAssertLessThan(alpha, 0.01, "The catcher's fill could be seen")
        fixture.now += GlobeResizeTuning.holdSeconds
        XCTAssertFalse(fixture.isHolding)
        XCTAssertFalse(catcher.isPlaced, "A catcher outside a hold")
        XCTAssertNil(catcher.orderedBelow)
    }

    /// The globe has moved away and the pointer is outside its window: a
    /// scroll or pinch on the catcher resizes the globe, and the catcher
    /// moves to the new pointer.
    func testAGestureOnTheCatcherResizesTheGlobeAndMovesTheCatcher() throws {
        let fixture = heldGlobe()
        fixture.swipe(-30, at: Self.sphereCenter) { fixture.gestureView.scrollWheel(with: $0) }
        let catcher = try XCTUnwrap(fixture.catcher)
        fixture.frame()
        let before = fixture.panel.options.size
        let outside = NSPoint(x: 1150, y: 650)
        fixture.now += 1
        fixture.swipe(-60, at: outside) { catcher.sendEvent($0) }
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, before * pow(2, -60 / GlobeResizeTuning.pointsPerDoubling), accuracy: 1e-9,
                       "A scroll on the catcher did not resize the globe")
        XCTAssertEqual(catcher.frame, NSRect(x: 1050, y: 550, width: 200, height: 200), "Not moved to the new pointer")
        let pinched = fixture.panel.options.size
        catcher.sendEvent(GestureEvents.pinch(-0.2, phase: .began, at: outside))
        catcher.sendEvent(GestureEvents.pinch(0, phase: .ended, at: outside))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, pinched * pow(0.8, GlobeResizeTuning.pinchStrength), accuracy: 1e-3,
                       "A pinch on the catcher did not resize the globe")
    }

    /// A hand that is not perfectly still: a run of swipes, each landing some
    /// tens of points from the last, drifting from the sphere through the
    /// panel's corner and out past its window, all count; the catcher is up
    /// throughout and follows each one; moving the pointer between swipes
    /// does not end the hold. (One run of swipes.)
    func testARunOfSwipesThatDriftsAFewTensOfPointsEachTimeAllCount() throws {
        let fixture = heldGlobe()
        var point = Self.sphereCenter
        fixture.swipe(-20, at: point) { fixture.gestureView.scrollWheel(with: $0) }
        fixture.frame()
        var expected = 400 * pow(2, -20 / GlobeResizeTuning.pointsPerDoubling)
        let catcher = try XCTUnwrap(fixture.catcher)
        for step in 1...12 {
            // The hand drifts 35 left and 30 down (about 46 points) before each swipe.
            let previous = point
            point.x -= 35
            point.y -= 30
            fixture.now += 0.8
            catcher.sendEvent(GestureEvents.press(.mouseMoved, at: point))
            XCTAssertTrue(fixture.isHolding, "Moving the pointer ended the hold (step \(step))")
            XCTAssertTrue(catcher.isPlaced, "No catcher between swipes (step \(step))")
            XCTAssertEqual(catcher.frame, NSRect(x: previous.x - 100, y: previous.y - 100, width: 200, height: 200),
                           "The catcher is not where the last swipe landed (step \(step))")
            let inWindow = fixture.panel.window.frame.contains(point)
            if !inWindow { XCTAssertTrue(catcher.frame.contains(point), "The drift left the catcher (step \(step))") }
            fixture.swipe(-20, at: point) { inWindow ? fixture.panel.window.sendEvent($0) : catcher.sendEvent($0) }
            fixture.frame()
            expected *= pow(2, -20 / GlobeResizeTuning.pointsPerDoubling)
            XCTAssertEqual(fixture.panel.options.size, expected, accuracy: 1e-9, "Swipe \(step) did not count")
        }
        XCTAssertFalse(fixture.panel.window.frame.contains(point), "The run never left the panel's window")
        XCTAssertEqual(catcher.frame, NSRect(x: point.x - 100, y: point.y - 100, width: 200, height: 200))
        XCTAssertGreaterThan(hypot(point.x - Self.sphereCenter.x, point.y - Self.sphereCenter.y), 500,
                             "The drift did not add up beyond the catcher's own size")
    }

    /// Without a hold, the window dispatches as usual: a gesture that
    /// begins in the corner does nothing and starts no hold, and a scroll
    /// that began elsewhere and drifts over the sphere does nothing and starts
    /// no hold either.
    func testWithoutAHoldAGestureThatDidNotBeginOnTheSphereStartsNothing() {
        let fixture = heldGlobe()
        fixture.swipe(-60, at: Self.panelCorner) { fixture.panel.window.sendEvent($0) }
        fixture.panel.window.sendEvent(GestureEvents.pinch(-0.2, phase: .began, at: Self.panelCorner))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(-40, phase: .changed, at: Self.sphereCenter))
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .ended, at: Self.sphereCenter))
        fixture.frame()
        XCTAssertEqual(fixture.panel.options.size, 400, "A gesture that did not begin on the sphere resized the globe")
        XCTAssertFalse(fixture.isHolding, "A gesture that did not begin on the sphere started a hold")
        XCTAssertNil(fixture.catcher)
        XCTAssertFalse(fixture.panel.gestureDuringHold(GestureEvents.scroll(-40, phase: .began, at: Self.panelCorner)),
                       "Outside a hold the window must dispatch the event as usual")
    }

    // MARK: What is saved

    /// The home is saved beside the frame, so a globe left large still
    /// shrinks back to its corner after a relaunch.
    func testAGlobeLeftLargeShrinksBackToItsCornerAfterARelaunch() {
        let name = autosaveName()
        let first = PanelFixture(size: 160, name: name, defaults: store, closedAfter: nil)
        first.drag(to: Self.corner.origin)
        first.panel.options.size = 1000
        let large = first.panel.window.frame
        XCTAssertEqual(large, NSRect(x: 1560, y: 0, width: 1000, height: 1000))
        first.panel.window.saveFrame(usingName: name)
        first.panel.close()
        XCTAssertNotNil(savedPlace(name), "The home was not saved")

        let second = PanelFixture(size: 1000, name: name, defaults: store, closedAfter: self)
        XCTAssertEqual(second.panel.window.frame, large)
        second.panel.options.size = 160
        XCTAssertEqual(second.panel.window.frame, Self.corner, "After a relaunch it no longer shrinks back to the corner")
    }

    /// The way back survives a relaunch: out, saved as the home, the earlier
    /// home and the earlier size; quit; started again at the size the host
    /// stored, a double-click goes back to the place and the size, and the
    /// home alone is saved. From the library's tests' smallest size and the app's.
    func testTheWayBackSurvivesARelaunch() {
        for (size, corner) in [(CGFloat(160), Self.corner), (80, Self.corner80)] {
            let name = autosaveName()
            let first = PanelFixture(size: size, smallest: size, name: name, defaults: store, closedAfter: nil)
            first.drag(to: corner.origin)
            first.doubleClick()
            let earlier = GlobeHome(center: center(of: corner), side: size)
            XCTAssertEqual(savedPlace(name), GlobeSavedPlace(home: GlobeHome(center: Self.middle, side: Self.full),
                                                             wayBack: GlobeEarlierPlace(home: earlier, size: size)),
                           "The home, the earlier home, the earlier size")
            first.panel.window.saveFrame(usingName: name)
            first.panel.close()

            let next = PanelFixture(size: Self.full, smallest: size, name: name, defaults: store, closedAfter: self)
            XCTAssertEqual(next.panel.window.frame, Self.centered)
            next.doubleClick()
            XCTAssertEqual(next.panel.window.frame, corner, "After a relaunch it no longer goes back to its place at \(size)")
            XCTAssertEqual(next.reports, [size])
            XCTAssertEqual(savedPlace(name), GlobeSavedPlace(home: earlier, wayBack: nil))
        }
    }

    /// Saves a frame under `name` at `origin` and returns the frame AppKit
    /// restores (it pushes a restored frame inside the visible frame of this
    /// Mac's real screen, so that frame is asked of AppKit, not assumed).
    private func saveFrame(named name: String, at origin: NSPoint, side: CGFloat) -> NSRect {
        let saver = PanelFixture(.init(size: side, frameAutosaveName: name), placed: false, closedAfter: nil)
        saver.panel.window.setFrameOrigin(origin)
        saver.panel.window.saveFrame(usingName: name)
        saver.panel.close()
        let probe = PanelFixture(.init(size: side), placed: false, closedAfter: nil)
        XCTAssertTrue(probe.panel.window.setFrameUsingName(name))
        let restored = probe.panel.window.frame
        probe.panel.close()
        return restored
    }

    /// Without a saved home, the home is the center of the frame AppKit
    /// restores, and there is no way back to go to.
    func testWithoutASavedHomeTheHomeIsTheCenterOfTheRestoredFrame() {
        let name = autosaveName()
        let restored = saveFrame(named: name, at: NSPoint(x: 700, y: 300), side: 160)
        let fixture = PanelFixture(size: 160, name: name, defaults: store, closedAfter: self)
        XCTAssertEqual(fixture.panel.window.frame, restored)
        fixture.panel.options.size = 600
        fixture.panel.options.size = 160
        XCTAssertEqual(fixture.panel.window.frame, restored)
        fixture.doubleClick()
        XCTAssertEqual(fixture.panel.window.frame, Self.centered, "Went back to a way back that was never saved")
    }

    /// A saved home that is not a coded place counts as none: damaged data,
    /// or an array of numbers (the home alone, or with the way back).
    func testASavedHomeThatIsNotACodedPlaceCountsAsNone() {
        let unread: [Any] = [Data("not a place".utf8), [2480.0, 80.0, 160.0],
                             [1280.0, 705.0, 1410.0, 2480.0, 80.0, 160.0, 160.0]]
        for junk in unread {
            let name = autosaveName()
            let restored = saveFrame(named: name, at: NSPoint(x: 700, y: 300), side: 160)
            store.set(junk, forKey: Panel.homeDefaultsKey(forFrameAutosaveName: name))
            let fixture = PanelFixture(size: 160, name: name, defaults: store, closedAfter: self)
            fixture.panel.options.size = 600
            fixture.panel.options.size = 160
            XCTAssertEqual(fixture.panel.window.frame, restored, "\(junk)")
        }
    }

    /// Sizes saved far outside the panel's range, as a hand-edited value may
    /// be, are brought into range when they are read, and the double-click
    /// back reports a size in range.
    func testSavedSizesOutOfRangeAreBroughtIntoRange() {
        let top = Panel.Options.sizeRange.upperBound
        let earlier = NSPoint(x: 2480, y: 80)
        let coded = [GlobeSavedPlace(home: GlobeHome(center: Self.middle, side: Self.full),
                                     wayBack: GlobeEarlierPlace(home: GlobeHome(center: earlier, side: 160), size: 4200)),
                     GlobeSavedPlace(home: GlobeHome(center: Self.middle, side: 1e300),
                                     wayBack: GlobeEarlierPlace(home: GlobeHome(center: earlier, side: 1e300), size: 1e300))]
        for place in coded {
            let name = autosaveName()
            let key = Panel.homeDefaultsKey(forFrameAutosaveName: name)
            _ = saveFrame(named: name, at: NSPoint(x: 700, y: 300), side: Self.full)
            place.write(to: key, in: store)
            let read = GlobeSavedPlace.read(from: key, in: store)
            XCTAssertEqual(read?.wayBack?.size, top, "\(place)")
            XCTAssertEqual(read?.home.side, min(top, place.home.side), "\(place)")
            XCTAssertEqual(read?.wayBack?.home.side, min(top, place.wayBack!.home.side), "\(place)")
            let fixture = PanelFixture(size: Self.full, name: name, defaults: store, closedAfter: self)
            fixture.doubleClick()
            XCTAssertEqual(fixture.reports, [top], "\(place)")
        }
    }

    // MARK: The menu

    /// A press in the panel's window as AppKit dispatches it: which view it
    /// reaches (the window's content view does the hit test), and the menu
    /// AppKit would open for it there. Nothing is opened.
    private func menu(for type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags = [], at point: NSPoint,
                      in fixture: PanelFixture) -> (hit: NSView?, menu: NSMenu?) {
        let window = fixture.panel.window
        let inWindow = NSPoint(x: point.x - window.frame.minX, y: point.y - window.frame.minY)
        let event = NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: modifiers, timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: 1, pressure: 1)!
        let hit = window.contentView?.hitTest(inWindow)
        return (hit, hit?.menu(for: event))
    }

    /// The host's menu is what a right press and a Control-click on the
    /// sphere open; in the window's see-through corner, over the content
    /// shown there, there is none.
    func testTheMenuIsTheSpheresAndNotTheCorners() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.drag(to: NSPoint(x: 1000, y: 500))
        let content = NSView(frame: .zero)
        fixture.panel.place(content)
        let menu = NSMenu(title: "The globe's")
        fixture.panel.menu = menu
        XCTAssertTrue(fixture.panel.menu === menu)
        for (type, modifiers) in [(NSEvent.EventType.rightMouseDown, NSEvent.ModifierFlags()), (.leftMouseDown, .control)] {
            let onSphere = self.menu(for: type, modifiers: modifiers, at: Self.sphereCenter, in: fixture)
            XCTAssertTrue(onSphere.hit === fixture.gestureView, "The press on the sphere went elsewhere")
            XCTAssertTrue(onSphere.menu === menu, "No menu for a press (\(type.rawValue)) on the sphere")
            let inCorner = self.menu(for: type, modifiers: modifiers, at: Self.panelCorner, in: fixture)
            XCTAssertTrue(inCorner.hit === content, "The press in the corner did not reach the content")
            XCTAssertNil(inCorner.menu, "A menu for a press (\(type.rawValue)) in the corner")
        }
    }

    /// While the globe is being dragged a right press opens nothing; after
    /// the drag it opens the menu again.
    func testDuringADragTheMenuDoesNotOpen() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.drag(to: NSPoint(x: 1000, y: 500))
        let menu = NSMenu(title: "The globe's")
        fixture.panel.menu = menu
        let view = fixture.gestureView
        view.mouseDown(with: GestureEvents.mouse(.leftMouseDown, at: Self.sphereCenter, clicks: 1))
        view.mouseDragged(with: GestureEvents.mouse(.leftMouseDragged, at: NSPoint(x: 1260, y: 720), clicks: 1))
        XCTAssertNil(self.menu(for: .rightMouseDown, at: NSPoint(x: 1260, y: 720), in: fixture).menu,
                     "A right press during the drag opens the menu")
        view.mouseUp(with: GestureEvents.mouse(.leftMouseUp, at: NSPoint(x: 1260, y: 720), clicks: 1))
        XCTAssertTrue(self.menu(for: .rightMouseDown, at: NSPoint(x: 1260, y: 720), in: fixture).menu === menu)
    }

    /// A right press on the sphere, held and moved, starts no drag and
    /// leaves the globe and its home where they are. (Without a menu, so
    /// that nothing opens.)
    func testARightPressNeitherDragsNorMovesTheHome() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.drag(to: NSPoint(x: 1000, y: 500))
        let placed = fixture.panel.window.frame
        let view = fixture.gestureView
        func event(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x - placed.minX, y: point.y - placed.minY),
                               modifierFlags: [], timestamp: 0, windowNumber: fixture.panel.window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        XCTAssertEqual(fixture.frameChanges {
            view.rightMouseDown(with: event(.rightMouseDown, at: Self.sphereCenter))
            view.rightMouseDragged(with: event(.rightMouseDragged, at: NSPoint(x: 1300, y: 760)))
            view.rightMouseUp(with: event(.rightMouseUp, at: NSPoint(x: 1300, y: 760)))
        }, [], "A right press moved the globe")
        XCTAssertFalse((view as? GlobeDragView)?.isDragging ?? true)
        XCTAssertEqual(fixture.panel.window.frame, placed)
        fixture.panel.options.size = 800
        fixture.panel.options.size = 400
        XCTAssertEqual(fixture.panel.window.frame, placed, "A right press moved the home")
    }

    /// Without a menu given there is none, on the sphere or anywhere else,
    /// and a Control-click is a press like any other.
    func testWithoutAMenuNothingOpens() {
        let fixture = PanelFixture(size: 400, closedAfter: self)
        fixture.drag(to: NSPoint(x: 1000, y: 500))
        fixture.panel.place(NSView(frame: .zero))
        XCTAssertNil(fixture.panel.menu)
        for point in [Self.sphereCenter, Self.panelCorner] {
            XCTAssertNil(menu(for: .rightMouseDown, at: point, in: fixture).menu)
            XCTAssertNil(menu(for: .leftMouseDown, modifiers: .control, at: point, in: fixture).menu)
        }
        let menu = NSMenu(title: "The globe's")
        fixture.panel.menu = menu
        fixture.panel.menu = nil
        XCTAssertNil(self.menu(for: .rightMouseDown, at: Self.sphereCenter, in: fixture).menu, "The menu taken away stays")
    }

    // MARK: Letting go of the panel

    /// Showing a different view lets go of the one shown before.
    func testShowingNewContentReleasesThePreviousContent() {
        let fixture = PanelFixture(.init(size: 240), placed: false, closedAfter: self)
        let container = fixture.panel.window.contentView!
        weak var released: NSView?
        autoreleasepool {
            let first = NSView(frame: .zero)
            released = first
            fixture.panel.place(first)
            XCTAssertTrue(first.superview === container)
        }
        // AppKit may autorelease a view it removes; drain that before looking.
        autoreleasepool { fixture.panel.place(NSView(frame: .zero)) }
        XCTAssertNil(released, "The previous content is still alive")
        XCTAssertEqual(container.subviews.count, 2)
    }

    /// A panel let go of in the middle of a hold is released, and its catcher goes.
    func testAPanelLetGoOfDuringAHoldLeavesNoCatcher() {
        weak var gone: FloatingSnowGlobePanel?
        var left: GlobeCatcherWindow?
        autoreleasepool {
            var fixture: PanelFixture? = PanelFixture(size: 400, closedAfter: nil)
            fixture!.drag(to: NSPoint(x: 1000, y: 500))
            fixture!.swipe(-30, at: Self.sphereCenter) { fixture!.gestureView.scrollWheel(with: $0) }
            left = fixture!.catcher
            XCTAssertEqual(left?.isPlaced, true)
            gone = fixture!.panel
            fixture = nil
        }
        XCTAssertNil(gone, "The panel was not released")
        XCTAssertEqual(left?.isPlaced, false, "The catcher outlived its panel")
    }
}
#endif
