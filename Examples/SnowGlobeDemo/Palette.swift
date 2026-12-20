import SwiftUI

/// The colors of the app's own windows, the controls and the welcome,
/// in the dark or the light appearance.
struct Palette {
    let dark: Bool

    /// The windows' background.
    var background: Color {
        dark ? Color(red: 0.021, green: 0.029, blue: 0.049) : Color(red: 0.94, green: 0.945, blue: 0.955)
    }
    /// Text and symbols.
    var foreground: Color { dark ? Color(white: 0.92) : Color(white: 0.16) }
    /// Labels and lesser text.
    var secondary: Color { foreground.opacity(dark ? 0.43 : 0.48) }
    /// The sliders' tint.
    var tint: Color { dark ? Color(red: 0.60, green: 0.77, blue: 0.85) : Color(red: 0.28, green: 0.47, blue: 0.67) }
}
