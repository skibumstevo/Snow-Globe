import AppKit
import XCTest

/// The sign that an update waits: when it shows, its words, and the
/// snowflake with the dot, drawn off screen; and the session around it: while
/// an update is open, and what a reopen of the app then does.
final class UpdateSignTests: XCTestCase {
    private func waiting(_ version: String = "1.2.2") -> UpdateSign {
        var sign = UpdateSign()
        sign.updateFound(displayVersion: version, userInitiated: false)
        return sign
    }

    // MARK: The rule

    func testNothingWaitsAtFirst() {
        let sign = UpdateSign()
        XCTAssertFalse(sign.isWaiting)
        XCTAssertNil(sign.waitingVersion)
    }

    func testAnUpdateFoundBySparklesOwnCheckWaits() {
        XCTAssertEqual(waiting().waitingVersion, "1.2.2")
    }

    /// Sparkle shows the answer to a check the person asked for at once.
    func testAnUpdateFoundByACheckThePersonAskedForDoesNotWait() {
        var sign = UpdateSign()
        sign.updateFound(displayVersion: "1.2.2", userInitiated: true)
        XCTAssertFalse(sign.isWaiting)
    }

    func testACheckThePersonAskedForLeavesAWaitingUpdateAsItIs() {
        var sign = waiting()
        sign.updateFound(displayVersion: "1.2.3", userInitiated: true)
        XCTAssertEqual(sign.waitingVersion, "1.2.2")
    }

    func testAnUpdateSeenOrEndedNoLongerWaits() {
        var sign = waiting()
        sign.updateNoLongerWaits()
        XCTAssertFalse(sign.isWaiting)
        XCTAssertEqual(sign, UpdateSign())
    }

    func testANewerUpdateTakesThePlaceOfOneThatWaits() {
        var sign = waiting()
        sign.updateFound(displayVersion: "1.2.3", userInitiated: false)
        XCTAssertEqual(sign.waitingVersion, "1.2.3")
    }

    // MARK: The session

    private func session(foundBy userInitiated: Bool) -> UpdateSession {
        var session = UpdateSession()
        session.updateFound(displayVersion: "1.2.2", userInitiated: userInitiated)
        return session
    }

    func testNothingIsOpenAtFirst() {
        let session = UpdateSession()
        XCTAssertFalse(session.isUpdateOpen)
        XCTAssertEqual(session.sign, UpdateSign())
        XCTAssertEqual(session.reopenAnswer, .showControls)
    }

    func testAnUpdateFoundBySparklesOwnCheckIsASignAndOpen() {
        let session = session(foundBy: false)
        XCTAssertEqual(session.sign.waitingVersion, "1.2.2")
        XCTAssertTrue(session.isUpdateOpen)
        XCTAssertEqual(session.reopenAnswer, .bringUpdateForward)
    }

    /// Sparkle's window is on screen once the update is seen, so a reopen
    /// still brings it forward.
    func testAnUpdateSeenIsNoSignButStaysOpen() {
        var session = session(foundBy: false)
        session.updateSeen()
        XCTAssertFalse(session.sign.isWaiting)
        XCTAssertTrue(session.isUpdateOpen)
        XCTAssertEqual(session.reopenAnswer, .bringUpdateForward)
    }

    func testAFinishedSessionLeavesNoSignAndNothingOpen() {
        for seen in [false, true] {
            var session = session(foundBy: false)
            if seen { session.updateSeen() }
            session.sessionFinished()
            XCTAssertEqual(session, UpdateSession(), "seen: \(seen)")
            XCTAssertEqual(session.reopenAnswer, .showControls, "seen: \(seen)")
        }
    }

    /// The sign stays as it was while such an update opens and closes, so
    /// nothing in the menu bar or the notifications changes with it.
    func testAnUpdateFoundByACheckThePersonAskedForIsOpenWithoutASign() {
        var session = session(foundBy: true)
        XCTAssertEqual(session.sign, UpdateSign())
        XCTAssertTrue(session.isUpdateOpen)
        XCTAssertEqual(session.reopenAnswer, .bringUpdateForward)
        session.sessionFinished()
        XCTAssertEqual(session, UpdateSession())
        XCTAssertEqual(session.reopenAnswer, .showControls)
    }

    /// A check that finds nothing ends its session too.
    func testAFinishWithNothingFoundChangesNothing() {
        var session = UpdateSession()
        session.sessionFinished()
        XCTAssertEqual(session, UpdateSession())
    }

    // MARK: The words

    func testTheWordsNameTheVersion() {
        let sign = waiting()
        XCTAssertEqual(sign.menuTitle, "Update to Snow Globe 1.2.2…")
        XCTAssertEqual(sign.notificationBody, "Snow Globe 1.2.2 is available.")
        XCTAssertEqual(UpdateSign.notificationTitle, "Snow Globe")
    }

    func testNoWordsWhileNothingWaits() {
        XCTAssertNil(UpdateSign().menuTitle)
        XCTAssertNil(UpdateSign().notificationBody)
    }

    // MARK: The image

    private var plain: NSImage { UpdateSign().statusImage! }
    private var dotted: NSImage { waiting().statusImage! }

    func testBothImagesAreTemplates() {
        XCTAssertTrue(plain.isTemplate)
        XCTAssertTrue(dotted.isTemplate)
    }

    func testVoiceOverHearsWhetherAnUpdateWaits() {
        XCTAssertEqual(plain.accessibilityDescription, "Snow Globe")
        XCTAssertEqual(dotted.accessibilityDescription, "Snow Globe, update available")
    }

    /// Without an update the image is the plain symbol, as the app has
    /// always made it.
    func testWithoutAnUpdateTheImageIsTheSnowflakeSymbol() {
        let symbol = NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Snow Globe")!
        XCTAssertEqual(plain.size, symbol.size)
        XCTAssertEqual(plain.alignmentRect, symbol.alignmentRect)
        XCTAssertEqual(plain.tiffRepresentation, symbol.tiffRepresentation)
    }

    /// Drawn centered in the 18-point box, the two images differ only inside
    /// the dot and the space cleared around it; the dot is filled and the
    /// space around it is clear, also where the snowflake was.
    func testTheDotIsAddedWhereThePictureHasItAndNothingElseChanges() {
        let scale = 2
        let side = Int(UpdateSign.boxSide)
        func draw(_ image: NSImage) -> NSBitmapImageRep {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side * scale, pixelsHigh: side * scale,
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = NSSize(width: side, height: side)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let origin = NSPoint(x: (CGFloat(side) - image.size.width) / 2, y: (CGFloat(side) - image.size.height) / 2)
            image.draw(in: NSRect(origin: origin, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }
        let without = draw(plain), with = draw(dotted)
        let radius = UpdateSign.dotDiameter / 2, cleared = radius + UpdateSign.dotClearance
        var filled = 0, clearedOfFlake = 0
        for y in 0..<(side * scale) {
            for x in 0..<(side * scale) {
                // The pixel's center in points, from the box's lower left.
                let point = NSPoint(x: (CGFloat(x) + 0.5) / CGFloat(scale), y: CGFloat(side) - (CGFloat(y) + 0.5) / CGFloat(scale))
                let distance = hypot(point.x - UpdateSign.dotCenterInBox.x, point.y - UpdateSign.dotCenterInBox.y)
                let alphaWith = with.colorAt(x: x, y: y)!.alphaComponent
                if distance > cleared + 0.5 {
                    XCTAssertEqual(alphaWith, without.colorAt(x: x, y: y)!.alphaComponent, accuracy: 0.02,
                                   "outside the dot at \(point)")
                } else if distance < radius - 0.4 {
                    XCTAssertGreaterThan(alphaWith, 0.95, "inside the dot at \(point)")
                    filled += 1
                } else if distance > radius + 0.4 && distance < cleared - 0.4 {
                    XCTAssertLessThan(alphaWith, 0.05, "in the space around the dot at \(point)")
                    if without.colorAt(x: x, y: y)!.alphaComponent > 0.5 { clearedOfFlake += 1 }
                }
            }
        }
        XCTAssertGreaterThan(filled, 50)
        XCTAssertGreaterThan(clearedOfFlake, 0, "the space around the dot is cut out of the snowflake")
    }

    /// The menu bar's own button, never shown: it lays both images out at the
    /// same size, so the item keeps its width when the dot comes and goes.
    func testTheStatusBarButtonKeepsItsSize() {
        func size(of image: NSImage) -> NSSize {
            let button = NSStatusBarButton(frame: .zero)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.image = image
            return button.intrinsicContentSize
        }
        XCTAssertEqual(size(of: dotted), size(of: plain))
    }

    /// A plain borderless button, never shown, draws the snowflake in the
    /// same place with the dot as without it.
    func testAButtonDrawsTheSnowflakeInTheSamePlace() {
        let bounds = NSRect(x: 0, y: 0, width: 24, height: 22)
        func render(_ image: NSImage) -> NSBitmapImageRep {
            let button = NSButton(frame: bounds)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.image = image
            button.appearance = NSAppearance(named: .aqua)
            let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds)!
            button.cacheDisplay(in: button.bounds, to: rep)
            return rep
        }
        let without = render(plain), with = render(dotted)
        let scale = CGFloat(without.pixelsWide) / bounds.width
        // The snowflake is centered in the button; the dot sits off its
        // center as far as off the center of the 18-point box.
        let dotCenter = NSPoint(x: bounds.midX + UpdateSign.dotCenterInBox.x - UpdateSign.boxSide / 2,
                                y: bounds.midY + UpdateSign.dotCenterInBox.y - UpdateSign.boxSide / 2)
        let cleared = UpdateSign.dotDiameter / 2 + UpdateSign.dotClearance
        var differing = 0
        for y in 0..<without.pixelsHigh {
            for x in 0..<without.pixelsWide {
                let point = NSPoint(x: (CGFloat(x) + 0.5) / scale, y: bounds.height - (CGFloat(y) + 0.5) / scale)
                let a = without.colorAt(x: x, y: y)!.alphaComponent, b = with.colorAt(x: x, y: y)!.alphaComponent
                if hypot(point.x - dotCenter.x, point.y - dotCenter.y) > cleared + 0.5 {
                    XCTAssertEqual(a, b, accuracy: 0.02, "outside the dot at \(point)")
                } else if abs(a - b) > 0.02 {
                    differing += 1
                }
            }
        }
        XCTAssertGreaterThan(differing, 0, "the dot shows in the button")
    }
}
