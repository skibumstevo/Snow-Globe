#if os(macOS)
import AppKit

/// One display: its whole frame and its visible frame (without the menu bar
/// and Dock), in AppKit's global coordinates.
struct GlobeScreen: Equatable {
    var frame: NSRect
    var visibleFrame: NSRect
}

/// The way back from the center: where the globe was before a double-click
/// took it there, and the size it had.
struct GlobeEarlierPlace: Equatable, Codable {
    var home: GlobeHome
    /// The size as asked for, not the window's frame, which is rounded to
    /// whole points. Kept also when the double-click left the size as it
    /// was, so that a size changed while the globe is out is put back.
    var size: CGFloat
}

/// The floating panel's home: a center, and the panel's side when the home
/// was set. It is set at the first showing, by a drag that moved the panel
/// and by a double-click; nothing else moves it.
struct GlobeHome: Equatable, Codable {
    var center: NSPoint
    var side: CGFloat

    /// The home of a panel whose frame is `frame`: its center and side.
    init(frame: NSRect) {
        center = NSPoint(x: frame.midX, y: frame.midY)
        side = frame.width
    }

    init(center: NSPoint, side: CGFloat) {
        self.center = center
        self.side = side
    }

    /// The panel's frame at the side it had when this home was set.
    var frame: NSRect { Self.square(around: center, side: side) }

    static func square(around center: NSPoint, side: CGFloat) -> NSRect {
        NSRect(x: center.x - side/2, y: center.y - side/2, width: side, height: side)
    }

    /// `frame` moved the least distance that puts it inside `bounds` (to its
    /// top or right edge when it is larger than `bounds`).
    static func place(_ frame: NSRect, inside bounds: NSRect) -> NSRect {
        var placed = frame
        placed.origin.x = min(bounds.maxX - frame.width, max(bounds.minX, frame.origin.x))
        placed.origin.y = min(bounds.maxY - frame.height, max(bounds.minY, frame.origin.y))
        return placed
    }

    /// The screen whose frame holds the center; when none does (a display was
    /// unplugged), the nearest one.
    func screen(among screens: [GlobeScreen]) -> GlobeScreen? {
        screens.first { $0.frame.contains(center) } ?? screens.min { distance(to: $0.frame) < distance(to: $1.frame) }
    }

    /// The panel's frame at `side`: the square centered on the home, moved the
    /// least distance that keeps it inside the visible frame of the home's
    /// screen. It is a function of the home, the side and the screens alone,
    /// so a globe that grew and shifted inward from an edge comes back to
    /// exactly its spot. A home set with the globe reaching past the visible
    /// frame (dropped against an edge or over the menu bar) may reach as far
    /// at any size. A home on no screen gets no such allowance, and is kept,
    /// so the globe goes back when the display does.
    func frame(side: CGFloat, screens: [GlobeScreen]) -> NSRect {
        let square = Self.square(around: center, side: side)
        guard let screen = screen(among: screens) else { return square }
        let onIt = screen.frame.contains(center)
        return Self.place(square, inside: onIt ? screen.visibleFrame.union(frame) : screen.visibleFrame)
    }

    private func distance(to rect: NSRect) -> CGFloat {
        let dx = max(rect.minX - center.x, 0, center.x - rect.maxX)
        let dy = max(rect.minY - center.y, 0, center.y - rect.maxY)
        return hypot(dx, dy)
    }
}

/// What a panel saves of its place, as one coded value: its home, and the
/// way back from the center while there is one.
struct GlobeSavedPlace: Equatable, Codable {
    var home: GlobeHome
    var wayBack: GlobeEarlierPlace?

    /// The place saved under `key` in `defaults`, if a well-formed one is there.
    static func read(from key: String, in defaults: UserDefaults) -> GlobeSavedPlace? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return (try? JSONDecoder().decode(GlobeSavedPlace.self, from: data))?.checked
    }

    func write(to key: String, in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) }
    }

    /// Nil without a home of positive side; a way back without one is dropped.
    /// Every size is brought into the panel's range, as a hand-edited one may not be.
    private var checked: GlobeSavedPlace? {
        guard home.side > 0 else { return nil }
        let home = GlobeHome(center: home.center, side: FloatingSnowGlobePanel.side(for: home.side))
        guard let back = wayBack, back.home.side > 0, back.size > 0 else { return GlobeSavedPlace(home: home, wayBack: nil) }
        return GlobeSavedPlace(home: home,
                               wayBack: GlobeEarlierPlace(home: GlobeHome(center: back.home.center,
                                                                          side: FloatingSnowGlobePanel.side(for: back.home.side)),
                                                          size: FloatingSnowGlobePanel.side(for: back.size)))
    }
}
#endif
