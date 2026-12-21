// A stand-in for the system's screen saver host, for checking a built
// "Snow Globe.saver" without installing it or showing anything.
//
// It does what macOS does to a screen saver: loads the bundle, looks up the
// principal class named in its Info.plist, makes a view the size of a screen,
// puts it in a window and starts it. The window is never put on screen and
// the program takes no part in the Dock or the app switcher. It then checks
// what cannot be seen from the unit tests, because it depends on the built
// bundle itself:
//   - the bundle loads and its principal class is a ScreenSaverView;
//   - the view makes its cloud only once started, with the library's Metal
//     view and a working renderer behind it (the renderer needs the compiled
//     shaders, which must be found inside the .saver and not in the main
//     program, which here, as in the system's host, is someone else);
//   - stopping freezes the cloud at once and frees it a moment later, a
//     second start makes a new one, and a view taken out of its window
//     frees it on the spot.
//
// With a second argument (scripts/check-saver.sh --sandbox) it expects to be
// running inside an App Sandbox with the entitlements of the system's host,
// and checks two more things the screen saver relies on there: that the
// home folder the usual calls give is the sandbox's container and not the
// real one, and that a file outside the container (the second argument) can
// be read by its full path, as the look file is.
//
// The screen saver asks the app what its globe shows (GlobeMirror.swift).
// scripts/check-saver.sh starts this program a second time, outside any
// sandbox, to play the app ("--play-the-app"): it answers every question with
// 75 percent effort, the quieter snow and three particles (one needing the
// user, with its ripple; one a working session's bead; one a finished
// session's ring), and counts the questions in a file. The check expects
// the cloud to show exactly that, the questions to stop when the session
// ends, and a new session to ask again. Inside the
// sandbox this shows what the unit tests cannot: that the two can reach each
// other across it. Both use a channel named in the environment
// (SNOWGLOBE_MIRROR_CHANNEL), so a running copy of the real app receives
// nothing of this and its answers do not reach the check.
//
// It cannot check the lock screen, how the system shows the view through
// another process, or anything else that only the real host does.

import AppKit
import MetalKit
import ScreenSaver

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("check-saver: FAILED: \(message)\n".utf8))
    exit(1)
}

/// The library's Metal view, wherever it sits below `view`; nil while the
/// screen saver has no cloud.
func metalView(in view: NSView) -> MTKView? {
    if let metal = view as? MTKView { return metal }
    return view.subviews.lazy.compactMap(metalView(in:)).first
}

func turnTheRunLoop(for seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

// MARK: Playing the app

/// The app's end of the mirror, as far as the check needs it: every
/// `watching` is counted (in a file the check reads) and answered with the
/// same state, in the format GlobeMirrorState writes.
final class AppStandIn: NSObject {
    static let answer = #"{"accent":{"hue":0.76,"share":0.5},"activity":0.75,"connected":true,"flurries":[{"hue":0.1,"id":"check-saver-3","ripple":{"from":"item","id":"check-saver-1"},"saturation":0.6}],"items":[{"committed":false,"emphasis":"ripple","form":"large","hue":0.1,"id":"check-saver-1"},{"committed":false,"emphasis":"normal","followers":{"count":2,"hue":0.76},"form":"bead","hue":0.6,"id":"check-saver-2"},{"committed":false,"emphasis":"normal","form":"ring","hue":0.42,"id":"check-saver-4"}],"snowSaturation":0.33,"version":6}"#
    /// What a cloud that took the answer tells assistive technology.
    static let shownAs = "75 percent, 3 files attached"
    let state: Notification.Name
    let countFile: String
    var asked = 0

    init(channel: String, countFile: String) {
        state = Notification.Name("SnowGlobe.screensaver.state." + channel)
        self.countFile = countFile
        super.init()
        // As the app listens: it is not the active application either.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(watched(_:)), name: Notification.Name("SnowGlobe.screensaver.watching." + channel),
            object: nil, suspensionBehavior: .deliverImmediately)
        writeCount()   // the file's appearance says: listening
    }

    func writeCount() {
        try? "\(asked)\n".write(toFile: countFile, atomically: true, encoding: .utf8)
    }

    @objc func watched(_ notification: Notification) {
        asked += 1
        writeCount()
        DistributedNotificationCenter.default().postNotificationName(state, object: Self.answer, userInfo: nil, deliverImmediately: true)
    }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--play-the-app" {
    let application = NSApplication.shared
    application.setActivationPolicy(.prohibited)
    let standIn = AppStandIn(channel: CommandLine.arguments[2], countFile: CommandLine.arguments[3])
    // scripts/check-saver.sh ends it; should that script be killed outright, it ends by itself.
    DispatchQueue.main.asyncAfter(deadline: .now() + 300) { exit(0) }
    withExtendedLifetime(standIn) { application.run() }
    exit(0)
}

/// The file in which the stand-in for the app counts the questions, when
/// scripts/check-saver.sh started one; and how many it has counted.
let askedFile = ProcessInfo.processInfo.environment["SNOWGLOBE_MIRROR_CHANNEL"] == nil
    ? nil : ProcessInfo.processInfo.environment["CHECK_SAVER_ASKED_FILE"]
// Run by hand, without scripts/check-saver.sh: the screen saver inside must
// still not ask the real app. It gets a channel of this run's own, on which
// nobody answers (the bundle reads the environment when it is loaded, below).
if ProcessInfo.processInfo.environment["SNOWGLOBE_MIRROR_CHANNEL"] == nil {
    setenv("SNOWGLOBE_MIRROR_CHANNEL", "check-alone-\(getpid())", 1)
}
func timesAsked() -> Int {
    guard let askedFile, let text = try? String(contentsOfFile: askedFile, encoding: .utf8),
          let count = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { fail("the stand-in for the app left no count of the questions") }
    return count
}

guard (2...3).contains(CommandLine.arguments.count) else { fail("usage: check-saver <path to Snow Globe.saver> [file to read from inside a sandbox]") }
let path = CommandLine.arguments[1]
var notes: [String] = []

if CommandLine.arguments.count == 3 {
    // Inside the sandbox: what the screen saver's look file depends on.
    let probe = CommandLine.arguments[2]
    let usualHome = NSHomeDirectory()
    guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { fail("the password database gives no home folder") }
    let realHome = String(cString: directory)
    guard usualHome != realHome, usualHome.contains("/Library/Containers/") else {
        fail("this is not running in a sandbox: the usual home folder is \(usualHome)")
    }
    // Read as the screen saver reads its look file (SmallFile.swift): no link
    // followed, no waiting, the size asked of the open file, a bounded read.
    let descriptor = open(probe, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { fail("a file outside the sandbox's container could not be opened by its full path: \(probe)") }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 65_536 else {
        fail("the file outside the sandbox's container is not a small regular file: \(probe)")
    }
    guard let data = try? handle.read(upToCount: 65_537), data.count <= 65_536,
          String(decoding: data, as: UTF8.self).contains("check-saver probe") else {
        fail("a file outside the sandbox's container could not be read by its full path: \(probe)")
    }
    guard FileManager.default.createFile(atPath: (probe as NSString).deletingLastPathComponent + "/check-saver-must-not-exist", contents: Data()) == false else {
        fail("the sandbox let a file be written outside its container; this is not the host's sandbox")
    }
    notes.append("in a sandbox (the usual home is the container; a file outside it was read by its full path; writing outside it was refused)")
}

guard let bundle = Bundle(path: path) else { fail("no bundle at \(path)") }
guard let principal = bundle.object(forInfoDictionaryKey: "NSPrincipalClass") as? String else { fail("the Info.plist names no principal class") }
do { try bundle.loadAndReturnError() } catch { fail("the bundle does not load: \(error.localizedDescription)") }
guard let type = bundle.principalClass as? ScreenSaverView.Type else { fail("the principal class \(principal) is missing or is not a ScreenSaverView") }

let application = NSApplication.shared
application.setActivationPolicy(.prohibited)   // no Dock icon, never active, nothing on screen

let frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
guard let view = type.init(frame: frame, isPreview: false) else { fail("\(principal) could not be made") }
guard metalView(in: view) == nil else { fail("the view made its cloud before it was started") }
let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
window.isReleasedWhenClosed = false
window.contentView?.addSubview(view)
turnTheRunLoop(for: 0.2)
guard metalView(in: view) == nil else { fail("the view made its cloud before it was started") }

view.startAnimation()
turnTheRunLoop(for: 1.0)
guard let metal = metalView(in: view) else { fail("starting made no cloud") }
guard metal.device != nil, metal.delegate != nil else {
    fail("the renderer did not start: the compiled shaders were not found inside the bundle, or Metal refused them here")
}
guard metal.frame.size == frame.size else { fail("the cloud does not fill the view: \(metal.frame.size)") }
// The globe stops by itself while the display sleeps; only an awake display can show that it draws.
let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
guard metal.isPaused == asleep else { fail(asleep ? "the cloud draws although the display sleeps" : "the started cloud is not drawing") }
if asleep { notes.append("the display is asleep, so the cloud was rightly not drawing") }
if !asleep {
    // One frame through the real drawing path, if a window that is not on screen can be drawn to at all.
    if metal.currentDrawable != nil {
        metal.draw()
        notes.append("a frame was drawn")
    } else {
        notes.append("no frame could be drawn in a window that is not on screen")
    }
    turnTheRunLoop(for: 0.3)
}

// What it shows: what the app's globe shows (here, what the stand-in answers).
if askedFile != nil {
    guard timesAsked() >= 1 else { fail("the started screen saver did not ask the app what its globe shows (or the question did not arrive)") }
    guard let cloud = metal.superview, let shown = cloud.accessibilityValue() as? String else { fail("the cloud says nothing of what it shows") }
    guard shown == AppStandIn.shownAs else {
        fail("the cloud does not show what the app answered: it shows \"\(shown)\", not \"\(AppStandIn.shownAs)\"")
    }
    notes.append("the screen saver asked what the app's globe shows and showed the answer")
} else {
    notes.append("what the screen saver shows was not checked (scripts/check-saver.sh starts the stand-in for the app that this needs)")
}

// The end of a session: frozen at once, freed a moment later, and the app is
// asked nothing more.
view.stopAnimation()
guard metal.isPaused else { fail("the cloud went on drawing after the stop") }
turnTheRunLoop(for: 0.3)
let askedByTheEnd = askedFile == nil ? 0 : timesAsked()
turnTheRunLoop(for: 2.7)
guard metalView(in: view) == nil, metal.delegate == nil else { fail("the cloud was not freed after the session ended") }
if askedFile != nil {
    guard timesAsked() == askedByTheEnd else { fail("the screen saver went on asking the app after its session had ended") }
}

// Started again, as the system does for a later session, then taken out of
// its window without any stop at all.
view.startAnimation()
turnTheRunLoop(for: 0.6)
guard let second = metalView(in: view), second !== metal, second.delegate != nil else { fail("a second start made no new cloud") }
if askedFile != nil {
    guard timesAsked() > askedByTheEnd else { fail("a new session did not ask the app again") }
    guard second.superview?.accessibilityValue() as? String == AppStandIn.shownAs else { fail("the second cloud does not show what the app answered") }
    notes.append("it asked nothing after the session ended, and again at the next")
}
view.removeFromSuperview()
guard metalView(in: view) == nil, second.isPaused, second.delegate == nil else { fail("a view taken out of its window kept its cloud") }

let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
print("check-saver: OK: \(principal) from \(bundle.bundleIdentifier ?? "?") \(version) (\(build)) loads, makes its cloud with a working renderer, and lets go"
      + (notes.isEmpty ? "" : "; " + notes.joined(separator: "; ")))
