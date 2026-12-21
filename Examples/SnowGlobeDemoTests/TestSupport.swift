import Foundation
import ServiceManagement

/// Stands in for Claude's file source: the test hands the monitor each snapshot.
final class FakeSource: ClaudeActivitySource {
    var onSnapshot: ((ClaudeSnapshot) -> Void)?
    private(set) var running = false
    func start() { running = true }
    func stop() { running = false }
    func send(_ snapshot: ClaudeSnapshot) { onSnapshot?(snapshot) }
}

func session(_ key: String, _ status: ClaudeSession.Status, changed: Date? = nil) -> ClaudeSession {
    ClaudeSession(key: key, status: status, statusChangedAt: changed)
}

func snapshot(_ sessions: [ClaudeSession], writing: Int = 0, unreadable: Int = 0) -> ClaudeSnapshot {
    ClaudeSnapshot(available: true, sessions: sessions, transcriptsWriting: writing,
                   unreadableFiles: (0..<unreadable).map { "unreadable-\($0).json" })
}

/// Stands in for the system's login item: registering and unregistering
/// change its status as the system would, or fail; nothing reaches macOS.
final class FakeLoginItem {
    var status: SMAppService.Status = .notRegistered
    /// Registering leaves the item waiting for the person's approval.
    var needsApproval = false
    var failure: Error?
    private(set) var registered = 0
    private(set) var settingsOpened = 0

    var item: LoginItem {
        LoginItem(status: { self.status },
                  register: {
                      if let failure = self.failure { throw failure }
                      self.registered += 1
                      self.status = self.needsApproval ? .requiresApproval : .enabled
                  },
                  unregister: {
                      if let failure = self.failure { throw failure }
                      self.status = .notRegistered
                  },
                  openSettings: { self.settingsOpened += 1 })
    }
}

extension LoginItem {
    /// A login item that is not registered and never reaches macOS.
    static var standIn: LoginItem { FakeLoginItem().item }
}

/// A stand-in screen saver bundle: just the files the installer looks at.
func makeSaver(at url: URL, principalClass: String? = ScreenSaverInstaller.principalClass,
               program: String = "the app's copy") throws {
    let files = FileManager.default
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

/// Screen savers in a scratch folder of their own: an app's copy, a Screen
/// Savers folder, a Trash and a look file, all inside it. Ending the helper
/// processes does nothing. Nothing here reaches the real Screen Savers
/// folder, the real Trash or the real look file.
final class StandInScreenSavers {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeStandInSavers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// An installer whose app carries a screen saver of `program`, or none.
    func installer(bundling program: String? = "this build") throws -> ScreenSaverInstaller {
        var bundled: URL?
        if let program {
            bundled = folder.appendingPathComponent("App/PlugIns/\(ScreenSaverInstaller.bundleName)")
            if !FileManager.default.fileExists(atPath: bundled!.path) { try makeSaver(at: bundled!, program: program) }
        }
        let trash = folder.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return ScreenSaverInstaller(bundled: bundled, folder: folder.appendingPathComponent("Library/Screen Savers"),
                                    trash: { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent(UUID().uuidString)) },
                                    endHosts: {})
    }

    /// The controls' model over `installer(bundling:)`.
    @MainActor func model(bundling program: String? = "this build") throws -> ScreenSaverControlModel {
        ScreenSaverControlModel(installer: try installer(bundling: program), lookFile: folder.appendingPathComponent("look.json"))
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

extension ScreenSaverControlModel {
    /// The model of an app that carries no screen saver; it never looks at
    /// any folder.
    static var standIn: ScreenSaverControlModel {
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent("SnowGlobeNoSaver-\(UUID().uuidString)")
        return ScreenSaverControlModel(installer: ScreenSaverInstaller(bundled: nil, folder: nowhere, trash: { _ in }, endHosts: {}),
                                       lookFile: nowhere.appendingPathComponent("look.json"))
    }
}
