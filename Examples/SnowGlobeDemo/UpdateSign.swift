// What the app follows of Sparkle's update sessions: whether an update is
// open, and its own sign that one is waiting.

import AppKit

/// Sparkle's session with an update, as Sparkle reports it to the app: from
/// its word that it will show an update, found by its own check or by one the
/// person asked for, until the session ends, the update is open.
///
/// While an update is open, the window the person wants is Sparkle's, the
/// update's or, during a download or an installation, its status window, so a
/// reopen of the app (a click on its Dock icon or on its notification) brings
/// that window forward rather than the controls.
struct UpdateSession: Equatable {
    /// The sign for an update in this session that Sparkle found by itself
    /// and the person has not yet seen.
    private(set) var sign = UpdateSign()
    private(set) var isUpdateOpen = false

    /// What the app does when macOS asks it to reopen.
    enum ReopenAnswer {
        case bringUpdateForward
        case showControls
    }

    /// Sparkle is about to show an update.
    mutating func updateFound(displayVersion: String, userInitiated: Bool) {
        isUpdateOpen = true
        sign.updateFound(displayVersion: displayVersion, userInitiated: userInitiated)
    }

    /// The person has seen the update; it stays open until the session ends.
    mutating func updateSeen() {
        sign.updateNoLongerWaits()
    }

    /// The session ended: the update was installed, skipped, put off or
    /// closed, or it failed.
    mutating func sessionFinished() {
        isUpdateOpen = false
        sign.updateNoLongerWaits()
    }

    var reopenAnswer: ReopenAnswer { isUpdateOpen ? .bringUpdateForward : .showControls }
}

/// An update that Sparkle found by itself and the person has not yet seen.
///
/// Sparkle holds back an update that its scheduled check finds until the app
/// is active, and with only the floating globe on screen Snow Globe almost
/// never is; without a Dock icon, Sparkle puts its window up at once, but
/// behind other apps' windows. Either way the update waits until the person
/// turns to it, and meanwhile the app shows a sign of its own: a first line
/// in each of its menus (the globe's, the snowflake's and the Dock icon's), a
/// badge on the Dock icon and a dot on the snowflake where each is shown, and
/// one notification. An update found by a check the person asked for is
/// shown by Sparkle at once, in front, and needs no sign.
struct UpdateSign: Equatable {
    /// The display version of the update that waits, or nil.
    private(set) var waitingVersion: String?

    /// The identifier of the one notification about a waiting update.
    static let notificationIdentifier = "update-waiting"
    static let notificationTitle = "Snow Globe"

    /// Sparkle is about to show an update, found by its own check or by one
    /// the person asked for. A newer update found while one waits takes its
    /// place.
    mutating func updateFound(displayVersion: String, userInitiated: Bool) {
        guard !userInitiated else { return }
        waitingVersion = displayVersion
    }

    /// The person has seen the update, or Sparkle's session for it ended.
    mutating func updateNoLongerWaits() {
        waitingVersion = nil
    }

    var isWaiting: Bool { waitingVersion != nil }

    /// The first line of the app's menus while an update waits.
    var menuTitle: String? { waitingVersion.map { "Update to Snow Globe \($0)…" } }

    /// The notification's text while an update waits.
    var notificationBody: String? { waitingVersion.map { "Snow Globe \($0) is available." } }

    /// The badge on the Dock icon while an update waits: macOS's own, drawn
    /// by the Dock as it draws every app's.
    var dockBadgeLabel: String? { isWaiting ? "1" : nil }

    /// The snowflake's image in the menu bar, with a dot while an update
    /// waits.
    var statusImage: NSImage? {
        isWaiting ? Self.snowflakeWithDot() : NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Snow Globe")
    }

    /// The dot, in points: its diameter, its center in an 18-point box with
    /// the snowflake centered in it (from the lower left), and the space
    /// cleared of the snowflake around it, so that it reads as a dot of its
    /// own rather than a part of the flake.
    static let dotDiameter: CGFloat = 5
    static let dotCenterInBox = NSPoint(x: 15, y: 15)
    static let boxSide: CGFloat = 18
    static let dotClearance: CGFloat = 1

    /// The snowflake at its own size with the dot at its upper right, as one
    /// template image, so that the menu bar colors and highlights both alike.
    ///
    /// The dot reaches beyond the snowflake's own box, so the image is wider
    /// and taller than the snowflake by that much on every side, which keeps
    /// the snowflake centered where it is without the dot. Its alignment rect
    /// is the box the menu bar lays the plain snowflake out by (the symbol's
    /// full width, its own alignment height), so that the item keeps its
    /// width and its neighbors do not move when the dot comes and goes.
    private static func snowflakeWithDot() -> NSImage? {
        guard let flake = NSImage(systemSymbolName: "snowflake", accessibilityDescription: nil) else { return nil }
        let flakeSize = flake.size
        let radius = dotDiameter / 2
        let centerOnFlake = NSPoint(x: dotCenterInBox.x - (boxSide - flakeSize.width) / 2,
                                    y: dotCenterInBox.y - (boxSide - flakeSize.height) / 2)
        let margin = NSSize(width: max(0, centerOnFlake.x + radius - flakeSize.width),
                            height: max(0, centerOnFlake.y + radius - flakeSize.height))
        let size = NSSize(width: flakeSize.width + 2 * margin.width, height: flakeSize.height + 2 * margin.height)
        let center = NSPoint(x: centerOnFlake.x + margin.width, y: centerOnFlake.y + margin.height)
        let image = NSImage(size: size, flipped: false) { _ in
            let cleared = radius + dotClearance
            NSGraphicsContext.saveGraphicsState()
            let outsideDot = NSBezierPath(rect: NSRect(origin: .zero, size: size))
            outsideDot.append(NSBezierPath(ovalIn: NSRect(x: center.x - cleared, y: center.y - cleared,
                                                          width: 2 * cleared, height: 2 * cleared)))
            outsideDot.windingRule = .evenOdd
            outsideDot.addClip()
            flake.draw(in: NSRect(origin: NSPoint(x: margin.width, y: margin.height), size: flakeSize))
            NSGraphicsContext.restoreGraphicsState()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: dotDiameter, height: dotDiameter)).fill()
            return true
        }
        image.alignmentRect = NSRect(x: margin.width, y: margin.height + flake.alignmentRect.minY,
                                     width: flakeSize.width, height: flake.alignmentRect.height)
        image.isTemplate = true
        image.accessibilityDescription = "Snow Globe, update available"
        return image
    }
}
