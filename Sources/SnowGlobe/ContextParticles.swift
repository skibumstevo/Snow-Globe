import Foundation
import simd

/// A file or other piece of context the host has made visible to the agent.
/// Pass the current list on every update; the globe compares it with the
/// previous list, so a rebuilt view never replays or loses an animation.
/// The globe considers no more than the first `maxListed` items of a list,
/// and no item whose id is longer than `maxIDLength` bytes.
public struct SnowGlobeContextItem: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// Attached but not yet sent: a large particle on its own ring.
        /// Removing a pending item from the list fades it out without a breakup.
        case pending
        /// Sent with the user's turn: the particle breaks up into the stream.
        /// The host may drop committed items from the list at any time afterward.
        case committed
    }
    /// How strongly a pending particle asks to be noticed.
    public enum Emphasis: Hashable, Sendable {
        /// Drawn as always.
        case normal
        /// Something waits on the user: while pending, the particle swells and
        /// shrinks slowly, about once a second.
        case attention
        /// As `.attention`, and while pending a thin ring leaves the
        /// particle's edge about every 1.2 seconds and widens as it fades, so
        /// the particle can be told from a steady one by more than its swelling.
        case attentionWithRipple
    }
    /// The shape a pending particle takes.
    public enum Form: Hashable, Sendable {
        /// The large particle, drawn as always.
        case large
        /// A small light, about half as wide as a large particle, in a
        /// lighter and brighter shade of its hue.
        case bead
        /// The large particle as an open ring: its light in a band at its
        /// edge, its middle clear.
        case ring
    }
    public var id: String
    public var state: State
    /// Defaults to `.normal`.
    public var emphasis: Emphasis
    /// The particle's hue, 0 to 1 around the color wheel. `nil`, the default,
    /// gives it the hue of the place it takes: the six places have hues spread
    /// around the wheel. A pending particle whose hue changes eases into it,
    /// so the same particle changes color; a particle that is breaking up or
    /// fading keeps the hue it had.
    public var hue: Float?
    /// Defaults to `.large`. A pending particle whose form changes eases into
    /// it, so the same particle changes size and color together; a particle
    /// that is breaking up or fading keeps the form it had.
    public var form: Form
    /// Small dots strung out behind a pending particle along the path it has
    /// just traveled, evenly spaced, one for each of `count`: a sign that
    /// shows by shape as well as by color. `nil`, the default, gives it none;
    /// so do a count of 0 or less and a hue that is not finite. They follow
    /// a particle of any form, at the same size and spacing behind each,
    /// the first clear of the particle's edge, and as the particle changes
    /// form they slide to their new distance. They show while the item is
    /// pending and fade as the particle breaks up or fades. Each dot comes
    /// and goes over half a second.
    public var followers: Followers?

    /// The dots that follow a particle.
    public struct Followers: Hashable, Sendable {
        /// How many dots. The globe draws up to `maxCount`; a larger count
        /// shows as that many.
        public var count: Int
        /// The dots' hue, 0 to 1 around the color wheel. They are drawn in a
        /// pale shade of it, nearly white; in the light appearance in a darker
        /// shade, so that they show on the snow.
        public var hue: Float

        /// The most dots drawn behind one particle.
        public static let maxCount = 4

        public init(count: Int, hue: Float) {
            self.count = count
            self.hue = hue
        }
    }

    public init(id: String, state: State = .pending, emphasis: Emphasis = .normal,
                hue: Float? = nil, form: Form = .large, followers: Followers? = nil) {
        self.id = id
        self.state = state
        self.emphasis = emphasis
        self.hue = hue
        self.form = form
        self.followers = followers
    }

    /// The most items of one list the globe considers: the first 64. Six are
    /// drawn at a time and the others wait in the list's order, so list first
    /// what should be shown first. The limit keeps the particles'
    /// bookkeeping, and the work of each simulation step, within a fixed
    /// bound whatever the host passes; a new list costs one comparison with
    /// the last.
    public static let maxListed = 64
    /// The longest id the globe considers, in bytes of UTF-8.
    public static let maxIDLength = 256

    /// What the globe considers of a host's list: its first `maxListed`
    /// items, less any whose id is longer than `maxIDLength`. The rest is
    /// treated as if it were not listed, by the particles and by what
    /// assistive technology is told.
    static func considered(_ items: [SnowGlobeContextItem]) -> [SnowGlobeContextItem] {
        items.prefix(maxListed).filter { $0.id.utf8.count <= maxIDLength }
    }
}

// Mirrors ContextSlot and ContextBody in Particles.metal.
struct ContextSlot {
    var orbit: SIMD4<Float>  // phase, presence, remaining fraction, hue of the large form (the fragments take it too)
    var merge: SIMD4<Float>  // breakup start, breakup duration (0 = none), fragment target, recruit gate (0 = not this step)
    var look: SIMD4<Float>   // size scale, snap to orbit, emphasis (0 to 1, eased), bead amount (0 large, 1 bead, eased)
    var beadHue: Float = 0   // hue of the bead form
    var ring: Float = 0      // ring amount (0 solid, 1 open ring, eased)
    var ripple: Float = 0    // ripple amount (0 none, 1 full, eased)
}

struct ContextBody {
    var position: SIMD4<Float>
    var velocity: SIMD4<Float>
}

/// CPU bookkeeping for the large context particles. Motion of the particles
/// themselves runs on the GPU; this decides what exists, where on its ring it
/// sits, and when each breakup starts.
struct ContextParticles {
    static let slotCount = 6
    /// Six vivid hues spread around the whole wheel: green, magenta, amber,
    /// cyan, red, blue. Size sets them apart from the stream, so hue only has to
    /// separate them from one another. Each slot has a fixed hue and a new
    /// particle takes the lowest free slot, so the first two, three and six are
    /// well spread (closest pairs 0.50, 0.20 and 0.11 of the wheel apart). After
    /// removals the visible set can hold near neighbors, such as amber and red
    /// (0.11) without the others; hues are not reassigned to widen that.
    static let hues: [Float] = [0.33, 0.83, 0.13, 0.50, 0.02, 0.64]
    /// Release time within a breakup is duration·hash^exponent. Below 1, few
    /// fragments leave at first and the rate builds into a final crumble.
    /// The GPU recruit code uses the same value.
    static let releaseExponent: Float = 0.6
    static let standardFragments = 80...100
    static let overflowFragments = 150
    /// Each separate commit spreads its breakups over this many seconds.
    static let commitWindow: ClosedRange<Float> = 1.0...1.5
    /// Each slot's ring runs a little faster or slower than the stream's
    /// average, so the large particles pass one another instead of keeping formation.
    static let ringSpeeds: [Float] = [1.00, 0.86, 1.13, 0.93, 1.07, 0.80]
    /// A bead's width as a fraction of a large particle's.
    static let beadSize: Float = 0.55
    /// Rate of the ease between hues and between forms: 98% in 0.4 s.
    static let lookRate: Float = 10
    /// Seconds a follower takes to come or go.
    static let followerFade: Float = 0.5
    /// An eased ring or ripple amount, or a follower, this close to where it
    /// is going is taken there, so that one that has gone is exactly 0 and
    /// the particles are drawn without rings, ripples and followers again
    /// (see `hasRingOrRipple`).
    static let amountSnap: Float = 0.001

    enum Phase: Equatable {
        case holding
        case merging(start: Double, duration: Float, fragments: Int, recruited: Bool)
        case removing
    }

    struct Entry {
        let id: String
        let order: Int
        var slot: Int?
        var phase: Phase
        var presence: Float = 0
        var angle: Float = 0
        /// The host asks for attention (Emphasis.attention or .attentionWithRipple).
        var attention = false
        /// The host asks for the ripple (Emphasis.attentionWithRipple).
        var asksRipple = false
        /// Eased toward 1 while pending with attention, else toward 0, so the
        /// pulse fades in and out instead of stopping mid-swell.
        var emphasis: Float = 0
        /// The hue and form the host asks for (SnowGlobeContextItem.hue and
        /// form); nil takes the hue of the slot.
        var askedHue: Float?
        var askedForm: SnowGlobeContextItem.Form = .large
        /// The look shown: the hue of each form and how much of a bead the
        /// particle is (0 large, 1 bead). Set when the particle takes a slot,
        /// then eased toward what is asked while it is pending.
        var largeHue: Float = 0
        var beadHue: Float = 0
        var beadAmount: Float = 0
        /// How much of an open ring the particle is (0 solid, 1 ring): set
        /// when it takes a slot, eased toward its form while it is pending,
        /// kept while it breaks up or fades, as its hue and form are.
        var ringAmount: Float = 0
        /// How strongly it sends out its ripple: eased toward 1 while pending
        /// with .attentionWithRipple, else toward 0, as the emphasis is.
        var rippleAmount: Float = 0
        /// The followers asked for (SnowGlobeContextItem.followers): how many,
        /// 0 to `Followers.maxCount`, and their hue, which is kept while they fade.
        var askedFollowers = 0
        var followerHue: Float = 0
        /// How much each of the four followers shows, 0 to 1: moved toward 1
        /// over `followerFade` while the particle is pending and the follower
        /// is among those asked for, else toward 0.
        var followers = SIMD4<Float>.zero
    }

    private(set) var entries: [Entry] = []
    private var nextOrder = 0
    private var snaps = Set<Int>()
    private var recruits = Set<Int>()
    // Times are the renderer's Double simulation clock; see ParticleRenderer.
    private(set) var fragmentsActiveUntil: Double = -.infinity
    var random: () -> Float = { Float.random(in: 0..<1) }

    var pendingCount: Int { entries.filter { $0.phase == .holding }.count }
    var overflowCount: Int { entries.filter { $0.slot == nil && $0.phase == .holding }.count }
    var isVisible: Bool { entries.contains { $0.slot != nil } }
    /// Some particle shown has a ring or a ripple amount: the renderer then
    /// draws the particles through the pipeline that draws rings and ripples.
    var hasRingOrRipple: Bool { entries.contains { $0.slot != nil && ($0.ringAmount > 0 || $0.rippleAmount > 0) } }

    func hue(forSlot slot: Int) -> Float { Self.hues[slot] }

    /// Apply the host's current list. Idempotent: the same list changes nothing.
    /// Only what `SnowGlobeContextItem.considered` gives is taken, so the
    /// entries are at most those it lists pending and the particles shown.
    mutating func reconcile(_ items: [SnowGlobeContextItem], now: Double) {
        let items = SnowGlobeContextItem.considered(items)
        var listed = [String: SnowGlobeContextItem.State]()
        var attention = Set<String>()
        var ripple = Set<String>()
        var pending = [String: SnowGlobeContextItem]()
        for item in items where listed[item.id] == nil {
            listed[item.id] = item.state
            if item.state == .pending { pending[item.id] = item }
            if item.state == .pending && item.emphasis != .normal { attention.insert(item.id) }
            if item.state == .pending && item.emphasis == .attentionWithRipple { ripple.insert(item.id) }
        }
        var committing = Set<String>()
        var committedOverflow = 0
        entries.removeAll { entry in
            guard entry.phase == .holding, entry.slot == nil else { return false }
            switch listed[entry.id] {
            case .committed:
                // Folded into the last visible breakup instead.
                committedOverflow += 1
                return true
            case nil: return true
            case .pending: return false
            }
        }
        for index in entries.indices {
            switch (entries[index].phase, listed[entries[index].id]) {
            case (.holding, .committed): committing.insert(entries[index].id)
            case (.holding, nil): entries[index].phase = .removing
            case (.removing, .pending): entries[index].phase = .holding
            default:
                // A breakup in progress continues even if the host drops the item.
                break
            }
        }
        if !committing.isEmpty {
            scheduleBreakups(entries.indices.filter { committing.contains(entries[$0].id) },
                             extra: committedOverflow, now: now)
        }
        for index in entries.indices {
            entries[index].attention = attention.contains(entries[index].id)
            entries[index].asksRipple = ripple.contains(entries[index].id)
        }
        // A particle that is breaking up or fading keeps the look it has.
        for index in entries.indices where entries[index].phase == .holding {
            if let item = pending[entries[index].id] {
                entries[index].askedHue = Self.wrappedHue(item.hue)
                entries[index].askedForm = item.form
                entries[index].askFollowers(item.followers)
            }
        }
        var known = Set(entries.map(\.id))
        for item in items where item.state == .pending && known.insert(item.id).inserted {
            let asks = attention.contains(item.id)
            let asksRipple = ripple.contains(item.id)
            var entry = Entry(id: item.id, order: nextOrder, slot: nil, phase: .holding,
                              attention: asks, asksRipple: asksRipple, emphasis: asks ? 1 : 0,
                              askedHue: Self.wrappedHue(item.hue), askedForm: item.form,
                              rippleAmount: asksRipple ? 1 : 0)
            entry.askFollowers(item.followers)
            entries.append(entry)
            nextOrder += 1
        }
        // An item that arrives already committed was handled by a previous view or
        // never shown; it gets no particle.
        assignSlots()
    }

    private mutating func scheduleBreakups(_ indices: [Int], extra: Int, now: Double) {
        let window = Self.commitWindow.lowerBound + (Self.commitWindow.upperBound-Self.commitWindow.lowerBound)*random()
        let last = indices.max { entries[$0].order < entries[$1].order }
        for index in indices {
            // One item uses the whole window; several overlap with jittered starts
            // so they finish together within it without breaking in unison.
            let duration = indices.count == 1 ? window : window*(0.62+0.18*random())
            let start = now + Double((window-duration)*random())
            let span = Self.standardFragments
            var fragments = span.lowerBound + Int(Float(span.count)*random()) % span.count
            if index == last && (extra > 0 || overflowCount > 0) { fragments = Self.overflowFragments }
            entries[index].phase = .merging(start: start, duration: duration, fragments: fragments, recruited: false)
            fragmentsActiveUntil = max(fragmentsActiveUntil, start+Double(duration+Self.fragmentAfterglow))
        }
    }

    /// Seconds after release during which a fragment keeps its tint, sparkle, and trail.
    static let fragmentAfterglow: Float = 6

    private mutating func assignSlots() {
        var used = Set(entries.compactMap(\.slot))
        for index in entries.indices where entries[index].slot == nil && entries[index].phase == .holding {
            guard let free = (0..<Self.slotCount).first(where: { !used.contains($0) }) else { break }
            entries[index].slot = free
            entries[index].presence = 0
            // A particle arrives in the look it is asked for, with nothing to ease.
            let hue = entries[index].askedHue ?? Self.hues[free]
            entries[index].largeHue = hue
            entries[index].beadHue = hue
            entries[index].beadAmount = entries[index].askedForm == .bead ? 1 : 0
            entries[index].ringAmount = entries[index].askedForm == .ring ? 1 : 0
            // Golden-angle starts keep a new particle away from the recent ones.
            entries[index].angle = (2.39996 * Float(entries[index].order)).truncatingRemainder(dividingBy: 2 * .pi)
            used.insert(free)
            snaps.insert(free)
        }
    }

    /// - Parameters:
    ///   - flowFullness: The shader's spatial fullness, 0.40 + 0.60·activity.
    ///   - rate: The motion clock rate applied to orbital speed.
    mutating func advance(dt: Float, now: Double, flowFullness: Float, rate: Float) {
        // Around the main stream's average orbital speed, so the large
        // particles travel with the flow, each at its own ring's pace. This
        // copies the shader's stream-speed formula in advanceParticle
        // (0.13 + 1.48 * fullness^1.6); keep the two in step.
        let streamSpeed = 0.98 * (0.13 + 1.48*pow(flowFullness, 1.6)) * dt * rate
        for index in entries.indices.reversed() {
            let wanted: Float = entries[index].phase == .holding && entries[index].attention ? 1 : 0
            entries[index].emphasis += (wanted-entries[index].emphasis) * (1-exp(-dt*8))
            // The ripple comes and goes at the emphasis's rate.
            let ripple: Float = entries[index].phase == .holding && entries[index].asksRipple ? 1 : 0
            entries[index].rippleAmount = Self.eased(entries[index].rippleAmount, toward: ripple, by: 1-exp(-dt*8))
            // Each follower comes and goes linearly, over followerFade, and is
            // taken to where it is going once within amountSnap of it.
            let pending = entries[index].phase == .holding
            let shown = SIMD4<Float>(0, 1, 2, 3) .< SIMD4(repeating: Float(pending ? entries[index].askedFollowers : 0))
            let followers = SIMD4<Float>(repeating: 0).replacing(with: 1, where: shown)
            let step = dt/Self.followerFade
            var next = simd_clamp(followers, entries[index].followers-step, entries[index].followers+step)
            next.replace(with: followers, where: abs(followers-next) .< SIMD4(repeating: Self.amountSnap))
            entries[index].followers = next
            if let slot = entries[index].slot {
                entries[index].angle = (entries[index].angle + streamSpeed*Self.ringSpeeds[slot])
                    .truncatingRemainder(dividingBy: 2 * .pi)
            }
            switch entries[index].phase {
            case .holding:
                entries[index].presence += (1-entries[index].presence) * (1-exp(-dt*7))
                if let slot = entries[index].slot { easeLook(of: index, slot: slot, dt: dt) }
            case .removing:
                entries[index].presence -= dt/0.30
                if entries[index].presence <= 0 { entries.remove(at: index) }
            case .merging(let start, let duration, let fragments, let recruited):
                entries[index].presence += (1-entries[index].presence) * (1-exp(-dt*7))
                if !recruited && now >= start, let slot = entries[index].slot {
                    recruits.insert(slot)
                    entries[index].phase = .merging(start: start, duration: duration, fragments: fragments, recruited: true)
                }
                // Keep the slot until every fragment has read its position.
                if now >= start+Double(duration)+0.05 { entries.remove(at: index) }
            }
        }
        assignSlots()
    }

    /// Move a pending particle's look toward what its item asks for. The form
    /// asked for takes the item's hue: eased the short way around the wheel
    /// while that form shows more, so a steady particle changing hue passes
    /// only through the hues between; set at once while it shows less, so a
    /// particle changing form shows its old color mixed with its new one and
    /// no third. The other form keeps its hue.
    private mutating func easeLook(of index: Int, slot: Int, dt: Float) {
        let k = 1-exp(-dt*Self.lookRate)
        let hue = entries[index].askedHue ?? Self.hues[slot]
        let bead = entries[index].askedForm == .bead
        let beadShowsMore = entries[index].beadAmount > 0.5
        func eased(_ from: Float) -> Float {
            var step = hue-from
            step -= step.rounded()
            return Self.wrappedHue(from+step*k) ?? hue
        }
        if bead {
            entries[index].beadHue = beadShowsMore ? eased(entries[index].beadHue) : hue
        } else {
            entries[index].largeHue = beadShowsMore ? hue : eased(entries[index].largeHue)
        }
        entries[index].beadAmount += ((bead ? 1 : 0)-entries[index].beadAmount) * k
        entries[index].ringAmount = Self.eased(entries[index].ringAmount,
                                               toward: entries[index].askedForm == .ring ? 1 : 0, by: k)
    }

    /// A ring or ripple amount moved the fraction `k` of the way to `target`,
    /// and taken there once within `amountSnap` of it.
    static func eased(_ amount: Float, toward target: Float, by k: Float) -> Float {
        let next = amount+(target-amount)*k
        return abs(target-next) < amountSnap ? target : next
    }

    /// A hue brought around the wheel into 0..<1; nil for one that is not finite.
    static func wrappedHue(_ value: Float?) -> Float? {
        guard let value, value.isFinite else { return nil }
        let wrapped = value-value.rounded(.down)
        return wrapped < 1 ? wrapped : 0
    }

    /// Fraction of the particle not yet released as fragments.
    static func remaining(progress: Float) -> Float {
        1 - pow(min(1, max(0, progress)), 1/releaseExponent)
    }

    /// One step's GPU parameters. Snaps and recruit flags apply to this step only.
    /// - Parameter visibleStream: Estimated visible particles in the main stream.
    mutating func takeSlots(now: Double, visibleStream: Float) -> (slots: [ContextSlot], recruiting: [Int]) {
        var slots = [ContextSlot](repeating: ContextSlot(orbit: .zero, merge: .zero, look: .zero), count: Self.slotCount)
        let growLast = overflowCount > 0
        let lastVisible = entries.filter { $0.slot != nil && $0.phase == .holding }.max { $0.order < $1.order }?.order
        for entry in entries {
            guard let slot = entry.slot else { continue }
            var remaining: Float = 1
            var merge = SIMD4<Float>.zero
            if case .merging(let start, let duration, let fragments, _) = entry.phase {
                remaining = Self.remaining(progress: Float((now-start)/Double(duration)))
                // Gather about three candidates per wanted fragment; an atomic
                // counter on the GPU then admits the exact number.
                let gate = recruits.contains(slot) ? min(1, max(0.0005, 3*Float(fragments)/max(1, visibleStream))) : 0
                // Sent like the clock, modulo ShaderClock.period; the shader
                // compares the two with wrap-aware differences.
                merge = SIMD4(ShaderClock.gpuTime(start), duration, Float(fragments), gate)
            }
            // A small overshoot as the particle arrives draws the eye to it.
            let p = min(1, max(0, entry.presence))
            let pop = 1 + 1.2*p*(1-p)*(entry.phase == .holding ? 1 : 0)
            let scale = pop * (growLast && entry.order == lastVisible ? 1.2 : 1)
                * (1-(1-Self.beadSize)*entry.beadAmount)
            slots[slot] = ContextSlot(orbit: SIMD4(entry.angle, p*p*(3-2*p), remaining, entry.largeHue),
                                      merge: merge,
                                      look: SIMD4(scale, snaps.contains(slot) ? 1 : 0, entry.emphasis, entry.beadAmount),
                                      beadHue: entry.beadHue, ring: entry.ringAmount, ripple: entry.rippleAmount)
        }
        let recruiting = recruits.sorted()
        snaps.removeAll()
        recruits.removeAll()
        return (slots, recruiting)
    }

    func fragmentsActive(at now: Double) -> Bool { now < fragmentsActiveUntil }
}

extension ContextParticles.Entry {
    /// Take the followers an item asks for: none for nil, a count of 0 or
    /// less or a hue that is not finite; at most `Followers.maxCount`. The
    /// hue last asked is kept while the followers fade.
    mutating func askFollowers(_ followers: SnowGlobeContextItem.Followers?) {
        guard let followers, followers.count > 0, let hue = ContextParticles.wrappedHue(followers.hue) else {
            askedFollowers = 0
            return
        }
        askedFollowers = min(followers.count, SnowGlobeContextItem.Followers.maxCount)
        followerHue = hue
    }
}
