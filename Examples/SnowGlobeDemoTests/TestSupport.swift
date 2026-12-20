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
