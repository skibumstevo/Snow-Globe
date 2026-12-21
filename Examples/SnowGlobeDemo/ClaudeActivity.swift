// Following Claude: what Claude Code is doing on this Mac, turned into the
// globe's activity, its connection, and its "needs you" and "finished"
// particles.
//
// It reads Claude's session status files (~/.claude/sessions/*.json) and
// notes, from file-system events, which transcripts under ~/.claude/projects
// are being written, and from their paths which are sub-agents' and whose,
// without opening them. It writes nothing under ~/.claude and sends nothing
// off this Mac. See docs/privacy.md.
//
// These files are Claude's own and may change without notice: every read
// tolerates what it does not expect, and the summary line says what the
// source sees, so that a change of format shows. Claude Code's documented
// hooks would be the supported alternative; a hooks source could stand beside
// this one behind ClaudeActivitySource.

import Foundation
import CoreServices
import SnowGlobe

/// One running Claude session as its source sees it.
struct ClaudeSession: Equatable {
    enum Status: Equatable {
        case busy, idle
        /// Claude waits for the user (a question or a permission prompt).
        case waiting
        /// The file has no status yet: the session is starting.
        case starting
        /// A status value this code does not know. It counts as working only if
        /// the session file changed in the last 10 seconds.
        case unknown(changedRecently: Bool)
    }
    /// Opaque key for following one session over time. Never shown or logged.
    let key: String
    let status: Status
    /// When the status last changed, if the file says.
    let statusChangedAt: Date?
    /// The status file's name, to carry a session over a read that fails
    /// while the file is being rewritten. Never shown or logged.
    var file: String? = nil
}

/// What a source saw at one moment.
struct ClaudeSnapshot: Equatable {
    /// False if Claude's folder is missing (not found).
    var available: Bool
    /// The sessions whose process is alive.
    var sessions: [ClaudeSession]
    /// Transcript files (sessions and sub-agents) written in the last 10
    /// seconds.
    var transcriptsWriting: Int
    /// Of `transcriptsWriting`, those of sub-agents.
    var helpersWriting = 0
    /// Of `helpersWriting`, how many belong to each session, by the
    /// session's key (`ClaudeSession.key`). Never shown or logged.
    var helpersBySession: [String: Int] = [:]
    /// Names of the status files that could not be read or lacked a usable
    /// process id (not shown or logged).
    var unreadableFiles: [String] = []
    /// True while the transcript watcher could not start and waits to retry:
    /// transcript and sub-agent writes are not seen meanwhile.
    var transcriptWatchFailed = false

    static let notFound = ClaudeSnapshot(available: false, sessions: [], transcriptsWriting: 0)
}

/// Anything that can report Claude's activity: the file source below, or a
/// stand-in in the tests.
protocol ClaudeActivitySource: AnyObject {
    /// Called on the main queue with each new snapshot.
    var onSnapshot: ((ClaudeSnapshot) -> Void)? { get set }
    func start()
    func stop()
}

// MARK: - Reading the files

/// Reads one snapshot of ~/.claude/sessions. Separate from the timer so tests
/// can point it at a scratch folder.
struct ClaudeSessionReader {
    let sessionsFolder: URL
    /// Whether a process with this id exists. Claude runs as the user, so a
    /// process this user may not signal (EPERM) belongs to someone else and is
    /// not Claude.
    var isAlive: (Int32) -> Bool = { pid in kill(pid, 0) == 0 }
    /// When the process with this id started, if the system says.
    var startTime: (Int32) -> Date? = ClaudeSessionReader.processStartTime
    var readFile: (URL) -> Data? = ClaudeSessionReader.readRegularFile

    /// The largest status file read; a larger one counts as unreadable.
    static let maxFileSize = 65_536

    /// The contents of a regular file of at most `maxFileSize` bytes, or nil.
    /// A link at the last component is not followed and a pipe is not waited
    /// on (SmallFile); anything that is not a regular file counts as
    /// unreadable, as a file that will not parse does.
    static func readRegularFile(_ url: URL) -> Data? {
        SmallFile.contents(of: url, atMost: maxFileSize)
    }

    static func processStartTime(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6)
    }

    private static let procStartFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter
    }()

    /// Claude's "procStart", like "Sun Nov 22 04:24:38 2026" in UTC (ctime's
    /// layout, so a one-digit day may be padded with a space).
    static func parseProcStart(_ text: String) -> Date? {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return procStartFormat.date(from: words)
    }

    /// The process is alive and, when the file records when it started, is the
    /// same process: a pid reused by a later process does not count. Without a
    /// usable procStart or start time, the pid alone decides.
    private func isSameProcess(pid: Int32, procStart: Any?) -> Bool {
        guard isAlive(pid) else { return false }
        guard let text = procStart as? String, let recorded = Self.parseProcStart(text),
              let started = startTime(pid) else { return true }
        return abs(started.timeIntervalSince(recorded)) < 2
    }

    /// A process id: a whole number from 1 to Int32.max that is not a
    /// Boolean. Anything else (a fraction, a string, true, a number too large
    /// to be a pid) is nil, never truncated onto some other process.
    static func processID(_ value: Any?) -> Int32? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), double >= 1, double <= Double(Int32.max) else { return nil }
        return Int32(double)
    }

    /// One reading of the sessions folder: the sessions whose process is
    /// alive, and the status files that could not be read. Of each file only
    /// "pid", "sessionId", "status", "statusUpdatedAt" and "procStart" are
    /// used, with its modification time; the rest of it (the session's folder
    /// and name, "waitingFor") is parsed with it and dropped.
    func read(now: Date = Date()) -> (available: Bool, sessions: [ClaudeSession], unreadableFiles: [String]) {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sessionsFolder.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let names = try? fileManager.contentsOfDirectory(atPath: sessionsFolder.path) else {
            return (false, [], [])
        }
        var sessions: [ClaudeSession] = []
        var unreadableFiles: [String] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            let url = sessionsFolder.appendingPathComponent(name)
            guard let data = readFile(url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = Self.processID(object["pid"]) else {
                unreadableFiles.append(name)
                continue
            }
            guard isSameProcess(pid: pid, procStart: object["procStart"]) else { continue }   // a session that has ended
            let modified = (try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            // "waitingFor", beside "status", can hold a command or a path: it
            // is never used. A file dated in the future (the clock was set
            // back) is not recent.
            let recent = modified.map { (0..<10).contains(now.timeIntervalSince($0)) } ?? false
            let status: ClaudeSession.Status
            switch object["status"] {
            case nil, is NSNull:
                status = .starting   // seen for a moment as a session starts
            case let text as String:
                switch text {
                case "busy": status = .busy
                case "idle": status = .idle
                case "waiting": status = .waiting
                default: status = .unknown(changedRecently: recent)
                }
            default:
                status = .unknown(changedRecently: recent)
            }
            // statusUpdatedAt has been seen in milliseconds; accept seconds too.
            let changedAt = (object["statusUpdatedAt"] as? NSNumber).map { number -> Date in
                let value = number.doubleValue
                return Date(timeIntervalSince1970: value > 1e11 ? value / 1000 : value)
            }
            let key = (object["sessionId"] as? String) ?? name
            sessions.append(ClaudeSession(key: key, status: status, statusChangedAt: changedAt, file: name))
        }
        return (true, sessions, unreadableFiles)
    }
}

/// Remembers which transcript files (.jsonl) were written recently, from
/// file-system events only. Paths are held in memory, each until the first
/// count after `window` seconds. Times are seconds of system uptime
/// (monotonic), so changing the clock does not stretch or shrink the window.
struct RecentWrites {
    var window: TimeInterval = 10
    private var lastWrite: [String: TimeInterval] = [:]

    init(window: TimeInterval = 10) { self.window = window }

    /// A transcript is a sub-agent's when a folder of this name is on its
    /// path, and it belongs to the session named by the folder directly
    /// before the first such folder. This is Claude's own layout as
    /// observed: a session's transcript is projects/<project>/<session>.jsonl,
    /// its sub-agents' lie below projects/<project>/<session>/subagents/.
    /// Should Claude change it, no transcript counts as a sub-agent's: the
    /// globe shows no accent and no session has followers; nothing else
    /// changes.
    static let subagentsFolder = "subagents"

    /// Whether the transcript at `path` is a sub-agent's, from the path alone.
    static func isSubagentTranscript(_ path: String) -> Bool {
        path.split(separator: "/").dropLast().contains { $0 == subagentsFolder }
    }

    /// The key of the session whose sub-agent wrote the transcript at
    /// `path`, from the path alone; nil for a transcript that is not a
    /// sub-agent's, or one with no folder before `subagents`.
    static func subagentSession(_ path: String) -> String? {
        let folders = path.split(separator: "/").dropLast()
        guard let first = folders.firstIndex(where: { $0 == subagentsFolder }), first > folders.startIndex else { return nil }
        return String(folders[folders.index(before: first)])
    }

    /// What was written within the window.
    struct Counts: Equatable {
        /// Transcripts, of sessions and sub-agents.
        var all = 0
        /// Of `all`, the sub-agents'.
        var helpers = 0
        /// Of `helpers`, how many belong to each session, by its key.
        var helpersBySession: [String: Int] = [:]
    }

    mutating func record(path: String, at time: TimeInterval) {
        guard path.hasSuffix(".jsonl") else { return }
        lastWrite[path] = time
    }

    /// What was written within the window, with when (the latest write of each).
    mutating func recent(at now: TimeInterval) -> [String: TimeInterval] {
        lastWrite = lastWrite.filter { now - $0.value < window && now - $0.value >= 0 }
        return lastWrite
    }

    /// How many were written within the window, how many of those are
    /// sub-agents', and whose: all from one look, so that they always belong
    /// together.
    mutating func counts(at now: TimeInterval) -> Counts {
        let written = recent(at: now).keys
        var counts = Counts(all: written.count)
        for path in written where Self.isSubagentTranscript(path) {
            counts.helpers += 1
            if let session = Self.subagentSession(path) { counts.helpersBySession[session, default: 0] += 1 }
        }
        return counts
    }
}

/// Watches the transcript folder for written files. Behind this small seam so
/// tests can drive start, failure, recovery and stop without real FSEvents.
protocol TranscriptWatcher: AnyObject {
    /// Start watching `folder`; `onWrite` is called on `queue` with the path of
    /// each created or modified file. Returns false if watching could not
    /// start, having released whatever it made.
    func start(folder: URL, queue: DispatchQueue, onWrite: @escaping (String) -> Void) -> Bool
    /// Stop watching. Called on the queue given to `start`.
    func stop()
}

/// The real watcher: an FSEvents stream delivering on the source's queue.
final class FSEventsTranscriptWatcher: TranscriptWatcher {
    private var stream: FSEventStreamRef?

    /// Owned by the stream (retained and released through its context), so a
    /// callback never reaches a freed object.
    private final class Handler {
        let onWrite: (String) -> Void
        init(_ onWrite: @escaping (String) -> Void) { self.onWrite = onWrite }
    }

    func start(folder: URL, queue: DispatchQueue, onWrite: @escaping (String) -> Void) -> Bool {
        stop()
        let handler = Handler(onWrite)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<Handler>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<Handler>.fromOpaque(info).release()
            },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            let names = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            for index in 0..<min(count, names.count) {
                let flag = flags[index]
                let written = flag & UInt32(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemCreated) != 0
                if written { handler.onWrite(names[index]) }
            }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)) else { return false }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return false
        }
        self.stream = stream
        return true
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}

/// A transcript folder watched for a source: started once the folder exists,
/// tried again with growing pauses when the watch cannot start, and forgotten
/// whole when the source stops. Used on the source's queue only.
final class WatchedTranscripts {
    private let folder: URL
    private let queue: DispatchQueue
    private let makeWatcher: () -> TranscriptWatcher
    private let uptime: () -> TimeInterval
    private var watcher: TranscriptWatcher?
    private var writes = RecentWrites()
    /// Bumped each time a watcher starts or stops, so a callback from an
    /// earlier watcher (already queued when it stopped) is dropped.
    private var generation = 0
    /// After a failed start: consecutive failures, and when to try again.
    private var failures = 0
    private var retryAt: TimeInterval = 0

    /// Pause before retrying a watcher that failed to start: 5 s after the
    /// first failure, doubling each time, at most 2 minutes.
    static func retryDelay(afterFailures failures: Int) -> TimeInterval {
        min(120, 5 * pow(2, Double(max(0, failures - 1))))
    }

    init(folder: URL, queue: DispatchQueue, makeWatcher: @escaping () -> TranscriptWatcher,
         uptime: @escaping () -> TimeInterval) {
        self.folder = folder
        self.queue = queue
        self.makeWatcher = makeWatcher
        self.uptime = uptime
    }

    deinit { watcher?.stop() }

    /// True while the watcher could not start and waits to retry: writes are
    /// not seen meanwhile.
    var failed: Bool { failures > 0 }

    /// Call at each reading: starts the watch if it is not running. The
    /// folder may appear later; a watcher that failed waits for its time.
    func keepWatching() {
        guard watcher == nil, uptime() >= retryAt else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        generation += 1
        let current = generation
        let watcher = makeWatcher()
        let started = watcher.start(folder: folder, queue: queue) { [weak self] path in
            guard let self, self.generation == current else { return }   // a late callback
            self.writes.record(path: path, at: self.uptime())
        }
        if started {
            self.watcher = watcher
            failures = 0
        } else {
            // Not kept: it released what it made. Try again later, less often.
            failures += 1
            retryAt = uptime() + Self.retryDelay(afterFailures: failures)
        }
    }

    /// How many files were written within the window, how many of those are
    /// sub-agents' transcripts, and how many of those each session has.
    func counts() -> RecentWrites.Counts { writes.counts(at: uptime()) }

    /// Stop the watcher and forget everything written. The generation
    /// changes first, so no callback queued before this can put a path back.
    func stop() {
        generation += 1
        watcher?.stop()
        watcher = nil
        writes = RecentWrites()
        failures = 0
        retryAt = 0
    }
}

/// Claude's source: its own session files, read once a second off the main
/// thread, and a watcher (FSEvents) on the transcript folder.
final class ClaudeFileSource: ClaudeActivitySource {
    var onSnapshot: ((ClaudeSnapshot) -> Void)?
    private let claudeFolder: URL
    private let queue = DispatchQueue(label: "SnowGlobe.ClaudeFileSource", qos: .utility)
    private var timer: DispatchSourceTimer?
    /// The current run: `start()` and `stop()` move it, and each reading is
    /// delivered only while the run that made it lasts. Touched on the main
    /// queue only.
    private var run = 0
    /// Touched on `queue` only.
    private let transcripts: WatchedTranscripts

    init(claudeFolder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude"),
         makeWatcher: @escaping () -> TranscriptWatcher = { FSEventsTranscriptWatcher() },
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.claudeFolder = claudeFolder
        transcripts = WatchedTranscripts(folder: claudeFolder.appendingPathComponent("projects"), queue: queue,
                                         makeWatcher: makeWatcher, uptime: uptime)
    }

    func start() {
        guard timer == nil else { return }
        run += 1
        let current = run
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let snapshot = self.tick()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.run == current else { return }   // made by a run that is over
                self.onSnapshot?(snapshot)
            }
        }
        self.timer = timer
        timer.resume()
    }

    /// Stop reading and watching, and forget every transcript path.
    func stop() {
        run += 1
        timer?.cancel()
        timer = nil
        queue.async { [weak self] in self?.transcripts.stop() }
    }

    deinit { timer?.cancel() }

    /// One reading, on `queue`. The timer calls it once a second.
    private func tick() -> ClaudeSnapshot {
        transcripts.keepWatching()
        let now = Date()
        let reader = ClaudeSessionReader(sessionsFolder: claudeFolder.appendingPathComponent("sessions"))
        let sessions = reader.read(now: now)
        let written = transcripts.counts()
        return ClaudeSnapshot(available: sessions.available, sessions: sessions.sessions,
                              transcriptsWriting: written.all, helpersWriting: written.helpers,
                              helpersBySession: written.helpersBySession, unreadableFiles: sessions.unreadableFiles,
                              transcriptWatchFailed: transcripts.failed)
    }
}

// MARK: - From what Claude is doing to what the globe shows

/// How the globe looks while it follows Claude.
enum ClaudeLook {
    /// Amber: a session needs you. Also the color of the flurry when a
    /// session comes to need you.
    static let needsYouHue: Float = 0.10
    /// Mint: a session has finished. Also the color of the flurry when a
    /// session finishes.
    static let finishedHue: Float = 0.42
    /// Blue: a session is working, shown as a bead. Also the color of the
    /// flurry when a session starts work.
    static let workingHue: Float = 0.60
    /// How deep the blue of the flurry is when a session starts work. The
    /// snow's white is itself a cool white, so the blue must be deeper than
    /// the amber and the mint to show as clearly.
    static let workingFlurrySaturation: Float = 0.90
    /// Violet: sub-agents at work, shown in the crossing rings.
    static let helpersHue: Float = 0.76
    /// While Claude is followed the snow has no colors of its own, so that
    /// color in it always says something.
    static let snowSaturation: Float = 0
}

/// What the globe should show.
struct ClaudeGlobeState: Equatable {
    var connected: Bool
    var activity: Float
    var contextItems: [SnowGlobeContextItem]
    /// Signs that something has just happened (see ClaudeActivityMapper).
    var flurries: [SnowGlobeFlurry] = []
    /// The share of the streams that are sub-agents (see ClaudeActivityMapper).
    var accent: SnowGlobeAccent?
    /// What the source sees, for the UI ("3 sessions, 1 working").
    var summary: String
    // Counts for the activity log. `finished` counts finished sessions
    // waiting for an answer; `needsYou` counts sessions whose file says
    // "waiting"; `helpers` counts the streams that are sub-agents.
    var sessions = 0, working = 0, idle = 0, unknownIgnored = 0, unreadable = 0
    var transcriptsWriting = 0, streams = 0, helpers = 0, finished = 0, needsYou = 0

    /// What is shown until the source's first reading.
    static let initial = ClaudeGlobeState(connected: false, activity: 0, contextItems: [], summary: "Looking for Claude…")
}

/// From snapshots to what the globe shows; free of files and timers.
///
/// A session with something to show has one particle, under one name for as
/// long as it shows something, so that a bead grows into the particle that
/// says the session needs you or has finished.
///
/// - **Working.** A session whose file says busy, or a status this code does
///   not know on a file written in the last 10 seconds, has a blue bead, also
///   at the first reading.
/// - **Needs you.** A session whose file says "waiting" has a pulsing amber
///   particle at once, even if it was waiting when watching started, and
///   keeps it for as long as the file says so: a reading, not an inference,
///   so it has no time limit. A waiting session is not working.
/// - **Finished.** A bead whose session reads idle directly after busy
///   becomes a mint particle, which fades when the session ends or after 30
///   minutes. Sessions already idle when watching starts get none. A status
///   this code does not know is not busy, so idle after it is not finished:
///   the bead fades, as it does for any other reading.
/// - **Answered.** When a session that needs you or has finished reads
///   working again, whatever was read in between, its particle breaks up
///   (committed) and a bead under a new name appears in the same reading. A
///   needs-you particle whose session goes idle instead (denied,
///   interrupted) stops pulsing and is a finished one from then; for any
///   other status it fades.
/// - While any session needs the user or has finished, the globe stays
///   connected and calm (activity 0), so the particles stay in view;
///   otherwise it settles after `settleAfter` of quiet, and at once without
///   a live session.
/// - The globe has six places: needs-you particles first, then finished
///   ones, then beads, the oldest first within each. Finished ones give way
///   so that every needs-you particle has a place; beads take only the
///   places those leave free. A working session without a place keeps its
///   bead's name and shows only in the snow until a place is free.
///
/// With `differentiatesWithoutColor`, what the globe says shows in shape as
/// well as color: the needs-you particle also sends out a ripple, and the
/// finished one is an open ring; a session's particle has its sub-agents
/// as followers (below); and a reading that makes flurries sends
/// one wide ripple with its newest flurry (below). A change of the setting
/// shows at the next reading, on the same particles under the same names;
/// it makes no flurry and no breakup. Without it, no item has followers and
/// no flurry a ripple.
///
/// A flurry says that something has just happened, by a session's particle:
/// blue when a session that showed nothing starts work (also one beyond the
/// six places, which has no bead), amber when a particle becomes the
/// needs-you one, mint when it becomes the finished one. An answer makes
/// none: its breakup says it. The reading that follows no reading (the
/// first, and the first after Claude was not found) makes none, since what
/// was already so has not just happened. Several sessions doing the same
/// thing in one reading make one flurry; different things make one each, in
/// the order blue, mint, amber, so that amber is the newest. A flurry is
/// listed for `SnowGlobeFlurry.duration` from its reading, under a name from
/// the particles' numbers, and only while the globe is connected. The blue
/// one is deeper than the others (`ClaudeLook.workingFlurrySaturation`).
/// With `differentiatesWithoutColor`, the newest flurry of a reading carries
/// the reading's one wide ripple: from the particle that changed, if exactly
/// one did (it appeared, or became the needs-you or the finished one) and it
/// has a place among the six; from the middle of the globe otherwise.
///
/// The accent says how much of the work is sub-agents': of the streams (the
/// working sessions, or the transcripts being written if there are more),
/// the share that are sub-agents' transcripts, shown in violet in the
/// crossing rings. It is given only while the globe is connected (which
/// needs a session) and a sub-agent's transcript is being written: sessions
/// working alone, and a session's own transcript still written after it
/// finished, give none. Sub-agents make no particle and no flurry. With
/// `differentiatesWithoutColor`, a session's particle also has as followers
/// that session's sub-agents whose transcripts are being written (the globe
/// draws four at most), in the same violet, whatever the particle is: the
/// bead while it works, the needs-you particle, the finished ring. So they
/// stay with the session as its particle changes under the same name. A
/// session beyond the six places has none, as it has no particle.
struct ClaudeActivityMapper {
    /// Particles the globe can show at once (its context slots).
    static let visibleParticles = 6
    /// With every session idle for this long, the snow settles (disconnected).
    var settleAfter: TimeInterval = 600
    /// A finished particle disappears after this long without an answer.
    var waitingLimit: TimeInterval = 30 * 60
    /// How long a committed (answered) item stays listed so the globe can see it.
    var committedLinger: TimeInterval = 3
    /// Ticks a status file may fail to read before its session is dropped.
    var unreadableGrace = 3
    /// Whether what the globe says differs in shape as well as in color
    /// (named after the system's own setting for this).
    var differentiatesWithoutColor = false

    // Times below are monotonic seconds (system uptime in the app).
    /// `working`: a status this code does not know, on a file just written.
    private enum Seen { case busy, working, idle, waiting }

    /// What a flurry says has happened, in the order of the flurries made at
    /// one reading.
    private enum Event: CaseIterable {
        case startedWork, finished, needsYou

        var hue: Float {
            switch self {
            case .startedWork: return ClaudeLook.workingHue
            case .finished: return ClaudeLook.finishedHue
            case .needsYou: return ClaudeLook.needsYouHue
            }
        }

        var saturation: Float {
            switch self {
            case .startedWork: return ClaudeLook.workingFlurrySaturation
            case .finished, .needsYou: return SnowGlobeFlurry.defaultSaturation
            }
        }
    }

    /// A session's particle.
    private struct Particle {
        enum Kind { case working, needsYou, finished }
        let name: String
        var kind: Kind
        /// When it became this kind: the order of the places, and the 30
        /// minutes of a finished one.
        var since: TimeInterval

        /// The same particle as another kind, from `time`.
        func becoming(_ kind: Kind, at time: TimeInterval) -> Particle {
            Particle(name: name, kind: kind, since: time)
        }

        /// What the globe is given for it, its session having `helpers`
        /// sub-agents at work. Differentiating without color, the needs-you
        /// particle also ripples, the finished one is a ring, and each has
        /// the sub-agents as followers.
        func item(differentiatingWithoutColor shaped: Bool, helpers: Int) -> SnowGlobeContextItem {
            let followers = shaped && helpers > 0
                ? SnowGlobeContextItem.Followers(count: helpers, hue: ClaudeLook.helpersHue) : nil
            switch kind {
            case .working:
                return SnowGlobeContextItem(id: name, hue: ClaudeLook.workingHue, form: .bead, followers: followers)
            case .needsYou:
                return SnowGlobeContextItem(id: name, emphasis: shaped ? .attentionWithRipple : .attention,
                                            hue: ClaudeLook.needsYouHue, followers: followers)
            case .finished:
                return SnowGlobeContextItem(id: name, hue: ClaudeLook.finishedHue, form: shaped ? .ring : .large,
                                            followers: followers)
            }
        }
    }

    private var lastWorking: TimeInterval?
    private var lastSeen: [String: Seen] = [:]
    /// The particle of each session that has one, by session key.
    private var particles: [String: Particle] = [:]
    private var committed: [(item: SnowGlobeContextItem, at: TimeInterval)] = []
    private var flurries: [(flurry: SnowGlobeFlurry, at: TimeInterval)] = []
    /// Whether there was a reading before this one, since the mapper was
    /// made or Claude was last not found.
    private var readBefore = false
    private var lastGood: [String: (session: ClaudeSession, misses: Int)] = [:]
    /// The last number given, to a particle or a flurry. The monitor carries
    /// it over to the mapper it makes at a stop, so no name is given twice
    /// while the app runs: the globe gives no particle to a name still on one
    /// that is breaking up, and does not begin a flurry's name again.
    fileprivate var sequence = 0

    init(settleAfter: TimeInterval = 600) {
        self.settleAfter = settleAfter
    }

    /// - Parameters:
    ///   - now: Wall-clock time, used only to read `statusUpdatedAt`.
    ///   - uptime: Monotonic seconds for every interval; defaults to `now`
    ///     (tests that move one clock).
    mutating func update(_ snapshot: ClaudeSnapshot, now: Date, uptime: TimeInterval? = nil) -> ClaudeGlobeState {
        let clock = uptime ?? now.timeIntervalSinceReferenceDate
        guard snapshot.available else {
            lastSeen = [:]; particles = [:]; committed = []; lastGood = [:]; flurries = []
            lastWorking = nil
            readBefore = false
            return ClaudeGlobeState(connected: false, activity: 0, contextItems: [], summary: "Claude not found")
        }
        // A file that cannot be read for a moment (caught mid-rewrite) is no
        // news: keep its last good reading for a few ticks.
        var observed = snapshot.sessions
        var unreadable = snapshot.unreadableFiles.count
        var carried: [String: (session: ClaudeSession, misses: Int)] = [:]
        for session in snapshot.sessions { if let file = session.file { carried[file] = (session, 0) } }
        for file in snapshot.unreadableFiles {
            guard let previous = lastGood[file], previous.misses < unreadableGrace else { continue }
            carried[file] = (previous.session, previous.misses + 1)
            observed.append(previous.session)
            unreadable -= 1
        }
        lastGood = carried
        var working = 0, idle = 0, ignored = 0
        var seenNow: [String: Seen] = [:]
        for session in observed {
            switch session.status {
            case .busy: working += 1; seenNow[session.key] = .busy
            case .idle: idle += 1; seenNow[session.key] = .idle
            case .waiting: seenNow[session.key] = .waiting   // not working
            case .starting: break                            // a session, nothing more yet
            case .unknown(let recent):
                if recent { working += 1; seenNow[session.key] = .working } else { ignored += 1 }
            }
        }
        let streams = max(working, snapshot.transcriptsWriting)
        let helpers = min(snapshot.helpersWriting, streams)
        // Transcripts written with no session do not move the idle clock.
        if streams > 0 && !observed.isEmpty { lastWorking = clock }
        if lastWorking == nil, let changed = observed.compactMap(\.statusChangedAt).max() {
            // First look: the most recent status change tells when work stopped.
            lastWorking = clock - max(0, now.timeIntervalSince(changed))
        }

        let live = Set(observed.map(\.key))
        var happened: [(event: Event, particle: String)] = []
        // In the order of the keys, so that names are given in the same order
        // on every run.
        for key in Set(particles.keys).union(seenNow.keys).sorted() {
            particles[key] = particle(particles[key], reading: seenNow[key], previously: lastSeen[key],
                                      live: live.contains(key), at: clock, happened: &happened)
        }
        particles = particles.filter { $0.value.kind != .finished || clock - $0.value.since < waitingLimit }
        committed = committed.filter { clock - $0.at < committedLinger }
        let flurriesBefore = flurries.count
        if readBefore {
            for event in Event.allCases where happened.contains(where: { $0.event == event }) {
                sequence += 1
                flurries.append((SnowGlobeFlurry(id: "claude-\(sequence)", hue: event.hue, saturation: event.saturation),
                                 clock))
            }
        }
        let madeFlurries = flurries.count > flurriesBefore
        readBefore = true
        flurries = flurries.filter { clock - $0.at < SnowGlobeFlurry.duration }
        lastSeen = seenNow

        let sessions = observed.count
        let needsYou = particles.values.filter { $0.kind == .needsYou }.count
        let finished = particles.values.filter { $0.kind == .finished }.count
        let quietFor = lastWorking.map { clock - $0 } ?? .infinity
        let present = sessions > 0
        let connected = present
            && (streams > 0 || quietFor < settleAfter || finished > 0 || needsYou > 0)
        // Without a session there is no effort, whatever transcripts are written.
        let activity: Float = present && streams > 0 ? Float(1 - exp(-0.35 * Double(streams))) : 0
        let accent = connected && helpers > 0
            ? SnowGlobeAccent(hue: ClaudeLook.helpersHue, share: Float(helpers) / Float(streams)) : nil
        // Oldest first, ties by name, so the order is the same on every tick.
        func oldestFirst(_ kind: Particle.Kind) -> [SnowGlobeContextItem] {
            particles.filter { $0.value.kind == kind }
                .sorted { ($0.value.since, $0.value.name) < ($1.value.since, $1.value.name) }
                .map { key, particle in
                    particle.item(differentiatingWithoutColor: differentiatesWithoutColor,
                                  helpers: snapshot.helpersBySession[key] ?? 0)
                }
        }
        let needs = oldestFirst(.needsYou)
        var done = oldestFirst(.finished)
        if !needs.isEmpty && needs.count + done.count > Self.visibleParticles {
            done = Array(done.prefix(max(0, Self.visibleParticles - needs.count)))
        }
        let beads = oldestFirst(.working).prefix(max(0, Self.visibleParticles - needs.count - done.count))
        let placed = needs + done + beads
        let items = placed + committed.map(\.item)
        if madeFlurries {
            let ripple: SnowGlobeFlurry.Ripple
            if happened.count == 1, let changed = happened.first?.particle, placed.contains(where: { $0.id == changed }) {
                ripple = .item(changed)
            } else {
                ripple = .center
            }
            flurries[flurries.count - 1].flurry.ripple = ripple
        }

        var parts: [String] = []
        if sessions == 0 {
            parts.append("No Claude sessions")
        } else {
            parts.append(sessions == 1 ? "1 session" : "\(sessions) sessions")
            parts.append("\(working) working")
            if needsYou > 0 { parts.append(needsYou == 1 ? "1 needs you" : "\(needsYou) need you") }
            if finished > 0 { parts.append("\(finished) finished") }
            if snapshot.transcriptsWriting > working { parts.append("\(snapshot.transcriptsWriting) streams writing") }
        }
        if ignored > 0 { parts.append("\(ignored) with an unknown status") }
        if unreadable > 0 { parts.append("\(unreadable) unreadable") }
        if snapshot.transcriptWatchFailed { parts.append("not watching transcripts (retrying)") }
        var summary = parts.joined(separator: ", ")
        if present && !connected { summary += " · settled" }

        return ClaudeGlobeState(connected: connected, activity: activity, contextItems: connected ? items : [],
                             flurries: connected ? flurries.map(\.flurry).map(shown) : [], accent: accent,
                             summary: summary, sessions: sessions, working: working, idle: idle,
                             unknownIgnored: ignored, unreadable: unreadable,
                             transcriptsWriting: snapshot.transcriptsWriting, streams: streams, helpers: helpers,
                             finished: finished, needsYou: needsYou)
    }

    /// `flurry` as the globe is given it: with its ripple only while the
    /// setting is on, so that switched off nothing differs from before.
    private func shown(_ flurry: SnowGlobeFlurry) -> SnowGlobeFlurry {
        guard !differentiatesWithoutColor else { return flurry }
        var plain = flurry
        plain.ripple = nil
        return plain
    }

    /// A session's particle after a reading.
    /// - Parameters:
    ///   - particle: Its particle before the reading, if it had one.
    ///   - seen: What its file reads now; nil for a session starting, one
    ///     with a status this code does not know on a file not written
    ///     lately, and one that has ended.
    ///   - last: What its file read at the reading before.
    ///   - live: Whether the session is still there.
    ///   - happened: Given what the change of the particle says has
    ///     happened, if anything, with the particle's name.
    private mutating func particle(_ particle: Particle?, reading seen: Seen?, previously last: Seen?, live: Bool,
                                   at clock: TimeInterval, happened: inout [(event: Event, particle: String)]) -> Particle? {
        guard let particle else {
            let kind: Particle.Kind, event: Event
            switch seen {
            case .busy?, .working?: (kind, event) = (.working, .startedWork)
            case .waiting?: (kind, event) = (.needsYou, .needsYou)
            case .idle?, nil: return nil
            }
            let new = newParticle(kind, at: clock)
            happened.append((event, new.name))
            return new
        }
        switch (particle.kind, seen) {
        case (.working, .busy?), (.working, .working?), (.needsYou, .waiting?), (.finished, .idle?):
            return particle
        case (.working, .waiting?), (.finished, .waiting?):
            happened.append((.needsYou, particle.name))
            return particle.becoming(.needsYou, at: clock)
        case (.working, .idle?):
            // Finished only directly after busy itself.
            guard last == .busy else { return nil }
            happened.append((.finished, particle.name))
            return particle.becoming(.finished, at: clock)
        case (.needsYou, .idle?):
            // The turn ended without going on (denied, interrupted).
            happened.append((.finished, particle.name))
            return particle.becoming(.finished, at: clock)
        case (.needsYou, .busy?), (.needsYou, .working?), (.finished, .busy?), (.finished, .working?):
            // Answered. The globe gives no particle to a name still on one
            // that is breaking up, so the bead takes a new name.
            committed.append((SnowGlobeContextItem(id: particle.name, state: .committed), clock))
            return newParticle(.working, at: clock)
        case (.finished, nil):
            // Waits for an answer whatever is read meanwhile, while the
            // session lasts.
            return live ? particle : nil
        case (.working, nil), (.needsYou, nil):
            return nil
        }
    }

    /// A particle under a name not given before.
    private mutating func newParticle(_ kind: Particle.Kind, at clock: TimeInterval) -> Particle {
        sequence += 1
        return Particle(name: "claude-\(sequence)", kind: kind, since: clock)
    }
}

// MARK: - The app's view of it

/// Runs the source, maps its snapshots and publishes the result. Optionally
/// writes each second's counts (never ids or paths) to an activity log.
@MainActor
final class ClaudeActivityMonitor: ObservableObject {
    @Published private(set) var state: ClaudeGlobeState = .initial
    private let source: ClaudeActivitySource
    private let settleAfter: TimeInterval
    private var mapper: ClaudeActivityMapper
    private let log: FileHandle?
    private(set) var isRunning = false
    /// Given to the mapper (see ClaudeActivityMapper); shows at the next
    /// reading, and is kept over a stop.
    var differentiatesWithoutColor = false {
        didSet { mapper.differentiatesWithoutColor = differentiatesWithoutColor }
    }
    var now: () -> Date = Date.init
    /// Monotonic seconds for the mapper's intervals.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// - Parameter logURL: The activity log (`--activity-log`), made anew here.
    init(source: ClaudeActivitySource = ClaudeFileSource(), settleAfter: TimeInterval = 600, logURL: URL? = nil) {
        self.source = source
        self.settleAfter = settleAfter
        mapper = ClaudeActivityMapper(settleAfter: settleAfter)
        log = logURL.flatMap { url in
            FileManager.default.createFile(atPath: url.path, contents: nil)
            return try? FileHandle(forWritingTo: url)
        }
        // Sources deliver on the main queue (see ClaudeActivitySource).
        source.onSnapshot = { [weak self] snapshot in
            MainActor.assumeIsolated { self?.receive(snapshot) }
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        source.start()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        source.stop()
        // Forget what was seen: a later start must not compare against it.
        // The particle numbers and the setting go on.
        let lastNumber = mapper.sequence
        mapper = ClaudeActivityMapper(settleAfter: settleAfter)
        mapper.sequence = lastNumber
        mapper.differentiatesWithoutColor = differentiatesWithoutColor
        state = .initial
    }

    func receive(_ snapshot: ClaudeSnapshot) {
        guard isRunning else { return }
        let time = now()
        state = mapper.update(snapshot, now: time, uptime: uptime())
        writeLog(snapshot: snapshot, at: time)
    }

    private func writeLog(snapshot: ClaudeSnapshot, at time: Date) {
        guard let log else { return }
        let entry: [String: Any] = [
            "time": ISO8601DateFormatter().string(from: time), "found": snapshot.available,
            "sessions": state.sessions, "working": state.working, "idle": state.idle,
            "unknownStatusIgnored": state.unknownIgnored, "unreadable": state.unreadable,
            "transcriptsWriting": state.transcriptsWriting, "streams": state.streams, "helpers": state.helpers,
            "finished": state.finished, "needsYou": state.needsYou,
            "connected": state.connected, "activity": Double(state.activity),
            "contextItems": state.contextItems.count, "flurries": state.flurries.count,
        ]
        if var data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) {
            data.append(0x0A)
            // A failed write (a full or failing disk) loses this line, nothing more.
            _ = try? log.seekToEnd()
            try? log.write(contentsOf: data)
        }
    }
}
