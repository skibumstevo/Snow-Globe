import XCTest
import MetalKit
@testable import SnowGlobe

/// Pausing and frame-rate control: the simulation keeps its fixed 120 Hz step
/// whatever the drawing rate, pausing stops time, and resuming does not jump.
@MainActor
final class FramePacingTests: XCTestCase {
    #if os(macOS)
    override func setUp() {
        super.setUp()
        // Pacing must not depend on whether this Mac's display is asleep.
        screensAreAwakeForThisTest()
    }
    #endif

    private var now: CFTimeInterval = 1_000

    /// One frame the way draw(in:) runs it. A paused view draws none: MetalKit
    /// does not call draw(in:) then. Returns the number of simulation steps taken.
    @discardableResult
    private func frame(_ renderer: ParticleRenderer, view: MTKView? = nil, fps: Double = 60) throws -> Int {
        defer { now += 1 / fps }
        if view?.isPaused == true { return 0 }
        let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        let steps = renderer.simulate(elapsed: renderer.frameElapsed(at: now), command: command)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertNil(command.error)
        return steps
    }

    private func renderer() throws -> ParticleRenderer {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        return try ParticleRenderer()
    }

    private func pacer(for renderer: ParticleRenderer) -> (FramePacer, PacedMTKView) {
        let view = PacedMTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: renderer.device)
        let pacer = FramePacer()
        pacer.attach(view: view, renderer: renderer)
        addTeardownBlock { pacer.detach() }
        return (pacer, view)
    }

    /// The rate asked of MetalKit follows the host's preference within the
    /// limits. It is a preference: MetalKit then draws at the nearest rate the
    /// display supports (50 on a 60 Hz display can draw at 60), which this
    /// test does not and cannot check.
    func testPreferredFrameRateFollowsTheHostWithinLimits() {
        XCTAssertEqual(ParticleRenderer.frameRate(display: 120, preferred: nil), 120)
        XCTAssertEqual(ParticleRenderer.frameRate(display: 120, preferred: 60), 60)
        XCTAssertEqual(ParticleRenderer.frameRate(display: 120, preferred: 30), 30)
        XCTAssertEqual(ParticleRenderer.frameRate(display: 120, preferred: 10), 30)
        XCTAssertEqual(ParticleRenderer.frameRate(display: 60, preferred: 120), 60)
        var configuration = SnowGlobeConfiguration()
        XCTAssertNil(configuration.preferredFramesPerSecond)
        XCTAssertNil(configuration.normalized.preferredFramesPerSecond)
        configuration.preferredFramesPerSecond = 12
        XCTAssertEqual(configuration.normalized.preferredFramesPerSecond, SnowGlobeConfiguration.minimumFramesPerSecond)
    }

    /// Two seconds of drawing advance the simulation by two seconds at 120,
    /// 60 and 30 frames per second.
    func testRateLimitLeavesSimulatedSpeedUnchanged() throws {
        let renderer = try renderer()
        for fps in [120.0, 60, 30] {
            // The first frame after a reset takes a single step by design; measure
            // from the next one. Each later frame covers 1/fps of a second: one
            // step at 120 fps, two at 60, four at 30.
            renderer.resetFrameClock()
            try frame(renderer, fps: fps)
            let start = renderer.simulationTime
            var steps = 0
            for _ in 0..<Int(2 * fps) { steps += try frame(renderer, fps: fps) }
            print("FramePacingTests: \(fps) fps: \(steps) steps, \(renderer.simulationTime - start) s simulated in 2 s")
            XCTAssertEqual(steps, 240, accuracy: 1, "\(fps) fps")
            XCTAssertEqual(renderer.simulationTime - start, 2, accuracy: 1.0 / 120 + 1e-9, "\(fps) fps")
        }
    }

    func testPausingStopsTheClocksAndResumingDoesNotJump() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        for _ in 0..<60 { try frame(renderer, view: view) }
        XCTAssertFalse(view.isPaused)
        pacer.hostPaused = true
        XCTAssertTrue(view.isPaused)
        let paused = (renderer.simulationTime, renderer.flowTime)
        for _ in 0..<120 { try frame(renderer, view: view) }
        XCTAssertEqual(renderer.simulationTime, paused.0, "Simulation time moved while paused")
        XCTAssertEqual(renderer.flowTime, paused.1, "Flow time moved while paused")
        now += 5   // a long pause, then resume
        pacer.hostPaused = false
        XCTAssertFalse(view.isPaused)
        XCTAssertEqual(try frame(renderer, view: view), 1, "The first frame after resuming caught up")
        XCTAssertEqual(renderer.simulationTime - paused.0, 1.0 / 120, accuracy: 1e-9)
        var steps = 0
        for _ in 0..<60 { steps += try frame(renderer, view: view) }
        XCTAssertEqual(steps, 120, accuracy: 1)
    }

    /// A new window's occlusion state lacks "visible" until it is on screen; the
    /// pacer must not read that as covered, or the globe never starts drawing.
    func testANewWindowDoesNotPauseTheGlobe() throws {
        #if os(macOS)
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 64, height: 64), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        XCTAssertFalse(window.occlusionState.contains(.visible), "Precondition: a window never shown is not visible")
        window.contentView = view
        XCTAssertNotNil(view.window)
        XCTAssertFalse(pacer.isPaused, "The globe paused in a window that has not reported being covered")
        XCTAssertFalse(view.isPaused)
        #endif
    }

    /// Sleeping screens stop the globe and its clocks; waking after real
    /// drawing takes one step, not a burst.
    func testScreenSleepPausesAndWakingDoesNotBurst() throws {
        #if os(macOS)
        let renderer = try renderer()
        let (_, view) = pacer(for: renderer)
        for _ in 0..<60 { try frame(renderer, view: view) }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertTrue(view.isPaused)
        let asleep = renderer.simulationTime
        for _ in 0..<60 { try frame(renderer, view: view) }
        XCTAssertEqual(renderer.simulationTime, asleep, "Time moved while the screens slept")
        now += 30
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertFalse(view.isPaused)
        XCTAssertEqual(try frame(renderer, view: view), 1, "Waking after drawing caught up in a burst")
        #endif
    }

    /// A host that cannot trust what its window reports (a screen saver's
    /// view is shown by the system through another process) chooses another
    /// visibility. Under either, a window that says it is covered or
    /// minimized does not stop the globe, while sleeping screens and the
    /// host's own pause still do.
    func testOnlyWindowVisibilityListensToTheWindow() throws {
        #if os(macOS)
        for visibility in [SnowGlobeVisibility.unchecked, .presentation] {
            let renderer = try renderer()
            let (pacer, view) = pacer(for: renderer)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 64, height: 64), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = view
            // Never shown, so it reports "not visible".
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            XCTAssertTrue(view.isPaused, "Precondition: a window that reports being covered pauses the globe")
            pacer.visibility = visibility
            XCTAssertFalse(view.isPaused, "\(visibility): the window's report still paused the globe")
            NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
            XCTAssertFalse(view.isPaused, "\(visibility): a minimized window paused the globe")
            let workspace = NSWorkspace.shared.notificationCenter
            workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            XCTAssertTrue(view.isPaused, "\(visibility): sleeping screens no longer pause the globe")
            workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            XCTAssertFalse(view.isPaused)
            pacer.hostPaused = true
            XCTAssertTrue(view.isPaused, "\(visibility): the host's own pause no longer works")
            pacer.hostPaused = false
            XCTAssertFalse(view.isPaused)
            XCTAssertEqual(renderer.tracksPresentation, visibility == .presentation,
                           "Frames are asked to report being shown only under presentation visibility")
            pacer.visibility = .window
            XCTAssertTrue(view.isPaused, "Back under window visibility, the minimized window pauses the globe again")
            XCTAssertFalse(renderer.tracksPresentation)
        }
        #endif
    }

    /// Presentation visibility: a globe whose frames are not confirmed on a
    /// screen says so after the allowance and goes on drawing; frames that
    /// are confirmed keep it seen however long, and a confirmed frame makes
    /// an unseen globe seen again at the next check. (The confirmations can
    /// stay away from frames that are shown, so the report must never take
    /// the picture away.)
    func testAGlobeWhoseFramesAreNotConfirmedSaysSoAndDrawsOn() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        var clock: CFTimeInterval = 500
        pacer.now = { clock }
        var reports = 0
        pacer.onUnseenChange = { reports += 1 }
        clock += 60   // the proof is asked for from now, not from when the globe was made
        pacer.visibility = .presentation
        clock += FramePacer.unseenAfter - 0.5
        pacer.checkDisplayProof()
        XCTAssertFalse(pacer.isUnseen, "A globe that has just started was not given time for its first frame to be shown")

        // Frames are being confirmed: seen, however long.
        for _ in 0..<5 {
            clock += 1.5
            renderer.presentation.frameShown(at: clock)
            pacer.checkDisplayProof()
        }
        XCTAssertFalse(pacer.isUnseen)

        // Nothing confirmed for less than the allowance: still seen.
        clock += FramePacer.unseenAfter - 0.1
        pacer.checkDisplayProof()
        XCTAssertFalse(pacer.isUnseen)
        // Past it: unseen, and drawing on.
        clock += 0.2
        pacer.checkDisplayProof()
        XCTAssertTrue(pacer.isUnseen, "Nothing confirmed for longer than the allowance, and the globe did not say so")
        XCTAssertEqual(reports, 1)
        XCTAssertFalse(pacer.isPaused, "An unseen globe stopped drawing")
        XCTAssertFalse(view.isPaused, "An unseen globe stopped drawing")
        for _ in 0..<5 {
            clock += FramePacer.proofInterval
            pacer.checkDisplayProof()
            pacer.refresh()   // whatever else makes the pacer look again
        }
        XCTAssertTrue(pacer.isUnseen)
        XCTAssertFalse(view.isPaused, "An unseen globe stopped drawing")
        now += 0.5
        XCTAssertGreaterThan(try frame(renderer, view: view), 0, "An unseen globe took no steps")

        // A frame is confirmed: seen again at the next check.
        clock += 0.3
        renderer.presentation.frameShown(at: clock)
        XCTAssertTrue(pacer.isUnseen, "Seen again before the next check")
        pacer.checkDisplayProof()
        XCTAssertFalse(pacer.isUnseen, "A confirmed frame left the globe unseen")
        XCTAssertEqual(reports, 2)
        XCTAssertFalse(view.isPaused)
        // And an old confirmation does not keep it seen later.
        clock += FramePacer.unseenAfter + 0.1
        pacer.checkDisplayProof()
        XCTAssertTrue(pacer.isUnseen, "A frame confirmed long ago kept the globe seen")
        XCTAssertFalse(view.isPaused)
    }

    /// A globe stopped outright (by its host, by sleeping screens, by
    /// settled snow) is never unseen, and drawing again gives a fresh
    /// allowance for the first frame to be confirmed.
    func testAStoppedGlobeIsNeverUnseenAndDrawingAgainGivesAFreshAllowance() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        var clock: CFTimeInterval = 500
        pacer.now = { clock }
        pacer.visibility = .presentation
        clock += FramePacer.unseenAfter + 0.1
        pacer.checkDisplayProof()
        XCTAssertTrue(pacer.isUnseen, "Precondition: unseen")

        pacer.hostPaused = true
        XCTAssertFalse(pacer.isUnseen, "A paused globe is still unseen")
        XCTAssertTrue(view.isPaused)
        clock += 60
        pacer.checkDisplayProof()
        XCTAssertFalse(pacer.isUnseen, "A paused globe went unseen")

        pacer.hostPaused = false
        XCTAssertFalse(view.isPaused)
        clock += FramePacer.unseenAfter - 0.5
        pacer.checkDisplayProof()
        XCTAssertFalse(pacer.isUnseen, "Drawing again did not earn a fresh allowance")
        clock += 0.6
        pacer.checkDisplayProof()
        XCTAssertTrue(pacer.isUnseen, "Still unconfirmed after the fresh allowance, and not said")

        #if os(macOS)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertFalse(pacer.isUnseen, "A globe stopped by sleeping screens is still unseen")
        clock += 60
        pacer.checkDisplayProof()
        XCTAssertFalse(pacer.isUnseen)
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #endif

        try settle(renderer, view: view)
        clock += 60
        pacer.checkDisplayProof()
        XCTAssertFalse(pacer.isUnseen, "A resting globe went unseen")
    }

    /// Under window and unchecked visibility the globe is never unseen,
    /// however long nothing is confirmed.
    func testOnlyPresentationVisibilityReportsAnUnseenGlobe() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        var clock: CFTimeInterval = 500
        pacer.now = { clock }
        for visibility in [SnowGlobeVisibility.window, .unchecked] {
            pacer.visibility = visibility
            clock += 60
            pacer.checkDisplayProof()
            XCTAssertFalse(pacer.isUnseen, "\(visibility): a globe was unseen")
            XCTAssertFalse(view.isPaused)
        }
    }

    /// The record counts what it is told: a frame drawn, a frame shown, a
    /// frame not shown, from any thread.
    func testThePresentationRecordCountsItsFrames() {
        let record = PresentationRecord()
        XCTAssertEqual(record.counts, SnowGlobeFrameCounts())
        for _ in 0..<5 { record.frameDrawn() }
        record.frameShown(at: 10)
        record.frameShown(at: 11)
        record.frameNotShown()
        XCTAssertEqual(record.counts, SnowGlobeFrameCounts(drawn: 5, shown: 2, notShown: 1))
        XCTAssertEqual(record.lastShown, 11)
        DispatchQueue.concurrentPerform(iterations: 300) { index in
            switch index % 3 {
            case 0: record.frameDrawn()
            case 1: record.frameShown(at: 5)
            default: record.frameNotShown()
            }
        }
        XCTAssertEqual(record.counts, SnowGlobeFrameCounts(drawn: 105, shown: 102, notShown: 101))
        XCTAssertEqual(record.lastShown, 11, "An earlier report moved the last shown frame back")
    }

    #if os(macOS)
    /// A view gives its record's counts under presentation visibility only,
    /// and none once it is invalidated.
    func testAViewCountsItsFramesOnlyUnderPresentationVisibility() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let view = SnowGlobeNSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        let metal = try XCTUnwrap(view.subviews.first as? PacedMTKView)
        let renderer = try XCTUnwrap(metal.delegate as? ParticleRenderer)
        XCTAssertFalse(renderer.tracksPresentation, "Under window visibility no frame is asked whether it was shown")
        renderer.presentation.frameDrawn()
        renderer.presentation.frameNotShown()
        XCTAssertEqual(view.frameCounts, SnowGlobeFrameCounts(), "A view under window visibility counted frames")
        view.visibility = .unchecked
        XCTAssertEqual(view.frameCounts, SnowGlobeFrameCounts())
        view.visibility = .presentation
        XCTAssertTrue(renderer.tracksPresentation)
        renderer.presentation.frameShown(at: 1)
        XCTAssertEqual(view.frameCounts, SnowGlobeFrameCounts(drawn: 1, shown: 1, notShown: 1))
        view.invalidate()
        XCTAssertEqual(view.frameCounts, SnowGlobeFrameCounts(), "An invalidated view still counted frames")
    }
    #endif

    /// Disconnected snow that has settled stops the drawing; reconnecting, or
    /// speech that arrives without a SwiftUI update, starts it again.
    func testSettledSnowRestsUntilAnInputChanges() throws {
        let renderer = try renderer()
        let meter = SpeechMeter()
        renderer.speechMeter = meter
        // Like the demo: refraction on and a desktop-capture mailbox attached
        // but idle (no frames, opaque background). That draws nothing live, so
        // it must not keep the globe awake.
        renderer.glassBackdrop = GlassBackdrop()
        renderer.targetGlassEffect = 0.45
        let (pacer, view) = pacer(for: renderer)
        try settle(renderer, view: view)
        XCTAssertTrue(view.isPaused)
        let resting = renderer.simulationTime
        for _ in 0..<60 { try frame(renderer, view: view) }
        XCTAssertEqual(renderer.simulationTime, resting, "Time moved while resting")

        // Speech arriving through the mailbox ends the rest.
        meter.store(SIMD2(0.5, 0.2), sessionActive: true)
        XCTAssertTrue(renderer.wakeIfLiveInputArrived(at: now))
        XCTAssertFalse(view.isPaused, "Waking did not reach the view")
        meter.store(.zero, sessionActive: false)

        // Settle again, then reconnect through a SwiftUI-style update.
        try settle(renderer, view: view)
        renderer.targetConnected = true
        pacer.inputsChanged()
        XCTAssertFalse(renderer.isResting)
        XCTAssertFalse(view.isPaused)
        XCTAssertEqual(try frame(renderer, view: view), 1, "The first frame after waking caught up")
    }

    /// Draw until disconnected snow rests (at most 40 simulated seconds).
    private func settle(_ renderer: ParticleRenderer, view: MTKView) throws {
        renderer.targetConnected = false
        var seconds = 0.0
        while !renderer.isResting && seconds < 40 {
            try frame(renderer, view: view)
            seconds += 1.0 / 60
        }
        XCTAssertTrue(renderer.isResting, "Settled snow never came to rest")
    }

    #if os(macOS)
    /// A drag of the floating globe keeps it drawing, however long it lasts:
    /// at rest the window would stop following the mouse. A drag still in
    /// place when the globe pauses leaves nothing pending for the next wake.
    func testADragKeepsTheGlobeAwakeAndAPauseLeavesNothingPending() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 64, height: 64), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        try settle(renderer, view: view)
        pacer.wakeForInteraction()
        XCTAssertFalse(view.isPaused)
        XCTAssertTrue(renderer.beginDragPresentation(in: window, view: view))
        for _ in 0..<(60 * 6) { try frame(renderer, view: view) }   // six seconds of holding still
        XCTAssertFalse(renderer.isResting, "The globe rested in the middle of a drag")
        XCTAssertFalse(view.isPaused, "The globe stopped drawing in the middle of a drag")
        XCTAssertTrue(renderer.isDragPresenting)

        // The mouse moves while the globe is then hidden: the move happens at
        // once and nothing is left for the next wake.
        renderer.dragPresentation?.pendingOrigin = NSPoint(x: 300, y: 200)
        pacer.hostPaused = true
        XCTAssertFalse(renderer.isDragPresenting, "A drag presentation outlived the pause")
        XCTAssertEqual(window.frame.origin, NSPoint(x: 300, y: 200))
        XCTAssertFalse(view.presentsWithTransaction)
    }
    #endif

    /// A rest needs two settled checks that saw the same gravity. When the
    /// down direction changes between them, the bed still lies as the old
    /// gravity left it; resting then would keep the new gravity as the one it
    /// rests under, and nothing would wake it to fall the new way.
    func testANewGravityBetweenTheTwoSettledChecksStartsNoRest() throws {
        let renderer = try renderer()
        let motion = GlobeMotion()
        renderer.motionInput = motion
        renderer.targetConnected = false
        /// One frame of exactly `count` simulation steps.
        func steps(_ count: Int) throws {
            let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            renderer.sampleMotion(at: CACurrentMediaTime())
            XCTAssertEqual(renderer.simulate(elapsed: Double(ParticleRenderer.fixedStep) * Double(count), command: command), count)
            command.commit()
            command.waitUntilCompleted()
            XCTAssertNil(command.error)
        }
        for _ in 0..<1_200 where !renderer.isResting { try steps(4) }
        guard renderer.isResting else { return XCTFail("Settled snow never came to rest") }

        // Awake again on the settled bed: the check at 60 steps passes, and
        // the one at 120 would begin the rest.
        renderer.wake()
        for _ in 0..<119 { try steps(1) }
        XCTAssertFalse(renderer.isResting)
        motion.update(acceleration: .zero, gravity: SIMD3(1, 0, 0))
        try steps(1)

        let stayedAwake = !renderer.isResting
        let pollWoke = renderer.wakeIfLiveInputArrived(at: CACurrentMediaTime())
        XCTAssertTrue(stayedAwake || pollWoke, "A quarter turn of gravity froze the bed the old gravity left")
    }

    /// With motion off the simulation keeps gravity straight down whatever
    /// the sensor reads, so a new reading between the two settled checks
    /// changes nothing the bed lies under, and the rest begins.
    func testWithMotionOffANewGravityReadingBetweenTheSettledChecksStillRests() throws {
        let renderer = try renderer()
        let motion = GlobeMotion()
        renderer.motionInput = motion
        renderer.motionSensitivity = 0
        renderer.targetConnected = false
        /// One frame of exactly `count` simulation steps.
        func steps(_ count: Int) throws {
            let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            renderer.sampleMotion(at: CACurrentMediaTime())
            XCTAssertEqual(renderer.simulate(elapsed: Double(ParticleRenderer.fixedStep) * Double(count), command: command), count)
            command.commit()
            command.waitUntilCompleted()
            XCTAssertNil(command.error)
        }
        for _ in 0..<1_200 where !renderer.isResting { try steps(4) }
        guard renderer.isResting else { return XCTFail("Settled snow never came to rest") }

        // Awake again on the settled bed: the check at 60 steps passes, and
        // the one at 120 begins the rest.
        renderer.wake()
        for _ in 0..<119 { try steps(1) }
        XCTAssertFalse(renderer.isResting)
        motion.update(acceleration: .zero, gravity: SIMD3(1, 0, 0))
        try steps(1)

        XCTAssertEqual(renderer.gravityDirection, SIMD3(0, -1, 0))
        XCTAssertTrue(renderer.isResting, "A gravity reading the simulation ignores kept the bed from resting")
    }

    /// A context item arriving while the snow rests ends the rest.
    func testAContextItemEndsARest() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        try settle(renderer, view: view)
        renderer.targetContextItems = [SnowGlobeContextItem(id: "new-file")]
        pacer.inputsChanged()
        XCTAssertFalse(renderer.isResting, "A context item did not end the rest")
        XCTAssertFalse(view.isPaused)
    }

    /// A ring, or a particle that sends out its ripple, keeps the globe
    /// drawing as every context particle does: it ends a rest, and the globe
    /// does not rest again while it is there, though the snow beneath it has
    /// settled and a rest needs only two settled checks a second apart.
    func testARingOrARippleKeepsTheGlobeAwake() throws {
        for item in [SnowGlobeContextItem(id: "ring", form: .ring),
                     SnowGlobeContextItem(id: "ripple", emphasis: .attentionWithRipple)] {
            let renderer = try renderer()
            let (pacer, view) = pacer(for: renderer)
            try settle(renderer, view: view)
            renderer.targetContextItems = [item]
            pacer.inputsChanged()
            for _ in 0..<(60 * 5) { try frame(renderer, view: view) }
            XCTAssertFalse(renderer.isResting, "The globe rested with \(item.id) shown")
            XCTAssertFalse(view.isPaused)
        }
    }

    /// A flurry arriving while the snow rests ends the rest.
    func testAFlurryEndsARest() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        try settle(renderer, view: view)
        renderer.targetFlurries = [SnowGlobeFlurry(id: "something-happened", hue: 0.42)]
        pacer.inputsChanged()
        XCTAssertFalse(renderer.isResting, "A flurry did not end the rest")
        XCTAssertFalse(view.isPaused)
    }

    /// An accent arriving while the snow rests ends the rest.
    func testAnAccentEndsARest() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        try settle(renderer, view: view)
        renderer.targetAccent = SnowGlobeAccent(hue: 0.76, share: 0.5)
        pacer.inputsChanged()
        XCTAssertFalse(renderer.isResting, "An accent did not end the rest")
        XCTAssertFalse(view.isPaused)
    }

    /// Settled snow with a flurry running draws on until the flurry is over,
    /// then rests.
    func testSettledSnowRestsOnlyOnceItsFlurryIsOver() throws {
        let renderer = try renderer()
        let (_, view) = pacer(for: renderer)
        try settle(renderer, view: view)
        renderer.targetFlurries = [SnowGlobeFlurry(id: "something-happened", hue: 0.42)]
        let begun = renderer.simulationTime
        renderer.wake()
        var seconds = 0.0
        while !renderer.isResting && seconds < 10 {
            try frame(renderer, view: view)
            seconds += 1.0 / 60
        }
        XCTAssertTrue(renderer.isResting, "The snow never came to rest after the flurry")
        XCTAssertGreaterThanOrEqual(renderer.simulationTime - begun, SnowGlobeFlurry.duration,
                                    "The snow rested while its flurry was running")
    }

    /// A new saturation of the snow's colors ends a rest, so the snow shows it.
    func testASnowSaturationChangeEndsARest() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        try settle(renderer, view: view)
        renderer.targetSnowSaturation = 0.33
        pacer.inputsChanged()
        XCTAssertFalse(renderer.isResting, "A new snow saturation did not end the rest")
        XCTAssertFalse(view.isPaused)
    }

    #if os(macOS)
    /// Moving the window stirs resting snow as it does awake snow,
    /// when window motion is on; without it a move changes nothing.
    func testMovingTheWindowWakesRestingSnow() throws {
        let renderer = try renderer()
        renderer.motionInput = GlobeMotion()
        let (pacer, view) = pacer(for: renderer)
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 64, height: 64), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        try settle(renderer, view: view)
        let other = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: other)
        XCTAssertTrue(renderer.isResting, "Another window's move woke the globe")
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
        XCTAssertFalse(renderer.isResting)
        XCTAssertFalse(view.isPaused)

        renderer.motionSensitivity = 0
        try settle(renderer, view: view)
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
        XCTAssertTrue(renderer.isResting, "With motion off, a move has nothing to stir")
    }

    /// The backdrop learns whether its globe draws, so desktop capture stops
    /// while the globe is paused or resting; a live image in the mailbox does
    /// not keep the globe awake.
    func testBackdropDemandFollowsDrawingAndALiveImageAllowsRest() throws {
        let renderer = try renderer()
        let backdrop = GlassBackdrop()
        var changes = 0
        backdrop.onDemandChange = { changes += 1 }
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &pixels)
        backdrop.store(try XCTUnwrap(pixels))
        renderer.glassBackdrop = backdrop
        renderer.transparentBackground = true
        renderer.targetGlassEffect = 0.45
        let (pacer, view) = pacer(for: renderer)
        pacer.inputsChanged()
        XCTAssertTrue(backdrop.isDrawn)
        pacer.hostPaused = true
        XCTAssertFalse(backdrop.isDrawn, "A paused globe still asked for desktop frames")
        pacer.hostPaused = false
        XCTAssertTrue(backdrop.isDrawn)
        try settle(renderer, view: view)   // asserts that it rests with a live image
        XCTAssertFalse(backdrop.isDrawn, "A resting globe still asked for desktop frames")
        XCTAssertNotNil(backdrop.snapshot(), "The last image is kept while resting")
        renderer.wake()
        XCTAssertTrue(backdrop.isDrawn)
        XCTAssertEqual(changes, 4)
        pacer.detach()
        XCTAssertTrue(backdrop.isDrawn, "With no globe attached the producer cannot tell, so it keeps going")
    }
    #endif

    /// A new drawable size ends a rest, and the view draws again: the pacer
    /// hears of the wake, or the globe would stay frozen.
    func testASizeChangeEndsARestAndTheViewDraws() throws {
        let renderer = try renderer()
        let (pacer, view) = pacer(for: renderer)
        try settle(renderer, view: view)
        XCTAssertTrue(view.isPaused)
        renderer.mtkView(view, drawableSizeWillChange: CGSize(width: 128, height: 128))
        XCTAssertFalse(renderer.isResting)
        XCTAssertFalse(pacer.isPaused, "The renderer woke but the pacer still thinks it rests")
        XCTAssertFalse(view.isPaused, "The renderer woke but the view stayed paused")
        XCTAssertEqual(try frame(renderer, view: view), 1)
    }
}
