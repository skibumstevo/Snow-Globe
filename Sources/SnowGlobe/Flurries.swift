import Foundation

/// A passing sign that something has just happened: for a few seconds part of
/// the snow takes the flurry's hue and fades back to its own color.
/// Pass the current list on every update. A flurry begins when the globe is
/// first given its name and lasts `duration`, whatever the list says
/// afterwards; a name that stays listed does not begin again. List a flurry
/// for as long as it lasts and drop it then if you like, and give no name
/// twice: a name dropped and listed again may begin again. The globe shows two
/// at a time; a third takes the older one's place. A globe made while a flurry
/// is listed begins it then. The globe considers no more than the last
/// `maxListed` flurries of a list, and none whose id is longer than
/// `maxIDLength` bytes.
public struct SnowGlobeFlurry: Identifiable, Hashable, Sendable {
    public var id: String
    /// The color the snow takes, 0 to 1 around the color wheel.
    public var hue: Float
    /// How deep the color is, from 0 (none) to 1.
    public var saturation: Float
    /// One wide ripple sent out as the flurry begins: a thin ring in a
    /// bead's shade of the flurry's hue that leaves once, widens to nine
    /// times a bead's radius over `rippleDuration` and fades as it goes, so
    /// that the moment shows by shape as well as by color. It is sent when
    /// the flurry begins and only then. `nil`, the default, sends none.
    public var ripple: Ripple?

    /// Where a flurry's ripple leaves from.
    public enum Ripple: Hashable, Sendable {
        /// The middle of the globe.
        case center
        /// The particle of the context item with this id, wherever it is
        /// as the ring widens. Nothing is drawn while that item has no
        /// particle; if it gets one before the ring is over, the ring shows
        /// from then on.
        case item(String)
    }

    /// How long a flurry's ripple takes to widen and fade, in seconds.
    public static let rippleDuration: TimeInterval = 1.6
    /// The most ripples drawn at once. A ripple begun while this many are
    /// running takes the place of the oldest.
    public static let maxRipples = 4

    /// How long a flurry lasts, in seconds, from the moment it begins.
    // The shader's FLURRY_DURATION is the same number.
    public static let duration: TimeInterval = 5
    /// The saturation of a flurry for which the host gives none.
    // The shader has no copy: it is given each flurry's own.
    public static let defaultSaturation: Float = 0.6

    public init(id: String, hue: Float, saturation: Float = defaultSaturation, ripple: Ripple? = nil) {
        self.id = id
        self.hue = hue
        self.saturation = saturation
        self.ripple = ripple
    }

    /// The most flurries of one list the globe considers: the last 16, the
    /// newest, as a list that runs from oldest to newest has them. Two are
    /// drawn at a time, the newest; 16 hold five seconds of flurries for a
    /// host that begins up to three a second. The limit keeps the flurries'
    /// bookkeeping, and the work of each frame, within a fixed bound whatever
    /// the host passes; a new list costs one comparison with the last.
    public static let maxListed = 16
    /// The longest id the globe considers, in bytes of UTF-8, as for a
    /// context item.
    public static let maxIDLength = SnowGlobeContextItem.maxIDLength

    /// What the globe considers of a host's list: its last `maxListed`
    /// flurries, less any whose id is longer than `maxIDLength`. The rest is
    /// treated as if it were not listed.
    static func considered(_ flurries: [SnowGlobeFlurry]) -> [SnowGlobeFlurry] {
        flurries.suffix(maxListed).filter { $0.id.utf8.count <= maxIDLength }
    }
}

/// CPU bookkeeping for the flurries: which names have begun, when, and which
/// two the shader draws. The color itself is drawn on the GPU (flurryAmount).
struct Flurries {
    /// One flurry that has begun.
    struct Begun: Equatable {
        let id: String
        /// 0..<1 around the color wheel.
        let hue: Float
        /// How deep its color is, 0 to 1.
        let saturation: Float
        /// The renderer's simulation time when it began.
        let start: Double
        /// Picks the set of grains that take part: 1 for a globe's first
        /// flurry, then counting up to `numberCycle` and around to 1 again.
        let number: Int
    }

    /// How many flurries the shader draws at once: Uniforms has two slots.
    static let shown = 2
    /// The shader picks a flurry's grains by hashing seed × 733 + number × 17
    /// with the grain's seed in 0..<1. Kept to 64 numbers, that argument stays
    /// below 2,048, where a float still resolves steps of 1/8,192, so the
    /// grains' seeds stay apart and each number picks a set of its own. A set
    /// comes around again only 64 flurries later, long after the last one faded.
    static let numberCycle = 64

    /// A flurry's ripple that has begun.
    struct Ripple: Equatable {
        let origin: SnowGlobeFlurry.Ripple
        /// Its flurry's hue, 0..<1.
        let hue: Float
        /// The renderer's simulation time when it began.
        let start: Double
    }

    /// Begun and not yet forgotten, oldest first: those listed, and of the
    /// others those that can still be drawn (see `forgetWhatCannotBeDrawn`).
    /// So no more than `SnowGlobeFlurry.maxListed + shown`, however the
    /// host's lists change.
    private(set) var begun: [Begun] = []
    /// The ripples begun, oldest first: at most `SnowGlobeFlurry.maxRipples`.
    /// Those that are over stay in the list until the next list is applied;
    /// `ripples(at:)` leaves them out.
    private(set) var ripples: [Ripple] = []
    private var listed = Set<String>()
    private var lastNumber = 0

    /// Apply the host's current list at simulation time `now`, as far as
    /// `SnowGlobeFlurry.considered` takes it. A name not known begins now;
    /// one that has begun and is not forgotten does not begin again.
    mutating func reconcile(_ flurries: [SnowGlobeFlurry], now: Double) {
        // What was unlisted until now and can no longer be drawn was
        // forgotten before now, so its name, listed again, begins again.
        forgetWhatCannotBeDrawn(at: now)
        let known = Set(begun.map(\.id))
        var names = Set<String>()
        for flurry in SnowGlobeFlurry.considered(flurries) {
            // A hue or saturation that is not finite is no flurry; one name
            // twice is one flurry.
            guard let hue = ContextParticles.wrappedHue(flurry.hue), flurry.saturation.isFinite,
                  names.insert(flurry.id).inserted, !known.contains(flurry.id) else { continue }
            lastNumber = lastNumber % Self.numberCycle + 1
            begun.append(Begun(id: flurry.id, hue: hue, saturation: min(1, max(0, flurry.saturation)),
                               start: now, number: lastNumber))
            if let origin = flurry.ripple { ripples.append(Ripple(origin: origin, hue: hue, start: now)) }
        }
        listed = names
        forgetWhatCannotBeDrawn(at: now)
        ripples.removeAll { Self.isOver($0, at: now) }
        ripples.removeFirst(max(0, ripples.count - SnowGlobeFlurry.maxRipples))
    }

    private static func isOver(_ ripple: Ripple, at now: Double) -> Bool {
        now >= ripple.start + SnowGlobeFlurry.rippleDuration
    }

    /// The ripples running at `now`, oldest first.
    func ripples(at now: Double) -> [Ripple] {
        ripples.filter { !Self.isOver($0, at: now) }
    }

    /// Forget each flurry that is not listed and can no longer be drawn: one
    /// that is over, or one older than `shown` others still running. Flurries
    /// are kept in the order they began, on a clock that does not go back,
    /// and all last alike, so those newer ones outlast it and it is never
    /// among the newest running again.
    private mutating func forgetWhatCannotBeDrawn(at now: Double) {
        var newerRunning = 0
        var kept: [Begun] = []
        for flurry in begun.reversed() {
            let running = !Self.isOver(flurry, at: now)
            if listed.contains(flurry.id) || (running && newerRunning < Self.shown) { kept.append(flurry) }
            if running { newerRunning += 1 }
        }
        begun = kept.reversed()
    }

    private static func isOver(_ flurry: Begun, at now: Double) -> Bool {
        now >= flurry.start + SnowGlobeFlurry.duration
    }

    /// The flurries the shader draws at `now`: the newest `shown` of those
    /// still running, oldest first.
    func drawn(at now: Double) -> [Begun] {
        var drawn: [Begun] = []
        for flurry in begun.reversed() where !Self.isOver(flurry, at: now) {
            drawn.insert(flurry, at: 0)
            if drawn.count == Self.shown { break }
        }
        return drawn
    }

    /// Whether any flurry is still running at `now`.
    func isRunning(at now: Double) -> Bool {
        begun.contains { !Self.isOver($0, at: now) }
    }

    /// The two slots of Uniforms at `now` (see olderFlurry and newerFlurry):
    /// hue, start as the shader's clock reads it, number, and 1 when in use;
    /// and the two flurries' saturations, older then newer (Uniforms.tints),
    /// 0 for an empty slot. A single flurry takes the newer slot.
    func slots(at now: Double) -> (older: SIMD4<Float>, newer: SIMD4<Float>, saturations: SIMD2<Float>) {
        let drawn = drawn(at: now)
        let slots = drawn.map { SIMD4($0.hue, ShaderClock.gpuTime($0.start), Float($0.number), 1) }
        let saturations = drawn.map(\.saturation)
        return (slots.count > 1 ? slots[0] : .zero, slots.last ?? .zero,
                SIMD2(saturations.count > 1 ? saturations[0] : 0, saturations.last ?? 0))
    }
}
