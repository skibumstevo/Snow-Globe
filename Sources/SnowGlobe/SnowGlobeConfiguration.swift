import Foundation

/// Appearance and motion controls shared by every Snow Globe consumer.
/// Motion and optical strength ease into new values; glass opacity responds immediately.
public struct SnowGlobeConfiguration: Equatable, Sendable {
    public enum Appearance: String, CaseIterable, Sendable { case dark, light, automatic }
    public enum Shape: String, CaseIterable, Sendable { case disc, ring }
    public enum SpeechMode: String, CaseIterable, Sendable { case live, flowing }
    /// How the snow is presented.
    public enum Presentation: String, CaseIterable, Sendable {
        /// Inside its glass sphere (the default).
        case globe
        /// The snow alone on black: no glass, no rim and no edge. Nothing is
        /// cut off where the sphere would be; the snow's outline fades into
        /// the black instead (see `cloudFadeStart`), and `cloudScale` can make
        /// it larger than its view. Meant for filling a screen, as a screen
        /// saver does. The cloud is always drawn as in the dark appearance on
        /// an opaque black background: `appearance`, `transparentBackground`,
        /// `glassEffect` and `opacity` do not apply to it.
        case cloud
    }

    /// The settings established in the sample app, including live speech with no trails.
    public static let `default` = SnowGlobeConfiguration()
    // The accepted ranges; `normalized` clamps every value into them (and
    // replaces NaN or infinity with the default) before the renderer sees it.
    /// Visible particles at full effort.
    public static let particleCountRange = 10...33_600
    /// Particle size multiplier (1 = the original size).
    public static let particleSizeRange: ClosedRange<Float> = 0.5...20
    /// Idle movement speed multiplier (1 = the original idle pace).
    public static let idleSpeedRange: ClosedRange<Float> = 0.5...4
    /// Trail length, 0 off to 1 longest.
    public static let trailLengthRange: ClosedRange<Float> = 0...1
    /// How strongly speech moves and lights the particles (1 = standard).
    public static let speechExpressionRange: ClosedRange<Float> = 0...2
    /// Speech light gain; above 1 uses the display's EDR headroom.
    public static let flashFactorRange: ClosedRange<Float> = 0...8
    /// Optical refraction strength of the glass.
    public static let glassEffectRange: ClosedRange<Float> = 0...1
    /// Gain for physical movement (window drags, device motion); 0 disables it.
    public static let motionSensitivityRange: ClosedRange<Float> = 0...2
    /// The lowest drawing rate allowed. The simulation keeps its fixed 120 Hz
    /// step at any rate; at 30 fps each frame catches up four steps.
    public static let minimumFramesPerSecond = 30
    /// The cloud's size relative to the globe's (1 = the globe's size).
    public static let cloudScaleRange: ClosedRange<Float> = 0.5...4
    /// Where the cloud's outline starts to fade, as a fraction of its radius.
    public static let cloudFadeStartRange: ClosedRange<Float> = 0...0.9
    /// Saturation multiplier for the snow's own colors (1 = the original colors).
    public static let snowSaturationRange: ClosedRange<Float> = 0...1

    /// Physical movement gain when a GlobeMotion input is supplied. Zero disables it.
    public var motionSensitivity: Float
    /// Dark or light glass; automatic follows the system appearance.
    public var appearance: Appearance
    /// The container is always a sphere; this selects the internal particle distribution.
    public var shape: Shape
    /// Maximum visible population at full effort. Idle admits a smaller population.
    public var particleCount: Int
    /// Particle size multiplier (1 = the original size), see `particleSizeRange`.
    public var particleSize: Float
    /// Idle movement speed multiplier (1 = the original idle pace), see `idleSpeedRange`.
    public var idleSpeed: Float
    /// Normal trail length, where 0 is off and 1 is the longest trail.
    public var trailLength: Float
    /// Used in flowing speech mode. Live waveform always forces trails to zero.
    public var speakingTrailLength: Float
    /// How strongly speech moves and lights the particles: 0 keeps the voice
    /// audible with no speech animation, 1 is standard, up to 2.
    public var speechExpression: Float
    /// Live: particles trace the latest half second of the waveform (no trails).
    /// Flowing: the speech envelope circulates with the stream.
    public var speechMode: SpeechMode
    /// Voice lighting gain. Values above 1 use available display EDR headroom.
    public var flashFactor: Float
    /// Clear pixels outside the sphere for overlays and borderless windows.
    public var transparentBackground: Bool
    /// Optical refraction through the curved glass. Zero restores the original image.
    public var glassEffect: Float
    /// Opacity of the glass body only, independent of optical strength.
    /// Zero makes the glass clear; particles and trails retain their own opacity.
    public var opacity: Float
    /// Preferred drawing rate in frames per second; nil draws at the display's
    /// maximum rate. Lowering it saves power without changing how fast
    /// anything moves. Values below `minimumFramesPerSecond` are raised to it,
    /// and the display's maximum still applies. It is a preference, not a
    /// strict cap: MetalKit draws at a rate as close to it as the display
    /// allows, usually the display's refresh rate divided by a whole number,
    /// so a value such as 50 on a 60 Hz display can draw at 60.
    public var preferredFramesPerSecond: Int?
    /// The glass globe, or the snow alone on black (see `Presentation`).
    public var presentation: Presentation
    /// Cloud only: its size relative to the globe's. At 1 the cloud is as
    /// large as the globe would be, 89% of the view's shorter side across;
    /// about 1.12 reaches the view's shorter edges, and larger values run
    /// off them. See `cloudScaleRange`.
    public var cloudScale: Float
    /// Cloud only: where its outline starts to fade, as a fraction of its
    /// radius measured on screen. Inside it the snow is untouched; from there
    /// it dims smoothly, and it is gone just inside where the glass would
    /// be, so no rim shows. Lower values give a longer, softer fade.
    /// See `cloudFadeStartRange`.
    public var cloudFadeStart: Float
    /// How strongly the snow's own colors show: 1 is the original colors,
    /// 0 leaves every grain the snow's white whatever the effort; between the
    /// two each grain's color is turned part of the way toward that white.
    /// Large particles, the fragments of a breakup and flurries keep their
    /// colors.
    /// See `snowSaturationRange`.
    public var snowSaturation: Float

    public init(appearance: Appearance = .dark, shape: Shape = .disc,
                particleCount: Int = 10_000, particleSize: Float = 1.75,
                idleSpeed: Float = 4, trailLength: Float = 0.30,
                speakingTrailLength: Float = 0.50, speechExpression: Float = 1,
                speechMode: SpeechMode = .live, flashFactor: Float = 3,
                transparentBackground: Bool = false, glassEffect: Float = 0.45, opacity: Float = 1,
                motionSensitivity: Float = 1, preferredFramesPerSecond: Int? = nil,
                presentation: Presentation = .globe, cloudScale: Float = 1, cloudFadeStart: Float = 0.30,
                snowSaturation: Float = 1) {
        self.motionSensitivity = motionSensitivity
        self.appearance = appearance
        self.shape = shape
        self.particleCount = particleCount
        self.particleSize = particleSize
        self.idleSpeed = idleSpeed
        self.trailLength = trailLength
        self.speakingTrailLength = speakingTrailLength
        self.speechExpression = speechExpression
        self.speechMode = speechMode
        self.flashFactor = flashFactor
        self.transparentBackground = transparentBackground
        self.glassEffect = glassEffect
        self.opacity = opacity
        self.preferredFramesPerSecond = preferredFramesPerSecond
        self.presentation = presentation
        self.cloudScale = cloudScale
        self.cloudFadeStart = cloudFadeStart
        self.snowSaturation = snowSaturation
    }

    /// Clamp at the API boundary without allowing NaN or infinity into the GPU
    /// simulation. This is the authoritative clamp; the renderer's own clamps
    /// in ParticleRenderer.step only repeat these limits.
    var normalized: Self {
        var result = self
        result.particleCount = min(Self.particleCountRange.upperBound, max(Self.particleCountRange.lowerBound, particleCount))
        result.particleSize = sanitized(particleSize, in: Self.particleSizeRange, fallback: Self.default.particleSize)
        result.idleSpeed = sanitized(idleSpeed, in: Self.idleSpeedRange, fallback: Self.default.idleSpeed)
        result.trailLength = sanitized(trailLength, in: Self.trailLengthRange, fallback: Self.default.trailLength)
        result.speakingTrailLength = sanitized(speakingTrailLength, in: Self.trailLengthRange, fallback: Self.default.speakingTrailLength)
        result.speechExpression = sanitized(speechExpression, in: Self.speechExpressionRange, fallback: Self.default.speechExpression)
        result.flashFactor = sanitized(flashFactor, in: Self.flashFactorRange, fallback: Self.default.flashFactor)
        result.glassEffect = sanitized(glassEffect, in: Self.glassEffectRange, fallback: Self.default.glassEffect)
        result.opacity = sanitized(opacity, in: 0...1, fallback: 1)
        result.motionSensitivity = sanitized(motionSensitivity, in: Self.motionSensitivityRange, fallback: 1)
        result.preferredFramesPerSecond = preferredFramesPerSecond.map { max(Self.minimumFramesPerSecond, $0) }
        result.cloudScale = sanitized(cloudScale, in: Self.cloudScaleRange, fallback: Self.default.cloudScale)
        result.cloudFadeStart = sanitized(cloudFadeStart, in: Self.cloudFadeStartRange, fallback: Self.default.cloudFadeStart)
        result.snowSaturation = sanitized(snowSaturation, in: Self.snowSaturationRange, fallback: 1)
        return result
    }
}

func sanitized(_ value: Float, in range: ClosedRange<Float>, fallback: Float) -> Float {
    value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
}
