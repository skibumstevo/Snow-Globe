// The part of the screen saver that decides when a cloud exists. It needs
// nothing from the ScreenSaver framework, so the tests can use it without
// loading that framework; SnowGlobeScreenSaverView only passes the system's
// calls on.
//
// The system keeps the screen saver's process, and every view it made, for
// as long as the user is logged in; it starts views again for later
// sessions and may add new ones each time. So a stage holds nothing heavy of
// its own. Its cloud (the library's globe in the cloud presentation, with a
// renderer of about 140 MB behind it) exists only while the system wants the
// stage drawn and the stage sits in a window with some size, and only one
// stage per screen has one. A cloud draws for as long as its stage has it.
// Whether its frames are confirmed on a screen decides only which stage has
// it, where there is more than one to choose from.
//
// What a cloud shows is what the app's globe shows (GlobeFollower).

import AppKit
import os
import SnowGlobe

final class CloudStage: NSView {
    // MARK: What tests replace

    /// Reads the look the app saved (so that no test opens the real file).
    static var readSettings: () -> ScreenSaverSettings = { ScreenSaverSettings.read() }
    /// How many clouds may exist at once in this process: one per screen.
    static var cloudLimit: () -> Int = { max(1, NSScreen.screens.count) }
    /// Which screen a window is on, if the system says. In the system's
    /// helper a window may not know (it is not an ordinary window): such
    /// stages are then limited by number alone.
    static var displayOf: (NSWindow) -> CGDirectDisplayID? = { window in
        (window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
    /// The clock for the timings below.
    static var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Where the system's notices that a session is over arrive. They come
    /// when stopAnimation does not, or comes late.
    static var notices: NotificationCenter = DistributedNotificationCenter.default()
    /// What the clouds show: the app's globe, as the app tells it.
    static var follower = GlobeFollower.shared
    /// Whether the displays sleep. (The cloud stops drawing by itself then;
    /// the stage only needs to know that nobody is looking.)
    static var displaysAsleep: () -> Bool = { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    /// Where a stage writes what its cloud's check saw, so that a real
    /// session can be read afterwards (SnowGlobeLog).
    static var log: (String) -> Void = { SnowGlobeLog.screenSaver.notice("\($0, privacy: .public)") }
    /// How many of a cloud's unseen spells are written to the log (going
    /// unseen, being passed over, being seen again). Later ones are only
    /// counted, for the line at the session's end: where confirmations come
    /// and go, a long session would otherwise write lines every few seconds
    /// for hours.
    static let unseenSpellsLogged = 3

    // MARK: Timings

    /// The system ends a session with a volley of signals: its willstop
    /// notice, its didstop notice and, on macOS 27, stopAnimation about 0.4
    /// seconds later. Signals this soon after one that was acted on belong
    /// to the same ended session.
    static let endVolley: TimeInterval = 1
    /// How long a cloud is kept, frozen on its last frame, after its session
    /// ended. Freed at once, the screen saver would go black an instant
    /// before the system has taken it off the screen; and a screen saver
    /// that comes straight back finds its cloud still there. Zero frees at
    /// once.
    static var endLinger: TimeInterval = 2
    /// How long a cloud may find its frames unseen before another stage on
    /// that screen is tried first. (The cloud itself needs two seconds to
    /// decide that it is unseen: SnowGlobeVisibility.presentation.) A stage
    /// that has no other to give way to keeps its cloud, and it draws on.
    static let passOverAfter: TimeInterval = 3

    // MARK: All stages

    /// Every stage alive in this process, and how many were ever made (a
    /// stage's `serial` says how recent it is).
    private static let stages = NSHashTable<CloudStage>.weakObjects()
    private static var made = 0
    private static var buildScheduled = false

    // MARK: One stage

    let serial: Int
    /// Whether the system wants this stage drawn: true from its start until
    /// the session ends. The screen saver view sets it through the signals
    /// below.
    var isWanted = false { didSet { if isWanted != oldValue { Self.reconcile() } } }
    /// The system's "preview" flag for the view this stage is in.
    var previewFlag = false
    /// The cloud, while this stage has one.
    private(set) var cloud: SnowGlobeNSView?
    /// True once this stage's cloud went unseen for `passOverAfter`: other
    /// stages are then tried before it, until it is started again or shown.
    private(set) var isPassedOver = false
    private var unseenSince: TimeInterval?
    /// For the log: when the cloud was made, and how often it went unseen.
    private var cloudMadeAt: TimeInterval = 0
    private var timesUnseen = 0
    private var lastEnd = -TimeInterval.infinity
    private var ticker: Timer?
    private var lingerTimer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    override init(frame: NSRect) {
        Self.made += 1
        serial = Self.made
        super.init(frame: frame)
        Self.stages.add(self)
        // The dependable sign that a session is over. Any program of this
        // user can post these names too (see Privacy in the README).
        let notices = Self.notices
        for name in GlobeMirror.sessionEndNotices {
            observers.append((notices, notices.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sessionEndNoticed() }
            }))
        }
        // A window that moves to another screen changes who may draw.
        let center = NotificationCenter.default
        observers.append((center, center.addObserver(forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main) { [weak self] notice in
            MainActor.assumeIsolated {
                guard let self, let window = notice.object as? NSWindow, window === self.window else { return }
                Self.reconcile()
            }
        }))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("CloudStage is made in code") }

    deinit {
        ticker?.invalidate()
        lingerTimer?.invalidate()
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    override var isOpaque: Bool { true }

    /// Black wherever, and whenever, there is no cloud.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        dirtyRect.fill()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Self.reconcile()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        Self.reconcile()   // some systems make the view with no size and size it later
    }

    /// True for the small preview pane of macOS 14 and 15, which runs in a
    /// process of its own. The system's flag alone is unreliable, so the size
    /// must agree: that pane is 296 by 184. (On macOS 26 and 27 the preview
    /// in System Settings is a full-size view, and is treated as a session.)
    static func isPreview(flag: Bool, size: CGSize) -> Bool {
        flag && size.width > 0 && size.height > 0 && size.width <= 640 && size.height <= 480
    }

    // MARK: The system's signals

    /// The system started the view (startAnimation). A new session: the
    /// stage is tried afresh, whatever became of its cloud last time.
    func sessionStarted() {
        isPassedOver = false
        isWanted = true
        Self.reconcile()
    }

    /// The system says the session is over: stopAnimation, or its willstop
    /// or didstop notice. The first of a volley ends the session and the
    /// rest is ignored: a screen saver dismissed and straight back is
    /// started again while the old session's last signals still arrive, and
    /// acting on those would black out the new session. Should one be the
    /// new session's own after all, the system ends its helper soon after a
    /// session, and sleeping displays stop the cloud.
    func sessionEnded() {
        let now = Self.clock()
        if now - lastEnd < Self.endVolley { return }
        lastEnd = now
        isWanted = false
    }

    /// One of the system's notices arrived. Every stage in every helper
    /// process hears it, whichever session it was about. The small preview
    /// pane of older systems goes on previewing; everything else stops until
    /// it is started again.
    private func sessionEndNoticed() {
        guard !Self.isPreview(flag: previewFlag, size: bounds.size) else { return }
        sessionEnded()
    }

    // MARK: Which stages have a cloud

    /// A stage may have a cloud while the system wants it drawn and it sits
    /// in a window with some size. (The system may start a view that has no
    /// window, or no size yet.)
    private var canShowCloud: Bool { isWanted && window != nil && bounds.width > 0 && bounds.height > 0 }

    /// The stages that should have a cloud now: of those that may, the most
    /// recently made first (where the system adds a view per screen for each
    /// session and starts the old ones again too, the new one is the one on
    /// screen), but any whose cloud was found unseen last (a view can be
    /// started in a window that is never shown); one per screen where the
    /// screen is known, and no more than there are screens.
    private static func chosen(among all: [CloudStage]) -> [CloudStage] {
        let candidates = all.filter(\.canShowCloud).sorted { $0.serial > $1.serial }
        let ordered = candidates.filter { !$0.isPassedOver } + candidates.filter(\.isPassedOver)
        let limit = max(1, cloudLimit())
        var displays = Set<CGDirectDisplayID>()
        var result: [CloudStage] = []
        for stage in ordered where result.count < limit {
            if let window = stage.window, let display = displayOf(window) {
                guard displays.insert(display).inserted else { continue }
            }
            result.append(stage)
        }
        return result
    }

    /// Bring every stage in line with `chosen`. Clouds are taken away at
    /// once. They are made at the end of the current turn of the run loop,
    /// so that a session start that reaches several stages one call at a
    /// time builds one renderer and not one per call. `buildingNow` makes
    /// them at once (that later turn, and the tests).
    static func reconcile(buildingNow: Bool = false) {
        let all = stages.allObjects
        let chosen = Set(chosen(among: all).map(ObjectIdentifier.init))
        for stage in all where !chosen.contains(ObjectIdentifier(stage)) { stage.giveUpCloud() }
        var waiting = false
        for stage in all where chosen.contains(ObjectIdentifier(stage)) {
            if stage.cloud != nil {
                stage.resumeCloud()
            } else if buildingNow {
                stage.makeCloud()
            } else {
                waiting = true
            }
        }
        if waiting && !buildScheduled {
            buildScheduled = true
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    buildScheduled = false
                    reconcile(buildingNow: true)
                }
            }
        }
    }

    private func makeCloud() {
        guard cloud == nil else { return }
        // The look is read for every new cloud, so a change made in the app
        // shows at the next session although this process lives on.
        let settings = Self.readSettings()
        // Ask the app at once what its globe shows. The answer comes within
        // the cloud's first frames; until then, and if the app is not
        // running, this is the calm cloud.
        let follower = Self.follower
        follower.onChange = { CloudStage.appPostedSomethingNew() }
        follower.keepWatching()
        let shown = follower.shown
        let cloud = SnowGlobeNSView(frame: bounds, activity: shown.activity,
                                    configuration: shown.configuration(basedOn: settings.configuration),
                                    visibility: settings.checksPresentation ? .presentation : .unchecked)
        cloud.contextItems = shown.items
        cloud.flurries = shown.flurries
        cloud.accent = shown.accent
        cloud.autoresizingMask = [.width, .height]
        cloud.onError = { error in NSLog("Snow Globe screen saver: Metal could not start: %@", error.localizedDescription) }
        cloud.onUnseenChange = { [weak self] unseen in self?.cloudIsUnseen(unseen) }
        addSubview(cloud)
        self.cloud = cloud
        unseenSince = nil
        cloudMadeAt = Self.clock()
        timesUnseen = 0
        startTicker()
    }

    /// Chosen, and it has its cloud: undo a freeze (the session that had
    /// just ended is on again).
    private func resumeCloud() {
        lingerTimer?.invalidate()
        lingerTimer = nil
        guard let cloud else { return }
        if cloud.isPaused { cloud.isPaused = false }
        startTicker()
    }

    /// Not chosen. A stage whose session ended keeps its cloud for a moment,
    /// frozen (see `endLinger`). One that lost its place to another stage,
    /// or its window, or its size, frees it on the spot.
    private func giveUpCloud() {
        guard let cloud else { return }
        if !isWanted && !cloud.isPaused { logSessionEnd(of: cloud) }
        guard !isWanted, window != nil, Self.endLinger > 0 else { return freeCloud() }
        cloud.isPaused = true
        stopTicker()
        guard lingerTimer == nil else { return }
        // (A stage that is wanted again before this fires either resumes
        // its cloud or frees it, and both cancel the countdown.)
        let timer = Timer(timeInterval: Self.endLinger, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.freeCloud() }
        }
        RunLoop.main.add(timer, forMode: .common)
        lingerTimer = timer
    }

    /// Stop drawing and free the cloud and its renderer, now.
    private func freeCloud() {
        lingerTimer?.invalidate()
        lingerTimer = nil
        stopTicker()
        guard let cloud else { return }
        cloud.onUnseenChange = nil
        cloud.invalidate()
        cloud.removeFromSuperview()
        self.cloud = nil
        unseenSince = nil
    }

    // MARK: While a cloud draws

    /// Once a second: often enough to keep the app answering (it is asked
    /// every two seconds) and to notice a cloud that is not shown; the app's
    /// changes arrive by themselves. Common modes, so it also runs while the
    /// host tracks a menu or a drag.
    private func startTicker() {
        guard ticker == nil else { return }
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    /// Once a second while the stage has a running cloud: ask the app, show
    /// its last answer (which is also how an app that has gone silent is
    /// noticed: the calm cloud), and see whether the cloud has gone unseen
    /// for long enough to let another stage try.
    func tick() {
        guard cloud != nil else { return }
        // Asked whether or not the cloud's frames are confirmed on a screen
        // (that check can be wrong, and the cloud draws either way), but not
        // while the displays sleep: the app is kept from napping for as long
        // as it is asked.
        if !Self.displaysAsleep() { Self.follower.keepWatching() }
        showWhatTheAppShows()
        if let unseenSince, !isPassedOver, Self.clock() - unseenSince >= Self.passOverAfter {
            isPassedOver = true
            Self.reconcile()
            if logsThisSpell {
                let unseen = "Snow Globe screen saver: the cloud has been unseen for \(Self.seconds(Self.clock() - unseenSince))"
                Self.log(cloud == nil ? "\(unseen); another of the screen saver's views is tried in its place"
                                      : "\(unseen) and there is no other view to try; it draws on")
            }
        }
    }

    /// Pass on to the cloud what the app's globe shows: the effort, the
    /// particles, the flurries, the accent and the snow's saturation.
    private func showWhatTheAppShows() {
        guard let cloud else { return }
        let shown = Self.follower.shown
        cloud.activity = shown.activity
        cloud.contextItems = shown.items
        cloud.flurries = shown.flurries
        cloud.accent = shown.accent
        cloud.configuration = shown.configuration(basedOn: cloud.configuration)
    }

    /// The app posted something new: every cloud shows it at once, not at
    /// its next tick (a large particle that breaks up should do so on time).
    private static func appPostedSomethingNew() {
        for stage in stages.allObjects { stage.showWhatTheAppShows() }
    }

    /// The cloud found that none of its frames is confirmed on a screen, or
    /// that one is again. It draws either way; an unseen cloud only lets
    /// another stage try (`passOverAfter`). (A window in the system's helper
    /// does not report whether it is on screen; the cloud checks its frames
    /// instead.)
    func cloudIsUnseen(_ unseen: Bool) {
        if unseen {
            guard unseenSince == nil else { return }
            unseenSince = Self.clock()
            timesUnseen += 1
            guard logsThisSpell else { return }
            Self.log("Snow Globe screen saver: none of the cloud's frames is being confirmed on screen; "
                     + "it draws on. Since the cloud was made: \(Self.describe(cloud?.frameCounts ?? SnowGlobeFrameCounts()))")
        } else {
            // A cloud that stops drawing (frozen, or the displays sleep)
            // stops being unseen too, though no frame was confirmed.
            if let unseenSince, let cloud, !cloud.isPaused, !Self.displaysAsleep(), logsThisSpell {
                Self.log("Snow Globe screen saver: a frame of the cloud was confirmed on screen again "
                         + "after \(Self.seconds(Self.clock() - unseenSince)) unseen")
            }
            unseenSince = nil
            if isPassedOver {
                isPassedOver = false
                Self.reconcile()
            }
        }
    }

    /// The session is over: one line on how long the cloud was up and what
    /// its check saw.
    private func logSessionEnd(of cloud: SnowGlobeNSView) {
        let up = "Snow Globe screen saver: the session is over; the cloud was up for \(Self.seconds(Self.clock() - cloudMadeAt))"
        guard cloud.visibility == .presentation else {
            return Self.log("\(up), with the check that its frames reach a screen switched off")
        }
        Self.log("\(up): \(Self.describe(cloud.frameCounts)); it went unseen \(timesUnseen) "
                 + (timesUnseen == 1 ? "time" : "times"))
    }

    /// Whether the cloud's current unseen spell is among those written.
    private var logsThisSpell: Bool { timesUnseen <= Self.unseenSpellsLogged }

    private static func seconds(_ interval: TimeInterval) -> String {
        String(format: "%.1f seconds", interval)
    }

    private static func describe(_ frames: SnowGlobeFrameCounts) -> String {
        "\(frames.drawn) frames drawn, \(frames.shown) confirmed on screen, \(frames.notShown) reported not shown"
    }

    // MARK: For tests

    /// Whether the once-a-second timer runs: only while the stage has a
    /// cloud that is not frozen. Its effect, the app being asked, would take
    /// real seconds to see.
    var isTicking: Bool { ticker != nil }
}
