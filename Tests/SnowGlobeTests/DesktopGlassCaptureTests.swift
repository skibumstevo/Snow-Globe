#if os(macOS)
import Combine
import CoreVideo
import XCTest
@testable import SnowGlobe

final class DesktopGlassCaptureTests: XCTestCase {
    func testViewportIsNormalizedWithTopLeftOrigin() {
        let screen = NSRect(x: 0, y: 0, width: 2000, height: 1000)
        // A 200 × 200 lens whose bottom-left corner is 100 pt right of and 100 pt above the screen's.
        let viewport = DesktopGlassCapture.viewport(of: NSRect(x: 100, y: 100, width: 200, height: 200), onScreen: screen)
        XCTAssertEqual(viewport.origin.x, 0.05, accuracy: 1e-9)
        XCTAssertEqual(viewport.origin.y, 0.7, accuracy: 1e-9)
        XCTAssertEqual(viewport.width, 0.1, accuracy: 1e-9)
        XCTAssertEqual(viewport.height, 0.2, accuracy: 1e-9)
    }

    func testViewportOnADisplayLeftOfAndAboveTheMainOne() {
        let screen = NSRect(x: -1440, y: 200, width: 1440, height: 900)
        // A lens in the display's top-left corner.
        let viewport = DesktopGlassCapture.viewport(of: NSRect(x: -1440, y: 860, width: 240, height: 240), onScreen: screen)
        XCTAssertEqual(viewport.origin.x, 0, accuracy: 1e-9)
        XCTAssertEqual(viewport.origin.y, 0, accuracy: 1e-9)
        XCTAssertEqual(viewport.width, 240.0 / 1440, accuracy: 1e-9)
        XCTAssertEqual(viewport.height, 240.0 / 900, accuracy: 1e-9)
    }

    /// The capture looks again at where its window is when that window is
    /// moved and when it is given a new size, since a frame given a new size
    /// posts a resize and no move even when its origin changed too. Nothing
    /// is wanted here, so this shows that the capture looks again, not what
    /// it then sees (that needs a window on a screen and Screen Recording).
    @MainActor
    func testTheCaptureFollowsItsWindowsResizesAsItFollowsItsMoves() {
        func panel() -> NSPanel {
            let panel = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 160, height: 160),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            addTeardownBlock { panel.close() }
            return panel
        }
        let followed = panel(), other = panel()
        let capture = DesktopGlassCapture()
        capture.update(window: followed, active: false)
        var looks = capture.refreshCount

        followed.setFrameOrigin(NSPoint(x: 300, y: 200))
        XCTAssertEqual(capture.refreshCount - looks, 1, "A move was not followed")
        looks = capture.refreshCount
        // Around its center: the origin changes, yet AppKit calls it a resize only.
        followed.setFrame(NSRect(x: 0, y: 0, width: 760, height: 760), display: false)
        XCTAssertEqual(capture.refreshCount - looks, 1, "A resize was not followed")
        looks = capture.refreshCount
        // From a corner: the origin stays.
        followed.setFrame(NSRect(x: 0, y: 0, width: 200, height: 200), display: false)
        XCTAssertEqual(capture.refreshCount - looks, 1, "A resize from a corner was not followed")
        looks = capture.refreshCount

        other.setFrame(NSRect(x: 50, y: 50, width: 500, height: 500), display: false)
        other.setFrameOrigin(NSPoint(x: 80, y: 80))
        XCTAssertEqual(capture.refreshCount, looks, "Another window's move or resize was followed")
    }

    /// A capture the floating panel no longer uses is told to stop: replaced
    /// by another, or cleared, it lets go of the panel's window and no longer
    /// follows it, while the new one does. The panel is shown far off every
    /// screen, so that it counts as shown and nothing appears.
    @MainActor
    func testACaptureReplacedOrClearedLetsGoOfThePanelsWindow() {
        let fixture = PanelFixture(size: 300, closedAfter: self)
        let window = fixture.panel.window
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        fixture.panel.show(NSView(frame: .zero))
        XCTAssertTrue(window.isVisible)
        let first = DesktopGlassCapture(), second = DesktopGlassCapture()
        fixture.panel.capture = first
        var looks = first.refreshCount
        window.setFrameOrigin(NSPoint(x: -21_000, y: -20_000))
        XCTAssertEqual(first.refreshCount - looks, 1, "The capture does not follow the shown panel's window")

        fixture.panel.capture = second
        looks = first.refreshCount
        var newLooks = second.refreshCount
        window.setFrameOrigin(NSPoint(x: -22_000, y: -20_000))
        XCTAssertEqual(first.refreshCount, looks, "The replaced capture still follows the panel's window")
        XCTAssertEqual(second.refreshCount - newLooks, 1, "The new capture does not follow the panel's window")

        fixture.panel.capture = nil
        newLooks = second.refreshCount
        window.setFrameOrigin(NSPoint(x: -23_000, y: -20_000))
        XCTAssertEqual(second.refreshCount, newLooks, "The cleared capture still follows the panel's window")
    }

    /// A capture handed on to a second panel follows that panel's window,
    /// and the first panel letting go of it afterwards does not stop that.
    @MainActor
    func testACaptureHandedToAnotherPanelStillFollowsItWhenTheFirstLetsGo() {
        let first = PanelFixture(size: 300, closedAfter: self)
        let next = PanelFixture(size: 300, closedAfter: self)
        first.panel.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        next.panel.window.setFrameOrigin(NSPoint(x: -21_000, y: -20_000))
        first.panel.show(NSView(frame: .zero))
        next.panel.show(NSView(frame: .zero))
        XCTAssertTrue(first.panel.window.isVisible)
        XCTAssertTrue(next.panel.window.isVisible)
        let capture = DesktopGlassCapture()
        first.panel.capture = capture
        next.panel.capture = capture
        var looks = capture.refreshCount
        next.panel.window.setFrameOrigin(NSPoint(x: -22_000, y: -20_000))
        XCTAssertEqual(capture.refreshCount - looks, 1, "The capture does not follow the second panel's window")

        first.panel.capture = nil
        looks = capture.refreshCount
        next.panel.window.setFrameOrigin(NSPoint(x: -23_000, y: -20_000))
        XCTAssertEqual(capture.refreshCount - looks, 1, "The first panel letting go stopped the capture for the second")
    }

    func testRetryBackOffDoublesAndIsCapped() {
        let delays = (1...8).map { DesktopGlassCapture.retryDelay(afterFailures: $0) }
        XCTAssertEqual(delays, [2, 4, 8, 16, 32, 60, 60, 60])
    }

    /// A failure schedules a retry: failures in a row lengthen the wait, and
    /// the retry runs by itself, without Retry.
    @MainActor
    func testAFailureRetriesByItself() async throws {
        let capture = DesktopGlassCapture()
        capture.fail("test failure")
        XCTAssertEqual(capture.state, .failed("test failure"))
        XCTAssertEqual(capture.pendingRetryDelay, 2)
        capture.fail("test failure")
        XCTAssertEqual(capture.consecutiveFailures, 2)
        XCTAssertEqual(capture.pendingRetryDelay, 4)

        // Nothing is wanted here, so a retry ends in .off, never at the screen.
        let fresh = DesktopGlassCapture()
        fresh.fail("test failure")
        let retried = expectation(description: "The retry after 2 seconds ran")
        let watch = fresh.$state.first { $0 == .off }.sink { _ in retried.fulfill() }
        await fulfillment(of: [retried], timeout: 10)
        watch.cancel()
        XCTAssertEqual(fresh.state, .off)
        XCTAssertNil(fresh.pendingRetryDelay)
    }

    /// A frame as the stream would hand it over.
    @MainActor
    private func store(into capture: DesktopGlassCapture) {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &pixels)
        capture.backdrop.store(pixels!)
    }

    /// Paused, the capture keeps its last frame for a while, so a globe that
    /// soon wakes still has the desktop behind its glass, and then lets go of
    /// it. Looking again while paused does not push that moment out.
    @MainActor
    func testAPausedCaptureLetsGoOfItsFrameAfterAWhile() async throws {
        let capture = DesktopGlassCapture()
        capture.pausedFrameLifetime = 1.2
        store(into: capture)
        capture.pause()
        XCTAssertEqual(capture.state, .paused)
        XCTAssertNotNil(capture.backdrop.snapshot(), "The frame was let go at once")

        try await Task.sleep(for: .seconds(0.6))
        capture.pause()   // a second look while paused
        XCTAssertNotNil(capture.backdrop.snapshot(), "The frame was let go too soon")
        try await Task.sleep(for: .seconds(1.1))   // at 1.7 s; pushed out, the time would be 1.8 s
        XCTAssertEqual(capture.state, .paused)
        XCTAssertNil(capture.backdrop.snapshot(), "The paused capture still holds its frame, or a second look put the moment off")
    }

    /// Leaving the pause cancels the letting go: it does not fire later on the
    /// frame of a new pause before that pause's own time is up.
    @MainActor
    func testLeavingThePauseCancelsTheLettingGo() async throws {
        let capture = DesktopGlassCapture()
        capture.pausedFrameLifetime = 1.2
        store(into: capture)
        capture.pause()
        try await Task.sleep(for: .seconds(0.8))
        capture.update(window: nil, active: false)   // nothing wanted: the pause ends
        XCTAssertEqual(capture.state, .off)
        store(into: capture)
        capture.pause()

        try await Task.sleep(for: .seconds(0.8))   // at 1.6 s: past the first pause's time, before the second's
        XCTAssertNotNil(capture.backdrop.snapshot(), "The first pause's letting go fired on the second pause's frame")
        try await Task.sleep(for: .seconds(0.8))   // at 2.4 s
        XCTAssertNil(capture.backdrop.snapshot(), "The second pause did not let go of its frame")
    }
}
#endif
