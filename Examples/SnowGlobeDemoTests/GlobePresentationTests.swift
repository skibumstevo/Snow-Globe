import XCTest
@testable import SnowGlobe

/// The app's side of the floating globe: its options, and the slider's stored
/// size kept in step with the panel's when both can change it. Nothing here
/// puts a window on screen.
@MainActor
final class GlobePresentationTests: XCTestCase {
    /// The link asks the panel to change only when the host's value really
    /// changed; a reported size coming back from the host asks for nothing.
    func testTheLinkPassesHostChangesOnlyAndNeverEchoes() {
        var link = PanelSizeLink(size: 420)
        link.hostChanged(420)
        XCTAssertNil(link.takeRequest(), "An unchanged value is not a request")
        link.hostChanged(600)   // the slider
        XCTAssertEqual(link.takeRequest(), 600)
        XCTAssertNil(link.takeRequest(), "A request is taken once")

        let reported = 523.370000000001   // an awkward value: nothing may round it
        XCTAssertEqual(link.panelReported(reported), reported)
        link.hostChanged(reported)   // the host stored it; SwiftUI brings it back
        XCTAssertNil(link.takeRequest(), "The panel's own report came back as a request")
        XCTAssertEqual(link.size, reported)

        // A slider move followed by a report before the panel took it: the
        // panel's newer size wins and nothing is sent back to it.
        link.hostChanged(300)
        XCTAssertEqual(link.panelReported(700), 700)
        XCTAssertNil(link.takeRequest())
    }

    /// The whole loop with a real panel and the app's coordinator: scroll,
    /// report, the host stores and sends its value back, before the next frame
    /// or with that frame between the update and its presenting; then a slider
    /// move. Each frame makes exactly one resize, the host's value equals the
    /// panel's exactly, and the host never causes a resize of its own except
    /// for the slider.
    func testScrollAndSliderNeverChaseEachOther() {
        let visible = NSRect(x: 0, y: 25, width: 2560, height: 1410)
        let fixture = PanelFixture(.init(size: 420, gestureSizeRange: 80...FloatingSnowGlobePanel.Options.sizeRange.upperBound),
                                   screens: [GlobeScreen(frame: visible, visibleFrame: visible)], placed: false, closedAfter: self)
        let panel = fixture.panel

        // The host: a stored value (the slider's `globeSize`) and the app's coordinator.
        var stored = 420.0
        let coordinator = GlobeSurface.Coordinator(globe: SnowGlobeView(), panelSize: stored)
        var reports = 0
        coordinator.panelResized = { size in
            reports += 1
            stored = size
        }
        coordinator.forwardReports(from: panel)
        // SwiftUI's update hands the host's value to the coordinator
        // (updateNSView); the panel is resized from it later, on the next turn
        // of the main loop (present(in:)). A frame can come in between.
        func swiftUIUpdate() { coordinator.sizeLink.hostChanged(stored) }
        func present() { coordinator.sizeLink.applyRequest(to: panel) }
        func hostUpdate() { swiftUIUpdate(); present() }

        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(10, phase: .began))
        for frame in 0..<20 {
            for _ in 0..<3 { fixture.gestureView.scrollWheel(with: GestureEvents.scroll(frame % 5 == 4 ? -7 : 9, phase: .changed)) }
            let changes = fixture.frameChanges {
                if frame.isMultiple(of: 2) {
                    // The update caused by the last report was on its way
                    // when the frame came.
                    swiftUIUpdate()
                    fixture.frame()
                    present()
                } else {
                    fixture.frame()
                }
            }
            XCTAssertEqual(changes, ["resize"], "Frame \(frame): not exactly one resize, or the host's echo resized the panel")
            if frame.isMultiple(of: 2) {
                // The update caused by storing the report, before the next frame.
                XCTAssertEqual(fixture.frameChanges { hostUpdate() }, [], "Frame \(frame): the host's echo resized the panel")
            }
            XCTAssertEqual(stored, Double(panel.options.size), "Frame \(frame): host and panel differ")
            XCTAssertEqual(panel.window.frame.width, panel.options.size, accuracy: 1, "AppKit rounds the frame to whole points")
        }
        XCTAssertEqual(reports, 20)
        fixture.gestureView.scrollWheel(with: GestureEvents.scroll(0, phase: .ended))

        // The slider: one resize, no report.
        stored = 300
        XCTAssertEqual(fixture.frameChanges { hostUpdate() }, ["resize"])
        XCTAssertEqual(panel.options.size, 300)
        XCTAssertEqual(reports, 20, "A slider move was reported back as a gesture")
        XCTAssertEqual(fixture.frameChanges { hostUpdate() }, [])
    }

    /// The controls' least height holds them in their tallest state at the
    /// smallest width, as measured off screen with Claude as the source: 992
    /// points floating, and embedded 769 for the header and the controls
    /// with 240 for the globe between them.
    func testTheControlsLeastHeightHoldsTheTallestControls() {
        XCTAssertGreaterThanOrEqual(GlobeSurface.controlsMinimumHeight, 992, "Floating")
        XCTAssertGreaterThanOrEqual(GlobeSurface.controlsMinimumHeight, 769 + 240, "Embedded")
    }

    /// The controls window opens at the size wanted where the screen has
    /// room for it, at what the screen shows below the title bar where it
    /// has not, and never below the window's smallest height.
    func testTheControlsWindowOpensNoTallerThanItsScreenShows() {
        let wanted = NSSize(width: 1000, height: 968)
        XCTAssertEqual(GlobeSurface.openingContentSize(wanted, visibleHeight: 1415, titleBarHeight: 28), wanted)
        XCTAssertEqual(GlobeSurface.openingContentSize(wanted, visibleHeight: 996, titleBarHeight: 28), wanted)
        XCTAssertEqual(GlobeSurface.openingContentSize(wanted, visibleHeight: 875, titleBarHeight: 28),
                       NSSize(width: 1000, height: 847), "A 13-inch laptop's screen with the Dock showing")
        XCTAssertEqual(GlobeSurface.openingContentSize(wanted, visibleHeight: 300, titleBarHeight: 28),
                       NSSize(width: 1000, height: GlobeSurface.controlsWindowMinimumHeight))
    }

    /// The app's smallest floating size is 80 points; the panel's options let
    /// scroll and pinch reach it, up to the top of the library's range, and a
    /// panel made from them at 80 is 80 wide. The panel is on every Space and
    /// remembers its place under the name it has always had.
    func testTheSmallestFloatingSizeIs80Points() {
        XCTAssertEqual(GlobeSurface.smallestPanelSize, 80)
        let options = GlobeSurface.panelOptions(size: 80)
        XCTAssertEqual(options.gestureSizeRange, 80...FloatingSnowGlobePanel.Options.sizeRange.upperBound)
        XCTAssertTrue(options.appearsOnAllSpaces)
        XCTAssertEqual(options.frameAutosaveName, "SnowGlobeFloatingPanel", "A new name would lose the saved place")
        let panel = FloatingSnowGlobePanel(options: {
            var options = options
            options.frameAutosaveName = nil   // nothing of the tests is remembered
            return options
        }())
        addTeardownBlock { panel.close() }
        XCTAssertEqual(panel.window.frame.width, 80, "The library does not allow the app's smallest size")
    }

    /// The size remembered from the last launch is kept inside the
    /// slider's range: 80 stays 80, 40 becomes 80, and one larger than the
    /// largest screen allows becomes that largest.
    func testTheRememberedSizeIsKeptBetweenTheSmallestAndWhatFits() {
        XCTAssertEqual(GlobeSurface.rememberedPanelSize(80, largest: 1410), 80)
        XCTAssertEqual(GlobeSurface.rememberedPanelSize(40, largest: 1410), 80)
        XCTAssertEqual(GlobeSurface.rememberedPanelSize(523.25, largest: 1410), 523.25)
        XCTAssertEqual(GlobeSurface.rememberedPanelSize(2000, largest: 1410), 1410)
    }

    /// The whole loop with the app's own options and a real panel: a
    /// double-click out and back reports each new size once, the host stores
    /// it and sends its value back, and neither that echo nor the report
    /// causes a second placement of the window. The slider (the host's
    /// stored value) shows the full size while the globe is out and the
    /// earlier size once it is back.
    func testADoubleClickAndTheSliderNeverChaseEachOther() {
        var options = GlobeSurface.panelOptions(size: 420)
        options.frameAutosaveName = nil   // nothing of the tests is remembered
        let visible = NSRect(x: 0, y: 0, width: 2560, height: 1410)
        let fixture = PanelFixture(options, screens: [GlobeScreen(frame: visible, visibleFrame: visible)], closedAfter: self)
        let panel = fixture.panel

        var stored = 420.0
        let coordinator = GlobeSurface.Coordinator(globe: SnowGlobeView(), panelSize: stored)
        var reports: [Double] = []
        coordinator.panelResized = { size in
            reports.append(size)
            stored = size
        }
        coordinator.forwardReports(from: panel)
        func hostUpdate() {
            coordinator.sizeLink.hostChanged(stored)
            coordinator.sizeLink.applyRequest(to: panel)
        }
        let place = panel.window.frame

        // Each time, the update caused by storing the report follows.
        XCTAssertEqual(fixture.frameChanges { fixture.doubleClick(); hostUpdate() }, ["resize"],
                       "Out: more than one change of the frame, or the host's echo placed it again")
        XCTAssertEqual(panel.window.frame, NSRect(x: 575, y: 0, width: 1410, height: 1410))
        XCTAssertEqual(stored, 1410, "The slider does not show the full size while the globe is out")

        XCTAssertEqual(fixture.frameChanges { fixture.doubleClick(); hostUpdate() }, ["resize"],
                       "Back: more than one change of the frame, or the host's echo placed it again")
        XCTAssertEqual(panel.window.frame, place)
        XCTAssertEqual(stored, 420, "The slider does not show the earlier size once the globe is back")
        XCTAssertEqual(reports, [1410, 420])

        // A slider move just before the double-click, not yet taken by the
        // panel: the double-click's size wins and nothing is sent back to it.
        stored = 300
        coordinator.sizeLink.hostChanged(stored)
        fixture.doubleClick()
        hostUpdate()
        XCTAssertEqual(panel.options.size, 1410)
        XCTAssertEqual(stored, 1410)
    }
}
