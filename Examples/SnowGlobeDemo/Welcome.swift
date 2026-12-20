// The welcome: three pages in one window. What the globe shows, with the
// switch to differentiate without color; how to move and size it; and two
// options, Open at login and desktop refraction. It opens by itself beside the
// floating globe at a first launch, at the page it was on after a quit while
// it was open, and from the snowflake's menu at any time.

import CoreGraphics
import SnowGlobe
import SwiftUI

/// The welcome's words that change, and its place on screen.
enum Welcome {
    /// The window's width, in points.
    static let width: CGFloat = 380
    /// The room between the window and the floating globe, in points.
    static let gap: CGFloat = 24

    /// What follows "Right now:" while the globe does not follow Claude.
    static let notFollowing = "not following Claude Code. Choose Claude under ❄ in the menu bar."

    /// What follows "Right now:": what `claude` says while it is followed
    /// (the summary the controls and the menu show), else `notFollowing`.
    @MainActor static func rightNow(_ claude: ClaudeActivityMonitor?) -> String {
        claude?.state.summary ?? notFollowing
    }

    /// The welcome window's level: above other apps' windows while the guide
    /// to Screen Recording shows (the person works in System Settings then),
    /// an ordinary window otherwise.
    static func level(page: Int, refraction: RefractionRowState) -> NSWindow.Level {
        page == WelcomePager.optionsPage && refraction == .guide ? .floating : .normal
    }

    /// Where the welcome's window opens, a window of `size` (it is made no
    /// taller than the frame it is put in).
    ///
    /// Beside the floating `globe`, to its left with `gap` between them and
    /// its vertical middle on the globe's, or to its right where there is
    /// no room on the left inside the visible frame of the globe's screen.
    /// Where there is room on neither side, or there is no globe floating on
    /// a screen, centered on the main screen's visible frame. Always wholly
    /// inside the visible frame it is put in.
    static func frame(size: NSSize, beside globe: (frame: NSRect, visibleFrame: NSRect)?,
                      mainVisibleFrame: NSRect) -> NSRect {
        func inside(_ visible: NSRect, x: CGFloat, middleY: CGFloat) -> NSRect {
            let height = min(size.height, visible.height)
            let y = min(visible.maxY - height, max(visible.minY, middleY - height / 2))
            return NSRect(x: min(visible.maxX - size.width, max(visible.minX, x)), y: y, width: size.width, height: height)
        }
        if let globe {
            let visible = globe.visibleFrame
            let left = globe.frame.minX - gap - size.width
            if left >= visible.minX { return inside(visible, x: left, middleY: globe.frame.midY) }
            let right = globe.frame.maxX + gap
            if right + size.width <= visible.maxX { return inside(visible, x: right, middleY: globe.frame.midY) }
        }
        return inside(mainVisibleFrame, x: mainVisibleFrame.midX - size.width / 2, middleY: mainVisibleFrame.midY)
    }

    /// The welcome's window `frame` made `height` high (as the pages change),
    /// its top edge kept, made no taller than `visible` and moved up as far
    /// as needed to stay inside it.
    static func frame(_ frame: NSRect, resizedTo height: CGFloat, in visible: NSRect) -> NSRect {
        let height = min(height, visible.height)
        let y = min(visible.maxY - height, max(visible.minY, frame.maxY - height))
        return NSRect(x: frame.minX, y: y, width: frame.width, height: height)
    }
}

/// The welcome's page, remembered for as long as the welcome is open.
///
/// Opening the welcome and turning its pages write the page down; only the
/// person's own closing (Done, the close button, Escape, Close in the Window
/// menu) forgets it. The app's quitting, whoever quits it (the person, macOS
/// after a change of Screen Recording access, a restart of the Mac, a crash),
/// leaves it written, so the next start opens the welcome at that page.
@MainActor
final class WelcomePager: ObservableObject {
    /// The key of the remembered page in the defaults.
    nonisolated static let key = "WelcomePage"
    nonisolated static let pageCount = 3
    /// The page with the two options.
    nonisolated static let optionsPage = 3

    /// The page shown.
    @Published private(set) var page = 1
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The page the welcome was on when the app last quit with it open, if
    /// it did.
    static func rememberedPage(in defaults: UserDefaults = .standard) -> Int? {
        guard let page = defaults.object(forKey: key) as? Int, (1...pageCount).contains(page) else { return nil }
        return page
    }

    /// Writes down that the welcome is open at `page`.
    static func remember(_ page: Int, in defaults: UserDefaults = .standard) {
        defaults.set(page, forKey: key)
    }

    /// The welcome opens at `page`.
    func open(at page: Int) {
        turn(to: page)
    }

    /// To `page`, if there is such a page (a dot, Continue, Back).
    func turn(to page: Int) {
        guard (1...Self.pageCount).contains(page) else { return }
        if page != self.page { self.page = page }
        Self.remember(page, in: defaults)
    }

    func next() { turn(to: page + 1) }
    func back() { turn(to: page - 1) }

    /// The person closed the welcome: it is not opened again at the next
    /// start.
    func closedByPerson() {
        defaults.removeObject(forKey: Self.key)
    }
}

/// The welcome window, its own delegate. Escape closes it as the close
/// button does. The person's closing (the close button, Done, Escape, Close
/// in the Window menu) asks `windowShouldClose` first; the app's quitting
/// closes no window that way.
final class WelcomeWindow: NSWindow, NSWindowDelegate {
    /// Called when the person closes the window, before it closes.
    var closedByPerson: (() -> Void)?

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType,
                  defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        delegate = self
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        closedByPerson?()
        return true
    }
}

// MARK: - Screen Recording

/// Whether macOS gives Snow Globe access to Screen Recording, and whether
/// the person asked for it in the welcome. Checking never makes macOS ask;
/// only `enable()` does.
@MainActor
final class ScreenRecordingAccess: ObservableObject {
    @Published private(set) var isAllowed: Bool
    /// Enable… was pressed in the welcome since it opened.
    @Published private(set) var asked = false
    private let check: () -> Bool
    private let ask: () -> Void

    /// - Parameters:
    ///   - check: Whether access is given, without a question to the person.
    ///   - ask: Asks macOS for access, and opens System Settings where macOS
    ///     will not ask (the capture's `enable()`).
    init(check: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() }, ask: @escaping () -> Void) {
        self.check = check
        self.ask = ask
        isAllowed = check()
    }

    /// Enable… and Open System Settings.
    func enable() {
        asked = true
        ask()
        refresh()
    }

    /// Checks again: when the app becomes active, and when the capture's
    /// state changes.
    func refresh() {
        let allowed = check()
        if allowed != isAllowed { isAllowed = allowed }
    }

    /// The welcome opened or was closed.
    func forgetAsking() {
        if asked { asked = false }
    }
}

/// What the desktop refraction row shows.
enum RefractionRowState: Equatable {
    /// Not allowed and not asked: Enable… and what refraction is.
    case offer
    /// Asked, not allowed yet: the steps in System Settings.
    case guide
    /// Allowed: On.
    case on
    /// The capture failed: its own message, and Retry.
    case failed(String)

    static func of(allowed: Bool, asked: Bool, capture: DesktopGlassCapture.State) -> Self {
        if case .failed(let message) = capture { return .failed(message) }
        if allowed { return .on }
        return asked ? .guide : .offer
    }
}

// MARK: - The pages

/// The welcome's three pages, all one height, with the page dots, Back, and
/// Continue or Done. Its colors follow the appearance it is shown in.
struct WelcomePages: View {
    @ObservedObject var model: DemoModel
    @ObservedObject var pager: WelcomePager
    @ObservedObject var login: OpenAtLogin
    @ObservedObject var capture: DesktopGlassCapture
    @ObservedObject var screenRecording: ScreenRecordingAccess
    /// Done: the person closes the welcome.
    let done: () -> Void
    /// Called with the window's level whenever it should change.
    var levelChanged: (NSWindow.Level) -> Void = { _ in }
    @Environment(\.colorScheme) private var scheme

    private var look: WelcomeLook { WelcomeLook(dark: scheme == .dark) }
    private var refraction: RefractionRowState {
        .of(allowed: screenRecording.isAllowed, asked: screenRecording.asked, capture: capture.state)
    }

    var body: some View {
        let look = look
        VStack(alignment: .leading, spacing: 0) {
            OneHeight {
                ForEach(1...WelcomePager.pageCount, id: \.self) { page in
                    let shown = page == pager.page
                    self.page(page, look: look)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .disabled(!shown)
                        .accessibilityHidden(!shown)
                }
            }
            HStack(spacing: 10) {
                PageDots(pager: pager, look: look)
                Spacer()
                if pager.page > 1 {
                    Button("Back") { pager.back() }.controlSize(.large)
                }
                if pager.page < WelcomePager.pageCount {
                    Button("Continue") { pager.next() }.keyboardShortcut(.defaultAction).controlSize(.large)
                } else {
                    Button("Done", action: done).keyboardShortcut(.defaultAction).controlSize(.large)
                }
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, 24).padding(.top, 4).padding(.bottom, 20)
        .frame(width: Welcome.width, alignment: .leading)
        .background(look.background)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenRecording.refresh()
        }
        .onChange(of: capture.state) { screenRecording.refresh() }
        .onChange(of: Welcome.level(page: pager.page, refraction: refraction), initial: true) { _, level in
            levelChanged(level)
        }
    }

    @ViewBuilder private func page(_ page: Int, look: WelcomeLook) -> some View {
        switch page {
        case 1: WhatItShows(model: model, look: look)
        case 2: MoveItSizeIt(look: look)
        default: TwoOptions(login: login, capture: capture, screenRecording: screenRecording, refraction: refraction, look: look)
        }
    }
}

/// Pages laid one over another, all as tall as the tallest at the width
/// given, whatever height is offered: the window keeps one height from page
/// to page. A page that takes all the height it is given (to center what it
/// shows) is measured at its own height.
private struct OneHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for page in subviews {
            page.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// The page dots: one a page, the current one filled; a click on one goes
/// to its page.
private struct PageDots: View {
    @ObservedObject var pager: WelcomePager
    let look: WelcomeLook

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...WelcomePager.pageCount, id: \.self) { page in
                let current = page == pager.page
                Button { pager.turn(to: page) } label: {
                    Circle()
                        .fill(look.foreground.opacity(current ? 0.85 : 0))
                        .overlay(Circle().strokeBorder(look.foreground.opacity(current ? 0.85 : 0.45), lineWidth: 1.2))
                        .frame(width: 8, height: 8)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Page \(page) of \(WelcomePager.pageCount)")
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
        .padding(.leading, -5)
    }
}

private struct PageTitle: View {
    let text: String
    let look: WelcomeLook
    var body: some View {
        Text(text)
            .font(.system(size: 20, weight: .semibold)).foregroundStyle(look.foreground)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Page 1: what the globe shows, the switch to differentiate without color,
/// and what is read.
private struct WhatItShows: View {
    @ObservedObject var model: DemoModel
    let look: WelcomeLook

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(text: "Welcome to Snow Globe", look: look)
            Text("It floats above your windows and shows what Claude Code is doing.")
                .font(.system(size: 13)).foregroundStyle(look.words)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)
            RightNowLine(claude: model.claude, isFollowing: model.monitor != nil, look: look)
                .padding(.top, 12)

            SmallHeading(text: "WHAT IT SHOWS", look: look).padding(.top, 16)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(KeyRow.allCases) { row in
                    KeyRowView(row: row, differentiatesWithoutColor: model.differentiatesWithoutColor, look: look)
                }
            }
            .padding(.top, 10)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Differentiate without color")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(look.foreground)
                    Text(Self.switchLine)
                        .font(.system(size: 11)).foregroundStyle(look.words)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityHidden(true)
                Spacer(minLength: 0)
                Toggle("Differentiate without color", isOn: $model.differentiatesWithoutColor)
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .help(Sign.switchHelp)
                    .accessibilityHint(Self.switchLine)
            }
            .padding(.top, 12)

            Text("Snow Globe sees which Claude Code sessions are open on this Mac and whether they are working. It never reads your conversations, and none of this leaves your Mac.")
                .font(.system(size: 11)).foregroundStyle(look.words)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The line under the switch's name.
    private static let switchLine = "Adds shapes: a ripple for Needs you, an open ring for Finished."
}

/// Page 2: the three gestures, in the middle of the room under the title.
private struct MoveItSizeIt: View {
    let look: WelcomeLook

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(text: "Move it, size it", look: look)
            VStack(spacing: 22) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(GlobeGesture.allCases) { gesture in
                        VStack(spacing: 6) {
                            GestureDrawing(gesture: gesture, look: look, size: 104).accessibilityHidden(true)
                            Text(gesture.words)
                                .font(.system(size: 12)).foregroundStyle(look.words)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                    }
                }
                Text("Try them now. The globe is right there.")
                    .font(.system(size: 13)).foregroundStyle(look.foreground)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Page 3: Open at login and desktop refraction, both off until the person
/// switches them on.
private struct TwoOptions: View {
    @ObservedObject var login: OpenAtLogin
    @ObservedObject var capture: DesktopGlassCapture
    @ObservedObject var screenRecording: ScreenRecordingAccess
    let refraction: RefractionRowState
    let look: WelcomeLook

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(text: "Two options", look: look)
            Text("Both are optional. The globe works without them.")
                .font(.system(size: 12)).foregroundStyle(look.words)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            LoginRow(login: login, look: look).padding(.top, 16)
            RefractionRow(state: refraction, enable: { screenRecording.enable() }, look: look).padding(.top, 14)
            withSnowflake("Everything else is under ❄ in the menu bar.")
                .font(.system(size: 13)).foregroundStyle(look.foreground)
                .padding(.top, 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row of page 3: the name with the control at the right end of its
/// line, and under them, across the row's whole width, what it does.
private struct OptionRow<Below: View, Control: View>: View {
    let name: String
    let look: WelcomeLook
    @ViewBuilder let below: Below
    @ViewBuilder let control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(look.foreground)
                Spacer(minLength: 0)
                control
            }
            below
        }
    }
}

private struct OptionLine: View {
    let text: String
    let look: WelcomeLook
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(look.words)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Open at login: the switch, and what the system answered, as the
/// controls show it.
private struct LoginRow: View {
    @ObservedObject var login: OpenAtLogin
    let look: WelcomeLook

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            OptionRow(name: "Open at login", look: look) {
                OptionLine(text: "Starts Snow Globe when you log in, so the globe is always there.", look: look)
            } control: {
                Toggle("Open at login", isOn: Binding(get: { login.isOn }, set: { login.set($0) }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            if let error = login.error {
                Text(error).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if login.status == .requiresApproval {
                HStack(spacing: 8) {
                    Text(OpenAtLogin.waitingLine)
                        .font(.system(size: 11)).foregroundStyle(look.foreground.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Login Items") { login.openLoginItems() }.controlSize(.small)
                }
            }
        }
    }
}

/// Desktop refraction, in the state the row is in.
private struct RefractionRow: View {
    let state: RefractionRowState
    let enable: () -> Void
    let look: WelcomeLook

    var body: some View {
        switch state {
        case .offer:
            OptionRow(name: "Desktop refraction", look: look) {
                OptionLine(text: "The glass bends the desktop behind the globe, like real glass. It needs Screen Recording permission, and macOS shows a purple icon in the menu bar while it runs.\nNothing is saved or sent.", look: look)
            } control: {
                Button("Enable…", action: enable).controlSize(.small)
            }
        case .guide:
            VStack(alignment: .leading, spacing: 8) {
                OptionRow(name: "Desktop refraction", look: look) {
                    OptionLine(text: "macOS asks, and System Settings opens.", look: look)
                } control: {
                    EmptyView()
                }
                VStack(alignment: .leading, spacing: 5) {
                    GuideStep(number: 1, text: "Switch on Snow Globe in the list.", look: look)
                    GuideStep(number: 2, text: "Choose Quit & Reopen.", look: look)
                }
                OptionLine(text: "Snow Globe comes back to this page.", look: look)
                Button("Open System Settings", action: enable).controlSize(.small)
            }
        case .on:
            OptionRow(name: "Desktop refraction", look: look) {
                OptionLine(text: "On. The purple icon in the menu bar shows that it runs. To stop it, switch Snow Globe off in System Settings.", look: look)
            } control: {
                Text("On").font(.system(size: 11, weight: .medium)).foregroundStyle(look.secondary)
            }
        case .failed(let message):
            OptionRow(name: "Desktop refraction", look: look) {
                OptionLine(text: message, look: look)
            } control: {
                Button("Retry", action: enable).controlSize(.small)
            }
        }
    }
}

/// One step of the guide: its number, small and quiet, and what to do.
private struct GuideStep: View {
    let number: Int
    let text: String
    let look: WelcomeLook

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                .foregroundStyle(look.foreground.opacity(0.8))
                .frame(width: 16, height: 16)
                .background(Circle().fill(look.foreground.opacity(0.10)))
            Text(text).font(.system(size: 12)).foregroundStyle(look.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The pages in their window, at their own height whatever the window's,
/// which they report whenever it changes so that the window can follow.
struct WelcomeWindowContent: View {
    let pages: WelcomePages
    let heightChanged: (CGFloat) -> Void

    var body: some View {
        pages
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heightChanged($0) }
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The welcome's colors: the app's palette, and two of its own.
private struct WelcomeLook {
    let dark: Bool
    private var palette: Palette { Palette(dark: dark) }
    var background: Color { palette.background }
    var foreground: Color { palette.foreground }
    var secondary: Color { palette.secondary }
    /// The globe in the drawings of the gestures.
    var tint: Color { palette.tint }
    /// For words that are read rather than glanced at: a little stronger
    /// than `secondary`.
    var words: Color { foreground.opacity(dark ? 0.62 : 0.66) }
    /// The grains of snow in the drawings of the key.
    var grain: Color { dark ? Color(white: 0.93) : Color(white: 0.45) }
}

/// `words` with each ❄ drawn as the snowflake of the menu bar.
private func withSnowflake(_ words: String) -> Text {
    let parts = words.split(separator: "❄", omittingEmptySubsequences: false)
    return parts.dropFirst().reduce(Text(String(parts[0]))) { text, part in
        Text("\(text)\(Image(systemName: "snowflake"))\(String(part))")
    }
}

/// A small heading, in the manner of the controls' "SNOW GLOBE".
private struct SmallHeading: View {
    let text: String
    let look: WelcomeLook

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .tracking(2.2)
            .foregroundStyle(look.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// "Right now:" and what the globe follows, kept current by observing
/// Claude's monitor itself.
private struct RightNowLine: View {
    @ObservedObject var claude: ClaudeActivityMonitor
    let isFollowing: Bool
    let look: WelcomeLook

    var body: some View {
        let now = withSnowflake(Welcome.rightNow(isFollowing ? claude : nil))
        Text("\(Text("Right now:").fontWeight(.medium).foregroundStyle(look.foreground)) \(now.foregroundStyle(look.secondary))")
            .font(.system(size: 12)).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - The key

/// One line of the key: what is seen, and what it means.
private enum KeyRow: CaseIterable, Identifiable {
    case working, needsYou, finished, moreSnow, flecks, subAgents
    var id: Self { self }

    var name: String {
        switch self {
        case .working: return Sign.working.name
        case .needsYou: return Sign.needsYou.name
        case .finished: return Sign.finished.name
        case .moreSnow: return "More snow"
        case .flecks: return "Flecks of color"
        case .subAgents: return "Violet in the rings"
        }
    }

    var meaning: String {
        switch self {
        case .working: return "a session is at work"
        case .needsYou: return "a session is waiting for you"
        case .finished: return "a session is done"
        case .moreSnow: return "Claude is working harder"
        case .flecks: return "something just changed"
        case .subAgents: return "sub-agents are at work"
        }
    }
}

private struct KeyRowView: View {
    let row: KeyRow
    let differentiatesWithoutColor: Bool
    let look: WelcomeLook
    /// The glyphs' box, and the width of the names' column.
    private let box: CGFloat = 18, nameWidth: CGFloat = 118

    var body: some View {
        HStack(spacing: 8) {
            glyph.frame(width: box, height: box)
            Text(row.name).font(.system(size: 13, weight: .medium)).foregroundStyle(look.foreground)
                .frame(width: nameWidth, alignment: .leading)
            Text(row.meaning).font(.system(size: 13)).foregroundStyle(look.words)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.name), \(row.meaning)")
    }

    @ViewBuilder private var glyph: some View {
        switch row {
        case .working: SignGlyph(sign: .working, differentiatesWithoutColor: differentiatesWithoutColor, box: box)
        case .needsYou: SignGlyph(sign: .needsYou, differentiatesWithoutColor: differentiatesWithoutColor, box: box)
        case .finished: SignGlyph(sign: .finished, differentiatesWithoutColor: differentiatesWithoutColor, box: box)
        case .moreSnow, .flecks, .subAgents: SnowGlyph(row: row, look: look, box: box)
        }
    }
}

/// The signs that are part of the snow, drawn still in a square box as
/// SignGlyph draws a session's: grains of snow; grains with flecks of the
/// three signs' colors; a ring of snow with an arc of the sub-agents' violet.
private struct SnowGlyph: View {
    let row: KeyRow
    let look: WelcomeLook
    let box: CGFloat

    var body: some View {
        Canvas { context, size in
            let s = size.width
            // A grain at (x, y), in fractions of the box, of radius r in a box of 18 points.
            func grain(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color) {
                let radius = r * s / 18
                context.fill(Path(ellipseIn: CGRect(x: x * s - radius, y: y * s - radius, width: 2 * radius, height: 2 * radius)),
                             with: .color(color))
            }
            switch row {
            case .moreSnow:
                let grains: [(CGFloat, CGFloat, CGFloat)] = [
                    (0.18, 0.30, 0.9), (0.42, 0.18, 0.8), (0.70, 0.26, 1.0), (0.86, 0.50, 0.8),
                    (0.30, 0.55, 1.0), (0.58, 0.48, 0.8), (0.16, 0.80, 0.8), (0.48, 0.78, 1.0), (0.78, 0.82, 0.9),
                ]
                for (x, y, r) in grains { grain(x, y, r, look.grain.opacity(0.85)) }
            case .flecks:
                let grains: [(CGFloat, CGFloat)] = [(0.20, 0.28), (0.66, 0.20), (0.40, 0.56), (0.84, 0.62), (0.18, 0.80), (0.62, 0.84)]
                for (x, y) in grains { grain(x, y, 0.85, look.grain.opacity(0.8)) }
                grain(0.42, 0.22, 1.15, Sign.needsYou.color(dark: look.dark))
                grain(0.80, 0.38, 1.15, Sign.finished.color(dark: look.dark))
                grain(0.36, 0.80, 1.15, Sign.working.color(dark: look.dark))
            default:
                let center = CGPoint(x: s / 2, y: s / 2), radius = s * 0.36
                let ring = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
                context.stroke(ring, with: .color(look.grain.opacity(0.55)), lineWidth: max(1, s / 14))
                var arc = Path()
                arc.addArc(center: center, radius: radius, startAngle: .degrees(-150), endAngle: .degrees(10), clockwise: false)
                let violet = Color(hue: Double(ClaudeLook.helpersHue), saturation: look.dark ? 0.5 : 0.55,
                                   brightness: look.dark ? 1.0 : 0.72)
                context.stroke(arc, with: .color(violet), style: StrokeStyle(lineWidth: max(1.6, s / 9), lineCap: .round))
            }
        }
        .frame(width: box, height: box)
    }
}

// MARK: - The gestures

/// The floating globe's gestures.
private enum GlobeGesture: CaseIterable, Identifiable {
    case drag, resize, doubleClick
    var id: Self { self }

    var words: String {
        switch self {
        case .drag: return "Drag to move"
        case .resize: return "Scroll or pinch to resize"
        case .doubleClick: return "Double-click for full size, again to go back"
        }
    }
}

/// A still drawing of a gesture, `size` points square: a circle stands for
/// the globe, and symbols for what the hand does.
private struct GestureDrawing: View {
    let gesture: GlobeGesture
    let look: WelcomeLook
    let size: CGFloat

    /// The globe, `side` across; `dashed`, where it was before.
    private func globe(_ side: CGFloat, dashed: Bool = false) -> some View {
        Circle()
            .fill(RadialGradient(colors: [look.tint.opacity(dashed ? 0 : 0.30), look.tint.opacity(dashed ? 0 : 0.08)],
                                 center: UnitPoint(x: 0.4, y: 0.35), startRadius: 0, endRadius: side * 0.6))
            .overlay(Circle().strokeBorder(look.tint.opacity(dashed ? 0.45 : 0.6),
                                           style: StrokeStyle(lineWidth: 1.2, dash: dashed ? [3, 3] : [])))
            .frame(width: side, height: side)
    }

    private func symbol(_ name: String, _ points: CGFloat, _ color: Color, weight: Font.Weight = .regular) -> some View {
        Image(systemName: name).font(.system(size: points, weight: weight)).foregroundStyle(color)
    }

    var body: some View {
        let s = size
        ZStack {
            switch gesture {
            case .drag:
                globe(s * 0.56, dashed: true).offset(x: -s * 0.17, y: s * 0.06)
                globe(s * 0.56).offset(x: s * 0.17, y: -s * 0.06)
                symbol("arrow.right", s * 0.15, look.foreground.opacity(0.7), weight: .semibold)
                    .offset(x: -s * 0.02, y: s * 0.36)
                symbol("hand.raised.fill", s * 0.24, look.foreground).offset(x: s * 0.19, y: -s * 0.04)
            case .resize:
                globe(s * 0.80, dashed: true).offset(x: -s * 0.08)
                globe(s * 0.46).offset(x: -s * 0.08)
                symbol("arrow.up.and.down", s * 0.20, look.foreground.opacity(0.85), weight: .semibold)
                    .offset(x: s * 0.42)
            case .doubleClick:
                globe(s * 0.46)
                symbol("arrow.up.left.and.arrow.down.right", s * 0.62, look.foreground.opacity(0.45), weight: .light)
                symbol("cursorarrow.click.2", s * 0.26, look.foreground).offset(x: s * 0.06, y: s * 0.04)
            }
        }
        .frame(width: s, height: s)
    }
}
