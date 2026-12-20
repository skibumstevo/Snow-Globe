#if os(macOS)
import AppKit
import MetalKit

/// A borderless, non-activating desktop panel for a Snow Globe: the globe
/// floats above ordinary windows, is dragged by its visible sphere, resizes
/// by scroll and pinch over it, and can refract the desktop behind it through
/// `DesktopGlassCapture`. It shows any view you give it, normally an
/// `NSHostingView` whose root is a `SnowGlobeView`; moving that same view
/// between the panel and a window keeps the globe's renderer and history.
///
/// Every resize places the panel from its home (`GlobeHome`), so growing and
/// shrinking retrace exactly. A double-click takes the globe out to the
/// center of its screen at the largest size that fits, and the next one back
/// to its place and size. A right-click on the sphere opens `menu`, if the
/// host gives one.
@MainActor
public final class FloatingSnowGlobePanel {
    public struct Options: Equatable {
        /// Side length of the square panel in points; the sphere fills 89% of it.
        public var size: CGFloat
        /// Window level; `.floating` keeps the globe above ordinary windows.
        public var level: NSWindow.Level
        /// Show the globe on every Space and beside full-screen apps, staying
        /// put while Spaces switch; otherwise beside full-screen apps on the
        /// Space where it was opened only.
        public var appearsOnAllSpaces: Bool
        /// Save the panel's frame under this name in UserDefaults and restore
        /// it the next time; the home and the way back are saved beside it.
        public var frameAutosaveName: String?
        /// The sizes a scroll, a pinch or a double-click to full size may
        /// reach, further limited to `largestSize`, what fits the screen.
        public var gestureSizeRange: ClosedRange<CGFloat>

        public init(size: CGFloat = 480, level: NSWindow.Level = .floating,
                    appearsOnAllSpaces: Bool = false, frameAutosaveName: String? = nil,
                    gestureSizeRange: ClosedRange<CGFloat> = Options.sizeRange) {
            self.size = size
            self.level = level
            self.appearsOnAllSpaces = appearsOnAllSpaces
            self.frameAutosaveName = frameAutosaveName
            self.gestureSizeRange = gestureSizeRange
        }

        /// Every size the panel accepts. 3,000 points cover the visible frame
        /// of the largest displays (about 2,100 on a 32-inch 4K display at full
        /// resolution) and stay well inside Metal's 16,384-pixel texture limit
        /// at 2x. Below 64 the large particles, which do not shrink, would
        /// fill the globe.
        public static let sizeRange: ClosedRange<CGFloat> = 64...3000
    }

    /// The panel window's identifier, by which a host can find it.
    public static let windowIdentifier = NSUserInterfaceItemIdentifier("snow-globe-floating")

    /// The panel window (its identifier is `windowIdentifier`).
    public let window: NSPanel
    public var options: Options { didSet { apply(options, previous: oldValue) } }
    /// Called after the user resized the panel (scroll, pinch or double-click),
    /// with the new side, which `options.size` already holds: at most once per
    /// frame, once per double-click. Never called for sizes set through
    /// `options`, so a host may store the size and set it back.
    public var userDidResize: ((CGFloat) -> Void)?
    /// Supplies the live desktop behind the glass, if any. Refraction runs only
    /// while the panel is visible and `desktopRefraction` is true.
    public var capture: DesktopGlassCapture? {
        didSet {
            // One replaced or cleared stops following the panel's window; one
            // handed on to another panel meanwhile follows that one's and keeps it.
            if let oldValue, oldValue !== capture, oldValue.followedWindow === window {
                oldValue.update(window: nil, active: false)
            }
            updateCapture()
        }
    }
    /// Request desktop refraction while the panel is visible.
    public var desktopRefraction = false { didSet { updateCapture() } }
    /// The menu a right-click on the visible sphere opens (a Control-click
    /// and a secondary click on a trackpad too), at the pointer; nil, none.
    /// AppKit opens it as any view's contextual menu and keeps it on screen.
    /// It does not open during a drag, and a press that opens it moves
    /// nothing.
    public var menu: NSMenu? {
        get { dragView.menu }
        set { dragView.menu = newValue }
    }

    private let dragView: GlobeDragView
    /// The panel's own content view, holding the shown view under `dragView`.
    private let container: NSView
    /// The view last placed in the panel; weak, so a view moved elsewhere is not kept.
    private weak var shown: NSView?
    private var restoredFrame = false

    private var scrollFilter = GlobeGestureFilter()
    private var pinchFilter = GlobeGestureFilter()
    /// Scroll and pinch gathered since the last frame, in doublings of the size.
    private var pendingDoublings: CGFloat = 0
    private var resizeLink: CADisplayLink?
    private let environment: Environment

    /// What every resize places the panel from.
    private var home: GlobeHome?
    /// The way back from the center, while there is one. A drag forgets it.
    private var beforeCenter: GlobeEarlierPlace?

    let hold: GlobeResizeHold

    /// The view over the sphere that receives the mouse, scroll and pinch.
    var gestureView: NSView { dragView }

    /// What the panel asks of the world around it. Tests stand in for it;
    /// `live` is the real thing.
    struct Environment {
        var screens: () -> [GlobeScreen]
        /// The visible frame of the screen a window is on; nil when it is on none.
        var visibleFrame: (NSWindow) -> NSRect?
        var mainVisibleFrame: () -> NSRect?
        /// The clock the hold runs on, in seconds.
        var now: () -> TimeInterval
        /// Whether gathered resizes wait for a display frame.
        var resizesOnFrames: Bool
        /// Whether the hold's catcher is ordered on screen.
        var putsCatcherOnScreen: Bool
        /// Where the home and the way back are saved.
        var defaults: UserDefaults

        static var live: Environment {
            Environment(screens: { NSScreen.screens.map { GlobeScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) } },
                        visibleFrame: { $0.screen?.visibleFrame },
                        mainVisibleFrame: { NSScreen.main?.visibleFrame },
                        now: { ProcessInfo.processInfo.systemUptime },
                        resizesOnFrames: true, putsCatcherOnScreen: true, defaults: .standard)
        }
    }

    /// The side the panel takes for a wanted size: within `Options.sizeRange`.
    nonisolated static func side(for size: CGFloat) -> CGFloat {
        min(Options.sizeRange.upperBound, max(Options.sizeRange.lowerBound, size))
    }

    public convenience init(options: Options = Options(), capture: DesktopGlassCapture? = nil) {
        self.init(options: options, capture: capture, environment: .live)
    }

    init(options: Options, capture: DesktopGlassCapture?, environment: Environment) {
        self.environment = environment
        hold = GlobeResizeHold(now: environment.now, putsCatcherOnScreen: environment.putsCatcherOnScreen)
        let side = Self.side(for: options.size)
        let panel = GlobePanelWindow(contentRect: NSRect(x: 0, y: 0, width: side, height: side),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Floating Snow Globe"
        panel.identifier = Self.windowIdentifier
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        let content = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        panel.contentView = content
        container = content
        dragView = GlobeDragView(frame: content.bounds)
        dragView.autoresizingMask = [.width, .height]
        content.addSubview(dragView)
        window = panel
        self.options = options
        self.capture = capture
        apply(options, previous: nil)
        dragView.onGesture = { [weak self] event in self?.gesture(event, overSphere: true) ?? false }
        dragView.onMultiClick = { [weak self] count in self?.multiClicked(count) ?? false }
        dragView.onDragEnd = { [weak self] origin in self?.dragEnded(movedTo: origin) }
        panel.onGesture = { [weak self] event in self?.gestureDuringHold(event) ?? false }
        panel.onMouseDown = { [weak self] in self?.hold.end() }
        hold.onGesture = { [weak self] event in _ = self?.gestureDuringHold(event) }
    }

    public var isVisible: Bool { window.isVisible }

    /// Place `content` in the panel and bring the panel on screen. The first
    /// time, the panel takes its saved frame if there is one, otherwise it sits
    /// to the right of `controls`, or without them, to the right of the main
    /// screen's middle.
    public func show(_ content: NSView, beside controls: NSWindow? = nil) {
        if !restoredFrame && !window.isVisible { placeInitially(beside: controls) }
        bringOnScreen(content)
    }

    /// Place `content` in the panel and bring the panel on screen. The first
    /// time, the panel takes its saved frame if there is one, otherwise its
    /// center is at `center`, as near as the visible frame of the screen that
    /// holds that point allows (of the nearest screen, if none holds it).
    /// Later showings leave the panel where it is, as `show(_:beside:)` does.
    public func show(_ content: NSView, centeredAt center: NSPoint) {
        if !restoredFrame && !window.isVisible { placeInitially(centeredAt: center) }
        bringOnScreen(content)
    }

    private func bringOnScreen(_ content: NSView) {
        place(content)
        // Explicitly false: AppKit otherwise lets events through where a
        // non-opaque window is fully clear.
        window.ignoresMouseEvents = false
        window.orderFront(nil)
        updateCapture()
    }

    /// Put `content` under the drag handle without bringing the panel on
    /// screen. A different view replaces the one shown before, unless that
    /// one has since moved elsewhere.
    func place(_ content: NSView) {
        if let previous = shown, previous !== content, previous.superview === container {
            previous.removeFromSuperview()
        }
        shown = content
        if content.superview !== container {
            content.removeFromSuperview()
            content.frame = container.bounds
            content.autoresizingMask = [.width, .height]
            container.addSubview(content, positioned: .below, relativeTo: dragView)
        }
    }

    /// Take the panel off screen; what it shows stays in place.
    public func hide() {
        dragView.cancelDrag()
        cancelPendingResize()
        hold.end()
        window.orderOut(nil)
        updateCapture()
    }

    /// Hide the panel and release its window.
    public func close() {
        dragView.cancelDrag()
        cancelPendingResize()
        hold.dismiss()
        capture?.update(window: nil, active: false)
        window.orderOut(nil)
        window.close()
    }

    /// The first showing: the saved frame and home if there are any, otherwise
    /// a place beside `controls`.
    func placeInitially(beside controls: NSWindow?) {
        if restoreSavedPlace() { return }
        let visible = controls.flatMap(environment.visibleFrame) ?? environment.mainVisibleFrame()
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let side = window.frame.width
        let anchor = controls?.frame ?? NSRect(x: visible.midX - 320, y: visible.midY, width: 0, height: 0)
        // To the right of the controls when there is room.
        let origin = NSPoint(x: min(visible.maxX - side, max(visible.minX, anchor.minX + 640)),
                             y: min(visible.maxY - side, max(visible.minY, anchor.midY - side/2)))
        placeFirst(NSRect(origin: origin, size: NSSize(width: side, height: side)))
    }

    /// The first showing: the saved frame and home if there are any, otherwise
    /// centered on `center`, moved the least distance that keeps the panel
    /// inside the visible frame of the screen that holds `center`.
    func placeInitially(centeredAt center: NSPoint) {
        if restoreSavedPlace() { return }
        let side = window.frame.width
        let visible = GlobeHome(center: center, side: side).screen(among: screens)?.visibleFrame
            ?? environment.mainVisibleFrame()
        let square = GlobeHome.square(around: center, side: side)
        placeFirst(visible.map { GlobeHome.place(square, inside: $0) } ?? square)
    }

    /// Takes the saved frame and home, if a frame is saved; returns whether
    /// it did. Either way the panel has had its first placement.
    private func restoreSavedPlace() -> Bool {
        restoredFrame = true
        if let name = options.frameAutosaveName, window.setFrameUsingName(name) {
            // AppKit may have pushed the restored frame inside the visible
            // frame; placing from the saved home puts it back exactly.
            let restored = window.frame
            if let saved = GlobeSavedPlace.read(from: Self.homeDefaultsKey(forFrameAutosaveName: name), in: environment.defaults) {
                home = saved.home
                beforeCenter = saved.wayBack
            } else {
                home = GlobeHome(frame: restored)
                beforeCenter = nil
            }
            saveHome()
            // Keep the saved position but the configured size.
            resize(to: options.size)
            return true
        }
        return false
    }

    /// With nothing saved: the panel stands at `frame`, which is its home.
    private func placeFirst(_ frame: NSRect) {
        window.setFrameOrigin(frame.origin)
        home = GlobeHome(frame: frame)
        beforeCenter = nil
        saveHome()
    }

    private func apply(_ options: Options, previous: Options?) {
        window.level = options.level
        window.collectionBehavior = options.appearsOnAllSpaces
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            : [.fullScreenAuxiliary]
        if previous?.frameAutosaveName != options.frameAutosaveName {
            window.setFrameAutosaveName(options.frameAutosaveName ?? "")
        }
        if previous != nil && previous?.size != options.size { resize(to: options.size) }
    }

    /// Place the panel at `size` from its home: a function of the home, the
    /// size and the screens, never of the frame before. Before there is a
    /// home, and during a drag, it resizes around its current center.
    private func resize(to size: CGFloat) {
        let side = Self.side(for: size)
        let old = window.frame
        let frame: NSRect
        let placed = dragView.isDragging ? nil : home
        if let placed {
            frame = placed.frame(side: side, screens: screens)
        } else {
            let square = GlobeHome.square(around: NSPoint(x: old.midX, y: old.midY), side: side)
            frame = environment.visibleFrame(window).map { GlobeHome.place(square, inside: $0) } ?? square
        }
        window.setFrame(frame, display: true)
    }

    private var screens: [GlobeScreen] { environment.screens() }

    /// The visible frame of the home's screen; before there is a home, of the
    /// screen the panel is on, or the main screen.
    private var placementVisibleFrame: NSRect? {
        if let home, let screen = home.screen(among: screens) { return screen.visibleFrame }
        return environment.visibleFrame(window) ?? environment.mainVisibleFrame()
    }

    // MARK: The home

    /// The key under which the home is saved, beside AppKit's "NSWindow Frame <name>".
    static func homeDefaultsKey(forFrameAutosaveName name: String) -> String {
        "SnowGlobe Home \(name)"
    }

    private func saveHome() {
        guard let name = options.frameAutosaveName, !name.isEmpty, let home else { return }
        GlobeSavedPlace(home: home, wayBack: beforeCenter).write(to: Self.homeDefaultsKey(forFrameAutosaveName: name), in: environment.defaults)
    }

    /// A drag dropped the window at `origin`: its center there, at its size
    /// then, is the new home, and the way back is forgotten.
    private func dragEnded(movedTo origin: NSPoint) {
        let side = window.frame.width
        home = GlobeHome(frame: NSRect(origin: origin, size: NSSize(width: side, height: side)))
        beforeCenter = nil
        saveHome()
    }

    /// The second or later click of a quick series. Every even click is a
    /// double-click: a second double-click straight after the first is clicks
    /// three and four to AppKit, since the pointer is still over the globe.
    /// None of them drags.
    private func multiClicked(_ count: Int) -> Bool {
        // The first click began a drag presentation that ends after the next
        // frame; end it now (which also puts back a click that slipped).
        PacedMTKView.globe(in: window)?.pacer?.renderer?.endDragPresentation()
        if count.isMultiple(of: 2) { doubleClicked() }
        return true
    }

    /// Out to the center of the screen at full size, or back to the place and
    /// size from before. Place and size change in one placement of the window,
    /// so the globe is never seen large in its corner or small in the center.
    private func doubleClicked() {
        // The window ends a hold before a press reaches the sphere; this covers any other way in.
        hold.end()
        // A scroll or pinch not yet applied (it has not shown) must not change the size afterwards.
        cancelPendingResize()
        // The size as asked for, exactly (the window's frame is rounded to whole points).
        let size = Self.side(for: options.size)
        let current = home ?? GlobeHome(frame: window.frame)
        var target = size
        if let earlier = beforeCenter {
            home = earlier.home
            beforeCenter = nil
            target = earlier.size
        } else if let visible = current.screen(among: screens)?.visibleFrame ?? placementVisibleFrame {
            let center = NSPoint(x: visible.midX, y: visible.midY)
            let alreadyThere = hypot(current.center.x - center.x, current.center.y - center.y) < 0.5
            let full = gestureSizeLimits(fitting: visible).upperBound
            if abs(full - size) >= 0.5 { target = full }
            if !(alreadyThere && target == size) {
                // (Nothing to come back from when neither the place nor the size changes.)
                beforeCenter = GlobeEarlierPlace(home: current, size: size)
            }
            home = GlobeHome(center: center, side: target == size ? window.frame.width : target)
        }
        saveHome()
        if target != size {
            // Through the same path as a size set by the host, then the host is told.
            options.size = target
            userDidResize?(target)
        } else {
            resize(to: options.size)
        }
        // A jump wakes a resting globe.
        PacedMTKView.globe(in: window)?.pacer?.wakeForInteraction()
    }

    // MARK: Resizing by scroll and pinch

    /// The largest side that fits the visible frame of the panel's screen.
    public var largestSize: CGFloat {
        Self.largestSize(fitting: placementVisibleFrame)
    }

    /// The largest side of a square that fits `visibleFrame`, within
    /// `Options.sizeRange`; without a frame, the top of that range.
    public static func largestSize(fitting visibleFrame: NSRect?) -> CGFloat {
        guard let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 else { return Options.sizeRange.upperBound }
        return side(for: min(visibleFrame.width, visibleFrame.height))
    }

    private var gestureSizeLimits: ClosedRange<CGFloat> {
        gestureSizeLimits(fitting: placementVisibleFrame)
    }

    /// The host's range, capped by what fits `visibleFrame`. Its top is the
    /// full size a double-click goes to.
    private func gestureSizeLimits(fitting visibleFrame: NSRect?) -> ClosedRange<CGFloat> {
        let lower = Self.side(for: options.gestureSizeRange.lowerBound)
        let upper = max(lower, min(options.gestureSizeRange.upperBound, Self.largestSize(fitting: visibleFrame)))
        return lower...upper
    }

    /// A scroll or pinch anywhere in the panel's window, or on the catcher.
    /// Outside a hold it is not ours (false), so the window dispatches it and
    /// only the sphere can start a resize; during a hold it is swallowed.
    func gestureDuringHold(_ event: NSEvent) -> Bool {
        guard hold.checkActive() else { return false }
        _ = gesture(event, overSphere: false)
        return true
    }

    /// Act on a scroll or pinch if it is ours: outside a hold one over the
    /// sphere from a gesture that began there; during a hold one from
    /// anywhere. Each acted on starts or restarts the hold.
    private func gesture(_ event: NSEvent, overSphere: Bool) -> Bool {
        let holding = hold.checkActive()
        guard overSphere || holding else { return false }
        let pinch = event.type == .magnify
        let verdict = pinch ? pinchFilter.verdict(phase: event.phase, momentumPhase: event.momentumPhase)
                            : scrollFilter.verdict(phase: event.phase, momentumPhase: event.momentumPhase)
        switch verdict {
        case .act:
            let doublings = pinch ? GlobeResizeTuning.doublings(magnification: event.magnification)
                                  : GlobeResizeTuning.doublings(scrollDeltaY: event.scrollingDeltaY,
                                                              precise: event.hasPreciseScrollingDeltas,
                                                              invertedFromDevice: event.isDirectionInvertedFromDevice)
            request(doublings)
            // Fingers resting on the trackpad ask for no change of size and
            // start no hold; during one, every event of the gesture keeps it.
            if holding || (doublings.isFinite && doublings != 0) {
                hold.start(at: GlobeEventLocation.screenPoint(of: event), below: window)
            }
            return true
        case .ignoredMomentum:
            // The glide after a flick: passed on outside a hold; during one
            // swallowed, keeping the hold until it is over, so it cannot
            // reach the page beneath.
            guard holding else { return false }
            hold.start(at: GlobeEventLocation.screenPoint(of: event), below: window)
            return true
        case .notOurs:
            return false
        }
    }

    /// Gather a size change for the next frame, and wake a resting globe.
    private func request(_ doublings: CGFloat) {
        guard doublings.isFinite, doublings != 0 else { return }
        pendingDoublings += doublings
        PacedMTKView.globe(in: window)?.pacer?.wakeForInteraction()
        guard environment.resizesOnFrames, resizeLink == nil else { return }
        // A trackpad sends several events per frame: resize once per frame,
        // paced by the display and no faster than the globe draws.
        let link = dragView.displayLink(target: ResizeLinkTarget(panel: self), selector: #selector(ResizeLinkTarget.step))
        if let fps = PacedMTKView.globe(in: window)?.preferredFramesPerSecond, fps > 0 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(min(fps, 30)), maximum: Float(fps), preferred: Float(fps))
        }
        link.add(to: .main, forMode: .common)
        resizeLink = link
    }

    /// Apply what was gathered since the last frame, through the same path as
    /// a size set by the host, then report.
    func applyPendingResize() {
        let doublings = pendingDoublings
        pendingDoublings = 0
        guard doublings != 0 else {
            resizeLink?.invalidate()   // nothing came during a whole frame
            resizeLink = nil
            return
        }
        let target = GlobeResizeTuning.size(from: options.size, doublings: doublings, within: gestureSizeLimits)
        guard target != options.size else { return }
        options.size = target
        userDidResize?(target)
    }

    private func cancelPendingResize() {
        pendingDoublings = 0
        resizeLink?.invalidate()
        resizeLink = nil
    }

    private func updateCapture() {
        capture?.update(window: window.isVisible ? window : nil, active: window.isVisible && desktopRefraction)
    }
}

private final class GlobePanelWindow: NSPanel {
    /// A scroll or pinch anywhere in the window comes here first and is
    /// dispatched as usual unless this returns true (only during a hold).
    /// Clicks and drags keep the sphere-only rule.
    var onGesture: ((NSEvent) -> Bool)?
    /// Any mouse button went down in the window, before the press is dispatched.
    var onMouseDown: (() -> Void)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .scrollWheel, .magnify:
            if onGesture?(event) == true { return }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            onMouseDown?()
        default:
            break
        }
        super.sendEvent(event)
    }
}
#endif
