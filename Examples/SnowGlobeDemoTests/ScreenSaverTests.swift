import XCTest
import MetalKit
@testable import SnowGlobe

/// The screen saver: the look the app passes on to it, when its cloud
/// exists, what the cloud shows (the app's globe; the mirror itself is in
/// GlobeMirrorTests), and installing it from the app. Everything here works
/// in scratch folders; nothing touches the real Screen Savers folder or the
/// real look file, no helper process is ended, nothing is put on screen, and
/// nothing is posted to a running copy of the app. SnowGlobeScreenSaverView
/// is not compiled into the tests, so that the ScreenSaver framework is never
/// loaded into the test process; scripts/check-saver.sh exercises it in the
/// built bundle.
@MainActor
final class ScreenSaverTests: XCTestCase {
    private let files = FileManager.default
    private var scratch: URL!
    /// Windows that hold the stages of one test (never shown).
    private var windows: [NSWindow] = []
    private var stages: [CloudStage] = []
    /// How often a test's installer asked for the helper processes to be ended.
    private var hostsEnded = 0
    /// The app, as the tests play it: where the stages' follower listens,
    /// how often it asked, and its clock.
    private var mirror = NotificationCenter()
    private var asked = 0
    private var mirrorClock: TimeInterval = 1_000
    /// How often a stage read the look: once for every cloud it made.
    private var looksRead = 0
    /// The lines the stages wrote to the log.
    private var logged: [String] = []

    /// Should a test ever make the real follower post, it posts on a
    /// channel of the tests' own, which the real app does not receive.
    override class func setUp() {
        super.setUp()
        GlobeMirror.channel = GlobeMirror.channel(named: "tests-\(getpid())")
    }

    override func setUp() async throws {
        scratch = files.temporaryDirectory.appendingPathComponent("SnowGlobeSaverTests-\(UUID().uuidString)")
        try files.createDirectory(at: scratch, withIntermediateDirectories: true)
        hostsEnded = 0
        // No test reads the real look file; this Mac's screens, its display's
        // sleep and the system's own notices do not decide anything.
        looksRead = 0
        CloudStage.readSettings = { [unowned self] in
            self.looksRead += 1
            return ScreenSaverSettings()
        }
        CloudStage.cloudLimit = { 8 }
        CloudStage.displayOf = { _ in nil }
        CloudStage.clock = { ProcessInfo.processInfo.systemUptime }
        CloudStage.notices = NotificationCenter()
        CloudStage.endLinger = 0
        CloudStage.displaysAsleep = { false }
        logged = []
        CloudStage.log = { [unowned self] in self.logged.append($0) }
        screensAreAwakeForThisTest()
        // The stages ask the tests, never a running copy of the app.
        mirror = NotificationCenter()
        asked = 0
        mirrorClock = 1_000
        CloudStage.follower = GlobeFollower(center: mirror, post: { [unowned self] in self.asked += 1 },
                                            now: { [unowned self] in self.mirrorClock }, log: { _ in })
    }

    override func tearDown() async throws {
        CloudStage.endLinger = 0
        for stage in stages { stage.isWanted = false }
        stages = []
        windows = []
        CloudStage.reconcile(buildingNow: true)
        try? files.removeItem(at: scratch)
    }

    // MARK: The look

    func testTheDefaultLookIsTheCloudALittleLargerThanTheScreen() {
        let look = ScreenSaverSettings()
        let configuration = look.configuration
        XCTAssertEqual(configuration.presentation, .cloud)
        XCTAssertEqual(configuration.cloudScale, 1.7)
        XCTAssertEqual(configuration.motionSensitivity, 0, "Nothing is dragged in a screen saver")
        XCTAssertEqual(configuration.shape, SnowGlobeConfiguration.default.shape)
        XCTAssertEqual(configuration.particleCount, SnowGlobeConfiguration.default.particleCount)
        XCTAssertEqual(configuration.particleSize, SnowGlobeConfiguration.default.particleSize)
        XCTAssertEqual(configuration.trailLength, SnowGlobeConfiguration.default.trailLength)
        XCTAssertNil(configuration.preferredFramesPerSecond)
        XCTAssertTrue(ScreenSaverSettings.scaleRange.contains(ScreenSaverSettings.defaultScale))
    }

    func testTheLookSurvivesTheFileAndBadFilesGiveTheDefaults() throws {
        let file = scratch.appendingPathComponent("deep/er/ScreenSaver.json")
        XCTAssertEqual(ScreenSaverSettings.read(from: file), ScreenSaverSettings(), "A missing file gives the defaults")
        var look = ScreenSaverSettings()
        look.scale = 2.4; look.disc = true; look.particleLimit = 21_000; look.particleSize = 3
        look.idleSpeed = 2; look.trailLength = 0.6; look.frameRate = 30
        try look.write(to: file)   // creates the folders
        XCTAssertEqual(ScreenSaverSettings.read(from: file), look)
        let configuration = ScreenSaverSettings.read(from: file).configuration
        XCTAssertEqual(configuration.cloudScale, 2.4)
        XCTAssertEqual(configuration.shape, .disc)
        XCTAssertEqual(configuration.particleCount, 21_000)
        XCTAssertEqual(configuration.preferredFramesPerSecond, 30)

        try Data("not json".utf8).write(to: file)
        XCTAssertEqual(ScreenSaverSettings.read(from: file), ScreenSaverSettings(), "Garbage gives the defaults")
        try Data(#"{"scale": 2.0, "particleSize": "big", "somethingNewer": true}"#.utf8).write(to: file)
        var partial = ScreenSaverSettings()
        partial.scale = 2
        XCTAssertEqual(ScreenSaverSettings.read(from: file), partial, "Each field falls back on its own")
        // Valid, and far too large: it is not read at all.
        try Data(#"{"scale": 2.0, "padding": ""#.utf8 + Data(repeating: 0x78, count: 70_000) + Data(#""}"#.utf8)).write(to: file)
        XCTAssertEqual(ScreenSaverSettings.read(from: file), ScreenSaverSettings(), "A file that large is not ours")
    }

    /// A valid look file whose scale is 2 (not the default), padded with
    /// spaces to exactly `size` bytes.
    private func lookFile(ofSize size: Int, at file: URL) throws {
        let text = #"{"scale": 2.0}"#
        try Data((text + String(repeating: " ", count: size - text.utf8.count)).utf8).write(to: file)
        XCTAssertEqual(try files.attributesOfItem(atPath: file.path)[.size] as? Int, size)
    }

    /// A plain file is read as before up to 64 KiB, and not one byte beyond.
    func testOnlyALookFileOfAtMost64KiBIsRead() throws {
        let file = scratch.appendingPathComponent("ScreenSaver.json")
        var look = ScreenSaverSettings()
        look.scale = 2.4; look.disc = true; look.frameRate = 30
        try look.write(to: file)
        XCTAssertEqual(ScreenSaverSettings.read(from: file), look, "A plain file was not read")
        try lookFile(ofSize: ScreenSaverSettings.maxFileSize, at: file)
        XCTAssertEqual(ScreenSaverSettings.read(from: file).scale, 2, "A file of exactly the limit was not read")
        try lookFile(ofSize: ScreenSaverSettings.maxFileSize + 1, at: file)
        XCTAssertEqual(ScreenSaverSettings.read(from: file), ScreenSaverSettings(), "A file over the limit was read")
    }

    /// A link at the look file's path is not followed, whatever it points
    /// to: a good look file or one far over the limit. Each gives the
    /// defaults, though either file is read at its own path.
    func testALinkAtTheLookFilesPathIsNotFollowed() throws {
        let file = scratch.appendingPathComponent("Support/ScreenSaver.json")
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let good = scratch.appendingPathComponent("good.json")
        var look = ScreenSaverSettings()
        look.scale = 2.4
        try look.write(to: good)
        XCTAssertEqual(ScreenSaverSettings.read(from: good), look)
        try files.createSymbolicLink(at: file, withDestinationURL: good)
        XCTAssertEqual(ScreenSaverSettings.read(from: file), ScreenSaverSettings(), "A link to a good look file was followed")

        try files.removeItem(at: file)
        let large = scratch.appendingPathComponent("large.json")
        try lookFile(ofSize: 1 << 20, at: large)
        try files.createSymbolicLink(at: file, withDestinationURL: large)
        XCTAssertEqual(ScreenSaverSettings.read(from: file), ScreenSaverSettings(),
                       "A link to a file over the limit was followed and the file read")
    }

    /// A named pipe at the look file's path gives the defaults at once: the
    /// screen saver does not wait for something to be written into it.
    func testANamedPipeAtTheLookFilesPathIsNotWaitedOn() throws {
        let file = scratch.appendingPathComponent("ScreenSaver.json")
        XCTAssertEqual(mkfifo(file.path, 0o600), 0)
        // Opening the pipe for writing, and closing it, frees a reader stuck on it.
        defer {
            let writer = open(file.path, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { close(writer) }
        }
        let done = expectation(description: "the look is read")
        let lock = NSLock()
        var read: ScreenSaverSettings?
        DispatchQueue.global().async {
            let settings = ScreenSaverSettings.read(from: file)
            lock.lock(); read = settings; lock.unlock()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        lock.lock(); let seen = read; lock.unlock()
        XCTAssertEqual(seen, ScreenSaverSettings())
    }

    func testAHandEditedLookIsBroughtBackIntoRange() {
        var look = ScreenSaverSettings()
        look.scale = 99
        XCTAssertEqual(look.configuration.cloudScale, 3)
        look.scale = 0.1
        XCTAssertEqual(look.configuration.cloudScale, 1)
        look.scale = .nan
        XCTAssertEqual(look.configuration.cloudScale, 1.7)
        look.particleLimit = .infinity
        XCTAssertEqual(look.configuration.particleCount, SnowGlobeConfiguration.default.particleCount)
        look.particleLimit = -5
        XCTAssertEqual(look.configuration.particleCount, 0)   // the library raises it to its minimum
    }

    func testTheLookFileIsUnderTheRealHome() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        XCTAssertEqual(ScreenSaverSettings.fileURL(home: home).path,
                       "/Users/someone/Library/Application Support/Snow Globe/ScreenSaver.json")
        // Outside a sandbox the password database and Foundation agree.
        XCTAssertEqual(ScreenSaverSettings.realHomeDirectory().standardizedFileURL.path,
                       FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path)
    }

    func testTheTuningPassesItsSnowAndTheScreenSaversOwnSizeOn() throws {
        var tuning = DemoTuning()
        tuning.disc = true
        tuning.particleLimit = 12_345
        tuning.particleSize = 2.5
        tuning.idleSpeed = 1.5
        tuning.trailLength = 0.7
        tuning.frameRate = 60
        tuning.screenSaverScale = 2.2
        let look = tuning.screenSaver
        XCTAssertEqual(look.scale, 2.2)
        XCTAssertTrue(look.disc)
        XCTAssertEqual(look.particleLimit, 12_345)
        XCTAssertEqual(look.particleSize, 2.5)
        XCTAssertEqual(look.idleSpeed, 1.5)
        XCTAssertEqual(look.trailLength, 0.7)
        XCTAssertEqual(look.frameRate, 60)
        // The size is remembered with the rest, and a tuning saved without one gets the default.
        XCTAssertEqual(DemoTuning.decode(try JSONEncoder().encode(tuning)).screenSaverScale, 2.2)
        XCTAssertEqual(DemoTuning.decode(Data(#"{"globeSize": 500}"#.utf8)).screenSaverScale, ScreenSaverSettings.defaultScale)
    }

    func testAResetRemovesTheLookFileOnlyWhenTheAppNamesIt() throws {
        let (defaults, suite) = try scratchSettings()
        let file = scratch.appendingPathComponent("ScreenSaver.json")
        try ScreenSaverSettings().write(to: file)
        DemoSettings.reset(defaults, domain: suite)
        XCTAssertTrue(files.fileExists(atPath: file.path), "A reset that was not given the file removed it")
        DemoSettings.reset(defaults, domain: suite, screenSaverFile: file)
        XCTAssertFalse(files.fileExists(atPath: file.path))
        DemoSettings.reset(defaults, domain: suite, screenSaverFile: file)   // already gone: no complaint
    }

    /// The look file is a file. Whatever else stands at its path is left
    /// alone by a reset, except a link, which is removed without touching
    /// what it points to.
    func testAResetRemovesOnlyAFileOrALinkAtTheLookFilesPath() throws {
        let (defaults, suite) = try scratchSettings()
        let path = scratch.appendingPathComponent("Support/ScreenSaver.json")
        let inside = path.appendingPathComponent("kept.txt")
        try files.createDirectory(at: path, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: inside)
        DemoSettings.reset(defaults, domain: suite, screenSaverFile: path)
        XCTAssertTrue(files.fileExists(atPath: inside.path), "A reset removed a folder standing at the look file's path")

        try? files.removeItem(at: path)
        let elsewhere = scratch.appendingPathComponent("Elsewhere")
        try files.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: elsewhere.appendingPathComponent("kept.txt"))
        try files.createSymbolicLink(at: path, withDestinationURL: elsewhere)
        DemoSettings.reset(defaults, domain: suite, screenSaverFile: path)
        XCTAssertNil(try? files.destinationOfSymbolicLink(atPath: path.path), "The link was left in place")
        XCTAssertTrue(files.fileExists(atPath: elsewhere.appendingPathComponent("kept.txt").path), "What the link points to was removed")

        try? files.removeItem(at: path)
        XCTAssertEqual(mkfifo(path.path, 0o600), 0)
        DemoSettings.reset(defaults, domain: suite, screenSaverFile: path)
        XCTAssertTrue(files.fileExists(atPath: path.path), "A reset removed a named pipe standing at the look file's path")

        try? files.removeItem(at: path)
        try ScreenSaverSettings().write(to: path)
        DemoSettings.reset(defaults, domain: suite, screenSaverFile: path)
        XCTAssertFalse(files.fileExists(atPath: path.path), "The look file was left in place")
    }

    func testTheScreenCheckCanBeSwitchedOffInTheLookFile() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        var look = ScreenSaverSettings()
        XCTAssertTrue(look.checksPresentation, "On unless the file says otherwise")
        look.checksPresentation = false
        CloudStage.readSettings = { look }
        let stage = stage()
        want(stage)
        XCTAssertEqual(stage.cloud?.visibility, .unchecked)
        // The app never changes it: its export keeps what the file has.
        let (installer, _) = try installer()
        try installer.install()
        let file = scratch.appendingPathComponent("Support/ScreenSaver.json")
        try look.write(to: file)
        var fromTheApp = ScreenSaverSettings()
        fromTheApp.scale = 2
        XCTAssertTrue(installer.exportLook(fromTheApp, to: file))
        XCTAssertEqual(ScreenSaverSettings.read(from: file).scale, 2)
        XCTAssertFalse(ScreenSaverSettings.read(from: file).checksPresentation, "The app's export switched the check back on")
    }

    // MARK: The stage: when a cloud exists

    /// A stage as the screen saver view holds it, in a window that is never
    /// put on screen (or in none).
    private func stage(width: CGFloat = 1280, height: CGFloat = 720, inWindow: Bool = true) -> CloudStage {
        let stage = CloudStage(frame: NSRect(x: 0, y: 0, width: width, height: height))
        stages.append(stage)
        if inWindow { put(stage, inWindowOf: NSSize(width: max(1, width), height: max(1, height))) }
        return stage
    }

    @discardableResult
    private func put(_ view: NSView, inWindowOf size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        windows.append(window)
        return window
    }

    /// Clouds are made at the end of the run loop's turn; do that now.
    private func settle() { CloudStage.reconcile(buildingNow: true) }

    /// Let the run loop turn, so that whatever the stages scheduled happens
    /// by itself (where a test must not do the looking for them).
    private func turn() {
        let turned = expectation(description: "the run loop turned")
        DispatchQueue.main.async { DispatchQueue.main.async { turned.fulfill() } }
        wait(for: [turned], timeout: 5)
    }

    private func want(_ stages: CloudStage...) {
        for stage in stages { stage.isWanted = true }
        settle()
    }

    private func metalView(in view: NSView?) -> MTKView? {
        guard let view else { return nil }
        if let metal = view as? MTKView { return metal }
        return view.subviews.lazy.compactMap { self.metalView(in: $0) }.first
    }

    func testTheSystemsPreviewFlagIsBelievedOnlyForASmallView() {
        XCTAssertTrue(CloudStage.isPreview(flag: true, size: CGSize(width: 296, height: 184)))
        XCTAssertFalse(CloudStage.isPreview(flag: true, size: CGSize(width: 2560, height: 1440)),
                       "A full screen is never the preview pane, whatever the flag says")
        XCTAssertFalse(CloudStage.isPreview(flag: true, size: .zero), "A view with no size is no preview either")
        XCTAssertFalse(CloudStage.isPreview(flag: false, size: CGSize(width: 296, height: 184)))
        XCTAssertFalse(CloudStage.isPreview(flag: false, size: CGSize(width: 2560, height: 1440)))
    }

    func testACloudExistsOnlyWhileTheSystemWantsTheStageDrawn() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        var look = ScreenSaverSettings()
        look.scale = 2.5
        CloudStage.readSettings = { look }
        let stage = stage()
        settle()
        XCTAssertNil(stage.cloud, "Nothing heavy is made before the system says start")
        XCTAssertTrue(stage.subviews.isEmpty)
        XCTAssertTrue(stage.isOpaque)

        want(stage)
        let cloud = try XCTUnwrap(stage.cloud)
        XCTAssertEqual(stage.subviews, [cloud], "The cloud is the stage's only content")
        XCTAssertEqual(cloud.frame, stage.bounds)
        XCTAssertEqual(cloud.autoresizingMask, [.width, .height])
        XCTAssertNil(cloud.failure)
        XCTAssertFalse(cloud.isPaused)
        XCTAssertEqual(cloud.configuration.presentation, .cloud)
        XCTAssertEqual(cloud.configuration.cloudScale, 2.5, "The look the app saved is used")
        XCTAssertEqual(cloud.visibility, .presentation, "The cloud checks that its frames reach a screen")
        XCTAssertEqual(cloud.activity, 0, "With no message from the app: the calm cloud")
        XCTAssertTrue(cloud.contextItems.isEmpty)
        XCTAssertTrue(cloud.isConnected, "The screen saver's snow never settles")
        settle()
        XCTAssertTrue(stage.cloud === cloud, "Looking again made a second cloud")

        XCTAssertTrue(stage.isTicking, "A stage with a running cloud has no timer: the app would be asked once and never again")
        stage.isWanted = false
        XCTAssertNil(stage.cloud)
        XCTAssertTrue(stage.subviews.isEmpty)
        XCTAssertFalse(cloud.isValid, "The cloud taken away was not freed")
        XCTAssertFalse(stage.isTicking, "A stage with no cloud kept its timer")

        // Wanted again for the next session, with whatever the look is then.
        look.scale = 1.2
        want(stage)
        XCTAssertEqual(stage.cloud?.configuration.cloudScale, 1.2, "A new session did not read the look again")
        XCTAssertFalse(stage.cloud === cloud)
    }

    func testAStageWithoutAWindowOrASizeMakesNoCloud() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        // Started, but never given a window (macOS 27 makes such views).
        let adrift = stage(inWindow: false)
        want(adrift)
        XCTAssertNil(adrift.cloud, "A stage in no window made a cloud")
        // Given a window later, it draws (by itself); taken out again, it stops at once.
        put(adrift, inWindowOf: adrift.frame.size)
        turn()
        let cloud = try XCTUnwrap(adrift.cloud, "A stage that was given a window made no cloud")
        adrift.removeFromSuperview()
        XCTAssertNil(adrift.cloud, "A stage taken out of its window kept its cloud")
        XCTAssertFalse(cloud.isValid)

        // Made with no size and sized later (macOS 26 does this).
        let unsized = stage(width: 0, height: 0)
        want(unsized)
        XCTAssertNil(unsized.cloud, "A stage with no size made a cloud")
        unsized.setFrameSize(NSSize(width: 800, height: 600))
        turn()   // by itself: a resize must make the stages look again
        XCTAssertEqual(unsized.cloud?.frame.size, NSSize(width: 800, height: 600), "A stage that was given a size made no cloud")
    }

    /// The reason for all of it: when a cloud is taken away, the Metal view
    /// stops and the renderer with its buffers (about 140 MB) is freed, at
    /// that moment.
    func testTakingACloudAwayStopsItsDrawingAndFreesItsRendererAtOnce() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let stage = stage()
        weak var cloud: SnowGlobeNSView?
        weak var renderer: ParticleRenderer?
        var metal: MTKView?
        // A pool of its own: AppKit hands out autoreleased references, and
        // the test's own pool would keep them until the test returns.
        autoreleasepool {
            want(stage)
            cloud = stage.cloud
            metal = metalView(in: stage.cloud)
            renderer = metal?.delegate as? ParticleRenderer
            XCTAssertNotNil(metal, "Precondition: the cloud holds the library's Metal view")
            XCTAssertNotNil(renderer, "Precondition: the Metal view is driven by the library's renderer")
            XCTAssertEqual(renderer?.cloud, true, "The renderer draws the cloud presentation")
            XCTAssertEqual(metal?.isPaused, false, "A started cloud draws")

            stage.isWanted = false
            XCTAssertEqual(metal?.isPaused, true, "The Metal view went on drawing after the session ended")
            XCTAssertNil(renderer, "The renderer and its buffers were not freed at once")
            XCTAssertNil(metalView(in: stage))
        }
        XCTAssertNil(cloud, "Something still holds the cloud's view")
    }

    /// When a session ends, the cloud freezes at once (its last frame stays
    /// while the system takes the screen saver off the screen) and is freed a
    /// moment later; a screen saver that comes straight back finds it there.
    func testAtTheEndOfASessionTheCloudFreezesThenIsFreed() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        CloudStage.endLinger = 0.4
        let stage = stage()
        want(stage)
        let cloud = try XCTUnwrap(stage.cloud)
        let metal = try XCTUnwrap(metalView(in: cloud))
        weak var renderer = metal.delegate as? ParticleRenderer

        stage.isWanted = false
        XCTAssertTrue(stage.cloud === cloud, "The cloud was freed the instant the session ended")
        XCTAssertTrue(cloud.isPaused, "A cloud whose session ended went on drawing")
        XCTAssertTrue(metal.isPaused)
        // Straight back: the same cloud, drawing again, nothing rebuilt.
        want(stage)
        XCTAssertTrue(stage.cloud === cloud, "A cloud was rebuilt for a session that came straight back")
        XCTAssertFalse(cloud.isPaused)
        // The restart canceled the first countdown: past it, the cloud is still there.
        let past = expectation(description: "past the first countdown")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { past.fulfill() }
        wait(for: [past], timeout: 5)
        XCTAssertTrue(stage.cloud === cloud, "A canceled countdown freed the cloud of a running session")
        XCTAssertNotNil(renderer)

        // Ended for good: frozen, then freed.
        stage.isWanted = false
        XCTAssertNotNil(stage.cloud)
        let freed = expectation(description: "past the countdown")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { freed.fulfill() }
        wait(for: [freed], timeout: 5)
        XCTAssertNil(stage.cloud, "The frozen cloud was never freed")
        XCTAssertFalse(cloud.isValid)

        // A stage that loses its window, or its place to a newer stage, does not linger.
        CloudStage.cloudLimit = { 1 }
        want(stage)
        let newer = self.stage()
        want(newer)
        XCTAssertNil(stage.cloud, "A stage that lost its place kept its renderer for a while")
        XCTAssertNotNil(newer.cloud)
        newer.removeFromSuperview()
        XCTAssertNil(newer.cloud, "A stage with no window kept its renderer for a while")
    }

    func testAtMostOneCloudPerScreenAndTheNewestStagesWin() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        CloudStage.cloudLimit = { 1 }
        let first = stage(), second = stage(), third = stage()
        XCTAssertLessThan(first.serial, second.serial)
        XCTAssertLessThan(second.serial, third.serial)
        want(first)
        XCTAssertNotNil(first.cloud)
        // A new view made for the next session takes over ...
        want(second)
        XCTAssertNil(first.cloud, "The older stage kept drawing beside the newer one")
        XCTAssertNotNil(second.cloud)
        want(third)
        XCTAssertNil(second.cloud)
        XCTAssertNotNil(third.cloud)
        // ... and an old one that is started again (systems do that) does not take it back.
        first.sessionStarted()
        settle()
        XCTAssertNil(first.cloud)
        XCTAssertNil(second.cloud)
        XCTAssertNotNil(third.cloud)
        // When the newest stops, the next newest that is still wanted draws.
        third.isWanted = false
        settle()
        XCTAssertNil(third.cloud)
        XCTAssertNotNil(second.cloud)
        XCTAssertNil(first.cloud)
        // Two screens, which screen unknown: two clouds.
        CloudStage.cloudLimit = { 2 }
        settle()
        XCTAssertNotNil(second.cloud)
        XCTAssertNotNil(first.cloud)
        // A nonsense limit still leaves one.
        CloudStage.cloudLimit = { 0 }
        settle()
        XCTAssertNotNil(second.cloud)
        XCTAssertNil(first.cloud)
        // A stage that is wanted but has no window does not use up the limit.
        CloudStage.cloudLimit = { 1 }
        let adrift = stage(inWindow: false)
        want(adrift)
        XCTAssertNil(adrift.cloud)
        XCTAssertNotNil(second.cloud, "A newer stage with no window took the only cloud away")
    }

    /// Where the screens are known, it is one cloud for each screen, not
    /// just as many clouds as screens.
    func testEachScreenGetsItsOwnCloud() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        CloudStage.cloudLimit = { 2 }
        var displays: [ObjectIdentifier: CGDirectDisplayID] = [:]
        CloudStage.displayOf = { displays[ObjectIdentifier($0)] }
        func stage(on display: CGDirectDisplayID?) -> CloudStage {
            let stage = CloudStage(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
            stages.append(stage)
            let window = put(stage, inWindowOf: stage.frame.size)
            if let display { displays[ObjectIdentifier(window)] = display }
            return stage
        }
        // Screen 1 has an old view and a new one; screen 2's new view never got a window.
        let oldOnOne = stage(on: 1), oldOnTwo = stage(on: 2), newOnOne = stage(on: 1)
        let newOnTwo = self.stage(inWindow: false)
        want(oldOnOne, oldOnTwo, newOnOne, newOnTwo)
        XCTAssertNotNil(newOnOne.cloud)
        XCTAssertNil(oldOnOne.cloud, "Two clouds on one screen")
        XCTAssertNotNil(oldOnTwo.cloud, "The second screen stayed black while the first had candidates to spare")
        XCTAssertNil(newOnTwo.cloud)
        // A stage whose screen is not known takes a place by number only.
        let unknown = stage(on: nil)
        want(unknown)
        XCTAssertNotNil(unknown.cloud)
        XCTAssertNotNil(newOnOne.cloud)
        XCTAssertNil(oldOnTwo.cloud, "More clouds than screens")
        // A window that moves to the other screen is counted there.
        unknown.isWanted = false
        settle()
        XCTAssertNotNil(oldOnTwo.cloud)
        displays[ObjectIdentifier(try XCTUnwrap(newOnOne.window))] = 2
        NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: newOnOne.window)
        XCTAssertNil(oldOnTwo.cloud, "The stages were not looked at again when a window changed screen")
        settle()
        XCTAssertNotNil(newOnOne.cloud, "The newest stage on screen 2 now")
        XCTAssertNotNil(oldOnOne.cloud, "Screen 1 has only its old stage left")
    }

    /// A session start reaches the stages one call at a time. They must not
    /// each build a renderer only to have it taken away by the next call.
    func testStagesStartedInOneGoBuildOneRenderer() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        CloudStage.cloudLimit = { 1 }
        let first = stage(), second = stage(), third = stage()
        first.sessionStarted()
        second.sessionStarted()
        third.sessionStarted()
        XCTAssertEqual(looksRead, 0, "A renderer was built before the calls of this turn were all in")
        turn()
        XCTAssertNotNil(third.cloud, "No cloud was made once the turn was over")
        XCTAssertNil(first.cloud)
        XCTAssertNil(second.cloud)
        XCTAssertEqual(looksRead, 1, "More than one renderer was built for one session start")
    }

    /// The newest stage is tried first. If its cloud turns out not to reach
    /// a screen (a view that was started but is not the one shown), another
    /// stage gets the cloud, instead of a black screen for the whole session.
    func testAStageWhoseCloudIsNotShownGivesWayToAnother() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        CloudStage.cloudLimit = { 1 }
        var clock: TimeInterval = 5_000
        CloudStage.clock = { clock }
        let shown = stage(), ghost = stage()   // the ghost is newer
        want(shown, ghost)
        XCTAssertNotNil(ghost.cloud)
        XCTAssertNil(shown.cloud)

        ghost.cloudIsUnseen(true)             // its frames reach no screen
        clock += CloudStage.passOverAfter - 0.5
        ghost.tick()
        settle()
        XCTAssertNotNil(ghost.cloud, "Passed over before it had its time")
        clock += 1
        ghost.tick()
        settle()
        XCTAssertTrue(ghost.isPassedOver)
        XCTAssertNil(ghost.cloud, "The unseen stage kept the only cloud")
        XCTAssertNotNil(shown.cloud, "No other stage was tried")

        // If the other is unseen as well, the cloud returns to the newest and stays (no merry-go-round).
        shown.cloudIsUnseen(true)
        clock += CloudStage.passOverAfter + 1
        shown.tick()
        settle()
        XCTAssertNotNil(ghost.cloud)
        XCTAssertNil(shown.cloud)
        let read = looksRead
        ghost.cloudIsUnseen(true)
        clock += 60
        ghost.tick()
        settle()
        XCTAssertNotNil(ghost.cloud)
        XCTAssertEqual(looksRead, read, "The cloud kept changing hands")
        // A stage whose cloud is shown after all is in good standing again ...
        ghost.cloudIsUnseen(false)
        XCTAssertFalse(ghost.isPassedOver)
        // ... and a new session starts everyone afresh.
        XCTAssertTrue(shown.isPassedOver)
        shown.sessionStarted()
        XCTAssertFalse(shown.isPassedOver)
        // A cloud that is seen again in time is never passed over.
        let other = stage()
        want(other)
        other.cloudIsUnseen(true)
        clock += 1
        other.cloudIsUnseen(false)
        clock += 60
        other.tick()
        XCTAssertFalse(other.isPassedOver)
    }

    /// What the screen saver view passes on: started, and "the session is
    /// over" (stopAnimation or the system's notices, which come as a volley).
    /// A trailing signal of the session before must not end a session that
    /// has just begun.
    func testATrailingEndSignalDoesNotEndTheNextSession() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        var clock: TimeInterval = 1_000
        CloudStage.clock = { clock }
        let stage = stage()

        // An ordinary session: started, then the whole volley at its end.
        stage.sessionStarted()
        settle()
        XCTAssertNotNil(stage.cloud)
        clock += 300
        stage.sessionEnded()            // the willstop notice
        XCTAssertNil(stage.cloud, "The first end signal must end the session")
        clock += 0.1; stage.sessionEnded()   // the didstop notice
        clock += 0.4; stage.sessionEnded()   // stopAnimation, late
        XCTAssertNil(stage.cloud)

        // Dismissed and straight back: the old session's stopAnimation arrives after the new start.
        clock += 60
        stage.sessionStarted()
        settle()
        clock += 200
        stage.sessionEnded()
        XCTAssertNil(stage.cloud)
        clock += 0.2
        stage.sessionStarted()
        settle()
        let cloud = try XCTUnwrap(stage.cloud)
        clock += 0.3
        stage.sessionEnded()            // belongs to the session before
        XCTAssertTrue(stage.cloud === cloud, "A trailing end signal blacked out the session that had just begun")
        // Outside the volley, an end signal counts again.
        clock += CloudStage.endVolley
        stage.sessionEnded()
        XCTAssertNil(stage.cloud, "A later end signal was ignored")

        // A view that was never ended before (the preview pane of older systems gets only stopAnimation).
        let other = self.stage()
        other.sessionStarted()
        settle()
        XCTAssertNotNil(other.cloud)
        other.sessionEnded()
        XCTAssertNil(other.cloud)
    }

    /// The system's notices that a session is over reach every stage. They
    /// end it for all but the small preview pane of older systems, which is
    /// a process of its own and goes on previewing.
    func testTheSystemsNoticesEndTheSessionExceptForTheOldPreviewPane() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        var clock: TimeInterval = 9_000
        CloudStage.clock = { clock }
        XCTAssertEqual(GlobeMirror.sessionEndNotices.map(\.rawValue), ["com.apple.screensaver.willstop", "com.apple.screensaver.didstop"])
        for notice in GlobeMirror.sessionEndNotices {
            let name = notice.rawValue
            let full = stage(), pane = stage(width: 296, height: 184), mislabeled = stage()
            pane.previewFlag = true
            mislabeled.previewFlag = true   // a full-size view the system calls a preview (macOS 14 and later)
            want(full, pane, mislabeled)
            XCTAssertNotNil(full.cloud)
            XCTAssertNotNil(pane.cloud)
            CloudStage.notices.post(name: notice, object: nil)
            XCTAssertNil(full.cloud, "\(name) did not end the session")
            XCTAssertNil(mislabeled.cloud, "\(name) did not end the session of a full-size view flagged as a preview")
            XCTAssertNotNil(pane.cloud, "\(name) stopped the preview pane for a session that was not its own")
            pane.sessionEnded()            // its own stopAnimation does
            XCTAssertNil(pane.cloud)
            clock += 10
        }
        // Some other notice does nothing.
        let stage = stage()
        want(stage)
        CloudStage.notices.post(name: Notification.Name("com.apple.screensaver.didstart"), object: nil)
        XCTAssertNotNil(stage.cloud)
    }

    // MARK: The stage: what its cloud shows

    /// The app answers (as the tests play it).
    private func appPosts(_ state: GlobeMirrorState) {
        mirror.post(name: GlobeMirror.state, object: state.encoded)
    }

    /// One second passes, and the stage's once-a-second tick comes.
    private func aSecondPasses(for stages: CloudStage...) {
        mirrorClock += 1
        for stage in stages { stage.tick() }
    }

    /// The cloud shows what the app's globe shows, and nothing of its own.
    func testACloudShowsWhatTheAppsGlobeShows() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let stage = stage()
        settle()
        XCTAssertEqual(asked, 0, "The app was asked before there was a cloud to show its answer")
        want(stage)
        let cloud = try XCTUnwrap(stage.cloud)
        XCTAssertEqual(asked, 1, "A new cloud did not ask the app at once")
        XCTAssertEqual(cloud.activity, 0, "Before the app answers: the calm cloud")

        // The answer is shown when it comes, not at the next tick.
        let needsYou = SnowGlobeContextItem(id: "claude-needs-you-1", emphasis: .attention)
        let finished = SnowGlobeContextItem(id: "claude-finished-2")
        appPosts(GlobeMirrorState(activity: 0.5, isConnected: true, items: [needsYou, finished]))
        XCTAssertEqual(cloud.activity, 0.5)
        XCTAssertEqual(cloud.contextItems, [needsYou, finished])
        // And so is every change: here the session that needed the user was answered.
        let answered = SnowGlobeContextItem(id: "claude-needs-you-1", state: .committed)
        appPosts(GlobeMirrorState(activity: 0.26, isConnected: true, items: [finished, answered]))
        XCTAssertEqual(cloud.activity, 0.26)
        XCTAssertEqual(cloud.contextItems, [finished, answered])
        // The app's globe let its snow settle: here that is the calm cloud, snow up.
        appPosts(GlobeMirrorState(activity: 0.8, isConnected: false, items: [finished]))
        XCTAssertEqual(cloud.activity, 0)
        XCTAssertTrue(cloud.contextItems.isEmpty)
        XCTAssertTrue(cloud.isConnected)
        // A message that is not the app's changes nothing.
        appPosts(GlobeMirrorState(activity: 0.4, isConnected: true, items: [finished]))
        mirror.post(name: GlobeMirror.state, object: "full effort, please")
        mirror.post(name: GlobeMirror.state, object: nil)
        XCTAssertEqual(cloud.activity, 0.4)
        XCTAssertEqual(cloud.contextItems, [finished])

        // A cloud made while the app's last answer is fresh starts with it.
        stage.isWanted = false
        want(stage)
        let next = try XCTUnwrap(stage.cloud)
        XCTAssertFalse(next === cloud)
        XCTAssertEqual(next.activity, 0.4)
        XCTAssertEqual(next.contextItems, [finished])
        // One made long after starts calm, and asks.
        stage.isWanted = false
        mirrorClock += 3_600
        let before = asked
        want(stage)
        XCTAssertEqual(stage.cloud?.activity, 0, "An hour-old message from the app was shown as if it were news")
        XCTAssertEqual(asked, before + 1)
    }

    /// The cloud's particles have the ring and the ripple the app posted, at
    /// every change and at its making.
    func testACloudHasTheRingAndTheRippleTheAppPosted() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let stage = stage()
        want(stage)
        let cloud = try XCTUnwrap(stage.cloud)
        let rippling = SnowGlobeContextItem(id: "claude-1", emphasis: .attentionWithRipple, hue: 0.1)
        let ring = SnowGlobeContextItem(id: "claude-2", hue: 0.42, form: .ring)
        let bead = SnowGlobeContextItem(id: "claude-3", hue: 0.6, form: .bead)
        appPosts(GlobeMirrorState(activity: 0.3, isConnected: true, items: [rippling, ring, bead], snowSaturation: 0))
        XCTAssertEqual(cloud.contextItems, [rippling, ring, bead])
        XCTAssertEqual(cloud.contextItems.map(\.emphasis), [.attentionWithRipple, .normal, .normal])
        XCTAssertEqual(cloud.contextItems.map(\.form), [.large, .ring, .bead])
        // The setting switched off in the app: the same particles, plain.
        let plain = [SnowGlobeContextItem(id: "claude-1", emphasis: .attention, hue: 0.1),
                     SnowGlobeContextItem(id: "claude-2", hue: 0.42), bead]
        appPosts(GlobeMirrorState(activity: 0.3, isConnected: true, items: plain, snowSaturation: 0))
        XCTAssertEqual(cloud.contextItems, plain, "A change was not passed on")
        appPosts(GlobeMirrorState(activity: 0.3, isConnected: true, items: [rippling, ring, bead], snowSaturation: 0))

        // A cloud made while the app's last answer is fresh starts with them.
        stage.isWanted = false
        want(stage)
        let next = try XCTUnwrap(stage.cloud)
        XCTAssertFalse(next === cloud)
        XCTAssertEqual(next.contextItems, [rippling, ring, bead])
    }

    /// The cloud has the flurries the app posted, at its making and at every
    /// change.
    func testACloudHasTheFlurriesTheAppPosted() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let stage = stage()
        want(stage)
        let cloud = try XCTUnwrap(stage.cloud)
        XCTAssertEqual(cloud.flurries, [], "Before the app answers: the calm cloud")
        let started = SnowGlobeFlurry(id: "claude-2", hue: 0.6)
        appPosts(GlobeMirrorState(activity: 0.3, isConnected: true, items: [], flurries: [started], snowSaturation: 0))
        XCTAssertEqual(cloud.flurries, [started])
        let needsYou = SnowGlobeFlurry(id: "claude-3", hue: 0.1)
        appPosts(GlobeMirrorState(activity: 0.3, isConnected: true, items: [], flurries: [started, needsYou], snowSaturation: 0))
        XCTAssertEqual(cloud.flurries, [started, needsYou], "A change was not passed on")

        // A cloud made while the app's last answer is fresh starts with them.
        stage.isWanted = false
        want(stage)
        let next = try XCTUnwrap(stage.cloud)
        XCTAssertFalse(next === cloud)
        XCTAssertEqual(next.flurries, [started, needsYou])
    }

    /// The cloud has the accent the app posted, at its making and at every
    /// change, and none when the app posts none.
    func testACloudHasTheAccentTheAppPosted() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let stage = stage()
        want(stage)
        let cloud = try XCTUnwrap(stage.cloud)
        XCTAssertNil(cloud.accent, "Before the app answers: the calm cloud")
        let helping = SnowGlobeAccent(hue: 0.76, share: 0.75)
        appPosts(GlobeMirrorState(activity: 0.7, isConnected: true, items: [], accent: helping, snowSaturation: 0))
        XCTAssertEqual(cloud.accent, helping)
        let fewer = SnowGlobeAccent(hue: 0.76, share: 0.25)
        appPosts(GlobeMirrorState(activity: 0.7, isConnected: true, items: [], accent: fewer, snowSaturation: 0))
        XCTAssertEqual(cloud.accent, fewer, "A change was not passed on")

        // A cloud made while the app's last answer is fresh starts with it.
        stage.isWanted = false
        want(stage)
        let next = try XCTUnwrap(stage.cloud)
        XCTAssertFalse(next === cloud)
        XCTAssertEqual(next.accent, fewer)

        appPosts(GlobeMirrorState(activity: 0.5, isConnected: true, items: [], snowSaturation: 0))
        XCTAssertNil(next.accent, "The app posted no accent, and the cloud kept one")
    }

    /// The cloud's snow has the saturation of the app's globe, from its
    /// making and at every change; the rest of its look is the screen
    /// saver's own.
    func testACloudHasTheSnowSaturationTheAppPosted() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        var look = ScreenSaverSettings()
        look.scale = 2.5
        CloudStage.readSettings = { look }
        let stage = stage()
        want(stage)
        let cloud = try XCTUnwrap(stage.cloud)
        XCTAssertEqual(cloud.configuration.snowSaturation, 1, "Before the app answers: the snow's own colors")
        appPosts(GlobeMirrorState(activity: 0.5, isConnected: true, items: [], snowSaturation: 0.33))
        XCTAssertEqual(cloud.configuration.snowSaturation, 0.33)
        XCTAssertEqual(cloud.configuration.cloudScale, 2.5, "The rest of the look is the screen saver's own")
        // The app's globe let its snow settle: the calm cloud, with the same quieter snow.
        appPosts(GlobeMirrorState(activity: 0.5, isConnected: false, items: [], snowSaturation: 0.33))
        XCTAssertEqual(cloud.activity, 0)
        XCTAssertEqual(cloud.configuration.snowSaturation, 0.33)
        appPosts(GlobeMirrorState(activity: 0.5, isConnected: true, items: []))
        XCTAssertEqual(cloud.configuration.snowSaturation, 1)

        // A cloud made while the app's last answer is fresh is made with its saturation.
        appPosts(GlobeMirrorState(activity: 0.2, isConnected: true, items: [], snowSaturation: 0.33))
        stage.isWanted = false
        want(stage)
        let next = try XCTUnwrap(stage.cloud)
        XCTAssertFalse(next === cloud)
        XCTAssertEqual(next.configuration.snowSaturation, 0.33)
        XCTAssertEqual(next.configuration.cloudScale, 2.5)
    }

    /// While its cloud is seen the stage keeps asking, every two seconds;
    /// and an app that stops answering (it was quit) leaves the calm cloud,
    /// not its last answer.
    func testTheStageKeepsAskingAndASilentAppLeavesTheCalmCloud() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        let stage = stage()
        want(stage)
        let cloud = try XCTUnwrap(stage.cloud)
        let item = SnowGlobeContextItem(id: "claude-finished-1")
        appPosts(GlobeMirrorState(activity: 0.7, isConnected: true, items: [item]))   // at second 0
        aSecondPasses(for: stage)
        XCTAssertEqual(asked, 1, "Asked again after one second")
        aSecondPasses(for: stage)
        XCTAssertEqual(asked, 2, "Not asked again after two seconds")
        // No more answers. Five seconds after the last one it is still believed ...
        aSecondPasses(for: stage); aSecondPasses(for: stage); aSecondPasses(for: stage)
        XCTAssertEqual(cloud.activity, 0.7)
        XCTAssertEqual(cloud.contextItems, [item])
        // ... and after six it is not.
        aSecondPasses(for: stage)
        XCTAssertEqual(cloud.activity, 0, "A silent app left its last message on the screen")
        XCTAssertTrue(cloud.contextItems.isEmpty)
        XCTAssertEqual(asked, 4, "The stage stopped asking an app that did not answer")
        // The app is started again: its next answer is shown.
        appPosts(GlobeMirrorState(activity: 0.3, isConnected: true, items: []))
        XCTAssertEqual(cloud.activity, 0.3)
    }

    /// The app is asked for as long as a cloud draws, whether or not its
    /// frames are confirmed on a screen (the check can be wrong, and an
    /// unasked app falls silent: the calm cloud). Asking keeps the app from
    /// napping, so nothing is asked while the displays sleep.
    func testTheAppIsAskedWhileTheCloudIsUnseenAndNotWhileTheDisplaysSleep() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        CloudStage.cloudLimit = { 2 }
        CloudStage.clock = { 7_000 }
        let stage = stage(), other = self.stage()
        want(stage, other)
        XCTAssertNotNil(stage.cloud)
        XCTAssertNotNil(other.cloud)
        XCTAssertTrue(stage.isTicking)
        XCTAssertTrue(other.isTicking)
        XCTAssertEqual(asked, 1, "Two clouds made in one go asked twice")
        // Two clouds, one question every two seconds; and both show the answer.
        for _ in 0..<4 { aSecondPasses(for: stage, other) }
        XCTAssertEqual(asked, 3)
        appPosts(GlobeMirrorState(activity: 0.6, isConnected: true, items: []))
        XCTAssertEqual(stage.cloud?.activity, 0.6)
        XCTAssertEqual(other.cloud?.activity, 0.6, "Only one screen's cloud showed what the app posted")

        // The displays sleep.
        CloudStage.displaysAsleep = { true }
        for _ in 0..<6 { aSecondPasses(for: stage, other) }
        XCTAssertEqual(asked, 3, "The app was asked on behalf of a sleeping display")
        CloudStage.displaysAsleep = { false }
        aSecondPasses(for: stage, other)
        XCTAssertEqual(asked, 4, "The displays woke and the app was not asked")

        // One cloud's frames are not confirmed on a screen, then neither's:
        // both draw on, and the app is asked as before.
        stage.cloudIsUnseen(true)
        for _ in 0..<2 { aSecondPasses(for: stage, other) }
        XCTAssertEqual(asked, 5)
        other.cloudIsUnseen(true)
        for _ in 0..<6 { aSecondPasses(for: stage, other) }
        XCTAssertEqual(asked, 8, "The app was not asked while the clouds it answers were unseen")
        XCTAssertTrue(stage.isTicking)
        XCTAssertTrue(other.isTicking)
        // Unseen while the displays sleep: nothing is asked.
        CloudStage.displaysAsleep = { true }
        for _ in 0..<4 { aSecondPasses(for: stage, other) }
        XCTAssertEqual(asked, 8, "The app was asked on behalf of a sleeping display")
        CloudStage.displaysAsleep = { false }

        // A session that ended: its frozen cloud asks nothing.
        CloudStage.endLinger = 30
        stage.isWanted = false
        other.isWanted = false
        let frozen = try XCTUnwrap(metalView(in: other.cloud), "Precondition: the cloud lingers, frozen")
        XCTAssertTrue(frozen.isPaused)
        XCTAssertFalse(stage.isTicking, "A frozen cloud's timer runs on: it would go on asking the app")
        XCTAssertFalse(other.isTicking, "A frozen cloud's timer runs on: it would go on asking the app")
        // And what the app posts meanwhile does not set it drawing again.
        appPosts(GlobeMirrorState(activity: 0.9, isConnected: true, items: []))
        XCTAssertTrue(frozen.isPaused)
        // On again within the two seconds: the same cloud, and it asks again.
        want(other)
        XCTAssertTrue(other.isTicking, "A cloud that was unfrozen does not ask the app any more")
    }

    /// A stage whose cloud is unseen and that has no other stage to give
    /// way to keeps its cloud: the same cloud, drawing, with no second
    /// renderer built.
    func testAnUnseenStageWithNoOtherToGiveWayToKeepsItsCloudDrawing() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        CloudStage.cloudLimit = { 1 }
        var clock: TimeInterval = 5_000
        CloudStage.clock = { clock }
        let stage = stage()
        want(stage)
        let cloud = try XCTUnwrap(stage.cloud)
        let metal = try XCTUnwrap(metalView(in: cloud) as? PacedMTKView)
        let pacer = try XCTUnwrap(metal.pacer)
        let read = looksRead
        // The cloud's own check finds no frame confirmed and tells the stage.
        var cloudClock = CACurrentMediaTime() + FramePacer.unseenAfter + 1
        pacer.now = { cloudClock }
        pacer.checkDisplayProof()
        XCTAssertTrue(cloud.isUnseen, "Precondition: the cloud is unseen")
        clock += CloudStage.passOverAfter + 1
        stage.tick()
        settle()
        XCTAssertTrue(stage.isPassedOver, "Precondition: the stage was passed over")
        XCTAssertTrue(stage.cloud === cloud, "The only stage lost its cloud, or was given another")
        XCTAssertEqual(looksRead, read, "A second renderer was built")
        XCTAssertTrue(cloud.isValid)
        XCTAssertFalse(cloud.isPaused, "The unseen cloud was paused")
        XCTAssertFalse(metal.isPaused, "The unseen cloud stopped drawing")
        XCTAssertTrue(stage.isTicking)
        // Long after: still the same cloud, still drawing.
        for _ in 0..<5 {
            clock += 10
            cloudClock += 10
            pacer.checkDisplayProof()
            stage.tick()
            settle()
        }
        XCTAssertTrue(stage.cloud === cloud)
        XCTAssertEqual(looksRead, read, "The cloud kept being made again")
        XCTAssertFalse(metal.isPaused)
    }

    /// The renderer behind a stage's cloud, whose record of shown frames a
    /// test can write to.
    private func renderer(of stage: CloudStage) throws -> ParticleRenderer {
        try XCTUnwrap(metalView(in: stage.cloud)?.delegate as? ParticleRenderer)
    }

    /// The screen saver writes a line when a cloud goes unseen, when its
    /// stage is passed over, when it is seen again and when its session
    /// ends, each once, with the cloud's numbers.
    func testTheScreenSaverWritesWhatItsCloudsCheckSaw() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        CloudStage.cloudLimit = { 1 }
        CloudStage.endLinger = 30
        var clock: TimeInterval = 5_000
        CloudStage.clock = { clock }
        let shown = stage(), ghost = stage()   // the ghost is newer
        want(shown, ghost)
        XCTAssertNotNil(ghost.cloud)
        XCTAssertEqual(logged, [], "A line was written before anything happened")
        let record = try renderer(of: ghost).presentation
        for _ in 0..<7 { record.frameDrawn() }
        record.frameShown(at: 1); record.frameShown(at: 1)
        for _ in 0..<3 { record.frameNotShown() }

        // Unseen: once, with the counts.
        ghost.cloudIsUnseen(true)
        ghost.cloudIsUnseen(true)
        XCTAssertEqual(logged, ["Snow Globe screen saver: none of the cloud's frames is being confirmed on screen; "
                                + "it draws on. Since the cloud was made: 7 frames drawn, 2 confirmed on screen, 3 reported not shown"])
        // Passed over, with another view to try.
        clock += CloudStage.passOverAfter + 0.5
        ghost.tick()
        ghost.tick()
        XCTAssertEqual(logged.count, 2)
        XCTAssertEqual(logged.last, "Snow Globe screen saver: the cloud has been unseen for 3.5 seconds; "
                                    + "another of the screen saver's views is tried in its place")
        settle()
        let cloud = try XCTUnwrap(shown.cloud)
        let madeAt = clock

        // Seen again: once, after how long.
        shown.cloudIsUnseen(true)
        XCTAssertEqual(logged.count, 3)
        XCTAssertEqual(logged.last, "Snow Globe screen saver: none of the cloud's frames is being confirmed on screen; "
                                    + "it draws on. Since the cloud was made: 0 frames drawn, 0 confirmed on screen, 0 reported not shown")
        clock += 1.25
        shown.cloudIsUnseen(false)
        shown.cloudIsUnseen(false)
        XCTAssertEqual(logged.count, 4)
        XCTAssertEqual(logged.last, "Snow Globe screen saver: a frame of the cloud was confirmed on screen again after 1.2 seconds unseen")

        // Passed over with no other view to try: it says it draws on.
        ghost.isWanted = false
        XCTAssertEqual(logged.count, 4, "A stage that had given its cloud away wrote that its session ended")
        let metal = try XCTUnwrap(metalView(in: cloud) as? PacedMTKView)
        let pacer = try XCTUnwrap(metal.pacer)
        pacer.now = { CACurrentMediaTime() + FramePacer.unseenAfter + 1 }
        pacer.checkDisplayProof()   // the cloud's own check tells the stage
        XCTAssertTrue(cloud.isUnseen, "Precondition: the cloud is unseen")
        XCTAssertEqual(logged.count, 5)
        clock += CloudStage.passOverAfter
        shown.tick()
        XCTAssertTrue(shown.cloud === cloud)
        XCTAssertEqual(logged.count, 6)
        XCTAssertEqual(logged.last, "Snow Globe screen saver: the cloud has been unseen for 3.0 seconds "
                                    + "and there is no other view to try; it draws on")

        // The session ends: how long the cloud was up and what its check saw.
        let counts = try renderer(of: shown).presentation
        for _ in 0..<4 { counts.frameDrawn() }
        counts.frameShown(at: 1)
        clock = madeAt + 60
        shown.isWanted = false
        XCTAssertTrue(cloud.isPaused, "Precondition: the cloud is frozen")
        XCTAssertFalse(cloud.isUnseen)
        settle()
        XCTAssertEqual(logged.count, 7, "A frozen cloud said it was seen again, or the end was written twice")
        XCTAssertEqual(logged.last, "Snow Globe screen saver: the session is over; the cloud was up for 60.0 seconds: "
                                    + "4 frames drawn, 1 confirmed on screen, 0 reported not shown; it went unseen 2 times")

        // With the check switched off, the end says so.
        var look = ScreenSaverSettings()
        look.checksPresentation = false
        CloudStage.readSettings = { look }
        CloudStage.endLinger = 0
        let unchecked = stage()
        want(unchecked)
        clock += 12
        unchecked.isWanted = false
        XCTAssertEqual(logged.count, 8)
        XCTAssertEqual(logged.last, "Snow Globe screen saver: the session is over; the cloud was up for 12.0 seconds, "
                                    + "with the check that its frames reach a screen switched off")
    }

    /// Only a cloud's first unseen spells are written; later ones are
    /// counted, and the session's last line gives them all.
    func testOnlyTheFirstUnseenSpellsOfACloudAreWritten() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal GPU required") }
        CloudStage.cloudLimit = { 1 }
        var clock: TimeInterval = 5_000
        CloudStage.clock = { clock }
        let stage = stage()
        want(stage)
        /// One spell: unseen, passed over (no other view to try), seen again.
        func spell() {
            stage.cloudIsUnseen(true)
            clock += CloudStage.passOverAfter
            stage.tick()
            clock += 1
            stage.cloudIsUnseen(false)
        }
        for _ in 0..<CloudStage.unseenSpellsLogged { spell() }
        XCTAssertEqual(logged.count, 3 * CloudStage.unseenSpellsLogged, "Each of the first spells writes three lines")
        spell()
        XCTAssertEqual(logged.count, 3 * CloudStage.unseenSpellsLogged, "A spell past the limit was written")
        spell()
        XCTAssertEqual(logged.count, 3 * CloudStage.unseenSpellsLogged, "A spell past the limit was written")
        stage.isWanted = false
        XCTAssertEqual(logged.count, 3 * CloudStage.unseenSpellsLogged + 1)
        XCTAssertEqual(logged.last?.hasSuffix("it went unseen \(CloudStage.unseenSpellsLogged + 2) times"), true,
                       "The end line did not count the spells that were not written: \(logged.last ?? "")")
    }

    // MARK: Installing it

    /// A stand-in screen saver bundle: just the files the installer looks at.
    private func makeSaver(at url: URL, principalClass: String? = ScreenSaverInstaller.principalClass,
                           program: String = "the app's copy") throws {
        let contents = url.appendingPathComponent("Contents")
        try files.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try files.createDirectory(at: contents.appendingPathComponent("_CodeSignature"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleExecutable": "Snow Globe", "CFBundleVersion": program]
        if let principalClass { info["NSPrincipalClass"] = principalClass }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Data("program of \(program)".utf8).write(to: contents.appendingPathComponent("MacOS/Snow Globe"))
        try Data("seal of \(program)".utf8).write(to: contents.appendingPathComponent("_CodeSignature/CodeResources"))
    }

    /// An installer between a scratch "app" and a scratch Screen Savers
    /// folder, whose Trash is a scratch folder too.
    private func installer(bundledProgram: String? = "the app's copy") throws -> (ScreenSaverInstaller, trash: URL) {
        var bundled: URL?
        if let bundledProgram {
            bundled = scratch.appendingPathComponent("App/PlugIns/\(ScreenSaverInstaller.bundleName)")
            try? files.removeItem(at: bundled!)
            try makeSaver(at: bundled!, program: bundledProgram)
        }
        let trash = scratch.appendingPathComponent("Trash")
        try files.createDirectory(at: trash, withIntermediateDirectories: true)
        let files = self.files
        let installer = ScreenSaverInstaller(bundled: bundled, folder: scratch.appendingPathComponent("Library/Screen Savers"),
                                             trash: { try files.moveItem(at: $0, to: trash.appendingPathComponent(UUID().uuidString)) },
                                             endHosts: { [weak self] in MainActor.assumeIsolated { self?.hostsEnded += 1 } })
        return (installer, trash)
    }

    private func program(of saver: URL) -> String? {
        try? String(contentsOf: saver.appendingPathComponent("Contents/MacOS/Snow Globe"), encoding: .utf8)
    }

    func testInstallingCopiesTheAppsScreenSaverAndNothingElse() throws {
        let (installer, _) = try installer()
        XCTAssertEqual(installer.status, .notInstalled)
        XCTAssertFalse(files.fileExists(atPath: installer.folder.path), "Looking must not create the folder")
        try installer.install()
        XCTAssertEqual(installer.status, .installed)
        XCTAssertEqual(program(of: installer.installed), "program of the app's copy")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: installer.folder.path), [ScreenSaverInstaller.bundleName],
                       "Nothing but the screen saver is left in the folder")
        XCTAssertEqual(program(of: try XCTUnwrap(installer.bundled)), "program of the app's copy", "The app's own copy is untouched")
        XCTAssertEqual(hostsEnded, 1, "A helper may hold a copy that was removed by hand: after an install they are ended")
        try installer.install()   // again: the same result
        XCTAssertEqual(installer.status, .installed)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: installer.folder.path), [ScreenSaverInstaller.bundleName])
        XCTAssertEqual(hostsEnded, 2)
    }

    func testACopyFromAnotherBuildIsSeenAndReplaced() throws {
        let (installer, _) = try installer(bundledProgram: "a newer copy")
        try makeSaver(at: installer.installed, program: "an older copy")
        try Data("left over".utf8).write(to: installer.installed.appendingPathComponent("Contents/old-file"))
        XCTAssertEqual(installer.status, .otherBuild)
        XCTAssertTrue(installer.status.isInstalled)
        try installer.install()
        XCTAssertEqual(installer.status, .installed)
        XCTAssertEqual(program(of: installer.installed), "program of a newer copy")
        XCTAssertFalse(files.fileExists(atPath: installer.installed.appendingPathComponent("Contents/old-file").path),
                       "The old copy was merged into, not replaced")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: installer.folder.path), [ScreenSaverInstaller.bundleName])
        XCTAssertEqual(hostsEnded, 1, "After an update the helper processes must be ended, or they go on running the old copy")
    }

    func testTheSameVersionRebuiltCountsAsAnotherBuild() throws {
        let (installer, _) = try installer()
        try installer.install()
        // Same Info.plist, different program: a rebuild without a new number.
        try Data("rebuilt".utf8).write(to: installer.installed.appendingPathComponent("Contents/MacOS/Snow Globe"))
        XCTAssertEqual(installer.status, .otherBuild)
        try installer.install()
        // Same program, different seal: a resource inside changed.
        try Data("resealed".utf8).write(to: installer.installed.appendingPathComponent("Contents/_CodeSignature/CodeResources"))
        XCTAssertEqual(installer.status, .otherBuild)
    }

    /// The code signature's list of hashes does not prove that the files it
    /// lists are there: an installed copy is this build's only when it holds
    /// the same files with the same contents.
    func testACopyMissingOrChangingAResourceCountsAsAnotherBuild() throws {
        let (installer, _) = try installer()
        let resource = "Contents/Resources/default.metallib"
        let bundled = try XCTUnwrap(installer.bundled)
        try files.createDirectory(at: bundled.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try Data("shaders".utf8).write(to: bundled.appendingPathComponent(resource))
        try installer.install()
        XCTAssertEqual(installer.status, .installed, "An exact copy is this build")

        try files.removeItem(at: installer.installed.appendingPathComponent(resource))
        XCTAssertEqual(installer.status, .otherBuild, "A copy missing a resource counted as installed")
        try installer.install()
        XCTAssertEqual(installer.status, .installed)

        try Data("SHADERS".utf8).write(to: installer.installed.appendingPathComponent(resource))
        XCTAssertEqual(installer.status, .otherBuild, "A copy with a changed resource counted as installed")
        try installer.install()

        try Data("extra".utf8).write(to: installer.installed.appendingPathComponent("Contents/Resources/extra"))
        XCTAssertEqual(installer.status, .otherBuild, "A copy with a file the app's lacks counted as installed")
    }

    func testSomethingElseWithThatNameIsLeftAlone() throws {
        let (installer, trash) = try installer()
        // Another author's screen saver that happens to have the same file name.
        try makeSaver(at: installer.installed, principalClass: "SomeoneElsesView", program: "theirs")
        XCTAssertEqual(installer.status, .blocked)
        XCTAssertFalse(installer.status.isInstalled)
        XCTAssertThrowsError(try installer.install()) { XCTAssertEqual($0 as? ScreenSaverInstaller.Failure, .blocked) }
        XCTAssertThrowsError(try installer.remove()) { XCTAssertEqual($0 as? ScreenSaverInstaller.Failure, .blocked) }
        XCTAssertEqual(program(of: installer.installed), "program of theirs", "The other item was changed")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: trash.path), [])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: installer.folder.path), [ScreenSaverInstaller.bundleName])
        XCTAssertFalse(installer.exportLook(ScreenSaverSettings(), to: scratch.appendingPathComponent("look.json")))
        XCTAssertEqual(hostsEnded, 0, "Nothing changed, so nothing is ended")

        // A plain file, and a bundle with no principal class, block it as well.
        try files.removeItem(at: installer.installed)
        try Data("a file".utf8).write(to: installer.installed)
        XCTAssertEqual(installer.status, .blocked)
        XCTAssertThrowsError(try installer.install())
        try files.removeItem(at: installer.installed)
        try makeSaver(at: installer.installed, principalClass: nil)
        XCTAssertEqual(installer.status, .blocked)
    }

    /// A link in that place is read through to a bundle somewhere else.
    /// Replacing or trashing the link would not do what the button says, so
    /// it counts as something else in the way.
    func testALinkToAScreenSaverElsewhereIsLeftAlone() throws {
        let (installer, trash) = try installer()
        let elsewhere = scratch.appendingPathComponent("Elsewhere/\(ScreenSaverInstaller.bundleName)")
        try makeSaver(at: elsewhere, program: "linked")
        try files.createDirectory(at: installer.folder, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: installer.installed, withDestinationURL: elsewhere)
        XCTAssertTrue(installer.isSnowGlobe(installer.installed), "Precondition: read through the link, it is a Snow Globe screen saver")
        XCTAssertEqual(installer.status, .blocked)
        XCTAssertThrowsError(try installer.install()) { XCTAssertEqual($0 as? ScreenSaverInstaller.Failure, .blocked) }
        XCTAssertThrowsError(try installer.remove()) { XCTAssertEqual($0 as? ScreenSaverInstaller.Failure, .blocked) }
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: installer.installed.path), elsewhere.path, "The link was changed")
        XCTAssertEqual(program(of: elsewhere), "program of linked", "The bundle the link points to was changed")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: trash.path), [])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: installer.folder.path), [ScreenSaverInstaller.bundleName])
        XCTAssertEqual(hostsEnded, 0)
        // A dangling link blocks as well.
        try files.removeItem(at: elsewhere)
        XCTAssertEqual(installer.status, .blocked)
        XCTAssertThrowsError(try installer.install())
    }

    /// The new copy must not inherit what was attached to the old one (a
    /// quarantine mark on an old download, for instance).
    func testAnUpdateDoesNotCarryTheOldCopysAttributesOver() throws {
        let (installer, _) = try installer(bundledProgram: "a newer copy")
        try makeSaver(at: installer.installed, program: "an older copy")
        let name = "com.example.snow-globe-test", value = Array("old".utf8)
        XCTAssertEqual(setxattr(installer.installed.path, name, value, value.count, 0, 0), 0)
        XCTAssertGreaterThan(getxattr(installer.installed.path, name, nil, 0, 0, 0), 0, "Precondition: the old copy carries the attribute")
        try installer.install()
        XCTAssertEqual(program(of: installer.installed), "program of a newer copy")
        XCTAssertEqual(getxattr(installer.installed.path, name, nil, 0, 0, 0), -1, "The old copy's attribute is on the new copy")
    }

    func testRemovingMovesOnlyASnowGlobeScreenSaverToTheTrash() throws {
        let (installer, trash) = try installer()
        try installer.remove()   // nothing installed: nothing happens
        XCTAssertEqual(try files.contentsOfDirectory(atPath: trash.path), [])
        XCTAssertEqual(hostsEnded, 0)
        try installer.install()
        XCTAssertEqual(hostsEnded, 1)
        try installer.remove()
        XCTAssertEqual(installer.status, .notInstalled)
        XCTAssertEqual(hostsEnded, 2, "After a removal the helper processes must be ended, or they go on running it")
        let trashed = try files.contentsOfDirectory(atPath: trash.path)
        XCTAssertEqual(trashed.count, 1)
        XCTAssertEqual(program(of: trash.appendingPathComponent(trashed[0])), "program of the app's copy", "It can be put back")
        XCTAssertNotNil(installer.bundled.flatMap(program(of:)), "The app's own copy is untouched")
    }

    func testAFailedInstallLeavesWhatWasThere() throws {
        var (installer, _) = try installer(bundledProgram: "a newer copy")
        try makeSaver(at: installer.installed, program: "an older copy")
        // The app's copy vanishes (the app was moved or deleted while running).
        try files.removeItem(at: try XCTUnwrap(installer.bundled))
        XCTAssertThrowsError(try installer.install())
        XCTAssertEqual(hostsEnded, 0, "A failed install changed nothing, so nothing is ended")
        XCTAssertEqual(program(of: installer.installed), "program of an older copy", "The installed copy was lost")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: installer.folder.path), [ScreenSaverInstaller.bundleName],
                       "A half-made copy was left behind")
        installer.bundled = nil
        XCTAssertEqual(installer.status, .unavailable)
        XCTAssertThrowsError(try installer.install()) { XCTAssertEqual($0 as? ScreenSaverInstaller.Failure, .notBundled) }
    }

    func testACopyThatFailsHalfWayIsClearedAway() throws {
        let (installer, _) = try installer(bundledProgram: "a newer copy")
        try makeSaver(at: installer.installed, program: "an older copy")
        // The app's copy can be listed but its program cannot be read, so the copy starts and then fails.
        let program = try XCTUnwrap(installer.bundled).appendingPathComponent("Contents/MacOS/Snow Globe")
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: program.path)
        defer { try? files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: program.path) }
        XCTAssertThrowsError(try installer.install())
        XCTAssertEqual(try files.contentsOfDirectory(atPath: installer.folder.path), [ScreenSaverInstaller.bundleName],
                       "A half-made copy was left in the Screen Savers folder")
        XCTAssertEqual(self.program(of: installer.installed), "program of an older copy", "The installed copy was lost")
        XCTAssertEqual(hostsEnded, 0)
    }

    func testTheLookIsWrittenOnlyWhileAScreenSaverIsInstalled() throws {
        let (installer, _) = try installer()
        let file = scratch.appendingPathComponent("Support/ScreenSaver.json")
        var look = ScreenSaverSettings()
        look.scale = 2.6
        XCTAssertFalse(installer.exportLook(look, to: file))
        XCTAssertFalse(files.fileExists(atPath: file.path), "A file was written with no screen saver installed")
        try installer.install()
        XCTAssertTrue(installer.exportLook(look, to: file))
        XCTAssertEqual(ScreenSaverSettings.read(from: file), look)
        // The same look again (a tuning change that is no news to the screen
        // saver) leaves the file as it is, not rewritten.
        let written = try files.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        let node = try files.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int
        XCTAssertTrue(installer.exportLook(look, to: file))
        XCTAssertEqual(try files.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, written)
        XCTAssertEqual(try files.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int, node, "The file was replaced for no change")
        // A default look with no file yet is still written (the file's absence is news).
        try files.removeItem(at: file)
        XCTAssertTrue(installer.exportLook(ScreenSaverSettings(), to: file))
        XCTAssertTrue(files.fileExists(atPath: file.path))
        look.scale = 1.4
        XCTAssertTrue(installer.exportLook(look, to: file))
        XCTAssertEqual(ScreenSaverSettings.read(from: file).scale, 1.4)
    }

    func testTheControlsInstallUpdateAndRemove() throws {
        let (installer, _) = try installer()
        let file = scratch.appendingPathComponent("Support/ScreenSaver.json")
        let controls = ScreenSaverControlModel(installer: installer, lookFile: file)
        XCTAssertEqual(controls.status, .notInstalled)
        var look = ScreenSaverSettings()
        look.scale = 1.3
        controls.install(look: look)
        XCTAssertEqual(controls.status, .installed)
        XCTAssertNil(controls.problem)
        XCTAssertEqual(ScreenSaverSettings.read(from: file), look, "Installing hands the screen saver its look")
        controls.remove()
        XCTAssertEqual(controls.status, .notInstalled)
        XCTAssertNil(controls.problem)

        // Something else in the way: said plainly, nothing changed.
        try makeSaver(at: installer.installed, principalClass: "SomeoneElsesView", program: "theirs")
        controls.refresh()
        XCTAssertEqual(controls.status, .blocked)
        controls.install(look: look)
        XCTAssertEqual(controls.status, .blocked)
        XCTAssertNotNil(controls.problem)
        XCTAssertEqual(program(of: installer.installed), "program of theirs")
        for status in [ScreenSaverInstaller.Status.unavailable, .notInstalled, .installed, .otherBuild, .blocked] {
            XCTAssertFalse(status.detail.isEmpty)
        }
    }

    // MARK: The controls' line

    /// The first button is the status too; Options… opens the panel only
    /// while something is installed; the line under them says why a grayed
    /// Install cannot be pressed.
    func testWhatTheLineShowsForEachStatus() {
        typealias Line = ScreenSaverLine
        func line(_ title: String, enabled: Bool, options: Bool, note: Line.Note? = nil) -> Line {
            var line = Line(status: .notInstalled, problem: nil)
            line.title = title
            line.isEnabled = enabled
            line.optionsEnabled = options
            line.note = note
            return line
        }
        XCTAssertEqual(Line(status: .notInstalled, problem: nil), line("Install", enabled: true, options: false))
        XCTAssertEqual(Line(status: .otherBuild, problem: nil), line("Update", enabled: true, options: true))
        XCTAssertEqual(Line(status: .installed, problem: nil), line("Installed", enabled: false, options: true))
        XCTAssertEqual(Line(status: .blocked, problem: nil),
                       line("Install", enabled: false, options: false, note: .reason(ScreenSaverInstaller.Status.blocked.detail)))
        XCTAssertEqual(Line(status: .unavailable, problem: nil),
                       line("Install", enabled: false, options: false,
                            note: .reason(ScreenSaverInstaller.Status.unavailable.detail)))
        // A problem is said in place of the reason.
        XCTAssertEqual(Line(status: .blocked, problem: "Could not install").note, .problem("Could not install"))
        XCTAssertEqual(Line(status: .installed, problem: "Could not remove").note, .problem("Could not remove"))
    }

    /// Install and Update both install. The panel opens after an install
    /// from nothing that succeeded, not after an update or a failure; after
    /// Remove, Options… is disabled, which closes the panel.
    func testTheLinesButtonInstallsAndOpensThePanelAfterAFirstInstall() throws {
        let (installer, _) = try installer(bundledProgram: "a newer copy")
        let controls = ScreenSaverControlModel(installer: installer, lookFile: scratch.appendingPathComponent("look.json"))
        XCTAssertTrue(controls.installFromTheLine(look: ScreenSaverSettings()))
        XCTAssertEqual(controls.status, .installed)
        XCTAssertEqual(hostsEnded, 1)

        try files.removeItem(at: installer.installed)
        try makeSaver(at: installer.installed, program: "an older copy")
        controls.refresh()
        XCTAssertEqual(controls.status, .otherBuild)
        XCTAssertFalse(controls.installFromTheLine(look: ScreenSaverSettings()), "The panel opened after an update")
        XCTAssertEqual(controls.status, .installed)
        XCTAssertEqual(program(of: installer.installed), "program of a newer copy")
        XCTAssertEqual(hostsEnded, 2)

        controls.remove()
        XCTAssertEqual(controls.status, .notInstalled)
        XCTAssertFalse(ScreenSaverLine(status: controls.status, problem: controls.problem).optionsEnabled)

        try makeSaver(at: installer.installed, principalClass: "SomeoneElsesView", program: "theirs")
        controls.refresh()
        XCTAssertFalse(controls.installFromTheLine(look: ScreenSaverSettings()), "The panel opened after a failure")
        XCTAssertEqual(controls.status, .blocked)
        XCTAssertNotNil(controls.problem)
    }

    func testTheAppAsksAtStartWhenAScreenSaverOfAnotherBuildIsInstalled() {
        XCTAssertTrue(ScreenSaverUpdateQuestion.asksAtStart(status: .otherBuild, build: "1.2 (25)", laterAnsweredFor: nil))
    }

    /// Not installed (nothing is offered unasked), already this build's,
    /// someone else's item, or none carried: no question.
    func testTheAppDoesNotAskAtStartForAnyOtherStatus() {
        for status in [ScreenSaverInstaller.Status.unavailable, .notInstalled, .installed, .blocked] {
            XCTAssertFalse(ScreenSaverUpdateQuestion.asksAtStart(status: status, build: "1.2 (25)", laterAnsweredFor: nil),
                           "\(status)")
        }
    }

    func testLaterKeepsTheQuestionAwayForThisBuild() {
        XCTAssertFalse(ScreenSaverUpdateQuestion.asksAtStart(status: .otherBuild, build: "1.2 (25)", laterAnsweredFor: "1.2 (25)"))
    }

    func testTheNextBuildAsksAgainAfterLater() {
        XCTAssertTrue(ScreenSaverUpdateQuestion.asksAtStart(status: .otherBuild, build: "1.2 (26)", laterAnsweredFor: "1.2 (25)"))
        XCTAssertTrue(ScreenSaverUpdateQuestion.asksAtStart(status: .otherBuild, build: "1.3 (25)", laterAnsweredFor: "1.2 (25)"))
    }

    /// Only the system's own screen saver helpers count, by their full path.
    /// (Looking is all a test may do: ending them is for the app.)
    func testOnlyTheSystemsScreenSaverHelpersAreRecognized() {
        let folder = "/System/Library/Frameworks/ScreenSaver.framework/PlugIns/"
        XCTAssertTrue(ScreenSaverInstaller.isScreenSaverHost(path: folder + "legacyScreenSaver.appex/Contents/MacOS/legacyScreenSaver"))
        XCTAssertTrue(ScreenSaverInstaller.isScreenSaverHost(path: folder + "legacyScreenSaver-x86_64.appex/Contents/MacOS/legacyScreenSaver-x86_64"))
        for other in ["/usr/local/bin/legacyScreenSaver", "/Users/someone/legacyScreenSaver.appex/Contents/MacOS/legacyScreenSaver",
                      folder + "legacyScreenSaver.appex/Contents/MacOS/other", "/System/Library/CoreServices/ScreenSaverEngine.app/Contents/MacOS/ScreenSaverEngine",
                      "/Applications/Snow Globe.app/Contents/MacOS/Snow Globe", ""] {
            XCTAssertFalse(ScreenSaverInstaller.isScreenSaverHost(path: other), other)
        }
        // The look-up runs and answers with process ids only (there may be none).
        XCTAssertTrue(ScreenSaverInstaller.screenSaverHosts().allSatisfy { $0 > 1 })
    }

    func testTheSettingsLinkGoesWhereThisMacOSKeepsTheScreenSaver() {
        // macOS 26 and 27: the Wallpaper pane, whose "Screen Saver…" button opens the list.
        for major in [26, 27, 28] {
            XCTAssertEqual(ScreenSaverInstaller.settingsURL(macOS: major), "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")
            XCTAssertEqual(ScreenSaverInstaller.settingsPath(macOS: major), "System Settings › Wallpaper › Screen Saver…")
        }
        // macOS 14 and 15: a Screen Saver pane of its own (the Wallpaper pane there has no such button).
        for major in [14, 15] {
            XCTAssertEqual(ScreenSaverInstaller.settingsURL(macOS: major), "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension")
            XCTAssertEqual(ScreenSaverInstaller.settingsPath(macOS: major), "System Settings › Screen Saver")
        }
        XCTAssertNotNil(URL(string: ScreenSaverInstaller.settingsURL(macOS: ScreenSaverInstaller.macOS)))
        XCTAssertGreaterThanOrEqual(ScreenSaverInstaller.macOS, 14)
    }
}
