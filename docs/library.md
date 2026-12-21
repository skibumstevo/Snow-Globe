# The library

This page describes the Snow Globe library, the globe as a Swift package for your own app, and what this fork adds to it.

[Back to Snow Globe](../README.md)

Snow Globe is a SwiftUI activity indicator: Metal particles moving inside a glass sphere. At rest a calm white cloud circulates against the glass. Rising effort adds color, sparkle, opposing currents and collisions. The library can also reshape the particles into the waveform of speech; the app in this repository has no voice. Disconnecting lets them fall and settle at the bottom.

The globe and its library are by Scott Ryder ([Tessera-Technology/Snow-Globe](https://github.com/Tessera-Technology/Snow-Globe)), under the BSD 3-Clause License. This repository is a fork of it, starting from his release 1.1.0. It adds:

- **A floating desktop globe.** It sits above other windows, is dragged by its sphere, resizes by scroll or pinch, and goes to the center of the screen at full size on a double-click.
- **Following Claude Code.** The globe can show what the Claude Code sessions on this Mac are doing: a small blue bead for each session at work, which grows into a pulsing amber particle when the session needs you and into a mint one when it has finished. The snow is white meanwhile, and takes color only for a few seconds when something has just happened; while sub-agents are at work, part of the snow in the crossing rings is violet.
- **A screen saver** that shows what the app's globe shows, installed from the app.
- **The snow without its glass** (`presentation: .cloud`) and the globe as a plain AppKit view (`SnowGlobeNSView`), which the screen saver uses.
- **Long running.** The animation clocks are kept as `Double` and sent to the GPU modulo a fixed period, so the globe runs for days without its motion drifting or stopping.
- **Rest when unseen.** Drawing stops while nobody can see the globe and once disconnected snow has settled.
- **Context particles that ask for attention** (`emphasis: .attention`).
- **App comforts:** a menu on a right-click of the globe, an icon in the Dock, the menu bar or both, Open at login, remembered settings and launch options that report typing mistakes.
- **Updates of the app**, with [Sparkle](https://sparkle-project.org): it asks before it looks, and installs nothing until you choose to.

## Requirements

- **The library:** macOS 14 or later, or iOS/iPadOS 17 or later, with a Metal GPU. Swift tools 5.9 or later. No third-party dependencies.

The library is written for iOS as well, but only the Mac side is built and tested here.

## Adding the package

Add this repository as a Swift package, not Scott's release: his release does not have what this page describes. With a checkout beside your project:

```swift
dependencies: [.package(path: "../Snow-Globe")],
targets: [.target(name: "MyApp", dependencies: [.product(name: "SnowGlobe", package: "Snow-Globe")])]
```

In Xcode, use **File › Add Package Dependencies… › Add Local…**. To add it by URL instead, use this repository's URL. A local package's identity is its folder name, so change `package:` if the folder has another name. Swift Package Manager supplies the code and the shaders; do not add `Sources/` or `Particles.metal` to your app's target.

## The SwiftUI view

```swift
import SnowGlobe

SnowGlobeView(activity: effort, isConnected: connected)
    .frame(width: 280, height: 280)
```

`activity` runs from 0 (idle) to 1 (full effort); the globe smooths it itself. Keep the view's identity stable: changing its `.id(...)` restarts the simulation. The sphere uses about 89% of the shorter side of its frame. Below 360 points across, particles, trails and glow are scaled down so a small globe does not turn into a white blur. `SnowGlobeView` also takes `configuration`, `speechMeter`, `glassBackdrop`, `motion`, `contextItems`, `contextItemsDescription`, `flurries`, `accent`, `isPaused`, `visibility` and `onError`.

Set `isConnected` to `false` when your agent disconnects: the particles fall, slide against the glass and settle. On reconnect they rise into the current for `activity`; set `activity` to 0 first for a calm arrival. `isConnected` is only a picture: the package opens no connection.

## The configuration

`SnowGlobeConfiguration.default` holds the tuned defaults. Each `*Range` static property gives a setting's range; values outside it are clamped when they reach the renderer.

| Setting | Default | Range and meaning |
| --- | --- | --- |
| `appearance` | `.dark` | `.dark`, `.light`, or `.automatic` from the color scheme |
| `shape` | `.ring` | `.ring` or `.disc`, how particles are spread |
| `particleCount` | 10,000 | 10 to 33,600; the limit at full effort, fewer at rest |
| `particleSize` | 1.75 | 0.5 to 20 |
| `idleSpeed` | 4 | 0.5 to 4 |
| `trailLength` | 0.30 | 0 to 1 |
| `speakingTrailLength` | 0.50 | 0 to 1; flowing speech only |
| `speechMode` | `.live` | `.live` waveform or `.flowing` ribbons |
| `speechExpression` | 1 | 0 to 2; 0 turns off speech motion and light |
| `flashFactor` | 3 | 0 to 8; voice light, above 1 into HDR headroom |
| `transparentBackground` | `false` | Clear outside the sphere, for overlays |
| `glassEffect` | 0.45 | 0 to 1; bending through the glass, strongest near the rim |
| `opacity` | 1 | 0 to 1; the glass body only, not the particles |
| `motionSensitivity` | 1 | 0 to 2; how strongly `motion` stirs the snow |
| `preferredFramesPerSecond` | `nil` | A drawing rate, 30 at least; `nil` follows the display |
| `presentation` | `.globe` | `.globe`, or `.cloud` for the snow alone on black |
| `cloudScale` | 1 | 0.5 to 4; the cloud's size relative to the globe |
| `cloudFadeStart` | 0.30 | 0 to 0.9; where the cloud's outline starts to fade |
| `snowSaturation` | 1 | 0 to 1; turns the snow's own colors toward the snow's white: 1 is the snow's own colors, 0 leaves every grain white whatever the effort. Context particles, their breakups and flurries keep their colors |

`preferredFramesPerSecond` is a preference: MetalKit draws at the nearest rate the display allows. It does not change how fast the snow moves.

**The cloud.** With `presentation: .cloud` the snow is drawn alone on opaque black, with no glass and no rim. Each particle dims by where it is on screen, from `cloudFadeStart` of the radius out to just inside where the glass would be, so no edge shows. At `cloudScale` 1 the cloud is as large as the globe; above about 1.12 it runs off the view's shorter edges. `appearance`, `transparentBackground`, `glassEffect` and `opacity` do not apply to it.

## Context items

Context items are files your agent can see. Pass the whole list on every update; the globe compares it with the last one.

```swift
files.append(SnowGlobeContextItem(id: attachment.id))                     // a large particle appears
files.removeAll { $0.id == deleted.id }                                   // it fades out
for i in files.indices { files[i].state = .committed }                    // each breaks up into the stream
SnowGlobeView(activity: effort, contextItems: files)
```

- Each **pending** item is a large particle on its own ring, up to six, each in its own hue. More wait for a free place.
- A **committed** item's particle breaks up into sparkling fragments in its color over about a second. Committed items can be dropped at any time; a breakup finishes by itself. The particle count does not change.
- `emphasis: .attention` makes a pending particle swell to 1.4 times its size and back about once a second. Change it on the same id at any time; the pulse fades in or out.
- `emphasis: .attentionWithRipple` pulses as `.attention` does, and while the particle is pending a thin ring leaves its edge about every 1.2 seconds and widens as it fades, so that it can be told from a steady particle by more than its swelling.
- `hue` (0 to 1 around the color wheel) gives a particle a color of its own; without one it takes its place's hue.
- `form: .bead` makes a particle a small light, about half as wide, in a lighter and brighter shade of its hue.
- `form: .ring` makes a particle an open ring: its light in a band at its edge, its middle clear.
- `followers` strings small dots out behind a pending particle of any form, along the path it has just traveled, one for each of `count` up to `SnowGlobeContextItem.Followers.maxCount` (4), in a pale shade of their `hue` (a darker one in the light appearance), so that something about the particle shows by shape as well as by color. The dots are the same size and the same distance apart behind a bead, a large particle and a ring; the first stands clear of the particle's edge, and as the particle changes form the dots slide to their new distance. Each dot comes and goes over half a second, and the dots fade as the particle breaks up or fades. A dot that the particle's path brings back over the particle, as when the particle has only just appeared or turns on the screen, fades until it is clear again.
- Change the hue or the form on the same id while the item is pending, and the particle eases into it in about 0.4 seconds, size and color together. A particle that is breaking up or fading keeps the look it had.
- Use stable, unique ids. The view's accessibility value counts the attached files, unless the host says what its items are with `contextItemsDescription`.
- The globe considers the first `SnowGlobeContextItem.maxListed` (64) items of a list, and no item whose id is longer than `SnowGlobeContextItem.maxIDLength` (256) bytes of UTF-8. What it does not consider is as if it were not listed: it gets no particle and is not counted. So the particles' bookkeeping and the work of each frame stay within a fixed bound whatever the list; a new list costs one comparison with the last.

## Flurries

A flurry is a passing sign that something has just happened: for five seconds part of the snow takes its hue and fades back to its own color. List flurries as you list context items, by name and hue, and pass the whole list on every update.

```swift
flurries.append(SnowGlobeFlurry(id: "event-\(number)", hue: 0.42))   // part of the snow turns mint for a moment
SnowGlobeView(activity: effort, contextItems: files, flurries: flurries)
```

- A flurry begins when the globe is first given its name and lasts `SnowGlobeFlurry.duration` (5 seconds), whatever the list says afterwards. A name that stays listed does not begin again, but one dropped and listed again may, so give no name twice; drop a flurry from the list once its time is over.
- `saturation` (0 to 1) is how deep its color is; without one it is `SnowGlobeFlurry.defaultSaturation`, 0.6.
- The globe shows two at a time; a third takes the older one's place.
- `ripple` sends one wide ripple as the flurry begins, so that the moment shows by shape as well as by color: a thin ring in a bead's shade of the flurry's hue that leaves once, widens to nine times a bead's radius and fades within `SnowGlobeFlurry.rippleDuration` (1.6 seconds). `.item(id)` sends it from the particle of that context item, wherever the particle goes meanwhile; while the item has no particle nothing is drawn. `.center` sends it from the middle of the globe. Up to `SnowGlobeFlurry.maxRipples` (4) run at once; a fifth takes the place of the oldest.
- A globe made while a flurry is listed begins it then. `SnowGlobeNSView` takes the same list as its `flurries` property.
- The globe considers the last `SnowGlobeFlurry.maxListed` (16) flurries of a list, the newest when the list runs from oldest to newest, and none whose id is longer than `SnowGlobeFlurry.maxIDLength` (256) bytes of UTF-8; what it does not consider is as if it were not listed. It tracks no more than those and the two newest still running, so its bookkeeping and the work of each frame stay within a fixed bound whatever the list; a new list costs one comparison with the last.

## Accents

An accent marks a share of the activity as being of a second kind. The snow circulates in a main ring and, as the activity grows, in up to four crossing rings. The crossing rings that carry the accent's share, counted from the last one to appear, show part of their grains in a pale shade of its hue; the main ring never does.

```swift
SnowGlobeView(activity: effort, accent: SnowGlobeAccent(hue: 0.76, share: 0.5))   // half of the activity, in violet
```

- `share` runs from 0 to 1. With a share of 0, or at an activity too low for crossing rings, nothing shows.
- Pass the accent as it is on every update, and nil when there is none; a change of the share eases in over about a second. `SnowGlobeNSView` takes it as its `accent` property.

## Speech

The app in this repository does not use this.

Keep one `SpeechMeter` per globe and feed it samples timed to the audio being heard, not to when text is made. `SpeechEnvelope` analyzes a local audio file of at most five minutes (`SpeechEnvelope.maximumDuration`) that fills at most 128 MiB once decoded (`SpeechEnvelope.maximumDecodedBytes`, enough for five minutes of 48 kHz stereo); it throws for a longer or larger file before reading any of its audio. Here `player` is an `AVAudioPlayer` playing it:

```swift
let meter = SpeechMeter()
let envelope = try SpeechEnvelope(url: audioURL)
meter.store(.zero, sessionActive: true)                       // before playback starts
meter.store(envelope.sample(at: player.currentTime),          // about 60 times a second
            waveform: envelope.waveform(at: player.currentTime))
meter.store(.zero, sessionActive: false)                      // on completion or cancel
SnowGlobeView(activity: effort, speechMeter: meter)
```

For another source, call `meter.store(SIMD2(level, onsetAccent), waveform: peaks, sessionActive: true)`. Level and onset accent run from 0 to 1. `peaks` is exactly 512 `SIMD2<Float>` pairs spanning the latest 0.48 seconds, oldest first: `.x` is the minimum (−1 to 0), `.y` the maximum (0 to 1). Keep the session active through pauses between sentences, and end it when speech really ends. The **live** mode needs real peaks; for a loudness-only source use `.flowing` and leave out `waveform:`. Release 1.1.0 (the git tag `1.1.0`) has a complete example in `Examples/SnowGlobeDemo/SpeechController.swift`.

**Speech keeps going after the audio ends.** Store `meter.store(.zero, sessionActive: false)` on completion and on cancel.

## Motion

```swift
@State private var motion = GlobeMotion()
SnowGlobeView(isConnected: connected, motion: motion)
```

With `motion`, moving the window on macOS stirs the snow: starting, stopping and turning push it; a steady glide does not. `motion.shake()` gives a repeatable shake. `motion.update(acceleration:gravity:)` takes device motion (x right, y up, z toward the viewer; acceleration in globe radii per second squared, without gravity). Keep one `GlobeMotion` per globe. Without it the globe ignores motion.

## The floating panel (macOS)

```swift
let capture = DesktopGlassCapture()
let host = NSHostingView(rootView: SnowGlobeView(activity: activity, configuration: settings,
                                                glassBackdrop: capture.backdrop))
let panel = FloatingSnowGlobePanel(options: .init(size: 360, appearsOnAllSpaces: true,
                                                  frameAutosaveName: "Globe"), capture: capture)
panel.desktopRefraction = true
panel.userDidResize = { size in model.globeSize = size }   // store it; setting it back is safe
panel.show(host, beside: controlsWindow)
```

`Options` holds `size` (64 to 3,000 points), `level`, `appearsOnAllSpaces`, `frameAutosaveName` (save the place in UserDefaults and restore it) and `gestureSizeRange` (the sizes a scroll, pinch or double-click may reach, also limited to `largestSize`, what fits the screen). The panel provides the drag, scroll, pinch and double-click described under [The floating globe](manual.md#the-floating-globe). `userDidResize` reports each size the user chose, once; sizes set through `options` are never reported. `menu` is the menu a right-click on the sphere opens (a Control-click and a secondary click too), at the pointer, placed by AppKit like any view's contextual menu; it does not open during a drag, and the window's clear corners have none. `hide()` takes the panel off screen; moving the same hosting view between the panel and a window keeps the globe's history. The first time it is shown, the panel takes its saved place if `frameAutosaveName` has one; otherwise `show(_:beside:)` puts it to the right of the window given (without one, to the right of the main screen's middle), and `show(_:centeredAt:)` centers it on the point given. Either way it is kept inside the visible frame, and that first place is its home, which resizing and the double-click go back to. Later showings leave it where it is.

`DesktopGlassCapture` fills the backdrop with the desktop under the panel. It never asks for Screen Recording by itself: call `enable()` from a control the user presses. Its `state` and `message` say how it stands. `GlassBackdrop` also takes your own BGRA Display P3 pixel buffers.

## The AppKit view (macOS)

`SnowGlobeNSView` is the same globe for hosts that are not SwiftUI, with the same inputs as properties. `invalidate()` stops it and frees its renderer (about 140 MB) at once.

```swift
let globe = SnowGlobeNSView(frame: bounds, activity: 0.3, configuration: settings, visibility: .presentation)
```

`visibility` (also on `SnowGlobeView`) says how the globe tells whether anybody can see it: `.window` (the default) trusts the window's reports and pauses while it is covered; `.presentation` asks Core Animation whether its frames reach a screen and reports it, but goes on drawing either way, since the report can be wrong (on a busy Mac the confirmations can stay away from frames that are shown); `.unchecked` does not ask. Under `.presentation`, `isUnseen` is true after two seconds with no frame confirmed, `onUnseenChange` reports each change, and `frameCounts` gives the frames drawn, confirmed on screen and reported not shown. What an unseen globe means is the host's to decide.

## How it renders

- The simulation runs at a fixed 120 steps a second on the GPU; drawing follows the display.
- The globe stops drawing and simulating while `isPaused` is true, while nobody can see it, while the screens sleep, and while disconnected snow lies settled. Resuming does not jump.
- Each globe keeps 33,600 particle slots with 256 history samples each for curved trails, about 140 MB in all, whatever `particleCount` is. Profile before showing many globes.
- Highlights above white use `rgba16Float` and extended-linear Display P3 on displays with headroom.
- Shaders load from the package's own bundle (`Bundle.module`). Keep that bundle with the app.
