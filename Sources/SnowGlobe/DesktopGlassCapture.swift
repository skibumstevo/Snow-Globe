#if os(macOS)
import AppKit
import Combine
import CoreMedia
@preconcurrency import ScreenCaptureKit

/// A live, memory-only desktop backdrop for a floating globe's glass (macOS).
///
/// Streams the display under the globe's window through ScreenCaptureKit, leaving the globe's own
/// window out so it never refracts itself, and hands each complete frame to `backdrop`. It captures
/// no audio, saves nothing and sends nothing. It keeps only the latest frame, and lets go of that
/// frame ten seconds after the capture pauses. It needs Screen Recording
/// access; without it `state` is `.permissionNeeded` and the globe keeps particle refraction and
/// ordinary transparency.
///
/// Pass `backdrop` to `SnowGlobeView(glassBackdrop:)` and call `update(window:active:lens:)` when
/// the floating globe is shown, moves to another window, or is hidden. Window moves, window resizes
/// and display changes are followed automatically. Asking for access is the app's decision: `enable()` asks and
/// opens System Settings, and is meant for an explicit control; nothing else here prompts.
/// See Privacy in the README.
@MainActor
public final class DesktopGlassCapture: ObservableObject {
    /// Where desktop refraction stands.
    /// - off: not wanted, or the panel is not on a screen.
    /// - permissionNeeded: macOS Screen Recording access is missing; only the
    ///   user can grant it (`enable()` asks).
    /// - starting: a capture stream is being set up; live once the first frame arrives.
    /// - live: frames are arriving.
    /// - paused: wanted, but every globe showing the backdrop is paused or
    ///   resting; the stream is stopped. The last image stays behind the glass
    ///   for ten seconds, then the backdrop is cleared; a globe that
    ///   draws after that shows the desktop unbent until the first new frame.
    /// - failed: the stream stopped or could not start. It retries by itself
    ///   after a bounded back-off (2, 4, 8, 16, 32 s, then every 60 s) and at
    ///   once when the Mac or its screens wake or the session becomes active;
    ///   `enable()` also retries immediately.
    public enum State: Equatable, Sendable { case off, permissionNeeded, starting, live, paused, failed(String) }

    @Published public private(set) var state: State = .off
    public let backdrop = GlassBackdrop()

    private weak var window: NSWindow?
    /// The window the capture follows, if any.
    var followedWindow: NSWindow? { window }
    private var lens: NSRect?
    private var wanted = false
    private var displayID: CGDirectDisplayID?
    private var generation = 0
    // Written only on the main actor; `deinit` reads them once nothing else holds the capture.
    private nonisolated(unsafe) var stream: SCStream?
    private nonisolated(unsafe) var sink: DesktopFrameSink?
    private nonisolated(unsafe) var startTask: Task<Void, Never>?
    private nonisolated(unsafe) var firstFrameTimeout: Task<Void, Never>?
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    private nonisolated(unsafe) var retryTask: Task<Void, Never>?
    private nonisolated(unsafe) var releaseTask: Task<Void, Never>?
    /// Failures in a row since refraction was last live; sets the back-off.
    private(set) var consecutiveFailures = 0
    /// For tests: the delay before the scheduled retry, if one is pending.
    private(set) var pendingRetryDelay: Double?
    /// For tests: how many times the capture looked again at where its window is.
    private(set) var refreshCount = 0

    /// Seconds the last frame stays in memory after the capture pauses. Long enough that a globe
    /// which rests and soon wakes again still has the desktop behind its glass; short enough that
    /// no picture of the screen stays in memory while the globe stays still. Tests shorten it.
    var pausedFrameLifetime: Double = 10

    /// Seconds to wait before retrying after `failures` failures in a row.
    nonisolated static func retryDelay(afterFailures failures: Int) -> Double {
        min(60, 2 * pow(2, Double(max(0, failures - 1))))
    }

    /// A one-line status for the UI.
    public var message: String {
        switch state {
        case .off: return "Particle refraction"
        case .permissionNeeded:
            return "Desktop refraction is off. Allow Screen Recording access for \(Self.appName), then reopen the app if macOS asks."
        case .starting: return "Preparing desktop refraction…"
        case .live: return "Desktop refraction is live · processed locally"
        case .paused: return "Desktop refraction pauses while the globe is still"
        case .failed(let message): return message
        }
    }

    /// True when a button should be offered: permission is missing, or the
    /// last attempt failed (Retry starts one now instead of waiting).
    public var needsAction: Bool {
        if case .permissionNeeded = state { return true }
        if case .failed = state { return true }
        return false
    }

    public init() {
        backdrop.onDemandChange = { [weak self] in self?.refresh() }
        // A frame given a new size posts a resize and no move, even when its
        // origin changed too (a globe growing around its center, or jumping
        // to the center of the screen at another size), so both are followed.
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
                     NSApplication.didChangeScreenParametersNotification, NSApplication.didBecomeActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let moved = note.object as? NSWindow
                let screensChanged = note.name == NSApplication.didChangeScreenParametersNotification
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let moved, moved !== self.window { return }
                    if screensChanged { self.stop(); self.setState(.off) }
                    self.refresh()
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        })
        // After sleep, a screen lock or a fast user switch, try again at once.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, case .failed = self.state else { return }
                    self.retryNow(resetBackoff: true)
                }
            })
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        retryTask?.cancel()
        releaseTask?.cancel()
        startTask?.cancel()
        firstFrameTimeout?.cancel()
        sink?.invalidate()
        if let stream { Task { try? await stream.stopCapture() } }
    }

    /// Follow `window` while `active`; stop otherwise. `lens` is the globe's rectangle in the
    /// window's coordinates when the globe does not fill its window (a caption under it, for
    /// example); nil means the whole window.
    public func update(window: NSWindow?, active: Bool, lens: NSRect? = nil) {
        self.window = window
        self.lens = lens
        wanted = active
        refresh()
    }

    /// Asks for Screen Recording access, opening System Settings when macOS will not prompt.
    public func enable() {
        if !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() {
            setState(.permissionNeeded)
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            return
        }
        retryNow(resetBackoff: true)
    }

    /// A rectangle in AppKit screen coordinates (bottom-left origin) as `GlassBackdrop` wants it:
    /// normalized to the display image, top-left origin.
    nonisolated static func viewport(of rect: NSRect, onScreen screen: NSRect) -> CGRect {
        CGRect(x: (rect.minX - screen.minX) / screen.width,
               y: (screen.maxY - rect.maxY) / screen.height,
               width: rect.width / screen.width,
               height: rect.height / screen.height)
    }

    nonisolated static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "this app"
    }

    /// Leaving the pause in any way cancels the letting go of its frame.
    private func setState(_ next: State) {
        if next != .paused { releaseTask?.cancel(); releaseTask = nil }
        if state != next { state = next }
    }

    /// No globe would see new frames: stop the stream and keep the last image for
    /// `pausedFrameLifetime`, counted from the moment the capture pauses. Looking
    /// again while paused does not push that moment out.
    func pause() {
        guard state != .paused else { return }
        stop(keepImage: true)
        setState(.paused)
        let lifetime = pausedFrameLifetime
        releaseTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(lifetime)) } catch { return }
            guard !Task.isCancelled, let self, self.state == .paused else { return }
            self.releaseTask = nil
            self.backdrop.clear()
        }
    }

    fileprivate func firstFrameArrived(generation token: Int) {
        guard token == generation else { return }
        firstFrameTimeout?.cancel(); firstFrameTimeout = nil
        consecutiveFailures = 0
        setState(.live)
    }

    fileprivate func streamStopped(generation token: Int, reason: String) {
        guard token == generation else { return }
        fail("Desktop refraction stopped: \(reason)")
    }

    /// Stop, report the failure, and schedule a retry after the back-off.
    func fail(_ message: String) {
        stop()
        setState(.failed(message))
        consecutiveFailures += 1
        let delay = Self.retryDelay(afterFailures: consecutiveFailures)
        pendingRetryDelay = delay
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, case .failed = self.state else { return }
            self.retryNow(resetBackoff: false)
        }
    }

    /// Drop whatever is running and start a fresh attempt. A wake, a session
    /// switch or `enable()` resets the back-off; a scheduled retry keeps it.
    private func retryNow(resetBackoff: Bool) {
        retryTask?.cancel(); retryTask = nil
        pendingRetryDelay = nil
        if resetBackoff { consecutiveFailures = 0 }
        stop()
        setState(.off)
        refresh()
    }

    private func refresh() {
        refreshCount += 1
        guard wanted, let window, let screen = window.screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            stop(); setState(.off); return
        }
        // macOS permission is the source of truth. A second, hidden preference
        // used to leave refraction off even after screen access was allowed.
        guard CGPreflightScreenCaptureAccess() else {
            stop(); setState(.permissionNeeded); return
        }
        // Nobody would see new frames: stop the stream; the last image stays a while.
        guard backdrop.isDrawn else {
            if case .failed = state { return }   // the retry schedule continues
            pause(); return
        }
        if state == .paused { setState(.off) }
        let id = number.uint32Value
        // A stream on another display stops (a stopped or paused one has none).
        if let current = displayID, current != id { stop() }
        let lensOnScreen = lens.map { window.convertToScreen($0) } ?? window.frame
        backdrop.updateViewport(Self.viewport(of: lensOnScreen, onScreen: screen.frame))
        guard stream == nil, startTask == nil else { return }
        if case .failed = state { return }
        displayID = id
        setState(.starting)
        let token = generation
        let windowID = CGWindowID(window.windowNumber)
        let backingScale = screen.backingScaleFactor
        let streamName = "\(Self.appName) desktop refraction"
        startTask = Task { [weak self] in
            guard let self else { return }
            var candidate: SCStream?
            var output: DesktopFrameSink?
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard !Task.isCancelled, token == self.generation else { return }
                guard let display = content.displays.first(where: { $0.displayID == id }),
                      let overlay = content.windows.first(where: { $0.windowID == windowID }) else {
                    throw CaptureFailure("The floating globe's display is unavailable.")
                }
                let filter = SCContentFilter(display: display, excludingWindows: [overlay])
                let config = SCStreamConfiguration()
                // Keep one display available while dragging so coordinates update instantly,
                // even when a static desktop produces no new frames. Keep no frame history.
                let scale = min(backingScale, 4096 / Double(max(display.width, display.height)))
                config.width = max(1, Int(Double(display.width) * scale))
                config.height = max(1, Int(Double(display.height) * scale))
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                // Frames out at once: the mailbox keeps the newest, and up to three
                // renderer frames in flight each hold the one they sampled, so up to
                // four; five leaves ScreenCaptureKit one to write into.
                config.queueDepth = 5
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.displayP3
                config.showsCursor = false
                config.capturesAudio = false
                config.streamName = streamName
                let sink = DesktopFrameSink(backdrop: self.backdrop, owner: self, generation: token)
                output = sink
                let capture = SCStream(filter: filter, configuration: config, delegate: sink)
                candidate = capture
                try capture.addStreamOutput(sink, type: .screen,
                                            sampleHandlerQueue: DispatchQueue(label: "SnowGlobe.desktop", qos: .userInteractive))
                self.stream = capture
                self.sink = sink
                try await capture.startCapture()
                guard !Task.isCancelled, token == self.generation else {
                    sink.invalidate(); try? await capture.stopCapture(); return
                }
                self.stream = capture
                self.sink = sink
                self.startTask = nil
                // Starting a stream doesn't prove that any usable screen pixels
                // arrived. Report Live only after the first complete BGRA frame.
                if self.state == .starting {
                    self.firstFrameTimeout = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        guard let self, token == self.generation, self.state == .starting else { return }
                        self.fail("No desktop image received. Check Screen Recording access.")
                    }
                }
            } catch {
                output?.invalidate()
                if let candidate { try? await candidate.stopCapture() }
                guard token == self.generation else { return }
                self.fail("Desktop refraction unavailable: \(error.localizedDescription)")
            }
        }
    }

    private func stop(keepImage: Bool = false) {
        generation += 1
        startTask?.cancel(); startTask = nil
        firstFrameTimeout?.cancel(); firstFrameTimeout = nil
        sink?.invalidate(); sink = nil
        let previous = stream
        stream = nil; displayID = nil
        if !keepImage { backdrop.clear() }
        if let previous { Task { try? await previous.stopCapture() } }
    }
}

private struct CaptureFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Receives frames on ScreenCaptureKit's queue. `active` is guarded by the lock; the capture it
/// reports to is reached only on the main actor.
private final class DesktopFrameSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var deliveredFirstFrame = false
    private let backdrop: GlassBackdrop
    private weak var owner: DesktopGlassCapture?
    private let generation: Int

    init(backdrop: GlassBackdrop, owner: DesktopGlassCapture, generation: Int) {
        self.backdrop = backdrop
        self.owner = owner
        self.generation = generation
    }

    func invalidate() { lock.lock(); active = false; lock.unlock() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = metadata.first?[.status] as? Int, SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixels = sample.imageBuffer,
              CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else { return }
        lock.lock()
        guard active else { lock.unlock(); return }
        backdrop.store(pixels)
        let first = !deliveredFirstFrame
        deliveredFirstFrame = true
        lock.unlock()
        if first {
            let owner = self.owner, generation = self.generation
            Task { @MainActor in owner?.firstFrameArrived(generation: generation) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock(); let report = active; lock.unlock()
        guard report else { return }
        let owner = self.owner, generation = self.generation, reason = error.localizedDescription
        Task { @MainActor in owner?.streamStopped(generation: generation, reason: reason) }
    }
}

#endif
