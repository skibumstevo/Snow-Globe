// The app's menu, the same in every place it opens: on a right-click of the
// globe, under the snowflake in the menu bar, and on the Dock icon.

/// The lines of the app's menu for what is true when it opens.
struct AppMenu {
    /// One line of the menu.
    enum Line: Equatable {
        /// While an update waits: brings Sparkle's window with it forward.
        case update(title: String)
        case showControls
        case welcome
        /// The heading over the sources; it cannot be chosen.
        case sourcesHeading
        case source(ActivitySource, isChosen: Bool)
        /// What Claude's monitor sees, under the sources while Claude is
        /// followed; it cannot be chosen.
        case summary(String)
        case updateScreenSaver
        case checkForUpdates
        case resetSettings
        case quit
        case separator

        /// The words of the line; none for a separator.
        var title: String? {
            switch self {
            case .update(let title): return title
            case .showControls: return "Show Controls"
            case .welcome: return "Welcome to Snow Globe"
            case .sourcesHeading: return "Activity Source"
            case .source(let source, _): return source.title
            case .summary(let summary): return summary
            case .updateScreenSaver: return "Update Screen Saver…"
            case .checkForUpdates: return "Check for Updates…"
            case .resetSettings: return "Reset Settings…"
            case .quit: return "Quit Snow Globe"
            case .separator: return nil
            }
        }
    }

    /// The sign's line while an update waits (`UpdateSign.menuTitle`).
    var waitingUpdate: String?
    /// Whether this copy of the app takes updates (it has an updater).
    var takesUpdates: Bool
    var source: ActivitySource
    /// Claude's monitor's summary while Claude is followed.
    var summary: String?
    /// Whether the installed screen saver is of another build.
    var screenSaverIsOfAnotherBuild: Bool

    /// The lines from top to bottom. The Dock icon's menu leaves out Quit,
    /// which macOS puts under every Dock icon's menu itself.
    func lines(includingQuit: Bool) -> [Line] {
        var lines: [Line] = []
        if takesUpdates, let waitingUpdate { lines += [.update(title: waitingUpdate), .separator] }
        lines += [.showControls, .welcome, .separator, .sourcesHeading]
        lines += ActivitySource.allCases.map { .source($0, isChosen: $0 == source) }
        if let summary { lines.append(.summary(summary)) }
        lines.append(.separator)
        if screenSaverIsOfAnotherBuild { lines.append(.updateScreenSaver) }
        if takesUpdates { lines.append(.checkForUpdates) }
        lines.append(.resetSettings)
        if includingQuit { lines.append(.quit) }
        return lines
    }
}
