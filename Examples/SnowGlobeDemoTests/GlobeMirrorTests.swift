import XCTest
@testable import SnowGlobe

/// The mirror: how the screen saver comes to show what the app's globe
/// shows. Both ends are tested here with a notification center of the tests'
/// own and a clock of their own. Two tests at the end use the system's
/// distributed notifications, on a channel only they know; a running copy of
/// the app or of the screen saver receives nothing of any of this. (What a
/// stage does with the answer is in ScreenSaverTests; the channel across a
/// sandbox is exercised by scripts/check-saver.sh.)
@MainActor
final class GlobeMirrorTests: XCTestCase {
    private var center = NotificationCenter()
    private var clock: TimeInterval = 500
    /// What the app's end posted, and how often the screen saver's end asked.
    private var posted: [String] = []
    private var asked = 0
    /// How often the app asked to be kept out of App Nap, and how often it
    /// gave that back.
    private var exemptionsTaken = 0
    private var exemptionsReturned = 0
    private var lines: [String] = []

    /// Whatever these tests post, they post on a channel of their own.
    override class func setUp() {
        super.setUp()
        GlobeMirror.channel = GlobeMirror.channel(named: "tests-\(getpid())")
    }

    override func setUp() async throws {
        center = NotificationCenter()
        clock = 500
        posted = []
        asked = 0
        exemptionsTaken = 0
        exemptionsReturned = 0
        lines = []
    }

    private func publisher() -> GlobeMirrorPublisher {
        GlobeMirrorPublisher(center: center, post: { [unowned self] in self.posted.append($0) },
                             now: { [unowned self] in self.clock },
                             leaveAppNap: { [unowned self] in self.exemptionsTaken += 1; return NSObject() },
                             allowAppNap: { [unowned self] _ in self.exemptionsReturned += 1 },
                             log: { [unowned self] in self.lines.append($0) })
    }

    private func follower() -> GlobeFollower {
        GlobeFollower(center: center, post: { [unowned self] in self.asked += 1 },
                      now: { [unowned self] in self.clock }, log: { [unowned self] in self.lines.append($0) })
    }

    /// The screen saver posts `watching` (as the tests play it).
    private func screenSaverAsks() { center.post(name: GlobeMirror.watching, object: nil) }
    /// The app answers (as the tests play it).
    private func appPosts(_ text: String?) { center.post(name: GlobeMirror.state, object: text) }

    private let working = GlobeMirrorState(activity: 0.5, isConnected: true, items: [
        SnowGlobeContextItem(id: "claude-needs-you-3", emphasis: .attention),
        SnowGlobeContextItem(id: "claude-finished-2"),
        SnowGlobeContextItem(id: "claude-finished-1", state: .committed),
    ])

    // MARK: The message

    func testAStateSurvivesEncoding() throws {
        XCTAssertEqual(GlobeMirrorState(encoded: working.encoded), working)
        XCTAssertEqual(GlobeMirrorState(encoded: GlobeMirrorState.calm.encoded), .calm)
        let settled = GlobeMirrorState(activity: 0, isConnected: false, items: [])
        XCTAssertEqual(GlobeMirrorState(encoded: settled.encoded), settled)
        // Every effort a slider can give comes back exactly.
        for step in 0...1_000 {
            let state = GlobeMirrorState(activity: Float(step) / 1_000, isConnected: true, items: [])
            XCTAssertEqual(GlobeMirrorState(encoded: state.encoded)?.activity, state.activity)
        }
        // One line, with nothing in it but the effort, the connection and the particles' names.
        let text = working.encoded
        XCTAssertFalse(text.contains("\n"))
        XCTAssertLessThan(text.utf8.count, 400)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["version", "activity", "connected", "snowSaturation", "items", "flurries"])
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { Set($0.keys) }, Array(repeating: ["id", "committed", "emphasis", "form"], count: 3))
        // An effort that is no number is sent as none.
        XCTAssertEqual(GlobeMirrorState(encoded: GlobeMirrorState(activity: .nan, isConnected: true, items: []).encoded)?.activity, 0)
    }

    /// The snow's saturation, each particle's hue and whether it is a bead
    /// come through as they were sent. A hue that is no number is sent as
    /// none, and a saturation that is no number as the snow's own colors.
    func testTheLookSurvivesEncoding() throws {
        let following = GlobeMirrorState(activity: 0.4, isConnected: true, items: [
            SnowGlobeContextItem(id: "claude-4", emphasis: .attention, hue: 0.1),
            SnowGlobeContextItem(id: "claude-2", hue: 0.42),
            SnowGlobeContextItem(id: "claude-5", hue: 0.6, form: .bead),
            SnowGlobeContextItem(id: "claude-7", form: .bead),
            SnowGlobeContextItem(id: "claude-1", state: .committed),
        ], snowSaturation: 0.33)
        XCTAssertEqual(GlobeMirrorState(encoded: following.encoded), following)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(following.encoded.utf8)) as? [String: Any])
        XCTAssertEqual((object["items"] as? [[String: Any]])?.map { $0["hue"] != nil }, [true, true, true, false, false],
                       "A particle without a hue of its own is sent without one")
        for saturation: Float in [0, 0.33, 1] {
            let state = GlobeMirrorState(activity: 0, isConnected: false, items: [], snowSaturation: saturation)
            XCTAssertEqual(GlobeMirrorState(encoded: state.encoded), state)
        }
        let odd = GlobeMirrorState(activity: 0, isConnected: true, items: [SnowGlobeContextItem(id: "a", hue: .nan)],
                                   snowSaturation: .infinity)
        XCTAssertEqual(GlobeMirrorState(encoded: odd.encoded),
                       GlobeMirrorState(activity: 0, isConnected: true, items: [SnowGlobeContextItem(id: "a")]))
    }

    /// A ring and a ripple come through as they were sent, beside the
    /// other forms and emphases, pending and answered, each as a word.
    func testARingAndARippleSurviveEncoding() throws {
        let following = GlobeMirrorState(activity: 0.4, isConnected: true, items: [
            SnowGlobeContextItem(id: "claude-4", emphasis: .attentionWithRipple, hue: 0.1),
            SnowGlobeContextItem(id: "claude-2", hue: 0.42, form: .ring),
            SnowGlobeContextItem(id: "claude-3", emphasis: .attention, hue: 0.1),
            SnowGlobeContextItem(id: "claude-5", hue: 0.6, form: .bead),
            SnowGlobeContextItem(id: "claude-6", hue: 0.42),
            SnowGlobeContextItem(id: "claude-1", state: .committed, emphasis: .attentionWithRipple, form: .ring),
        ], snowSaturation: 0)
        let read = try XCTUnwrap(GlobeMirrorState(encoded: following.encoded))
        XCTAssertEqual(read, following)
        XCTAssertEqual(read.items.map(\.form), [.large, .ring, .large, .bead, .large, .ring])
        XCTAssertEqual(read.items.map(\.emphasis), [.attentionWithRipple, .normal, .attention, .normal, .normal, .attentionWithRipple])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(following.encoded.utf8)) as? [String: Any])
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["emphasis"] as? String }, ["ripple", "normal", "attention", "normal", "normal", "ripple"])
        XCTAssertEqual(items.map { $0["form"] as? String }, ["large", "ring", "large", "bead", "large", "ring"])
    }

    /// A particle whose emphasis or form is a word this code does not know,
    /// or is not a word, makes the whole message unreadable, as any other
    /// fault in it does.
    func testAnUnknownWordMakesTheMessageUnreadable() {
        func message(emphasis: String, form: String) -> String {
            #"{"version": 6, "flurries": [], "activity": 0.5, "connected": true, "snowSaturation": 1, "items": [{"id": "ok", "committed": false, "emphasis": "attention", "form": "large"}, {"id": "a", "committed": false, "emphasis": \#(emphasis), "form": \#(form)}]}"#
        }
        XCTAssertEqual(GlobeMirrorState(encoded: message(emphasis: #""ripple""#, form: #""ring""#))?.items.last,
                       SnowGlobeContextItem(id: "a", emphasis: .attentionWithRipple, form: .ring), "Precondition: the words it knows")
        for (emphasis, form) in [(#""sparkle""#, #""ring""#), (#""ripple""#, #""star""#), (#""Ripple""#, #""ring""#),
                                 (#""attentionWithRipple""#, #""large""#), (#""normal""#, #""RING""#),
                                 ("true", #""large""#), (#""normal""#, "1"), ("null", #""large""#)] {
            XCTAssertNil(GlobeMirrorState(encoded: message(emphasis: emphasis, form: form)),
                         "A particle with the emphasis \(emphasis) and the form \(form) was read")
        }
    }

    /// Each flurry comes through with its name, hue and saturation, in its
    /// order, and nothing else of it is sent.
    func testFlurriesSurviveEncoding() throws {
        let following = GlobeMirrorState(activity: 0.4, isConnected: true, items: [
            SnowGlobeContextItem(id: "claude-1", hue: 0.6, form: .bead),
        ], flurries: [
            SnowGlobeFlurry(id: "claude-2", hue: 0.6, saturation: 0.9),
            SnowGlobeFlurry(id: "claude-3", hue: 0.42),
            SnowGlobeFlurry(id: "claude-4", hue: 0.1),
        ], snowSaturation: 0)
        XCTAssertEqual(GlobeMirrorState(encoded: following.encoded), following)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(following.encoded.utf8)) as? [String: Any])
        let flurries = try XCTUnwrap(object["flurries"] as? [[String: Any]])
        XCTAssertEqual(flurries.map { Set($0.keys) }, Array(repeating: ["id", "hue", "saturation"], count: 3))
        XCTAssertEqual(flurries.map { $0["saturation"] as? Double }, [0.9, 0.6, 0.6])
        XCTAssertEqual(GlobeMirrorState(encoded: following.encoded)?.flurries.map(\.saturation), [0.9, 0.6, 0.6])
        XCTAssertEqual(GlobeMirrorState(encoded: GlobeMirrorState.calm.encoded)?.flurries, [])
    }

    /// The accent comes through with its hue and share; without one, no
    /// accent is sent, and one with a number that is not one is sent as none.
    func testAnAccentSurvivesEncoding() throws {
        let helping = GlobeMirrorState(activity: 0.75, isConnected: true, items: [],
                                       accent: SnowGlobeAccent(hue: 0.76, share: 0.625), snowSaturation: 0)
        XCTAssertEqual(GlobeMirrorState(encoded: helping.encoded), helping)
        XCTAssertEqual(GlobeMirrorState(encoded: helping.encoded)?.accent, SnowGlobeAccent(hue: 0.76, share: 0.625))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(helping.encoded.utf8)) as? [String: Any])
        XCTAssertEqual((object["accent"] as? [String: Any]).map { Set($0.keys) }, ["hue", "share"])
        XCTAssertNil(GlobeMirrorState(encoded: GlobeMirrorState.calm.encoded)?.accent)
        XCTAssertFalse(GlobeMirrorState.calm.encoded.contains("accent"), "No accent, and the key sent")
        for odd in [SnowGlobeAccent(hue: .nan, share: 0.5), SnowGlobeAccent(hue: 0.76, share: .infinity)] {
            var state = helping
            state.accent = odd
            XCTAssertEqual(GlobeMirrorState(encoded: state.encoded), GlobeMirrorState(activity: 0.75, isConnected: true, items: [], snowSaturation: 0),
                           "An accent that is no number was sent, or spoiled the message")
        }
        // A flurry whose saturation is no number is not sent, and does not spoil the message.
        var odd = helping
        odd.flurries = [SnowGlobeFlurry(id: "claude-1", hue: 0.6, saturation: .nan), SnowGlobeFlurry(id: "claude-2", hue: 0.1)]
        XCTAssertEqual(GlobeMirrorState(encoded: odd.encoded)?.flurries, [SnowGlobeFlurry(id: "claude-2", hue: 0.1)])
    }

    /// A particle's followers, whatever its form, and a flurry's ripple come
    /// through as they were sent, each left out where there is none. Followers are sent only
    /// with a count of at least one and a hue that is a number, and no more
    /// of them than the globe draws; a ripple from a particle whose name
    /// would not be read is left off its flurry, which is still sent.
    func testFollowersAndRipplesSurviveEncoding() throws {
        let shaped = GlobeMirrorState(activity: 0.6, isConnected: true, items: [
            SnowGlobeContextItem(id: "claude-3", hue: 0.6, form: .bead, followers: SnowGlobeContextItem.Followers(count: 2, hue: 0.76)),
            SnowGlobeContextItem(id: "claude-4", hue: 0.6, form: .bead),
            SnowGlobeContextItem(id: "claude-5", hue: 0.6, form: .bead, followers: SnowGlobeContextItem.Followers(count: 4, hue: 0.76)),
            SnowGlobeContextItem(id: "claude-9", hue: 0.42, form: .ring, followers: SnowGlobeContextItem.Followers(count: 1, hue: 0.76)),
            SnowGlobeContextItem(id: "claude-10", emphasis: .attentionWithRipple, hue: 0.1,
                                 followers: SnowGlobeContextItem.Followers(count: 3, hue: 0.76)),
        ], flurries: [
            SnowGlobeFlurry(id: "claude-6", hue: 0.6, saturation: 0.9, ripple: .item("claude-4")),
            SnowGlobeFlurry(id: "claude-7", hue: 0.42),
            SnowGlobeFlurry(id: "claude-8", hue: 0.1, ripple: .center),
        ], snowSaturation: 0)
        let read = try XCTUnwrap(GlobeMirrorState(encoded: shaped.encoded))
        XCTAssertEqual(read, shaped)
        XCTAssertEqual(read.items.map { $0.followers?.count }, [2, nil, 4, 1, 3], "A ring's or a large particle's followers were lost")
        XCTAssertEqual(read.flurries.map(\.ripple), [.item("claude-4"), nil, .center])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(shaped.encoded.utf8)) as? [String: Any])
        let items = try XCTUnwrap(object["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { ($0["followers"] as? [String: Any]).map { Set($0.keys) } },
                       [["count", "hue"], nil, ["count", "hue"], ["count", "hue"], ["count", "hue"]])
        let flurries = try XCTUnwrap(object["flurries"] as? [[String: Any]])
        XCTAssertEqual(flurries.map { $0["ripple"] as? [String: String] }, [["from": "item", "id": "claude-4"], nil, ["from": "center"]])

        // What is not sent.
        func followers(_ count: Int, _ hue: Float) -> SnowGlobeContextItem.Followers? {
            let item = SnowGlobeContextItem(id: "claude-1", form: .bead, followers: SnowGlobeContextItem.Followers(count: count, hue: hue))
            return GlobeMirrorState(encoded: GlobeMirrorState(activity: 0, isConnected: true, items: [item]).encoded)?.items.first?.followers
        }
        XCTAssertEqual(followers(1, 0.76), SnowGlobeContextItem.Followers(count: 1, hue: 0.76))
        XCTAssertEqual(followers(9, 0.76), SnowGlobeContextItem.Followers(count: 4, hue: 0.76), "More than the globe draws")
        XCTAssertNil(followers(0, 0.76))
        XCTAssertNil(followers(-2, 0.76))
        XCTAssertNil(followers(3, .nan))
        XCTAssertEqual(SnowGlobeContextItem.Followers.maxCount, 4)
        func ripple(_ ripple: SnowGlobeFlurry.Ripple) -> [SnowGlobeFlurry]? {
            let flurry = SnowGlobeFlurry(id: "claude-2", hue: 0.6, ripple: ripple)
            return GlobeMirrorState(encoded: GlobeMirrorState(activity: 0, isConnected: true, items: [], flurries: [flurry]).encoded)?.flurries
        }
        XCTAssertEqual(ripple(.item("")), [SnowGlobeFlurry(id: "claude-2", hue: 0.6)])
        XCTAssertEqual(ripple(.item(String(repeating: "n", count: GlobeMirrorState.maxNameLength + 1))),
                       [SnowGlobeFlurry(id: "claude-2", hue: 0.6)])
        let fitting = String(repeating: "n", count: GlobeMirrorState.maxNameLength)
        XCTAssertEqual(ripple(.item(fitting)), [SnowGlobeFlurry(id: "claude-2", hue: 0.6, ripple: .item(fitting))])
    }

    /// Followers and ripples in a message that is not the app's: a count
    /// out of range is brought into it and a hue too; a ripple whose word
    /// this code does not know makes the message unreadable, as any other
    /// word does; one from a particle without a usable name is none.
    func testFollowersAndRipplesThatAreNotTheAppsAreRefusedOrBroughtIntoRange() {
        func followers(_ json: String) -> [SnowGlobeContextItem]? {
            GlobeMirrorState(encoded: #"{"version": 6, "flurries": [], "activity": 0, "connected": true, "snowSaturation": 1, "items": [{"id": "a", "committed": false, "emphasis": "normal", "form": "bead", "followers": \#(json)}]}"#)?.items
        }
        func bead(_ followers: SnowGlobeContextItem.Followers?) -> [SnowGlobeContextItem] {
            [SnowGlobeContextItem(id: "a", form: .bead, followers: followers)]
        }
        XCTAssertEqual(followers(#"{"count": 3, "hue": 0.76}"#), bead(SnowGlobeContextItem.Followers(count: 3, hue: 0.76)))
        XCTAssertEqual(followers(#"{"count": 40, "hue": 1.7}"#), bead(SnowGlobeContextItem.Followers(count: 4, hue: 1)))
        XCTAssertEqual(followers(#"{"count": 2, "hue": -0.2}"#), bead(SnowGlobeContextItem.Followers(count: 2, hue: 0)))
        XCTAssertEqual(followers(#"{"count": 0, "hue": 0.76}"#), bead(nil))
        XCTAssertEqual(followers(#"{"count": -1, "hue": 0.76}"#), bead(nil))
        XCTAssertEqual(followers("null"), bead(nil))
        for huge in ["1e39", "1e999", "-1e999"] {
            XCTAssertNotEqual(followers(#"{"count": 2, "hue": \#(huge)}"#)?.first?.followers?.hue.isFinite, false,
                              "A hue that is no number is refused or is no followers")
        }
        XCTAssertNil(followers(#"{"count": 2.5, "hue": 0.76}"#), "A count that is not a whole number")
        XCTAssertNil(followers(#"{"count": "two", "hue": 0.76}"#))
        XCTAssertNil(followers(#"{"hue": 0.76}"#), "Followers without a count")
        XCTAssertNil(followers(#"{"count": 2}"#), "Followers without a hue")

        func ripple(_ json: String) -> [SnowGlobeFlurry]? {
            GlobeMirrorState(encoded: #"{"version": 6, "flurries": [{"id": "f", "hue": 0.6, "saturation": 0.9, "ripple": \#(json)}], "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#)?.flurries
        }
        func flurry(_ ripple: SnowGlobeFlurry.Ripple?) -> [SnowGlobeFlurry] {
            [SnowGlobeFlurry(id: "f", hue: 0.6, saturation: 0.9, ripple: ripple)]
        }
        XCTAssertEqual(ripple(#"{"from": "center"}"#), flurry(.center))
        XCTAssertEqual(ripple(#"{"from": "center", "id": "a"}"#), flurry(.center))
        XCTAssertEqual(ripple(#"{"from": "item", "id": "claude-3"}"#), flurry(.item("claude-3")))
        XCTAssertEqual(ripple("null"), flurry(nil))
        let endless = String(repeating: "x", count: GlobeMirrorState.maxNameLength + 1)
        for nameless in [#"{"from": "item"}"#, #"{"from": "item", "id": ""}"#, #"{"from": "item", "id": "\#(endless)"}"#] {
            XCTAssertEqual(ripple(nameless), flurry(nil), "\(nameless)")
        }
        for word in [#"{"from": "edge"}"#, #"{"from": "Center"}"#, #"{"from": 1}"#, #"{"id": "a"}"#, #""center""#] {
            XCTAssertNil(ripple(word), "A flurry with the ripple \(word) was read")
        }
    }

    func testMessagesThatAreNotTheAppsAreRefusedOrBroughtIntoRange() {
        func state(_ text: String?) -> GlobeMirrorState? { GlobeMirrorState(encoded: text) }
        XCTAssertNil(state(nil))
        XCTAssertNil(state(""))
        XCTAssertNil(state("busy"))
        XCTAssertNil(state("[]"))
        XCTAssertNil(state(#"{"activity": 0.5, "connected": true, "snowSaturation": 1, "items": []}"#), "No version")
        XCTAssertNil(state(#"{"version": 7, "flurries": [], "activity": 0.5, "connected": true, "snowSaturation": 1, "items": []}"#),
                     "A version this code does not know")
        XCTAssertNil(state(#"{"version": 5, "flurries": [], "activity": 0.5, "connected": true, "snowSaturation": 1, "items": []}"#),
                     "The version before, whatever the message holds")
        XCTAssertNil(state(#"{"version": 4, "flurries": [], "activity": 0.5, "connected": true, "snowSaturation": 1, "items": []}"#))
        XCTAssertNil(state(#"{"version": 3, "flurries": [], "activity": 0.5, "connected": true, "snowSaturation": 1, "items": []}"#))
        XCTAssertNil(state(#"{"version": 1, "activity": 0.5, "connected": true, "snowSaturation": 1, "items": []}"#))
        XCTAssertNil(state(#"{"version": 6, "flurries": [], "activity": "high", "connected": true, "snowSaturation": 1, "items": []}"#))
        XCTAssertNil(state(#"{"version": 6, "flurries": [], "activity": 0.5, "connected": true, "snowSaturation": 1}"#), "No list of particles")
        XCTAssertNil(state(#"{"version": 6, "activity": 0.5, "connected": true, "snowSaturation": 1, "items": []}"#), "No list of flurries")
        XCTAssertNil(state(#"{"version": 6, "flurries": [], "activity": 0.5, "connected": true, "items": []}"#), "No snow saturation")
        XCTAssertNil(state(#"{"version": 6, "flurries": [], "activity": 0.5, "connected": true, "snowSaturation": 1, "items": [{"id": "a", "committed": false, "emphasis": "normal"}]}"#),
                     "A particle that does not say its form")
        // An effort, a saturation or a hue out of range is brought into it.
        XCTAssertEqual(state(#"{"version": 6, "flurries": [], "activity": 7, "connected": true, "snowSaturation": 1, "items": []}"#)?.activity, 1)
        XCTAssertEqual(state(#"{"version": 6, "flurries": [], "activity": -3, "connected": true, "snowSaturation": 1, "items": []}"#)?.activity, 0)
        XCTAssertEqual(state(#"{"version": 6, "flurries": [], "activity": 1e999, "connected": true, "snowSaturation": 1, "items": []}"#)?.activity ?? 1, 1,
                       "A number too large for the reader is refused or counts as full effort")
        XCTAssertEqual(state(#"{"version": 6, "flurries": [], "activity": 0, "connected": true, "snowSaturation": 4, "items": []}"#)?.snowSaturation, 1)
        XCTAssertEqual(state(#"{"version": 6, "flurries": [], "activity": 0, "connected": true, "snowSaturation": -0.5, "items": []}"#)?.snowSaturation, 0)
        XCTAssertEqual(state(#"{"version": 6, "flurries": [], "activity": 0, "connected": true, "snowSaturation": 1e999, "items": []}"#)?.snowSaturation ?? 1, 1,
                       "A number too large for the reader is refused or counts as the snow's own colors")
        // The hue read from a message whose one particle has `text` as its hue.
        func hue(_ text: String) -> Float?? {
            state(#"{"version": 6, "flurries": [], "activity": 0, "connected": true, "snowSaturation": 1, "items": [{"id": "a", "committed": false, "emphasis": "normal", "form": "large", "hue": \#(text)}]}"#)?.items.first?.hue
        }
        XCTAssertEqual(hue("1.7"), 1)
        XCTAssertEqual(hue("-0.2"), 0)
        XCTAssertEqual(hue("0.25"), 0.25)
        XCTAssertEqual(hue("null"), .some(nil))
        for huge in ["1e39", "1e999", "-1e999"] {
            XCTAssertNotEqual(hue(huge).flatMap { $0 }?.isFinite, false, "A hue that is no number is refused or counts as none")
        }
        // The same for a flurry's hue; a flurry whose hue is no number is none.
        func flurryHue(_ text: String) -> Float? {
            state(#"{"version": 6, "flurries": [{"id": "f", "hue": \#(text), "saturation": 0.6}], "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#)?.flurries.first?.hue
        }
        XCTAssertEqual(flurryHue("1.7"), 1)
        XCTAssertEqual(flurryHue("-0.2"), 0)
        XCTAssertEqual(flurryHue("0.25"), 0.25)
        XCTAssertNil(state(#"{"version": 6, "flurries": [{"id": "f", "saturation": 0.6}], "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#),
                     "A flurry without a hue")
        XCTAssertNil(state(#"{"version": 6, "flurries": [{"id": "f", "hue": 0.1}], "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#),
                     "A flurry without a saturation")
        for huge in ["1e39", "1e999", "-1e999"] {
            XCTAssertNotEqual(flurryHue(huge)?.isFinite, false, "A hue that is no number is refused or is no flurry")
        }
        // A flurry's saturation is brought into range; one that is no number is no flurry.
        func flurrySaturation(_ text: String) -> Float? {
            state(#"{"version": 6, "flurries": [{"id": "f", "hue": 0.6, "saturation": \#(text)}], "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#)?.flurries.first?.saturation
        }
        XCTAssertEqual(flurrySaturation("1.4"), 1)
        XCTAssertEqual(flurrySaturation("-1"), 0)
        XCTAssertEqual(flurrySaturation("0.9"), 0.9)
        for huge in ["1e39", "1e999", "-1e999"] {
            XCTAssertNotEqual(flurrySaturation(huge)?.isFinite, false, "A saturation that is no number is refused or is no flurry")
        }
        // An accent's hue and share are brought into range; an accent with a
        // number that is not one is none.
        func accent(_ hue: String, _ share: String) -> SnowGlobeAccent?? {
            state(#"{"version": 6, "flurries": [], "accent": {"hue": \#(hue), "share": \#(share)}, "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#)?.accent
        }
        XCTAssertEqual(accent("0.76", "0.5"), SnowGlobeAccent(hue: 0.76, share: 0.5))
        XCTAssertEqual(accent("1.3", "2"), SnowGlobeAccent(hue: 1, share: 1))
        XCTAssertEqual(accent("-0.3", "-2"), SnowGlobeAccent(hue: 0, share: 0))
        for huge in ["1e39", "1e999", "-1e999"] {
            XCTAssertNotEqual(accent(huge, "0.5").flatMap { $0 }?.hue.isFinite, false, "A hue that is no number is refused or is no accent")
            XCTAssertNotEqual(accent("0.76", huge).flatMap { $0 }?.share.isFinite, false, "A share that is no number is refused or is no accent")
        }
        XCTAssertNil(state(#"{"version": 6, "flurries": [], "accent": {"hue": 0.76}, "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#),
                     "An accent without a share")
        XCTAssertEqual(state(#"{"version": 6, "flurries": [], "accent": null, "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#)?.accent,
                       .some(nil))
        // No more flurries than the limit, the newest, and none with no name or an endless one.
        func flurry(_ id: String) -> String { #"{"id": "\#(id)", "hue": 0.1, "saturation": 0.6}"# }
        let five = (1...5).map { flurry("f\($0)") }.joined(separator: ",")
        XCTAssertEqual(state(#"{"version": 6, "flurries": [\#(five)], "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#)?
                        .flurries.map(\.id), ["f2", "f3", "f4", "f5"])
        let endless = String(repeating: "x", count: GlobeMirrorState.maxNameLength + 1)
        XCTAssertEqual(state(#"{"version": 6, "flurries": [\#(flurry("")),\#(flurry(endless)),\#(flurry("ok"))], "activity": 0, "connected": true, "snowSaturation": 1, "items": []}"#)?
                        .flurries.map(\.id), ["ok"])
        // Fields this code does not know are passed over.
        XCTAssertEqual(state(#"{"version": 6, "flurries": [], "activity": 0.25, "connected": false, "snowSaturation": 0.5, "items": [], "mood": "fine"}"#),
                       GlobeMirrorState(activity: 0.25, isConnected: false, items: [], snowSaturation: 0.5))

        // No more particles than the limit, and none with no name or an endless one.
        func item(_ id: String) -> String { #"{"id": "\#(id)", "committed": false, "emphasis": "normal", "form": "large"}"# }
        let many = (1...40).map { item("p\($0)") }.joined(separator: ",")
        let crowded = state(#"{"version": 6, "flurries": [], "activity": 0, "connected": true, "snowSaturation": 1, "items": [\#(many)]}"#)
        XCTAssertEqual(crowded?.items.map(\.id), (1...GlobeMirrorState.maxItems).map { "p\($0)" })
        let longName = String(repeating: "x", count: GlobeMirrorState.maxNameLength + 1)
        let fitting = String(repeating: "y", count: GlobeMirrorState.maxNameLength)
        let named = state(#"{"version": 6, "flurries": [], "activity": 0, "connected": true, "snowSaturation": 1, "items": [\#(item("")),\#(item(longName)),\#(item(fitting)),\#(item("ok"))]}"#)
        XCTAssertEqual(named?.items.map(\.id), [fitting, "ok"])
        // Too long to be the app's message: not read at all.
        let padding = String(repeating: " ", count: GlobeMirrorState.maxEncodedLength)
        XCTAssertNil(state(GlobeMirrorState.calm.encoded + padding))
        XCTAssertNotNil(state(GlobeMirrorState.calm.encoded + String(repeating: " ", count: 100)))
        // The fullest message the app can send fits, with longer names than
        // it gives and every particle with all the followers drawn and every
        // flurry with a ripple from a particle (the app gives followers to
        // the six placed particles at most).
        let fullest = GlobeMirrorState(activity: 1, isConnected: true, items: (1...GlobeMirrorState.maxItems).map {
            SnowGlobeContextItem(id: "claude-needs-you-\(1_000_000 + $0)", emphasis: .attention, hue: 0.123456789,
                                 followers: SnowGlobeContextItem.Followers(count: 4, hue: 0.123456789))
        }, flurries: (1...GlobeMirrorState.maxFlurries).map {
            SnowGlobeFlurry(id: "claude-\(2_000_000 + $0)", hue: 0.123456789, saturation: 0.123456789,
                            ripple: .item("claude-needs-you-\(1_000_000 + $0)"))
        }, accent: SnowGlobeAccent(hue: 0.123456789, share: 0.123456789), snowSaturation: 0.123456789)
        XCTAssertLessThanOrEqual(fullest.encoded.utf8.count, 3_000)
        XCTAssertEqual(state(fullest.encoded), fullest)
        // And so does one with every name as long as is read, the longest
        // words for each particle's emphasis and form, followers on six
        // particles and a ripple from a particle on every flurry.
        func longest(_ number: Int) -> String { String(repeating: "n", count: GlobeMirrorState.maxNameLength - 2) + "\(number + 10)" }
        let longestWords = GlobeMirrorState(activity: 1, isConnected: true, items: (1...GlobeMirrorState.maxItems).map {
            SnowGlobeContextItem(id: longest($0), emphasis: .attention, hue: 0.123456789, form: .large,
                                 followers: $0 <= 6 ? SnowGlobeContextItem.Followers(count: 4, hue: 0.123456789) : nil)
        }, flurries: (1...GlobeMirrorState.maxFlurries).map {
            SnowGlobeFlurry(id: longest(50 + $0), hue: 0.123456789, saturation: 0.123456789, ripple: .item(longest($0)))
        }, accent: SnowGlobeAccent(hue: 0.123456789, share: 0.123456789), snowSaturation: 0.123456789)
        XCTAssertLessThanOrEqual(longestWords.encoded.utf8.count, GlobeMirrorState.maxEncodedLength)
        XCTAssertEqual(state(longestWords.encoded), longestWords)
    }

    /// The app never sends more than the screen saver will read. With more
    /// particles than are sent, the answered ones are kept (a particle whose
    /// answer is not sent would fade where it should break up) and waiting
    /// ones fill the rest, all in their own order; and the line always fits.
    func testAStateWithMoreParticlesThanAreSentIsCutToFitByTheApp() {
        let most = GlobeMirrorState.maxItems
        let waiting = (1...100).map { SnowGlobeContextItem(id: "claude-finished-\($0)") }
        var crowded = GlobeMirrorState(activity: 0.9, isConnected: true, items: waiting)
        // A hundred sessions waiting: the first sixteen are sent, and the effort with them.
        XCTAssertLessThanOrEqual(crowded.encoded.utf8.count, GlobeMirrorState.maxEncodedLength)
        XCTAssertEqual(GlobeMirrorState(encoded: crowded.encoded), GlobeMirrorState(activity: 0.9, isConnected: true, items: Array(waiting.prefix(most))))
        // Three were answered. The app lists those last: they are sent, and thirteen waiting ones with them.
        let answered = (1...3).map { SnowGlobeContextItem(id: "claude-needs-you-\($0)", state: .committed) }
        crowded.items = waiting + answered
        XCTAssertEqual(GlobeMirrorState(encoded: crowded.encoded)?.items, Array(waiting.prefix(most - 3)) + answered)
        // Wherever the answered ones stand, the order of the list is kept.
        crowded.items = Array(waiting.prefix(5)) + answered + Array(waiting.suffix(60))
        XCTAssertEqual(GlobeMirrorState(encoded: crowded.encoded)?.items,
                       Array(waiting.prefix(5)) + answered + Array(waiting.suffix(60).prefix(most - 8)))
        // More answered than are sent at all: the first sixteen of those.
        let manyAnswered = (1...30).map { SnowGlobeContextItem(id: "answered-\($0)", state: .committed) }
        crowded.items = waiting + manyAnswered
        XCTAssertEqual(GlobeMirrorState(encoded: crowded.encoded)?.items, Array(manyAnswered.prefix(most)))
        // Sixteen or fewer: every one of them, untouched.
        crowded.items = Array(waiting.prefix(most - 3)) + answered
        XCTAssertEqual(GlobeMirrorState(encoded: crowded.encoded), crowded)
        // A name that would not be read is not sent.
        let tooLong = String(repeating: "n", count: GlobeMirrorState.maxNameLength + 1)
        crowded.items = [SnowGlobeContextItem(id: ""), SnowGlobeContextItem(id: tooLong), SnowGlobeContextItem(id: "ok")]
        XCTAssertEqual(GlobeMirrorState(encoded: crowded.encoded)?.items.map(\.id), ["ok"])
        XCTAssertFalse(crowded.encoded.contains("nnnn"))
        // The same cut is made on reading, for a message from a build that sends more.
        XCTAssertEqual(GlobeMirrorState.transmitted(waiting + answered), Array(waiting.prefix(most - 3)) + answered)

        // Five flurries: the newest four are sent, and none that would not be read.
        let flurries = (1...5).map { SnowGlobeFlurry(id: "claude-\($0)", hue: 0.42) }
        crowded.items = []
        crowded.flurries = flurries
        XCTAssertEqual(GlobeMirrorState(encoded: crowded.encoded)?.flurries, Array(flurries.suffix(4)))
        crowded.flurries = [SnowGlobeFlurry(id: "claude-6", hue: .nan), SnowGlobeFlurry(id: "", hue: 0.1),
                            SnowGlobeFlurry(id: tooLong, hue: 0.1)] + flurries.prefix(2)
        XCTAssertEqual(GlobeMirrorState(encoded: crowded.encoded)?.flurries, Array(flurries.prefix(2)))
        crowded.flurries = []

        // Names that swell when written (each of these bytes takes six): sooner the effort without its particles than a message that is refused.
        crowded.items = (1...most).map { SnowGlobeContextItem(id: String(repeating: "\u{1}", count: GlobeMirrorState.maxNameLength - 2) + "\($0 + 10)") }
        XCTAssertEqual(GlobeMirrorState.transmitted(crowded.items).count, most, "Precondition: these names are short enough to send")
        let line = crowded.encoded
        XCTAssertLessThanOrEqual(line.utf8.count, GlobeMirrorState.maxEncodedLength)
        XCTAssertEqual(GlobeMirrorState(encoded: line), GlobeMirrorState(activity: 0.9, isConnected: true, items: []))
    }

    /// The screen saver's globe considers everything the app sends: the
    /// mirror's limits lie within the library's, so its globe draws what the
    /// app's draws.
    func testWhatIsSentLiesWithinWhatTheGlobeConsiders() {
        XCTAssertLessThanOrEqual(GlobeMirrorState.maxItems, SnowGlobeContextItem.maxListed)
        XCTAssertLessThanOrEqual(GlobeMirrorState.maxFlurries, SnowGlobeFlurry.maxListed)
        XCTAssertLessThanOrEqual(GlobeMirrorState.maxNameLength, SnowGlobeContextItem.maxIDLength)
        XCTAssertLessThanOrEqual(GlobeMirrorState.maxNameLength, SnowGlobeFlurry.maxIDLength)
        let longest = String(repeating: "é", count: GlobeMirrorState.maxNameLength / 2)
        let items = GlobeMirrorState.transmitted((1...100).map { SnowGlobeContextItem(id: "\(longest.dropLast(2))\($0 + 10)") })
        let flurries = GlobeMirrorState.transmitted((1...100).map { SnowGlobeFlurry(id: "\(longest.dropLast(2))\($0 + 10)", hue: 0.42) })
        XCTAssertEqual(items.count, GlobeMirrorState.maxItems, "Precondition: the most particles are sent")
        XCTAssertEqual(flurries.count, GlobeMirrorState.maxFlurries, "Precondition: the most flurries are sent")
        XCTAssertEqual(SnowGlobeContextItem.considered(items), items)
        XCTAssertEqual(SnowGlobeFlurry.considered(flurries), flurries)
    }

    func testTheScreenSaversSnowNeverSettles() {
        XCTAssertEqual(working.shownByScreenSaver, working)
        var settled = working
        settled.isConnected = false
        XCTAssertEqual(settled.shownByScreenSaver, .calm, "A settled globe is the calm cloud, snow up")
        XCTAssertTrue(GlobeMirrorState.calm.isConnected)
        XCTAssertEqual(GlobeMirrorState.calm.activity, 0)
        XCTAssertTrue(GlobeMirrorState.calm.items.isEmpty)
        XCTAssertTrue(GlobeMirrorState.calm.flurries.isEmpty)
        var settling = working
        settling.flurries = [SnowGlobeFlurry(id: "claude-9", hue: 0.6)]
        XCTAssertEqual(settling.shownByScreenSaver.flurries, [SnowGlobeFlurry(id: "claude-9", hue: 0.6)])
        settling.isConnected = false
        XCTAssertEqual(settling.shownByScreenSaver.flurries, [], "A settled globe shows a flurry")
        XCTAssertNil(GlobeMirrorState.calm.accent)
        var helping = working
        helping.accent = SnowGlobeAccent(hue: 0.76, share: 0.5)
        XCTAssertEqual(helping.shownByScreenSaver.accent, SnowGlobeAccent(hue: 0.76, share: 0.5))
        helping.isConnected = false
        XCTAssertNil(helping.shownByScreenSaver.accent, "A settled globe shows an accent")
        XCTAssertEqual(GlobeMirrorState.calm.snowSaturation, 1, "The calm cloud has the snow's own colors")
        // A settled globe that follows Claude keeps its quieter snow.
        settled.snowSaturation = 0.33
        XCTAssertEqual(settled.shownByScreenSaver, GlobeMirrorState(activity: 0, isConnected: true, items: [], snowSaturation: 0.33))
        var following = working
        following.snowSaturation = 0.33
        XCTAssertEqual(following.shownByScreenSaver, following)
        // Three missed intervals make the timeout.
        XCTAssertEqual(GlobeMirror.timeout, 3 * GlobeMirror.watchInterval)
        XCTAssertNotEqual(GlobeMirror.watching, GlobeMirror.state)
    }

    /// The app and an installed screen saver can be of different builds (the
    /// screen saver is replaced only when asked): the names, the message
    /// format and the timings are an agreement between builds. A change here
    /// needs a new version in the message, and both ends to cope.
    func testTheNamesAndTheMessagesAreWhatAnotherBuildExpects() {
        let tests = GlobeMirror.channel
        XCTAssertFalse(tests.isEmpty, "The tests have no channel of their own")
        XCTAssertTrue(GlobeMirror.watching.rawValue.hasSuffix(tests), "The tests ask on the real channel")
        XCTAssertTrue(GlobeMirror.state.rawValue.hasSuffix(tests), "The tests answer on the real channel")
        GlobeMirror.channel = GlobeMirror.channel(named: nil)   // as in use
        defer { GlobeMirror.channel = tests }
        XCTAssertEqual(GlobeMirror.watching.rawValue, "SnowGlobe.screensaver.watching")
        XCTAssertEqual(GlobeMirror.state.rawValue, "SnowGlobe.screensaver.state")
        XCTAssertEqual(GlobeMirror.watchInterval, 2)
        XCTAssertEqual(GlobeMirror.timeout, 6)
        let state = GlobeMirrorState(activity: 0.5, isConnected: true, items: [
            SnowGlobeContextItem(id: "claude-1", emphasis: .attention, hue: 0.1),
            SnowGlobeContextItem(id: "claude-5", emphasis: .attentionWithRipple, hue: 0.1),
            SnowGlobeContextItem(id: "claude-3", hue: 0.6, form: .bead),
            SnowGlobeContextItem(id: "claude-6", hue: 0.42, form: .ring),
            SnowGlobeContextItem(id: "claude-2", state: .committed),
        ], flurries: [SnowGlobeFlurry(id: "claude-4", hue: 0.6, saturation: 0.9)], snowSaturation: 0.33)
        XCTAssertEqual(state.encoded, #"{"activity":0.5,"connected":true,"flurries":[{"hue":0.6,"id":"claude-4","saturation":0.9}],"items":[{"committed":false,"emphasis":"attention","form":"large","hue":0.1,"id":"claude-1"},{"committed":false,"emphasis":"ripple","form":"large","hue":0.1,"id":"claude-5"},{"committed":false,"emphasis":"normal","form":"bead","hue":0.6,"id":"claude-3"},{"committed":false,"emphasis":"normal","form":"ring","hue":0.42,"id":"claude-6"},{"committed":true,"emphasis":"normal","form":"large","id":"claude-2"}],"snowSaturation":0.33,"version":6}"#)
        var helping = state
        helping.accent = SnowGlobeAccent(hue: 0.76, share: 0.75)
        XCTAssertEqual(helping.encoded, #"{"accent":{"hue":0.76,"share":0.75},"activity":0.5,"connected":true,"flurries":[{"hue":0.6,"id":"claude-4","saturation":0.9}],"items":[{"committed":false,"emphasis":"attention","form":"large","hue":0.1,"id":"claude-1"},{"committed":false,"emphasis":"ripple","form":"large","hue":0.1,"id":"claude-5"},{"committed":false,"emphasis":"normal","form":"bead","hue":0.6,"id":"claude-3"},{"committed":false,"emphasis":"normal","form":"ring","hue":0.42,"id":"claude-6"},{"committed":true,"emphasis":"normal","form":"large","id":"claude-2"}],"snowSaturation":0.33,"version":6}"#)
        // Shapes without color: a bead's followers, and a flurry's ripple
        // from a particle or from the middle.
        var shaped = state
        shaped.items[2].followers = SnowGlobeContextItem.Followers(count: 3, hue: 0.76)
        shaped.flurries = [SnowGlobeFlurry(id: "claude-4", hue: 0.6, saturation: 0.9, ripple: .item("claude-3")),
                           SnowGlobeFlurry(id: "claude-7", hue: 0.1, ripple: .center)]
        XCTAssertEqual(shaped.encoded, #"{"activity":0.5,"connected":true,"flurries":[{"hue":0.6,"id":"claude-4","ripple":{"from":"item","id":"claude-3"},"saturation":0.9},{"hue":0.1,"id":"claude-7","ripple":{"from":"center"},"saturation":0.6}],"items":[{"committed":false,"emphasis":"attention","form":"large","hue":0.1,"id":"claude-1"},{"committed":false,"emphasis":"ripple","form":"large","hue":0.1,"id":"claude-5"},{"committed":false,"emphasis":"normal","followers":{"count":3,"hue":0.76},"form":"bead","hue":0.6,"id":"claude-3"},{"committed":false,"emphasis":"normal","form":"ring","hue":0.42,"id":"claude-6"},{"committed":true,"emphasis":"normal","form":"large","id":"claude-2"}],"snowSaturation":0.33,"version":6}"#)
        XCTAssertEqual(GlobeMirrorState(encoded: shaped.encoded), shaped)
        // The messages of the versions before, as an app or a screen saver
        // of an earlier build sends them, are not read.
        XCTAssertNil(GlobeMirrorState(encoded: #"{"activity":0.5,"connected":true,"flurries":[{"hue":0.6,"id":"claude-4","saturation":0.9}],"items":[{"committed":false,"emphasis":"attention","form":"large","hue":0.1,"id":"claude-1"},{"committed":false,"emphasis":"ripple","form":"large","hue":0.1,"id":"claude-5"},{"committed":false,"emphasis":"normal","form":"bead","hue":0.6,"id":"claude-3"},{"committed":false,"emphasis":"normal","form":"ring","hue":0.42,"id":"claude-6"},{"committed":true,"emphasis":"normal","form":"large","id":"claude-2"}],"snowSaturation":0.33,"version":5}"#))
        XCTAssertNil(GlobeMirrorState(encoded: #"{"activity":0.5,"connected":true,"flurries":[{"hue":0.6,"id":"claude-4","saturation":0.9}],"items":[{"attention":true,"bead":false,"committed":false,"hue":0.1,"id":"claude-1"},{"attention":false,"bead":true,"committed":false,"hue":0.6,"id":"claude-3"},{"attention":false,"bead":false,"committed":true,"id":"claude-2"}],"snowSaturation":0.33,"version":4}"#))
        XCTAssertNil(GlobeMirrorState(encoded: #"{"activity":0.5,"connected":true,"flurries":[{"hue":0.1,"id":"claude-4"}],"items":[{"attention":true,"bead":false,"committed":false,"hue":0.1,"id":"claude-1"},{"attention":false,"bead":true,"committed":false,"hue":0.6,"id":"claude-3"},{"attention":false,"bead":false,"committed":true,"id":"claude-2"}],"snowSaturation":0.33,"version":3}"#))
        XCTAssertNil(GlobeMirrorState(encoded: #"{"activity":0.5,"connected":true,"items":[{"attention":true,"bead":false,"committed":false,"hue":0.1,"id":"claude-1"},{"attention":false,"bead":true,"committed":false,"hue":0.6,"id":"claude-3"},{"attention":false,"bead":false,"committed":true,"id":"claude-2"}],"snowSaturation":0.33,"version":2}"#))
        XCTAssertNil(GlobeMirrorState(encoded: #"{"activity":0.5,"connected":true,"items":[{"attention":true,"committed":false,"id":"claude-needs-you-1"},{"attention":false,"committed":true,"id":"claude-finished-2"}],"version":1}"#))
    }

    func testOnlyAPlainNameMakesAChannel() {
        XCTAssertEqual(GlobeMirror.channel(named: nil), "", "In use there is no channel")
        XCTAssertEqual(GlobeMirror.channel(named: ""), "")
        XCTAssertEqual(GlobeMirror.channel(named: "check-123"), ".check-123")
        XCTAssertEqual(GlobeMirror.channel(named: "Tests9"), ".Tests9")
        XCTAssertEqual(GlobeMirror.channel(named: "two words"), "")
        XCTAssertEqual(GlobeMirror.channel(named: "a.b"), "")
        XCTAssertEqual(GlobeMirror.channel(named: "caf\u{E9}"), "")
        XCTAssertEqual(GlobeMirror.channel(named: String(repeating: "x", count: 40)).count, 41)
        XCTAssertEqual(GlobeMirror.channel(named: String(repeating: "x", count: 41)), "")
    }

    // MARK: The app's end

    func testTheAppPostsNothingUntilAScreenSaverAsks() {
        let app = publisher()
        app.update(working)
        screenSaverAsks()
        XCTAssertTrue(posted.isEmpty, "The app answered before it was told to listen")
        app.start()
        app.start()   // twice is once
        app.update(GlobeMirrorState(activity: 0.9, isConnected: true, items: []))
        app.update(working)
        XCTAssertTrue(posted.isEmpty, "The app posted with no screen saver watching")
        XCTAssertFalse(app.isWatched)
        XCTAssertEqual(exemptionsTaken, 0)

        screenSaverAsks()
        XCTAssertEqual(posted, [working.encoded], "The answer is what the globe shows now")
        XCTAssertTrue(app.isWatched)
        XCTAssertEqual(exemptionsTaken, 1, "A watched app must not nap")
        XCTAssertEqual(lines.count, 1)
    }

    /// The log line of a watch counts the particles waiting in plain words.
    func testTheLogLineCountsTheParticles() {
        func line(_ items: [SnowGlobeContextItem]) -> String? {
            lines = []
            let app = publisher()
            app.start()
            app.update(GlobeMirrorState(activity: 0.5, isConnected: true, items: items))
            screenSaverAsks()
            app.watchExpired()
            return lines.first
        }
        XCTAssertEqual(line([SnowGlobeContextItem(id: "claude-1"), SnowGlobeContextItem(id: "claude-2", state: .committed)]),
                       "Snow Globe: a screen saver is watching; telling it what the globe shows (now: effort 50 percent, 1 particle, snow up)")
        XCTAssertEqual(line([]),
                       "Snow Globe: a screen saver is watching; telling it what the globe shows (now: effort 50 percent, 0 particles, snow up)")
        XCTAssertEqual(line([SnowGlobeContextItem(id: "claude-1"), SnowGlobeContextItem(id: "claude-2")]),
                       "Snow Globe: a screen saver is watching; telling it what the globe shows (now: effort 50 percent, 2 particles, snow up)")
    }

    func testWhileWatchedTheAppAnswersEveryQuestionAndPostsEveryChange() {
        let app = publisher()
        app.start()
        app.update(working)
        screenSaverAsks()
        // Every question is answered, changed or not: the answer is how the screen saver knows the app is there.
        clock += 2
        screenSaverAsks()
        XCTAssertEqual(posted, [working.encoded, working.encoded])
        // A change is posted at once; the same thing again is not.
        var busier = working
        busier.activity = 0.75
        app.update(busier)
        XCTAssertEqual(posted.last, busier.encoded)
        XCTAssertEqual(posted.count, 3)
        app.update(busier)
        XCTAssertEqual(posted.count, 3, "The same state was posted twice")
        var answered = busier
        answered.items[0].state = .committed
        app.update(answered)
        XCTAssertEqual(posted.count, 4, "A particle that changed was not posted")
        XCTAssertEqual(GlobeMirrorState(encoded: posted.last), answered)
        XCTAssertEqual(exemptionsTaken, 1, "One request to stay out of App Nap, however many questions")
        XCTAssertEqual(exemptionsReturned, 0)
        XCTAssertEqual(lines.count, 1, "One line in the log for a watch, not one per question")
    }

    func testWhenTheScreenSaverFallsSilentTheAppDoes() {
        let app = publisher()
        app.start()
        app.update(working)
        screenSaverAsks()
        XCTAssertEqual(posted.count, 1)
        // Within the timeout the app still posts ...
        clock += GlobeMirror.timeout - 0.1
        app.update(.calm)
        XCTAssertEqual(posted.count, 2)
        // ... and past it, it does not (even before its timer has run out).
        clock += 0.2
        XCTAssertFalse(app.isWatched)
        app.update(working)
        XCTAssertEqual(posted.count, 2, "The app went on posting to a screen saver that had gone")
        XCTAssertEqual(exemptionsReturned, 0)
        // The timer: the app may nap again.
        app.watchExpired()
        XCTAssertEqual(exemptionsReturned, 1, "The app stayed out of App Nap after the screen saver had gone")
        app.watchExpired()
        XCTAssertEqual(exemptionsReturned, 1)
        XCTAssertEqual(lines.count, 2)

        // The next screen saver is answered afresh, with what the globe shows then,
        // although that is what was last posted to the one before.
        app.update(.calm)
        XCTAssertEqual(posted.count, 2)
        screenSaverAsks()
        XCTAssertEqual(posted.count, 3)
        XCTAssertEqual(posted.last, GlobeMirrorState.calm.encoded)
        XCTAssertEqual(exemptionsTaken, 2)
        XCTAssertTrue(app.isWatched)
        // A timer that fires early (the Mac slept meanwhile) ends the watch too;
        // a screen saver that is still there asks again and all is as before.
        app.watchExpired()
        XCTAssertFalse(app.isWatched)
        XCTAssertEqual(exemptionsReturned, 2)
        app.update(working)
        XCTAssertEqual(posted.count, 3)
        screenSaverAsks()
        XCTAssertEqual(posted.last, working.encoded)
    }

    /// The app is told when a watch begins and when it ends, once each,
    /// not at every question in between.
    func testTheAppIsToldWhenAWatchBeginsAndEnds() {
        let app = publisher()
        var changes: [Bool] = []
        app.onWatchChange = { changes.append($0) }
        app.start()
        screenSaverAsks()
        XCTAssertEqual(changes, [true], "The first question begins a watch")
        clock += 2
        screenSaverAsks()
        XCTAssertEqual(changes, [true], "A question within a watch was reported as a change")
        clock += GlobeMirror.timeout + 1
        app.watchExpired()
        XCTAssertEqual(changes, [true, false], "The end of the watch was not reported")
        app.watchExpired()
        XCTAssertEqual(changes, [true, false], "A watch that had ended was ended again")
        screenSaverAsks()
        XCTAssertEqual(changes, [true, false, true], "A later question begins a watch again")
    }

    /// The system's notices that a screen saver session is over end the
    /// watch at once, as the timer would; the second of them, or one with
    /// no watch, does nothing; a screen saver that is still there asks
    /// again and the watch begins afresh.
    func testTheEndOfAScreenSaverSessionEndsTheWatchAtOnce() {
        let app = publisher()
        var changes: [Bool] = []
        app.onWatchChange = { changes.append($0) }
        app.start()
        for name in GlobeMirror.sessionEndNotices { center.post(name: name, object: nil) }
        XCTAssertEqual(changes, [], "A notice with no watch was reported")
        XCTAssertEqual(lines.count, 0, "A notice with no watch was logged")
        XCTAssertEqual(exemptionsReturned, 0)

        for name in GlobeMirror.sessionEndNotices {
            lines = []
            changes = []
            screenSaverAsks()
            XCTAssertTrue(app.isWatched)
            clock += 1
            center.post(name: name, object: nil)
            XCTAssertFalse(app.isWatched, "\(name.rawValue) did not end the watch")
            XCTAssertEqual(changes, [true, false], "\(name.rawValue) did not report the end of the watch")
            XCTAssertEqual(lines.count, 2)
            XCTAssertEqual(lines.last, "Snow Globe: the screen saver is no longer watching (told 1 times in 1 seconds)")
            // A change after the end is not posted.
            app.update(app.state == working ? .calm : working)
        }
        XCTAssertEqual(exemptionsTaken, 2)
        XCTAssertEqual(exemptionsReturned, 2, "The app stayed out of App Nap after the session ended")
        XCTAssertEqual(posted.count, 2, "The app went on posting after the session ended")

        // Both notices, as the system posts them: one end, logged once.
        lines = []
        changes = []
        screenSaverAsks()
        for name in GlobeMirror.sessionEndNotices { center.post(name: name, object: nil) }
        XCTAssertEqual(changes, [true, false])
        XCTAssertEqual(lines.count, 2, "The second notice was logged as another end")
        XCTAssertEqual(exemptionsReturned, 3)

        // A screen saver that is still there asks again.
        screenSaverAsks()
        XCTAssertTrue(app.isWatched)
        XCTAssertEqual(changes, [true, false, true])
        XCTAssertEqual(exemptionsTaken, 4)
    }

    /// The app's own timer ends the watch (nothing here does it for the app),
    /// and each question puts the end off. With a timeout of one second the
    /// timer comes a second and a half after a question; the second question,
    /// at half a second, has a full second in which to cancel the first's.
    func testTheWatchEndsByItself() throws {
        let ended = expectation(description: "the app may nap again")
        ended.assertForOverFulfill = false
        var endings: [Date] = []
        let app = GlobeMirrorPublisher(center: center, post: { _ in }, timeout: 1,
                                       leaveAppNap: { [unowned self] in self.exemptionsTaken += 1; return NSObject() },
                                       allowAppNap: { _ in endings.append(Date()); ended.fulfill() }, log: { _ in })
        app.start()
        screenSaverAsks()
        XCTAssertTrue(app.isWatched)
        var secondQuestion = Date.distantFuture
        let asked = expectation(description: "asked again")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                secondQuestion = Date()
                self.screenSaverAsks()
            }
            asked.fulfill()
        }
        wait(for: [asked, ended], timeout: 15)
        XCTAssertEqual(exemptionsTaken, 1, "The watch ended between two questions half a second apart (or this Mac stalled for a second)")
        XCTAssertEqual(endings.count, 1)
        XCTAssertFalse(app.isWatched)
        // Not before the second question's own time was up.
        XCTAssertGreaterThan(try XCTUnwrap(endings.first).timeIntervalSince(secondQuestion), 1.2,
                             "The first question's timer ended a watch that a second question had renewed")
    }

    // MARK: The screen saver's end

    func testTheFollowerShowsTheCalmCloudUntilTheAppAnswers() {
        let saver = follower()
        var changes = 0
        saver.onChange = { changes += 1 }
        XCTAssertEqual(saver.shown, .calm)
        appPosts(working.encoded)
        XCTAssertEqual(saver.shown, .calm, "A follower that never asked was listening")
        XCTAssertEqual(asked, 0)

        saver.keepWatching()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(saver.shown, .calm)
        appPosts(working.encoded)
        XCTAssertEqual(saver.shown, working)
        XCTAssertEqual(changes, 1)
        // The same answer again is no change; another is.
        appPosts(working.encoded)
        XCTAssertEqual(changes, 1)
        var settled = working
        settled.isConnected = false
        appPosts(settled.encoded)
        XCTAssertEqual(saver.shown, .calm, "The screen saver's snow never settles")
        XCTAssertEqual(changes, 2)
        appPosts(GlobeMirrorState(activity: 0, isConnected: false, items: []).encoded)
        XCTAssertEqual(changes, 2, "Settled one way or another looks the same here")
        // What is not the app's message changes nothing.
        appPosts(working.encoded)
        appPosts("anything")
        appPosts(nil)
        center.post(name: GlobeMirror.state, object: 42)
        XCTAssertEqual(saver.shown, working)
        XCTAssertEqual(changes, 3)
    }

    /// Counts how often something starts listening.
    private final class CountingCenter: NotificationCenter, @unchecked Sendable {
        var listeners = 0
        override func addObserver(_ observer: Any, selector: Selector, name: NSNotification.Name?, object: Any?) {
            listeners += 1
            super.addObserver(observer, selector: selector, name: name, object: object)
        }
    }

    /// It is called every second for as long as a screen saver runs: it must
    /// not start listening afresh each time (every answer would then be
    /// handled once more for each second gone by).
    func testTheFollowerListensOnce() {
        let counting = CountingCenter()
        let saver = GlobeFollower(center: counting, post: {}, now: { [unowned self] in self.clock }, log: { _ in })
        XCTAssertEqual(counting.listeners, 0, "A follower that was never asked to watch is listening")
        for _ in 0..<50 {
            saver.keepWatching()
            clock += 1
        }
        XCTAssertEqual(counting.listeners, 1)
        counting.post(name: GlobeMirror.state, object: working.encoded)
        XCTAssertEqual(saver.shown, working)
    }

    func testTheFollowerAsksEveryTwoSecondsHoweverOftenItIsCalled() {
        let saver = follower()
        saver.keepWatching()
        saver.keepWatching()   // a second screen's stage, in the same instant
        XCTAssertEqual(asked, 1)
        for _ in 0..<20 {      // two stages, each once a second, for ten seconds
            clock += 0.5
            saver.keepWatching()
        }
        XCTAssertEqual(asked, 6)
        // After a long pause (nobody could see the cloud) it asks at once.
        clock += 600
        saver.keepWatching()
        XCTAssertEqual(asked, 7)
    }

    /// The stages' once-a-second timer is never quite on time. A call that
    /// comes a hair early must not put the question off by a whole second
    /// (the app would then be asked every three seconds, not every two).
    func testATimerThatIsNeverQuiteOnTimeStillAsksEveryTwoSeconds() {
        let saver = follower()
        let start = clock
        saver.keepWatching()   // second 0
        for (tick, drift) in [-0.004, 0.003, -0.002, -0.006, 0.005, -0.001, -0.003, 0.002, -0.005, 0.001].enumerated() {
            clock = start + Double(tick + 1) + drift
            saver.keepWatching()
        }
        XCTAssertEqual(asked, 6, "In ten seconds the app was asked \(asked - 1) more times, not 5")
        // The slack is small: a second screen's timer, out of step with the first, does not double the questions.
        clock = start + 10.001 + 1.7
        saver.keepWatching()
        XCTAssertEqual(asked, 6, "Asked again after 1.7 seconds")
        clock += 0.1
        saver.keepWatching()
        XCTAssertEqual(asked, 7)
        XCTAssertLessThanOrEqual(GlobeFollower.slack, 0.5)
    }

    func testAnAnswerIsBelievedForSixSecondsAndTheLogSaysWhenTheAppFallsSilent() {
        let saver = follower()
        saver.keepWatching()
        appPosts(working.encoded)
        XCTAssertEqual(lines.count, 1, "The first answer is written to the log")
        appPosts(working.encoded)
        appPosts(GlobeMirrorState.calm.encoded)
        appPosts(working.encoded)
        XCTAssertEqual(lines.count, 1, "One line when the app first answers, not one per answer")
        for _ in 0..<5 {
            clock += 1
            saver.keepWatching()
        }
        XCTAssertEqual(saver.shown, working, "An answer five seconds old was dropped")
        XCTAssertEqual(lines.count, 1)
        clock += 1
        saver.keepWatching()
        XCTAssertEqual(saver.shown, .calm, "An answer six seconds old was still shown")
        // Asked since second 2 with no answer: silent for the log from second 8.
        XCTAssertEqual(lines.count, 1)
        clock += 2
        saver.keepWatching()
        XCTAssertEqual(lines.count, 2, "A silent app was not written to the log")
        clock += 60
        saver.keepWatching()
        XCTAssertEqual(lines.count, 2, "One line for a silence, not one a second")
        // The app is back.
        appPosts(working.encoded)
        XCTAssertEqual(saver.shown, working)
        XCTAssertEqual(lines.count, 3)
        // An app that never answers is written down once as well.
        lines = []
        let alone = follower()
        for _ in 0..<30 {
            alone.keepWatching()
            clock += 1
        }
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(alone.shown, .calm)
    }

    // MARK: Both ends

    /// The two ends, joined as the system joins them: what the app's globe
    /// shows arrives at the screen saver, and both fall silent together.
    func testTheScreenSaverShowsWhatTheAppsGlobeShows() {
        let center = self.center
        let app = GlobeMirrorPublisher(center: center, post: { center.post(name: GlobeMirror.state, object: $0) },
                                   now: { [unowned self] in self.clock },
                                   leaveAppNap: { [unowned self] in self.exemptionsTaken += 1; return NSObject() },
                                   allowAppNap: { [unowned self] _ in self.exemptionsReturned += 1 }, log: { _ in })
        let saver = GlobeFollower(center: center, post: { center.post(name: GlobeMirror.watching, object: nil) },
                                  now: { [unowned self] in self.clock }, log: { _ in })
        var changes = 0
        saver.onChange = { changes += 1 }
        app.start()
        app.update(working)

        XCTAssertEqual(saver.shown, .calm)
        saver.keepWatching()   // a cloud was made
        XCTAssertEqual(saver.shown, working, "The first question was not answered with what the globe shows")
        XCTAssertEqual(changes, 1)
        // Claude goes quiet; the globe calms; so does the cloud, at once.
        var quiet = working
        quiet.activity = 0
        quiet.items = []
        app.update(quiet)
        XCTAssertEqual(saver.shown, quiet)
        XCTAssertEqual(changes, 2)
        // A long session: asked every two seconds, answered every time, never stale.
        for _ in 0..<600 {
            clock += 1
            saver.keepWatching()
            XCTAssertEqual(saver.shown, quiet)
        }
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(exemptionsTaken, 1)
        // The screen saver is dismissed: nothing more is asked, and the app falls silent.
        clock += GlobeMirror.timeout + 1
        app.watchExpired()
        XCTAssertEqual(exemptionsReturned, 1)
        app.update(working)
        XCTAssertEqual(changes, 2, "The app went on posting to a screen saver that had gone")
        XCTAssertEqual(saver.shown, .calm, "The last message outlived its six seconds")
        // The next session starts with what the globe shows then.
        saver.keepWatching()
        XCTAssertEqual(saver.shown, working)
    }

    // MARK: The real channel

    /// Both ends as the app and the screen saver make them, posting through
    /// the system's distributed notifications (on the tests' own channel).
    func testBothEndsPostThroughTheSystemsNotifications() {
        guard !GlobeMirror.channel.isEmpty else {
            return XCTFail("The tests have no channel of their own: this test would post to a running copy of the app")
        }
        let app = GlobeMirrorPublisher(leaveAppNap: { NSObject() }, allowAppNap: { _ in }, log: { _ in })
        let saver = GlobeFollower(log: { _ in })
        app.start()
        app.update(working)
        let answered = expectation(description: "the app's answer arrived")
        saver.onChange = { answered.fulfill() }
        saver.keepWatching()
        wait(for: [answered], timeout: 10)
        XCTAssertEqual(saver.shown, working)
        XCTAssertTrue(app.isWatched)
        // A change is posted without being asked for.
        let changed = expectation(description: "the change arrived")
        saver.onChange = { changed.fulfill() }
        app.update(.calm)
        wait(for: [changed], timeout: 10)
        XCTAssertEqual(saver.shown, .calm)
        saver.onChange = nil
        app.watchExpired()
    }

    /// The app's model, with a mirror on the tests' own channel, answers a
    /// screen saver through the system's distributed notifications with what
    /// its globe shows, and posts what changes.
    func testTheModelAnswersAScreenSaverWithWhatItsGlobeShows() {
        guard !GlobeMirror.channel.isEmpty else {
            return XCTFail("The tests have no channel of their own: this test would post to a running copy of the app")
        }
        let app = GlobeMirrorPublisher(leaveAppNap: { NSObject() }, allowAppNap: { _ in }, log: { _ in })
        let model = DemoModel(source: .manual, claude: ClaudeActivityMonitor(source: FakeSource()), defaults: nil,
                              mirror: app, globe: GlobeDisplay(effort: 0.5, connected: true, items: []))
        model.attachFile()
        let saver = GlobeFollower(log: { _ in })
        let answered = expectation(description: "the model's answer arrived")
        saver.onChange = { answered.fulfill() }
        saver.keepWatching()
        wait(for: [answered], timeout: 10)
        XCTAssertEqual(saver.shown, model.globe.mirrored)
        XCTAssertEqual(saver.shown.items.map(\.id), ["file-1"])
        let changed = expectation(description: "the change arrived")
        saver.onChange = { changed.fulfill() }
        model.effort = 0.75
        wait(for: [changed], timeout: 10)
        XCTAssertEqual(saver.shown, model.globe.mirrored)
        XCTAssertEqual(saver.shown.activity, 0.75)
        saver.onChange = nil
        app.watchExpired()
    }
}
