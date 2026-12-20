import Sparkle
import SwiftUI
import UserNotifications

@main
enum SnowGlobeApp {
    @MainActor static func main() {
        if LaunchOptions.current.has("--reset-settings") { resetSettingsAtLaunch() }
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let delegate = SnowGlobeWindowController()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    /// `--reset-settings`: forget everything remembered before anything reads
    /// it. A copy that is quitting for the reset (Reset Settings in the menu)
    /// is given up to five seconds to finish first.
    @MainActor private static func resetSettingsAtLaunch() {
        if let id = Bundle.main.bundleIdentifier {
            let me = ProcessInfo.processInfo.processIdentifier
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline, NSRunningApplication.runningApplications(withBundleIdentifier: id)
                    .contains(where: { $0.processIdentifier != me && !$0.isTerminated }) {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        DemoSettings.reset(screenSaverFile: ScreenSaverSettings.fileURL())
        FileHandle.standardError.write(Data("Snow Globe: settings reset to defaults\n".utf8))
    }
}

/// Own the controls window explicitly; the globe can move into a separate panel.
/// A menu-bar item keeps the app reachable when the controls are closed.
@MainActor
final class SnowGlobeWindowController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var window: NSWindow?
    private let model = DemoModel()
    private var statusItem: NSStatusItem?
    /// The remembered tuning with the launch options over it, worked out once.
    private lazy var tuningAtLaunch = DemoTuning.atLaunch(saved: DemoTuning.load(), options: LaunchOptions.current,
                                                          largestGlobeSize: GlobeSurface.largestPanelSizeOnAnyScreen())
    /// The screen saver as the controls, the menu and the question at start
    /// all see it.
    private lazy var screenSaver = ScreenSaverControlModel(look: tuningAtLaunch.screenSaver)
    /// Looks for updates of the app; nil in a copy that does not take them
    /// (see UpdateSettings).
    private var updater: SPUStandardUpdaterController?
    /// Whether Sparkle has an update open, and the update that it found by
    /// itself and has not shown yet, with the menu line, the dot and the
    /// notification that stand for it. Only a change of the sign redraws
    /// them.
    private var updateSession = UpdateSession() {
        didSet { if updateSession.sign != oldValue.sign { showUpdateSign() } }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchOptions.current.report()
        // Sparkle keeps its own schedule: it asks at the second start whether
        // to check automatically and checks only as the answer allows.
        if UpdateSettings.takesUpdates(info: Bundle.main.infoDictionary) {
            updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
            // Set while the app finishes launching, so that a click on the
            // notification that started the app reaches it.
            UNUserNotificationCenter.current().delegate = self
        }
        let menu = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu()
        applicationMenu.addItem(withTitle: "About Snow Globe", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        if let checkForUpdates = checkForUpdatesItem() { applicationMenu.addItem(checkForUpdates) }
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "Hide Snow Globe", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(withTitle: "Quit Snow Globe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        applicationItem.submenu = applicationMenu
        menu.addItem(applicationItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowMenu
        makeStatusItem()
        // A floating globe starts on its own (at login too), without the
        // controls taking the front or the focus. The controls appear on the
        // first launch, when the globe is not floating, or when asked.
        if tuningAtLaunch.floating && DemoTuning.exists() {
            prepareWindow()   // builds the globe; the window stays off screen
        } else {
            showWindow()
        }
        // Once the start is done, so that it is never held up by the alert.
        DispatchQueue.main.async { self.askToUpdateScreenSaverAtStart() }
    }

    /// Ask whether to update the screen saver if it is of another build and
    /// "Later" was not answered for this build of the app.
    private func askToUpdateScreenSaverAtStart() {
        screenSaver.refresh()
        let laterFor = UserDefaults.standard.string(forKey: ScreenSaverUpdateQuestion.laterKey)
        guard ScreenSaverUpdateQuestion.asksAtStart(status: screenSaver.status, build: ScreenSaverUpdateQuestion.thisBuild,
                                                    laterAnsweredFor: laterFor) else { return }
        askToUpdateScreenSaver()
    }

    /// The installed screen saver is of another build: update it now, or
    /// "Later", remembered for this build of the app.
    @objc private func askToUpdateScreenSaver() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Update the screen saver to match?"
        alert.informativeText = "The Snow Globe screen saver installed on this Mac comes from another build of the app. The two work together and should match; until they do, the screen saver may show only its calm cloud."
        alert.addButton(withTitle: "Update Screen Saver")
        alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else {
            UserDefaults.standard.set(ScreenSaverUpdateQuestion.thisBuild, forKey: ScreenSaverUpdateQuestion.laterKey)
            return
        }
        screenSaver.install(look: screenSaver.look)
        // The controls may not be on screen to show what went wrong.
        if let problem = screenSaver.problem {
            let failure = NSAlert()
            failure.messageText = problem
            failure.runModal()
        }
    }

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = updateSession.sign.statusImage
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    /// Rebuilt each time it opens, so the checkmark follows the source and
    /// the updates are offered while they wait: the app's, and the screen
    /// saver's while it is of another build.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let title = updateSession.sign.menuTitle, let updater {
            // Brings Sparkle's window with the waiting update to the front.
            let update = menu.addItem(withTitle: title, action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                      keyEquivalent: "")
            update.target = updater
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Show Controls", action: #selector(showControls), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let heading = menu.addItem(withTitle: "Activity Source", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        for source in ActivitySource.allCases {
            let entry = menu.addItem(withTitle: source.title, action: #selector(chooseSource(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = source.rawValue
            entry.state = model.source == source ? .on : .off
            entry.indentationLevel = 1
        }
        if let monitor = model.monitor {
            let summary = menu.addItem(withTitle: monitor.state.summary, action: nil, keyEquivalent: "")
            summary.isEnabled = false
            summary.indentationLevel = 1
        }
        menu.addItem(.separator())
        screenSaver.refresh()
        if screenSaver.status == .otherBuild {
            menu.addItem(withTitle: "Update Screen Saver…", action: #selector(askToUpdateScreenSaver),
                         keyEquivalent: "").target = self
        }
        if let checkForUpdates = checkForUpdatesItem() { menu.addItem(checkForUpdates) }
        menu.addItem(withTitle: "Reset Settings…", action: #selector(resetSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Snow Globe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    /// "Check for Updates…" for either menu, or nil when this copy has no
    /// updater. The updater enables the line only while it can check.
    private func checkForUpdatesItem() -> NSMenuItem? {
        guard let updater else { return nil }
        let item = NSMenuItem(title: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                              keyEquivalent: "")
        item.target = updater
        return item
    }

    /// The menu line, the dot and the notification follow the update that
    /// waits.
    private func showUpdateSign() {
        statusItem?.button?.image = updateSession.sign.statusImage
        removeUpdateNotification()
        if updateSession.sign.isWaiting { postUpdateNotification(for: updateSession.sign) }
    }

    /// Takes the notification away, shown or still to be shown.
    private func removeUpdateNotification() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [UpdateSign.notificationIdentifier])
        center.removePendingNotificationRequests(withIdentifiers: [UpdateSign.notificationIdentifier])
    }

    /// One banner for an update that waits, if macOS allows Snow Globe's
    /// notifications. When Sparkle shows its window at once, the window
    /// becomes key and Sparkle reports the update seen before the call that
    /// reported it found has returned, so nothing is posted before the main
    /// queue's next turn. Asking macOS and posting are asynchronous: the
    /// update is checked to wait still before the post, and the notification
    /// is taken away again if the update stopped waiting while it was posted.
    private func postUpdateNotification(for sign: UpdateSign) {
        guard let body = sign.notificationBody else { return }
        DispatchQueue.main.async {
            guard self.updateSession.sign == sign else { return }
            let center = UNUserNotificationCenter.current()
            center.requestAuthorization(options: [.alert]) { allowed, _ in
                guard allowed else { return }
                DispatchQueue.main.async {
                    guard self.updateSession.sign == sign else { return }
                    let content = UNMutableNotificationContent()
                    content.title = UpdateSign.notificationTitle
                    content.body = body
                    let request = UNNotificationRequest(identifier: UpdateSign.notificationIdentifier, content: content, trigger: nil)
                    center.add(request) { _ in
                        DispatchQueue.main.async {
                            if self.updateSession.sign != sign { self.removeUpdateNotification() }
                        }
                    }
                }
            }
        }
    }

    @objc private func showControls() { showWindow() }

    /// Back to the defaults if remembered settings ever make the app hard to
    /// use: confirm, then restart with `--reset-settings`.
    @objc private func resetSettings() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Reset Snow Globe's settings?"
        // Sparkle keeps its answer about automatic checks among the settings
        // that the reset removes.
        let updates = updater == nil ? "" : " whether to check for updates automatically is asked again,"
        alert.informativeText = "The tuning, the floating globe's place and size, the activity source and Differentiate without color return to their defaults,\(updates) and Snow Globe restarts. Open at login is not changed. An installed screen saver stays installed and returns to its default look."
        alert.addButton(withTitle: "Reset and Restart")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        DemoSettings.isResetting = true
        DemoSettings.reset(screenSaverFile: ScreenSaverSettings.fileURL())
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--reset-settings"]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if let error {
                    DemoSettings.isResetting = false
                    let failure = NSAlert()
                    failure.messageText = "Settings were reset, but Snow Globe could not restart."
                    failure.informativeText = "\(error.localizedDescription) Quit and open it again."
                    failure.runModal()
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    @objc private func chooseSource(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let source = ActivitySource(rawValue: raw) { model.source = source }
    }

    private func showWindow() {
        prepareWindow()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Create the controls window (and with it the globe) without showing it.
    private func prepareWindow() {
        if window == nil {
            let content = NSHostingController(rootView: ContentView(model: model, tuning: tuningAtLaunch, screenSaver: screenSaver))
            // Window sizes are managed explicitly when the globe detaches.
            // Avoid an asynchronous SwiftUI size proposal overriding restoration.
            content.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: content)
            window.title = "Snow Globe"
            window.identifier = .controlsWindow
            window.delegate = self
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.contentMinSize = NSSize(width: 540, height: GlobeSurface.controlsWindowMinimumHeight)
            let wanted = NSSize(width: 1000, height: 968)
            window.setContentSize(GlobeSurface.openingContentSize(
                wanted, visibleHeight: NSScreen.main?.visibleFrame.height ?? wanted.height,
                titleBarHeight: window.frame.height - window.contentLayoutRect.height))
            window.appearance = NSAppearance(named: tuningAtLaunch.dark ? .darkAqua : .aqua)
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
    }

    /// A click on the Dock icon, or on the notification, which macOS follows
    /// with a reopen. While Sparkle has an update open, its window comes to the
    /// front as the menu's line brings it, and the controls stay as they are:
    /// the answer false keeps AppKit from bringing back the controls if they
    /// are minimized.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        switch updateSession.reopenAnswer {
        case .bringUpdateForward:
            updater?.checkForUpdates(nil)
            return false
        case .showControls:
            showWindow()
            return true
        }
    }

    // Closing the controls keeps the app (and a floating globe) running; the
    // menu-bar item brings the controls back or quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

// Sparkle keeps a regular app's scheduled update back until the app is
// active; these calls tell the app when such an update waits and when it no
// longer does, and, for any update, while Sparkle has it open. Sparkle makes
// them on the main thread.
extension SnowGlobeWindowController: SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        updateSession.updateFound(displayVersion: update.displayVersionString, userInitiated: state.userInitiated)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        updateSession.updateSeen()
    }

    func standardUserDriverWillFinishUpdateSession() {
        updateSession.sessionFinished()
    }

    /// Sparkle schedules checks only while automatic checks are on, so macOS
    /// asks whether Snow Globe may send notifications only after the person
    /// chose Check Automatically. Asking again shows nothing.
    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }
}

extension SnowGlobeWindowController: UNUserNotificationCenterDelegate {
    /// The banner shows while Snow Globe is the active app too, since Sparkle
    /// keeps an update back then as well until the app next becomes active.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.identifier == UpdateSign.notificationIdentifier ? [.banner, .list] : [])
    }

    /// A click on the banner brings Sparkle's window with the update to the
    /// front; after the app was quit, it checks as Check for Updates… does.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.notification.request.identifier == UpdateSign.notificationIdentifier,
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            Task { @MainActor in self.updater?.checkForUpdates(nil) }
        }
        completionHandler()
    }
}
