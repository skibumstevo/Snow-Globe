// Installing the screen saver that the app carries
// (Contents/PlugIns/Snow Globe.saver) into ~/Library/Screen Savers, replacing
// a copy from another build, or moving it to the Trash. It touches one item
// only, "Snow Globe.saver" in that folder, and only if that item is a Snow
// Globe screen saver and a real folder. Choosing it as the screen saver is
// left to the user in System Settings.

import AppKit

struct ScreenSaverInstaller {
    static let bundleName = "Snow Globe.saver"
    /// The principal class every Snow Globe screen saver names in its
    /// Info.plist: how one is recognized, whoever signed it and whichever
    /// build of the app it came from.
    static let principalClass = "SnowGlobeScreenSaverView"

    /// The screen saver inside this app, if this build carries one.
    var bundled: URL?
    /// The user's Screen Savers folder.
    var folder: URL
    var fileManager = FileManager.default
    /// Moves an item to the Trash. No default on purpose: only `standard`
    /// names the real Trash, and every test must supply its own.
    var trash: (URL) throws -> Void
    /// Ends the helper processes in which macOS runs screen savers, so that
    /// the next start loads what is on disk now (see `endScreenSaverHosts`).
    /// No default on purpose, as above.
    var endHosts: () -> Void

    /// The app's own: its bundled screen saver, the user's folder, the real
    /// Trash and the real helper processes.
    static var standard: ScreenSaverInstaller {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        let bundled = Bundle.main.builtInPlugInsURL?.appendingPathComponent(bundleName)
        return ScreenSaverInstaller(bundled: bundled.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
                                    folder: library.appendingPathComponent("Screen Savers"),
                                    trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                                    endHosts: { endScreenSaverHosts() })
    }

    /// Where the installed copy is, or would be.
    var installed: URL { folder.appendingPathComponent(Self.bundleName) }

    enum Status: Equatable, CaseIterable {
        /// This build of the app carries no screen saver.
        case unavailable
        case notInstalled
        /// The installed copy is the one inside this app.
        case installed
        /// A Snow Globe screen saver from another build of the app is installed.
        case otherBuild
        /// Something that is not a Snow Globe screen saver has that name,
        /// or the item there is a link to somewhere else.
        case blocked
    }

    enum Failure: LocalizedError, Equatable {
        case notBundled
        case blocked

        var errorDescription: String? {
            switch self {
            case .notBundled: return "This copy of Snow Globe does not contain the screen saver."
            case .blocked: return "Something else named “\(ScreenSaverInstaller.bundleName)” is in your Screen Savers folder. Snow Globe will not replace or remove it."
            }
        }
    }

    var status: Status {
        guard let bundled else { return .unavailable }
        guard itemExists(at: installed) else { return .notInstalled }
        guard isOurs(installed) else { return .blocked }
        return sameBuild(installed, bundled) ? .installed : .otherBuild
    }

    /// True if anything (a file, a folder, even a dangling link) is there.
    private func itemExists(at url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)) != nil
    }

    /// The item is a Snow Globe screen saver that this installer may replace
    /// or remove: recognized as one, and itself a folder in that place, not
    /// a link. (A link would be read through to a bundle somewhere else,
    /// which replacing or trashing the link would not touch as intended.)
    private func isOurs(_ url: URL) -> Bool {
        let type = (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        return type != .typeSymbolicLink && isSnowGlobe(url)
    }

    /// A screen saver bundle whose Info.plist names Snow Globe's principal class.
    func isSnowGlobe(_ bundle: URL) -> Bool {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        return info["NSPrincipalClass"] as? String == Self.principalClass
    }

    /// Whether two screen saver bundles are the same build: the same files,
    /// file for file, with the same contents. A file missing, added or
    /// changed on either side, or a link pointing elsewhere, makes them
    /// different; permissions and extended attributes do not count. A code
    /// signature's list of hashes is not enough: it says what the files
    /// should be, not that they are there.
    private func sameBuild(_ a: URL, _ b: URL) -> Bool {
        fileManager.contentsEqual(atPath: a.path, andPath: b.path)
    }

    /// Copy the app's screen saver into the user's folder, replacing a Snow
    /// Globe screen saver already there. The copy is made beside the
    /// destination first and then moved into place in one step, so a failure
    /// part-way leaves whatever was there before.
    func install() throws {
        guard let bundled else { throw Failure.notBundled }
        let existing = itemExists(at: installed)
        if existing && !isOurs(installed) { throw Failure.blocked }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        // Hidden, and without the ".saver" ending, so System Settings never lists it.
        let staging = folder.appendingPathComponent(".Snow Globe installing \(UUID().uuidString)")
        do {
            try fileManager.copyItem(at: bundled, to: staging)
            if existing {
                // New metadata only: the old copy's extended attributes (a
                // quarantine mark, say) must not be carried onto the new one.
                _ = try fileManager.replaceItemAt(installed, withItemAt: staging, backupItemName: nil,
                                                  options: .usingNewMetadataOnly)
            } else {
                try fileManager.moveItem(at: staging, to: installed)
            }
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
        // A helper process may still hold an older copy: the one just
        // replaced, or one that was removed by hand before this install.
        endHosts()
    }

    /// Move the installed Snow Globe screen saver to the Trash (it can be put
    /// back from there). Does nothing if none is installed.
    func remove() throws {
        guard itemExists(at: installed) else { return }
        guard isOurs(installed) else { throw Failure.blocked }
        try trash(installed)
        endHosts()
    }

    /// The path of the program in which macOS runs third-party screen savers
    /// (one for Apple silicon, one for Intel screen savers).
    static func isScreenSaverHost(path: String) -> Bool {
        let folder = "/System/Library/Frameworks/ScreenSaver.framework/PlugIns/"
        return [folder + "legacyScreenSaver.appex/Contents/MacOS/legacyScreenSaver",
                folder + "legacyScreenSaver-x86_64.appex/Contents/MacOS/legacyScreenSaver-x86_64"].contains(path)
    }

    /// End this user's screen saver helper processes; returns how many were
    /// told to end.
    ///
    /// macOS keeps a helper, and the code it loaded, for as long as the user
    /// stays logged in, so after the copy on disk is replaced or removed it
    /// would go on running the old code. macOS starts a fresh helper when one
    /// is next needed (screen saver authors run `killall legacyScreenSaver`
    /// after an update). Which screen saver a helper holds cannot be told
    /// from outside, so every one of this user's is ended; one that is
    /// showing something (the preview in System Settings, say) goes blank
    /// until it is shown again. Helpers are recognized by the full path of
    /// their program, never by a name alone; the system refuses to end
    /// another user's.
    @discardableResult
    static func endScreenSaverHosts() -> Int {
        screenSaverHosts().filter { kill($0, SIGTERM) == 0 }.count
    }

    /// The process ids of the screen saver helpers running now (any user's;
    /// only this user's can be ended). Looks, changes nothing.
    static func screenSaverHosts() -> [pid_t] {
        let capacity = Int(proc_listallpids(nil, 0)) + 256
        guard capacity > 256 else { return [] }
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride)))
        guard count > 0 else { return [] }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(min(count, capacity)).filter { pid in
            pid > 1 && proc_pidpath(pid, &path, UInt32(path.count)) > 0 && isScreenSaverHost(path: String(cString: path))
        }
    }

    /// Pass the look on to an installed screen saver; nothing is written
    /// while none is installed. Returns whether the file now holds the look:
    /// false if no screen saver is installed or the file could not be
    /// written, true also when it already held the same.
    @discardableResult
    func exportLook(_ settings: ScreenSaverSettings, to file: URL = ScreenSaverSettings.fileURL()) -> Bool {
        guard itemExists(at: installed), isSnowGlobe(installed) else { return false }
        // The one setting the app has no control for stays as the file has it.
        let current = ScreenSaverSettings.read(from: file)
        var look = settings
        look.checksPresentation = current.checksPresentation
        // Most tuning changes (the globe's size, its glass) are no news to the
        // screen saver: leave the file alone unless something in it changes.
        if look == current && fileManager.fileExists(atPath: file.path) { return true }
        return (try? look.write(to: file)) != nil
    }

    /// This Mac's macOS, as its major version number (14, 15, 26, 27).
    static var macOS: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }

    /// The address of the System Settings pane where the screen saver is
    /// chosen: from macOS 26 Wallpaper, whose "Screen Saver…" button opens
    /// the list; on macOS 14 and 15 a Screen Saver pane of its own. Chosen by
    /// version, not by trying one after another: System Settings accepts any
    /// such address and merely opens at its top level for one it does not
    /// know.
    static func settingsURL(macOS major: Int) -> String {
        major >= 26 ? "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"
                    : "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension"
    }

    /// The same place in words, for the panel.
    static func settingsPath(macOS major: Int) -> String {
        major >= 26 ? "System Settings › Wallpaper › Screen Saver…" : "System Settings › Screen Saver"
    }

    /// Open System Settings where the screen saver is chosen. Only opens the
    /// pane; nothing is selected or changed.
    @MainActor static func openSystemSettings() {
        if let url = URL(string: settingsURL(macOS: macOS)) { NSWorkspace.shared.open(url) }
    }
}

extension ScreenSaverInstaller.Status {
    /// A sentence for the screen saver's own panel.
    var detail: String {
        switch self {
        case .unavailable: return ScreenSaverInstaller.Failure.notBundled.localizedDescription
        case .notInstalled: return "Not installed. Installing copies it into your Screen Savers folder."
        case .installed: return "Installed."
        case .otherBuild: return "A copy from another build of Snow Globe is installed. Update it to match this one."
        case .blocked: return ScreenSaverInstaller.Failure.blocked.localizedDescription
        }
    }

    /// A Snow Globe screen saver is in place (this build's or another's).
    var isInstalled: Bool { self == .installed || self == .otherBuild }
}

/// What the controls' Screen saver line shows: a first button that is also
/// the status, Options… at the right, which opens the panel, and a line under
/// them when there is something to say.
struct ScreenSaverLine: Equatable {
    /// Install, Update or Installed.
    var title: String
    /// While enabled it is drawn as the prominent button.
    var isEnabled: Bool
    /// Options… opens the panel, which has something to show only while a
    /// screen saver is installed. While it is disabled the panel is closed.
    var optionsEnabled: Bool
    /// The line under the row, if any.
    var note: Note?

    enum Note: Equatable {
        /// What went wrong the last time something was tried, in red.
        case problem(String)
        /// Why Install cannot be pressed.
        case reason(String)
    }

    /// Every title the first button can have, each once.
    static let titles: [String] = ScreenSaverInstaller.Status.allCases.reduce(into: []) { titles, status in
        let title = ScreenSaverLine(status: status, problem: nil).title
        if !titles.contains(title) { titles.append(title) }
    }

    init(status: ScreenSaverInstaller.Status, problem: String?) {
        switch status {
        case .notInstalled: (title, isEnabled) = ("Install", true)
        case .otherBuild: (title, isEnabled) = ("Update", true)
        case .installed: (title, isEnabled) = ("Installed", false)
        case .blocked, .unavailable: (title, isEnabled) = ("Install", false)
        }
        optionsEnabled = status.isInstalled
        if let problem {
            note = .problem(problem)
        } else if status == .blocked || status == .unavailable {
            note = .reason(status.detail)
        } else {
            note = nil
        }
    }
}

/// The question the app asks when it starts with a screen saver of another
/// build installed: update it to match, or later. The app and the screen
/// saver work together (GlobeMirror) and should be of one build, but an app
/// update leaves the installed copy as it was.
enum ScreenSaverUpdateQuestion {
    /// The build of the app for which "Later" was answered, in the app's own
    /// defaults (so Reset Settings forgets it).
    static let laterKey = "ScreenSaverUpdateLaterBuild"

    /// Whether to ask at start: only while a Snow Globe screen saver of
    /// another build is installed, and unless "Later" was answered for this
    /// build. Where none is installed nothing is offered unasked.
    static func asksAtStart(status: ScreenSaverInstaller.Status, build: String, laterAnsweredFor: String?) -> Bool {
        status == .otherBuild && laterAnsweredFor != build
    }

    /// This build of the app: its version and build number.
    static var thisBuild: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}

/// The controls' view of the screen saver: whether it is installed, and what
/// went wrong the last time something was tried.
@MainActor
final class ScreenSaverControlModel: ObservableObject {
    @Published private(set) var status: ScreenSaverInstaller.Status
    @Published private(set) var problem: String?
    /// The look the controls would hand over: the snow as the globe has it.
    /// The controls keep it current; an update from the menu or from the
    /// question at start hands it over.
    var look: ScreenSaverSettings
    private let installer: ScreenSaverInstaller
    private let lookFile: URL

    init(installer: ScreenSaverInstaller = .standard, lookFile: URL = ScreenSaverSettings.fileURL(),
         look: ScreenSaverSettings = ScreenSaverSettings()) {
        self.installer = installer
        self.lookFile = lookFile
        self.look = look
        status = installer.status
    }

    /// Look again (the folder can change behind the app's back).
    func refresh() { status = installer.status }

    /// Install or update, then hand the screen saver its look.
    func install(look: ScreenSaverSettings) {
        do {
            try installer.install()
            problem = installer.exportLook(look, to: lookFile) ? nil
                : "The screen saver is installed, but its look could not be saved; it will use its defaults."
        } catch {
            problem = "Could not install the screen saver: \(error.localizedDescription)"
        }
        refresh()
    }

    /// The line's first button: installs, or updates a copy of another
    /// build. Returns whether the panel should open now, which it does after
    /// an install from nothing that succeeded: it then shows the size and
    /// where to switch the screen saver on.
    func installFromTheLine(look: ScreenSaverSettings) -> Bool {
        let before = status
        install(look: look)
        return before == .notInstalled && status == .installed
    }

    /// Move the installed copy to the Trash.
    func remove() {
        do {
            try installer.remove()
            problem = nil
        } catch {
            problem = "Could not remove the screen saver: \(error.localizedDescription)"
        }
        refresh()
    }
}
