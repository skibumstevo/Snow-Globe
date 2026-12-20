import XCTest
import AppKit

/// Remembered settings: a missing or unreadable field keeps its default and
/// leaves the rest; a reset forgets everything in the app's domain.
final class DemoSettingsTests: XCTestCase {
    func testAnAddedOrDamagedFieldKeepsTheRest() throws {
        var saved = DemoTuning()
        saved.floating = true
        saved.globeSize = 600
        saved.particleSize = 3
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        object.removeValue(forKey: "glassEffect")   // as if written before the field existed
        object["transparency"] = "clear"             // a value of the wrong type
        object["someFutureField"] = 7                // written by a later build
        let tuning = DemoTuning.decode(try JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(tuning.floating, "One missing field reset every remembered setting")
        XCTAssertEqual(tuning.globeSize, 600)
        XCTAssertEqual(tuning.particleSize, 3)
        XCTAssertEqual(tuning.glassEffect, DemoTuning().glassEffect)
        XCTAssertEqual(tuning.transparency, DemoTuning().transparency)
        XCTAssertEqual(DemoTuning.decode(Data("not json".utf8)), DemoTuning())
        XCTAssertEqual(DemoTuning.decode(nil), DemoTuning())
    }

    func testRoundTripAndReset() throws {
        let (defaults, domain) = try scratchSettings()
        XCTAssertFalse(DemoTuning.exists(in: defaults))
        var tuning = DemoTuning()
        tuning.frameRate = 30
        tuning.save(to: defaults)
        XCTAssertEqual(DemoTuning.load(from: defaults), tuning)
        DemoSettings.reset(defaults, domain: domain)
        XCTAssertFalse(DemoTuning.exists(in: defaults))
        XCTAssertEqual(DemoTuning.load(from: defaults), DemoTuning())
        // The test leaves no settings file behind in ~/Library/Preferences.
        let leftover = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\((domain as NSString).lastPathComponent).plist")
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path), "Left \(leftover.lastPathComponent) behind")
    }

    /// A slider drag or a scroll over the globe changes the size many times a
    /// second; the tuning is written at most once per interval, with the last
    /// value, and whatever waits is written when the app quits.
    @MainActor
    func testTuningIsWrittenAtMostOncePerIntervalAndOnQuit() {
        var written: [Double] = []
        let center = NotificationCenter()
        let saver = TuningSaver(interval: 0.2, notificationCenter: center) { written.append($0.globeSize) }
        var tuning = DemoTuning()
        for size in stride(from: 160.0, through: 900, by: 10) {
            tuning.globeSize = size
            saver.schedule(tuning)
        }
        XCTAssertEqual(written, [], "Written at once, during the gesture")
        let waited = expectation(description: "the interval passes")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { waited.fulfill() }
        wait(for: [waited], timeout: 5)
        XCTAssertEqual(written, [900], "Not one write of the last value")

        tuning.globeSize = 1410
        saver.schedule(tuning)
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        XCTAssertEqual(written, [900, 1410], "A waiting value was lost when the app quit")
        saver.flush()
        XCTAssertEqual(written, [900, 1410], "Nothing new to write")
    }

    // MARK: The tuning to start with

    /// The tuning `atLaunch` gives for `saved` and these launch options, with
    /// 1,000 points as the largest globe that fits.
    private func launch(_ saved: DemoTuning = DemoTuning(), _ arguments: String...) -> DemoTuning {
        DemoTuning.atLaunch(saved: saved, options: LaunchOptions(["/path/to/Snow Globe"] + arguments), largestGlobeSize: 1_000)
    }

    /// Every remembered number is brought into its range from below and from
    /// above, and left alone at either end and inside.
    func testEachRememberedNumberIsBroughtIntoItsRange() {
        let ranges: [(name: String, field: WritableKeyPath<DemoTuning, Double>, range: ClosedRange<Double>)] = [
            ("particles", \.particleLimit, 10...33_600),
            ("size", \.particleSize, 0.5...20),
            ("idle speed", \.idleSpeed, 0.5...4),
            ("trail length", \.trailLength, 0...1),
            ("transparency", \.transparency, 0...1),
            ("glass effect", \.glassEffect, 0...1),
            ("motion sensitivity", \.motionSensitivity, 0...2),
            ("globe size", \.globeSize, 80...1_000),
            ("screen saver size", \.screenSaverScale, 1...3),
        ]
        for (name, field, range) in ranges {
            let width = range.upperBound - range.lowerBound
            let middle = range.lowerBound + width * 0.375
            for (saved, expected) in [(range.lowerBound - width, range.lowerBound), (range.lowerBound, range.lowerBound),
                                      (middle, middle), (range.upperBound, range.upperBound),
                                      (range.upperBound + width, range.upperBound)] {
                var tuning = DemoTuning()
                tuning[keyPath: field] = saved
                XCTAssertEqual(launch(tuning)[keyPath: field], expected, "\(name): \(saved) remembered")
            }
        }
    }

    func testTheSwitchesAndTheFrameRateComeThroughAsSaved() {
        var saved = DemoTuning()
        saved.dark = false
        saved.disc = true
        saved.floating = true
        saved.frameRate = 30
        XCTAssertEqual(launch(saved), saved)
        XCTAssertEqual(launch(DemoTuning()), DemoTuning())
        saved.frameRate = 60
        XCTAssertEqual(launch(saved).frameRate, 60)
    }

    func testEachLaunchOptionWinsOverWhatIsRemembered() {
        var saved = DemoTuning()
        saved.particleLimit = 5_000
        saved.particleSize = 3
        saved.glassEffect = 0.9
        saved.transparency = 0.1
        XCTAssertEqual(launch(saved, "--particle-limit", "1234.6").particleLimit, 1_235, "Rounded")
        XCTAssertEqual(launch(saved, "--particle-limit", "50000").particleLimit, 33_600)
        XCTAssertEqual(launch(saved, "--particle-limit", "3").particleLimit, 10)
        XCTAssertEqual(launch(saved, "--particle-size", "7.5").particleSize, 7.5)
        XCTAssertEqual(launch(saved, "--particle-size", "40").particleSize, 20)
        XCTAssertEqual(launch(saved, "--glass-effect", "0.2").glassEffect, 0.2)
        XCTAssertEqual(launch(saved, "--glass-effect", "4").glassEffect, 1)
        XCTAssertEqual(launch(saved, "--transparency", "0.8").transparency, 0.8)
        XCTAssertEqual(launch(saved, "--transparency", "-1").transparency, 0)
        XCTAssertEqual(launch(saved).particleLimit, 5_000, "Without the option the remembered value holds")
        XCTAssertEqual(launch(saved).glassEffect, 0.9)

        XCTAssertTrue(launch(saved).dark)
        XCTAssertFalse(launch(saved, "--light").dark)
        XCTAssertFalse(launch(saved).disc)
        XCTAssertTrue(launch(saved, "--disc").disc)
    }

    func testFloatingAndEmbeddedAtLaunch() {
        var floating = DemoTuning()
        floating.floating = true
        let embedded = DemoTuning()
        XCTAssertTrue(launch(embedded, "--floating").floating, "--floating floats whatever is remembered")
        XCTAssertTrue(launch(floating, "--floating").floating)
        XCTAssertFalse(launch(floating, "--embedded").floating, "--embedded does not float whatever is remembered")
        XCTAssertFalse(launch(embedded, "--embedded").floating)
        XCTAssertTrue(launch(floating).floating, "With neither, the remembered choice holds")
        XCTAssertFalse(launch(embedded).floating)
        XCTAssertTrue(launch(embedded, "--floating", "--embedded").floating, "With both, it floats")
        XCTAssertTrue(launch(floating, "--embedded", "--floating").floating)
    }

    // MARK: A first launch

    /// A first launch is one with neither a tuning nor an activity source
    /// saved: either alone is not one, Sparkle's keys and the floating
    /// globe's place alone still are, and after a reset it is one again.
    @MainActor
    func testAFirstLaunchIsOneWithNeitherATuningNorASourceSaved() throws {
        let (defaults, domain) = try scratchSettings()
        XCTAssertTrue(DemoSettings.isFirstLaunch(defaults), "Nothing saved")
        defaults.set(true, forKey: "SUHasLaunchedBefore")
        defaults.set(false, forKey: "SUEnableAutomaticChecks")
        defaults.set("700 300 300 300 0 0 1512 949 ", forKey: "NSWindow Frame SnowGlobeFloatingPanel")
        XCTAssertTrue(DemoSettings.isFirstLaunch(defaults), "Sparkle's keys or the floating globe's place counted")

        DemoTuning().save(to: defaults)
        XCTAssertFalse(DemoSettings.isFirstLaunch(defaults), "A saved tuning alone")
        DemoSettings.reset(defaults, domain: domain)
        XCTAssertTrue(DemoSettings.isFirstLaunch(defaults), "After a reset")

        defaults.set(ActivitySource.manual.rawValue, forKey: DemoModel.sourceKey)
        XCTAssertFalse(DemoSettings.isFirstLaunch(defaults), "A saved source alone")
        DemoSettings.reset(defaults, domain: domain)
        XCTAssertTrue(DemoSettings.isFirstLaunch(defaults), "After a reset")
    }

    /// A first launch writes the globe floating at 300 points, following
    /// Claude, everything else at the defaults; the next start finds them
    /// and is not a first launch.
    @MainActor
    func testAFirstLaunchWritesTheGlobeFloatingAt300FollowingClaude() throws {
        let defaults = try scratchSettings().defaults
        XCTAssertTrue(DemoSettings.beginFirstLaunch(defaults))
        var expected = DemoTuning()
        expected.floating = true
        expected.globeSize = 300
        XCTAssertEqual(DemoTuning.load(from: defaults), expected)
        XCTAssertEqual(DemoTuning.firstLaunch, expected)
        XCTAssertEqual(defaults.string(forKey: DemoModel.sourceKey), "claude")
        XCTAssertEqual(DemoModel.chosenSource(launchOption: nil, remembered: defaults.string(forKey: DemoModel.sourceKey)),
                       .claude)
        XCTAssertEqual(launch(DemoTuning.load(from: defaults)), expected, "The next start does not read it back as written")
        XCTAssertFalse(DemoSettings.isFirstLaunch(defaults))
        XCTAssertFalse(DemoSettings.beginFirstLaunch(defaults), "The next start was a first launch too")
    }

    /// At any other start nothing is written: what is saved stays as it is,
    /// and what is not saved is not added.
    @MainActor
    func testOnlyAFirstLaunchWritesAnything() throws {
        let (defaults, domain) = try scratchSettings()
        defaults.set(ActivitySource.manual.rawValue, forKey: DemoModel.sourceKey)
        XCTAssertFalse(DemoSettings.beginFirstLaunch(defaults))
        XCTAssertFalse(DemoTuning.exists(in: defaults), "A tuning was written beside a saved source")
        XCTAssertEqual(defaults.string(forKey: DemoModel.sourceKey), "manual")

        DemoSettings.reset(defaults, domain: domain)
        var saved = DemoTuning()
        saved.particleSize = 3
        saved.save(to: defaults)
        XCTAssertFalse(DemoSettings.beginFirstLaunch(defaults))
        XCTAssertEqual(DemoTuning.load(from: defaults), saved, "A saved tuning was changed")
        XCTAssertNil(defaults.string(forKey: DemoModel.sourceKey), "A source was written beside a saved tuning")
    }

    /// The first launch's 300 points are brought into what fits, as a
    /// remembered size is, on a screen with less room.
    @MainActor
    func testAFirstLaunchsSizeIsBroughtIntoWhatFits() throws {
        let defaults = try scratchSettings().defaults
        XCTAssertTrue(DemoSettings.beginFirstLaunch(defaults))
        let options = LaunchOptions(["/path/to/Snow Globe"])
        XCTAssertEqual(DemoTuning.atLaunch(saved: DemoTuning.load(from: defaults), options: options,
                                           largestGlobeSize: 1_000).globeSize, 300)
        XCTAssertEqual(DemoTuning.atLaunch(saved: DemoTuning.load(from: defaults), options: options,
                                           largestGlobeSize: 250).globeSize, 250)
    }

    /// The defaults stay as they are: a field missing from a saved tuning
    /// is still read as embedded at 420 points.
    func testTheDefaultsAreNotTheFirstLaunchs() throws {
        XCTAssertFalse(DemoTuning().floating)
        XCTAssertEqual(DemoTuning().globeSize, 420)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(DemoTuning.firstLaunch))
                                   as? [String: Any])
        object.removeValue(forKey: "floating")
        object.removeValue(forKey: "globeSize")
        let tuning = DemoTuning.decode(try JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(tuning.floating, "A missing field was read as the first launch's")
        XCTAssertEqual(tuning.globeSize, 420)
    }

    /// Launch options win over what a first launch writes, as over what is
    /// remembered.
    @MainActor
    func testLaunchOptionsWinAtAFirstLaunch() throws {
        let defaults = try scratchSettings().defaults
        XCTAssertTrue(DemoSettings.beginFirstLaunch(defaults))
        let written = DemoTuning.load(from: defaults)
        XCTAssertFalse(launch(written, "--embedded").floating)
        XCTAssertFalse(launch(written, "--light").dark)
        XCTAssertEqual(launch(written, "--particle-size", "7.5").particleSize, 7.5)
        XCTAssertEqual(DemoModel.chosenSource(launchOption: "manual", remembered: defaults.string(forKey: DemoModel.sourceKey)),
                       .manual)
    }

    // MARK: What the globe is given

    func testTheGlobesConfigurationFieldByField() {
        var tuning = DemoTuning()
        tuning.dark = false
        tuning.disc = true
        tuning.particleLimit = 2_500.4
        tuning.particleSize = 3.5
        tuning.idleSpeed = 1.25
        tuning.trailLength = 0.6
        tuning.floating = true
        tuning.frameRate = 30
        tuning.transparency = 0.4
        tuning.glassEffect = 0.7
        tuning.motionSensitivity = 0.5
        tuning.globeSize = 300
        tuning.screenSaverScale = 2.25
        let floating = tuning.configuration
        XCTAssertEqual(floating.appearance, .light)
        XCTAssertEqual(floating.shape, .disc)
        XCTAssertEqual(floating.particleCount, 2_500)
        XCTAssertEqual(floating.particleSize, 3.5)
        XCTAssertEqual(floating.idleSpeed, 1.25)
        XCTAssertEqual(floating.trailLength, Float(0.6))
        XCTAssertTrue(floating.transparentBackground, "A floating globe has no background")
        XCTAssertEqual(floating.glassEffect, Float(0.7))
        XCTAssertEqual(floating.opacity, Float(1 - 0.4), "Floating, the glass is as transparent as asked")
        XCTAssertEqual(floating.motionSensitivity, 0.5)
        XCTAssertEqual(floating.preferredFramesPerSecond, 30)
        XCTAssertEqual(floating.presentation, .globe)

        tuning.floating = false
        let embedded = tuning.configuration
        XCTAssertFalse(embedded.transparentBackground, "An embedded globe has its background")
        XCTAssertEqual(embedded.opacity, 1, "Embedded, the glass is solid")
        XCTAssertEqual(embedded.glassEffect, Float(0.7))

        let plain = DemoTuning().configuration
        XCTAssertEqual(plain.appearance, .dark)
        XCTAssertEqual(plain.shape, .ring)
        XCTAssertNil(plain.preferredFramesPerSecond)
    }

    // MARK: What is on disk

    /// The names the tuning is saved under. A renamed field would lose what
    /// was remembered under the old name.
    func testTheSavedNamesAreThese() throws {
        func names(_ tuning: DemoTuning) throws -> Set<String> {
            Set(try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(tuning)) as? [String: Any]).keys)
        }
        let withoutFrameRate: Set<String> = ["dark", "disc", "particleLimit", "particleSize", "idleSpeed", "trailLength",
                                             "floating", "transparency", "glassEffect", "motionSensitivity", "globeSize",
                                             "screenSaverScale"]
        XCTAssertEqual(try names(DemoTuning()), withoutFrameRate, "A frame rate that follows the display is not written")
        var limited = DemoTuning()
        limited.frameRate = 30
        XCTAssertEqual(try names(limited), withoutFrameRate.union(["frameRate"]))
    }

    @MainActor
    func testTheKeysInTheDefaultsAreThese() {
        XCTAssertEqual(DemoTuning.key, "DemoTuning")
        XCTAssertEqual(DemoModel.sourceKey, "ActivitySource")
        XCTAssertEqual(WelcomePager.key, "WelcomePage")
        XCTAssertEqual(IconPlace.key, "IconPlace")
    }

    /// A tuning as it is saved, written out by hand, with no value at its
    /// default.
    private static let savedTuning = #"""
        {"dark": false, "disc": true, "particleLimit": 2500, "particleSize": 3.5, "idleSpeed": 1.25,
         "trailLength": 0.6, "floating": true, "frameRate": 30, "transparency": 0.4, "glassEffect": 0.7,
         "motionSensitivity": 0.5, "globeSize": 300, "screenSaverScale": 2.25}
        """#

    /// Every value of a saved tuning is read back.
    func testASavedTuningIsReadBackValueForValue() throws {
        let tuning = DemoTuning.decode(Data(Self.savedTuning.utf8))
        let defaults = DemoTuning()
        XCTAssertEqual(tuning.dark, false); XCTAssertNotEqual(defaults.dark, false)
        XCTAssertEqual(tuning.disc, true); XCTAssertNotEqual(defaults.disc, true)
        XCTAssertEqual(tuning.particleLimit, 2500); XCTAssertNotEqual(defaults.particleLimit, 2500)
        XCTAssertEqual(tuning.particleSize, 3.5); XCTAssertNotEqual(defaults.particleSize, 3.5)
        XCTAssertEqual(tuning.idleSpeed, 1.25); XCTAssertNotEqual(defaults.idleSpeed, 1.25)
        XCTAssertEqual(tuning.trailLength, 0.6); XCTAssertNotEqual(defaults.trailLength, 0.6)
        XCTAssertEqual(tuning.floating, true); XCTAssertNotEqual(defaults.floating, true)
        XCTAssertEqual(tuning.frameRate, 30); XCTAssertNotEqual(defaults.frameRate, 30)
        XCTAssertEqual(tuning.transparency, 0.4); XCTAssertNotEqual(defaults.transparency, 0.4)
        XCTAssertEqual(tuning.glassEffect, 0.7); XCTAssertNotEqual(defaults.glassEffect, 0.7)
        XCTAssertEqual(tuning.motionSensitivity, 0.5); XCTAssertNotEqual(defaults.motionSensitivity, 0.5)
        XCTAssertEqual(tuning.globeSize, 300); XCTAssertNotEqual(defaults.globeSize, 300)
        XCTAssertEqual(tuning.screenSaverScale, 2.25); XCTAssertNotEqual(defaults.screenSaverScale, 2.25)
    }

    /// The snow starts as a ring: a tuning saved without the shape reads as
    /// the ring, and one saved with the disc stays a disc.
    func testTheShapeIsTheRingUnlessTheDiscWasSaved() {
        XCTAssertFalse(DemoTuning().disc)
        XCTAssertFalse(DemoTuning.decode(Data(#"{"dark": true}"#.utf8)).disc)
        XCTAssertTrue(DemoTuning.decode(Data(#"{"dark": true, "disc": true}"#.utf8)).disc)
        XCTAssertFalse(DemoTuning.decode(Data(#"{"dark": true, "disc": false}"#.utf8)).disc)
    }

    /// Older builds saved the speech settings beside the rest; the app does
    /// not read them, and every other value is read back as saved.
    func testATuningSavedWithSpeechSettingsKeepsTheRest() {
        let speech = #""speakingTrailLength": 0.15, "speechExpression": 1.5, "liveWaveform": false, "flashFactor": 5,"#
        let withSpeech = Self.savedTuning.replacingOccurrences(of: #""trailLength": 0.6,"#,
                                                               with: #""trailLength": 0.6, "# + speech)
        XCTAssertNotEqual(withSpeech, Self.savedTuning)
        XCTAssertEqual(DemoTuning.decode(Data(withSpeech.utf8)), DemoTuning.decode(Data(Self.savedTuning.utf8)))
    }
}
