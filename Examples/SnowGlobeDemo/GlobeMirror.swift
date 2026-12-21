// The mirror: how the screen saver comes to show what the app's globe shows.
//
// The screen saver runs sandboxed in a helper process of macOS and cannot
// follow Claude itself (the sandbox refuses the check that a session's
// process is alive); and the app's globe is what the user knows. So the app
// tells it what the globe shows, whatever the globe follows: the effort,
// whether the snow is up, the snow's saturation, the particles (each with
// its emphasis, its form and its followers), the flurries (each with its
// ripple) and the accent.
//
// Both ends use the system's distributed notifications, which the helper's
// sandbox allows (scripts/check-saver.sh --sandbox checks it). While a
// screen saver's cloud is on a screen it posts `watching` every two seconds;
// while the app receives those it answers with `state`, and posts again
// whenever the state changes. After six seconds without a message the app
// stops posting, and the screen saver shows the calm cloud.
//
// The app and an installed screen saver can come from different builds, so
// the two names, the message format and the timings below are an agreement
// between builds (GlobeMirrorTests pins them). Each end reads only messages
// of its own version: a screen saver that cannot read the app's messages
// shows the calm cloud, never particles it would draw wrongly.
//
// What is sent, and which programs can receive it or ask for it: see
// docs/privacy.md. Compiled into the app, the screen saver and the tests.

import Foundation
import os
import SnowGlobe

/// Where Snow Globe writes its few lines to the system log: numbers and the
/// names of events only, marked public so that they can be read afterwards
/// (macOS records plain NSLog text as "<private>"):
/// `log show --last 30m --predicate 'subsystem == "SnowGlobe"'`.
enum SnowGlobeLog {
    static let subsystem = "SnowGlobe"
    /// Both ends of the mirror: the app and the screen saver.
    static let mirror = Logger(subsystem: subsystem, category: "mirror")
    /// The screen saver's clouds: whether their frames are confirmed on a screen.
    static let screenSaver = Logger(subsystem: subsystem, category: "screensaver")
}

/// What a globe shows, as far as the screen saver mirrors it.
struct GlobeMirrorState: Equatable {
    var activity: Float
    var isConnected: Bool
    var items: [SnowGlobeContextItem]
    /// Signs that something has just happened, oldest first.
    var flurries: [SnowGlobeFlurry]
    /// The share of the activity marked in a hue of its own, if any.
    var accent: SnowGlobeAccent?
    /// How strongly the snow's own colors show (SnowGlobeConfiguration).
    var snowSaturation: Float

    /// Nothing known, or nothing going on: the calm cloud.
    static let calm = GlobeMirrorState(activity: 0, isConnected: true, items: [])

    /// What the screen saver shows for this state. Its snow never settles:
    /// the app's globe lets the snow fall when nothing has happened for a
    /// while, which on a black screen with no glass would leave nothing to
    /// see, so a globe that is not connected is shown as the calm cloud, in
    /// that globe's colors.
    var shownByScreenSaver: GlobeMirrorState {
        guard !isConnected else { return self }
        var calm = Self.calm
        calm.snowSaturation = snowSaturation
        return calm
    }

    /// `look` with this globe's snow saturation: the rest of the look is the
    /// viewer's own, the saturation goes with what the globe follows.
    func configuration(basedOn look: SnowGlobeConfiguration) -> SnowGlobeConfiguration {
        var configuration = look
        configuration.snowSaturation = snowSaturation
        return configuration
    }

    // MARK: The message

    /// The longest message accepted, the most particles, and the longest
    /// name (in bytes). Six particles are drawn; the list also carries those
    /// just answered.
    static let maxEncodedLength = 4_096, maxItems = 16, maxNameLength = 80
    /// The most flurries sent. The globe shows the two newest, and one
    /// reading can begin three (one of each kind), so four carry all of a
    /// reading's with one from before.
    static let maxFlurries = 4

    /// The particles of `items` that are sent: those with a usable name, and
    /// no more than the limit above. When there are more, the answered ones
    /// are kept first (they are few and short-lived, and a particle whose
    /// answer is not sent would fade where it should break up) and waiting
    /// ones fill what is left; all stay in their own order. The globe draws
    /// six in any case; a longer list only tells it that there are more.
    static func transmitted(_ items: [SnowGlobeContextItem]) -> [SnowGlobeContextItem] {
        let named = items.filter { usable($0.id) }
        guard named.count > maxItems else { return named }
        var answered = min(maxItems, named.filter { $0.state == .committed }.count)
        var waiting = maxItems - answered
        return named.filter { item in
            if item.state == .committed {
                answered -= 1
                return answered >= 0
            }
            waiting -= 1
            return waiting >= 0
        }
    }

    /// The flurries of `flurries` that are sent: the newest of those with a
    /// usable name (as for a particle) and a hue and a saturation that are
    /// numbers, no more than the limit above. A ripple from a particle
    /// whose name is not usable is left off its flurry.
    static func transmitted(_ flurries: [SnowGlobeFlurry]) -> [SnowGlobeFlurry] {
        Array(flurries.filter { usable($0.id) && $0.hue.isFinite && $0.saturation.isFinite }
            .suffix(maxFlurries)
            .map { flurry in
                guard case .item(let id)? = flurry.ripple, !usable(id) else { return flurry }
                var plain = flurry
                plain.ripple = nil
                return plain
            })
    }

    /// The followers that are sent for a particle: `followers` if its count
    /// is at least 1 and its hue a number, with the count no more than the
    /// globe draws; else none.
    static func transmitted(_ followers: SnowGlobeContextItem.Followers?) -> SnowGlobeContextItem.Followers? {
        guard let followers, followers.count >= 1, followers.hue.isFinite else { return nil }
        return SnowGlobeContextItem.Followers(count: min(followers.count, SnowGlobeContextItem.Followers.maxCount),
                                              hue: followers.hue)
    }

    /// Whether `name` can name a particle or a flurry in a message.
    private static func usable(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= maxNameLength
    }

    /// The accent that is sent: `accent` if its hue and its share are
    /// numbers, else none.
    static func transmitted(_ accent: SnowGlobeAccent?) -> SnowGlobeAccent? {
        accent.flatMap { $0.hue.isFinite && $0.share.isFinite ? $0 : nil }
    }

    /// The message's version. Only this one is read.
    static let version = 6

    /// What is sent: the effort (0 to 1), whether the snow is up, the snow's
    /// saturation (0 to 1), and for each particle the app's own name for it
    /// (such as "claude-3"), whether it was answered, its emphasis in a word
    /// ("normal", "attention" or "ripple"), its hue (0 to 1, left out when it
    /// has none of its own), its form in a word ("large", "bead" or "ring")
    /// and its followers' count (1 to 4) and hue, left out when it has none;
    /// for each flurry the app's own name for it, its hue, its saturation
    /// (0 to 1) and where its ripple leaves from, left out when it has none:
    /// the middle ("center") or a particle ("item", with the particle's
    /// name); and the accent's hue and share (0 to 1), left out when there is
    /// none. No session ids, no paths, no text from Claude. The saturations,
    /// the hues and the share are Floats, as the globe takes them, so that
    /// 0.33 is written as 0.33.
    private struct Wire: Codable {
        var version: Int
        var activity: Double
        var connected: Bool
        var snowSaturation: Float
        var items: [Item]
        var flurries: [Flurry]
        var accent: Accent?
        struct Item: Codable {
            var id: String
            var committed: Bool
            /// The emphasis and the form are words: one the reader does not
            /// know makes the message unreadable, as any other fault does.
            var emphasis: Emphasis
            var hue: Float?
            var form: Form
            var followers: Followers?
        }
        struct Followers: Codable {
            var count: Int
            var hue: Float
        }
        /// A particle's emphasis as sent.
        enum Emphasis: String, Codable {
            case normal, attention, ripple

            init(_ emphasis: SnowGlobeContextItem.Emphasis) {
                switch emphasis {
                case .normal: self = .normal
                case .attention: self = .attention
                case .attentionWithRipple: self = .ripple
                }
            }

            var shown: SnowGlobeContextItem.Emphasis {
                switch self {
                case .normal: return .normal
                case .attention: return .attention
                case .ripple: return .attentionWithRipple
                }
            }
        }
        /// A particle's form as sent.
        enum Form: String, Codable {
            case large, bead, ring

            init(_ form: SnowGlobeContextItem.Form) {
                switch form {
                case .large: self = .large
                case .bead: self = .bead
                case .ring: self = .ring
                }
            }

            var shown: SnowGlobeContextItem.Form {
                switch self {
                case .large: return .large
                case .bead: return .bead
                case .ring: return .ring
                }
            }
        }
        struct Flurry: Codable {
            var id: String
            var hue: Float
            var saturation: Float
            var ripple: Ripple?
        }
        /// Where a flurry's ripple leaves from, as sent: a word, and the
        /// particle's name for "item". A word the reader does not know makes
        /// the message unreadable; a ripple from a particle without a usable
        /// name is read as none.
        struct Ripple: Codable {
            enum From: String, Codable { case center, item }
            var from: From
            var id: String?

            init(_ ripple: SnowGlobeFlurry.Ripple) {
                switch ripple {
                case .center: (from, id) = (.center, nil)
                case .item(let name): (from, id) = (.item, name)
                }
            }

            var shown: SnowGlobeFlurry.Ripple? {
                switch from {
                case .center: return .center
                case .item: return id.map { .item($0) }
                }
            }
        }
        struct Accent: Codable {
            var hue: Float
            var share: Float
        }
    }

    /// This state as one line of JSON, which the reader below accepts
    /// whatever the state: no more particles are sent than are read, and
    /// should the line still come out too long (only names far longer than
    /// the app's, such as "claude-12", or full of characters that must be
    /// escaped could do that), the effort and the connection are sent
    /// without the particles and the flurries.
    var encoded: String {
        func line(_ items: [SnowGlobeContextItem], _ flurries: [SnowGlobeFlurry]) -> String {
            let wire = Wire(version: Self.version, activity: Double(activity.isFinite ? activity : 0), connected: isConnected,
                            snowSaturation: snowSaturation.isFinite ? snowSaturation : 1,
                            items: items.map { Wire.Item(id: $0.id, committed: $0.state == .committed, emphasis: Wire.Emphasis($0.emphasis),
                                                         hue: $0.hue.flatMap { $0.isFinite ? $0 : nil }, form: Wire.Form($0.form),
                                                         followers: Self.transmitted($0.followers).map { Wire.Followers(count: $0.count, hue: $0.hue) }) },
                            flurries: flurries.map { Wire.Flurry(id: $0.id, hue: $0.hue, saturation: $0.saturation,
                                                                 ripple: $0.ripple.map(Wire.Ripple.init)) },
                            accent: Self.transmitted(accent).map { Wire.Accent(hue: $0.hue, share: $0.share) })
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return (try? encoder.encode(wire)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        let whole = line(Self.transmitted(items), Self.transmitted(flurries))
        return whole.utf8.count <= Self.maxEncodedLength ? whole : line([], [])
    }

    /// The state in `text`, or nil if it is not one this code wrote. Anyone
    /// can post a notification with this name, so everything is checked: the
    /// length, the version, the range of the effort, the saturations, the
    /// hues and the share, the words for each particle's emphasis and form
    /// and for each ripple, the number of particles, of flurries and of
    /// followers, and the length of their names.
    init?(encoded text: String?) {
        guard let text, text.utf8.count <= Self.maxEncodedLength,
              let wire = try? JSONDecoder().decode(Wire.self, from: Data(text.utf8)),
              wire.version == Self.version, wire.activity.isFinite, wire.snowSaturation.isFinite else { return nil }
        func unit(_ value: Float) -> Float { min(1, max(0, value)) }
        activity = Float(min(1, max(0, wire.activity)))
        isConnected = wire.connected
        snowSaturation = unit(wire.snowSaturation)
        items = Self.transmitted(wire.items.map {
            SnowGlobeContextItem(id: $0.id, state: $0.committed ? .committed : .pending,
                                 emphasis: $0.emphasis.shown,
                                 hue: $0.hue.flatMap { $0.isFinite ? unit($0) : nil }, form: $0.form.shown,
                                 followers: Self.transmitted($0.followers.map { SnowGlobeContextItem.Followers(count: $0.count, hue: $0.hue) })
                                     .map { SnowGlobeContextItem.Followers(count: $0.count, hue: unit($0.hue)) })
        })
        flurries = Self.transmitted(wire.flurries.map {
            SnowGlobeFlurry(id: $0.id, hue: $0.hue, saturation: $0.saturation, ripple: $0.ripple?.shown)
        }).map {
            SnowGlobeFlurry(id: $0.id, hue: unit($0.hue), saturation: unit($0.saturation), ripple: $0.ripple)
        }
        accent = Self.transmitted(wire.accent.map { SnowGlobeAccent(hue: $0.hue, share: $0.share) }).map {
            SnowGlobeAccent(hue: unit($0.hue), share: unit($0.share))
        }
    }

    init(activity: Float, isConnected: Bool, items: [SnowGlobeContextItem], flurries: [SnowGlobeFlurry] = [],
         accent: SnowGlobeAccent? = nil, snowSaturation: Float = 1) {
        self.activity = activity
        self.isConnected = isConnected
        self.items = items
        self.flurries = flurries
        self.accent = accent
        self.snowSaturation = snowSaturation
    }
}

enum GlobeMirror {
    /// Posted by the screen saver while it watches. No object.
    static var watching: Notification.Name { Notification.Name("SnowGlobe.screensaver.watching" + channel) }
    /// Posted by the app: what its globe shows, encoded, as the object.
    static var state: Notification.Name { Notification.Name("SnowGlobe.screensaver.state" + channel) }
    /// The notices the system posts when a screen saver session ends. Apple
    /// does not document them. The app ends its watch on them and the screen
    /// saver its session. Any program of this user can post them too.
    static let sessionEndNotices = [Notification.Name("com.apple.screensaver.willstop"),
                                    Notification.Name("com.apple.screensaver.didstop")]
    /// Added to both names; empty in use. The tests and
    /// scripts/check-saver.sh use a channel of their own, so that nothing
    /// they post reaches a running copy of the app or of the screen saver,
    /// and nothing those post reaches them. The check names it in the
    /// environment, which is where a built screen saver finds it.
    static var channel = channel(named: ProcessInfo.processInfo.environment["SNOWGLOBE_MIRROR_CHANNEL"])

    /// The ending for a channel called `name`: letters, digits and hyphens
    /// only, at most forty of them; anything else is no channel.
    static func channel(named name: String?) -> String {
        guard let name, !name.isEmpty, name.count <= 40,
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" }) else { return "" }
        return "." + name
    }
    /// How often the screen saver posts `watching` (from a once-a-second
    /// timer; see `GlobeFollower.slack`).
    static let watchInterval: TimeInterval = 2
    /// How long the app goes on answering after the last `watching`, and how
    /// long the screen saver trusts the last answer: three missed intervals.
    static let timeout: TimeInterval = 6

    /// Listen for `name` on `center`. On the system's distributed center the
    /// message is delivered at once: while a screen saver is up, neither the
    /// app nor the screen saver's helper is the active app.
    static func listen(_ observer: Any, _ selector: Selector, for name: Notification.Name, on center: NotificationCenter) {
        if let distributed = center as? DistributedNotificationCenter {
            distributed.addObserver(observer, selector: selector, name: name, object: nil, suspensionBehavior: .deliverImmediately)
        } else {
            center.addObserver(observer, selector: selector, name: name, object: nil)
        }
    }
}
