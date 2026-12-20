#if os(macOS)
import AppKit
import MetalKit

/// The globe as a plain AppKit view, for hosts that are not SwiftUI.
///
/// It takes what `SnowGlobeView` takes, as properties that can be changed at
/// any time, and adds the one thing a SwiftUI view cannot offer: `invalidate()`,
/// which stops the drawing and frees the renderer (about 140 MB of buffers)
/// at that moment, rather than whenever the view happens to be released.
/// A screen saver needs exactly that. The system keeps a screen saver's
/// process, and the views it made, long after the screen saver was dismissed,
/// so the globe has to be taken down when a session ends and built again for
/// the next one (see Examples/SnowGlobeSaver).
///
/// Creating it runs the renderer's warm-up synchronously, as creating a
/// `SnowGlobeView` does. Everything here is main-thread only.
@MainActor
public final class SnowGlobeNSView: NSView {
    /// Effort from 0 (idle) to 1 (maximum).
    public var activity: Float { didSet { if activity != oldValue { apply() } } }
    /// False lets particles fall and settle; true restores circulation.
    public var isConnected: Bool { didSet { if isConnected != oldValue { apply() } } }
    public var configuration: SnowGlobeConfiguration { didSet { if configuration != oldValue { apply() } } }
    /// Files the agent can see; see `SnowGlobeView`.
    public var contextItems: [SnowGlobeContextItem] = [] { didSet { if contextItems != oldValue { apply() } } }
    /// What assistive technology is told about the context items in place of
    /// the count of attached files; see `SnowGlobeView`. Nothing drawn depends on it.
    public var contextItemsDescription: String?
    /// Signs that something has just happened; see `SnowGlobeFlurry`.
    public var flurries: [SnowGlobeFlurry] = [] { didSet { if flurries != oldValue { apply() } } }
    /// A share of the activity marked in a hue of its own; see `SnowGlobeAccent`.
    public var accent: SnowGlobeAccent? { didSet { if accent != oldValue { apply() } } }
    public var speechMeter: SpeechMeter? { didSet { if speechMeter !== oldValue { apply() } } }
    public var glassBackdrop: GlassBackdrop? { didSet { if glassBackdrop !== oldValue { apply() } } }
    public var motion: GlobeMotion? { didSet { if motion !== oldValue { apply() } } }
    /// Stop simulating and drawing; time stands still until it is false again.
    public var isPaused: Bool { didSet { if isPaused != oldValue { apply() } } }
    /// How the globe tells that nobody can see it; see `SnowGlobeVisibility`.
    public var visibility: SnowGlobeVisibility { didSet { if visibility != oldValue { apply() } } }
    /// Called on the main queue if Metal could not start.
    public var onError: ((Error) -> Void)?
    /// Why Metal could not start, if it could not. The view is then empty.
    public private(set) var failure: Error?
    /// False once `invalidate()` has run.
    public private(set) var isValid = true
    /// Presentation visibility only: true while the globe draws and Core
    /// Animation has confirmed none of its frames on a screen for two
    /// seconds. The globe goes on drawing; what this means is the host's to
    /// decide, and it can be wrong (on a busy Mac the confirmations can stay
    /// away from frames that are shown). Always false under the other
    /// visibilities, and while the globe is paused, resting or invalidated.
    public var isUnseen: Bool { isValid && coordinator.pacer.isUnseen }
    /// Called on the main queue when `isUnseen` changes, with its new value.
    public var onUnseenChange: ((Bool) -> Void)?
    /// Presentation visibility only: how many frames the globe drew while
    /// it asked whether they reach a screen, and what Core Animation said of
    /// them, since the view was made (see `SnowGlobeFrameCounts`). All zero
    /// under the other visibilities and after `invalidate()`.
    public var frameCounts: SnowGlobeFrameCounts {
        guard isValid, visibility == .presentation, let renderer = coordinator.renderer else { return SnowGlobeFrameCounts() }
        return renderer.presentation.counts
    }

    private let coordinator = MetalGlobe.Coordinator()
    private var metalView: MTKView?

    public init(frame: NSRect = .zero, activity: Float = 0, isConnected: Bool = true,
                configuration: SnowGlobeConfiguration = .default, isPaused: Bool = false,
                visibility: SnowGlobeVisibility = .window) {
        self.activity = activity
        self.isConnected = isConnected
        self.configuration = configuration
        self.isPaused = isPaused
        self.visibility = visibility
        super.init(frame: frame)
        let globe = self.globe
        let metalView = globe.makeView(coordinator: coordinator)
        metalView.frame = bounds
        metalView.autoresizingMask = [.width, .height]
        addSubview(metalView)
        self.metalView = metalView
        coordinator.pacer.onUnseenChange = { [weak self] in
            guard let self else { return }
            self.onUnseenChange?(self.isUnseen)
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("SnowGlobeNSView is made in code") }

    public override var isOpaque: Bool { isValid && failure == nil && globe.isOpaque }

    // The same words the SwiftUI view gives assistive technology.
    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .image }
    public override func accessibilityLabel() -> String? { MetalGlobe.accessibilityLabel }
    public override func accessibilityValue() -> Any? {
        MetalGlobe.accessibilityValue(activity: activity, isConnected: isConnected, contextItems: contextItems,
                                      contextItemsDescription: contextItemsDescription)
    }

    /// Automatic appearance follows the view's own.
    private var isDark: Bool {
        switch configuration.appearance {
        case .dark: return true
        case .light: return false
        case .automatic: return effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    /// The inputs as they are now, in the form the shared steps take.
    private var globe: MetalGlobe {
        MetalGlobe(activity: activity, isConnected: isConnected, configuration: configuration.normalized,
                   dark: isDark, speechMeter: speechMeter, glassBackdrop: glassBackdrop, motion: motion,
                   contextItems: contextItems, flurries: flurries, accent: accent, isPaused: isPaused,
                   visibility: visibility) { [weak self] error in
            self?.failure = error
            self?.onError?(error)
        }
    }

    /// Pass the current inputs on, as a SwiftUI update would.
    private func apply() {
        guard let metalView else { return }   // none after invalidate()
        let globe = self.globe
        globe.updateBackground(metalView)
        globe.refresh(coordinator)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply()
    }

    /// Stop drawing and free the renderer and everything it holds, now. The
    /// view stays where it is and shows nothing; make a new one to draw
    /// again. Safe to call more than once.
    public func invalidate() {
        guard isValid else { return }
        isValid = false
        guard let metalView else { return }
        MetalGlobe.dismantle(metalView, coordinator: coordinator)
        metalView.removeFromSuperview()
        self.metalView = nil
    }

    deinit {
        // A view let go of without invalidate() must not leave its timers
        // and observers behind. Views are released on the main thread; if
        // this one somehow is not, finish there.
        let metalView = metalView, coordinator = coordinator
        guard let metalView else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { MetalGlobe.dismantle(metalView, coordinator: coordinator) }
        } else {
            DispatchQueue.main.async { MetalGlobe.dismantle(metalView, coordinator: coordinator) }
        }
    }
}
#endif
