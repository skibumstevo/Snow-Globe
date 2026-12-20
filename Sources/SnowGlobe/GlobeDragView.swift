#if os(macOS)
import AppKit

/// Where an event happened, in AppKit's global coordinates.
enum GlobeEventLocation {
    /// The event's own Quartz position, not its position in the window:
    /// converting a queued event's window coordinates with the window's new
    /// frame would feed the window's last move back into the next one.
    @MainActor
    static func screenPoint(of event: NSEvent) -> NSPoint {
        guard let location = event.cgEvent?.location, let primary = NSScreen.screens.first else {
            return NSEvent.mouseLocation
        }
        return appKitPoint(fromQuartz: location, primaryScreenHeight: primary.frame.maxY)
    }

    /// A point in Quartz's global coordinates (origin at the top-left of the
    /// primary screen, `NSScreen.screens.first`, y down) in AppKit's (origin
    /// at its bottom-left, y up), for any arrangement of displays.
    static func appKitPoint(fromQuartz point: CGPoint, primaryScreenHeight: CGFloat) -> NSPoint {
        NSPoint(x: point.x, y: primaryScreenHeight - point.y)
    }
}

/// The view over the panel that takes the mouse: only the visible sphere is
/// a handle. A drag runs without a modal loop: each mouse event records the
/// wanted origin, and the globe's renderer moves the window inside the Core
/// Animation transaction that presents its next frame, so the picture never
/// lags the window.
///
/// Its `menu` is the sphere's contextual menu, opened by AppKit itself: on a
/// right mouse-down `NSView.rightMouseDown(with:)` asks `menu(for:)`, and on
/// a Control-click the window asks it before the press would reach
/// `mouseDown(with:)`, so a press that opens the menu starts no drag.
final class GlobeDragView: NSView {
    private var dragStart: (pointer: NSPoint, window: NSPoint)?
    /// The latest origin the drag asked for.
    private var dragOrigin: NSPoint?
    private weak var renderer: ParticleRenderer?
    /// Scroll and pinch over the sphere; what the panel does not act on
    /// (false) goes on as usual.
    var onGesture: ((NSEvent) -> Bool)?
    /// The second or later click of a quick series; when the panel takes it
    /// (true), the press starts no drag.
    var onMultiClick: ((Int) -> Bool)?
    /// A drag ended having moved the window to this origin.
    var onDragEnd: ((NSPoint) -> Void)?

    /// How far the pointer may slip during a press that still counts as a
    /// click. A click that slips is put back and is no drag, so it keeps the
    /// home and the way back: otherwise one slipped click on a globe filling
    /// the screen would lose the way back for good.
    static let clickSlip: CGFloat = 3

    var isDragging: Bool { dragStart != nil }

    override func scrollWheel(with event: NSEvent) {
        if onGesture?(event) != true { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) {
        if onGesture?(event) != true { super.magnify(with: event) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let radius = min(bounds.width, bounds.height)*CGFloat(ParticleRenderer.globeRadiusFraction)
        return hypot(local.x-bounds.midX, local.y-bounds.midY) <= radius ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The menu, except while a drag is under way: a right press then opens
    /// nothing.
    override func menu(for event: NSEvent) -> NSMenu? {
        isDragging ? nil : super.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        cancelDrag()
        if event.clickCount > 1, onMultiClick?(event.clickCount) == true { return }
        dragStart = (screenPointer(event), window.frame.origin)
        // The globe in this window, found through the library's own registry.
        if let globe = PacedMTKView.globe(in: window) {
            globe.pacer?.wakeForInteraction()
            if let renderer = globe.pacer?.renderer, renderer.beginDragPresentation(in: window, view: globe) {
                self.renderer = renderer
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let start = dragStart else { return }
        let pointer = screenPointer(event)
        let origin = NSPoint(x: start.window.x+pointer.x-start.pointer.x,
                             y: start.window.y+pointer.y-start.pointer.y)
        dragOrigin = origin
        // Without a drawing globe (paused or missing), move the window directly.
        if let renderer, renderer.isDragPresenting { renderer.dragPresentation?.pendingOrigin = origin }
        else { window.setFrameOrigin(origin) }
    }

    override func mouseUp(with event: NSEvent) {
        if dragStart != nil { mouseDragged(with: event) }
        finishDrag()
        renderer?.dragPresentation?.finishAfterFrame = true
        renderer = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelDrag()
        super.viewWillMove(toWindow: newWindow)
    }

    func cancelDrag() {
        finishDrag()
        renderer?.endDragPresentation()
        renderer = nil
    }

    /// Report where the drag left the window, if it moved it by more than
    /// `clickSlip`; a press within that is put back.
    private func finishDrag() {
        let start = dragStart, origin = dragOrigin
        dragStart = nil
        dragOrigin = nil
        guard let start, let origin, origin != start.window else { return }
        if hypot(origin.x - start.window.x, origin.y - start.window.y) <= Self.clickSlip {
            if let renderer, renderer.isDragPresenting { renderer.dragPresentation?.pendingOrigin = start.window }
            else { window?.setFrameOrigin(start.window) }
            return
        }
        onDragEnd?(origin)
    }

    private func screenPointer(_ event: NSEvent) -> NSPoint {
        GlobeEventLocation.screenPoint(of: event)
    }

    override func resetCursorRects() {
        // The square the sphere fills: its radius is `globeRadiusFraction` of the side.
        let inset = (1 - 2 * CGFloat(ParticleRenderer.globeRadiusFraction)) / 2
        addCursorRect(bounds.insetBy(dx: bounds.width*inset, dy: bounds.height*inset), cursor: .openHand)
    }
}
#endif
