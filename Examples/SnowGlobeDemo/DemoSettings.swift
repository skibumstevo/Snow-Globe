import AppKit
import SnowGlobe

/// The tuning the app remembers between launches (UserDefaults, one JSON value).
/// Each field is read on its own, with its default when missing or unreadable,
/// so a build that adds a field keeps everything else that was remembered.
struct DemoTuning: Codable, Equatable {
    static let key = "DemoTuning"
    var dark = SnowGlobeConfiguration.default.appearance == .dark
    var disc = SnowGlobeConfiguration.default.shape == .disc
    var particleLimit = Double(SnowGlobeConfiguration.default.particleCount)
    var particleSize = Double(SnowGlobeConfiguration.default.particleSize)
    var idleSpeed = Double(SnowGlobeConfiguration.default.idleSpeed)
    var trailLength = Double(SnowGlobeConfiguration.default.trailLength)
    var floating = false
    var frameRate: Int?
    var transparency = 0.25
    var glassEffect = Double(SnowGlobeConfiguration.default.glassEffect)
    var motionSensitivity = Double(SnowGlobeConfiguration.default.motionSensitivity)
    var globeSize = 420.0
    /// The screen saver's size (ScreenSaverSettings.scale).
    var screenSaverScale = ScreenSaverSettings.defaultScale

    /// The remembered tuning; defaults when there is none or it is not JSON.
    static func decode(_ data: Data?) -> DemoTuning {
        guard let data, let tuning = try? JSONDecoder().decode(DemoTuning.self, from: data) else { return DemoTuning() }
        return tuning
    }

    static func load(from defaults: UserDefaults = .standard) -> DemoTuning { decode(defaults.data(forKey: key)) }

    /// Whether any tuning was ever saved.
    static func exists(in defaults: UserDefaults = .standard) -> Bool { defaults.data(forKey: key) != nil }

    func save(to defaults: UserDefaults = .standard) {
        guard !DemoSettings.isResetting else { return }
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    // The ranges of the values, as the library states them where it has them.
    static let particleLimitRange = Double(SnowGlobeConfiguration.particleCountRange.lowerBound)...Double(SnowGlobeConfiguration.particleCountRange.upperBound)
    static let particleSizeRange = doubles(SnowGlobeConfiguration.particleSizeRange)
    static let idleSpeedRange = doubles(SnowGlobeConfiguration.idleSpeedRange)
    static let trailLengthRange = doubles(SnowGlobeConfiguration.trailLengthRange)
    static let glassEffectRange = doubles(SnowGlobeConfiguration.glassEffectRange)
    static let motionSensitivityRange = doubles(SnowGlobeConfiguration.motionSensitivityRange)
    static let transparencyRange: ClosedRange<Double> = 0...1

    /// Every bound the library gives is exact as a Float and as a Double.
    private static func doubles(_ range: ClosedRange<Float>) -> ClosedRange<Double> {
        Double(range.lowerBound)...Double(range.upperBound)
    }

    /// What a first launch starts with: the defaults, with the globe floating
    /// at 300 points. The defaults themselves stay as they are, since they
    /// are also what a field missing from a saved tuning is read as.
    static var firstLaunch: DemoTuning {
        var tuning = DemoTuning()
        tuning.floating = true
        tuning.globeSize = 300
        return tuning
    }

    /// The tuning to start with: the remembered one, each value brought into
    /// its range, then the launch options over it.
    static func atLaunch(saved: DemoTuning, options: LaunchOptions, largestGlobeSize: Double) -> DemoTuning {
        saved.clamped(largestGlobeSize: largestGlobeSize).applying(options)
    }

    /// Every value in its range; the globe's size from the smallest floating
    /// size up to `largestGlobeSize`.
    func clamped(largestGlobeSize: Double) -> DemoTuning {
        var tuning = self
        tuning.particleLimit = particleLimit.clamped(to: Self.particleLimitRange)
        tuning.particleSize = particleSize.clamped(to: Self.particleSizeRange)
        tuning.idleSpeed = idleSpeed.clamped(to: Self.idleSpeedRange)
        tuning.trailLength = trailLength.clamped(to: Self.trailLengthRange)
        tuning.transparency = transparency.clamped(to: Self.transparencyRange)
        tuning.glassEffect = glassEffect.clamped(to: Self.glassEffectRange)
        tuning.motionSensitivity = motionSensitivity.clamped(to: Self.motionSensitivityRange)
        tuning.globeSize = GlobeSurface.rememberedPanelSize(globeSize, largest: largestGlobeSize)
        tuning.screenSaverScale = screenSaverScale.clamped(to: ScreenSaverSettings.scaleRange)
        return tuning
    }

    /// The launch options over this tuning: each one given wins.
    func applying(_ options: LaunchOptions) -> DemoTuning {
        var tuning = self
        if let value = options.number("--particle-limit") {
            tuning.particleLimit = value.rounded().clamped(to: Self.particleLimitRange)
        }
        if let value = options.number("--particle-size") {
            tuning.particleSize = value.clamped(to: Self.particleSizeRange)
        }
        if options.has("--light") { tuning.dark = false }
        if options.has("--disc") { tuning.disc = true }
        tuning.floating = options.has("--floating") || (floating && !options.has("--embedded"))
        if let value = options.number("--glass-effect") {
            tuning.glassEffect = value.clamped(to: Self.glassEffectRange)
        }
        if let value = options.number("--transparency") {
            tuning.transparency = value.clamped(to: Self.transparencyRange)
        }
        return tuning
    }

    /// What the globe is given.
    var configuration: SnowGlobeConfiguration {
        SnowGlobeConfiguration(appearance: dark ? .dark : .light,
                               shape: disc ? .disc : .ring,
                               particleCount: Int(particleLimit.rounded()),
                               particleSize: Float(particleSize), idleSpeed: Float(idleSpeed),
                               trailLength: Float(trailLength),
                               transparentBackground: floating,glassEffect: Float(glassEffect),
                               opacity: floating ? Float(1-transparency) : 1,
                               motionSensitivity: Float(motionSensitivity),
                               preferredFramesPerSecond: frameRate)
    }

    /// What the screen saver takes from the tuning: its own size, and the
    /// snow as the globe has it. The glass and the appearance do not apply
    /// to it.
    var screenSaver: ScreenSaverSettings {
        var settings = ScreenSaverSettings()
        settings.scale = screenSaverScale
        settings.disc = disc
        settings.particleLimit = particleLimit
        settings.particleSize = particleSize
        settings.idleSpeed = idleSpeed
        settings.trailLength = trailLength
        settings.frameRate = frameRate
        return settings
    }
}

extension DemoTuning {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DemoTuning()
        dark = values.value(.dark, or: defaults.dark)
        disc = values.value(.disc, or: defaults.disc)
        particleLimit = values.value(.particleLimit, or: defaults.particleLimit)
        particleSize = values.value(.particleSize, or: defaults.particleSize)
        idleSpeed = values.value(.idleSpeed, or: defaults.idleSpeed)
        trailLength = values.value(.trailLength, or: defaults.trailLength)
        floating = values.value(.floating, or: defaults.floating)
        frameRate = values.value(.frameRate, or: defaults.frameRate)
        transparency = values.value(.transparency, or: defaults.transparency)
        glassEffect = values.value(.glassEffect, or: defaults.glassEffect)
        motionSensitivity = values.value(.motionSensitivity, or: defaults.motionSensitivity)
        globeSize = values.value(.globeSize, or: defaults.globeSize)
        screenSaverScale = values.value(.screenSaverScale, or: defaults.screenSaverScale)
    }
}

/// Writes the tuning at most once per interval, since a slider drag or a
/// scroll over the floating globe changes it many times a second: the last
/// change is written when the interval ends, or when the app quits.
@MainActor
final class TuningSaver {
    static let shared = TuningSaver(write: TuningSaver.rememberAndExport)
    nonisolated static let interval: TimeInterval = 0.5

    private let interval: TimeInterval
    private let write: (DemoTuning) -> Void
    private var pending: DemoTuning?
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    /// What the app's own saver does with each tuning: remember it, and pass
    /// the look on to the screen saver if one is installed (it reads the
    /// file the next time it starts).
    nonisolated static func rememberAndExport(_ tuning: DemoTuning) {
        guard !DemoSettings.isResetting else { return }
        tuning.save()
        ScreenSaverInstaller.standard.exportLook(tuning.screenSaver)
    }

    init(interval: TimeInterval = TuningSaver.interval, notificationCenter: NotificationCenter = .default,
         write: @escaping (DemoTuning) -> Void = { $0.save() }) {
        self.interval = interval
        self.write = write
        observer = notificationCenter.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                  queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    /// Remember `tuning` to be written within `interval`.
    func schedule(_ tuning: DemoTuning) {
        pending = tuning
        guard timer == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        // Common modes: also while a slider is being dragged.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Write what is waiting, now.
    func flush() {
        timer?.invalidate()
        timer = nil
        guard let tuning = pending else { return }
        pending = nil
        write(tuning)
    }
}

/// A first launch, and a way back to it.
///
/// A first launch is a start that finds neither a saved tuning nor a chosen
/// activity source. It writes down what it starts with (the globe floating,
/// following Claude, the icon in the Dock alone, the welcome open at its
/// first page) before anything reads the settings, so every later start, and
/// the rest of this one, finds them remembered as usual.
///
/// The reset forgets everything the app remembers in its own UserDefaults
/// domain (tuning, floating position and size, activity source, where the
/// icon is, the welcome's page), and the look it passed on to the screen
/// saver, so the next start is a first launch again. Open at login is a
/// system setting and is left as it is, and an installed screen saver stays
/// installed (it goes back to its default look).
enum DemoSettings {
    /// True once this process is about to restart for a reset; nothing is
    /// saved after that, so the quitting copy cannot write old values back.
    nonisolated(unsafe) static var isResetting = false

    /// Whether `defaults` hold neither a saved tuning nor a chosen activity
    /// source. Nothing else counts: not Sparkle's keys, not the floating
    /// globe's saved place.
    @MainActor static func isFirstLaunch(_ defaults: UserDefaults = .standard) -> Bool {
        !DemoTuning.exists(in: defaults) && defaults.object(forKey: DemoModel.sourceKey) == nil
    }

    /// At a first launch, writes down what it starts with: `DemoTuning.firstLaunch`,
    /// Claude as the activity source, `IconPlace.firstLaunch`, and the
    /// welcome at its first page, which the start then opens. Returns
    /// whether it was a first launch; at any other start it writes nothing.
    /// Launch options are not written: they win over these as over anything
    /// remembered.
    @discardableResult
    @MainActor static func beginFirstLaunch(_ defaults: UserDefaults = .standard) -> Bool {
        guard isFirstLaunch(defaults) else { return false }
        DemoTuning.firstLaunch.save(to: defaults)
        defaults.set(ActivitySource.claude.rawValue, forKey: DemoModel.sourceKey)
        defaults.set(IconPlace.firstLaunch.rawValue, forKey: IconPlace.key)
        WelcomePager.remember(1, in: defaults)
        return true
    }

    /// Forgets what the app remembers, so that the next start is a first
    /// launch.
    ///
    /// - Parameter screenSaverFile: The look passed on to the screen saver
    ///   (ScreenSaverSettings.fileURL()), removed with the rest; only the app
    ///   itself names the real file. Only a regular file or a link is removed
    ///   (a link, not what it points to): anything else there is not the look.
    static func reset(_ defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier,
                      screenSaverFile: URL? = nil) {
        if let domain { defaults.removePersistentDomain(forName: domain) }
        defaults.synchronize()
        if let screenSaverFile,
           let type = (try? FileManager.default.attributesOfItem(atPath: screenSaverFile.path))?[.type] as? FileAttributeType,
           type == .typeRegular || type == .typeSymbolicLink {
            try? FileManager.default.removeItem(at: screenSaverFile)
        }
    }
}

extension Double {
    /// This value brought into `range`.
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, self))
    }
}
