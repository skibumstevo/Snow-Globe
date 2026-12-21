import Testing
@testable import SnowGlobe

struct ContextParticlesTests {
    private func items(_ ids: [String], _ state: SnowGlobeContextItem.State = .pending) -> [SnowGlobeContextItem] {
        ids.map { SnowGlobeContextItem(id: $0, state: state) }
    }

    private func run(_ tracker: inout ContextParticles, from start: Double, seconds: Float) -> Double {
        var now = start
        let dt: Float = 1/120
        for _ in 0..<Int(seconds/dt) {
            now += ParticleRenderer.fixedStepSeconds
            tracker.advance(dt: dt, now: now, flowFullness: 0.4, rate: 1)
            _ = tracker.takeSlots(now: now, visibleStream: 3000)
        }
        return now
    }

    @Test func sixSlotsWithDistinctHuesAndOverflowQueue() {
        var tracker = ContextParticles()
        tracker.reconcile(items((0..<8).map(String.init)), now: 0)
        let slotted = tracker.entries.compactMap(\.slot)
        #expect(slotted.sorted() == Array(0..<6))
        #expect(tracker.overflowCount == 2)
        #expect(tracker.pendingCount == 8)
        // Hue separation from the other large particles, measured around the wheel.
        func gap(_ a: Float, _ b: Float) -> Float { let d = abs(a-b); return min(d, 1-d) }
        let hues = ContextParticles.hues
        #expect(hues.count == ContextParticles.slotCount)
        for count in 2...hues.count {
            let shown = hues.prefix(count)
            let closest = shown.indices.flatMap { i in shown.indices.filter { $0 > i }.map { gap(shown[i], shown[$0]) } }.min()!
            // Two are opposite; even all six keep at least about a tenth of the wheel apart.
            #expect(closest >= (count == 2 ? 0.49 : count <= 4 ? 0.16 : 0.10), "\(count) particles: closest hues \(closest)")
        }
    }

    @Test func reconcileIsIdempotentAndIgnoresItemsThatArriveCommitted() {
        var tracker = ContextParticles()
        let list = items(["a", "b"]) + items(["old"], .committed)
        tracker.reconcile(list, now: 0)
        tracker.reconcile(list, now: 0)
        #expect(tracker.entries.map(\.id) == ["a", "b"])
    }

    @Test func removalFadesWithoutBreakupAndPromotesOverflow() {
        var tracker = ContextParticles()
        tracker.reconcile(items((0..<7).map(String.init)), now: 0)
        tracker.reconcile(items((1..<7).map(String.init)), now: 0)
        #expect(tracker.entries.first { $0.id == "0" }?.phase == .removing)
        _ = run(&tracker, from: 0, seconds: 0.4)
        #expect(!tracker.entries.contains { $0.id == "0" })
        #expect(tracker.entries.first { $0.id == "6" }?.slot == 0)
        #expect(!tracker.fragmentsActive(at: 0.4), "Removing a file must not break it up")
    }

    @Test func reattachingDuringRemovalRestoresTheParticle() {
        var tracker = ContextParticles()
        tracker.reconcile(items(["a"]), now: 0)
        tracker.reconcile([], now: 0)
        tracker.reconcile(items(["a"]), now: 0)
        #expect(tracker.entries.first?.phase == .holding)
    }

    @Test func commitStaggersBreakupsWithinTheWindow() {
        var tracker = ContextParticles()
        var sequence: [Float] = [0.9, 0.1, 0.7, 0.3, 0.5, 0.2, 0.8, 0.4, 0.6, 0.15]
        tracker.random = { sequence.isEmpty ? 0.5 : sequence.removeFirst() }
        tracker.reconcile(items(["a", "b", "c"]), now: 0)
        let now = run(&tracker, from: 0, seconds: 0.5)
        tracker.reconcile(items(["a", "b", "c"], .committed), now: now)
        var starts: [Double] = []
        for entry in tracker.entries {
            guard case .merging(let start, let duration, let fragments, _) = entry.phase else {
                Issue.record("\(entry.id) did not start breaking up"); continue
            }
            #expect(start >= now && start+Double(duration) <= now+Double(ContextParticles.commitWindow.upperBound)+0.001)
            #expect(ContextParticles.standardFragments.contains(fragments))
            starts.append(start)
        }
        #expect(Set(starts).count == 3, "Breakups should not start in unison")
        // The committed list may be dropped by the host; breakups still finish.
        tracker.reconcile([], now: now)
        #expect(tracker.entries.count == 3)
        let end = run(&tracker, from: now, seconds: 1.6)
        #expect(tracker.entries.isEmpty && !tracker.isVisible)
        #expect(tracker.fragmentsActive(at: end))
    }

    @Test func overflowFoldsIntoTheLastBreakup() {
        var tracker = ContextParticles()
        tracker.reconcile(items((0..<8).map(String.init)), now: 0)
        tracker.reconcile(items((0..<8).map(String.init), .committed), now: 0)
        #expect(tracker.overflowCount == 0)
        let counts = tracker.entries.map { entry -> Int in
            if case .merging(_, _, let fragments, _) = entry.phase { return fragments }
            return 0
        }
        #expect(counts.last == ContextParticles.overflowFragments)
        #expect(counts.dropLast().allSatisfy { ContextParticles.standardFragments.contains($0) })
    }

    @Test func recruitGateOpensForExactlyOneStep() {
        var tracker = ContextParticles()
        tracker.random = { 0 }
        tracker.reconcile(items(["a"]), now: 0)
        tracker.reconcile(items(["a"], .committed), now: 0)
        var recruitSteps = 0
        var now: Double = 0
        for _ in 0..<240 {
            now += ParticleRenderer.fixedStepSeconds
            tracker.advance(dt: 1/120, now: now, flowFullness: 0.4, rate: 1)
            let step = tracker.takeSlots(now: now, visibleStream: 3000)
            if !step.recruiting.isEmpty {
                recruitSteps += 1
                #expect(step.slots[0].merge.w > 0 && step.slots[0].merge.w <= 1)
            } else {
                #expect(step.slots[0].merge.w == 0)
            }
        }
        #expect(recruitSteps == 1)
    }

    /// The renderer's clock reaches 300,000 s after about 83 hours of running.
    /// A Float clock stops at 262,144 s, so a file committed then never broke
    /// up and kept its slot forever.
    @Test func breakupFinishesAfterManyHoursOfRunning() {
        var tracker = ContextParticles()
        let late: Double = 300_000
        tracker.reconcile(items(["a"]), now: late)
        tracker.reconcile(items(["a"], .committed), now: late)
        var now = late
        var recruited = false
        var shrank = false
        for _ in 0..<(4*120) {
            now += ParticleRenderer.fixedStepSeconds
            tracker.advance(dt: 1/120, now: now, flowFullness: 0.4, rate: 1)
            let step = tracker.takeSlots(now: now, visibleStream: 3000)
            if !step.recruiting.isEmpty { recruited = true }
            if step.slots[0].orbit.z > 0 && step.slots[0].orbit.z < 1 { shrank = true }
        }
        #expect(recruited, "The breakup never started")
        #expect(shrank, "The particle never released any fragments")
        #expect(tracker.entries.isEmpty && !tracker.isVisible, "The breakup never finished")
        tracker.reconcile(items(["b"]), now: now)
        #expect(tracker.entries.first?.slot == 0, "The slot was not freed for the next file")
    }

    @Test func eachSlotRunsItsOwnRingSpeed() {
        #expect(Set(ContextParticles.ringSpeeds).count == ContextParticles.slotCount)
        #expect(ContextParticles.ringSpeeds.allSatisfy { (0.75...1.2).contains($0) },
                "Rings stay near the stream's pace")
        // All six slots, each at its own ring's speed.
        let slotCount = ContextParticles.slotCount
        var tracker = ContextParticles()
        tracker.reconcile(items((0..<slotCount).map { "item\($0)" }), now: 0)
        let start = tracker.takeSlots(now: 0, visibleStream: 3000).slots.map(\.orbit.x)
        _ = run(&tracker, from: 0, seconds: 0.2)
        let later = tracker.takeSlots(now: 0.2, visibleStream: 3000).slots.map(\.orbit.x)
        let travel = (0..<slotCount).map { later[$0]-start[$0] }
        #expect(travel.allSatisfy { $0 > 0 }, "A slot did not move: \(travel)")
        #expect(Set(travel.map { ($0*1000).rounded() }).count == slotCount, "Particles move in lockstep: \(travel)")
        for slot in 0..<slotCount {
            let ratio = travel[slot]/travel[0]
            let wanted = ContextParticles.ringSpeeds[slot]/ContextParticles.ringSpeeds[0]
            #expect(abs(ratio-wanted) < 1e-3, "Slot \(slot + 1) runs at \(ratio) of slot 1's speed, not \(wanted)")
        }
        #expect(Set(start).count == slotCount, "New particles start on top of each other")
    }

    @Test func remainingFractionShrinksSlowlyThenCrumbles() {
        #expect(ContextParticles.remaining(progress: 0) == 1)
        #expect(ContextParticles.remaining(progress: 1) == 0)
        let early = 1-ContextParticles.remaining(progress: 0.25)
        let late = ContextParticles.remaining(progress: 0.75)-ContextParticles.remaining(progress: 1)
        #expect(early < late, "Shedding should build toward the end")
    }

    @Test func accessibilityCountsPendingFiles() {
        // The tracker and the view count the same thing: attached, unsent files.
        var tracker = ContextParticles()
        tracker.reconcile(items(["a", "b"]) + items(["c"], .committed), now: 0)
        #expect(tracker.pendingCount == 2)
    }

    /// An item with emphasis carries it to the GPU in its slot's look.z; a
    /// plain item sends 0 there. When the emphasis goes, or
    /// the item is committed, it eases off over a fraction of a second rather
    /// than cutting the pulse mid-swell.
    @Test func emphasisReachesTheSlotAndEasesOff() {
        var tracker = ContextParticles()
        let attention = SnowGlobeContextItem(id: "a", emphasis: .attention)
        #expect(SnowGlobeContextItem(id: "x").emphasis == .normal)
        tracker.reconcile([attention, SnowGlobeContextItem(id: "b")], now: 0)
        var slots = tracker.takeSlots(now: 0, visibleStream: 3000).slots
        #expect(slots[0].look.z == 1)
        #expect(slots[1].look.z == 0 && slots[1].look.w == 0)
        // The emphasis is dropped (the same item, still pending).
        tracker.reconcile([SnowGlobeContextItem(id: "a")], now: 0)
        var now = run(&tracker, from: 0, seconds: 0.1)
        slots = tracker.takeSlots(now: now, visibleStream: 3000).slots
        #expect(slots[0].look.z > 0.2 && slots[0].look.z < 0.9, "Eased, not cut: \(slots[0].look.z)")
        now = run(&tracker, from: now, seconds: 1.0)
        #expect(tracker.takeSlots(now: now, visibleStream: 3000).slots[0].look.z < 0.01)
        // Back again, then committed: a particle breaking up does not pulse.
        tracker.reconcile([attention], now: now)
        now = run(&tracker, from: now, seconds: 1.0)
        #expect(tracker.takeSlots(now: now, visibleStream: 3000).slots[0].look.z > 0.99)
        tracker.reconcile([SnowGlobeContextItem(id: "a", state: .committed)], now: now)
        now = run(&tracker, from: now, seconds: 0.6)
        #expect(tracker.entries.count == 1, "Still breaking up")
        #expect(tracker.takeSlots(now: now, visibleStream: 3000).slots[0].look.z < 0.05)
    }

    /// Steps of 1/120 s, each followed by the slots the GPU would be given.
    private func steps(_ tracker: inout ContextParticles, from start: Double, seconds: Float) -> (now: Double, slots: [[ContextSlot]]) {
        var now = start
        var taken: [[ContextSlot]] = []
        for _ in 0..<Int((seconds*120).rounded()) {
            now += ParticleRenderer.fixedStepSeconds
            tracker.advance(dt: 1/120, now: now, flowFullness: 0.4, rate: 1)
            taken.append(tracker.takeSlots(now: now, visibleStream: 3000).slots)
        }
        return (now, taken)
    }

    /// The distance between two hues around the wheel.
    private func gap(_ a: Float, _ b: Float) -> Float { let d = abs(a-b); return min(d, 1-d) }

    @Test func aNewParticleShowsItsLookInTheFirstSlots() {
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "bead", hue: 0.60, form: .bead),
                           SnowGlobeContextItem(id: "plain"),
                           SnowGlobeContextItem(id: "amber", hue: 0.10)], now: 0)
        let slots = tracker.takeSlots(now: 0, visibleStream: 3000).slots
        #expect(slots[0].look.w == 1 && slots[0].beadHue == 0.60)
        #expect(slots[0].look.x == ContextParticles.beadSize, "A bead arrives at its own size")
        #expect(slots[1].look.w == 0 && slots[1].orbit.w == ContextParticles.hues[1] && slots[1].look.x == 1)
        #expect(slots[2].look.w == 0 && slots[2].orbit.w == 0.10 && slots[2].look.x == 1)
    }

    @Test func noHueGivesThePlacesHueAfterAnotherHueHeldThePlace() {
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.10)], now: 0)
        var now = run(&tracker, from: 0, seconds: 0.5)
        tracker.reconcile([], now: now)
        now = run(&tracker, from: now, seconds: 0.5)
        #expect(tracker.entries.isEmpty)
        tracker.reconcile([SnowGlobeContextItem(id: "b")], now: now)
        #expect(tracker.entries.first?.slot == 0)
        #expect(tracker.takeSlots(now: now, visibleStream: 3000).slots[0].orbit.w == ContextParticles.hues[0])
        let later = steps(&tracker, from: now, seconds: 0.5).slots
        #expect(later.allSatisfy { $0[0].orbit.w == ContextParticles.hues[0] }, "The particle drifted off its place's hue")
    }

    /// A bead turning large keeps its own hue while the large form takes the
    /// new one at once, so the two colors mix with no third between them.
    @Test func aBeadGrowsIntoALargeParticle() {
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.60, form: .bead)], now: 0)
        let now = run(&tracker, from: 0, seconds: 1.5)
        tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.10)], now: now)
        let taken = steps(&tracker, from: now, seconds: 0.4).slots.map { $0[0] }
        #expect(taken.allSatisfy { $0.orbit.w == 0.10 }, "The large form's hue was eased from its old value")
        #expect(taken.allSatisfy { $0.beadHue == 0.60 }, "The bead's hue moved around the wheel")
        #expect(taken.last!.look.w < 0.02, "Bead amount after 0.4 s: \(taken.last!.look.w)")
        let sizes = taken.map(\.look.x)
        #expect(abs(sizes.first!-ContextParticles.beadSize) < 0.05, "First size \(sizes.first!)")
        #expect(abs(sizes.last!-1) < 0.01, "Last size \(sizes.last!)")
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 < $1 }, "The size does not grow steadily")
    }

    @Test func aLargeHueChangesTheShortWayRound() {
        for (from, to) in [(Float(0.42), Float(0.10)), (0.95, 0.05)] {
            var tracker = ContextParticles()
            tracker.reconcile([SnowGlobeContextItem(id: "a", hue: from)], now: 0)
            let now = run(&tracker, from: 0, seconds: 0.5)
            tracker.reconcile([SnowGlobeContextItem(id: "a", hue: to)], now: now)
            let hues = steps(&tracker, from: now, seconds: 0.5).slots.map { $0[0].orbit.w }
            let span = gap(from, to)
            #expect(hues.allSatisfy { gap($0, from) <= span+1e-5 && gap($0, to) <= span+1e-5 },
                    "\(from) to \(to) left the short arc: \(hues)")
            #expect(gap(hues.last!, to) < 0.01, "\(from) to \(to) ended at \(hues.last!)")
            #expect(tracker.takeSlots(now: now, visibleStream: 3000).slots[0].look.w == 0)
        }
    }

    /// A committed item usually carries no hue or form: its particle breaks up
    /// in the look it had.
    @Test func aBreakingParticleKeepsItsLook() {
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "amber", hue: 0.10),
                           SnowGlobeContextItem(id: "bead", hue: 0.60, form: .bead)], now: 0)
        let now = run(&tracker, from: 0, seconds: 1.5)
        tracker.reconcile(items(["amber", "bead"], .committed), now: now)
        let taken = steps(&tracker, from: now, seconds: 1.0).slots
        let shown = taken.filter { $0[0].orbit.y > 0 && $0[1].orbit.y > 0 }
        #expect(shown.count > 60, "The particles were gone too soon to tell")
        #expect(shown.allSatisfy { $0[0].orbit.w == 0.10 && $0[0].look.w == 0 }, "The breaking particle took another look")
        #expect(shown.allSatisfy { $0[1].beadHue == 0.60 && $0[1].look.w == 1 }, "The breaking bead took another look")
    }

    @Test func aFadingParticleKeepsItsLook() {
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.10)], now: 0)
        let now = run(&tracker, from: 0, seconds: 1.5)
        tracker.reconcile([], now: now)
        let taken = steps(&tracker, from: now, seconds: 0.25).slots
        #expect(taken.allSatisfy { $0[0].orbit.y > 0 })
        #expect(taken.allSatisfy { $0[0].orbit.w == 0.10 }, "The fading particle took its place's hue")
    }

    @Test func aRingArrivesOpenAndALargeParticleSolid() {
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "ring", hue: 0.40, form: .ring),
                           SnowGlobeContextItem(id: "large", hue: 0.10)], now: 0)
        let slots = tracker.takeSlots(now: 0, visibleStream: 3000).slots
        #expect(slots[0].ring == 1 && slots[0].look.w == 0 && slots[0].orbit.w == 0.40 && slots[0].look.x == 1,
                "A ring arrives as a large particle with the ring amount 1: \(slots[0])")
        #expect(slots[1].ring == 0 && slots[1].ripple == 0)
        #expect(tracker.hasRingOrRipple)
    }

    /// A bead asked to become a ring passes through the amounts between and
    /// ends an open ring of the large form, with no bead left.
    @Test func aBeadBecomesARing() {
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.60, form: .bead)], now: 0)
        let now = run(&tracker, from: 0, seconds: 1.5)
        #expect(!tracker.hasRingOrRipple)
        tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.40, form: .ring)], now: now)
        let taken = steps(&tracker, from: now, seconds: 1.0).slots.map { $0[0] }
        let rings = taken.map(\.ring)
        #expect(rings.contains { $0 > 0.2 && $0 < 0.8 }, "The ring amount jumped: \(rings.prefix(12))")
        #expect(zip(rings, rings.dropFirst()).allSatisfy { $0 <= $1 }, "The ring amount does not rise steadily")
        #expect(taken.last!.ring == 1 && taken.last!.look.w < 0.001 && taken.last!.orbit.w == 0.40,
                "After a second: \(taken.last!)")
    }

    @Test func aRingAskedToBeLargeBecomesSolidAgain() {
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.40, form: .ring)], now: 0)
        let now = run(&tracker, from: 0, seconds: 0.5)
        tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.40)], now: now)
        let rings = steps(&tracker, from: now, seconds: 1.0).slots.map { $0[0].ring }
        #expect(rings.contains { $0 > 0.2 && $0 < 0.8 }, "The ring amount jumped: \(rings.prefix(12))")
        #expect(rings.last == 0, "The ring amount ended at \(rings.last!)")
        #expect(!tracker.hasRingOrRipple, "A particle that is no longer a ring keeps the rings' pipeline")
    }

    /// Committed or removed half way from a ring to a large particle, a
    /// particle keeps the ring amount it had to the end, as it keeps its hue
    /// and form: a committed item carries no form, and the particle must not
    /// change shape while it breaks up.
    @Test func aBreakingOrFadingRingKeepsItsAmount() {
        for removed in [false, true] {
            var tracker = ContextParticles()
            tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.40, form: .ring)], now: 0)
            var now = run(&tracker, from: 0, seconds: 1.5)
            tracker.reconcile([SnowGlobeContextItem(id: "a", hue: 0.40)], now: now)
            now = run(&tracker, from: now, seconds: 0.05)
            let held = tracker.takeSlots(now: now, visibleStream: 3000).slots[0].ring
            #expect(held > 0.3 && held < 0.9, "Half way: \(held)")
            tracker.reconcile(removed ? [] : [SnowGlobeContextItem(id: "a", state: .committed)], now: now)
            let shown = steps(&tracker, from: now, seconds: removed ? 0.25 : 1.0).slots.map { $0[0] }.filter { $0.orbit.y > 0 }
            #expect(shown.count > (removed ? 20 : 60), "Gone too soon to tell")
            #expect(shown.allSatisfy { $0.ring == held }, "\(removed ? "Fading" : "Breaking up"), the ring amount moved from \(held)")
        }
        // A whole ring committed stays a whole ring.
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "a", form: .ring)], now: 0)
        let now = run(&tracker, from: 0, seconds: 0.5)
        tracker.reconcile([SnowGlobeContextItem(id: "a", state: .committed)], now: now)
        let shown = steps(&tracker, from: now, seconds: 1.0).slots.map { $0[0] }.filter { $0.orbit.y > 0 }
        #expect(shown.count > 60 && shown.allSatisfy { $0.ring == 1 })
    }

    /// The ripple amount: 1 at once for an item that arrives asking for the
    /// ripple, 0 for plain attention; eased when the asked emphasis changes,
    /// and falling once the particle is committed.
    @Test func theRippleAmountFollowsTheEmphasisAsked() {
        var tracker = ContextParticles()
        let ripple = SnowGlobeContextItem(id: "a", emphasis: .attentionWithRipple)
        tracker.reconcile([ripple, SnowGlobeContextItem(id: "b", emphasis: .attention)], now: 0)
        var slots = tracker.takeSlots(now: 0, visibleStream: 3000).slots
        #expect(slots[0].ripple == 1 && slots[0].look.z == 1)
        #expect(slots[1].ripple == 0 && slots[1].look.z == 1)
        #expect(tracker.hasRingOrRipple)
        // Plain attention asked: the ripple eases out, the pulse stays.
        tracker.reconcile([SnowGlobeContextItem(id: "a", emphasis: .attention)], now: 0)
        var now = run(&tracker, from: 0, seconds: 0.1)
        slots = tracker.takeSlots(now: now, visibleStream: 3000).slots
        #expect(slots[0].ripple > 0.2 && slots[0].ripple < 0.9 && slots[0].look.z == 1, "Eased, not cut: \(slots[0].ripple)")
        now = run(&tracker, from: now, seconds: 1.0)
        #expect(tracker.takeSlots(now: now, visibleStream: 3000).slots[0].ripple == 0)
        #expect(!tracker.hasRingOrRipple)
        // The ripple asked again: it eases in.
        tracker.reconcile([ripple], now: now)
        now = run(&tracker, from: now, seconds: 0.1)
        let rising = tracker.takeSlots(now: now, visibleStream: 3000).slots[0].ripple
        #expect(rising > 0.2 && rising < 0.9, "Eased, not cut: \(rising)")
        now = run(&tracker, from: now, seconds: 1.0)
        #expect(tracker.takeSlots(now: now, visibleStream: 3000).slots[0].ripple == 1)
        // Committed: it falls as the particle breaks up.
        tracker.reconcile([SnowGlobeContextItem(id: "a", state: .committed)], now: now)
        let falling = steps(&tracker, from: now, seconds: 0.6).slots.map { $0[0].ripple }
        #expect(zip(falling, falling.dropFirst()).allSatisfy { $0 >= $1 } && falling.last! < 0.05,
                "Breaking up, the ripple did not fall: \(falling.last!)")
    }

    /// A ring does not pulse, and the ripple's particle pulses exactly as one
    /// that asks for plain attention, through a change of emphasis and a commit.
    @Test func aRingDoesNotPulseAndTheRippleOnePulsesAsAttentionDoes() {
        var ring = ContextParticles()
        ring.reconcile([SnowGlobeContextItem(id: "a", form: .ring)], now: 0)
        #expect(steps(&ring, from: 0, seconds: 1.0).slots.allSatisfy { $0[0].look.z == 0 })
        /// The emphasis sent each step: asked, dropped, asked again, committed.
        func emphases(_ emphasis: SnowGlobeContextItem.Emphasis) -> [Float] {
            var tracker = ContextParticles()
            var now: Double = 0
            var taken: [[ContextSlot]] = []
            for (item, seconds) in [(SnowGlobeContextItem(id: "a", emphasis: emphasis), Float(1.0)),
                                    (SnowGlobeContextItem(id: "a"), 0.3),
                                    (SnowGlobeContextItem(id: "a", emphasis: emphasis), 0.5),
                                    (SnowGlobeContextItem(id: "a", state: .committed), 0.5)] {
                tracker.reconcile([item], now: now)
                let next = steps(&tracker, from: now, seconds: seconds)
                now = next.now
                taken += next.slots
            }
            return taken.map { $0[0].look.z }
        }
        let attention = emphases(.attention), ripple = emphases(.attentionWithRipple)
        #expect(attention.count == 276 && attention.contains { $0 > 0.99 } && attention == ripple,
                "The two kinds of attention pulse differently")
    }

    /// Of a list longer than the limit only the first items are considered,
    /// by the particles and by what assistive technology is told; an item
    /// beyond them is as if it were not listed.
    @Test func aListOverTheLimitIsConsideredFromItsStart() {
        let limit = SnowGlobeContextItem.maxListed
        let ids = (0..<10_000).map(String.init)
        var tracker = ContextParticles()
        tracker.reconcile(items(ids), now: 0)
        #expect(tracker.entries.map(\.id) == Array(ids.prefix(limit)))
        #expect(tracker.pendingCount == limit)
        #expect(tracker.overflowCount == limit-ContextParticles.slotCount)
        #expect(MetalGlobe.accessibilityValue(activity: 0.5, isConnected: true, contextItems: items(ids))
                == "50 percent, \(limit) files attached")
        // A shown particle whose item moves past the limit fades out.
        tracker = ContextParticles()
        tracker.reconcile(items(["shown"]), now: 0)
        tracker.reconcile(items(Array(ids.prefix(limit)) + ["shown"]), now: 0)
        #expect(tracker.entries.first { $0.id == "shown" }?.phase == .removing)
    }

    /// The limit on an id is counted in bytes of UTF-8, not in characters.
    @Test func anIDLongerThanTheLimitIsIgnored() {
        let longest = String(repeating: "é", count: SnowGlobeContextItem.maxIDLength/2)
        let tooLong = longest + "x"
        #expect(longest.utf8.count == SnowGlobeContextItem.maxIDLength)
        var tracker = ContextParticles()
        tracker.reconcile(items([tooLong, longest, "a"]), now: 0)
        #expect(tracker.entries.map(\.id) == [longest, "a"])
        #expect(tracker.entries.first?.slot == 0, "The ignored item took a place")
        #expect(MetalGlobe.accessibilityValue(activity: 0.5, isConnected: true, contextItems: items([tooLong, longest, "a"]))
                == "50 percent, 2 files attached")
    }

    /// A host may pass a wholly new list at every update, longer than the
    /// limit, committing some of the last one's items: what the globe holds
    /// stays within the items it considers and the six particles shown.
    @Test func listsThatChangeWhollyAtEveryUpdateKeepWhatIsHeldBounded() {
        let bound = SnowGlobeContextItem.maxListed + ContextParticles.slotCount
        var tracker = ContextParticles()
        var now: Double = 0
        var previous: [String] = []
        var most = 0
        for update in 0..<600 {
            let ids = (0..<200).map { "\(update)-\($0)" }
            tracker.reconcile(items(Array(previous.prefix(3)), .committed) + items(ids), now: now)
            most = max(most, tracker.entries.count)
            now += ParticleRenderer.fixedStepSeconds
            tracker.advance(dt: 1/120, now: now, flowFullness: 0.4, rate: 1)
            _ = tracker.takeSlots(now: now, visibleStream: 3000)
            most = max(most, tracker.entries.count)
            previous = ids
        }
        #expect(most <= bound, "\(most) entries held")
    }

    @Test func aHueIsTakenRoundTheWheelAndOneThatIsNotFiniteCountsAsNone() {
        var tracker = ContextParticles()
        tracker.reconcile([SnowGlobeContextItem(id: "nan", hue: .nan),
                           SnowGlobeContextItem(id: "infinite", hue: -.infinity),
                           SnowGlobeContextItem(id: "over", hue: 1.25),
                           SnowGlobeContextItem(id: "under", hue: -0.25)], now: 0)
        let hues = tracker.takeSlots(now: 0, visibleStream: 3000).slots.map(\.orbit.w)
        #expect(Array(hues.prefix(4)) == [ContextParticles.hues[0], ContextParticles.hues[1], 0.25, 0.75])
        let later = steps(&tracker, from: 0, seconds: 0.5).slots.last!.map(\.orbit.w)
        #expect(Array(later.prefix(4)) == Array(hues.prefix(4)))
    }

    // MARK: Followers

    private func bead(_ id: String, _ followers: SnowGlobeContextItem.Followers?,
                      form: SnowGlobeContextItem.Form = .bead) -> SnowGlobeContextItem {
        SnowGlobeContextItem(id: id, hue: 0.6, form: form, followers: followers)
    }

    @Test func followersAreCountedCappedAndCheckedAsAsked() {
        var tracker = ContextParticles()
        tracker.reconcile([bead("two", .init(count: 2, hue: 1.25)), bead("six", .init(count: 6, hue: 0.76)),
                           bead("negative", .init(count: -1, hue: 0.76)), bead("nan", .init(count: 2, hue: .nan)),
                           bead("none", nil)], now: 0)
        let asked = tracker.entries.map(\.askedFollowers)
        #expect(asked == [2, SnowGlobeContextItem.Followers.maxCount, 0, 0, 0])
        #expect(tracker.entries[0].followerHue == 0.25, "The hue is taken round the wheel")
        _ = run(&tracker, from: 0, seconds: 1)
        #expect(tracker.entries.map(\.followers) == [SIMD4(1, 1, 0, 0), SIMD4(1, 1, 1, 1), .zero, .zero, .zero])
    }

    @Test func aFollowerComesAndGoesInHalfASecond() {
        var tracker = ContextParticles()
        tracker.reconcile([bead("a", .init(count: 3, hue: 0.76))], now: 0)
        var now = run(&tracker, from: 0, seconds: 0.25)
        let half = tracker.entries[0].followers
        #expect(abs(half.x - 0.5) < 0.02 && half.x == half.y && half.y == half.z && half.w == 0, "\(half)")
        now = run(&tracker, from: now, seconds: 0.26)
        #expect(tracker.entries[0].followers == SIMD4(1, 1, 1, 0))
        // One fewer: the last goes, the others stay.
        tracker.reconcile([bead("a", .init(count: 2, hue: 0.76))], now: now)
        now = run(&tracker, from: now, seconds: 0.25)
        #expect(abs(tracker.entries[0].followers.z - 0.5) < 0.02 && tracker.entries[0].followers.x == 1)
        now = run(&tracker, from: now, seconds: 0.26)
        #expect(tracker.entries[0].followers == SIMD4(1, 1, 0, 0))
    }

    @Test func followersShowOnAPendingParticleOfAnyFormAndGoWithIt() {
        var tracker = ContextParticles()
        tracker.reconcile([bead("large", .init(count: 2, hue: 0.76), form: .large),
                           bead("ring", .init(count: 2, hue: 0.76), form: .ring),
                           bead("bead", .init(count: 2, hue: 0.76)), bead("leaves", .init(count: 2, hue: 0.76))], now: 0)
        var now = run(&tracker, from: 0, seconds: 1)
        #expect(tracker.entries.map(\.followers) == Array(repeating: SIMD4(1, 1, 0, 0), count: 4),
                "Followers did not show on each form")

        // The bead becomes the large particle and then the ring, keeping its
        // followers throughout; the other is removed and its followers go.
        tracker.reconcile([bead("bead", .init(count: 2, hue: 0.10), form: .large)], now: now)
        #expect(tracker.entries.first { $0.id == "leaves" }?.phase == .removing)
        now = run(&tracker, from: now, seconds: 0.25)
        let leaving = tracker.entries.first { $0.id == "leaves" }
        #expect(leaving == nil || leaving!.followers.x < 0.6, "\(String(describing: leaving?.followers))")
        let grown = tracker.entries.first { $0.id == "bead" }!
        #expect(grown.followers == SIMD4(1, 1, 0, 0) && grown.followerHue == 0.10, "\(grown.followers)")
        tracker.reconcile([bead("bead", .init(count: 2, hue: 0.10), form: .ring)], now: now)
        now = run(&tracker, from: now, seconds: 0.6)
        #expect(tracker.entries.map(\.id) == ["bead"])
        #expect(tracker.entries[0].followers == SIMD4(1, 1, 0, 0))

        // Removed, the particle's followers go in half a second.
        tracker.reconcile([], now: now)
        now = run(&tracker, from: now, seconds: 0.25)
        if let fading = tracker.entries.first {
            #expect(fading.followers.x < 0.6 && fading.followerHue == 0.10, "\(fading.followers)")
        }

        // A particle of any form that is committed breaks up, and its followers go too.
        for form in [SnowGlobeContextItem.Form.bead, .large, .ring] {
            var breaking = ContextParticles()
            breaking.reconcile([bead("a", .init(count: 1, hue: 0.76), form: form)], now: 0)
            now = run(&breaking, from: 0, seconds: 1)
            #expect(breaking.entries[0].followers.x == 1)
            breaking.reconcile([SnowGlobeContextItem(id: "a", state: .committed)], now: now)
            now = run(&breaking, from: now, seconds: 0.51)
            #expect(breaking.entries.allSatisfy { $0.followers == .zero }, "\(form)")
        }
    }

    @Test func nothingNewIsKeptWhenNoFollowersAreAsked() {
        var tracker = ContextParticles()
        tracker.reconcile([bead("a", nil), SnowGlobeContextItem(id: "b")], now: 0)
        _ = run(&tracker, from: 0, seconds: 1)
        #expect(tracker.entries.allSatisfy { $0.askedFollowers == 0 && $0.followers == .zero })
    }
}
