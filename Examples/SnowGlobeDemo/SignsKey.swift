// The key to what Claude's particles in the globe say, and the switch that
// makes them differ in shape as well as in color.

import SwiftUI

/// One of the three signs a Claude session gives in the globe.
enum Sign: CaseIterable, Identifiable {
    case working, needsYou, finished
    var id: Self { self }

    /// As the summary line names it.
    var name: String {
        switch self {
        case .working: return "Working"
        case .needsYou: return "Needs you"
        case .finished: return "Finished"
        }
    }

    /// The hue the globe gives it.
    var hue: Float {
        switch self {
        case .working: return ClaudeLook.workingHue
        case .needsYou: return ClaudeLook.needsYouHue
        case .finished: return ClaudeLook.finishedHue
        }
    }

    /// The color of its glyph, in its hue. Dark: as the globe shows it, a
    /// bead in the shader's own lighter, brighter shade for beads (its bead
    /// saturation and gain), a large particle as its body reads in the
    /// globe's frames, where the mint shows brighter than the amber. Light:
    /// the globe's pigment for a large particle at `lightValue`, and for a
    /// bead the shader's darker bead pigment.
    func color(dark: Bool) -> Color {
        switch (self, dark) {
        case (.working, true): return Self.shade(hue: hue, saturation: 0.70, value: 1.15)
        case (.needsYou, true): return Self.shade(hue: hue, saturation: 0.68, value: 0.89)
        case (.finished, true): return Self.shade(hue: hue, saturation: 0.68, value: 0.96)
        case (.working, false): return Self.shade(hue: hue, saturation: 1, value: 0.55 * Self.lightValue)
        case (.needsYou, false), (.finished, false): return Self.shade(hue: hue, saturation: 1, value: Self.lightValue)
        }
    }

    /// The light appearance's value, within what the globe gives a large
    /// particle's pigment (0.62 to 0.86): the lightest at which the open ring
    /// and the ripple's ring still read on the pale controls at 14 points and
    /// one pixel to the point.
    static let lightValue = 0.74

    /// A hue, saturation and value as the globe's shader makes a color, in
    /// linear light, given as Display P3 (which encodes as sRGB does).
    private static func shade(hue: Float, saturation: Double, value: Double) -> Color {
        let h = Double(hue)
        let channels = [0.0, 2.0 / 3.0, 1.0 / 3.0].map { offset -> Double in
            let full = min(1, max(0, abs((h + offset).truncatingRemainder(dividingBy: 1) * 6 - 3) - 1))
            let linear = min(1, value * (1 + (full - 1) * saturation))
            return linear <= 0.0031308 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055
        }
        return Color(.displayP3, red: channels[0], green: channels[1], blue: channels[2])
    }

    /// The key's help: what the row does not show, for the mode in force.
    static func help(differentiatingWithoutColor: Bool) -> String {
        differentiatingWithoutColor
            ? "Working: a small bead. Needs you: solid, with a ripple. Finished: an open ring. The harder Claude works, the more snow flies. After a change, one wide ripple leaves the session's particle, or the middle of the globe. A session's sub-agents at work are small dots behind its particle, up to four."
            : "Working: a small blue bead. Needs you: amber, pulsing. Finished: mint, steady. The harder Claude works, the more snow flies. For a few seconds after a change, flecks of snow take its color. Violet in the crossing rings: sub-agents at work."
    }

    static let switchHelp = "Show what the globe says by shape as well as color: a session that needs you sends out a ripple, one that has finished is an open ring, a change sends one wide ripple, and sub-agents are dots behind their session's particle. The colors stay. Follows the setting of the same name in System Settings › Accessibility › Display until you change it here."
}

/// A sign drawn still in a square box. A large disc's radius is 0.27 of the
/// box, so that the ripple's ring (1.7 radii) fits inside it.
struct SignGlyph: View {
    let sign: Sign
    let differentiatesWithoutColor: Bool
    var box: CGFloat = 14
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = box * 0.27
            let color = sign.color(dark: scheme == .dark)
            func circle(_ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius))
            }
            switch (sign, differentiatesWithoutColor) {
            case (.working, _):
                // A bead: 0.55 of a large particle's width.
                context.fill(circle(r * 0.55), with: .color(color))
            case (.needsYou, false), (.finished, false):
                context.fill(circle(r), with: .color(color))
            case (.needsYou, true):
                context.fill(circle(r), with: .color(color))
                context.stroke(circle(r * 1.7), with: .color(color), lineWidth: max(1, box / 16))
            case (.finished, true):
                // The band from 0.62 to 1.0 of the radius, the middle clear.
                context.stroke(circle(r * 0.81), with: .color(color), lineWidth: r * 0.38)
            }
        }
        .frame(width: box, height: box)
        .accessibilityHidden(true)
    }
}

/// Under Claude's summary line: the three signs, each a glyph and its name,
/// and at the row's end the switch to differentiate them without color. The
/// switch takes a row of its own where the row does not fit.
struct SignsKey: View {
    @Binding var differentiatesWithoutColor: Bool
    let secondary: Color

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                signs
                Spacer(minLength: 12)
                toggle.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                signs
                toggle
            }
        }
    }

    private var signs: some View {
        let help = Sign.help(differentiatingWithoutColor: differentiatesWithoutColor)
        return HStack(spacing: 14) {
            ForEach(Sign.allCases) { sign in
                HStack(spacing: 5) {
                    SignGlyph(sign: sign, differentiatesWithoutColor: differentiatesWithoutColor)
                    Text(sign.name).font(.system(size: 11)).foregroundStyle(secondary)
                }
            }
        }
        .help(help)
        // VoiceOver reads the key as the help's words, not as three names
        // without the shapes they stand for.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(help))
    }

    private var toggle: some View {
        Toggle("Differentiate without color", isOn: $differentiatesWithoutColor)
            .toggleStyle(.switch).controlSize(.small)
            .font(.system(size: 11, weight: .medium))
            .help(Sign.switchHelp)
    }
}
