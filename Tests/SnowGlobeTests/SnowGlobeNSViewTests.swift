#if os(macOS)
import XCTest
import MetalKit
@testable import SnowGlobe

/// The globe as a plain AppKit view: the same inputs as the SwiftUI
/// view, and a renderer that is freed the moment the host says so.
@MainActor
final class SnowGlobeNSViewTests: XCTestCase {
    override func setUp() {
        super.setUp()
        screensAreAwakeForThisTest()   // not this Mac's display
    }

    private func metalView(in view: NSView) -> MTKView? {
        if let metal = view as? MTKView { return metal }
        return view.subviews.lazy.compactMap { self.metalView(in: $0) }.first
    }

    func testItsInputsReachTheRenderer() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let cloud = SnowGlobeConfiguration(particleCount: 20_000, presentation: .cloud, cloudScale: 1.5)
        let view = SnowGlobeNSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), activity: 0.3,
                                   configuration: cloud, visibility: .unchecked)
        XCTAssertNil(view.failure)
        XCTAssertTrue(view.isValid)
        let metal = try XCTUnwrap(metalView(in: view))
        XCTAssertEqual(metal.frame, view.bounds, "The globe fills the view")
        XCTAssertEqual(metal.autoresizingMask, [.width, .height])
        let renderer = try XCTUnwrap(metal.delegate as? ParticleRenderer)
        XCTAssertEqual(renderer.targetActivity, 0.3)
        XCTAssertTrue(renderer.cloud)
        XCTAssertEqual(renderer.cloudScale, 1.5)
        XCTAssertEqual(renderer.targetDensity, 20_000 / ParticleRenderer.baseParticleCount)
        XCTAssertTrue(view.isOpaque, "The cloud is drawn on opaque black")
        XCTAssertFalse(metal.isPaused)

        view.activity = 0.8
        XCTAssertEqual(renderer.targetActivity, 0.8)
        view.isConnected = false
        XCTAssertFalse(renderer.targetConnected)
        view.isConnected = true
        view.configuration.cloudScale = 2.5
        XCTAssertEqual(renderer.cloudScale, 2.5)
        view.configuration.cloudScale = 99
        XCTAssertEqual(renderer.cloudScale, SnowGlobeConfiguration.cloudScaleRange.upperBound, "Inputs are clamped as in SwiftUI")
        view.contextItems = [SnowGlobeContextItem(id: "a")]
        XCTAssertEqual(renderer.targetContextItems.map(\.id), ["a"])
        view.isPaused = true
        XCTAssertTrue(metal.isPaused)
        view.isPaused = false
        XCTAssertFalse(metal.isPaused)
        XCTAssertFalse(renderer.tracksPresentation)
        view.visibility = .presentation
        XCTAssertTrue(renderer.tracksPresentation, "Presentation visibility asks the frames to report being shown")

        // The glass globe on a see-through background is not opaque; the appearance reaches the renderer.
        view.configuration = SnowGlobeConfiguration(appearance: .light, transparentBackground: true)
        XCTAssertFalse(renderer.cloud)
        XCTAssertEqual(renderer.targetDark, 0)
        XCTAssertFalse(view.isOpaque)
    }

    /// The reason this view exists: a host can free the renderer (about
    /// 140 MB) when it chooses, without waiting for the view to be released.
    func testInvalidatingStopsTheDrawingAndFreesTheRendererAtOnce() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let view = SnowGlobeNSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), visibility: .presentation)
        let metal = try XCTUnwrap(metalView(in: view))
        weak var renderer = metal.delegate as? ParticleRenderer
        XCTAssertNotNil(renderer)
        XCTAssertFalse(metal.isPaused)

        view.invalidate()
        XCTAssertFalse(view.isValid)
        XCTAssertTrue(metal.isPaused, "The Metal view went on drawing")
        XCTAssertNil(metal.delegate)
        XCTAssertTrue(view.subviews.isEmpty, "The Metal view is still in place")
        XCTAssertNil(renderer, "The renderer and its buffers were not freed")
        XCTAssertFalse(view.isOpaque)

        // Afterwards it is inert, not fragile.
        view.activity = 0.9
        view.isPaused = false
        view.configuration = SnowGlobeConfiguration(presentation: .cloud)
        view.invalidate()
        XCTAssertTrue(metal.isPaused)
        XCTAssertFalse(view.isUnseen)
    }

    /// Under presentation visibility the host is told when the globe finds
    /// that none of its frames reaches a screen, and when one does again.
    /// (The screen saver uses this to give another view the chance.)
    func testTheHostIsToldWhenTheGlobeIsUnseen() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let view = SnowGlobeNSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64), visibility: .presentation)
        let metal = try XCTUnwrap(metalView(in: view) as? PacedMTKView)
        let pacer = try XCTUnwrap(metal.pacer)
        let renderer = try XCTUnwrap(metal.delegate as? ParticleRenderer)
        var clock: CFTimeInterval = 100
        pacer.now = { clock }
        var reports: [Bool] = []
        view.onUnseenChange = { reports.append($0) }
        XCTAssertFalse(view.isUnseen)
        // The allowance is counted from when the proof was first asked for, on the real clock.
        clock = CACurrentMediaTime() + FramePacer.unseenAfter + 1
        pacer.checkDisplayProof()
        XCTAssertTrue(view.isUnseen)
        XCTAssertEqual(reports, [true])
        clock += 1
        renderer.presentation.frameShown(at: clock)
        pacer.checkDisplayProof()
        XCTAssertFalse(view.isUnseen)
        XCTAssertEqual(reports, [true, false])
        // Pausing an unseen globe ends "unseen" (it is simply stopped), and says so once.
        clock += FramePacer.unseenAfter + 1
        pacer.checkDisplayProof()
        XCTAssertEqual(reports, [true, false, true])
        view.isPaused = true
        XCTAssertFalse(view.isUnseen)
        XCTAssertEqual(reports, [true, false, true, false])
        // After invalidate() nothing more is reported.
        view.isPaused = false
        view.invalidate()
        XCTAssertFalse(view.isUnseen)
        XCTAssertEqual(reports, [true, false, true, false])
    }

    func testAssistiveTechnologyIsToldWhatTheSwiftUIViewTells() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let view = SnowGlobeNSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64), activity: 0.3)
        XCTAssertTrue(view.isAccessibilityElement())
        XCTAssertEqual(view.accessibilityLabel(), "Snow Globe activity")
        XCTAssertEqual(view.accessibilityValue() as? String, "30 percent")
        view.contextItems = [SnowGlobeContextItem(id: "a"), SnowGlobeContextItem(id: "b", state: .committed)]
        XCTAssertEqual(view.accessibilityValue() as? String, "30 percent, 1 file attached")
        view.isConnected = false
        XCTAssertEqual(view.accessibilityValue() as? String, "Disconnected, 1 file attached")
        XCTAssertEqual(MetalGlobe.accessibilityValue(activity: .nan, isConnected: true, contextItems: []), "0 percent")
    }

    func testAHostsDescriptionOfItsContextItemsTakesThePlaceOfTheFileCount() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let view = SnowGlobeNSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64), activity: 0.25)
        view.contextItems = [SnowGlobeContextItem(id: "a"), SnowGlobeContextItem(id: "b"),
                             SnowGlobeContextItem(id: "c", state: .committed)]
        view.contextItemsDescription = "2 sessions, 1 working"
        XCTAssertEqual(view.accessibilityValue() as? String, "25 percent, 2 sessions, 1 working")
        view.contextItems = []
        XCTAssertEqual(view.accessibilityValue() as? String, "25 percent, 2 sessions, 1 working")
        view.contextItemsDescription = ""
        XCTAssertEqual(view.accessibilityValue() as? String, "25 percent")
        view.isConnected = false
        XCTAssertEqual(view.accessibilityValue() as? String, "Disconnected")
        view.contextItemsDescription = "1 session"
        XCTAssertEqual(view.accessibilityValue() as? String, "Disconnected, 1 session")
        view.contextItemsDescription = nil
        view.contextItems = [SnowGlobeContextItem(id: "a")]
        XCTAssertEqual(view.accessibilityValue() as? String, "Disconnected, 1 file attached")
    }

    func testReleasingTheViewWithoutInvalidatingFreesTheRendererToo() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        weak var renderer: ParticleRenderer?
        var metal: MTKView?
        autoreleasepool {
            let view = SnowGlobeNSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
            metal = metalView(in: view)
            renderer = metal?.delegate as? ParticleRenderer
            XCTAssertNotNil(renderer)
        }
        XCTAssertNil(renderer, "Letting go of the view did not free the renderer")
        XCTAssertEqual(metal?.isPaused, true, "The Metal view of a released host went on drawing")
    }
}
#endif
