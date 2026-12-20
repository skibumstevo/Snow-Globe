// Snow Globe as a macOS screen saver: the snow alone, filling the screen, with
// no glass and no edge (the library's cloud presentation).
//
// macOS loads the bundle into a sandboxed helper process of its own
// (legacyScreenSaver) and makes one view per screen. How that host behaves
// is not documented; what screen saver authors report for macOS 14 to 27,
// and what the code does about it, is noted where the code answers it,
// mostly in CloudStage. This view holds nothing heavy: it passes the
// system's calls on to a CloudStage.
//
// The helper process is never ended from here. Ending it on "willstop" is
// the usual remedy for views piling up, but on macOS 27 it raced the lock
// screen and on macOS 26 it left some users with a black screen.
//
// It reads one file, the look the app saved (ScreenSaverSettings), writes
// nothing, does not read Claude, and shows what the app tells it
// (GlobeMirror). See Privacy in the README.

import ScreenSaver

/// The principal class named in the bundle's Info.plist. The Objective-C name
/// is fixed here because that is the name macOS looks up, and every screen
/// saver on the Mac shares one process: it must not collide with another's.
@objc(SnowGlobeScreenSaverView)
final class SnowGlobeScreenSaverView: ScreenSaverView {
    private let stage = CloudStage(frame: .zero)

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        // The cloud draws by itself at the display's pace; the system's
        // animation timer is not used, so ask for it rarely.
        animationTimeInterval = 1
        // The stage needs the preview flag to know when to ignore the
        // system's notices that a session is over.
        stage.previewFlag = isPreview
        stage.frame = bounds
        stage.autoresizingMask = [.width, .height]
        addSubview(stage)
    }

    override var isOpaque: Bool { true }
    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }

    override func draw(_ rect: NSRect) {
        NSColor.black.setFill()
        rect.fill()
    }

    /// The cloud draws itself; nothing to do per frame.
    override func animateOneFrame() {}

    override func startAnimation() {
        super.startAnimation()
        stage.sessionStarted()
    }

    override func stopAnimation() {
        super.stopAnimation()
        stage.sessionEnded()
    }
}
