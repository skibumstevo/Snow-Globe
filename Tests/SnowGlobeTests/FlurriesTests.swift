import XCTest
@testable import SnowGlobe

/// Which flurries have begun and which two the shader is given: the CPU's
/// side of a flurry, without drawing anything.
final class FlurriesTests: XCTestCase {
    private func flurry(_ id: String, hue: Float = 0.10) -> SnowGlobeFlurry {
        SnowGlobeFlurry(id: id, hue: hue)
    }

    func testANewNameBeginsAtTheTimeGivenWithTheFirstNumber() {
        var flurries = Flurries()
        flurries.reconcile([flurry("a", hue: 0.42)], now: 12.5)
        XCTAssertEqual(flurries.drawn(at: 13), [Flurries.Begun(id: "a", hue: 0.42, saturation: 0.6, start: 12.5, number: 1)])
        let slots = flurries.slots(at: 13)
        XCTAssertEqual(slots.newer, SIMD4(0.42, ShaderClock.gpuTime(12.5), 1, 1))
        XCTAssertEqual(slots.older, .zero, "One flurry fills one slot")
        XCTAssertTrue(flurries.isRunning(at: 13))
    }

    func testTheNextNameHasTheNextNumber() {
        var flurries = Flurries()
        flurries.reconcile([flurry("a")], now: 1)
        flurries.reconcile([flurry("a"), flurry("b")], now: 2)
        XCTAssertEqual(flurries.drawn(at: 2).map(\.number), [1, 2])
        XCTAssertEqual(flurries.drawn(at: 2).map(\.start), [1, 2])
        let slots = flurries.slots(at: 2)
        XCTAssertEqual(slots.older.z, 1)
        XCTAssertEqual(slots.newer.z, 2)
    }

    func testANameListedForAMinuteBeginsOnce() {
        var flurries = Flurries()
        for second in 0...60 {
            flurries.reconcile([flurry("a")], now: Double(second))
        }
        XCTAssertEqual(flurries.begun.map(\.start), [0], "The flurry began again while it stayed listed")
        XCTAssertFalse(flurries.isRunning(at: 60))
        XCTAssertTrue(flurries.drawn(at: 60).isEmpty)
    }

    func testANameDroppedAndListedAgainBeginsAgainOnlyOnceItIsOver() {
        var flurries = Flurries()
        flurries.reconcile([flurry("a")], now: 0)
        flurries.reconcile([], now: 1)
        flurries.reconcile([flurry("a")], now: 4.9)
        XCTAssertEqual(flurries.begun.map(\.start), [0], "Listed again within its five seconds, it began again")
        XCTAssertFalse(flurries.isRunning(at: 5))

        flurries.reconcile([], now: 5.5)
        flurries.reconcile([flurry("a")], now: 8)
        XCTAssertEqual(flurries.drawn(at: 8).map(\.start), [8], "Listed again after it was over, it did not begin")
        XCTAssertEqual(flurries.drawn(at: 8).map(\.number), [2])

        // Dropped, and listed again only after it was over.
        var later = Flurries()
        later.reconcile([flurry("a")], now: 0)
        later.reconcile([], now: 1)
        later.reconcile([flurry("a")], now: 6)
        XCTAssertEqual(later.drawn(at: 6).map(\.start), [6], "Listed again after it was over, it did not begin")
    }

    func testThreeInARowLeaveTheTwoNewest() {
        var flurries = Flurries()
        flurries.reconcile([flurry("a", hue: 0.60)], now: 0)
        flurries.reconcile([flurry("a", hue: 0.60), flurry("b", hue: 0.42)], now: 1)
        flurries.reconcile([flurry("a", hue: 0.60), flurry("b", hue: 0.42), flurry("c", hue: 0.10)], now: 2)
        XCTAssertEqual(flurries.drawn(at: 2).map(\.id), ["b", "c"])
        let slots = flurries.slots(at: 2)
        XCTAssertEqual(slots.older.x, 0.42)
        XCTAssertEqual(slots.newer.x, 0.10)

        // Several in one list begin together, in the list's order.
        var together = Flurries()
        together.reconcile([flurry("blue", hue: 0.60), flurry("mint", hue: 0.42), flurry("amber", hue: 0.10)], now: 3)
        XCTAssertEqual(together.drawn(at: 3).map(\.id), ["mint", "amber"])
        XCTAssertEqual(together.drawn(at: 3).map(\.number), [2, 3])
    }

    func testAFlurryIsGoneAfterFiveSecondsAndNotBefore() {
        var flurries = Flurries()
        flurries.reconcile([flurry("a")], now: 10)
        let end = 10 + SnowGlobeFlurry.duration
        XCTAssertEqual(flurries.drawn(at: end.nextDown).map(\.id), ["a"])
        XCTAssertTrue(flurries.isRunning(at: end.nextDown))
        XCTAssertTrue(flurries.drawn(at: end).isEmpty)
        XCTAssertFalse(flurries.isRunning(at: end))
        XCTAssertEqual(flurries.slots(at: end).older, .zero)
        XCTAssertEqual(flurries.slots(at: end).newer, .zero)
    }

    func testAHueThatIsNotFiniteIsNoFlurry() {
        var flurries = Flurries()
        flurries.reconcile([flurry("nan", hue: .nan), flurry("infinite", hue: .infinity)], now: 0)
        XCTAssertTrue(flurries.begun.isEmpty)
        flurries.reconcile([flurry("a")], now: 1)
        XCTAssertEqual(flurries.drawn(at: 1).map(\.number), [1], "A flurry that is none took a number")
    }

    func testAHueIsTakenRoundTheWheel() {
        var flurries = Flurries()
        flurries.reconcile([flurry("a", hue: 1.25), flurry("b", hue: -0.25)], now: 0)
        XCTAssertEqual(flurries.drawn(at: 0).map(\.hue), [0.25, 0.75])
    }

    func testAFlurryKeepsTheSaturationItWasGiven() {
        var flurries = Flurries()
        flurries.reconcile([SnowGlobeFlurry(id: "deep", hue: 0.60, saturation: 0.9), flurry("plain")], now: 0)
        XCTAssertEqual(flurries.drawn(at: 0).map(\.saturation), [0.9, 0.6])
        XCTAssertEqual(SnowGlobeFlurry.defaultSaturation, 0.6)
    }

    func testTheSlotsCarryTheSaturationsOfTheTwoDrawn() {
        var flurries = Flurries()
        flurries.reconcile([SnowGlobeFlurry(id: "a", hue: 0.60, saturation: 0.9)], now: 0)
        XCTAssertEqual(flurries.slots(at: 0).saturations, SIMD2(0, 0.9), "One flurry fills the newer slot")
        flurries.reconcile([SnowGlobeFlurry(id: "a", hue: 0.60, saturation: 0.9), flurry("b")], now: 1)
        XCTAssertEqual(flurries.slots(at: 1).saturations, SIMD2(0.9, 0.6))
        XCTAssertEqual(flurries.slots(at: 10).saturations, .zero)
    }

    func testASaturationIsBroughtIntoZeroToOne() {
        var flurries = Flurries()
        flurries.reconcile([SnowGlobeFlurry(id: "over", hue: 0.60, saturation: 1.4),
                            SnowGlobeFlurry(id: "under", hue: 0.60, saturation: -1)], now: 0)
        XCTAssertEqual(flurries.drawn(at: 0).map(\.saturation), [1, 0])
    }

    func testASaturationThatIsNotFiniteIsNoFlurry() {
        var flurries = Flurries()
        flurries.reconcile([SnowGlobeFlurry(id: "nan", hue: 0.60, saturation: .nan),
                            SnowGlobeFlurry(id: "infinite", hue: 0.60, saturation: -.infinity)], now: 0)
        XCTAssertTrue(flurries.begun.isEmpty)
    }

    func testOneNameTwiceInAListIsOneFlurry() {
        var flurries = Flurries()
        flurries.reconcile([flurry("a", hue: 0.10), flurry("a", hue: 0.42)], now: 0)
        XCTAssertEqual(flurries.begun, [Flurries.Begun(id: "a", hue: 0.10, saturation: 0.6, start: 0, number: 1)])
    }

    func testTheNumberComesRoundAndStaysWithinItsBound() {
        var flurries = Flurries()
        var numbers: [Int] = []
        for index in 0..<(2 * Flurries.numberCycle + 3) {
            flurries.reconcile([flurry("f\(index)")], now: Double(index) * 10)
            numbers.append(flurries.drawn(at: Double(index) * 10).last!.number)
        }
        XCTAssertTrue(numbers.allSatisfy { (1...Flurries.numberCycle).contains($0) },
                      "A number left 1...\(Flurries.numberCycle): \(numbers.max()!)")
        XCTAssertEqual(Array(numbers.prefix(Flurries.numberCycle)), Array(1...Flurries.numberCycle))
        XCTAssertEqual(numbers[Flurries.numberCycle], 1, "The number did not come around to 1")
        XCTAssertEqual(flurries.begun.count, 1, "Flurries that were unlisted and over were not forgotten")
    }

    func testAListOverTheLimitIsConsideredFromItsEnd() {
        let limit = SnowGlobeFlurry.maxListed
        var flurries = Flurries()
        flurries.reconcile((0..<1_000).map { flurry("f\($0)") }, now: 0)
        XCTAssertEqual(flurries.begun.map(\.id), (1_000 - limit..<1_000).map { "f\($0)" })
        XCTAssertEqual(flurries.begun.map(\.number), Array(1...limit), "A flurry not considered took a number")
        XCTAssertEqual(flurries.drawn(at: 0).map(\.id), ["f998", "f999"])
    }

    /// The limit on an id is counted in bytes of UTF-8, not in characters.
    func testAnIDLongerThanTheLimitIsNoFlurry() {
        let longest = String(repeating: "é", count: SnowGlobeFlurry.maxIDLength / 2)
        XCTAssertEqual(longest.utf8.count, SnowGlobeFlurry.maxIDLength)
        var flurries = Flurries()
        flurries.reconcile([flurry(longest + "x"), flurry(longest)], now: 0)
        XCTAssertEqual(flurries.begun.map(\.id), [longest])
        XCTAssertEqual(flurries.begun.map(\.number), [1], "The flurry that is none took a number")
    }

    /// An unlisted flurry with two newer ones running can never be drawn
    /// again, so it is forgotten at once; one that can still be drawn is kept.
    func testAnUnlistedFlurryIsForgottenOnceTwoNewerOnesRun() {
        var flurries = Flurries()
        flurries.reconcile([flurry("a")], now: 0)
        flurries.reconcile([flurry("b")], now: 1)
        XCTAssertEqual(flurries.begun.map(\.id), ["a", "b"], "A flurry that can still be drawn was forgotten")
        flurries.reconcile([flurry("c")], now: 2)
        XCTAssertEqual(flurries.begun.map(\.id), ["b", "c"])
        XCTAssertEqual(flurries.drawn(at: 2).map(\.id), ["b", "c"])
        flurries.reconcile([], now: 3)
        XCTAssertEqual(flurries.drawn(at: 6.5).map(\.id), ["c"])
    }

    /// A host may pass a wholly new list at every update, as long as the
    /// limit allows: what the globe holds stays within the flurries it
    /// considers and the two it may still draw.
    func testListsThatChangeWhollyAtEveryUpdateKeepWhatIsHeldBounded() {
        let bound = SnowGlobeFlurry.maxListed + Flurries.shown
        var flurries = Flurries()
        var most = 0
        for update in 0..<1_200 {
            let now = Double(update) / 120
            flurries.reconcile((0..<SnowGlobeFlurry.maxListed).map { flurry("\(update)-\($0)") }, now: now)
            most = max(most, flurries.begun.count)
            let newest = SnowGlobeFlurry.maxListed - 1
            XCTAssertEqual(flurries.drawn(at: now).map(\.id), ["\(update)-\(newest - 1)", "\(update)-\(newest)"])
        }
        XCTAssertLessThanOrEqual(most, bound)
    }

    // MARK: The wide ripple

    func testARippleBeginsWithItsFlurryAndOnlyThen() {
        var flurries = Flurries()
        let rippled = SnowGlobeFlurry(id: "a", hue: 1.25, ripple: .item("session"))
        flurries.reconcile([rippled], now: 3)
        XCTAssertEqual(flurries.ripples(at: 3), [Flurries.Ripple(origin: .item("session"), hue: 0.25, start: 3)],
                       "The ripple takes its flurry's hue, brought round the wheel")
        for tenth in 1...15 {
            flurries.reconcile([rippled], now: 3 + Double(tenth) / 10)
        }
        XCTAssertEqual(flurries.ripples.map(\.start), [3], "A name that stayed listed sent a second ripple")
        XCTAssertEqual(flurries.ripples(at: 3 + SnowGlobeFlurry.rippleDuration - 0.01).count, 1)
        XCTAssertTrue(flurries.ripples(at: 3 + SnowGlobeFlurry.rippleDuration).isEmpty, "The ripple outlasted its duration")
        flurries.reconcile([rippled], now: 10)
        XCTAssertTrue(flurries.ripples.isEmpty, "An over ripple was kept")
    }

    func testAFlurryWithoutARippleSendsNone() {
        var flurries = Flurries()
        flurries.reconcile([flurry("a"), SnowGlobeFlurry(id: "b", hue: .nan, ripple: .center)], now: 0)
        XCTAssertEqual(flurries.begun.map(\.id), ["a"])
        XCTAssertTrue(flurries.ripples(at: 0).isEmpty, "A flurry without a ripple, or no flurry, sent one")
    }

    func testAFifthRippleTakesTheOldestsPlace() {
        var flurries = Flurries()
        var listed: [SnowGlobeFlurry] = []
        for index in 0..<5 {
            listed.append(SnowGlobeFlurry(id: "\(index)", hue: 0.1, ripple: .center))
            flurries.reconcile(listed, now: Double(index) / 10)
        }
        XCTAssertEqual(flurries.ripples(at: 0.4).map(\.start), [0.1, 0.2, 0.3, 0.4])

        // Five begun in one list: the last four.
        var together = Flurries()
        together.reconcile((0..<5).map { SnowGlobeFlurry(id: "\($0)", hue: Float($0) / 10, ripple: .item("\($0)")) }, now: 0)
        XCTAssertEqual(together.ripples(at: 0).map(\.origin), (1..<5).map { .item("\($0)") })
        XCTAssertEqual(SnowGlobeFlurry.maxRipples, 4)
    }
}
