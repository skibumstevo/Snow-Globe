import XCTest

/// The demo's launch options: typos and unusable values are reported, not ignored.
final class LaunchOptionsTests: XCTestCase {
    private func options(_ arguments: String...) -> LaunchOptions {
        LaunchOptions(["/path/to/Snow Globe"] + arguments)
    }

    func testKnownOptionsAreReadWithoutComplaint() {
        let read = options("--particle-size", "3.5", "--light", "--window-info", "/tmp/info.json",
                           "--activity-source", "claude", "-NSDocumentRevisionsDebugMode", "YES")
        XCTAssertEqual(read.problems, [])
        XCTAssertEqual(read.number("--particle-size"), 3.5)
        XCTAssertTrue(read.has("--light"))
        XCTAssertFalse(read.has("--ring"))
        XCTAssertEqual(read.value("--window-info"), "/tmp/info.json")
        XCTAssertEqual(read.value("--activity-source"), "claude")
    }

    /// A source that is not one of the choices is reported and changes nothing.
    func testAnActivitySourceThatIsNotAChoiceIsReported() {
        let read = options("--activity-source", "chatgpt")
        XCTAssertEqual(read.problems, ["--activity-source chatgpt: not one of manual, claude; ignored"])
        XCTAssertNil(read.value("--activity-source"))
    }

    func testATypoIsReportedAsUnknown() {
        let read = options("--particle-sise", "3")
        XCTAssertEqual(read.problems, ["unknown option --particle-sise"])
        XCTAssertNil(read.number("--particle-size"))
    }

    func testUnusableValuesAreReported() {
        let read = options("--transparency", "half", "--activity-source", "robot", "--glass-effect", "4",
                           "--activity-log", "--light")
        XCTAssertEqual(read.problems, [
            "--transparency half: not a number; ignored",
            "--activity-source robot: not one of manual, claude; ignored",
            "--glass-effect 4: outside the allowed range; using 1",
            "--activity-log needs a value; ignored",
        ])
        XCTAssertNil(read.value("--transparency"))
        XCTAssertNil(read.value("--activity-source"))
        XCTAssertEqual(read.number("--glass-effect"), 4)  // clamped where it is used
        XCTAssertTrue(read.has("--light"))
    }

    /// A mistyped option after a text option is reported, not swallowed as
    /// the text. Any following "--" word is the next option.
    func testAMistypedOptionAfterATextOptionIsNotSwallowed() {
        let read = options("--window-info", "--ligth", "--activity-log", "--wndow-info", "/tmp/x")
        XCTAssertEqual(read.problems, [
            "--window-info needs a value; ignored",
            "unknown option --ligth",
            "--activity-log needs a value; ignored",
            "unknown option --wndow-info",
        ])
        XCTAssertNil(read.value("--window-info"))
        XCTAssertNil(read.value("--activity-log"))
        XCTAssertFalse(read.has("--light"))
        // Single-dash words are still values (a negative number, an odd name).
        let negative = options("--settle-after", "-5")
        XCTAssertEqual(negative.problems, ["--settle-after -5: outside the allowed range; using 0"])
    }

    func testRepeatedAndUnknownOptions() {
        let read = options("--snowfall", "--particle-limit", "500", "--particle-limit", "900", "--frobnicate")
        XCTAssertEqual(read.problems, [
            "unknown option --snowfall",
            "--particle-limit is given more than once; using the first",
            "unknown option --frobnicate",
        ])
        XCTAssertEqual(read.number("--particle-limit"), 500)
    }
}
