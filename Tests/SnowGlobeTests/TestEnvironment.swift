import Foundation
import XCTest
@testable import SnowGlobe

/// What the tests of both targets share about the Mac they run on: its
/// settings and its displays' sleep, kept out of what a test decides.
extension XCTestCase {
    /// Settings of the test's own that leave nothing behind. A domain given
    /// as a path keeps its file in a scratch folder (as "<path>.plist"), not
    /// in ~/Library/Preferences; the domain and the folder go in a teardown.
    func scratchSettings() throws -> (defaults: UserDefaults, domain: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let domain = folder.appendingPathComponent("Settings").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        return (defaults, domain)
    }

    #if os(macOS)
    /// For the length of this test the screens count as awake, whatever this
    /// Mac's display is doing; the library's own reading is put back in a
    /// teardown.
    @MainActor
    func screensAreAwakeForThisTest() {
        let own = FramePacer.screensAreAsleep
        FramePacer.screensAreAsleep = { false }
        addTeardownBlock { @MainActor in FramePacer.screensAreAsleep = own }
    }
    #endif
}
