// The screen saver's end of the mirror (see GlobeMirror.swift): its clouds
// show what the app's globe shows while the app answers, and the calm cloud
// when it does not. The screen saver makes up nothing of its own.

import AppKit
import os

@MainActor
final class GlobeFollower: NSObject {
    /// The one the screen saver uses, on the system's distributed notifications.
    static let shared = GlobeFollower()

    private let center: NotificationCenter
    private let post: () -> Void
    private let now: () -> TimeInterval
    private let log: (String) -> Void
    private var listening = false
    private var lastAnswer: (state: GlobeMirrorState, at: TimeInterval)?
    /// When `watching` was last posted.
    private var lastAsked = -TimeInterval.infinity
    /// When `watching` was first posted since the app's last answer.
    private var unansweredSince: TimeInterval?
    /// Whether the app answers, as last written to the log (nil: nothing yet).
    private var answering: Bool?
    /// Called when the app's answer changes what should be shown.
    var onChange: (() -> Void)?
    /// The stages call `keepWatching` from a once-a-second timer, and no
    /// timer is ever quite on time. Without some slack a call that came a
    /// hair early would put the post off by a whole second, about every
    /// other time, and the app would be asked every three seconds.
    static let slack: TimeInterval = 0.25

    /// - Parameters:
    ///   - center: Where the app's answers arrive.
    ///   - post: Posts `watching`.
    ///   - now: Monotonic seconds.
    ///   - log: One line when the app first answers and one when it has
    ///     stopped, so that a real session can be checked afterwards
    ///     (SnowGlobeLog).
    init(center: NotificationCenter = DistributedNotificationCenter.default(),
         post: @escaping () -> Void = {
             // No object (a sandboxed program may not send one), and
             // immediately: the app is not the active one while a screen
             // saver is up.
             DistributedNotificationCenter.default().postNotificationName(GlobeMirror.watching, object: nil, userInfo: nil,
                                                                          deliverImmediately: true)
         },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         log: @escaping (String) -> Void = { SnowGlobeLog.mirror.notice("\($0, privacy: .public)") }) {
        self.center = center
        self.post = post
        self.now = now
        self.log = log
    }

    deinit { center.removeObserver(self) }

    /// What the clouds should show now: the app's last answer if it is
    /// recent, otherwise the calm cloud.
    var shown: GlobeMirrorState {
        guard let lastAnswer, now() - lastAnswer.at < GlobeMirror.timeout else { return .calm }
        return lastAnswer.state.shownByScreenSaver
    }

    /// Called when a cloud is made, and about once a second by every stage
    /// whose cloud is on a screen: listen, and post `watching` every
    /// `watchInterval`. While no cloud is seen it is not called.
    func keepWatching() {
        if !listening {
            listening = true
            GlobeMirror.listen(self, #selector(answered(_:)), for: GlobeMirror.state, on: center)
        }
        let time = now()
        if answering != false, let unansweredSince, time - unansweredSince >= GlobeMirror.timeout {
            answering = false
            log("Snow Globe screen saver: no word from the Snow Globe app; showing the calm cloud")
        }
        guard time - lastAsked >= GlobeMirror.watchInterval - Self.slack else { return }
        lastAsked = time
        if unansweredSince == nil { unansweredSince = time }
        post()
    }

    /// The app posted what its globe shows. A message that is not the app's
    /// (any program can post under this name) is ignored.
    @objc private func answered(_ notification: Notification) {
        guard let state = GlobeMirrorState(encoded: notification.object as? String) else { return }
        let before = shown
        lastAnswer = (state, now())
        unansweredSince = nil
        if answering != true {
            answering = true
            log("Snow Globe screen saver: showing what the Snow Globe app's globe shows")
        }
        if shown != before { onChange?() }
    }
}
