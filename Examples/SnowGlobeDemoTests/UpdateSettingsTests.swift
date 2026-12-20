import XCTest

/// The app has an updater only when its Info.plist names a build number, a
/// feed and a public key.
final class UpdateSettingsTests: XCTestCase {
    private let complete: [String: Any] = [
        "CFBundleVersion": "28",
        "SUFeedURL": "https://example.com/appcast.xml",
        "SUPublicEDKey": "a public key",
    ]

    private func without(_ key: String) -> [String: Any] {
        var info = complete
        info[key] = nil
        return info
    }

    private func with(_ key: String, _ value: Any) -> [String: Any] {
        var info = complete
        info[key] = value
        return info
    }

    func testAllThreePresentTakesUpdates() {
        XCTAssertTrue(UpdateSettings.takesUpdates(info: complete))
    }

    func testNoInfoDictionaryTakesNoUpdates() {
        XCTAssertFalse(UpdateSettings.takesUpdates(info: nil))
    }

    func testAMissingBuildNumberTakesNoUpdates() {
        XCTAssertFalse(UpdateSettings.takesUpdates(info: without("CFBundleVersion")))
    }

    func testAMissingFeedTakesNoUpdates() {
        XCTAssertFalse(UpdateSettings.takesUpdates(info: without("SUFeedURL")))
    }

    func testAMissingKeyTakesNoUpdates() {
        XCTAssertFalse(UpdateSettings.takesUpdates(info: without("SUPublicEDKey")))
    }

    func testAnEmptyBuildNumberTakesNoUpdates() {
        XCTAssertFalse(UpdateSettings.takesUpdates(info: with("CFBundleVersion", "")))
    }

    func testAnEmptyFeedTakesNoUpdates() {
        XCTAssertFalse(UpdateSettings.takesUpdates(info: with("SUFeedURL", "")))
    }

    func testAnEmptyKeyTakesNoUpdates() {
        XCTAssertFalse(UpdateSettings.takesUpdates(info: with("SUPublicEDKey", "")))
    }

    /// A value of another type, as a hand-edited Info.plist could hold, is not taken for a string.
    func testAValueThatIsNotAStringTakesNoUpdates() {
        XCTAssertFalse(UpdateSettings.takesUpdates(info: with("CFBundleVersion", 28)))
        XCTAssertFalse(UpdateSettings.takesUpdates(info: with("SUFeedURL", URL(string: "https://example.com/appcast.xml")!)))
        XCTAssertFalse(UpdateSettings.takesUpdates(info: with("SUPublicEDKey", Data(count: 32))))
    }
}
