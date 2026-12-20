// How the screen saver's cloud should look, as the app passes it on.
//
// The screen saver needs its look when it makes a cloud, before any answer
// from the app can arrive, and also when the app is not running. Its sandbox
// cannot read the app's preferences, but it may read files. So the app writes
// this small file whenever the look changes, and the screen saver reads it
// for each new cloud:
//
//     ~/Library/Application Support/Snow Globe/ScreenSaver.json
//
// It holds only the numbers below (sizes, counts, speeds). A missing or
// unreadable file gives the defaults, so the screen saver works without the
// app ever having run. Compiled into the app, the screen saver and the tests.

import Foundation
import SnowGlobe

struct ScreenSaverSettings: Codable, Equatable {
    /// The cloud's size: 1 is as large as the glass globe would be drawn in
    /// the same view (89% of the screen's height across). The default runs a
    /// little off the top and bottom of a wide screen.
    var scale = ScreenSaverSettings.defaultScale
    var disc = SnowGlobeConfiguration.default.shape == .disc
    var particleLimit = Double(SnowGlobeConfiguration.default.particleCount)
    var particleSize = Double(SnowGlobeConfiguration.default.particleSize)
    var idleSpeed = Double(SnowGlobeConfiguration.default.idleSpeed)
    var trailLength = Double(SnowGlobeConfiguration.default.trailLength)
    /// Drawing rate limit; nil follows the display.
    var frameRate: Int?
    /// Whether the screen saver checks that its frames reach a screen
    /// (SnowGlobeVisibility.presentation). The check lets a view the system
    /// never shows give way to another; the cloud draws either way. Switched
    /// off, no view gives way and the newest draws. The app has no control
    /// for this and never changes it: it is a way out, should the check take
    /// a view that is shown for one that is not. Set it to false in the file
    /// by hand.
    var checksPresentation = true

    static let defaultScale = 1.7
    /// The sizes the app's slider offers. At 1 the whole cloud fits the
    /// screen's height; at 3 only its middle is on screen.
    static let scaleRange = 1.0...3.0

    init() {}

    /// Each field is read on its own, with its default when missing or
    /// unreadable, so a newer app and an older screen saver (or the other way
    /// around) understand each other.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ScreenSaverSettings()
        scale = values.value(.scale, or: defaults.scale)
        disc = values.value(.disc, or: defaults.disc)
        particleLimit = values.value(.particleLimit, or: defaults.particleLimit)
        particleSize = values.value(.particleSize, or: defaults.particleSize)
        idleSpeed = values.value(.idleSpeed, or: defaults.idleSpeed)
        trailLength = values.value(.trailLength, or: defaults.trailLength)
        frameRate = values.value(.frameRate, or: defaults.frameRate)
        checksPresentation = values.value(.checksPresentation, or: defaults.checksPresentation)
    }

    /// How the screen saver draws with these settings: the cloud presentation,
    /// everything else as the globe is tuned. Values outside their ranges
    /// (a hand-edited file) are brought back in; the library clamps the rest.
    var configuration: SnowGlobeConfiguration {
        let size = scale.isFinite ? min(Self.scaleRange.upperBound, max(Self.scaleRange.lowerBound, scale)) : Self.defaultScale
        let count = particleLimit.isFinite ? particleLimit : Double(SnowGlobeConfiguration.default.particleCount)
        return SnowGlobeConfiguration(shape: disc ? .disc : .ring,
                                      particleCount: Int(min(1e9, max(0, count)).rounded()),
                                      particleSize: Float(particleSize), idleSpeed: Float(idleSpeed),
                                      trailLength: Float(trailLength),
                                      // Nothing is dragged or shaken in a screen saver.
                                      motionSensitivity: 0,
                                      preferredFramesPerSecond: frameRate,
                                      presentation: .cloud, cloudScale: Float(size))
    }

    // MARK: The file

    /// The user's real home folder. Inside the screen saver's sandbox the
    /// usual calls (NSHomeDirectory, FileManager) answer with the sandbox's
    /// own container instead, so ask the password database.
    static func realHomeDirectory() -> URL {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Where the app writes and the screen saver reads.
    static func fileURL(home: URL = realHomeDirectory()) -> URL {
        home.appendingPathComponent("Library/Application Support/Snow Globe/ScreenSaver.json")
    }

    /// The largest look file read. A real one is a few hundred bytes;
    /// anything large is not ours.
    static let maxFileSize = 65_536

    /// The settings in `file`; the defaults if it is missing, unreadable or
    /// not what this code wrote. Only a regular file of at most `maxFileSize`
    /// bytes is read, and a link at its path is not followed (SmallFile).
    /// Never throws and never waits: the screen saver must start.
    static func read(from file: URL = fileURL()) -> ScreenSaverSettings {
        guard let data = SmallFile.contents(of: file, atMost: maxFileSize),
              let settings = try? JSONDecoder().decode(ScreenSaverSettings.self, from: data) else { return ScreenSaverSettings() }
        return settings
    }

    /// Write the settings, creating the folder if needed. Only the file's
    /// contents change (atomically), so a screen saver reading at that moment
    /// sees the old file or the new one, never half of each.
    func write(to file: URL = fileURL()) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}

extension KeyedDecodingContainer {
    /// The value under `key`, or `fallback` when it is missing or cannot be
    /// read as a `T`: one field that is wrong does not lose the others.
    func value<T: Decodable>(_ key: Key, or fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}
