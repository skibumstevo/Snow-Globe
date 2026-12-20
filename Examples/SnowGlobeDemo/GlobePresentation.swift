import SwiftUI
import SnowGlobe

/// Move a single hosting view between the controls and an independent panel.
/// Its SwiftUI identity, Metal renderer, and particle history survive each move.
struct GlobeSurface: NSViewRepresentable {
    let globe: SnowGlobeView
    let isFloating: Bool
    /// The menu a right-click on the globe opens: on the sphere of the
    /// floating globe, anywhere on the globe in the controls.
    var menu: NSMenu?
    let glassEffect: Double
    let capture: DesktopGlassCapture
    /// Side of the floating panel in points.
    var panelSize: Double = 420
    /// Called with the new side when the user resizes the floating globe by
    /// scrolling or pinching over it; the host stores it as `panelSize`.
    var panelResized: (Double) -> Void = { _ in }
    /// Called each time the globe has gone out into the floating panel and
    /// the panel is on screen, placed and sized, with the controls resized
    /// beside it.
    var floated: () -> Void = {}
    /// Where the floating panel's center goes, given its side, the first time
    /// it is shown if it has no place remembered; nil places it beside the
    /// controls window.
    var firstPanelCenter: (CGFloat) -> NSPoint? = { _ in nil }

    /// The smallest floating size, for the slider, scroll and pinch, and the
    /// remembered size (the library allows down to 64).
    static let smallestPanelSize = 80.0

    /// The least height of the controls window's content: room at the
    /// smallest width (540) for the controls in their tallest state (the
    /// screen saver's line, Claude's summary line, the key to Claude's signs
    /// with its switch on a row of its own, the Show in row, and the desktop
    /// refraction line asking for permission with its button). With the
    /// globe floating that is the header and the controls, 992 points;
    /// embedded, the header and the controls with a globe 240 points high
    /// between them, 1009. A window shorter than this scrolls its content.
    static let controlsMinimumHeight: CGFloat = 1010

    /// The controls window's smallest content height, low enough for the
    /// window to fit a small laptop screen; its content scrolls there.
    static let controlsWindowMinimumHeight: CGFloat = 400

    /// The content size a controls window opens at: `wanted`, made no taller
    /// than a screen whose visible frame is `visibleHeight` high can show
    /// below the window's title bar, and no shorter than the window's
    /// smallest height.
    static func openingContentSize(_ wanted: NSSize, visibleHeight: CGFloat, titleBarHeight: CGFloat) -> NSSize {
        NSSize(width: wanted.width,
               height: max(controlsWindowMinimumHeight, min(wanted.height, visibleHeight - titleBarHeight)))
    }

    /// The floating panel's options: on every Space and beside full-screen
    /// apps, its place remembered between launches, resized by scroll and
    /// pinch from the slider's smallest size up to what fits its screen.
    static func panelOptions(size: Double) -> FloatingSnowGlobePanel.Options {
        FloatingSnowGlobePanel.Options(
            size: CGFloat(size), appearsOnAllSpaces: true, frameAutosaveName: "SnowGlobeFloatingPanel",
            gestureSizeRange: CGFloat(smallestPanelSize)...FloatingSnowGlobePanel.Options.sizeRange.upperBound)
    }

    /// The line under the Globe size slider.
    static let floatingHint = "Drag the globe to move it; scroll or pinch over it to resize it. Double-click it to send it to the center of the screen at full size, and again to send it back to its place and size. Turn off Free-floating globe to bring it back."

    /// The Globe size slider's help.
    static let sizeHelp = "Size of the floating globe, up to what fits its screen. Scrolling or pinching over the globe changes it too: finger up for bigger, down for smaller; a double-click takes it to full size and back. It appears on every Space and beside full-screen apps."

    /// The largest floating size now: what fits the visible frame of the
    /// screen the floating globe is on (the main screen before it floats).
    @MainActor static func largestPanelSize() -> Double {
        let screen = NSApp?.floatingGlobeWindow?.screen ?? NSScreen.main
        return max(smallestPanelSize + 1, Double(FloatingSnowGlobePanel.largestSize(fitting: screen?.visibleFrame)))
    }

    /// The remembered floating size, brought between the smallest size and
    /// `largest` (at launch, `largestPanelSizeOnAnyScreen()`).
    static func rememberedPanelSize(_ saved: Double, largest: Double) -> Double {
        min(largest, max(smallestPanelSize, saved))
    }

    /// For a size remembered from an earlier launch: what fits the largest
    /// screen attached, so a size chosen on a large display is not lost.
    @MainActor static func largestPanelSizeOnAnyScreen() -> Double {
        let sizes = NSScreen.screens.map { Double(FloatingSnowGlobePanel.largestSize(fitting: $0.visibleFrame)) }
        return max(smallestPanelSize + 1, sizes.max() ?? Double(FloatingSnowGlobePanel.Options.sizeRange.upperBound))
    }

    func makeCoordinator() -> Coordinator { Coordinator(globe: globe, panelSize: panelSize) }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.host.rootView = globe
        coordinator.isFloating = isFloating
        coordinator.menu = menu
        coordinator.glassEffect = glassEffect
        coordinator.capture = capture
        coordinator.sizeLink.hostChanged(panelSize)
        coordinator.panelResized = panelResized
        coordinator.floated = floated
        coordinator.firstPanelCenter = firstPanelCenter
        // Reparent and resize after SwiftUI has finished its current layout.
        DispatchQueue.main.async { [weak coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.present(in: view)
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.invalidate()
    }

    @MainActor
    final class Coordinator {
        let host: NSHostingView<SnowGlobeView>
        /// The library's floating panel, created the first time the globe floats.
        private(set) var panel: FloatingSnowGlobePanel?
        var isFloating = false
        var menu: NSMenu?
        var glassEffect = 0.45
        var sizeLink: PanelSizeLink
        var panelResized: (Double) -> Void = { _ in }
        var floated: () -> Void = {}
        var firstPanelCenter: (CGFloat) -> NSPoint? = { _ in nil }
        weak var capture: DesktopGlassCapture?
        private var presentedFloating = false
        private var embeddedWindowFrame: NSRect?
        private var valid = true

        init(globe: SnowGlobeView, panelSize: Double) {
            sizeLink = PanelSizeLink(size: panelSize)
            host = NSHostingView(rootView: globe)
            host.sizingOptions = []
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.clear.cgColor
        }

        func present(in container: NSView) {
            guard valid, let controls = container.window else { return }
            // In the panel the menu is the sphere's alone, not its window's
            // clear corners, where the host is too.
            host.menu = isFloating ? nil : menu
            if isFloating {
                let floating = panel ?? makePanel(near: controls)
                floating.menu = menu
                sizeLink.applyRequest(to: floating)
                floating.capture = capture
                floating.desktopRefraction = glassEffect > 0.0001
                if !presentedFloating {
                    embeddedWindowFrame = controls.frame
                    if let center = firstPanelCenter(floating.window.frame.width) {
                        floating.show(host, centeredAt: center)
                    } else {
                        floating.show(host, beside: controls)
                    }
                    resizeControls(controls, floating: true)
                    floated()
                }
            } else {
                moveHost(to: container)
                panel?.hide()
                if presentedFloating { resizeControls(controls, floating: false) }
            }
            presentedFloating = isFloating
        }

        /// The sizes the user gives the panel go through the link to the host.
        func forwardReports(from panel: FloatingSnowGlobePanel) {
            panel.userDidResize = { [weak self] size in
                guard let self else { return }
                self.panelResized(self.sizeLink.panelReported(Double(size)))
            }
        }

        private func makePanel(near controls: NSWindow) -> FloatingSnowGlobePanel {
            let panel = FloatingSnowGlobePanel(options: GlobeSurface.panelOptions(size: sizeLink.size), capture: capture)
            forwardReports(from: panel)
            self.panel = panel
            return panel
        }

        private func moveHost(to destination: NSView) {
            guard host.superview !== destination else { return }
            host.removeFromSuperview()
            host.frame = destination.bounds
            host.autoresizingMask = [.width, .height]
            destination.addSubview(host, positioned: .below, relativeTo: destination.subviews.first)
        }

        private func resizeControls(_ controls: NSWindow, floating: Bool) {
            controls.title = floating ? "Snow Globe Controls" : "Snow Globe"
            controls.titleVisibility = floating ? .visible : .hidden
            controls.contentMinSize = NSSize(width: 540,height: GlobeSurface.controlsWindowMinimumHeight)
            if floating {
                let top = controls.frame.maxY
                // Wider than the smallest width, the controls need no more height.
                let wanted = NSSize(width: 620,height: GlobeSurface.controlsMinimumHeight)
                controls.setContentSize(GlobeSurface.openingContentSize(
                    wanted, visibleHeight: (controls.screen ?? NSScreen.main)?.visibleFrame.height ?? wanted.height,
                    titleBarHeight: controls.frame.height - controls.contentLayoutRect.height))
                controls.setFrameOrigin(NSPoint(x: controls.frame.minX,y: top-controls.frame.height))
            } else if let frame = embeddedWindowFrame {
                controls.setFrame(frame,display: true)
            }
        }

        func invalidate() {
            valid = false
            host.removeFromSuperview()
            panel?.close()
            panel = nil
        }
    }
}

/// Keeps the host's stored globe size and the floating panel's size in step.
///
/// The slider's value reaches the panel a turn of the main loop after the
/// SwiftUI update that brought it (`present(in:)`); the panel resizes itself
/// on scroll and pinch and reports the size for the host to store. A report
/// can therefore come back from the host after the panel has moved on, so the
/// panel is asked to change only when the host's value differs from the last
/// one the link knew, and the size is never read back from the window. It
/// stays a `Double` (`CGFloat` on the Mac) throughout, so nothing drifts by
/// rounding.
struct PanelSizeLink: Equatable {
    /// The size as last given by the host or reported by the panel.
    private(set) var size: Double
    private var hasRequest = false

    init(size: Double) { self.size = size }

    /// A SwiftUI update brought the host's value.
    mutating func hostChanged(_ value: Double) {
        guard value != size else { return }
        size = value
        hasRequest = true
    }

    /// The size the panel should take now, if the host asked for one.
    mutating func takeRequest() -> Double? {
        defer { hasRequest = false }
        return hasRequest ? size : nil
    }

    /// Give the panel the size the host asked for, if any, unless it has it already.
    @MainActor mutating func applyRequest(to panel: FloatingSnowGlobePanel) {
        if let wanted = takeRequest(), panel.options.size != CGFloat(wanted) {
            panel.options.size = CGFloat(wanted)
        }
    }

    /// The panel resized itself; returns what the host should store.
    mutating func panelReported(_ value: Double) -> Double {
        size = value
        hasRequest = false
        return value
    }
}

extension NSUserInterfaceItemIdentifier {
    /// The controls window's identifier.
    static let controlsWindow = NSUserInterfaceItemIdentifier("snow-globe-controls")
    /// The welcome window's identifier.
    static let welcomeWindow = NSUserInterfaceItemIdentifier("snow-globe-welcome")
}

extension NSApplication {
    /// The controls window, once it has been made.
    var controlsWindow: NSWindow? { windows.first { $0.identifier == .controlsWindow } }

    /// The welcome window, once it has been opened.
    var welcomeWindow: NSWindow? { windows.first { $0.identifier == .welcomeWindow } }

    /// The floating globe's panel, once the globe has floated.
    var floatingGlobeWindow: NSWindow? { windows.first { $0.identifier == FloatingSnowGlobePanel.windowIdentifier } }
}
