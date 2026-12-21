#if os(macOS)
import AppKit
#else
import UIKit
#endif
import MetalKit
import CoreVideo
import simd

// Units and coordinates used by the simulation (the shader's header says the
// same): positions are in globe radii, the origin at the center, +y up and +z
// toward the viewer (the camera sits at z = 3.8); the glass interior has
// radius 0.94. Velocities are in radii per second of *flow* time (see
// Uniforms.motion): multiply by the motion clock rate for real speed. Times
// are seconds, and every clock reaches the GPU modulo ShaderClock.period.
//
// The two structs below mirror Particle and Uniforms in Particles.metal. Field
// order, types and sizes must match exactly; LayoutTests checks every offset.
// All fields are four-component vectors so the layout has no padding surprises.

/// One particle, 64 bytes. The buffers hold `particleCount` of them.
struct Particle {
    /// xyz in radii; w is visibility, 0 (not admitted) to 1.
    var position: SIMD4<Float>
    /// xyz in radii per flow-second; w is the collision afterglow (fades at 8/s).
    var velocity: SIMD4<Float>
    /// x orbit phase in radians [0, 2pi); y radial and z vertical seeds for the
    /// stream's cross-section (0...1); w the current (ring) index 0...4 as a float.
    var orbit: SIMD4<Float>
    /// x random seed (0...1, set once); y energy (color, eases toward the
    /// effort); z size seed; w is overloaded: the speech ribbon or waveform
    /// phase in radians, or -100 meaning "asleep in the snow bed".
    var appearance: SIMD4<Float>
}

/// Everything the shaders need for one step or frame, 304 bytes (19 x 16).
/// Built by `uniforms(size:scale:edr:clockRate:)`.
struct Uniforms {
    /// x simulation time (s, wrapped); y the fixed step (1/120 s); z smoothed
    /// effort 0...1; w smoothed dark mode (1 dark, 0 light).
    var timing: SIMD4<Float>
    /// Render target width and height in pixels, backing scale, EDR headroom
    /// (1 = SDR white is the brightest available).
    var viewport: SIMD4<Float>
    /// x particle count; y grid side and z cell capacity (informational: the
    /// shader uses GRID and CELL_CAPACITY); w the newest history sample.
    var counts: SIMD4<UInt32>
    /// x flow time (s, wrapped), the clock currents and noise follow; y its
    /// rate relative to real time (`motionRate`); z spatial fullness
    /// 0.40 + 0.60 * effort (also used by ContextParticles.advance); w the
    /// effective disc blend (0 ring, 1 disc).
    var motion: SIMD4<Float>
    /// x density (1 = 16,800 particles at full effort, up to 2); y particle size
    /// multiplier (1 = original); z trail length 0...1; w sparkle 0...1.
    var controls: SIMD4<Float>
    /// The currents' orientation as a unit quaternion (xyz imaginary, w real).
    var orientation: SIMD4<Float>
    /// x effort-response boost 0...1; y speech history cursor (index of the
    /// newest of `speechHistorySamples` levels); z speech expression 0...2;
    /// w the flowing-speech history span in seconds (3.2).
    var response: SIMD4<Float>
    /// x loudness and y syllable accent (both scaled by expression); z speech
    /// time (s, wrapped); w speech presence (ribbon strength) 0...1.
    var speech: SIMD4<Float>
    /// x flash gain (0...8); y fast loudness and z fast onset envelopes for the
    /// light; w speech presence without expression scaling.
    var speechLight: SIMD4<Float>
    /// x live-waveform blend 0...1; y live history span (s); z 1 if a full
    /// waveform is available; w waveform sample count (512).
    var speechMode: SIMD4<Float>
    /// x eased connection 0...1 (lift); y requested connection (0/1); z
    /// transparent background (0/1); w reserved.
    var connection: SIMD4<Float>
    /// x glass refraction strength 0...1; y glass opacity 0...1; z 1 when a live
    /// backdrop texture is bound; w the saturation of the snow's own colors
    /// 0...1 (1 = the original colors).
    var optics: SIMD4<Float>
    /// The view's rectangle in normalized backdrop coordinates: origin xy, size zw.
    var backdropUV: SIMD4<Float>
    /// xyz the container's acceleration, reversed, in radii/s^2; w agitation 0...1.
    var inertia: SIMD4<Float>
    /// xyz the unit "down" direction; w 1 when physical motion input is on.
    var gravity: SIMD4<Float>
    /// x 1 for the cloud presentation (the snow alone on black, no glass),
    /// 0 for the globe; y the drawing scale (1 = the globe's radius is
    /// `globeRadiusFraction` of the view's shorter side; always 1 for the
    /// globe); z and w where the cloud's outline starts and finishes fading,
    /// in globe radii on screen (the shader's `edgeFade`).
    var presentation: SIMD4<Float>
    /// The two flurries drawn (Flurries.slots), the older here and the newer
    /// below: x the hue 0...1; y the start, simulation time sent as the clock
    /// is; z the number that picks its grains; w 1 when the slot is in use,
    /// 0 when it is empty.
    var olderFlurry: SIMD4<Float>
    var newerFlurry: SIMD4<Float>
    /// x and y the saturations of the older and the newer flurry, 0...1
    /// (Flurries.slots); z the accent's hue 0...1 and w its share of the
    /// activity 0...1, eased (`accentHue`, `accentShare`).
    var tints: SIMD4<Float>
}

/// When a frame of this globe last reached a screen, by Core Animation's own
/// account, and how many frames were drawn, shown and not shown. Used only
/// under presentation visibility (SnowGlobeVisibility): a view shown through
/// another process, as a screen saver's is, cannot learn from its window
/// whether it is on screen, but each drawable reports the time it was
/// displayed, or zero if it never was. The drawable's handler runs on a
/// thread of Core Animation's choosing, hence the lock.
final class PresentationRecord: @unchecked Sendable {
    private let lock = NSLock()
    private var shown: CFTimeInterval = 0
    private var frames = SnowGlobeFrameCounts()

    /// When a frame was last shown, on the clock of whoever reported it
    /// (CACurrentMediaTime in the app); 0 if none ever was.
    var lastShown: CFTimeInterval {
        lock.lock(); defer { lock.unlock() }
        return shown
    }

    var counts: SnowGlobeFrameCounts {
        lock.lock(); defer { lock.unlock() }
        return frames
    }

    /// A frame was drawn that will report whether it was shown.
    func frameDrawn() {
        lock.lock(); frames.drawn += 1; lock.unlock()
    }

    /// A frame was shown at `time`. Any thread.
    func frameShown(at time: CFTimeInterval) {
        lock.lock()
        shown = max(shown, time)
        frames.shown += 1
        lock.unlock()
    }

    /// A frame was never shown. Any thread.
    func frameNotShown() {
        lock.lock(); frames.notShown += 1; lock.unlock()
    }
}

enum RendererFailure: LocalizedError {
    case unavailable(String)
    var errorDescription: String? {
        switch self { case .unavailable(let detail): return detail }
    }
}

/// Metal owns all particle motion and collision work. The host sends only time,
/// activity, appearance, drawable dimensions, and the display's EDR headroom.
// Everything here runs on the main thread: SwiftUI sets the target values in
// updateNSView/updateUIView and MTKView calls draw(in:) on the main thread.
// The Metal completion handlers capture only the semaphore and pixel buffers.
@MainActor
final class ParticleRenderer: NSObject, MTKViewDelegate {
    // MARK: Constants shared with Particles.metal
    // The shader keeps its own copies of these (named in brackets);
    // LayoutTests compares the two sides and fails if they disagree.

    /// Particle slots on the GPU: two banks of `baseParticleCount` (TOTAL_PARTICLES).
    nonisolated static let particleCount = 33_600
    /// One bank: the original population, which is also the unit of "density"
    /// (1.0 = 16,800 visible particles at full effort). The second bank admits
    /// densities from 100% to 200% (BANK_PARTICLES).
    nonisolated static let baseParticleCount: Float = 16_800
    /// Within a bank, the first 7,200 slots form the main stream (ring 0);
    /// four extra currents (rings 1 to 4) share the rest (RING_PARTICLES).
    nonisolated static let mainStreamParticles = 7_200
    /// Effort above which crossing currents collide (COLLISION_ACTIVITY).
    nonisolated static let collisionActivity: Float = 0.79
    /// The globe's on-screen radius as a fraction of the view's shorter side;
    /// the diameter is twice this (GLOBE_RADIUS_FRACTION).
    nonisolated static let globeRadiusFraction: Float = 0.445
    /// Collision grid cells per side and particle slots per cell (GRID, CELL_CAPACITY).
    /// Sent in `Uniforms.counts.y/z` too, but the shader uses its own constants.
    nonisolated static let gridSide = 32
    nonisolated static let cellCapacity = 32
    /// Trail positions kept per particle and segments drawn per trail
    /// (HISTORY_SAMPLES, TRAIL_SEGMENTS).
    nonisolated static let historySamples = 256
    nonisolated static let trailSegments = 24
    /// The fixed simulation step: 120 Hz whatever the drawing rate.
    nonisolated static let fixedStep: Float = 1 / 120
    /// The same step for the clocks. `Float(1/120)` is not exactly 1/120, and the
    /// clocks must not drift, so they add this `Double` value instead.
    nonisolated static let fixedStepSeconds: Double = 1.0 / 120
    /// The function constant with which contextVertex hands on what rings and
    /// ripples need (CONTEXT_SHAPES_GIVEN); every other pipeline leaves it out.
    nonisolated static let contextShapesConstantIndex = 1

    // MARK: Limits and defaults (the CPU side only)

    /// The smallest density: 10 visible particles.
    nonisolated static let minimumDensity: Float = 10 / baseParticleCount
    nonisolated static let defaultParticleLimit = Float(SnowGlobeConfiguration.default.particleCount)
    nonisolated static let defaultDensity = defaultParticleLimit / baseParticleCount
    nonisolated static let defaultSize = SnowGlobeConfiguration.default.particleSize
    nonisolated static let defaultIdleSpeed = SnowGlobeConfiguration.default.idleSpeed
    nonisolated static let defaultTrailLength = SnowGlobeConfiguration.default.trailLength
    nonisolated static let defaultSnowSaturation = SnowGlobeConfiguration.default.snowSaturation
    nonisolated static let defaultSpeakingTrailLength = SnowGlobeConfiguration.default.speakingTrailLength
    nonisolated static let defaultDisc: Float = SnowGlobeConfiguration.default.shape == .disc ? 1 : 0
    nonisolated static let maximumIdleSpeed = SnowGlobeConfiguration.idleSpeedRange.upperBound

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let initializePipeline: MTLComputePipelineState
    private let integratePipeline: MTLComputePipelineState
    private let gridPipeline: MTLComputePipelineState
    private let collisionPipeline: MTLComputePipelineState
    private let contextMotionPipeline: MTLComputePipelineState
    private let contextPipeline: MTLRenderPipelineState
    /// The context particles with rings and ripples (see CONTEXT_SHAPES in
    /// Particles.metal), used while a particle has either.
    private let contextShapesPipeline: MTLRenderPipelineState
    private let contextTrailPipeline: MTLRenderPipelineState
    /// The context particles' trails with a ring's middle cleared of its own
    /// trail, used with contextShapesPipeline.
    private let contextShapesTrailPipeline: MTLRenderPipelineState
    /// The particles' followers, drawn after the context particles while one shows.
    private let followerPipeline: MTLRenderPipelineState
    /// The flurries' wide ripples, drawn after the followers while one runs.
    private let wideRipplePipeline: MTLRenderPipelineState
    private let globePipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let trailPipeline: MTLRenderPipelineState
    private let lensPipeline: MTLRenderPipelineState
    private var sceneTexture: MTLTexture?
    private var textureCache: CVMetalTextureCache?
    // GPU buffers (all shared CPU/GPU storage):
    /// Trail positions: `historySamples` samples of `particleCount` float4s,
    /// laid out `[sample * particleCount + id]`, a ring indexed by
    /// `historyCursor` (the newest sample). About 131 MiB; written once in full
    /// by initializeParticles, then one sample per step.
    let history: MTLBuffer
    private(set) var historyCursor: UInt32 = 0
    /// The current particles; integrateParticles reads these and writes `scratch`,
    /// collisions write back, and the two swap roles when collisions are off.
    private(set) var particles: MTLBuffer
    private var scratch: MTLBuffer
    /// Collision grid: one atomic count per cell (GRID^3 cells over the globe's
    /// bounding cube) and up to CELL_CAPACITY particle ids per cell at
    /// `[cell * cellCapacity + slot]`. Rebuilt every step that collides.
    private let gridCounts: MTLBuffer
    private let gridIndices: MTLBuffer
    /// One float4 per particle for context-file fragments: x hue, y release time
    /// (s, wrapped like the clock), z state (0 none, 1 waiting, 2 released), w slot.
    let fragmentState: MTLBuffer
    /// The six large context particles (ContextBody: position, velocity).
    let contextBodies: MTLBuffer
    /// Their trails: `historySamples` samples of six float4s, `[sample * 6 + slot]`.
    private let contextHistory: MTLBuffer
    /// One atomic counter per context slot: fragments recruited in this breakup.
    private let recruitCounts: MTLBuffer
    // Metal buffer indices: the numbers passed to setBuffer/setBytes below must
    // equal the [[buffer(n)]] of the matching shader argument. Compute kernels:
    //   initializeParticles  0 particles, 1 uniforms, 2 history
    //   integrateParticles   0 source, 1 destination, 2 uniforms, 3 history,
    //                        4 speech levels, 5 waveform, 6 fragment state,
    //                        7 context bodies, 8 context slots, 9 recruit counts
    //   buildGrid            0 particles, 1 cell counts, 2 cell indices, 3 uniforms
    //   collideParticles     0 source, 1 destination, 2 counts, 3 indices, 4 uniforms
    //   advanceContextItems  0 bodies, 1 uniforms, 2 slots, 3 context history
    // LayoutTests checks these through Metal's reflection. Render passes: the
    // vertex functions take particles 0, uniforms 1, history or context slots 2,
    // speech levels or context history 3, fragment state 4 (the followers
    // take context bodies 0, uniforms 1, context slots 2, context history 3
    // and their own list 4; a flurry's wide ripples take context bodies 0,
    // uniforms 1 and their own list 2); the fragment
    // functions take uniforms 0 and textures 0 (scene) and 1 (backdrop).
    private let inFlight = DispatchSemaphore(value: 3)

    var speechMeter: SpeechMeter?
    private(set) var contexts = ContextParticles()
    private var contextSlots = [ContextSlot](repeating: ContextSlot(orbit: .zero, merge: .zero, look: .zero),
                                             count: ContextParticles.slotCount)
    /// The host's attached files. Reconciled against the previous list on every set.
    var targetContextItems: [SnowGlobeContextItem] = [] {
        didSet { if targetContextItems != oldValue { contexts.reconcile(targetContextItems, now: simulationTime) } }
    }
    private(set) var flurries = Flurries()
    /// The host's flurries, as it last listed them. Reconciled against the previous list on every set.
    var targetFlurries: [SnowGlobeFlurry] = [] {
        didSet { if targetFlurries != oldValue { flurries.reconcile(targetFlurries, now: simulationTime) } }
    }
    /// The host's accent, as it last gave it; nil for none.
    var targetAccent: SnowGlobeAccent?
    /// The hue of the last accent given, kept while its share eases out.
    private(set) var accentHue: Float = 0
    /// The accent's share as it is drawn, easing toward the host's (0 without one).
    private(set) var accentShare: Float = 0
    var glassBackdrop: GlassBackdrop?
    var motionInput: GlobeMotion? {
        didSet {
            if motionInput !== oldValue {
                windowMotion = GlobeWindowMotion()
                motionTarget = .zero
                physicalAcceleration = .zero
                gravityDirection = SIMD3(0, -1, 0)
                gravityTarget = gravityDirection
                agitation = 0
            }
        }
    }
    var motionSensitivity: Float = 1
    private var windowMotion = GlobeWindowMotion()
    private var motionTarget = SIMD3<Float>.zero
    private var gravityTarget = SIMD3<Float>(0, -1, 0)
    private(set) var physicalAcceleration = SIMD3<Float>.zero
    private(set) var gravityDirection = SIMD3<Float>(0, -1, 0)
    private(set) var agitation: Float = 0

    func sampleMotion(at time: Double, windowAcceleration: SIMD3<Float> = .zero) {
        let sample = motionInput?.snapshot(at: time)
        let gain = sanitized(motionSensitivity, in: 0...2, fallback: 1)
        motionTarget = sample == nil ? .zero : boundedMotion((sample!.acceleration + windowAcceleration) * gain, limit: 40)
        gravityTarget = gain > 0 ? (sample?.gravity ?? SIMD3(0, -1, 0)) : SIMD3(0, -1, 0)
    }

    var targetGlassEffect: Float = 0
    private(set) var glassEffect: Float = 0
    var opacity: Float = 1
    var targetConnected = true
    var transparentBackground = false
    /// The cloud presentation (SnowGlobeConfiguration.Presentation.cloud): the
    /// snow alone on black, with no glass and nothing cut off at the sphere.
    /// The appearance (always dark), the transparent background, the glass
    /// effect and the glass opacity do not apply to it.
    var cloud = false
    /// Cloud only: its size relative to the globe's (1 = the same radius).
    var cloudScale: Float = 1
    /// Cloud only: where its outline starts fading, in globe radii on screen
    /// (the shader's `edgeFade`).
    var cloudFadeStart: Float = SnowGlobeConfiguration.default.cloudFadeStart
    /// Where the cloud's outline is gone: just inside the sphere's silhouette
    /// (0.94 radii seen from 3.8 away is 0.97 on screen), so that the snow
    /// sliding along the unseen wall never draws a rim.
    nonisolated static let cloudFadeEnd: Float = 0.97
    private(set) var connection: Float = 1
    var targetSpeech: SIMD2<Float> = .zero
    var targetSpeechWaveform: [SIMD2<Float>] = []
    // Nil keeps envelope-only/offscreen sources supported. Playback supplies
    // an explicit session boundary so sentence pauses do not end the animation.
    var targetSpeechSessionActive: Bool?
    private var previousSpeechSessionActive: Bool?
    nonisolated static let defaultFlashFactor = SnowGlobeConfiguration.default.flashFactor
    nonisolated static let maximumFlashFactor = SnowGlobeConfiguration.flashFactorRange.upperBound
    var targetFlashFactor: Float = ParticleRenderer.defaultFlashFactor
    private(set) var flashFactor: Float = ParticleRenderer.defaultFlashFactor
    var targetSpeechExpression: Float = 1
    var targetLiveWaveform: Float = 0
    private(set) var liveWaveform: Float = 0
    private(set) var speechLevel: Float = 0
    private(set) var speechAccent: Float = 0
    private(set) var speechFlashLevel: Float = 0
    private(set) var speechFlashAccent: Float = 0
    private var speechExpression: Float = 1
    private var speechTime: Double = 0
    nonisolated static let speechHistorySamples = 480
    private(set) var speechHistory = [SIMD2<Float>](repeating: .zero, count: speechHistorySamples)
    private(set) var speechHistoryCursor = 0
    private(set) var speechPresence: Float = 0
    var targetSpeakingTrailLength: Float = ParticleRenderer.defaultSpeakingTrailLength
    private(set) var speakingTrailLength: Float = ParticleRenderer.defaultSpeakingTrailLength
    var effectiveTrailLength: Float {
        let expression = min(1,max(0,speechExpression/0.10))
        let speaking = speechPresence*expression*expression*(3-2*expression)
        return (trailLength+(speakingTrailLength*(1-liveWaveform)-trailLength)*speaking)*connection
    }
    var targetActivity: Float = 0
    var targetDark: Float = 1
    var targetDisc: Float = ParticleRenderer.defaultDisc
    var targetDensity: Float = ParticleRenderer.defaultDensity
    var targetSize: Float = ParticleRenderer.defaultSize
    var targetIdleSpeed: Float = ParticleRenderer.defaultIdleSpeed
    var targetTrailLength: Float = ParticleRenderer.defaultTrailLength
    var targetSnowSaturation: Float = ParticleRenderer.defaultSnowSaturation
    private(set) var activity: Float = 0
    private(set) var dark: Float = 1
    private(set) var disc: Float = ParticleRenderer.defaultDisc
    private(set) var density: Float = ParticleRenderer.defaultDensity
    private(set) var particleSize: Float = ParticleRenderer.defaultSize
    private(set) var idleSpeed: Float = ParticleRenderer.defaultIdleSpeed
    private(set) var trailLength: Float = ParticleRenderer.defaultTrailLength
    private(set) var snowSaturation: Float = ParticleRenderer.defaultSnowSaturation
    // Full discs through 40%; release their inward guidance progressively as
    // energy climbs. Smooth endpoints avoid a kink when crossing the threshold.
    var effectiveDisc: Float {
        let x = min(1, max(0, (activity - 0.40) / 0.60))
        let release = x * x * x * (x * (x * 6 - 15) + 10)
        return disc * min(1, max(0, 1 - release))
    }
    var sparkleLevel: Float {
        let x = min(1, max(0, (activity-0.15)/0.65))
        // A soft onset becomes perceptible soon after 15%, with a smooth
        // shoulder into full sparkle at 80%.
        return pow(x*x*(3-2*x),0.65)
    }
    // The clocks are Double: a Float stops advancing by 1/120 s once it reaches
    // 262,144 s (about 58 hours), and runs fast or slow well before that.
    // They become Float only where they leave for the GPU.
    private(set) var simulationTime: Double = 0
    private(set) var flowTime: Double = 0
    private(set) var effortResponseBoost: Float = 0
    private(set) var ringOrientation = simd_quatf(angle: 0, axis: SIMD3<Float>(0,1,0))
    var motionRate: Float {
        let eased = activity * activity * (3 - 2 * activity)
        // A broad, smooth lift centered on 50%: 20% more movement there,
        // tapering to the existing pace at idle and maximum effort.
        let midpoint = 16 * activity * activity * (1-activity) * (1-activity)
        let floor = 0.20 * idleSpeed
        return (floor + (1-floor) * eased) * (1 + 0.20 * midpoint)
    }
    private var lastTime: CFTimeInterval = 0
    /// Preferred drawing rate from SnowGlobeConfiguration (a preference that
    /// MetalKit rounds to a rate the display supports); nil follows the display.
    var preferredFramesPerSecond: Int?
    /// True once the disconnected snow has settled and nothing would change on
    /// screen; the view then stops drawing until wakeIfInputsChanged() or
    /// wake() ends the rest. Simulation time does not advance while resting.
    private(set) var isResting = false
    /// Called whenever isResting changes, either way, so the view's pacer can
    /// stop or start drawing. This is the only path from a rest change to the
    /// view: "the renderer woke" and "the view is unpaused" cannot disagree.
    var onRestChange: (() -> Void)?
    #if os(macOS)
    /// A window drag being presented in step with the frames (see beginDragPresentation).
    private(set) var dragPresentation: DragPresentation?
    #endif
    private var restInputs: RestInputs?
    private var restGravity: SIMD3<Float>?
    private var stepsSinceRestCheck = 0
    private var restCandidate = false
    /// The gravity the simulation took at the settled check that made
    /// `restCandidate` true; nil for straight down (no motion input, or motion off).
    private var restCandidateGravity: SIMD3<Float>?
    private var accumulator: Double = 0
    private var headroom: Float = 1
    /// Presentation visibility: whether each frame is asked to report that it
    /// was shown, and where the answers go. Off for every other host.
    var tracksPresentation = false
    let presentation = PresentationRecord()

    init(initialDark: Float = 1, initialDisc: Float = ParticleRenderer.defaultDisc,
         initialIdleSpeed: Float = ParticleRenderer.defaultIdleSpeed,
         initialDensity: Float = ParticleRenderer.defaultDensity,
         initialSize: Float = ParticleRenderer.defaultSize,
         initialTrailLength: Float = ParticleRenderer.defaultTrailLength,
         initialSnowSaturation: Float = ParticleRenderer.defaultSnowSaturation) throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw RendererFailure.unavailable("Snow Globe requires a Metal-capable GPU.")
        }
        self.device = device
        self.queue = queue
        let library = try SnowGlobeMetalLibrary.load(device: device)
        func compute(_ name: String) throws -> MTLComputePipelineState {
            try device.makeComputePipelineState(function: ShaderClock.function(name, in: library))
        }
        initializePipeline = try compute("initializeParticles")
        integratePipeline = try compute("integrateParticles")
        gridPipeline = try compute("buildGrid")
        collisionPipeline = try compute("collideParticles")
        contextMotionPipeline = try compute("advanceContextItems")

        func render(vertex: String, fragment: String, blend: Bool,
                    constants: MTLFunctionConstantValues = ShaderClock.functionConstants) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = try library.makeFunction(name: vertex, constantValues: constants)
            descriptor.fragmentFunction = try library.makeFunction(name: fragment, constantValues: constants)
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = .rgba16Float
            attachment.isBlendingEnabled = blend
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        globePipeline = try render(vertex: "fullscreenVertex", fragment: "globeFragment", blend: false)
        particlePipeline = try render(vertex: "particleVertex", fragment: "particleFragment", blend: true)
        trailPipeline = try render(vertex: "trailVertex", fragment: "trailFragment", blend: true)
        lensPipeline = try render(vertex: "fullscreenVertex", fragment: "glassLensFragment", blend: false)
        contextPipeline = try render(vertex: "contextVertex", fragment: "contextFragment", blend: true)
        let shapes = ShaderClock.functionConstants
        var withShapes = true
        shapes.setConstantValue(&withShapes, type: .bool, index: Self.contextShapesConstantIndex)
        contextShapesPipeline = try render(vertex: "contextVertex", fragment: "contextShapedFragment", blend: true,
                                           constants: shapes)
        contextTrailPipeline = try render(vertex: "contextTrailVertex", fragment: "trailFragment", blend: true)
        contextShapesTrailPipeline = try render(vertex: "contextShapedTrailVertex", fragment: "contextShapedTrailFragment",
                                                blend: true)
        followerPipeline = try render(vertex: "followerVertex", fragment: "followerFragment", blend: true)
        wideRipplePipeline = try render(vertex: "wideRippleVertex", fragment: "wideRippleFragment", blend: true)

        func buffer(_ length: Int, _ label: String) throws -> MTLBuffer {
            guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else {
                throw RendererFailure.unavailable("Could not allocate \(label).")
            }
            buffer.label = label
            return buffer
        }
        history = try buffer(Self.historySamples * Self.particleCount * MemoryLayout<SIMD4<Float>>.stride, "Particle path history")
        particles = try buffer(Self.particleCount * MemoryLayout<Particle>.stride, "Particles")
        scratch = try buffer(Self.particleCount * MemoryLayout<Particle>.stride, "Integrated particles")
        let cells = Self.gridSide * Self.gridSide * Self.gridSide
        gridCounts = try buffer(cells * 4, "Collision cell counts")
        gridIndices = try buffer(cells * Self.cellCapacity * 4, "Collision cell indices")
        fragmentState = try buffer(Self.particleCount * MemoryLayout<SIMD4<Float>>.stride, "Context fragment state")
        contextBodies = try buffer(ContextParticles.slotCount * MemoryLayout<ContextBody>.stride, "Context particles")
        contextHistory = try buffer(Self.historySamples * ContextParticles.slotCount * MemoryLayout<SIMD4<Float>>.stride, "Context particle path history")
        recruitCounts = try buffer(ContextParticles.slotCount * 4, "Context fragment recruit counts")
        super.init()
        CVMetalTextureCacheCreate(nil,nil,device,nil,&textureCache)
        dark = initialDark
        targetDark = initialDark
        disc = initialDisc
        targetDisc = initialDisc
        idleSpeed = min(Self.maximumIdleSpeed, max(0.5, initialIdleSpeed))
        targetIdleSpeed = idleSpeed
        density = min(2, max(Self.minimumDensity, initialDensity))
        targetDensity = density
        particleSize = min(20, max(0.5, initialSize))
        targetSize = particleSize
        trailLength = min(1, max(0, initialTrailLength))
        targetTrailLength = trailLength
        snowSaturation = min(1, max(0, initialSnowSaturation))
        targetSnowSaturation = snowSaturation
        try reset()
    }

    func uniforms(size: CGSize, scale: Float = 2, edr: Float = 1, clockRate: Float? = nil) -> Uniforms {
        // Clocks reach the GPU modulo ShaderClock.period; see ShaderClock.
        // The cloud is drawn as in dark mode and never masked to the sphere.
        let flurrySlots = flurries.slots(at: simulationTime)
        return Uniforms(timing: SIMD4(ShaderClock.gpuTime(simulationTime), Self.fixedStep, activity, cloud ? 1 : dark),
                 viewport: SIMD4(Float(size.width), Float(size.height), scale, edr),
                 counts: SIMD4(UInt32(Self.particleCount), UInt32(Self.gridSide), UInt32(Self.cellCapacity), historyCursor),
                 motion: SIMD4(ShaderClock.gpuTime(flowTime), clockRate ?? motionRate, 0.40 + 0.60 * activity, effectiveDisc),
                 controls: SIMD4(density, particleSize, effectiveTrailLength, sparkleLevel),
                 orientation: ringOrientation.vector,
                 response: SIMD4(effortResponseBoost, Float(speechHistoryCursor), speechExpression, 3.2),
                 speech: SIMD4(speechLevel*speechExpression, speechAccent*speechExpression, ShaderClock.gpuTime(speechTime), speechPresence*min(1,speechExpression)),
                 speechLight: SIMD4(flashFactor, speechFlashLevel*speechExpression, speechFlashAccent*speechExpression, speechPresence),
                 speechMode: SIMD4(liveWaveform, Float(SpeechEnvelope.waveformDuration), targetSpeechWaveform.count == SpeechEnvelope.waveformSamples ? 1 : 0, Float(SpeechEnvelope.waveformSamples)),
                 connection: SIMD4(connection,targetConnected ? 1 : 0,transparentBackground && !cloud ? 1 : 0,0),
                 optics: SIMD4(glassEffect,opacity,0,snowSaturation),
                 backdropUV: SIMD4(0,0,1,1),
                 inertia: SIMD4(physicalAcceleration, agitation),
                 gravity: SIMD4(gravityDirection, motionInput != nil && motionSensitivity > 0 ? 1 : 0),
                 presentation: SIMD4(cloud ? 1 : 0, drawingScale, cloudFadeStart, Self.cloudFadeEnd),
                 olderFlurry: flurrySlots.older, newerFlurry: flurrySlots.newer,
                 tints: SIMD4(lowHalf: flurrySlots.saturations, highHalf: SIMD2(accentHue, accentShare)))
    }

    /// The globe's on-screen radius is `globeRadiusFraction` of the view's
    /// shorter side times this: 1 for the globe, `cloudScale` for the cloud.
    var drawingScale: Float { cloud ? cloudScale : 1 }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState) {
        encoder.setComputePipelineState(pipeline)
        encoder.dispatchThreads(MTLSize(width: Self.particleCount, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: min(256, pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
    }

    /// For tests: start the clocks late, to check behavior after many hours
    /// of running without waiting for them.
    func startClocks(simulationTime: Double, flowTime: Double, speechTime: Double) {
        self.simulationTime = simulationTime
        self.flowTime = flowTime
        self.speechTime = speechTime
    }

    func reset() throws {
        activity = 0
        simulationTime = 0
        flowTime = 0
        effortResponseBoost = 0
        speechLevel = 0; speechAccent = 0; speechTime = 0
        speechFlashLevel = 0; speechFlashAccent = 0
        targetSpeechWaveform = []
        speechHistory = [SIMD2<Float>](repeating: .zero, count: Self.speechHistorySamples)
        speechHistoryCursor = 0; speechPresence = 0
        previousSpeechSessionActive = nil
        ringOrientation = simd_quatf(angle: 0, axis: SIMD3<Float>(0,1,0))
        historyCursor = 0
        accumulator = 0
        memset(fragmentState.contents(), 0, fragmentState.length)
        memset(contextBodies.contents(), 0, contextBodies.length)
        // The CPU side of the context particles restarts too, from the host's
        // current list: its times refer to the clocks reset above, and its
        // breakups to the fragment state just cleared.
        contexts = ContextParticles()
        contexts.reconcile(targetContextItems, now: simulationTime)
        guard let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else {
            throw RendererFailure.unavailable("Could not initialize the particle simulation.")
        }
        var u = uniforms(size: CGSize(width: 960, height: 960))
        encoder.setBuffer(particles, offset: 0, index: 0)
        encoder.setBuffer(history, offset: 0, index: 2)
        encoder.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        dispatch(encoder, initializePipeline)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        // Establish the broad suspended cloud before the first visible frame.
        // Warm only the flow, at zero energy: white, quiet, and one current.
        // End the prewarm on the real idle clock so the first visible trails
        // already have the correct gentle length and fully valid history.
        for batch in 0..<(75+Self.historySamples/8) {
            guard let warmup = queue.makeCommandBuffer() else {
                throw RendererFailure.unavailable("Could not prepare the idle cloud.")
            }
            for _ in 0..<8 { step(command: warmup, clockRate: batch < 75 ? 1 : nil) }
            warmup.commit()
            warmup.waitUntilCompleted()
            if let error = warmup.error { throw error }
        }
        // The flurries restart too, their times on the clocks reset above. They
        // begin once the idle cloud is ready, so a listed one shows in full.
        flurries = Flurries()
        flurries.reconcile(targetFlurries, now: simulationTime)
    }

    /// A fixed timestep makes settling and collision impulses independent of
    /// whether a display runs at 60 Hz, 120 Hz, or changes refresh rate.
    /// One fixed simulation step (1/120 s), encoded into `command`.
    ///
    /// Smoothing convention: nearly every eased value below follows
    /// `value += (target - value) * (1 - exp(-dt * k))`, an exponential approach
    /// at rate k per second: about 63% of the way in 1/k s and 90% in 2.3/k s.
    /// Where two rates appear (`a > b ? up : down`), the first is used while
    /// rising and the second while falling. So, for example, `glassEffect` (k 8)
    /// settles in about 0.3 s and `disc` (k 2.1) in about 1.1 s.
    /// The clamps here repeat SnowGlobeConfiguration's ranges; the
    /// configuration's `normalized` is the authoritative one at the API.
    func step(command: MTLCommandBuffer, clockRate: Float? = nil) {
        let dt = Self.fixedStep
        if motionInput != nil && motionSensitivity > 0 {
            // Physical motion: acceleration follows its input within ~33 ms (k 30),
            // gravity turns toward a new "down" within ~0.2 s (k 12), and agitation
            // (how shaken the snow is, from 7 radii/s^2 up) decays over ~0.6 s (1.8/s).
            physicalAcceleration += (motionTarget - physicalAcceleration) * (1-exp(-dt*30))
            let rotation = simd_quatf(from: gravityDirection, to: gravityTarget)
            gravityDirection = simd_slerp(simd_quatf(angle: 0, axis: SIMD3(1,0,0)),
                                          rotation, 1-exp(-dt*12)).act(gravityDirection)
            agitation = max(agitation * exp(-dt*1.8), min(1, simd_length(physicalAcceleration)/7))
        } else {
            physicalAcceleration = .zero
            gravityDirection = SIMD3(0, -1, 0)
            agitation = 0
        }
        // Optics settle in ~0.3 s; connecting or disconnecting lifts or drops the
        // snow over ~1 s (k 2.5).
        glassEffect += (min(1,max(0,targetGlassEffect))-glassEffect)*(1-exp(-dt*8))
        connection += ((targetConnected ? Float(1) : 0)-connection)*(1-exp(-dt*2.5))
        // Speech levels rise fast (30-40/s, ~30 ms) and fall slower (7-20/s).
        let voice = targetConnected ? simd_clamp(targetSpeech, SIMD2<Float>.zero, SIMD2<Float>(repeating: 1)) : .zero
        speechLevel += (voice.x-speechLevel)*(1-exp(-dt*(voice.x > speechLevel ? 30 : 7)))
        speechAccent += (voice.y-speechAccent)*(1-exp(-dt*(voice.y > speechAccent ? 40 : 10)))
        // A rounded pulse rises over ~30 ms and releases 90% in ~130 ms.
        // It follows syllables without the sharp blink of the earlier envelope.
        let flashLevel = pow(voice.x,1.7)
        speechFlashLevel += (flashLevel-speechFlashLevel)*(1-exp(-dt*(flashLevel > speechFlashLevel ? 32 : 18)))
        speechFlashAccent += (voice.y-speechFlashAccent)*(1-exp(-dt*(voice.y > speechFlashAccent ? 40 : 20)))
        // Expression, waveform mode and flash gain ease over ~0.2 s (k 5).
        speechExpression += (min(2,max(0,targetSpeechExpression))-speechExpression)*(1-exp(-dt*5))
        liveWaveform += (min(1,max(0,targetLiveWaveform))-liveWaveform)*(1-exp(-dt*5))
        flashFactor += (min(Self.maximumFlashFactor,max(0,targetFlashFactor))-flashFactor)*(1-exp(-dt*5))
        speechTime += Self.fixedStepSeconds
        speechHistoryCursor = (speechHistoryCursor+1)%Self.speechHistorySamples
        speechHistory[speechHistoryCursor] = voice
        let finished = !targetConnected || targetSpeechSessionActive == false
        if finished && previousSpeechSessionActive != false {
            speechHistory = [SIMD2<Float>](repeating: .zero,count: Self.speechHistorySamples)
        }
        previousSpeechSessionActive = finished ? false : targetSpeechSessionActive
        // Keep phrase history during pauses, but bypass that hold when the
        // speech engine finishes or Stop is pressed. Release 90% in ~190 ms.
        let recent = speechHistory.reduce(Float(0)) { $0+$1.x }/Float(Self.speechHistorySamples)
        let presence: Float = finished ? 0 : min(1,max(0,(max(recent,voice.x)-0.015)/0.10))
        let release: Float = finished ? 12 : 2
        speechPresence += (presence-speechPresence)*(1-exp(-dt*(presence > speechPresence ? 4 : release)))
        let effortGap = (targetConnected ? min(1,max(0,targetActivity)) : 0) - activity
        // Small changes retain the gentle response. A larger distance from the
        // requested effort adds a temporary boost, with a soft onset and a
        // longer release so medium/large moves do not stall near their target.
        let jump = min(1, max(0, (abs(effortGap)-0.08)/0.37))
        let desiredBoost = jump*jump*(3-2*jump)
        let boostResponse: Float = desiredBoost > effortResponseBoost ? 20 : 0.8
        effortResponseBoost += (desiredBoost-effortResponseBoost) * (1-exp(-dt*boostResponse))
        // Effort itself: k 1.65 rising and 1.12 falling (0.6 s and 0.9 s time
        // constants), up to 7.6 more while boosted (the boost rises at 20/s and
        // fades at 0.8/s).
        let response: Float = (effortGap > 0 ? 1.65 : 1.12) + 6*effortResponseBoost
        activity += effortGap * (1 - exp(-dt * response))
        // Appearance and tuning follow their targets: dark mode ~0.17 s (k 6),
        // ring/disc shape ~0.5 s (k 2.1), density and idle speed ~0.33 s (k 3),
        // size, trails and the snow's saturation ~0.25 s (k 4), an accent's
        // share ~0.33 s (k 3).
        dark += (targetDark - dark) * (1 - exp(-dt * 6))
        disc += (targetDisc - disc) * (1 - exp(-dt * 2.1))
        density += (min(2, max(Self.minimumDensity, targetDensity)) - density) * (1 - exp(-dt * 3))
        particleSize += (min(20, max(0.5, targetSize)) - particleSize) * (1 - exp(-dt * 4))
        idleSpeed += (min(Self.maximumIdleSpeed, max(0.5, targetIdleSpeed)) - idleSpeed) * (1 - exp(-dt * 3))
        trailLength += (min(1, max(0, targetTrailLength)) - trailLength) * (1 - exp(-dt * 4))
        snowSaturation += (min(1, max(0, targetSnowSaturation)) - snowSaturation) * (1 - exp(-dt * 4))
        speakingTrailLength += (min(1,max(0,targetSpeakingTrailLength))-speakingTrailLength)*(1-exp(-dt*4))
        // An accent whose hue or share is not finite is none.
        var accentTarget: Float = 0
        if let accent = targetAccent, let hue = ContextParticles.wrappedHue(accent.hue), accent.share.isFinite {
            accentHue = hue
            accentTarget = min(1, max(0, accent.share))
        }
        accentShare += (accentTarget - accentShare) * (1 - exp(-dt * 3))
        // Integrate orientation instead of multiplying elapsed time by effort:
        // changing the slider changes angular speed without jumping the planes.
        let spin = min(1, max(0, (activity-0.15)/0.75))
        let strength = spin*spin*(3-2*spin)
        let t = simulationTime
        let angularVelocity = SIMD3<Float>(Float(0.64+0.16*sin(t*0.13)),
                                           Float(0.24*sin(t*0.11)),
                                           Float(0.85+0.14*sin(t*0.17))) * (0.14*strength)
        let angularSpeed = length(angularVelocity)
        if angularSpeed > 0.000001 {
            let turn = simd_quatf(angle: angularSpeed*dt, axis: angularVelocity/angularSpeed)
            ringOrientation = (turn*ringOrientation).normalized
        }
        // Up to 0.14 rad/s at full spin (from 15% to 90% effort), wandering
        // slowly in direction. As activity subsides, settle back into the
        // familiar edge-on idle cloud (k up to 0.8, ~1.3 s).
        let rest = min(1, max(0, (0.15-activity)/0.12))
        if rest > 0 {
            ringOrientation = simd_slerp(ringOrientation,
                simd_quatf(angle: 0, axis: SIMD3<Float>(0,1,0)), 1-exp(-dt*0.8*rest)).normalized
        }
        historyCursor = (historyCursor + 1) % UInt32(Self.historySamples)
        simulationTime += Self.fixedStepSeconds
        flowTime += Self.fixedStepSeconds * Double(clockRate ?? motionRate)
        // The simulation does not depend on the viewport; 960 x 960 only fills
        // the viewport fields the compute kernels never read.
        var u = uniforms(size: CGSize(width: 960, height: 960), clockRate: clockRate)
        let stepSlots = advanceContexts(command: command, uniforms: &u)
        guard let integrate = command.makeComputeCommandEncoder() else { return }
        integrate.label = "Advect in organic currents"
        integrate.setBuffer(particles, offset: 0, index: 0)
        integrate.setBuffer(scratch, offset: 0, index: 1)
        integrate.setBuffer(history, offset: 0, index: 3)
        integrate.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 2)
        speechHistory.withUnsafeBytes { integrate.setBytes($0.baseAddress!, length: $0.count, index: 4) }
        let waveform = targetSpeechWaveform.count == SpeechEnvelope.waveformSamples ? targetSpeechWaveform : [SIMD2<Float>](repeating: .zero,count: SpeechEnvelope.waveformSamples)
        waveform.withUnsafeBytes { integrate.setBytes($0.baseAddress!, length: $0.count, index: 5) }
        integrate.setBuffer(fragmentState, offset: 0, index: 6)
        integrate.setBuffer(contextBodies, offset: 0, index: 7)
        let slots = stepSlots
        slots.withUnsafeBytes { integrate.setBytes($0.baseAddress!, length: $0.count, index: 8) }
        integrate.setBuffer(recruitCounts, offset: 0, index: 9)
        dispatch(integrate, integratePipeline)
        integrate.endEncoding()

        // Collisions only run above COLLISION_ACTIVITY, where the shader's
        // smoothstep(COLLISION_ACTIVITY, 0.99, effort) starts to give them strength.
        if activity > Self.collisionActivity && targetConnected {
            if let clear = command.makeBlitCommandEncoder() {
                clear.fill(buffer: gridCounts, range: 0..<gridCounts.length, value: 0)
                clear.endEncoding()
            }
            if let grid = command.makeComputeCommandEncoder() {
                grid.label = "Build collision neighborhood grid"
                grid.setBuffer(scratch, offset: 0, index: 0)
                grid.setBuffer(gridCounts, offset: 0, index: 1)
                grid.setBuffer(gridIndices, offset: 0, index: 2)
                grid.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 3)
                dispatch(grid, gridPipeline)
                grid.endEncoding()
            }
            if let collision = command.makeComputeCommandEncoder() {
                collision.label = "Resolve crossing-current collisions"
                collision.setBuffer(scratch, offset: 0, index: 0)
                collision.setBuffer(particles, offset: 0, index: 1)
                collision.setBuffer(gridCounts, offset: 0, index: 2)
                collision.setBuffer(gridIndices, offset: 0, index: 3)
                collision.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 4)
                dispatch(collision, collisionPipeline)
                collision.endEncoding()
            }
        } else {
            swap(&particles, &scratch)
        }
    }

    /// Move the large context particles and prepare this step's slots. Returns
    /// the slots for integration, with recruit gates set only on a breakup's first step.
    private func advanceContexts(command: MTLCommandBuffer, uniforms u: inout Uniforms) -> [ContextSlot] {
        contexts.advance(dt: Self.fixedStep, now: simulationTime, flowFullness: u.motion.z, rate: u.motion.y)
        let admitted = min(Float(Self.particleCount), max(10, density*Self.baseParticleCount))
        let fullness = min(1, max(0, (activity-0.02)/0.68))
        // Mirrors the shader's main-stream admission (densityAdmission and the
        // ring split in initializeParticles): roughly how many stream particles
        // are visible, so the recruit gate asks for about three candidates per
        // wanted fragment. Keep in step with the shader if either changes.
        let mainStream = admitted*Float(Self.mainStreamParticles)/Self.baseParticleCount*(0.33+0.67*fullness*fullness*(3-2*fullness))
        let (slots, recruiting) = contexts.takeSlots(now: simulationTime, visibleStream: mainStream)
        contextSlots = slots
        if !recruiting.isEmpty, let clear = command.makeBlitCommandEncoder() {
            for slot in recruiting { clear.fill(buffer: recruitCounts, range: slot*4..<slot*4+4, value: 0) }
            clear.endEncoding()
        }
        if contexts.isVisible, let motion = command.makeComputeCommandEncoder() {
            motion.label = "Move context particles"
            motion.setComputePipelineState(contextMotionPipeline)
            motion.setBuffer(contextBodies, offset: 0, index: 0)
            motion.setBuffer(contextHistory, offset: 0, index: 3)
            motion.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            let gpuSlots = slots
            gpuSlots.withUnsafeBytes { motion.setBytes($0.baseAddress!, length: $0.count, index: 2) }
            motion.dispatchThreads(MTLSize(width: ContextParticles.slotCount, height: 1, depth: 1),
                                   threadsPerThreadgroup: MTLSize(width: ContextParticles.slotCount, height: 1, depth: 1))
            motion.endEncoding()
        }
        return slots
    }

    private func encodeParticles(_ encoder: MTLRenderCommandEncoder, uniforms: Uniforms) {
        var u = uniforms
        encoder.setFragmentBytes(&u,length: MemoryLayout<Uniforms>.stride,index: 0)
        speechHistory.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length: $0.count,index: 3) }
        encoder.setVertexBuffer(fragmentState,offset: 0,index: 4)
        if u.controls.z > 0.0005 || contexts.fragmentsActive(at: simulationTime) {
            encoder.setRenderPipelineState(trailPipeline)
            encoder.setVertexBuffer(particles,offset: 0,index: 0)
            encoder.setVertexBytes(&u,length: MemoryLayout<Uniforms>.stride,index: 1)
            encoder.setVertexBuffer(history,offset: 0,index: 2)
            encoder.drawPrimitives(type: .triangleStrip,vertexStart: 0,
                                   vertexCount: (Self.trailSegments+1)*2,instanceCount: Self.particleCount)
        }
        encoder.setRenderPipelineState(particlePipeline)
        encoder.setVertexBuffer(particles,offset: 0,index: 0)
        encoder.setVertexBytes(&u,length: MemoryLayout<Uniforms>.stride,index: 1)
        encoder.drawPrimitives(type: .triangle,vertexStart: 0,vertexCount: 6,instanceCount: Self.particleCount)
        if contexts.isVisible {
            let slots = contextSlots
            slots.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length: $0.count,index: 2) }
            let shapes = contexts.hasRingOrRipple
            encoder.setVertexBuffer(contextBodies,offset: 0,index: 0)
            if u.controls.z > 0.0005 {
                encoder.setRenderPipelineState(shapes ? contextShapesTrailPipeline : contextTrailPipeline)
                encoder.setVertexBuffer(contextHistory,offset: 0,index: 3)
                encoder.drawPrimitives(type: .triangleStrip,vertexStart: 0,
                                       vertexCount: (Self.trailSegments+1)*2,instanceCount: ContextParticles.slotCount)
            }
            encoder.setRenderPipelineState(shapes ? contextShapesPipeline : contextPipeline)
            encoder.drawPrimitives(type: .triangle,vertexStart: 0,vertexCount: 6,instanceCount: ContextParticles.slotCount)
        }
        let followers = followerDots()
        if !followers.isEmpty {
            encoder.setRenderPipelineState(followerPipeline)
            encoder.setVertexBuffer(contextBodies,offset: 0,index: 0)
            encoder.setVertexBytes(&u,length: MemoryLayout<Uniforms>.stride,index: 1)
            let slots = contextSlots
            slots.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length: $0.count,index: 2) }
            encoder.setVertexBuffer(contextHistory,offset: 0,index: 3)
            followers.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length: $0.count,index: 4) }
            encoder.drawPrimitives(type: .triangle,vertexStart: 0,vertexCount: 6,instanceCount: followers.count)
        }
        let ripples = wideRipples()
        if !ripples.isEmpty {
            encoder.setRenderPipelineState(wideRipplePipeline)
            encoder.setVertexBuffer(contextBodies,offset: 0,index: 0)
            encoder.setVertexBytes(&u,length: MemoryLayout<Uniforms>.stride,index: 1)
            ripples.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length: $0.count,index: 2) }
            encoder.drawPrimitives(type: .triangle,vertexStart: 0,vertexCount: 6,instanceCount: ripples.count)
        }
    }

    /// The followers to draw now, as the shader's Follower takes them: the
    /// particle's slot, the follower's place behind it (0 the nearest), how
    /// much it shows (eased in and out), and its hue. At most four for each
    /// of the six particles.
    func followerDots() -> [SIMD4<Float>] {
        var dots: [SIMD4<Float>] = []
        for entry in contexts.entries {
            guard let slot = entry.slot else { continue }
            for place in 0..<SnowGlobeContextItem.Followers.maxCount where entry.followers[place] > 0 {
                let shown = entry.followers[place]
                dots.append(SIMD4(Float(slot), Float(place), shown*shown*(3-2*shown), entry.followerHue))
            }
        }
        return dots
    }

    /// The flurries' ripples to draw now, as the shader's WideRipple takes
    /// them: the slot of the particle each leaves from (-1 for the middle of
    /// the globe), its phase from 0 to 1, and its hue. One that leaves from
    /// an item without a particle is left out until the item has one.
    func wideRipples() -> [SIMD4<Float>] {
        flurries.ripples(at: simulationTime).compactMap { ripple in
            var slot: Float = -1
            if case .item(let id) = ripple.origin {
                guard let found = contexts.entries.first(where: { $0.id == id })?.slot else { return nil }
                slot = Float(found)
            }
            let phase = (simulationTime-ripple.start)/SnowGlobeFlurry.rippleDuration
            return SIMD4(slot, Float(phase), ripple.hue, 0)
        }
    }

    private func backdropTexture(command: MTLCommandBuffer) -> (MTLTexture, CGRect)? {
        guard transparentBackground, let frame = glassBackdrop?.snapshot(), let cache = textureCache else { return nil }
        var wrapped: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(nil,cache,frame.buffer,nil,.bgra8Unorm_srgb,
            CVPixelBufferGetWidth(frame.buffer),CVPixelBufferGetHeight(frame.buffer),0,&wrapped)
        guard status == kCVReturnSuccess, let wrapped, let texture = CVMetalTextureGetTexture(wrapped) else { return nil }
        // The capture producer can replace its mailbox while this frame is in
        // flight. The handler only keeps both alive until the GPU is done; it
        // never touches them, so passing them to its thread is safe.
        nonisolated(unsafe) let keepAlive = (frame.buffer, wrapped)
        command.addCompletedHandler { _ in withExtendedLifetime(keepAlive) {} }
        return (texture,frame.viewport)
    }

    func render(command: MTLCommandBuffer, texture: MTLTexture, scale: Float, edr: Float,
                trailOverride: Float? = nil, sparkleOverride: Float? = nil, flashOverride: Float? = nil,
                glassOverride: Float? = nil) {
        var u = uniforms(size: CGSize(width: texture.width,height: texture.height),scale: scale,edr: edr)
        if let trailOverride { u.controls.z = min(1,max(0,trailOverride)) }
        if let sparkleOverride { u.controls.w = min(1,max(0,sparkleOverride)) }
        if let flashOverride { u.speechLight.x = min(Self.maximumFlashFactor,max(0,flashOverride)) }
        if let glassOverride { u.optics.x = min(1,max(0,glassOverride)) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        if cloud {
            // Black, then the snow. There is no glass to draw first and none
            // to refract the picture afterwards.
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,1)
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.label = "The cloud — particles alone on black"
            encodeParticles(encoder,uniforms: u)
            encoder.endEncoding()
            return
        }
        if u.optics.x < 0.0001 && u.optics.y >= 1 {
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.label = "Glass and particles — original optical path"
            encoder.setRenderPipelineState(globePipeline)
            encoder.setFragmentBytes(&u,length: MemoryLayout<Uniforms>.stride,index: 0)
            encoder.drawPrimitives(type: .triangle,vertexStart: 0,vertexCount: 3)
            encodeParticles(encoder,uniforms: u)
            encoder.endEncoding()
            return
        }
        if sceneTexture?.width != texture.width || sceneTexture?.height != texture.height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                width: texture.width,height: texture.height,mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget,.shaderRead]
            sceneTexture = device.makeTexture(descriptor: descriptor)
            sceneTexture?.label = "Particles before glass refraction"
        }
        guard let sceneTexture else { return }
        let scenePass = MTLRenderPassDescriptor()
        scenePass.colorAttachments[0].texture = sceneTexture
        scenePass.colorAttachments[0].loadAction = .clear
        scenePass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
        scenePass.colorAttachments[0].storeAction = .store
        guard let particlesEncoder = command.makeRenderCommandEncoder(descriptor: scenePass) else { return }
        particlesEncoder.label = "Particles and trails inside the glass"
        encodeParticles(particlesEncoder,uniforms: u)
        particlesEncoder.endEncoding()
        let backdrop = u.optics.x > 0.0001 ? backdropTexture(command: command) : nil
        if let (_,rect) = backdrop {
            u.optics.z = 1
            u.backdropUV = SIMD4(Float(rect.minX),Float(rect.minY),Float(rect.width),Float(rect.height))
        }
        guard let lens = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        lens.label = "Refract the globe and live backdrop through curved glass"
        lens.setRenderPipelineState(lensPipeline)
        lens.setFragmentBytes(&u,length: MemoryLayout<Uniforms>.stride,index: 0)
        lens.setFragmentTexture(sceneTexture,index: 0)
        lens.setFragmentTexture(backdrop?.0 ?? sceneTexture,index: 1)
        lens.drawPrimitives(type: .triangle,vertexStart: 0,vertexCount: 3)
        lens.endEncoding()
    }

    /// Seconds of drawing time since the previous frame, capped at 1/15 s (eight
    /// simulation steps) so a slow frame cannot cause a catch-up burst. That
    /// cap covers the lowest allowed drawing rate: 30 fps needs four steps.
    func frameElapsed(at now: CFTimeInterval) -> Double {
        let elapsed = lastTime == 0 ? Double(Self.fixedStep) : min(now-lastTime, 1.0/15.0)
        lastTime = now
        return elapsed
    }

    /// Run the fixed 120 Hz steps that `elapsed` seconds of drawing call for, at
    /// most eight. A lower drawing rate takes more steps per frame, so nothing
    /// moves faster or slower. Returns the number of steps taken.
    @discardableResult
    func simulate(elapsed: Double, command: MTLCommandBuffer) -> Int {
        accumulator += elapsed
        var steps = 0
        while accumulator >= Double(Self.fixedStep) && steps < 8 {
            step(command: command)
            accumulator -= Double(Self.fixedStep)
            steps += 1
        }
        checkForRest(after: steps)
        return steps
    }

    /// The drawing rate asked of MetalKit: the host's preference, at least the
    /// minimum, never above what the display can show. MetalKit then picks the
    /// nearest rate the display supports, so this is not a strict cap.
    nonisolated static func frameRate(display: Int, preferred: Int?) -> Int {
        min(display, max(SnowGlobeConfiguration.minimumFramesPerSecond, preferred ?? display))
    }

    /// Forget the previous frame's time. Called when drawing resumes after a
    /// pause, so the first frame takes one step instead of catching up.
    func resetFrameClock() {
        lastTime = 0
        accumulator = 0
    }

    #if os(macOS)
    /// The window position wanted by a drag, applied by the next frame.
    @MainActor
    final class DragPresentation {
        weak var window: NSWindow?
        weak var view: MTKView?
        var pendingOrigin: NSPoint?
        /// End after the next frame (the mouse was released).
        var finishAfterFrame = false
        let previousTransactionMode: Bool
        init(window: NSWindow, view: MTKView) {
            self.window = window
            self.view = view
            previousTransactionMode = view.presentsWithTransaction
        }
    }

    var isDragPresenting: Bool { dragPresentation != nil }

    /// Whether moving the window would move the snow (window inertia is on).
    var respondsToWindowMotion: Bool { motionInput != nil && motionSensitivity > 0 }

    /// Start presenting a drag of `window`: each frame moves the window to the
    /// latest wanted origin and presents its image in the same Core Animation
    /// transaction, so the refracted desktop never lags the window. Returns
    /// false (move the window directly) if the view is not drawing.
    func beginDragPresentation(in window: NSWindow, view: MTKView) -> Bool {
        endDragPresentation()
        guard !view.isPaused, view.window === window else { return false }
        dragPresentation = DragPresentation(window: window, view: view)
        view.presentsWithTransaction = true
        return true
    }

    func endDragPresentation() {
        guard let drag = dragPresentation else { return }
        dragPresentation = nil
        if let view = drag.view { view.presentsWithTransaction = drag.previousTransactionMode }
        if let origin = drag.pendingOrigin { drag.window?.setFrameOrigin(origin) }
    }
    #endif

    func draw(in view: MTKView) {
        #if os(macOS)
        // A drag of another window (the view moved) ends here.
        if let drag = dragPresentation, drag.window !== view.window { endDragPresentation() }
        #endif
        let now = CACurrentMediaTime()
        let elapsed = frameElapsed(at: now)
        guard view.drawableSize.width > 0, view.drawableSize.height > 0,
              inFlight.wait(timeout: .now()) == .success else { return }
        guard let drawable = view.currentDrawable, let command = queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }
        #if os(macOS)
        // Move the window inside the transaction that presents this frame. The
        // drawable is already acquired: waiting for one after moving would show
        // the previous lens image at the new position.
        let drag = dragPresentation
        if let drag {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let origin = drag.pendingOrigin {
                drag.pendingOrigin = nil
                drag.window?.setFrameOrigin(origin)
            }
        }
        defer {
            if let drag {
                CATransaction.commit()
                if drag.finishAfterFrame { endDragPresentation() }
            }
        }
        #endif
        let semaphore = inFlight
        command.addCompletedHandler { buffer in
            if let error = buffer.error { NSLog("Metal frame failed: %@", error.localizedDescription) }
            semaphore.signal()
        }
        if tracksPresentation {
            // presentedTime is zero for a frame that never reached a screen.
            let record = presentation
            record.frameDrawn()
            drawable.addPresentedHandler { shown in
                if shown.presentedTime > 0 {
                    record.frameShown(at: CACurrentMediaTime())
                } else {
                    record.frameNotShown()
                }
            }
        }
        if let speechMeter {
            let snapshot = speechMeter.snapshot()
            targetSpeech = snapshot.level
            targetSpeechWaveform = snapshot.waveform
            targetSpeechSessionActive = snapshot.sessionActive
        }
        #if os(macOS)
        var windowAcceleration = SIMD3<Float>.zero
        if motionInput != nil, let window = view.window {
            windowAcceleration = windowMotion.sample(
                position: GlobeWindowMotion.position(of: window.frame),
                radius: Double(min(view.bounds.width, view.bounds.height)) * Double(Self.globeRadiusFraction * drawingScale),
                window: window.windowNumber, at: now)
        }
        sampleMotion(at: now, windowAcceleration: windowAcceleration)
        #else
        sampleMotion(at: now)
        #endif
        simulate(elapsed: elapsed, command: command)
        #if os(macOS)
        let screen = view.window?.screen ?? NSScreen.main
        let available = Float(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
        let scale = Float(view.window?.backingScaleFactor ?? 2)
        let refreshRate = screen?.maximumFramesPerSecond ?? 120
        #else
        let screen = view.window?.windowScene?.screen ?? UIScreen.main
        let available = Float(screen.currentEDRHeadroom)
        let scale = Float(view.contentScaleFactor)
        let refreshRate = screen.maximumFramesPerSecond
        #endif
        // Follow the actual available headroom, which can change with brightness
        // and power conditions. SDR displays remain a supported fallback.
        headroom += (max(1,available)-headroom)*Float(1-exp(-elapsed*2))
        // Set only on change, so a host that adjusts the view itself is not
        // fought on every frame.
        let frameRate = Self.frameRate(display: refreshRate, preferred: preferredFramesPerSecond)
        if view.preferredFramesPerSecond != frameRate { view.preferredFramesPerSecond = frameRate }
        render(command: command, texture: drawable.texture, scale: scale, edr: headroom)
        if view.presentsWithTransaction {
            // A floating drag presents its new position and refracted backdrop
            // together. Core Animation requires direct drawable presentation
            // after scheduling; command.present would present asynchronously.
            command.commit()
            command.waitUntilScheduled()
            drawable.present()
        } else {
            command.present(drawable)
            command.commit()
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { wake() }

    // MARK: Resting while nothing changes

    /// Everything the host can change that would alter the picture. A rest
    /// lasts while these stay as they were when it began.
    private struct RestInputs: Equatable {
        var connected: Bool
        var activity, dark, disc, density, size, idleSpeed, trailLength, speakingTrailLength, snowSaturation: Float
        var flashFactor, speechExpression, liveWaveform, glassEffect, opacity, motionSensitivity: Float
        var transparentBackground: Bool
        var cloud: Bool
        var cloudScale, cloudFadeStart: Float
        var contextItems: [SnowGlobeContextItem]
        var flurries: [SnowGlobeFlurry]
        var accent: SnowGlobeAccent?
        var speechMeter: ObjectIdentifier?, motion: ObjectIdentifier?, backdrop: ObjectIdentifier?
    }

    private var currentRestInputs: RestInputs {
        RestInputs(connected: targetConnected, activity: targetActivity, dark: targetDark, disc: targetDisc,
                   density: targetDensity, size: targetSize, idleSpeed: targetIdleSpeed, trailLength: targetTrailLength,
                   speakingTrailLength: targetSpeakingTrailLength, snowSaturation: targetSnowSaturation,
                   flashFactor: targetFlashFactor,
                   speechExpression: targetSpeechExpression, liveWaveform: targetLiveWaveform,
                   glassEffect: targetGlassEffect, opacity: opacity, motionSensitivity: motionSensitivity,
                   transparentBackground: transparentBackground, cloud: cloud, cloudScale: cloudScale,
                   cloudFadeStart: cloudFadeStart, contextItems: targetContextItems, flurries: targetFlurries,
                   accent: targetAccent,
                   speechMeter: speechMeter.map(ObjectIdentifier.init), motion: motionInput.map(ObjectIdentifier.init),
                   backdrop: glassBackdrop.map(ObjectIdentifier.init))
    }

    /// End a rest: the next frame draws again and takes one step.
    func wake() {
        guard isResting else { return }
        isResting = false
        restCandidate = false
        stepsSinceRestCheck = 0
        resetFrameClock()
        onRestChange?()
    }

    /// End a rest if any input changed since it began. Returns true if it woke.
    @discardableResult
    func wakeIfInputsChanged() -> Bool {
        guard isResting, currentRestInputs != restInputs else { return false }
        wake()
        return true
    }

    /// Called a few times a second while resting: inputs that arrive without a
    /// SwiftUI update (speech audio, physical motion) also end the rest.
    @discardableResult
    func wakeIfLiveInputArrived(at now: CFTimeInterval) -> Bool {
        guard isResting else { return false }
        let speaking = speechMeter.map { meter -> Bool in
            let snapshot = meter.snapshot()
            return snapshot.sessionActive == true || simd_reduce_max(snapshot.level) > 0.001
        } ?? false
        let motion = motionInput?.snapshot(at: now)
        // A push, or a new gravity direction (a tilted device), moves the bed.
        let moved = motionSensitivity > 0 && motion.map {
            simd_length($0.acceleration) > 0.001 || simd_distance($0.gravity, restGravity ?? $0.gravity) > 0.01
        } ?? false
        guard speaking || moved || wakeIfInputsChanged() else { return false }
        wake()
        return true
    }

    /// Twice a second of simulation, look for a settled, unchanging scene; two
    /// such checks in a row (the GPU may still be finishing a step) under the
    /// same gravity begin a rest. A bed that settled under another gravity is
    /// not settled under this one, so after a change the check counts as a first.
    private func checkForRest(after steps: Int) {
        guard !isResting, steps > 0 else { return }
        #if os(macOS)
        // Never during a drag: the window moves only inside draw(in:).
        guard dragPresentation == nil else { restCandidate = false; return }
        #endif
        stepsSinceRestCheck += steps
        guard stepsSinceRestCheck >= 60 else { return }
        stepsSinceRestCheck = 0
        guard sceneIsSettled() else { restCandidate = false; return }
        let gravity = motionInput?.snapshot(at: CACurrentMediaTime()).gravity
        // With motion off the simulation keeps straight down whatever the reading.
        let simulatedGravity = motionSensitivity > 0 ? gravity : nil
        if restCandidate && Self.sameGravity(simulatedGravity, restCandidateGravity) {
            isResting = true
            restInputs = currentRestInputs
            restGravity = gravity
            onRestChange?()
        } else {
            restCandidate = true
            restCandidateGravity = simulatedGravity
        }
    }

    /// Whether two gravity readings are the same down direction, as
    /// `wakeIfLiveInputArrived` judges a change (a distance over 0.01).
    private static func sameGravity(_ a: SIMD3<Float>?, _ b: SIMD3<Float>?) -> Bool {
        switch (a, b) {
        case let (a?, b?): return simd_distance(a, b) <= 0.01
        case (nil, nil): return true
        default: return false
        }
    }

    /// Disconnected, every visible grain asleep on the bed with its glow gone,
    /// and nothing easing or arriving that would change the picture.
    ///
    /// The grain scan reads `particles` without waiting for the GPU, so with
    /// frames in flight it may see each grain, even each field, as it was at
    /// any recent step. In the state the guard allows (disconnected, so no
    /// collisions; nothing shaking, easing or breaking up) a grain only goes
    /// from moving to asleep and from bright to dark, so a stale read can only
    /// delay a rest. The one exception: a grain that fell asleep within 0.012
    /// radii of its bed and woke again at the next step can be read as asleep.
    /// A rest needs two passing checks 60 steps apart, so at worst such a
    /// grain (slow, dark, within 0.012 radii of its place) rests a moment
    /// early. If a grain is ever seen frozen mid-air or glowing, read a settled
    /// flag written by a completed command buffer on a later frame; never wait
    /// for the GPU on every frame.
    private func sceneIsSettled() -> Bool {
        let near: (Float, Float) -> Bool = { abs($0-$1) < 0.001 }
        guard !targetConnected, connection < 0.001, activity < 0.001,
              speechPresence < 0.001, speechLevel < 0.001, speechFlashLevel < 0.001,
              targetSpeech == .zero, targetSpeechSessionActive != true,
              agitation < 0.001, simd_length(physicalAcceleration) < 0.001,
              contexts.entries.isEmpty, !contexts.fragmentsActive(at: simulationTime),
              !flurries.isRunning(at: simulationTime),
              // A live desktop backdrop does not prevent a rest: the desktop
              // capture stops while the globe rests (GlassBackdrop.isDrawn) and
              // lets go of its last image soon after; the resting globe keeps
              // the picture it last drew.
              near(dark, targetDark), near(disc, targetDisc),
              near(density, min(2, max(Self.minimumDensity, targetDensity))),
              near(particleSize, min(20, max(0.5, targetSize))),
              near(trailLength, min(1, max(0, targetTrailLength))),
              near(snowSaturation, min(1, max(0, targetSnowSaturation))),
              near(glassEffect, min(1, max(0, targetGlassEffect))),
              near(flashFactor, min(Self.maximumFlashFactor, max(0, targetFlashFactor))),
              near(speechExpression, min(2, max(0, targetSpeechExpression))),
              near(liveWaveform, min(1, max(0, targetLiveWaveform))) else { return false }
        let data = particles.contents().bindMemory(to: Particle.self, capacity: Self.particleCount)
        for id in 0..<Self.particleCount where data[id].position.w > 0.01 {
            if data[id].appearance.w > -50 || data[id].appearance.y > 0.002 { return false }
        }
        return true
    }
}
