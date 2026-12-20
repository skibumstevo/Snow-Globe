/// A share of the activity marked as being of a second kind, shown in a hue
/// of its own. The snow circulates in a main ring and, as the activity grows,
/// in up to four crossing rings. The crossing rings that carry the accent's
/// share, counted from the last one to appear, show part of their grains in
/// a pale shade of its hue; the main ring never does. With a share of 0, or
/// at an activity too low for crossing rings, nothing shows. Pass the accent
/// as it is on every update, and nil when there is none; a change of the
/// share eases in over about a second.
public struct SnowGlobeAccent: Hashable, Sendable {
    /// The color the marked grains take, 0 to 1 around the color wheel.
    public var hue: Float
    /// The share of the activity it marks, from 0 to 1.
    public var share: Float

    public init(hue: Float, share: Float) {
        self.hue = hue
        self.share = share
    }
}
