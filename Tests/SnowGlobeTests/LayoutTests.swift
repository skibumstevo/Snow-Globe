import XCTest
import Metal
@testable import SnowGlobe

/// Swift and the shader each declare the shared structs and constants; a
/// mismatch would silently scramble data. This reads the shader's side on the
/// GPU (layoutProbe) and compares it with Swift's, field by field.
@MainActor
final class LayoutTests: XCTestCase {
    private func shaderValues() throws -> [Float] {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required for the layout check") }
        let kernel = try TestKernel("layoutProbe")
        let buffer = try kernel.output(count: 64)
        try kernel.run(threads: 1) { $0.setBuffer(buffer, offset: 0, index: 0) }
        return TestKernel.floats(buffer, count: 64)
    }

    func testSharedConstantsAndLayoutsMatchTheShader() throws {
        var shader = try shaderValues()[...]
        func next(_ name: String, _ swift: Float, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(shader.removeFirst(), swift, "\(name): the shader and Swift disagree", file: file, line: line)
        }
        func offset<T>(_ path: PartialKeyPath<T>) -> Float { Float(MemoryLayout<T>.offset(of: path)!) }

        next("GRID / gridSide", Float(ParticleRenderer.gridSide))
        next("CELL_CAPACITY / cellCapacity", Float(ParticleRenderer.cellCapacity))
        next("HISTORY_SAMPLES / historySamples", Float(ParticleRenderer.historySamples))
        next("TRAIL_SEGMENTS / trailSegments", Float(ParticleRenderer.trailSegments))
        next("SPEECH_SAMPLES / speechHistorySamples", Float(ParticleRenderer.speechHistorySamples))
        next("BANK_PARTICLES / baseParticleCount", ParticleRenderer.baseParticleCount)
        next("TOTAL_PARTICLES / particleCount", Float(ParticleRenderer.particleCount))
        next("MAIN_STREAM_PARTICLES / mainStreamParticles", Float(ParticleRenderer.mainStreamParticles))
        let ringParticles = shader.removeFirst()   // RING_PARTICLES: the shader alone uses it
        next("COLLISION_ACTIVITY / collisionActivity", ParticleRenderer.collisionActivity)
        next("GLOBE_RADIUS_FRACTION / globeRadiusFraction", ParticleRenderer.globeRadiusFraction)
        next("FRAGMENT_AFTERGLOW / fragmentAfterglow", ContextParticles.fragmentAfterglow)
        next("RELEASE_EXPONENT / releaseExponent", ContextParticles.releaseExponent)
        next("CONTEXT_SLOTS / slotCount", Float(ContextParticles.slotCount))
        next("FLURRY_DURATION / SnowGlobeFlurry.duration", Float(SnowGlobeFlurry.duration))
        next("CONTEXT_BEAD_SIZE / beadSize", ContextParticles.beadSize)
        XCTAssertEqual(ParticleRenderer.particleCount, 2 * Int(ParticleRenderer.baseParticleCount), "Two banks")
        XCTAssertEqual(Float(ParticleRenderer.mainStreamParticles) + 4 * ringParticles,
                       ParticleRenderer.baseParticleCount, "Main stream and four rings fill a bank")

        next("sizeof(Particle)", Float(MemoryLayout<Particle>.stride))
        next("Particle.position", offset(\Particle.position))
        next("Particle.velocity", offset(\Particle.velocity))
        next("Particle.orbit", offset(\Particle.orbit))
        next("Particle.appearance", offset(\Particle.appearance))

        next("sizeof(Uniforms)", Float(MemoryLayout<Uniforms>.stride))
        let uniformFields: [(String, PartialKeyPath<Uniforms>)] = [
            ("timing", \.timing), ("viewport", \.viewport), ("counts", \.counts), ("motion", \.motion),
            ("controls", \.controls), ("orientation", \.orientation), ("response", \.response),
            ("speech", \.speech), ("speechLight", \.speechLight), ("speechMode", \.speechMode),
            ("connection", \.connection), ("optics", \.optics), ("backdropUV", \.backdropUV),
            ("inertia", \.inertia), ("gravity", \.gravity), ("presentation", \.presentation),
            ("olderFlurry", \.olderFlurry), ("newerFlurry", \.newerFlurry), ("tints", \.tints),
        ]
        for (name, path) in uniformFields { next("Uniforms.\(name)", offset(path)) }

        next("sizeof(ContextSlot)", Float(MemoryLayout<ContextSlot>.stride))
        next("ContextSlot.orbit", offset(\ContextSlot.orbit))
        next("ContextSlot.merge", offset(\ContextSlot.merge))
        next("ContextSlot.look", offset(\ContextSlot.look))
        // look.z carries the emphasis: the third float of look, on both sides.
        next("ContextSlot.look.z (emphasis)", offset(\ContextSlot.look) + Float(2 * MemoryLayout<Float>.stride))
        // look.w carries the bead amount: the fourth float of look.
        next("ContextSlot.look.w (bead amount)", offset(\ContextSlot.look) + Float(3 * MemoryLayout<Float>.stride))
        next("ContextSlot.beadHue", offset(\ContextSlot.beadHue))
        next("ContextSlot.ring", offset(\ContextSlot.ring))
        next("ContextSlot.ripple", offset(\ContextSlot.ripple))
        next("sizeof(ContextBody)", Float(MemoryLayout<ContextBody>.stride))
        next("ContextBody.position", offset(\ContextBody.position))
        next("ContextBody.velocity", offset(\ContextBody.velocity))
    }

    /// The renderer binds buffers by number; the shader names them. Metal's
    /// reflection gives each kernel argument's name and index, which must
    /// match the numbers ParticleRenderer uses (see "Metal buffer indices" there).
    func testComputeBufferIndicesMatchTheRenderer() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal GPU required for the binding check") }
        let library = try SnowGlobeMetalLibrary.load(device: device)
        let expected: [String: [String: Int]] = [
            "initializeParticles": ["particles": 0, "u": 1, "history": 2],
            "integrateParticles": ["source": 0, "destination": 1, "u": 2, "history": 3, "speechSamples": 4,
                                   "waveform": 5, "fragments": 6, "bodies": 7, "slots": 8, "recruitCounts": 9],
            "buildGrid": ["particles": 0, "counts": 1, "indices": 2, "u": 3],
            "collideParticles": ["source": 0, "destination": 1, "counts": 2, "indices": 3, "u": 4],
            "advanceContextItems": ["bodies": 0, "u": 1, "slots": 2, "history": 3],
        ]
        for (kernel, arguments) in expected {
            var reflection: MTLComputePipelineReflection?
            _ = try device.makeComputePipelineState(function: ShaderClock.function(kernel, in: library),
                                                    options: [.bindingInfo], reflection: &reflection)
            let bindings = Dictionary(uniqueKeysWithValues: (reflection?.bindings ?? [])
                .filter { $0.type == .buffer }.map { ($0.name, $0.index) })
            XCTAssertEqual(bindings, arguments, "\(kernel): the shader's buffer indices differ from the renderer's")
        }
    }
}
