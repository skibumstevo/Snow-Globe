import XCTest

/// The app's menu: the lines of the globe's and the snowflake's menu and of
/// the Dock icon's, with and without a waiting update.
final class AppMenuTests: XCTestCase {
    private func menu(waiting: String? = nil, takesUpdates: Bool = true, source: ActivitySource = .claude,
                      summary: String? = "3 sessions, 1 working, 1 needs you, 1 finished",
                      otherScreenSaver: Bool = false) -> AppMenu {
        AppMenu(waitingUpdate: waiting, takesUpdates: takesUpdates, source: source, summary: summary,
                screenSaverIsOfAnotherBuild: otherScreenSaver)
    }

    /// The words of each line, a separator as "-".
    private func words(_ lines: [AppMenu.Line]) -> [String] { lines.map { $0.title ?? "-" } }

    private let body = ["Show Controls", "Welcome to Snow Globe", "-", "Activity Source", "Manual", "Claude",
                        "3 sessions, 1 working, 1 needs you, 1 finished", "-", "Check for Updates…", "Reset Settings…"]

    /// The globe's and the snowflake's menu end with Quit; the Dock icon's
    /// has the same lines without it.
    func testTheThreeMenusHaveTheSameLinesAndTheDockNoQuit() {
        XCTAssertEqual(words(menu().lines(includingQuit: true)), body + ["Quit Snow Globe"])
        XCTAssertEqual(words(menu().lines(includingQuit: false)), body)
    }

    /// While an update waits its line is the first of every menu, with a
    /// separator under it.
    func testAWaitingUpdateIsTheFirstLineOfEveryMenu() {
        let waiting = menu(waiting: "Update to Snow Globe 1.4.1…")
        XCTAssertEqual(words(waiting.lines(includingQuit: true)),
                       ["Update to Snow Globe 1.4.1…", "-"] + body + ["Quit Snow Globe"])
        XCTAssertEqual(words(waiting.lines(includingQuit: false)), ["Update to Snow Globe 1.4.1…", "-"] + body)
        XCTAssertEqual(waiting.lines(includingQuit: true).first, .update(title: "Update to Snow Globe 1.4.1…"))
    }

    /// The chosen source has the checkmark; Claude's summary is there only
    /// while Claude is followed.
    func testTheChosenSourceAndTheSummary() {
        let claude = menu().lines(includingQuit: true)
        XCTAssertTrue(claude.contains(.source(.claude, isChosen: true)))
        XCTAssertTrue(claude.contains(.source(.manual, isChosen: false)))
        let manual = menu(source: .manual, summary: nil).lines(includingQuit: true)
        XCTAssertTrue(manual.contains(.source(.manual, isChosen: true)))
        XCTAssertTrue(manual.contains(.source(.claude, isChosen: false)))
        XCTAssertFalse(manual.contains { if case .summary = $0 { return true } else { return false } })
    }

    /// Update Screen Saver… only while the installed one is of another
    /// build, above Check for Updates….
    func testUpdateScreenSaverOnlyWhileItIsOfAnotherBuild() {
        let lines = words(menu(otherScreenSaver: true).lines(includingQuit: true))
        XCTAssertEqual(Array(lines.suffix(4)), ["Update Screen Saver…", "Check for Updates…", "Reset Settings…", "Quit Snow Globe"])
        XCTAssertFalse(words(menu().lines(includingQuit: true)).contains("Update Screen Saver…"))
    }

    /// A copy that takes no updates has neither the update's line nor Check
    /// for Updates….
    func testACopyWithoutUpdatesOffersNone() {
        let lines = words(menu(waiting: "Update to Snow Globe 1.4.1…", takesUpdates: false).lines(includingQuit: true))
        XCTAssertEqual(lines.first, "Show Controls")
        XCTAssertFalse(lines.contains("Check for Updates…"))
    }
}
