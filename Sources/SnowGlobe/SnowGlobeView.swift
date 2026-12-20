import MetalKit
import SwiftUI

/// How the globe tells whether anybody can see it.
public enum SnowGlobeVisibility: Sendable {
    /// From its window (the default): it pauses while the window reports
    /// being covered or minimized, while the app is hidden and (on iOS)
    /// while the scene is not active.
    case window
    /// From its own frames: it asks Core Animation whether the frames it
    /// draws reach a screen and reports what it finds (`isUnseen` on
    /// `SnowGlobeNSView`). It goes on drawing either way: what an unseen
    /// globe means is its host's to decide, and the report can be wrong (on
    /// a busy Mac the confirmations can stay away from frames that are
    /// shown). For a host whose window cannot be trusted. A screen saver's
    /// view is such a host: the system shows it through another process,
    /// its window may never report being visible, and it may be started in
    /// a window that is never shown at all.
    case presentation
    /// Not at all: only `isPaused`, sleeping screens and settled snow stop it.
    case unchecked
}

/// What Core Animation said of the frames a globe drew under presentation
/// visibility, counted since the view was made, so that a host can say what
/// its check saw. A frame drawn and in neither of the other two counts has
/// not been reported yet, or never was.
public struct SnowGlobeFrameCounts: Equatable, Sendable {
    /// Frames drawn while the globe asked whether they reach a screen.
    public var drawn: Int
    /// Of those, the frames Core Animation reported as shown.
    public var shown: Int
    /// Of those, the frames Core Animation reported as never shown.
    public var notShown: Int

    public init(drawn: Int = 0, shown: Int = 0, notShown: Int = 0) {
        self.drawn = drawn
        self.shown = shown
        self.notShown = notShown
    }
}

/// A resizable Metal particle indicator for macOS and iOS.
/// Keep the same view identity and SpeechMeter instance across updates to preserve motion history.
@MainActor
public struct SnowGlobeView: View {
    private let activity: Float
    private let isConnected: Bool
    private let configuration: SnowGlobeConfiguration
    private let speechMeter: SpeechMeter?
    private let glassBackdrop: GlassBackdrop?
    private let motion: GlobeMotion?
    private let contextItems: [SnowGlobeContextItem]
    private let contextItemsDescription: String?
    private let flurries: [SnowGlobeFlurry]
    private let accent: SnowGlobeAccent?
    private let isPaused: Bool
    private let visibility: SnowGlobeVisibility
    private let onError: ((Error) -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @State private var failure: String?

    /// - Parameters:
    ///   - activity: Effort from 0 (idle) to 1 (maximum). Large changes respond faster.
    ///   - isConnected: False lets particles fall and settle; true restores circulation.
    ///   - configuration: Shared, tuned defaults unless explicitly overridden.
    ///   - speechMeter: A persistent, thread-safe mailbox fed using actual audio playback time.
    ///   - glassBackdrop: Optional local image for refraction behind a transparent globe.
    ///   - motion: Optional physical input; also enables automatic window inertia on macOS.
    ///   - contextItems: Files the agent can see. Each pending item is a large particle,
    ///     up to six; committing an item breaks its particle up into the stream.
    ///     The globe considers the first `SnowGlobeContextItem.maxListed` items.
    ///   - contextItemsDescription: What assistive technology is told about the
    ///     context items in place of the count of attached files; nil for a host
    ///     whose items are files.
    ///   - flurries: Signs that something has just happened. For a few seconds
    ///     part of the snow takes each one's hue; see `SnowGlobeFlurry`. The
    ///     globe considers the last `SnowGlobeFlurry.maxListed`, the newest.
    ///   - accent: A share of the activity marked as being of a second kind,
    ///     shown in its hue in the crossing rings; see `SnowGlobeAccent`.
    ///   - isPaused: Stop simulating and drawing; time stands still until it is false
    ///     again, and resuming does not jump. The globe also pauses by itself while
    ///     its window is covered or minimized, the app is hidden, the screens sleep
    ///     or (on iOS) the scene is not active, and while disconnected snow lies
    ///     settled with nothing changing.
    ///   - visibility: How the globe tells that nobody can see it: from its
    ///     window (the default), from whether its frames reach a screen, or
    ///     not at all. See `SnowGlobeVisibility`. Sleeping screens and settled
    ///     snow pause the globe whichever is chosen.
    ///   - onError: Called on the main queue if Metal initialization fails.
    public init(activity: Float = 0, isConnected: Bool = true,
                configuration: SnowGlobeConfiguration = .default,
                speechMeter: SpeechMeter? = nil, glassBackdrop: GlassBackdrop? = nil,
                motion: GlobeMotion? = nil,
                contextItems: [SnowGlobeContextItem] = [],
                contextItemsDescription: String? = nil,
                flurries: [SnowGlobeFlurry] = [],
                accent: SnowGlobeAccent? = nil,
                isPaused: Bool = false,
                visibility: SnowGlobeVisibility = .window,
                onError: ((Error) -> Void)? = nil) {
        self.activity = activity
        self.isConnected = isConnected
        self.configuration = configuration
        self.speechMeter = speechMeter
        self.glassBackdrop = glassBackdrop
        self.motion = motion
        self.contextItems = contextItems
        self.contextItemsDescription = contextItemsDescription
        self.flurries = flurries
        self.accent = accent
        self.isPaused = isPaused
        self.visibility = visibility
        self.onError = onError
    }

    public var body: some View {
        let dark = configuration.appearance == .dark ||
            (configuration.appearance == .automatic && colorScheme == .dark)
        ZStack {
            MetalGlobe(activity: activity, isConnected: isConnected,
                       configuration: configuration.normalized, dark: dark, speechMeter: speechMeter,
                       glassBackdrop: glassBackdrop, motion: motion, contextItems: contextItems,
                       flurries: flurries, accent: accent, isPaused: isPaused, visibility: visibility) { error in
                failure = error.localizedDescription
                onError?(error)
            }
            if let failure {
                ContentUnavailableView("Metal renderer unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MetalGlobe.accessibilityLabel)
        .accessibilityValue(MetalGlobe.accessibilityValue(activity: activity, isConnected: isConnected, contextItems: contextItems,
                                                            contextItemsDescription: contextItemsDescription))
    }
}

/// The globe's inputs and the steps that build, update and take down its
/// Metal view. SwiftUI drives it through the representable conformances
/// below; SnowGlobeNSView (AppKit) drives the same steps by hand.
@MainActor
struct MetalGlobe {
    let activity: Float
    let isConnected: Bool
    let configuration: SnowGlobeConfiguration
    let dark: Bool
    let speechMeter: SpeechMeter?
    let glassBackdrop: GlassBackdrop?
    let motion: GlobeMotion?
    let contextItems: [SnowGlobeContextItem]
    let flurries: [SnowGlobeFlurry]
    let accent: SnowGlobeAccent?
    let isPaused: Bool
    let visibility: SnowGlobeVisibility
    let onError: (Error) -> Void

    @MainActor
    final class Coordinator {
        var renderer: ParticleRenderer?
        let pacer = FramePacer()
    }

    /// What assistive technology is told the globe shows; the label beside
    /// it is `accessibilityLabel`. The same words for SwiftUI and AppKit.
    nonisolated static let accessibilityLabel = "Snow Globe activity"
    /// A host's description of its context items takes the place of the
    /// count of attached files; an empty one leaves the state alone. The
    /// count is of the items the globe considers, as the particles are.
    nonisolated static func accessibilityValue(activity: Float, isConnected: Bool, contextItems: [SnowGlobeContextItem],
                                               contextItemsDescription: String? = nil) -> String {
        let state = isConnected ? "\(Int(sanitized(activity, in: 0...1, fallback: 0)*100)) percent" : "Disconnected"
        if let contextItemsDescription {
            return contextItemsDescription.isEmpty ? state : "\(state), \(contextItemsDescription)"
        }
        let attached = Set(SnowGlobeContextItem.considered(contextItems).filter { $0.state == .pending }.map(\.id)).count
        switch attached {
        case 0: return state
        case 1: return "\(state), 1 file attached"
        default: return "\(state), \(attached) files attached"
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Creating the renderer runs its warm-up (about 856 simulation steps)
    /// synchronously on the main thread, so creating the view, or changing its
    /// identity, stalls the UI briefly. Keep the view's identity stable.
    func makeView(coordinator: Coordinator) -> MTKView {
        let view = PacedMTKView(frame: .zero)
        do {
            let renderer = try ParticleRenderer(initialDark: dark ? 1 : 0,
                initialDisc: configuration.shape == .disc ? 1 : 0,
                initialIdleSpeed: configuration.idleSpeed,
                // Density: the particle count in banks of 16,800 (1.0 = 16,800).
                initialDensity: Float(configuration.particleCount)/ParticleRenderer.baseParticleCount,
                initialSize: configuration.particleSize, initialTrailLength: configuration.trailLength,
                initialSnowSaturation: configuration.snowSaturation)
            coordinator.renderer = renderer
            update(renderer)
            view.device = renderer.device
            view.colorPixelFormat = .rgba16Float
            view.depthStencilPixelFormat = .invalid
            view.framebufferOnly = true
            view.preferredFramesPerSecond = 120
            view.enableSetNeedsDisplay = false
            view.isPaused = false
            view.delegate = renderer
            #if os(macOS)
            view.wantsLayer = true
            #endif
            coordinator.pacer.visibility = visibility
            coordinator.pacer.attach(view: view, renderer: renderer)
            coordinator.pacer.hostPaused = isPaused
            if let layer = view.layer as? CAMetalLayer {
                layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
                layer.wantsExtendedDynamicRangeContent = true
                layer.isOpaque = isOpaque
            }
            updateBackground(view)
        } catch {
            view.isPaused = true
            DispatchQueue.main.async { onError(error) }
        }
        return view
    }

    func update(_ renderer: ParticleRenderer) {
        renderer.targetGlassEffect = configuration.glassEffect
        renderer.opacity = configuration.opacity
        renderer.glassBackdrop = glassBackdrop
        renderer.motionInput = motion
        renderer.motionSensitivity = configuration.motionSensitivity
        renderer.transparentBackground = configuration.transparentBackground
        renderer.cloud = configuration.presentation == .cloud
        renderer.cloudScale = configuration.cloudScale
        renderer.cloudFadeStart = configuration.cloudFadeStart
        renderer.speechMeter = speechMeter
        if speechMeter == nil {
            renderer.targetSpeech = .zero
            renderer.targetSpeechWaveform = []
            renderer.targetSpeechSessionActive = false
        }
        renderer.targetSpeechExpression = configuration.speechExpression
        renderer.targetLiveWaveform = configuration.speechMode == .live ? 1 : 0
        renderer.targetFlashFactor = configuration.flashFactor
        renderer.targetActivity = sanitized(activity, in: 0...1, fallback: 0)
        renderer.targetConnected = isConnected
        renderer.targetContextItems = contextItems
        renderer.targetFlurries = flurries
        renderer.targetAccent = accent
        renderer.targetDark = dark ? 1 : 0
        renderer.targetDisc = configuration.shape == .disc ? 1 : 0
        renderer.targetDensity = Float(configuration.particleCount)/ParticleRenderer.baseParticleCount
        renderer.targetSize = configuration.particleSize
        renderer.targetIdleSpeed = configuration.idleSpeed
        renderer.targetTrailLength = configuration.trailLength
        renderer.targetSnowSaturation = configuration.snowSaturation
        renderer.targetSpeakingTrailLength = configuration.speakingTrailLength
        renderer.preferredFramesPerSecond = configuration.preferredFramesPerSecond
    }

    /// Apply SwiftUI's latest inputs; a changed input ends a rest.
    func refresh(_ coordinator: Coordinator) {
        guard let renderer = coordinator.renderer else { return }
        update(renderer)
        coordinator.pacer.visibility = visibility
        coordinator.pacer.hostPaused = isPaused
        coordinator.pacer.inputsChanged()
    }

    /// MTKView holds its delegate weakly, so dropping the coordinator's renderer
    /// frees its buffers (about 141 MiB) once frames in flight finish.
    static func dismantle(_ view: MTKView, coordinator: Coordinator) {
        coordinator.pacer.detach()
        view.isPaused = true
        view.delegate = nil
        coordinator.renderer = nil
    }

    /// Whether every pixel is drawn opaque: always for the cloud (black
    /// behind the snow), otherwise unless the globe is see-through.
    var isOpaque: Bool {
        configuration.presentation == .cloud
            || (!configuration.transparentBackground && configuration.opacity >= 1)
    }

    func updateBackground(_ view: MTKView) {
        #if os(macOS)
        view.layer?.isOpaque = isOpaque
        #else
        view.layer.isOpaque = isOpaque
        view.isOpaque = isOpaque
        view.backgroundColor = view.isOpaque ? .black : .clear
        #endif
    }
}

#if os(macOS)
extension MetalGlobe: NSViewRepresentable {
    func makeNSView(context: Context) -> MTKView { makeView(coordinator: context.coordinator) }
    func updateNSView(_ view: MTKView, context: Context) {
        updateBackground(view)
        refresh(context.coordinator)
    }
    static func dismantleNSView(_ view: MTKView, coordinator: Coordinator) { dismantle(view, coordinator: coordinator) }
}
#elseif os(iOS)
extension MetalGlobe: UIViewRepresentable {
    func makeUIView(context: Context) -> MTKView { makeView(coordinator: context.coordinator) }
    func updateUIView(_ view: MTKView, context: Context) {
        updateBackground(view)
        refresh(context.coordinator)
    }
    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) { dismantle(view, coordinator: coordinator) }
}
#endif

/// An MTKView that tells its pacer when it moves to another window (a floating
/// globe moves the view between windows). On macOS it also records which window
/// it is in, so library code such as FloatingSnowGlobePanel can reach the globe
/// in a window without searching the view tree.
final class PacedMTKView: MTKView {
    var onWindowChange: (() -> Void)?
    weak var pacer: FramePacer?
    #if os(macOS)
    private static let byWindow = NSMapTable<NSWindow, PacedMTKView>.weakToWeakObjects()

    /// The globe currently shown in `window`, if any.
    static func globe(in window: NSWindow) -> PacedMTKView? { byWindow.object(forKey: window) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window, Self.byWindow.object(forKey: window) === self { Self.byWindow.removeObject(forKey: window) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { Self.byWindow.setObject(self, forKey: window) }
        onWindowChange?()
    }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }
    #endif
}

/// Decides when the globe draws. It stops the MTKView while the host pauses it,
/// while nobody can see it (window fully covered or minimized, app hidden,
/// screens asleep, iOS scene not active) and while the renderer rests on
/// settled snow. Each time drawing resumes it resets the renderer's frame
/// clock, so the first frame takes one simulation step instead of catching up.
@MainActor
final class FramePacer {
    var hostPaused = false { didSet { if hostPaused != oldValue { refresh() } } }
    /// How the globe tells that nobody can see it (SnowGlobeVisibility).
    var visibility = SnowGlobeVisibility.window { didSet { if visibility != oldValue { refresh() } } }
    /// Presentation visibility only: true while the globe draws and Core
    /// Animation has confirmed none of its frames on a screen for
    /// `unseenAfter`. It stops nothing; the host decides what it means.
    private(set) var isUnseen = false { didSet { if isUnseen != oldValue { onUnseenChange?() } } }
    /// Called whenever `isUnseen` changes.
    var onUnseenChange: (() -> Void)?
    /// How long drawing may go on with no frame confirmed before the globe
    /// counts as unseen: from when drawing started or started again, or from
    /// the last frame that was confirmed.
    nonisolated static let unseenAfter: CFTimeInterval = 2
    /// How often the proof is checked.
    nonisolated static let proofInterval: TimeInterval = 1
    /// The clock the proof uses. Tests replace it.
    var now: () -> CFTimeInterval = { CACurrentMediaTime() }
    private var drawingSince: CFTimeInterval = 0
    private var unseenSince: CFTimeInterval = 0
    private var proofTimer: Timer?
    private(set) var isPaused = false
    private weak var view: PacedMTKView?
    private(set) weak var renderer: ParticleRenderer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var screensAsleep = false
    /// Set only from the window's own occlusion and minimize notifications. A
    /// window that has not reported yet counts as visible: while a new window is
    /// still being ordered on screen its occlusion state lacks "visible", and
    /// reading it then would pause a globe that is about to appear.
    private var windowOccluded = false
    private var restPoll: Timer?
    /// The backdrop this globe last told whether it is drawing.
    private weak var reportedBackdrop: GlassBackdrop?
    #if os(macOS)
    /// Whether the screens sleep right now. Tests replace it so they do not
    /// depend on the display of the Mac they run on.
    static var screensAreAsleep: () -> Bool = { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    #endif

    func attach(view: PacedMTKView, renderer: ParticleRenderer) {
        self.view = view
        self.renderer = renderer
        view.pacer = self
        view.onWindowChange = { [weak self] in
            self?.windowOccluded = false
            self?.refresh()
        }
        renderer.onRestChange = { [weak self] in self?.refresh() }
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, on center: NotificationCenter = center,
                     _ handler: @escaping @MainActor (FramePacer, Notification) -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated { if let self { handler(self, notification) } }
            }
            observers.append((center, token))
        }
        func observe(_ name: Notification.Name, on center: NotificationCenter = center, _ handler: @escaping @MainActor (FramePacer) -> Void) {
            observe(name, on: center) { pacer, _ in handler(pacer) }
        }
        #if os(macOS)
        // Only this view's window counts.
        observe(NSWindow.didChangeOcclusionStateNotification) { pacer, notification in
            guard let window = notification.object as? NSWindow, window === pacer.view?.window else { return }
            pacer.windowOccluded = !window.occlusionState.contains(.visible)
            pacer.refresh()
        }
        observe(NSWindow.didMiniaturizeNotification) { pacer, notification in
            guard (notification.object as? NSWindow) === pacer.view?.window else { return }
            pacer.windowOccluded = true
            pacer.refresh()
        }
        observe(NSWindow.didDeminiaturizeNotification) { pacer, notification in
            guard (notification.object as? NSWindow) === pacer.view?.window else { return }
            pacer.windowOccluded = false
            pacer.refresh()
        }
        // Moving the window stirs the snow while awake (window inertia, sampled
        // in draw(in:)); a move while resting must wake it to be felt.
        observe(NSWindow.didMoveNotification) { pacer, notification in
            guard let window = notification.object as? NSWindow, window === pacer.view?.window,
                  let renderer = pacer.renderer, renderer.respondsToWindowMotion else { return }
            renderer.wake()
        }
        observe(NSApplication.didHideNotification) { $0.refresh() }
        observe(NSApplication.didUnhideNotification) { $0.refresh() }
        // An app started while the screens sleep never sees the sleep notification.
        screensAsleep = Self.screensAreAsleep()
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.screensDidSleepNotification, on: workspace) { $0.screensAsleep = true; $0.refresh() }
        observe(NSWorkspace.screensDidWakeNotification, on: workspace) { $0.screensAsleep = false; $0.refresh() }
        #else
        observe(UIScene.didActivateNotification) { $0.refresh() }
        observe(UIScene.willDeactivateNotification) { $0.refresh() }
        observe(UIScene.didEnterBackgroundNotification) { $0.refresh() }
        observe(UIScene.willEnterForegroundNotification) { $0.refresh() }
        #endif
        refresh()
    }

    func detach() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        restPoll?.invalidate()
        restPoll = nil
        proofTimer?.invalidate()
        proofTimer = nil
        reportedBackdrop?.report(ObjectIdentifier(self), drawing: nil)
        reportedBackdrop = nil
    }

    /// The user is handling the globe (dragging its window): end a rest so the
    /// window's motion reaches the snow.
    func wakeForInteraction() {
        renderer?.wake()   // reaches refresh() through onRestChange
    }

    /// SwiftUI delivered new inputs; any change ends a rest.
    func inputsChanged() {
        renderer?.wakeIfInputsChanged()
        reportDemand()   // the backdrop may have been replaced
    }

    /// Tell the backdrop (desktop capture) whether this globe is drawing, so
    /// capture stops while the globe is paused or resting.
    private func reportDemand() {
        let backdrop = renderer?.glassBackdrop
        if reportedBackdrop !== backdrop {
            reportedBackdrop?.report(ObjectIdentifier(self), drawing: nil)
            reportedBackdrop = backdrop
        }
        backdrop?.report(ObjectIdentifier(self), drawing: !isPaused)
    }

    /// Nobody can see the globe: the screens sleep, the app is hidden, or its
    /// window is fully covered or minimized. The window, the app and the
    /// scene are asked only under window visibility; sleeping screens always
    /// count. (Presentation visibility only reports, through `isUnseen`.)
    var hiddenFromView: Bool {
        #if os(macOS)
        if screensAsleep { return true }
        guard visibility == .window else { return false }
        if NSApp?.isHidden == true { return true }
        return view?.window != nil && windowOccluded
        #else
        guard visibility == .window else { return false }
        guard let window = view?.window else { return false }
        guard let scene = window.windowScene else { return false }
        return scene.activationState != .foregroundActive
        #endif
    }

    func refresh() {
        guard let view, let renderer else { return }
        let resting = renderer.isResting
        // Only these stop the globe. "Unseen" (presentation visibility) is a
        // report about a globe that draws, so a stopped one is never unseen.
        let paused = hostPaused || hiddenFromView || resting
        let proving = visibility == .presentation && !paused
        if !proving { isUnseen = false }
        if isPaused && !paused { renderer.resetFrameClock() }
        isPaused = paused
        if view.isPaused != paused { view.isPaused = paused }
        updateDisplayProof(proving: proving)
        #if os(macOS)
        // No frames will come to finish a drag presentation: move the window
        // to the last wanted origin now and fall back to direct moves.
        if paused { renderer.endDragPresentation() }
        #endif
        reportDemand()
        // While resting, look a few times a second for speech or motion that
        // arrives without a SwiftUI update.
        if resting && !hostPaused && !hiddenFromView {
            if restPoll == nil {
                let poll = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let renderer = self.renderer else { return }
                        renderer.wakeIfLiveInputArrived(at: CACurrentMediaTime())
                    }
                }
                // Common modes: also while a menu is open or a window is dragged.
                RunLoop.main.add(poll, forMode: .common)
                restPoll = poll
            }
        } else {
            restPoll?.invalidate()
            restPoll = nil
        }
    }

    // MARK: Presentation visibility: do the frames reach a screen?

    /// Start or stop asking for the proof. While it is wanted the renderer
    /// records what Core Animation reports of each frame, and a timer checks
    /// that record about once a second.
    private func updateDisplayProof(proving: Bool) {
        guard let renderer else { return }
        renderer.tracksPresentation = proving
        if proving {
            guard proofTimer == nil else { return }
            // Drawing starts, or starts again after a stop: a fresh allowance
            // for the first frame to be shown.
            drawingSince = now()
            let timer = Timer(timeInterval: Self.proofInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkDisplayProof() }
            }
            RunLoop.main.add(timer, forMode: .common)
            proofTimer = timer
        } else {
            proofTimer?.invalidate()
            proofTimer = nil
        }
    }

    /// Presentation visibility, about once a second while the globe draws.
    /// Drawing with no frame confirmed for `unseenAfter` seconds: unseen. A
    /// frame confirmed after that: seen again. Either way it draws on.
    func checkDisplayProof() {
        // (A globe that is stopped outright is never "unseen".)
        guard visibility == .presentation, !isPaused, let renderer else { return }
        let shown = renderer.presentation.lastShown
        if isUnseen {
            if shown > unseenSince { isUnseen = false }
        } else if now() - max(drawingSince, shown) > Self.unseenAfter {
            isUnseen = true
            unseenSince = now()
        }
    }
}
