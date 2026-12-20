import XCTest
import Metal
import Accelerate
import simd
@testable import SnowGlobe

/// The shader receives every clock modulo ShaderClock.period and makes every
/// time-driven term exactly periodic over it (Particles.metal: clockDrift,
/// clockAngle, clockDelta). These tests check that the wrap is invisible, that
/// a globe running for a month looks like one that just started, and that the
/// helpers' random values stay well spread.
@MainActor
final class ShaderClockTests: XCTestCase {
    private let period = ShaderClock.period
    private let thirtyDays: Double = 30 * 86_400
    /// Real long-running clock readings, kept off period boundaries: 30 days
    /// plus 1,000.25 s, and three periods plus 2,500.5 s.
    private var longRunReadings: [Double] { [thirtyDays + 1_000.25, 3 * period + 2_500.5] }
    private let count = 33_600

    // MARK: CPU side

    func testGpuTimeWrapsIntoThePeriod() {
        XCTAssertEqual(ShaderClock.gpuTime(0), 0)
        XCTAssertEqual(ShaderClock.gpuTime(1.5), 1.5)
        XCTAssertEqual(ShaderClock.gpuTime(period + 1.5), 1.5)
        XCTAssertEqual(ShaderClock.gpuTime(thirtyDays), Float(thirtyDays - 316 * period))   // 3,328 s
        // A Double just below the period rounds to the period as a Float; that is zero.
        XCTAssertEqual(ShaderClock.gpuTime(period - 1e-9), 0)
        for seconds in stride(from: 0.0, to: 40 * period, by: 977.3) {
            let value = ShaderClock.gpuTime(seconds)
            XCTAssertTrue(value >= 0 && value < Float(period), "\(seconds) s became \(value)")
        }
    }

    // MARK: The helpers on the GPU

    /// clockProbe, one value per particle.
    private struct Probe {
        let kernel: TestKernel
        let buffer: MTLBuffer
        let count: Int
        func values(time: Float, mode: Float, rate: Float = 0, offsetPerID: Float = 0) throws -> [Float] {
            var params = SIMD4<Float>(time, rate, mode, offsetPerID)
            try kernel.run(threads: count) { encoder in
                encoder.setBuffer(buffer, offset: 0, index: 0)
                encoder.setBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            }
            return TestKernel.floats(buffer, count: count)
        }
    }

    private func probe() throws -> Probe {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the shader clock checks") }
        let kernel = try TestKernel("clockProbe")
        return Probe(kernel: kernel, buffer: try kernel.output(count: count), count: count)
    }

    /// clockDrift's values keep the same spread in a minute after the clocks
    /// have run for a real 30 days (plus 1,000.25 s) and after three periods
    /// (plus 2,500.5 s) as in the first minute: the hash inputs of neighboring
    /// cells stay distinct and the wrapped clock still moves the noise. The
    /// CPU clocks really read those times; the GPU receives them reduced by
    /// ShaderClock.gpuTime, as in production.
    ///
    /// Each window pools 64 readings one second apart for all 33,600
    /// particles. One instant alone is not a fair sample: hash() returns values
    /// on a grid of about 1/256, so per-particle seeds take a few hundred
    /// levels and move in groups. The windows are compared by the largest gap
    /// between their cumulative distributions (Kolmogorov-Smirnov distance),
    /// against a control pair of windows that are both in the first period.
    func testHelperDistributionAtStartAndAfterThirtyDays() throws {
        let probe = try probe()
        func window(from start: Double, mode: Float) throws -> [Float] {
            var pooled: [Float] = []
            pooled.reserveCapacity(64 * count)
            for second in 0..<64 {
                let values = try probe.values(time: ShaderClock.gpuTime(start + Double(second)), mode: mode)
                XCTAssertTrue(vDSP.sum(values).isFinite && vDSP.minimum(values) >= -1 && vDSP.maximum(values) <= 1,
                              "value outside [-1, 1] at \(start + Double(second)) s")
                pooled += values
            }
            vDSP.sort(&pooled, sortOrder: .ascending)
            return pooled
        }
        // Both distributions are compared after every value, with all copies of
        // a value taken at once on both sides: equal lists are 0 apart.
        func distance(_ a: [Float], _ b: [Float]) -> Double {
            var i = 0, j = 0, largest = 0.0
            while i < a.count && j < b.count {
                let value = min(a[i], b[j])
                while i < a.count && a[i] == value { i += 1 }
                while j < b.count && b[j] == value { j += 1 }
                largest = max(largest, abs(Double(i) / Double(a.count) - Double(j) / Double(b.count)))
            }
            return largest
        }
        for (name, mode) in [("shimmer", Float(0)), ("fragment twinkle", 1), ("speech jitter", 2)] {
            let first = try window(from: 0, mode: mode)
            let control = try window(from: 2000, mode: mode)
            let controlGap = distance(first, control)
            for reading in longRunReadings {
                let later = try window(from: reading, mode: mode)
                let gap = distance(first, later)
                // Bins of 1/10,000 that hold a value; `later` is sorted, so each new bin is one more.
                var distinct = 0, bin = Int.min
                for value in later where Int(((value + 1) * 10_000).rounded(.down)) != bin {
                    bin = Int(((value + 1) * 10_000).rounded(.down))
                    distinct += 1
                }
                XCTAssertLessThanOrEqual(gap, max(0.03, 2 * controlGap), "\(name): the spread at \(reading) s differs from the first minute")
                XCTAssertGreaterThan(distinct, 10_000, "\(name): values bunch at \(reading) s")
            }
        }
    }

    /// Every helper is continuous across the wrap: the change over 4 ms that
    /// straddles it is no larger than over 4 ms anywhere else.
    func testHelpersAreContinuousAcrossTheWrap() throws {
        let probe = try probe()
        let p = Float(period), h: Float = 0.002
        // The fixed rates of every clockDrift and clockAngle call site.
        let rates: [Float] = [0.09, 0.11, 0.12, 0.13, 0.14, 0.15, 0.16, 0.17, 0.18, 0.19, 0.21, 0.22, 0.23,
                              0.24, 0.28, 0.43, 0.48, 0.65, 0.8, 0.9, 1.65, 9, 14]
        var cases: [(String, Float, Float, Float)] = [("shimmer", 0, 0, 0), ("fragment twinkle", 1, 0, 0), ("speech jitter", 2, 0, 0)]
        cases += rates.map { ("drift at rate \($0)", 4, $0, 0.37) }
        cases += [0.13, 0.16, -0.21].map { ("angle at rate \($0)", 3, $0, 0) }
        for (name, mode, rate, offset) in cases {
            let before = try probe.values(time: p - h, mode: mode, rate: rate, offsetPerID: offset)
            let after = try probe.values(time: h, mode: mode, rate: rate, offsetPerID: offset)
            let controlA = try probe.values(time: 1000 - h, mode: mode, rate: rate, offsetPerID: offset)
            let controlB = try probe.values(time: 1000 + h, mode: mode, rate: rate, offsetPerID: offset)
            let wrapChange = zip(before, after).map { abs($0 - $1) }.max()!
            let controlChange = zip(controlA, controlB).map { abs($0 - $1) }.max()!
            // Without the periodic helpers a wrap jumps to unrelated noise
            // values (changes up to 2). Allow float rounding at the period's end.
            XCTAssertLessThanOrEqual(wrapChange, controlChange * 1.5 + 1e-3,
                                     "\(name): change \(wrapChange) across the wrap, \(controlChange) elsewhere")
        }
    }

    /// The pressure and return-plume noise, whose offsets come from a particle's
    /// position, stay continuous in space at every moment, including the last
    /// cell of the period, where clockDrift's "whole part after the wrap" form
    /// jumps wherever the offset crosses a whole number. Sampled along a line
    /// through the globe (offset steps of about 1e-4, crossing two or three
    /// whole numbers) with the integrator's own functions.
    func testPositionNoiseIsContinuousInSpaceAtTheEndOfThePeriod() throws {
        let probe = try probe()
        let spacing = Float(1.8) / Float(count)
        func largestNeighborChange(_ time: Float, mode: Float, ring: Float) throws -> Float {
            let values = try probe.values(time: time, mode: mode, rate: ring, offsetPerID: spacing)
            return zip(values.dropFirst(), values).map { abs($0 - $1) }.max()!
        }
        let p = Float(period)
        for (name, mode) in [("pressure", Float(5)), ("return plume", 6)] {
            for ring: Float in [0, 2, 4] {
                let control = max(try largestNeighborChange(1000, mode: mode, ring: ring),
                                  try largestNeighborChange(4000, mode: mode, ring: ring))
                // The last cell lasts 1/rate: 4.5 s at 0.22, 4.3 s at 0.23.
                for time in [p - 0.5, p - 1.5, p - 2.5, p - 3.5, p - 4.2] {
                    let change = try largestNeighborChange(time, mode: mode, ring: ring)
                    XCTAssertLessThanOrEqual(change, control * 1.5 + 1e-3,
                                             "\(name), ring \(ring), \(p - time) s before the wrap: neighboring positions differ by \(change), at most \(control) elsewhere")
                }
            }
        }
    }

    // MARK: The renderer

    private func step(_ renderer: ParticleRenderer, seconds: Double) throws {
        try TestGPU.advance(renderer, steps: Int((seconds * 120).rounded()))
    }

    /// Run `seconds` of steps and draw a 400 x 400 frame after each one, as a
    /// screen drawing at 120 Hz would. The steps and frames go to the GPU
    /// twenty at a time. `each` receives every frame's luminance and, if
    /// `positions` is set, every particle's position after that step.
    private func record(_ renderer: ParticleRenderer, seconds: Double, sparkle: Float? = nil, positions: Bool = false,
                        each: ([Float], [SIMD4<Float>]) throws -> Void) throws {
        let batch = 20
        let textures = try (0..<batch).map { _ in try TestGPU.texture(renderer, side: 400) }
        let copies = try (0..<(positions ? batch : 0)).map { _ in
            try XCTUnwrap(renderer.device.makeBuffer(length: renderer.particles.length, options: .storageModeShared))
        }
        var left = Int((seconds * 120).rounded())
        while left > 0 {
            let count = min(batch, left)
            let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            for k in 0..<count {
                renderer.step(command: command)
                renderer.render(command: command, texture: textures[k], scale: 1, edr: 1, sparkleOverride: sparkle)
                if positions {
                    let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
                    blit.copy(from: renderer.particles, sourceOffset: 0, to: copies[k], destinationOffset: 0,
                              size: renderer.particles.length)
                    blit.endEncoding()
                }
            }
            command.commit()
            command.waitUntilCompleted()
            XCTAssertNil(command.error)
            for k in 0..<count {
                try each(luminance(TestGPU.pixels(of: textures[k])), positions ? Self.positions(in: copies[k]) : [])
            }
            left -= count
        }
    }

    private static func positions(in buffer: MTLBuffer) -> [SIMD4<Float>] {
        let data = buffer.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
        return (0..<ParticleRenderer.particleCount).map { data[$0].position }
    }

    /// Luminance of every pixel of a rendered frame.
    private func frame(_ renderer: ParticleRenderer, size: Int = 192, sparkle: Float? = nil) throws -> [Float] {
        luminance(try TestGPU.frame(renderer, side: size, scale: 1, sparkle: sparkle))
    }

    private func luminance(_ rgba: [Float]) -> [Float] {
        let pixels = rgba.count / 4
        var result = [Float](repeating: 0, count: pixels)
        rgba.withUnsafeBufferPointer { source in
            result.withUnsafeMutableBufferPointer { target in
                let out = target.baseAddress!, n = vDSP_Length(pixels)
                var red: Float = 0.2126, green: Float = 0.7152, blue: Float = 0.0722
                vDSP_vsmul(source.baseAddress!, 4, &red, out, 1, n)
                vDSP_vsma(source.baseAddress! + 1, 4, &green, out, 1, out, 1, n)
                vDSP_vsma(source.baseAddress! + 2, 4, &blue, out, 1, out, 1, n)
            }
        }
        return result
    }

    /// How much each pixel's luminance changed from one frame to the next,
    /// sorted from least to most.
    private func sortedChanges(from previous: [Float], to image: [Float]) -> [Float] {
        var changes = vDSP.absolute(vDSP.subtract(image, previous))
        vDSP.sort(&changes, sortOrder: .ascending)
        return changes
    }

    /// The share of sorted values above `limit`.
    private func share(of sorted: [Float], above limit: Float) -> Float {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] > limit { high = middle } else { low = middle + 1 }
        }
        return Float(sorted.count - low) / Float(sorted.count)
    }

    /// A step's "spike": its value over the median of the steps 3 to 12 before
    /// and after it. Natural ups and downs stay close to 1. Steps before 42
    /// are skipped: the run is still settling from the clock jump that starts it.
    private func spikes(_ values: [Float]) -> [Int: Float] {
        var result: [Int: Float] = [:]
        for k in 42..<(values.count - 12) {
            let around = (Array(values[(k - 12)...(k - 3)]) + Array(values[(k + 3)...(k + 12)])).sorted()
            result[k] = values[k] / max(around[around.count / 2], .leastNormalMagnitude)
        }
        return result
    }

    /// Rendered brightness stays seamless across a wrap while glints are
    /// visible (full sparkle) and a file's fragments are still glowing, which
    /// the idle test below cannot see. Runs at the first wrap and at a real
    /// wrap 30 days in (317 periods, about 30.05 days). The file is committed 3 s
    /// before the wrap; its breakup (1 to 1.5 s) is over before recording
    /// starts 1 s before the wrap, and the fragments glow for 6 s after release.
    func testRenderedBrightnessIsSeamlessWithGlintsAndFragments() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the renderer clock check") }
        let measures = ["mean frame brightness change", "share of pixels changing by more than 0.05",
                        "99.9th-percentile pixel brightness change"]
        for reading in [period, 317 * period] {
            let renderer = try ParticleRenderer()
            try step(renderer, seconds: 1)
            let rate = Double(renderer.motionRate)
            renderer.startClocks(simulationTime: reading - 5, flowTime: reading - 5 * rate, speechTime: reading - 5)
            renderer.targetContextItems = [SnowGlobeContextItem(id: "a")]
            try step(renderer, seconds: 2)
            renderer.targetContextItems = [SnowGlobeContextItem(id: "a", state: .committed)]
            try step(renderer, seconds: 2)
            var previousFrame = try frame(renderer, size: 400, sparkle: 1)
            var series: [String: [Float]] = [:]
            try record(renderer, seconds: 2.5, sparkle: 1) { image, _ in
                let changes = sortedChanges(from: previousFrame, to: image)
                series[measures[0], default: []].append(vDSP.mean(changes))
                series[measures[1], default: []].append(share(of: changes, above: 0.05))
                series[measures[2], default: []].append(changes[changes.count * 999 / 1000])
                previousFrame = image
            }
            for measure in measures {
                let ratios = spikes(series[measure]!)
                let atWrap = ratios.filter { (115..<125).contains($0.key) }.map(\.value).max()!
                let elsewhere = ratios.filter { !(115..<125).contains($0.key) }.map(\.value).max()!
                XCTAssertLessThanOrEqual(atWrap, max(1.08, elsewhere), "\(measure) jumped at the wrap at \(reading) s")
            }
        }
    }

    /// Crossing the wrap is seamless.
    ///
    /// Each run idles (where a jump is easiest to see), jumps its clocks to
    /// 1.5 s before a reading, settles for 0.5 s, then records 2.5 s (300
    /// steps). In the wrap run the simulation, speech and flow clocks all wrap
    /// about 1 s into the recording (step 120); the control run reads half a
    /// period instead. Per step: the largest particle displacement and the mean
    /// change in brightness of a 400 x 400 frame, the largest change of a
    /// particle's step from the step before (a
    /// jump in the forces shows at once), and the share of pixels whose
    /// brightness changes by more than 0.05 (a jump in shimmer, glints or
    /// twinkle).
    ///
    /// Two runs differ in their typical level by up to about 20%, so each step
    /// is compared with its own neighbors: its "spike" is its value over the
    /// median of the steps 3 to 12 before and after it. Natural spikes reach
    /// about 1.06. With the clocks wrapped on the CPU but the shader left
    /// without its periodic helpers, the wrap step spiked to 1.17 (brightness),
    /// 1.59 (step change) and 1.20 (pixel share); displacement alone does not
    /// show a jump (forces act through inertia), but it is still checked.
    func testCrossingTheWrapIsSeamless() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the renderer clock check") }
        let measures = ["largest step displacement", "mean frame brightness change",
                        "largest change of a particle's step", "share of pixels changing by more than 0.05"]
        func run(clocksAt reading: Double) throws -> [String: [Float]] {
            let renderer = try ParticleRenderer()
            try step(renderer, seconds: 3)
            // The flow clock runs at motionRate (steady while idling), so start
            // it closer to the reading: all three clocks then wrap at step 120.
            renderer.startClocks(simulationTime: reading - 1.5, flowTime: reading - 1.5 * Double(renderer.motionRate),
                                 speechTime: reading - 1.5)
            try step(renderer, seconds: 0.5)
            var previous = Self.positions(in: renderer.particles), previousFrame = try frame(renderer, size: 400)
            var previousStep = [SIMD3<Float>](repeating: .zero, count: previous.count)
            var series: [String: [Float]] = [:]
            try record(renderer, seconds: 2.5, positions: true) { image, current in
                var largest: Float = 0, jerk: Float = 0
                var steps = previousStep
                for i in current.indices where current[i].w > 0.2 && previous[i].w > 0.2 {
                    let move = SIMD3(current[i].x - previous[i].x, current[i].y - previous[i].y, current[i].z - previous[i].z)
                    largest = max(largest, length(move))
                    if previousStep[i] != .zero { jerk = max(jerk, length(move - previousStep[i])) }
                    steps[i] = move
                }
                let changes = sortedChanges(from: previousFrame, to: image)
                series[measures[0], default: []].append(largest)
                series[measures[1], default: []].append(vDSP.mean(changes))
                series[measures[2], default: []].append(jerk)
                series[measures[3], default: []].append(share(of: changes, above: 0.05))
                previous = current; previousFrame = image; previousStep = steps
            }
            return series
        }
        let wrapSteps = 115..<125
        for (label, reading) in [("control run", period / 2), ("wrap run", period)] {
            let series = try run(clocksAt: reading)
            for measure in measures {
                let ratios = spikes(series[measure]!)
                let atWrap = ratios.filter { wrapSteps.contains($0.key) }.map(\.value).max()!
                let elsewhere = ratios.filter { !wrapSteps.contains($0.key) }.map(\.value).max()!
                XCTAssertLessThanOrEqual(atWrap, max(1.08, elsewhere), "\(label): \(measure) jumped at the wrap")
            }
        }
    }

    /// A globe whose clocks have run for a real 30 days, or for three periods,
    /// moves like one in its first period.
    ///
    /// These statistics vary a lot with the clock reading alone. At ten
    /// unrelated readings in the first period, idle speed varied with a
    /// standard deviation of 11.7% (worst reading 24.7% from the mean), idle
    /// vertical extent 10.9%, full-effort speed 5.0%, full-effort extent 0.5%
    /// and sparkle 12.2%. So one sample against one sample proves nothing.
    /// Instead six evenly spaced first-period readings form a baseline, and
    /// each long-run reading must lie within four standard deviations of the
    /// baseline's mean, using the larger of the baseline's own spread and the
    /// spread above (six samples alone underestimate it). The worst of the ten
    /// was 2.1 standard deviations. This catches gross changes in how the
    /// snow moves (speed or extent collapsing, a current missing); a flow
    /// clock that stops only at long readings does not show in these
    /// statistics. The wrap and distribution tests cover the clocks. The production regression's
    /// absolute limits are kept where they hold at any reading (confinement,
    /// currents, full-effort extent); its idle-extent limit is not, because it
    /// fails at some first-period readings.
    func testLongRunningClocksMatchTheFirstPeriod() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the renderer clock check") }
        func measure(clocksAt reading: Double) throws -> [String: Float] {
            let renderer = try ParticleRenderer(initialDisc: 0, initialIdleSpeed: 1.35, initialDensity: 1, initialSize: 1, initialTrailLength: 0.25)
            renderer.startClocks(simulationTime: reading, flowTime: reading * 0.6, speechTime: reading)
            var result: [String: Float] = [:]
            for (name, level) in [("idle", Float(0)), ("maximum", Float(1))] {
                renderer.targetActivity = level
                try step(renderer, seconds: 4.5)
                let data = renderer.particles.contents().bindMemory(to: Particle.self, capacity: ParticleRenderer.particleCount)
                var visible = [Int](repeating: 0, count: 5)
                var maxRadius: Float = 0, speed: Float = 0, low: Float = 1, high: Float = -1
                for id in 0..<ParticleRenderer.particleCount {
                    let p = data[id]
                    maxRadius = max(maxRadius, length(SIMD3(p.position.x, p.position.y, p.position.z)))
                    guard p.position.w > 0.2 else { continue }
                    visible[Int(p.orbit.w)] += 1
                    speed += length(SIMD3(p.velocity.x, p.velocity.y, p.velocity.z)) * renderer.motionRate
                    low = min(low, p.position.y); high = max(high, p.position.y)
                }
                result["\(name) speed"] = speed / Float(max(1, visible.reduce(0, +)))
                result["\(name) vertical extent"] = high - low
                result["\(name) largest radius"] = maxRadius
                result["\(name) smallest current"] = Float(visible.min()!)
            }
            // Sparkle, measured as the regression does: pixels that full
            // sparkle changes compared with none.
            let quiet = try frame(renderer, size: 400, sparkle: 0), full = try frame(renderer, size: 400, sparkle: 1)
            result["sparkle pixels"] = Float(zip(full, quiet).filter { abs($0 - $1) > 0.02 }.count)
            return result
        }
        let baseline = try stride(from: 600.0, through: 6_600, by: 1_200).map { try measure(clocksAt: $0) }
        let later = try longRunReadings.map { (reading: $0, values: try measure(clocksAt: $0)) }
        for sample in baseline + later.map(\.values) {
            // The production regression's limits that hold at any reading.
            XCTAssertLessThanOrEqual(sample["idle largest radius"]!, 0.941, "Particle escaped the glass")
            XCTAssertLessThanOrEqual(sample["maximum largest radius"]!, 0.941, "Particle escaped the glass")
            XCTAssertGreaterThan(sample["maximum smallest current"]!, 2000, "Maximum activity is missing a current")
            XCTAssertGreaterThan(sample["maximum vertical extent"]!, 1.5, "Active flow is not filling the globe")
        }
        // The natural spread over ten first-period readings, as a fraction of the mean.
        let naturalSpread: [String: Double] = ["idle speed": 0.117, "idle vertical extent": 0.109, "maximum speed": 0.050,
                                             "maximum vertical extent": 0.005, "sparkle pixels": 0.122]
        for (key, fraction) in naturalSpread.sorted(by: { $0.key < $1.key }) {
            let values = baseline.map { Double($0[key]!) }
            let mean = values.reduce(0, +) / Double(values.count)
            let measured = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count - 1)).squareRoot()
            let deviation = max(measured, fraction * mean)
            for (reading, sample) in later {
                let value = Double(sample[key]!)
                XCTAssertLessThanOrEqual(abs(value - mean), 4 * deviation,
                                         "\(key) at \(reading) s is outside the first period's natural range")
            }
        }
    }

    /// A file committed just before a wrap still breaks up, releases
    /// its fragments, frees its slot and lets the fragments' tint expire.
    func testBreakupStraddlingTheWrapCompletes() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the renderer clock check") }
        func states(_ renderer: ParticleRenderer) -> [Int] {
            let s = renderer.fragmentState.contents().bindMemory(to: SIMD4<Float>.self, capacity: ParticleRenderer.particleCount)
            var counts = [0, 0, 0]
            for id in 0..<ParticleRenderer.particleCount { counts[min(2, max(0, Int(s[id].z.rounded())))] += 1 }
            return counts
        }
        // A control reading, the first wrap, and a real wrap 30 days in.
        for reading in [period / 2, period, 317 * period] {
            let renderer = try ParticleRenderer()
            try step(renderer, seconds: 1)
            // The breakup (1 to 1.5 s) starts 0.4 s before the reading.
            renderer.startClocks(simulationTime: reading - 1.4, flowTime: reading - 1.4, speechTime: reading - 1.4)
            renderer.targetContextItems = [SnowGlobeContextItem(id: "a")]
            try step(renderer, seconds: 1)
            renderer.targetContextItems = [SnowGlobeContextItem(id: "a", state: .committed)]
            let wanted = renderer.contexts.entries.reduce(0) { total, entry in
                if case .merging(_, _, let fragments, _) = entry.phase { return total + fragments }
                return total
            }
            XCTAssertGreaterThanOrEqual(wanted, ContextParticles.standardFragments.lowerBound, "Commit did not schedule the breakup")
            try step(renderer, seconds: 2)
            let released = states(renderer)
            XCTAssertEqual(released[1], 0, "Fragments still waiting after the breakup (reading \(reading))")
            // The regression's own rule: the GPU admits up to the wanted number.
            XCTAssertTrue(released[2] <= wanted && released[2] >= wanted * 9 / 10, "Released \(released[2]) of \(wanted) (reading \(reading))")
            XCTAssertFalse(renderer.contexts.isVisible, "The slot was not freed (reading \(reading))")
            try step(renderer, seconds: Double(ContextParticles.fragmentAfterglow) + 0.5)
            XCTAssertEqual(states(renderer)[2], 0, "Fragment tint never expired (reading \(reading))")
        }
    }

    /// A context particle with emphasis (look.z = 1) swells and shrinks about
    /// once a second; a plain one (look.z = 0) keeps its size exactly. The
    /// pulse is periodic over the clock's period like every time-driven term,
    /// so it is the same after 30 days and has no jump at the wrap, and it is
    /// slow: a gentle swell, not a flash.
    func testAttentionPulseIsSlowVisibleAndPeriodic() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the pulse check") }
        let kernel = try TestKernel("contextSizeProbe")
        let out = try kernel.output(count: 2)
        var slots = [ContextSlot(orbit: SIMD4(0, 1, 1, 0.33), merge: .zero, look: SIMD4(1, 0, 0, 0)),
                     ContextSlot(orbit: SIMD4(0, 1, 1, 0.33), merge: .zero, look: SIMD4(1, 0, 1, 0))]
        // contextSize reads the clock (timing.x) and the size control (controls.y).
        var u = Uniforms(timing: .zero, viewport: .zero, counts: .zero, motion: .zero, controls: SIMD4(1, 1.75, 0, 0),
                         orientation: .zero, response: .zero, speech: .zero, speechLight: .zero, speechMode: .zero,
                         connection: .zero, optics: .zero, backdropUV: .zero, inertia: .zero, gravity: .zero,
                         presentation: .zero, olderFlurry: .zero, newerFlurry: .zero, tints: .zero)
        func sizes(at seconds: Double) throws -> (plain: Float, emphasized: Float) {
            u.timing.x = ShaderClock.gpuTime(seconds)
            try kernel.run(threads: 2) { encoder in
                encoder.setBuffer(out, offset: 0, index: 0)
                encoder.setBytes(&slots, length: MemoryLayout<ContextSlot>.stride * slots.count, index: 1)
                encoder.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 2)
            }
            let values = TestKernel.floats(out, count: 2)
            return (values[0], values[1])
        }
        let base = try sizes(at: 0).plain
        XCTAssertGreaterThan(base, 0)
        for start in [0.0, 30 * 86_400 + 0.25] {
            // Three seconds, one size per simulation step.
            var emphasized: [Float] = []
            for step in 0..<360 {
                let size = try sizes(at: start + Double(step) / 120)
                XCTAssertEqual(size.plain, base, "A plain particle's size changed (start \(start) s, step \(step))")
                emphasized.append(size.emphasized)
            }
            let low = emphasized.min()!, high = emphasized.max()!
            XCTAssertEqual(low / base, 1, accuracy: 0.002, "At rest the pulse returns to the particle's own size")
            XCTAssertTrue((1.3...1.6).contains(high / base), "Not clearly visible, or a flash: \(high / base) times its size (start \(start) s)")
            // The pulse's period: the shift under which the series repeats best.
            func mismatch(_ shift: Int) -> Float { (0..<120).map { abs(emphasized[$0] - emphasized[$0 + shift]) }.max()! }
            let cycle = (24...180).min { mismatch($0) < mismatch($1) }!
            XCTAssertTrue((96...150).contains(cycle), "Not about once a second: every \(Double(cycle) / 120) s (start \(start) s)")
            XCTAssertLessThan(mismatch(cycle), base * 0.002, "Not periodic (start \(start) s)")
            let largestStep = zip(emphasized, emphasized.dropFirst()).map { abs($1 - $0) }.max()!
            XCTAssertLessThan(largestStep / base, 0.02, "Too fast for a slow swell")
        }
        let period = ShaderClock.period
        let before = try sizes(at: 3 * period - 1.0 / 120).emphasized
        let after = try sizes(at: 3 * period).emphasized
        XCTAssertLessThan(abs(after - before) / base, 0.02, "The pulse jumps at the clock's wrap")
    }
}
