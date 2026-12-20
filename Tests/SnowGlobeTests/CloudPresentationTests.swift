import XCTest
import Metal
@testable import SnowGlobe

/// The cloud presentation: the snow alone on black, with no glass, no
/// rim and nothing cut off at the sphere; its outline fades out instead.
@MainActor
final class CloudPresentationTests: XCTestCase {
    func testCloudDefaultsAndInputBoundary() {
        let value = SnowGlobeConfiguration.default
        XCTAssertEqual(value.presentation, .globe, "The glass globe stays the default")
        XCTAssertEqual(value.cloudScale, 1)
        XCTAssertEqual(value.cloudFadeStart, 0.30)
        var invalid = value
        invalid.cloudScale = .nan
        invalid.cloudFadeStart = .infinity
        XCTAssertEqual(invalid.normalized.cloudScale, value.cloudScale)
        XCTAssertEqual(invalid.normalized.cloudFadeStart, value.cloudFadeStart)
        invalid.cloudScale = 100
        invalid.cloudFadeStart = 2
        XCTAssertEqual(invalid.normalized.cloudScale, SnowGlobeConfiguration.cloudScaleRange.upperBound)
        XCTAssertEqual(invalid.normalized.cloudFadeStart, SnowGlobeConfiguration.cloudFadeStartRange.upperBound)
        invalid.cloudScale = -3
        invalid.cloudFadeStart = -1
        XCTAssertEqual(invalid.normalized.cloudScale, SnowGlobeConfiguration.cloudScaleRange.lowerBound)
        XCTAssertEqual(invalid.normalized.cloudFadeStart, 0)
        // The fade must have room to happen before the place where it ends.
        XCTAssertLessThan(SnowGlobeConfiguration.cloudFadeStartRange.upperBound, ParticleRenderer.cloudFadeEnd)
    }

    /// What reaches the shader. The scale and the fade belong to the cloud
    /// only: the glass globe always fits its view. The cloud is drawn as in
    /// dark mode and is never masked to the sphere, whatever the host set.
    func testOnlyTheCloudIsScaledForcedDarkAndUnmasked() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the renderer") }
        let renderer = try ParticleRenderer(initialDark: 0)
        renderer.transparentBackground = true
        renderer.cloudScale = 2
        renderer.cloudFadeStart = 0.25
        let size = CGSize(width: 800, height: 600)
        var u = renderer.uniforms(size: size)
        XCTAssertEqual(u.presentation, SIMD4(0, 1, 0.25, ParticleRenderer.cloudFadeEnd), "The globe is never scaled")
        XCTAssertEqual(u.timing.w, 0, "The globe keeps the host's appearance")
        XCTAssertEqual(u.connection.z, 1, "The globe keeps its transparent background")
        XCTAssertEqual(renderer.drawingScale, 1)
        renderer.cloud = true
        u = renderer.uniforms(size: size)
        XCTAssertEqual(u.presentation, SIMD4(1, 2, 0.25, ParticleRenderer.cloudFadeEnd))
        XCTAssertEqual(u.timing.w, 1, "The cloud is always drawn as in dark mode")
        XCTAssertEqual(u.connection.z, 0, "The cloud is never masked to the sphere")
        XCTAssertEqual(renderer.drawingScale, 2)
    }

    /// At full effort the snow slides along the unseen wall and piles up along
    /// its outline. Drawn without the fade, that outline is the brightest part
    /// of the picture; with it, the outline is gone, nothing at all is drawn
    /// from where the glass would be outward, the middle is untouched, and
    /// every pixel is opaque (black behind the snow).
    func testTheCloudHasNoRimAndFadesToBlack() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let renderer = try ParticleRenderer()
        renderer.cloud = true
        renderer.targetActivity = 1
        try TestGPU.advance(renderer, steps: 6 * 120)

        // No fade: its start pushed out of reach of any particle (the shader
        // ends it no sooner than just after its start).
        renderer.cloudFadeStart = 5
        let bare = try frame(renderer)
        renderer.cloudFadeStart = SnowGlobeConfiguration.default.cloudFadeStart
        let cloud = try frame(renderer)

        XCTAssertEqual(bare.leastAlpha, 1, "Every pixel of the cloud is opaque")
        XCTAssertEqual(cloud.leastAlpha, 1, "Every pixel of the cloud is opaque")
        XCTAssertEqual(cloud.brightness(atX: 0, y: 0), 0, "Black, not the globe's dark blue, behind the snow")

        let middle = 0.0..<0.2, outline = 0.86..<0.97, beyond = 1.0..<10.0
        // Without the fade the snow along the wall shows as an outline.
        XCTAssertGreaterThan(bare.mean(in: outline), 0.5 * bare.mean(in: middle),
                             "This test needs snow along the wall to dissolve; the simulation no longer puts it there")
        // With it, that outline is gone ...
        XCTAssertLessThan(cloud.mean(in: outline), 0.02 * bare.mean(in: outline), "The outline still shows")
        // ... nothing is drawn where the glass would be or beyond ...
        XCTAssertLessThan(cloud.peak(in: beyond), 0.002, "Something is drawn outside the cloud")
        // ... and the middle is as bright as without it.
        XCTAssertEqual(cloud.mean(in: middle), bare.mean(in: middle), accuracy: 0.03 * bare.mean(in: middle),
                       "The fade dimmed the middle of the cloud")
        // It dims steadily on the way out: no band is brighter than one nearer the center by much.
        let bands = stride(from: 0.30, to: 0.90, by: 0.15).map { cloud.mean(in: $0..<$0 + 0.15) / max(1e-6, bare.mean(in: $0..<$0 + 0.15)) }
        XCTAssertEqual(bands, bands.sorted(by: >), "The fade is not monotonic: \(bands)")
    }

    /// `cloudScale` enlarges the picture about its center: the same snow, the
    /// same instant, drawn at half size is half as far from the center.
    func testCloudScaleSizesThePictureAboutItsCenter() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for render validation") }
        let renderer = try ParticleRenderer()
        renderer.cloud = true
        renderer.targetActivity = 0.5
        try TestGPU.advance(renderer, steps: 4 * 120)
        renderer.cloudScale = 1
        let full = try frame(renderer)
        renderer.cloudScale = 0.5
        let half = try frame(renderer)
        XCTAssertEqual(half.spreadInPixels, full.spreadInPixels / 2, accuracy: 0.06 * full.spreadInPixels,
                       "Half the scale should draw the snow half as far from the center")
        // And a cloud twice the globe's size runs off its view: light at the frame's edge.
        renderer.cloudScale = 2
        let large = try frame(renderer)
        XCTAssertGreaterThan(large.peakOnTheBorder, 0.02, "A cloud twice the view's size should reach the frame's edge")
        XCTAssertLessThan(full.peakOnTheBorder, 0.002, "A cloud of the globe's size stays inside the frame")
    }

    // MARK: Helpers

    /// One frame drawn off screen: its brightness (the largest of red, green
    /// and blue, linear) and alpha per pixel, and each pixel's distance from
    /// the center in globe radii as drawn.
    private struct Frame {
        let side: Int
        let radius: Double
        let brightness: [Float]
        let leastAlpha: Float

        func brightness(atX x: Int, y: Int) -> Float { brightness[y * side + x] }

        private func reach(_ index: Int) -> Double {
            let x = Double(index % side) + 0.5 - Double(side) / 2, y = Double(index / side) + 0.5 - Double(side) / 2
            return (x * x + y * y).squareRoot() / radius
        }

        func mean(in band: Range<Double>) -> Double {
            var sum = 0.0, count = 0
            for index in brightness.indices where band.contains(reach(index)) { sum += Double(brightness[index]); count += 1 }
            return count > 0 ? sum / Double(count) : 0
        }

        func peak(in band: Range<Double>) -> Float {
            var peak: Float = 0
            for index in brightness.indices where band.contains(reach(index)) { peak = max(peak, brightness[index]) }
            return peak
        }

        /// The light's root-mean-square distance from the center, in pixels.
        var spreadInPixels: Double {
            var weighted = 0.0, total = 0.0
            for index in brightness.indices {
                let distance = reach(index) * radius
                weighted += Double(brightness[index]) * distance * distance
                total += Double(brightness[index])
            }
            return total > 0 ? (weighted / total).squareRoot() : 0
        }

        var peakOnTheBorder: Float {
            var peak: Float = 0
            for step in 0..<side {
                for index in [step, (side - 1) * side + step, step * side, step * side + side - 1] { peak = max(peak, brightness[index]) }
            }
            return peak
        }
    }

    private func frame(_ renderer: ParticleRenderer, side: Int = 768) throws -> Frame {
        let rgba = try TestGPU.frame(renderer, side: side, scale: 2)
        var brightness = [Float](repeating: 0, count: side * side)
        var leastAlpha = Float.infinity
        for pixel in 0..<side * side {
            let red = rgba[pixel * 4], green = rgba[pixel * 4 + 1], blue = rgba[pixel * 4 + 2]
            XCTAssertTrue(red.isFinite && green.isFinite && blue.isFinite, "Non-finite rendered pixel")
            brightness[pixel] = max(red, max(green, blue))
            leastAlpha = min(leastAlpha, rgba[pixel * 4 + 3])
        }
        let radius = Double(side) * Double(ParticleRenderer.globeRadiusFraction) * Double(renderer.drawingScale)
        return Frame(side: side, radius: radius, brightness: brightness, leastAlpha: leastAlpha)
    }
}
