import AppKit
import ServiceManagement

/// The app as a login item: what the system says of it, and the requests
/// that change it. `mainApp` is Snow Globe itself.
struct LoginItem {
    var status: () -> SMAppService.Status
    var register: () throws -> Void
    var unregister: () throws -> Void
    /// Opens System Settings at Login Items.
    var openSettings: () -> Void

    static let mainApp = LoginItem(status: { SMAppService.mainApp.status },
                                   register: { try SMAppService.mainApp.register() },
                                   unregister: { try SMAppService.mainApp.unregister() },
                                   openSettings: { SMAppService.openSystemSettingsLoginItems() })
}

/// Open at login, as the system has it. The app has one, which the controls
/// and the welcome share.
@MainActor
final class OpenAtLogin: ObservableObject {
    @Published private(set) var status: SMAppService.Status
    /// What went wrong the last time the switch was used.
    @Published private(set) var error: String?
    private let item: LoginItem
    private let notificationCenter: NotificationCenter
    // Written once in init; deinit reads it once nothing else holds the object.
    private nonisolated(unsafe) var observer: NSObjectProtocol?

    /// The line shown while the system waits for the person's approval.
    static let waitingLine = "Open at login is waiting for your approval in System Settings › General › Login Items."

    /// A change made in System Settings while the app runs shows when the
    /// app becomes active again.
    init(item: LoginItem = .mainApp, notificationCenter: NotificationCenter = .default) {
        self.item = item
        self.notificationCenter = notificationCenter
        status = item.status()
        observer = notificationCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    deinit {
        if let observer { notificationCenter.removeObserver(observer) }
    }

    /// The switch is on while the login item is registered, approved or not;
    /// a pending approval shows a line pointing to where to approve it.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    /// Register or unregister, then show what the system answered. Runs only
    /// from a switch.
    func set(_ enabled: Bool) {
        do {
            if enabled { try item.register() } else { try item.unregister() }
            self.error = nil
        } catch {
            self.error = "Could not change Open at login: \(error.localizedDescription)"
        }
        refresh()
    }

    /// Ask the system again; a changed answer updates the views.
    func refresh() {
        let current = item.status()
        if current != status { status = current }
    }

    /// Open Login Items.
    func openLoginItems() { item.openSettings() }
}
