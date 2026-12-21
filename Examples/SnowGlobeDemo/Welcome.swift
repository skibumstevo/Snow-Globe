// The welcome: four cards in one window. A welcome in words: what Snow
// Globe does, what it follows right now, where everything else is (the
// globe's menu, on a right-click) and what it reads; how to move and size the
// globe; what the globe shows, with Differentiate without color; and a few
// options: Open at login, Menu bar icon and the screen saver. It opens by
// itself at a first launch, in the middle of the screen with the floating
// globe to its right; after a quit while it was open, at the page it was on,
// beside the globe; and from the app's menu at any time.

import SnowGlobe
import SwiftUI

/// The welcome's words that change, and its place on screen.
enum Welcome {
    /// The window's width, in points.
    static let width: CGFloat = 460
    /// The room between the window and the floating globe, in points.
    static let gap: CGFloat = 24

    /// What follows "Right now:" while the globe does not follow Claude.
    static let notFollowing = "not following Claude Code. Choose Claude in the globe's menu."

    /// What follows "Right now:": what `claude` says while it is followed
    /// (the summary the controls and the menu show), else `notFollowing`.
    @MainActor static func rightNow(_ claude: ClaudeActivityMonitor?) -> String {
        claude?.state.summary ?? notFollowing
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

    /// Where the floating globe's center goes at a first launch, a globe of
    /// `side` with no place of its own remembered: to the right of a welcome
    /// centered in `visible`, `gap` between them, their middles level. The
    /// welcome then opened beside the globe (`frame(size:beside:mainVisibleFrame:)`)
    /// is centered in `visible` wherever the globe has room there.
    static func firstGlobeCenter(side: CGFloat, in visible: NSRect) -> NSPoint {
        NSPoint(x: visible.midX + width / 2 + gap + side / 2, y: visible.midY)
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
    nonisolated static let pageCount = 4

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

// MARK: - The pages

/// The welcome's four cards, all one height (the tallest card's), with the
/// page dots, Back, and Continue or Done. Its colors follow the appearance it
/// is shown in.
struct WelcomePages: View {
    @ObservedObject var model: DemoModel
    @ObservedObject var pager: WelcomePager
    @ObservedObject var login: OpenAtLogin
    /// The app's one choice of where its icon is, shared with the controls.
    @ObservedObject var icons: IconPlaceChoice
    /// The app's one screen saver, shared with the controls.
    @ObservedObject var screenSaver: ScreenSaverControlModel
    /// Done: the person closes the welcome.
    let done: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var look: WelcomeLook { WelcomeLook(dark: scheme == .dark) }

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
    }

    @ViewBuilder private func page(_ page: Int, look: WelcomeLook) -> some View {
        switch page {
        case 1: WelcomeWords(model: model, look: look)
        case 2: MoveItSizeIt(look: look)
        case 3: WhatItShows(model: model, login: login, icons: icons, look: look)
        default: AFewOptions(model: model, login: login, icons: icons, screenSaver: screenSaver, look: look)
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

/// Card 1: a welcome in words. What Snow Globe does, what it follows right
/// now, where everything else is (the globe's menu), and what it reads.
private struct WelcomeWords: View {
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
                .padding(.top, 22)
            VStack(alignment: .leading, spacing: 22) {
                SymbolRow(symbol: "contextualmenu.and.cursorarrow", name: "Right-click the globe",
                          words: "Everything else is in the globe's menu: the controls, this welcome again, and Quit.",
                          look: look)
                SymbolRow(symbol: "lock", name: "On this Mac only",
                          words: "Snow Globe sees which Claude Code sessions are open on this Mac and whether they are working. It never reads your conversations, and none of this leaves your Mac.",
                          look: look)
            }
            .padding(.leading, Self.entriesIndent)
            .padding(.top, 22)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// How much further in than the title the two entries stand, in points.
    static let entriesIndent: CGFloat = 16
}

/// An entry of card 1: a quiet symbol in a column of its own, and beside it a
/// name with its words under it.
private struct SymbolRow: View {
    let symbol: String
    let name: String
    let words: String
    let look: WelcomeLook

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 20)).foregroundStyle(look.words)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(look.foreground)
                Text(words).font(.system(size: 13)).foregroundStyle(look.words)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Card 2: the three gestures side by side, in the middle of the room under
/// the title. The menu's right-click is on card 1.
private struct MoveItSizeIt: View {
    let look: WelcomeLook

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(text: "Move it, size it", look: look)
            VStack(spacing: 22) {
                HStack(alignment: .top, spacing: GlobeGesture.spacing) {
                    ForEach(GlobeGesture.allCases) { gesture in
                        VStack(spacing: 8) {
                            GestureDrawing(gesture: gesture, look: look, size: GlobeGesture.drawingSide)
                                .accessibilityHidden(true)
                            Text(gesture.caption)
                                .font(.system(size: GlobeGesture.captionSize)).foregroundStyle(look.words)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(gesture.words)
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

/// The welcome's switches: one under the key, two among the options.
enum WelcomeSwitch {
    case differentiateWithoutColor, openAtLogin, menuBarIcon

    var name: String {
        switch self {
        case .differentiateWithoutColor: return "Differentiate without color"
        case .openAtLogin: return "Open at login"
        case .menuBarIcon: return "Menu bar icon"
        }
    }

    /// The line under the switch's name.
    var words: String {
        switch self {
        case .differentiateWithoutColor: return "Adds shapes to the signs above, so that none depends on color."
        case .openAtLogin: return "Starts Snow Globe when you log in, so the globe is always there."
        case .menuBarIcon: return "Adds a snowflake to the menu bar, with the globe's menu."
        }
    }

    /// The switch's tooltip, where it has one.
    var help: String? {
        switch self {
        case .differentiateWithoutColor: return Sign.switchHelp
        case .openAtLogin, .menuBarIcon: return nil
        }
    }

    /// What the switch shows and sets: the model's Differentiate without
    /// color, the app's one Open at login, or whether the snowflake is shown
    /// (`IconPlaceChoice.showsMenuBarIcon`).
    @MainActor func isOn(model: DemoModel, login: OpenAtLogin, icons: IconPlaceChoice) -> Binding<Bool> {
        switch self {
        case .differentiateWithoutColor:
            return Binding(get: { model.differentiatesWithoutColor }, set: { model.differentiatesWithoutColor = $0 })
        case .openAtLogin:
            return Binding(get: { login.isOn }, set: { login.set($0) })
        case .menuBarIcon:
            return Binding(get: { icons.showsMenuBarIcon }, set: { icons.showsMenuBarIcon = $0 })
        }
    }
}

/// Card 3: the key of what the globe shows, and under it Differentiate
/// without color.
private struct WhatItShows: View {
    @ObservedObject var model: DemoModel
    @ObservedObject var login: OpenAtLogin
    @ObservedObject var icons: IconPlaceChoice
    let look: WelcomeLook

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(text: "What it shows", look: look)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(KeyRow.allCases) { row in
                    KeyRowView(row: row, differentiatesWithoutColor: model.differentiatesWithoutColor, look: look)
                }
            }
            .padding(.top, 14)
            SwitchRow(kind: .differentiateWithoutColor, model: model, login: login, icons: icons, look: look)
                .padding(.top, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Card 4: Open at login, with the lines that can come under it; Menu bar
/// icon; and the screen saver. Even with every line under its rows showing,
/// it is shorter than card 1, so that pressing Install or waiting for Open
/// at login's approval leaves the window's height alone.
private struct AFewOptions: View {
    @ObservedObject var model: DemoModel
    @ObservedObject var login: OpenAtLogin
    @ObservedObject var icons: IconPlaceChoice
    let screenSaver: ScreenSaverControlModel
    let look: WelcomeLook

    /// The room above each row after the first, in points.
    static let rowGap: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(text: "A few options", look: look)
            VStack(alignment: .leading, spacing: 6) {
                SwitchRow(kind: .openAtLogin, model: model, login: login, icons: icons, look: look)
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
            .padding(.top, 14)
            SwitchRow(kind: .menuBarIcon, model: model, login: login, icons: icons, look: look)
                .padding(.top, AFewOptions.rowGap)
            WelcomeScreenSaverRow(screenSaver: screenSaver, look: look)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// `kind`'s row: its name with its words under it, and its switch at the
/// right end, beside both.
private struct SwitchRow: View {
    let kind: WelcomeSwitch
    @ObservedObject var model: DemoModel
    @ObservedObject var login: OpenAtLogin
    @ObservedObject var icons: IconPlaceChoice
    let look: WelcomeLook

    var body: some View {
        OptionRow(name: kind.name, look: look) {
            OptionLine(text: kind.words, look: look)
        } control: {
            let toggle = Toggle(kind.name, isOn: kind.isOn(model: model, login: login, icons: icons))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                .accessibilityHint(kind.words)
            if let help = kind.help { toggle.help(help) } else { toggle }
        }
    }
}

/// The screen saver's row on card 4, the room above it included: the
/// controls' first button (Install, Update, or a gray Installed) beside the
/// row's words; under them what the controls would say (a problem, or why
/// Install cannot be pressed) and, while a Snow Globe screen saver is
/// installed, where to switch it on. Nothing at all where this build carries
/// no screen saver.
struct WelcomeScreenSaverRow: View {
    @ObservedObject var screenSaver: ScreenSaverControlModel
    let look: WelcomeLook

    static let name = "Screen saver"
    static let words = "Fills the screen with what the globe shows."

    /// The line under the row while a screen saver is installed.
    static func whereToChoose(macOS major: Int) -> String {
        "To use it, choose Snow Globe in \(ScreenSaverInstaller.settingsPath(macOS: major))"
    }

    var body: some View {
        if screenSaver.status != .unavailable {
            let line = ScreenSaverLine(status: screenSaver.status, problem: screenSaver.problem)
            VStack(alignment: .leading, spacing: 6) {
                OptionRow(name: Self.name, look: look) {
                    OptionLine(text: Self.words, look: look)
                } control: {
                    WelcomeScreenSaverButton(screenSaver: screenSaver)
                        .accessibilityHint(Self.words)
                }
                switch line.note {
                case .problem(let problem):
                    Text(problem).font(.system(size: 11)).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                case .reason(let reason):
                    Text(reason).font(.system(size: 11)).foregroundStyle(look.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                case nil:
                    EmptyView()
                }
                if screenSaver.status.isInstalled {
                    HStack(spacing: 8) {
                        Text(Self.whereToChoose(macOS: ScreenSaverInstaller.macOS))
                            .font(.system(size: 11)).foregroundStyle(look.foreground.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open System Settings") { ScreenSaverInstaller.openSystemSettings() }.controlSize(.small)
                    }
                }
            }
            .padding(.top, AFewOptions.rowGap)
        }
    }
}

/// The controls' first button for the screen saver, as `ScreenSaverLine`
/// gives it: Install (or Update), small and prominent, which becomes a gray
/// Installed. It is as wide as its widest title whatever it says, so that the
/// words beside it never move. Pressing it installs with the look the app
/// holds, as the menu's Update Screen Saver… does.
struct WelcomeScreenSaverButton: View {
    @ObservedObject var screenSaver: ScreenSaverControlModel

    var body: some View {
        let line = ScreenSaverLine(status: screenSaver.status, problem: screenSaver.problem)
        ZStack {
            ForEach(ScreenSaverLine.titles, id: \.self) { title in
                Button(title) {}.controlSize(.small).hidden()
            }
        }
        .accessibilityHidden(true)
        .overlay {
            let button = Button { screenSaver.install(look: screenSaver.look) } label: {
                Text(line.title).frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .disabled(!line.isEnabled)
            .accessibilityLabel("\(WelcomeScreenSaverRow.name), \(line.title)")
            if line.isEnabled { button.buttonStyle(.borderedProminent) } else { button }
        }
    }
}

/// A row of cards 3 and 4: the name with what it does under it, one block,
/// and the control at the right end, centered on the block's height, so that
/// it is plainly the block's.
private struct OptionRow<Below: View, Control: View>: View {
    let name: String
    let look: WelcomeLook
    @ViewBuilder let below: Below
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(look.foreground)
                below
            }
            Spacer(minLength: 12)
            control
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
struct WelcomeLook {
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

/// "Right now:" and what the globe follows, kept current by observing
/// Claude's monitor itself.
private struct RightNowLine: View {
    @ObservedObject var claude: ClaudeActivityMonitor
    let isFollowing: Bool
    let look: WelcomeLook

    var body: some View {
        let now = Text(Welcome.rightNow(isFollowing ? claude : nil))
        Text("\(Text("Right now:").fontWeight(.medium).foregroundStyle(look.foreground)) \(now.foregroundStyle(look.secondary))")
            .font(.system(size: 13)).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - The key

/// One line of the key: what is seen, and what it means. The last two say
/// what the snow shows after a change and while sub-agents work, which
/// differ with Differentiate without color.
enum KeyRow: CaseIterable, Identifiable {
    case working, needsYou, finished, moreSnow, change, subAgents
    var id: Self { self }

    func name(differentiatingWithoutColor shaped: Bool) -> String {
        switch self {
        case .working: return Sign.working.name
        case .needsYou: return Sign.needsYou.name
        case .finished: return Sign.finished.name
        case .moreSnow: return "More snow"
        case .change: return shaped ? "A wide ripple" : "Flecks of color"
        case .subAgents: return shaped ? "Trailing dots" : "Violet in the rings"
        }
    }

    func meaning(differentiatingWithoutColor shaped: Bool) -> String {
        switch self {
        case .working: return "a session is at work"
        case .needsYou: return "a session is waiting for you"
        case .finished: return "a session is done"
        case .moreSnow: return "Claude is working harder"
        case .change: return "something just changed"
        case .subAgents: return shaped ? "a session's sub-agents are at work" : "sub-agents are at work"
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
        let name = row.name(differentiatingWithoutColor: differentiatesWithoutColor)
        let meaning = row.meaning(differentiatingWithoutColor: differentiatesWithoutColor)
        HStack(spacing: 8) {
            glyph.frame(width: box, height: box)
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(look.foreground)
                .frame(width: nameWidth, alignment: .leading)
            Text(meaning).font(.system(size: 13)).foregroundStyle(look.words)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(meaning)")
    }

    @ViewBuilder private var glyph: some View {
        switch row {
        case .working: SignGlyph(sign: .working, differentiatesWithoutColor: differentiatesWithoutColor, box: box)
        case .needsYou: SignGlyph(sign: .needsYou, differentiatesWithoutColor: differentiatesWithoutColor, box: box)
        case .finished: SignGlyph(sign: .finished, differentiatesWithoutColor: differentiatesWithoutColor, box: box)
        case .moreSnow, .change, .subAgents:
            SnowGlyph(row: row, differentiatesWithoutColor: differentiatesWithoutColor, look: look, box: box)
        }
    }
}

/// The signs that are part of the snow, drawn still in a square box as
/// SignGlyph draws a session's: grains of snow; grains with flecks of the
/// three signs' colors, and differentiating without color one thin ring
/// among them; a ring of snow with an arc of the sub-agents' violet, or
/// differentiating without color a working bead with three pale violet dots
/// trailing it.
private struct SnowGlyph: View {
    let row: KeyRow
    let differentiatesWithoutColor: Bool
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
            case .change:
                // Differentiating without color, the grains draw in a little
                // to leave room for the ring around them.
                func at(_ v: CGFloat) -> CGFloat { differentiatesWithoutColor ? 0.5 + (v - 0.5) * 0.82 : v }
                let grains: [(CGFloat, CGFloat)] = [(0.20, 0.28), (0.66, 0.20), (0.40, 0.56), (0.84, 0.62), (0.18, 0.80), (0.62, 0.84)]
                for (x, y) in grains { grain(at(x), at(y), 0.85, look.grain.opacity(0.8)) }
                grain(at(0.42), at(0.22), 1.15, Sign.needsYou.color(dark: look.dark))
                grain(at(0.80), at(0.38), 1.15, Sign.finished.color(dark: look.dark))
                grain(at(0.36), at(0.80), 1.15, Sign.working.color(dark: look.dark))
                if differentiatesWithoutColor {
                    // As thin and as wide as the ripple of SignGlyph's needs-you sign.
                    let radius = s * 0.46
                    context.stroke(Path(ellipseIn: CGRect(x: s / 2 - radius, y: s / 2 - radius, width: 2 * radius, height: 2 * radius)),
                                   with: .color(look.grain.opacity(0.9)), lineWidth: max(1, s / 16))
                }
            case .subAgents where differentiatesWithoutColor:
                // A working bead, as SignGlyph draws one, and behind it three
                // dots on the way it came, as the globe spaces them.
                let core = s * 0.27 * 0.55
                let bead = CGPoint(x: s * 0.76, y: s * 0.26)
                let back = CGVector(dx: -0.78, dy: 0.63)
                let dot = Color(hue: Double(ClaudeLook.helpersHue), saturation: look.dark ? 0.28 : 0.5,
                                brightness: look.dark ? 1.0 : 0.62)
                for distance in [2.2, 3.8, 5.4] as [CGFloat] {
                    grain((bead.x + back.dx * core * distance) / s, (bead.y + back.dy * core * distance) / s,
                          0.58 * core * 18 / s, dot)
                }
                context.fill(Path(ellipseIn: CGRect(x: bead.x - core, y: bead.y - core, width: 2 * core, height: 2 * core)),
                             with: .color(Sign.working.color(dark: look.dark)))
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

/// The floating globe's gestures, as card 2 shows them side by side.
enum GlobeGesture: CaseIterable, Identifiable {
    case drag, resize, doubleClick
    var id: Self { self }

    /// The drawings' side, the room between their columns and the captions'
    /// size, in points.
    static let drawingSide: CGFloat = 100, spacing: CGFloat = 16, captionSize: CGFloat = 12

    /// What the gesture does, as one sentence (what VoiceOver reads).
    var words: String {
        switch self {
        case .drag: return "Drag to move"
        case .resize: return "Scroll or pinch to resize"
        case .doubleClick: return "Double-click for full size and back"
        }
    }

    /// The words as the caption under the drawing shows them, broken where
    /// two lines read best in the drawing's column.
    var caption: String {
        switch self {
        case .drag: return words
        case .resize: return "Scroll or pinch\nto resize"
        case .doubleClick: return "Double-click for\nfull size and back"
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
