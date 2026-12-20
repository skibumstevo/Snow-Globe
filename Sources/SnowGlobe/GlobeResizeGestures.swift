#if os(macOS)
import AppKit

/// The hold: after each scroll or pinch the panel acts on, it keeps hold of
/// the gesture for `GlobeResizeTuning.holdSeconds`, so the next swipe still
/// counts although the globe has shrunk or shifted from under the pointer:
/// anywhere in the panel's window, and outside it on the catcher. A hold
/// ends when its time runs out, on any press in the panel or on the catcher,
/// and when the panel hides or closes. One timer per hold, which waits again
/// when the deadline has moved.
@MainActor
final class GlobeResizeHold {
    private let now: () -> TimeInterval
    private let putsCatcherOnScreen: Bool
    /// A scroll or pinch reached the catcher.
    var onGesture: ((NSEvent) -> Void)?
    /// When the current hold ends, by `now`; nil when there is none.
    private var deadline: TimeInterval?
    // Both read by `deinit`, otherwise used on the main actor only.
    nonisolated(unsafe) private var timer: Timer?
    /// Made at the first hold and kept, off screen, between holds.
    nonisolated(unsafe) private(set) var catcher: GlobeCatcherWindow?

    init(now: @escaping () -> TimeInterval, putsCatcherOnScreen: Bool) {
        self.now = now
        self.putsCatcherOnScreen = putsCatcherOnScreen
    }

    deinit {
        // The catcher must never be left on screen, whoever lets go of the panel.
        guard catcher != nil || timer != nil else { return }
        let catcher = catcher, timer = timer
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                timer?.invalidate()
                catcher?.dismiss()
            }
        } else {
            Task { @MainActor in
                timer?.invalidate()
                catcher?.dismiss()
            }
        }
    }

    /// Whether a hold is on now. One whose time has run out ends here, catcher
    /// and all, even before its timer fires.
    func checkActive() -> Bool {
        guard let deadline else { return false }
        if now() < deadline { return true }
        end()
        return false
    }

    /// Start the hold, or restart it, from now, with the catcher centered on
    /// `pointer` (AppKit's global coordinates) just behind `globe`.
    func start(at pointer: NSPoint, below globe: NSWindow) {
        deadline = now() + GlobeResizeTuning.holdSeconds
        let catcher = self.catcher ?? GlobeCatcherWindow.make()
        if self.catcher == nil {
            catcher.onGesture = { [weak self] event in self?.onGesture?(event) }
            catcher.onPress = { [weak self] in self?.end() }
            self.catcher = catcher
        }
        catcher.putsItselfOnScreen = putsCatcherOnScreen
        catcher.place(centeredOn: pointer, below: globe)
        if timer == nil { scheduleTimer() }
    }

    private func scheduleTimer() {
        guard let deadline else { return }
        let timer = Timer(timeInterval: max(0.02, deadline - now()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                if self.checkActive() { self.scheduleTimer() }
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// End the hold, if any; a gesture must then begin over the sphere again.
    func end() {
        deadline = nil
        timer?.invalidate()
        timer = nil
        catcher?.remove()
    }

    /// End the hold and close the catcher for good.
    func dismiss() {
        end()
        catcher?.dismiss()
        catcher = nil
    }
}

/// The catcher: a small invisible window centered on the pointer during a
/// hold, just behind the globe, that takes the scrolls and pinches outside
/// the globe's window (a gesture outside the app's own windows never reaches
/// the app otherwise). It is a non-activating panel at the globe's level and
/// on its Spaces, never key or main, so the globe still gets its clicks.
///
/// So that it is not passed over as empty, `ignoresMouseEvents` is set to
/// false (AppKit's default lets events through a non-opaque window where it
/// is fully clear), and it is filled with black too faint to see
/// (`fillAlpha`, about one step in 255), so it is clear nowhere.
final class GlobeCatcherWindow: NSPanel {
    static var side: CGFloat { GlobeResizeTuning.catcherSide }
    static let fillAlpha: CGFloat = 0.005

    /// A scroll or pinch reached the catcher; it is swallowed either way.
    var onGesture: ((NSEvent) -> Void)?
    /// A mouse button went down on the catcher; the press is swallowed too.
    var onPress: (() -> Void)?
    /// When false, `place` only records where the catcher would be.
    var putsItselfOnScreen = true
    private(set) var isPlaced = false
    /// For tests, which keep the catcher off screen: the window it goes
    /// behind for the current hold.
    private(set) var orderedBelow: Int?

    static func make() -> GlobeCatcherWindow {
        let catcher = GlobeCatcherWindow(contentRect: NSRect(x: 0, y: 0, width: side, height: side),
                                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        catcher.title = "Snow Globe resize catcher"
        catcher.identifier = NSUserInterfaceItemIdentifier("snow-globe-resize-catcher")
        catcher.isReleasedWhenClosed = false
        catcher.isOpaque = false
        catcher.backgroundColor = NSColor(calibratedWhite: 0, alpha: fillAlpha)
        catcher.ignoresMouseEvents = false
        catcher.hasShadow = false
        catcher.hidesOnDeactivate = false
        catcher.isExcludedFromWindowsMenu = true
        catcher.isMovable = false
        catcher.animationBehavior = .none
        catcher.becomesKeyOnlyIfNeeded = true
        catcher.contentView = NSView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        return catcher
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Center on `pointer`, at `globe`'s level and on its Spaces; the first
    /// time in a hold, order in just behind `globe`.
    func place(centeredOn pointer: NSPoint, below globe: NSWindow) {
        let side = Self.side
        let frame = NSRect(x: (pointer.x - side/2).rounded(), y: (pointer.y - side/2).rounded(), width: side, height: side)
        if self.frame != frame { setFrame(frame, display: false) }
        if level != globe.level { level = globe.level }
        let behavior = globe.collectionBehavior.union(.ignoresCycle)
        if collectionBehavior != behavior { collectionBehavior = behavior }
        guard !isPlaced else { return }
        isPlaced = true
        orderedBelow = globe.windowNumber
        if putsItselfOnScreen { order(.below, relativeTo: globe.windowNumber) }
    }

    /// Off screen, until the next hold.
    func remove() {
        guard isPlaced else { return }
        isPlaced = false
        orderedBelow = nil
        orderOut(nil)
    }

    /// Off screen for good.
    func dismiss() {
        remove()
        onGesture = nil
        onPress = nil
        close()
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .scrollWheel, .magnify:
            onGesture?(event)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            onPress?()
        default:
            super.sendEvent(event)
        }
    }
}

/// Holds the panel weakly for the display link, which keeps its target.
@MainActor
final class ResizeLinkTarget: NSObject {
    weak var panel: FloatingSnowGlobePanel?
    init(panel: FloatingSnowGlobePanel) { self.panel = panel }
    @objc func step(_ link: CADisplayLink) {
        if let panel { panel.applyPendingResize() } else { link.invalidate() }
    }
}

/// How scrolling and pinching change the globe's size. Sizes multiply, so the
/// same finger movement is the same proportion small and large; amounts are
/// in doublings (+1 doubles the size, -1 halves it).
enum GlobeResizeTuning {
    /// Precise scrolling (trackpad, Magic Mouse): points of scroll per
    /// doubling. The whole range is four or five long swipes.
    static let pointsPerDoubling: CGFloat = 300
    /// Mouse wheels: lines per doubling; a notch is usually a line, about 9%.
    static let linesPerDoubling: CGFloat = 8
    /// Pinch: the size follows the fingers' spread raised to this power.
    static let pinchStrength: CGFloat = 2
    /// How long a hold lasts after the last event acted on.
    static let holdSeconds: TimeInterval = 1.25
    /// The catcher's side: the pointer may drift half of it between two
    /// swipes, and since it is recentered at each, drift adds up without limit.
    static let catcherSide: CGFloat = 200

    /// Doublings for a scroll event, positive for finger up or wheel away
    /// under either Natural scrolling setting. With Natural scrolling on,
    /// macOS flips `scrollingDeltaY` so content follows the fingers and sets
    /// `isDirectionInvertedFromDevice` (wheels too); undoing that flip gives
    /// the device's own direction.
    static func doublings(scrollDeltaY: CGFloat, precise: Bool, invertedFromDevice: Bool) -> CGFloat {
        let fingerUp = invertedFromDevice ? -scrollDeltaY : scrollDeltaY
        return fingerUp / (precise ? pointsPerDoubling : linesPerDoubling)
    }

    /// Doublings for a pinch: `magnification` is the change in the fingers'
    /// spread (0.1 is 10% wider).
    static func doublings(magnification: CGFloat) -> CGFloat {
        log2(1 + max(-0.9, magnification)) * pinchStrength
    }

    /// The size after `doublings`, within `limits`, never going the wrong way:
    /// a globe above the top (moved to a smaller screen) does not grow.
    static func size(from size: CGFloat, doublings: CGFloat, within limits: ClosedRange<CGFloat>) -> CGFloat {
        let wanted = min(limits.upperBound, max(limits.lowerBound, size * pow(2, doublings)))
        if doublings > 0 { return max(size, wanted) }
        if doublings < 0 { return min(size, wanted) }
        return size
    }
}

/// Decides which scroll or pinch events the globe acts on: only a gesture
/// whose beginning it saw, so a scroll that started over another window and
/// drifts across the globe does nothing. The glide macOS sends after a flick
/// never counts, so the size stays where the finger lifted; after a gesture
/// of ours it is told apart, so that a hold can swallow it. Mouse wheels send
/// no phases; every notch counts.
struct GlobeGestureFilter {
    private var ownsGesture = false
    private var momentumMayFollow = false

    enum Verdict: Equatable {
        case act
        /// The glide after a gesture of ours.
        case ignoredMomentum
        case notOurs
    }

    mutating func verdict(phase: NSEvent.Phase, momentumPhase: NSEvent.Phase) -> Verdict {
        if !momentumPhase.isEmpty {
            let ours = momentumMayFollow
            if momentumPhase.contains(.ended) || momentumPhase.contains(.cancelled) { momentumMayFollow = false }
            guard ours else { return .notOurs }
            return .ignoredMomentum
        }
        momentumMayFollow = false
        if phase.isEmpty {   // a mouse wheel: no gesture at all
            ownsGesture = false
            return .act
        }
        if phase.contains(.mayBegin) || phase.contains(.began) {
            ownsGesture = true
            return .act
        }
        guard ownsGesture else { return .notOurs }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            ownsGesture = false
            momentumMayFollow = phase.contains(.ended)
        }
        return .act
    }
}
#endif
