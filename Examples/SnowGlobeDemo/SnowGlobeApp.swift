import Combine
import Sparkle
import SnowGlobe
import SwiftUI
import UserNotifications

@main
enum SnowGlobeApp {
    @MainActor static func main() {
        if LaunchOptions.current.has("--reset-settings") { resetSettingsAtLaunch() }
        // Before anything reads the settings.
        let isFirstLaunch = DemoSettings.beginFirstLaunch()
        let application = NSApplication.shared
        // As early as it can be set, before the app finishes launching: with
        // the menu bar alone the app is an accessory from the start.
        let icons = IconPlaceChoice()
        application.setActivationPolicy(icons.place.activationPolicy)
        let delegate = SnowGlobeWindowController(isFirstLaunch: isFirstLaunch, icons: icons)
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
/// The app's menu (AppMenu) opens on a right-click of the globe, and on the
/// Dock icon or under the snowflake in the menu bar, whichever of the two is
/// shown (IconPlace); one of them always is, so the app stays reachable when
/// the controls are closed and the globe is not floating.
@MainActor
final class SnowGlobeWindowController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var window: NSWindow?
    /// The welcome's window, once it has been opened.
    private var welcome: WelcomeWindow?
    /// The welcome's page, remembered while the welcome is open.
    private let welcomePager = WelcomePager()
    /// True until the globe is first on screen. The welcome opens then if a
    /// page is remembered: at a first launch, and after a quit while it was
    /// open.
    private var welcomeWaitsForTheGlobe = true
    /// Whether this start is a first launch (DemoSettings.beginFirstLaunch).
    private let isFirstLaunch: Bool
    private let model = DemoModel()
    /// The app's one desktop capture, for the controls and the floating
    /// globe, and its one Open at login, shared by the controls and the
    /// welcome.
    private let desktopGlass = DesktopGlassCapture()
    private let login = OpenAtLogin()
    /// Where the app's icon is, shared by the controls and the welcome.
    private let icons: IconPlaceChoice
    private var iconsSubscription: AnyCancellable?
    /// Keeps the app in front when its Dock icon goes.
    private let frontKeeper = FrontKeeper()
    /// The snowflake in the menu bar, while it is shown.
    private var statusItem: NSStatusItem?
    /// The globe's menu, floating or in the controls; built each time it opens.
    private let globeMenu = NSMenu()
    /// The Dock icon's menu; built each time the Dock asks for it.
    private let dockMenu = NSMenu()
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
    /// itself and the person has not yet seen, with the menu line, the badge,
    /// the dot and the notification that stand for it. Only a change of the sign
    /// redraws them.
    private var updateSession = UpdateSession() {
        didSet { if updateSession.sign != oldValue.sign { showUpdateSign() } }
    }

    init(isFirstLaunch: Bool, icons: IconPlaceChoice) {
        self.isFirstLaunch = isFirstLaunch
        self.icons = icons
        super.init()
        globeMenu.delegate = self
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
        // With the menu bar alone this menu is not shown, but its key
        // equivalents (Quit, Hide, Minimize, Close) still work in the app's
        // windows.
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowMenu
        showIcons(icons.place)
        iconsSubscription = icons.$place.removeDuplicates().dropFirst().sink { [weak self] place in
            self?.iconPlaceChanged(to: place)
        }
        // A floating globe starts on its own (at a first launch and at login
        // too), without the controls taking the front or the focus; it
        // reports when it is on screen. The controls appear when the globe
        // is not floating, or when asked.
        if tuningAtLaunch.floating {
            prepareWindow()   // builds the globe; the window stays off screen
        } else {
            showWindow()
            globeIsOnScreen()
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

    // MARK: The icons

    /// The one place that shows the app's icons and the sign of a waiting
    /// update on them: the snowflake, with its dot, where it is shown, and
    /// the Dock icon's badge where the Dock icon is (the activation policy
    /// shows the Dock icon itself).
    private func showIcons(_ place: IconPlace) {
        if place.showsMenuBarIcon {
            if statusItem == nil { makeStatusItem() }
            statusItem?.button?.image = place.menuBarImage(for: updateSession.sign)
        } else if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        NSApp.dockTile.badgeLabel = place.dockBadge(for: updateSession.sign)
    }

    /// The choice changed, in the controls or the welcome, where the person
    /// has just clicked. When the Dock icon comes or goes, the app is made
    /// active and the window that was key is brought to the front, which
    /// matters when the change came while another app was active. When the
    /// Dock icon goes, macOS may still take the front from the app a moment
    /// later; `frontKeeper` takes it back.
    private func iconPlaceChanged(to place: IconPlace) {
        let front = NSApp.keyWindow
        let policyChanges = NSApp.activationPolicy() != place.activationPolicy
        if policyChanges {
            frontKeeper.policyWillChange(to: place.activationPolicy, keyWindow: front)
            NSApp.setActivationPolicy(place.activationPolicy)
        }
        showIcons(place)
        guard policyChanges else { return }
        NSApp.activate(ignoringOtherApps: true)
        front?.makeKeyAndOrderFront(nil)
    }

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    // MARK: The menus

    /// The globe's and the snowflake's menu, rebuilt each time it opens, so
    /// the checkmark follows the source and the updates are offered while
    /// they wait: the app's, and the screen saver's while it is of another
    /// build.
    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu, includingQuit: true)
    }

    /// The same lines on the Dock icon, which the Dock asks for each time it
    /// opens its menu; macOS adds Quit there itself.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        fill(dockMenu, includingQuit: false)
        return dockMenu
    }

    /// `menu` with the app's menu's lines as they are now.
    private func fill(_ menu: NSMenu, includingQuit: Bool) {
        screenSaver.refresh()
        let lines = AppMenu(waitingUpdate: updateSession.sign.menuTitle, takesUpdates: updater != nil, source: model.source,
                            summary: model.monitor?.state.summary,
                            screenSaverIsOfAnotherBuild: screenSaver.status == .otherBuild)
            .lines(includingQuit: includingQuit)
        menu.removeAllItems()
        for line in lines { menu.addItem(item(for: line)) }
    }

    private func item(for line: AppMenu.Line) -> NSMenuItem {
        let title = line.title ?? ""
        func make(_ action: Selector?, target: AnyObject? = nil, keyEquivalent: String = "") -> NSMenuItem {
            let made = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
            made.target = target
            return made
        }
        switch line {
        case .update, .checkForUpdates:
            // Brings Sparkle's window to the front, with the waiting update or
            // the answer to the check. The updater enables the line only while
            // it can check.
            return make(#selector(SPUStandardUpdaterController.checkForUpdates(_:)), target: updater)
        case .showControls:
            return make(#selector(showControls), target: self)
        case .welcome:
            return make(#selector(showWelcome), target: self)
        case .sourcesHeading:
            let heading = make(nil)
            heading.isEnabled = false
            return heading
        case .source(let source, let isChosen):
            let entry = make(#selector(chooseSource(_:)), target: self)
            entry.representedObject = source.rawValue
            entry.state = isChosen ? .on : .off
            entry.indentationLevel = 1
            return entry
        case .summary:
            let summary = make(nil)
            summary.isEnabled = false
            summary.indentationLevel = 1
            return summary
        case .updateScreenSaver:
            return make(#selector(askToUpdateScreenSaver), target: self)
        case .resetSettings:
            return make(#selector(resetSettings), target: self)
        case .quit:
            return make(#selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        case .separator:
            return .separator()
        }
    }

    /// "Check for Updates…" for the app's own menu, or nil when this copy
    /// has no updater.
    private func checkForUpdatesItem() -> NSMenuItem? {
        updater == nil ? nil : item(for: .checkForUpdates)
    }

    /// The badge, the dot and the notification follow the update that
    /// waits; the menus' line is built when a menu opens.
    private func showUpdateSign() {
        showIcons(icons.place)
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
            center.requestAuthorization(options: [.alert, .badge]) { allowed, _ in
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
        alert.informativeText = "The tuning, the floating globe's place and size, where Snow Globe's icon is shown, the activity source and Differentiate without color are forgotten,\(updates) and Snow Globe restarts as it does the first time: the globe floats and follows Claude, with the welcome beside it and the icon in the Dock. Open at login is not changed. An installed screen saver stays installed and returns to its default look."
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
            let content = NSHostingController(rootView: ContentView(
                model: model, tuning: tuningAtLaunch, desktopGlass: desktopGlass, login: login, icons: icons,
                screenSaver: screenSaver, globeMenu: globeMenu,
                globeFloated: { [weak self] in self?.globeIsOnScreen() },
                firstGlobeCenter: { [weak self] in self?.firstGlobeCenter(side: $0) }))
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

    /// Where a floating globe of `side` first stands if it has no place
    /// remembered: at a first launch that starts with the globe floating, so
    /// that the welcome opened beside it stands in the middle of the main
    /// screen, the globe to its right. Nil at any other start, or without a
    /// main screen.
    private func firstGlobeCenter(side: CGFloat) -> NSPoint? {
        guard isFirstLaunch && tuningAtLaunch.floating, let screen = NSScreen.main else { return nil }
        return Welcome.firstGlobeCenter(side: side, in: screen.visibleFrame)
    }

    /// The globe is on screen, floating or in the controls. The first time,
    /// the welcome opens at the page remembered, if one is.
    private func globeIsOnScreen() {
        guard welcomeWaitsForTheGlobe else { return }
        welcomeWaitsForTheGlobe = false
        if let page = WelcomePager.rememberedPage() { openWelcome(at: page) }
    }

    /// Welcome to Snow Globe in the menu: the welcome at its first page, or
    /// the open welcome brought to the front as it is.
    @objc private func showWelcome() {
        if let welcome, welcome.isVisible {
            welcome.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            openWelcome(at: 1)
        }
    }

    /// Open the welcome at `page` beside the floating globe, in front, with
    /// the app active.
    private func openWelcome(at page: Int) {
        let window = welcome ?? makeWelcome()
        welcomePager.open(at: page)
        // Its screen saver's row says what is installed now: the folder can
        // change behind the app's back.
        screenSaver.refresh()
        window.appearance = NSApp.controlsWindow?.appearance
        let globe = NSApp.floatingGlobeWindow.flatMap { panel in
            panel.isVisible ? panel.screen.map { (frame: panel.frame, visibleFrame: $0.visibleFrame) } : nil
        }
        let size = NSSize(width: Welcome.width, height: welcomeHeight() + titleBarHeight(of: window))
        window.setFrame(Welcome.frame(size: size, beside: globe, mainVisibleFrame: NSScreen.main?.visibleFrame ?? .zero),
                        display: false)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The pages, as the welcome's window shows them.
    private func welcomePages(done: @escaping () -> Void) -> WelcomePages {
        WelcomePages(model: model, pager: welcomePager, login: login, icons: icons, screenSaver: screenSaver, done: done)
    }

    /// The pages' height, for the welcome window's first size. The window
    /// must have its size before it is placed and shown, and the pages in it
    /// are laid out only once the window is on screen; so pages of the same
    /// content are measured here, in no window. After that the window
    /// follows the pages themselves (welcomeHeightChanged).
    private func welcomeHeight() -> CGFloat {
        NSHostingView(rootView: welcomePages(done: {})).fittingSize.height
    }

    /// The welcome's window: as wide as the pages, as tall as they are, its
    /// title bar like the controls' with the close button alone.
    private func makeWelcome() -> WelcomeWindow {
        let window = WelcomeWindow(contentRect: NSRect(x: 0, y: 0, width: Welcome.width, height: 400),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: true)
        let pages = welcomePages(done: { [weak window] in window?.performClose(nil) })
        let content = NSHostingController(rootView: WelcomeWindowContent(pages: pages) { [weak self] height in
            self?.welcomeHeightChanged(height)
        })
        // The window follows the pages' height by hand (welcomeHeightChanged).
        content.sizingOptions = []
        window.contentViewController = content
        window.title = "Welcome to Snow Globe"
        window.identifier = .welcomeWindow
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        // Under the transparent title bar, the pages' own background.
        window.backgroundColor = NSColor(name: nil) { appearance in
            NSColor(Palette(dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua).background)
        }
        window.isReleasedWhenClosed = false
        window.closedByPerson = { [weak self] in self?.welcomeClosedByPerson() }
        welcome = window
        return window
    }

    /// Done, the close button, Escape or Close: the welcome is not opened
    /// again at the next start.
    private func welcomeClosedByPerson() {
        welcomePager.closedByPerson()
    }

    /// The pages' height changed (the line under Open at login, a longer
    /// line): the window follows, its top edge kept, no taller than its
    /// screen shows.
    private func welcomeHeightChanged(_ height: CGFloat) {
        guard let window = welcome, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let frame = Welcome.frame(window.frame, resizedTo: height + titleBarHeight(of: window), in: visible)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    private func titleBarHeight(of window: NSWindow) -> CGFloat { window.frame.height - window.contentLayoutRect.height }

    /// A click on the Dock icon, or on the notification, which macOS follows
    /// with a reopen. Opening the app again from the Finder does the same,
    /// with a Dock icon or without. While Sparkle has an update open, its
    /// window comes to the front as the menu's line brings it, and the
    /// controls stay as they are: the answer false keeps AppKit from bringing
    /// back the controls if they are minimized.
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
    // app's menu, on the globe, the Dock icon or the snowflake, brings the
    // controls back or quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

// Sparkle keeps a regular app's scheduled update back until the app is
// active, and shows an accessory's behind other apps' windows until the app
// is; these calls tell the app when such an update waits and when it no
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
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge]) { _, _ in }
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
