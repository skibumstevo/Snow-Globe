import XCTest
import AVFoundation
import Metal
@testable import SnowGlobe

@MainActor
final class SnowGlobeTests: XCTestCase {
    func testShippedDefaultsAndInputBoundary() {
        let value = SnowGlobeConfiguration.default
        XCTAssertEqual(value.particleCount, 10_000)
        XCTAssertEqual(value.particleSize, 1.75)
        XCTAssertEqual(value.idleSpeed, 4)
        XCTAssertEqual(value.trailLength, 0.30)
        XCTAssertEqual(value.speakingTrailLength, 0.50)
        XCTAssertEqual(value.shape, .ring)
        XCTAssertEqual(value.speechMode, .live)
        XCTAssertEqual(value.speechExpression, 1)
        XCTAssertEqual(value.flashFactor, 3)
        XCTAssertEqual(value.appearance, .dark)
        XCTAssertFalse(value.transparentBackground)
        XCTAssertEqual(value.glassEffect,0.45)
        XCTAssertEqual(value.opacity,1)
        XCTAssertEqual(value.motionSensitivity,1)
        XCTAssertEqual(value.snowSaturation,1)
        var invalid = value
        invalid.particleCount = Int.max
        invalid.particleSize = .nan
        invalid.idleSpeed = -.infinity
        invalid.trailLength = -1
        invalid.speakingTrailLength = 10
        invalid.flashFactor = .infinity
        invalid.speechExpression = 3
        invalid.glassEffect = .nan
        invalid.opacity = 2
        invalid.motionSensitivity = .infinity
        invalid.snowSaturation = .nan
        let safe = invalid.normalized
        XCTAssertEqual(safe.particleCount, 33_600)
        XCTAssertEqual(safe.particleSize, value.particleSize)
        XCTAssertEqual(safe.idleSpeed, value.idleSpeed)
        XCTAssertEqual(safe.trailLength, 0)
        XCTAssertEqual(safe.speakingTrailLength, 1)
        XCTAssertEqual(safe.flashFactor, value.flashFactor)
        XCTAssertEqual(safe.speechExpression, 2)
        XCTAssertEqual(safe.glassEffect,value.glassEffect)
        XCTAssertEqual(safe.opacity,1)
        XCTAssertEqual(safe.motionSensitivity,1)
        XCTAssertEqual(safe.snowSaturation,1)
        invalid.motionSensitivity = -1
        XCTAssertEqual(invalid.normalized.motionSensitivity,0)
        invalid.snowSaturation = -1
        XCTAssertEqual(invalid.normalized.snowSaturation,0)
        invalid.snowSaturation = 2
        XCTAssertEqual(invalid.normalized.snowSaturation,1)
        invalid.particleCount = Int.min
        XCTAssertEqual(invalid.normalized.particleCount, 10)
    }

    func testSpeechMailboxSessionAndUntrustedSamples() {
        let meter = SpeechMeter()
        XCTAssertFalse(meter.snapshot().sessionActive)
        meter.store(SIMD2(.nan, 2), waveform: Array(repeating: SIMD2(-2, .infinity), count: 512), sessionActive: true)
        let clipped = meter.snapshot()
        XCTAssertEqual(clipped.level, SIMD2(0, 1))
        XCTAssertTrue(clipped.waveform.allSatisfy { $0 == SIMD2(-1, 0) })
        meter.store(.zero)
        XCTAssertTrue(meter.snapshot().sessionActive, "Quiet sentence gaps must keep the session active")
        meter.store(.zero, waveform: [SIMD2(-1, 1)], sessionActive: false)
        XCTAssertFalse(meter.snapshot().sessionActive)
        XCTAssertEqual(meter.snapshot().waveform.count, 512)
        XCTAssertTrue(meter.snapshot().waveform.allSatisfy { $0 == .zero })
    }

    func testAudioEnvelopeAndNonFiniteTimes() throws {
        let envelope = try SpeechEnvelope(url: fixtureURL)
        XCTAssertEqual(envelope.sample(at: .nan), .zero)
        XCTAssertEqual(envelope.sample(at: .infinity), .zero)
        XCTAssertTrue(envelope.waveform(at: .infinity).allSatisfy { $0 == .zero })
        XCTAssertTrue(envelope.waveform(at: envelope.duration + 1).allSatisfy { $0 == .zero })
        XCTAssertGreaterThan(envelope.duration, 1)
    }

    func testSpeechEnvelopeLimitsHoldForAnyLength() throws {
        func refusal(_ length: Int64, _ sampleRate: Double, _ channels: AVAudioChannelCount) -> String? {
            do {
                _ = try SpeechEnvelope.frameCapacity(length: length, sampleRate: sampleRate, channelCount: channels)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        // Within the limits: the fixture, five minutes of 48 kHz stereo, exactly the largest size.
        let largest = Int64(SpeechEnvelope.maximumDecodedBytes/MemoryLayout<Float>.size)
        XCTAssertEqual(try SpeechEnvelope.frameCapacity(length: 245_128, sampleRate: 22_050, channelCount: 1), 245_128)
        XCTAssertEqual(try SpeechEnvelope.frameCapacity(length: 14_400_000, sampleRate: 48_000, channelCount: 2), 14_400_000)
        XCTAssertEqual(try SpeechEnvelope.frameCapacity(length: largest, sampleRate: 192_000, channelCount: 1),
                       AVAudioFrameCount(largest))
        // Longer than the limit, including lengths beyond 32 bits and at the 64-bit limit.
        for (length, rate) in [(14_400_001, 48_000), (Int64(UInt32.max)+1, 44_100), (.max, 48_000),
                               (.max, 10_000_000), (1, .leastNonzeroMagnitude)] as [(Int64, Double)] {
            XCTAssertEqual(refusal(length, rate, 2)?.contains("SpeechEnvelope.maximumDuration"), true, "\(length) at \(rate) Hz")
        }
        // Larger than the limit once decoded, including a product beyond 64 bits.
        for (length, channels) in [(largest+1, 1), (14_400_000, 4), (3_000_000_000, .max)] as [(Int64, AVAudioChannelCount)] {
            XCTAssertEqual(refusal(length, 10_000_000, channels)?.contains("SpeechEnvelope.maximumDecodedBytes"), true,
                           "\(length) frames of \(channels) channels")
        }
        for length in [0, -1, .min] as [Int64] {
            XCTAssertEqual(refusal(length, 48_000, 2), "The audio clip is empty.")
        }
        for rate in [0, -48_000, .nan, .infinity, -.infinity, 1e300, .greatestFiniteMagnitude] as [Double] {
            XCTAssertEqual(refusal(48_000, rate, 2), "The speech audio format could not be analyzed.", "\(rate) Hz")
        }
        XCTAssertEqual(refusal(48_000, 48_000, 0), "The speech audio format could not be analyzed.")
    }

    func testSpeechEnvelopeRefusesFileLongerThanTheLimit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeLongSpeech-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 8_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 8])
            let second = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_000))
            second.frameLength = 8_000
            try XCTUnwrap(second.floatChannelData)[0].update(repeating: 0, count: 8_000)
            for _ in 0...Int(SpeechEnvelope.maximumDuration) { try file.write(from: second) }
        }
        XCTAssertThrowsError(try SpeechEnvelope(url: url)) { error in
            XCTAssertTrue(error.localizedDescription.contains("SpeechEnvelope.maximumDuration"), error.localizedDescription)
        }
    }

    #if os(macOS)
    func testGlassRefraction() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let output = ProcessInfo.processInfo.environment["SNOW_GLOBE_GLASS_OUTPUT"] ??
            FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeGlass-\(UUID().uuidString)").path
        print("Glass refraction previews: \(output)")
        try RenderValidation.checkGlass(in: URL(fileURLWithPath: output))
    }

    func testTransparentGlobeCompositing() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeAlpha-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try RenderValidation.checkTransparency(in: directory)
    }

    func testGlassTransparencyPreservesParticles() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeGlassOpacity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try RenderValidation.checkGlassOpacity(in: directory)
    }

    func testContextParticleBreakup() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let output = ProcessInfo.processInfo.environment["SNOW_GLOBE_CONTEXT_OUTPUT"] ??
            FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeContext-\(UUID().uuidString)").path
        print("Context particle previews: \(output)")
        try RenderValidation.checkContextParticles(in: URL(fileURLWithPath: output))
    }

    func testContextParticleColorsAndBead() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let output = ProcessInfo.processInfo.environment["SNOW_GLOBE_CONTEXT_OUTPUT"] ??
            FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeContextColors-\(UUID().uuidString)").path
        print("Context color previews: \(output)")
        try RenderValidation.checkContextColors(in: URL(fileURLWithPath: output))
    }

    func testSnowSaturation() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeSaturation-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try RenderValidation.checkSnowSaturation(in: directory)
    }

    func testUncoloredSnowIsTheSnowsWhite() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeWhiteSnow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try RenderValidation.checkWhiteSnow(in: directory)
    }

    func testFlurriesColorPartOfTheSnowForAWhile() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeFlurries-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try RenderValidation.checkFlurries(in: directory)
    }

    func testAFlurrysWideRippleLeavesOnceFromItsPlace() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeWideRipples-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try RenderValidation.checkWideRipples(in: directory)
    }

    func testFollowersTrailAParticleOfAnyFormAndGoWithIt() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeFollowers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try RenderValidation.checkFollowers(in: directory)
    }

    func testAnAccentColorsPartOfTheCrossingRings() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeAccent-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try RenderValidation.checkAccent(in: directory)
    }

    /// A new globe draws its first frame with the configured saturation of the
    /// snow's colors; a new value afterwards is eased into, not jumped to.
    func testTheSnowSaturationStartsAsConfiguredAndEases() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the renderer") }
        let configuration = SnowGlobeConfiguration(snowSaturation: 0.33).normalized
        let globe = MetalGlobe(activity: 0, isConnected: true, configuration: configuration, dark: true,
                               speechMeter: nil, glassBackdrop: nil, motion: nil, contextItems: [],
                               flurries: [], accent: nil, isPaused: true, visibility: .unchecked) { XCTFail("\($0)") }
        let coordinator = MetalGlobe.Coordinator()
        let view = globe.makeView(coordinator: coordinator)
        defer { MetalGlobe.dismantle(view, coordinator: coordinator) }
        let renderer = try XCTUnwrap(coordinator.renderer)
        XCTAssertEqual(renderer.snowSaturation, 0.33)
        XCTAssertEqual(renderer.uniforms(size: CGSize(width: 100, height: 100)).optics.w, 0.33, "The first frame took another saturation")

        renderer.targetSnowSaturation = 1
        var values = [renderer.snowSaturation]
        let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        for _ in 0..<120 {
            renderer.step(command: command)
            values.append(renderer.snowSaturation)
        }
        command.commit()
        command.waitUntilCompleted()
        let steps = zip(values, values.dropFirst()).map { $1-$0 }
        XCTAssertTrue(steps.allSatisfy { $0 > 0 && $0 < 0.03 }, "Not a steady ease: \(steps.max()!) in one step")
        XCTAssertEqual(values.last!, 1, accuracy: 0.02, "After a second")
    }

    /// reset() restarts the CPU side of the context particles with the clocks:
    /// a breakup in progress is dropped (its times referred to the old clock)
    /// and the host's pending items come back fresh.
    func testResetRestartsTheContextParticles() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the renderer reset check") }
        let renderer = try ParticleRenderer()
        renderer.startClocks(simulationTime: 5_000, flowTime: 5_000, speechTime: 5_000)
        renderer.targetContextItems = [SnowGlobeContextItem(id: "a"), SnowGlobeContextItem(id: "b")]
        renderer.targetContextItems = [SnowGlobeContextItem(id: "a", state: .committed), SnowGlobeContextItem(id: "b")]
        XCTAssertTrue(renderer.contexts.entries.contains { if case .merging = $0.phase { return true } else { return false } })
        XCTAssertTrue(renderer.contexts.fragmentsActive(at: renderer.simulationTime))
        try renderer.reset()
        XCTAssertEqual(renderer.contexts.entries.map(\.id), ["b"], "Only the pending item should remain")
        XCTAssertEqual(renderer.contexts.entries.first?.phase, .holding)
        XCTAssertFalse(renderer.contexts.fragmentsActive(at: renderer.simulationTime), "A breakup survived the reset")
        XCTAssertTrue(renderer.contexts.isVisible)
    }

    /// A Float clock stops advancing once it reaches 262,144 s (about 58 hours)
    /// and runs at the wrong rate for hours before that. Start late and check
    /// that one second of steps still adds one second.
    func testClocksKeepTimeAfterManyHours() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the renderer clock check") }
        let renderer = try ParticleRenderer()
        // 300,000 s is about 83 hours.
        renderer.startClocks(simulationTime: 300_000, flowTime: 290_000, speechTime: 300_000)
        let rate: Float = 0.75
        for _ in 0..<15 {
            let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            for _ in 0..<8 { renderer.step(command: command, clockRate: rate) }
            command.commit()
            command.waitUntilCompleted()
            XCTAssertNil(command.error)
        }
        // At this size each Double addition may round by half a unit in the last
        // place, so 120 steps can be off by up to 120 such units: about 7e-9 s.
        // A stopped Float clock is off by the whole second.
        let tolerance = 120 * (300_000.0).ulp
        XCTAssertEqual(renderer.simulationTime - 300_000, 1.0, accuracy: tolerance, "120 steps must add one second")
        XCTAssertEqual(renderer.flowTime - 290_000, Double(rate), accuracy: tolerance, "Flow time must advance at its rate")
    }

    func testProductionMetalRegression() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let directory = ProcessInfo.processInfo.environment["SNOW_GLOBE_VALIDATION_OUTPUT"] ??
            FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeValidation-\(UUID().uuidString)").path
        print("Snow Globe render artifacts: \(directory)")
        try RenderValidation.run(directory: directory, speechAudioURL: fixtureURL)
    }
    #endif

    private var fixtureURL: URL {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: Self.self)
        #endif
        return bundle.url(forResource: "SpeechFixture", withExtension: "aiff", subdirectory: "Fixtures")!
    }
}
