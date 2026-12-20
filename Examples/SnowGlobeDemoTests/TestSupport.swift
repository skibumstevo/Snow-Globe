import Foundation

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
