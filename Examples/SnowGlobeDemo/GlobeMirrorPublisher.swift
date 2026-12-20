// The app's end of the mirror (see GlobeMirror.swift): while a screen saver
// is watching, post what the globe shows.

import AppKit
import os

@MainActor
final class GlobeMirrorPublisher: NSObject {
    /// The one the app uses, on the system's distributed notifications.
    static let shared = GlobeMirrorPublisher()

    private let center: NotificationCenter
    private let post: (String) -> Void
    private let now: () -> TimeInterval
    private let timeout: TimeInterval
    private let leaveAppNap: () -> NSObjectProtocol
    private let allowAppNap: (NSObjectProtocol) -> Void
    private let log: (String) -> Void
    private var started = false
    /// What the globe shows now.
    private(set) var state = GlobeMirrorState.calm
    private var lastPublished: GlobeMirrorState?
    private var watchedUntil = -TimeInterval.infinity
    /// The app's exemption from App Nap, held while a screen saver watches
    /// (see `watched`).
    private var napExemption: NSObjectProtocol?
    private var watchTimer: Timer?
    /// For the log: when this watch began, and how many times the app has
    /// posted in it.
    private var watchBegan: TimeInterval = 0
    private var publishCount = 0

    /// True while a screen saver has posted `watching` within the timeout.
    var isWatched: Bool { now() < watchedUntil }

    /// Called with true when a screen saver starts watching and with false
    /// when the watch ends; not for each question within a watch.
    var onWatchChange: ((Bool) -> Void)?

    /// - Parameters:
    ///   - center: Where `watching` arrives.
    ///   - post: Posts the encoded state.
    ///   - now: Monotonic seconds.
    ///   - timeout: How long after the last `watching` the app goes on
    ///     posting.
    ///   - leaveAppNap, allowAppNap: Take and give back the exemption from
    ///     App Nap.
    ///   - log: One line when a screen saver starts watching and one when it
    ///     stops, so that a real session can be checked afterwards: what the
    ///     mirror carries, in numbers, and nothing else (SnowGlobeLog).
    init(center: NotificationCenter = DistributedNotificationCenter.default(),
         post: @escaping (String) -> Void = { text in
             // Immediately: the screen saver's helper is never the active app.
             DistributedNotificationCenter.default().postNotificationName(GlobeMirror.state, object: text, userInfo: nil,
                                                                          deliverImmediately: true)
         },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         timeout: TimeInterval = GlobeMirror.timeout,
         leaveAppNap: @escaping () -> NSObjectProtocol = {
             // Out of App Nap; the Mac and its display may still go to sleep.
             ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                   reason: "A screen saver is showing what the globe shows")
         },
         allowAppNap: @escaping (NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) },
         log: @escaping (String) -> Void = { SnowGlobeLog.mirror.notice("\($0, privacy: .public)") }) {
        self.center = center
        self.post = post
        self.now = now
        self.timeout = timeout
        self.leaveAppNap = leaveAppNap
        self.allowAppNap = allowAppNap
        self.log = log
    }

    deinit { center.removeObserver(self) }

    /// Start listening for a screen saver. Nothing is posted until one is
    /// watching.
    func start() {
        guard !started else { return }
        started = true
        GlobeMirror.listen(self, #selector(watched(_:)), for: GlobeMirror.watching, on: center)
        for name in GlobeMirror.sessionEndNotices {
            GlobeMirror.listen(self, #selector(sessionEnded(_:)), for: name, on: center)
        }
    }

    /// The globe shows this now. Posted only while a screen saver is
    /// watching, and only when it differs from what was last posted.
    func update(_ state: GlobeMirrorState) {
        self.state = state
        if isWatched && state != lastPublished { publish() }
    }

    /// A screen saver is watching. Answer every time (the answer is also how
    /// the screen saver knows that the app is there), and post every change
    /// until the timeout. While watched the app stays out of App Nap: with
    /// the screen saver over all its windows, macOS would slow its timers,
    /// and its reading of Claude would fall behind what is on the screen.
    ///
    /// Any program of this user can post `watching` and is answered alike.
    /// Answering only the system's screen saver helpers would make the app
    /// depend on recognizing them (see Privacy in the README).
    @objc private func watched(_ notification: Notification) {
        watchedUntil = now() + timeout
        if napExemption == nil {
            napExemption = leaveAppNap()
            watchBegan = now()
            publishCount = 0
            let particles = state.items.filter { $0.state == .pending }.count
            log("Snow Globe: a screen saver is watching; telling it what the globe shows "
                + "(now: effort \(Int((state.activity * 100).rounded())) percent, \(particles == 1 ? "1 particle" : "\(particles) particles"), snow \(state.isConnected ? "up" : "settled"))")
            onWatchChange?(true)
        }
        watchTimer?.invalidate()
        let timer = Timer(timeInterval: timeout + 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchExpired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
        publish()
    }

    /// The system says a screen saver session is over: the watch ends at
    /// once rather than at the timeout, so that the app's globe moves again
    /// as soon as the screen saver is dismissed. The second of the two
    /// notices finds no watch.
    @objc private func sessionEnded(_ notification: Notification) {
        watchExpired()
    }

    /// No `watching` within the timeout: the screen saver has gone. The
    /// timer calls this, and so does the end of a session; a screen saver
    /// that is still there posts again within two seconds, and the watch
    /// starts afresh.
    func watchExpired() {
        watchTimer?.invalidate()
        watchTimer = nil
        watchedUntil = -.infinity
        guard let napExemption else { return }
        allowAppNap(napExemption)
        self.napExemption = nil
        log("Snow Globe: the screen saver is no longer watching (told \(publishCount) times in \(Int((now() - watchBegan).rounded())) seconds)")
        onWatchChange?(false)
    }

    private func publish() {
        lastPublished = state
        publishCount += 1
        post(state.encoded)
    }
}
