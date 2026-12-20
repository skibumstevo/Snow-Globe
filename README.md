# Snow Globe

Snow Globe is a SwiftUI activity indicator: Metal particles moving inside a glass sphere. At rest a calm white cloud circulates against the glass. Rising effort adds color, sparkle, opposing currents and collisions. The library can also reshape the particles into the waveform of speech; the app in this repository has no voice. Disconnecting lets them fall and settle at the bottom.

The globe and its library are by Scott Ryder ([Tessera-Technology/Snow-Globe](https://github.com/Tessera-Technology/Snow-Globe)), under the BSD 3-Clause License. This repository is a fork of it, starting from his release 1.1.0. It adds:

- **A floating desktop globe.** It sits above other windows, is dragged by its sphere, resizes by scroll or pinch, and goes to the center of the screen at full size on a double-click.
- **Following Claude Code.** The globe can show what the Claude Code sessions on this Mac are doing: a small blue bead for each session at work, which grows into a pulsing amber particle when the session needs you and into a mint one when it has finished. The snow is white meanwhile, and takes color only for a few seconds when something has just happened; while sub-agents are at work, part of the snow in the crossing rings is violet.
- **A screen saver** that shows what the app's globe shows, installed from the app.
- **The snow without its glass** (`presentation: .cloud`) and the globe as a plain AppKit view (`SnowGlobeNSView`), which the screen saver uses.
- **Long running.** The animation clocks are kept as `Double` and sent to the GPU modulo a fixed period, so the globe runs for days without its motion drifting or stopping.
- **Rest when unseen.** Drawing stops while nobody can see the globe and once disconnected snow has settled.
- **Context particles that ask for attention** (`emphasis: .attention`).
- **App comforts:** a menu-bar item, Open at login, remembered settings and launch options that report typing mistakes.
- **Updates of the app**, with [Sparkle](https://sparkle-project.org): it asks before it looks, and installs nothing until you choose to.

## Requirements

- **The library:** macOS 14 or later, or iOS/iPadOS 17 or later, with a Metal GPU. Swift tools 5.9 or later. No third-party dependencies.
- **The app and the screen saver:** macOS 14 or later. They are built and tested with Xcode 27.3. The app links Sparkle 2.11.0; the screen saver and the library do not.
- **Building** needs Xcode's Metal Toolchain component to compile the shaders. Building the app fetches the Sparkle package from `github.com/sparkle-project/Sparkle`: exactly version 2.11.0, at the revision pinned in `Package.resolved`, and its prebuilt framework, checked against the SHA-256 in Sparkle's own manifest. Xcode keeps them under `build/SourcePackages` and in its cache, `~/Library/Caches/org.swift.swiftpm`.
- An HDR (EDR) display shows highlights above white. Other displays work.

The library is written for iOS as well, but only the Mac side is built and tested here.

## Build, run, test, package

### Build

```sh
./scripts/build.sh MARKETING_VERSION=1.2.0 CURRENT_PROJECT_VERSION=N
```

N is the build number. This builds a universal Release app (Apple silicon and Intel), with the screen saver inside it, at `build/Build/Products/Release/Snow Globe.app`, then checks its signature. Extra arguments go to `xcodebuild` as build settings. A plain `./scripts/build.sh` works too, but the app then has no version number, and so no updater (see Updates).

To run it: `open 'build/Build/Products/Release/Snow Globe.app'`.

**Signing.** `Config/Signing.xcconfig` signs the app ad hoc ("to run locally"), so it builds on any Mac without a certificate. To sign with your own Apple Development certificate, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and fill in your identity, team and bundle identifier. Git ignores that file, and the build picks it up by itself. Keep the same identity and bundle identifier from build to build: macOS then remembers the app's Screen Recording permission. An ad hoc app is asked again after every rebuild.

Signed ad hoc, the app carries the entitlement `com.apple.security.cs.disable-library-validation` (`Config/AdHoc.entitlements`): under the hardened runtime, macOS lets a program load only libraries signed by its own team, and an ad hoc app has no team, so it would refuse Sparkle's framework and the app would not start. When a team is set, by `Config/Local.xcconfig` or by `scripts/release.sh`, the app carries no entitlements file and library validation stays on.

**The Xcode project.** Open `Snow Globe.xcodeproj` and run the **Snow Globe** scheme on My Mac. The project file is the only description of the project; change it in Xcode or by hand. The app uses the library as a local package (`.`): there is no copy of the renderer or the shaders in the app.

### Test

The library's tests, without Xcode's project:

```sh
swift test -c release
```

The GPU tests need a Mac with Metal. They write PNG previews and a `validation.json`; set `SNOW_GLOBE_VALIDATION_OUTPUT` to a folder to choose where. One class alone: `swift test -c release --filter NameOfTestClass`.

One class of the app's tests (or the library's), through the Xcode project:

```sh
xcodebuild -project "Snow Globe.xcodeproj" -scheme 'Snow Globe' -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build test -only-testing:SnowGlobeTests/NameOfTestClass
```

Everything, the way a release is checked:

```sh
./scripts/validate.sh
```

It runs, in order: `scripts/build.sh`; `scripts/check-saver.sh`, which loads the built screen saver the way macOS does, in a stand-in host that shows nothing, and checks that it draws, asks the app what to show and lets go; the same check with `--sandbox`, inside an App Sandbox like the system's; then the whole Xcode test target in Debug, with its result bundle saved as `build/Tests-DATE.xcresult`. The first sandboxed check makes macOS create an empty folder, `~/Library/Containers/local.snowglobe.check-saver`, which can be deleted.

The screen saver's tests work in scratch folders: they never touch the real Screen Savers folder, the real look file or the system's screen saver processes. The library's tests need no speech voice, network or microphone; recorded speech is in `Tests/SnowGlobeTests/Fixtures`. The tests leave no settings files behind: what they save goes to scratch folders, and the window frames AppKit saves for the floating panel's tests are removed afterwards.

### Package

A disk image holds the app and a link to `/Applications`. Opened, its window shows the two side by side as large icons, on a picture of dusk in a snow globe with an arrow from the app to Applications and a line saying to drag it there. The license is inside the app and inside the screen saver.

```sh
./scripts/package.sh
```

It takes the app that `scripts/build.sh` built, makes `build/Snow Globe.dmg` from it (replacing an image already there) and checks the image with `hdiutil verify`. It leaves nothing else behind. `hdiutil` warns that the form it uses is deprecated; it still makes the image.

The window's look comes from two files kept in `scripts/disk-image/`, which `package.sh` copies into the image, hidden:

- `background.tiff`, the picture, at 720 × 440 and at twice that for sharp displays. `python3 scripts/draw-disk-image-background.py` draws it again; it needs Pillow.
- `DS_Store`, the Finder's record of how the window looks: its place and size, no toolbar or sidebar, the size of the icons and their names, the picture and where each icon stands. It goes into the image as `.DS_Store`. It holds nothing else: the picture is found by the volume's name and its path inside the volume, and the record has no dates, no volume or disk identifiers and nothing of the Mac that made it. `python3 scripts/make-disk-image-window.py` writes it from the layout's numbers, without the Finder.

So making an image needs neither the Finder nor a screen. The two scripts are run only when the window's layout or its picture changes.

### Release

A release is a disk image that another Mac opens without anyone getting around macOS's checks on downloaded software. The app, its screen saver and the image are signed with a Developer ID Application certificate; Apple's notary service checks the app and then the image; and Apple's ticket is stapled to both, so that a copy of the app dragged out of the image opens on a Mac that is offline.

It needs three things, once:

- **The certificate.** In Xcode: Settings › Accounts, the team, Manage Certificates, then + and Developer ID Application. It needs a paid Apple Developer account. The release is signed for the certificate's own team; `Config/Local.xcconfig` gives the bundle identifier, as for any signed build (see Signing).
- **The notary sign-in**, kept in the keychain under a name of your choosing: `xcrun notarytool store-credentials NAME`. It asks for the Apple Account, the team and an app-specific password (made at account.apple.com) and keeps them in the keychain.
- **The update key**, which signs every update and the list of updates (see Updates). Sparkle's `generate_keys`, in `build/SourcePackages/artifacts/sparkle/Sparkle/bin/` once a build has fetched the package, makes an Ed25519 key pair. It keeps the private half in the login keychain, as the item "Private key for signing Sparkle updates" (service `https://sparkle-project.org`, account `ed25519`), and prints the public half, which goes into `Examples/SnowGlobeDemo/Info.plist` as `SUPublicEDKey`. `generate_keys -p` prints the public half again; `generate_keys -x FILE` writes the private half to a file, to keep a copy; `generate_keys -f FILE` puts it into the keychain of another Mac.

Each release needs a build number higher than that of every earlier release, and `release-notes/VERSION.md`, where VERSION is the app's version (1.2.0, not the build number): a few lines of Markdown for the person who is offered the update.

Then one command makes the release:

```sh
./scripts/release.sh NAME MARKETING_VERSION=1.2.0 CURRENT_PROJECT_VERSION=N
```

It builds the app signed for release. It then signs the helpers inside Sparkle's framework (`Installer.xpc`, `Downloader.xpc`, `Autoupdate` and `Updater.app`), then the framework, then the app again, each on its own (never with `--deep`), with the Developer ID Application certificate, a secure timestamp and the hardened runtime, as Sparkle's documentation does it. `Autoupdate` comes from Sparkle with the entitlement `com.apple.application-identifier`, which needs a provisioning profile that a release does not have; it is signed without it. Before anything goes to Apple, `release.sh` checks that every program inside the app carries this team's Developer ID Application signature, and stops if one does not. A plain `scripts/build.sh` leaves Sparkle's helpers signed ad hoc, as Sparkle ships them; only `release.sh` signs them.

Then it sends the app to Apple's notary service and waits for the answer, staples the ticket, makes the image with `scripts/package.sh`, signs it, sends it to Apple and staples it in the same way, and checks the result. Last, it adds the image to the list of updates with `scripts/update-feed.sh` (below). It stops at the first thing that fails; when Apple refuses a submission it prints Apple's log of it. If only the last step stops (when there are no release notes yet, for example), the image is finished at `build/Snow Globe.dmg`, and `./scripts/update-feed.sh "build/Snow Globe.dmg"` alone does that step again. `release.sh` uploads the app and the image to Apple and nothing else. It gives the image's path, size and SHA-256.

`./scripts/update-feed.sh IMAGE` adds a finished release image to `appcast.xml`, the list of updates that the app reads. It reads the version, the build number, the bundle identifier and the public key from the app inside the image, which it mounts read-only, out of the Finder's sight. It runs Sparkle's `generate_appcast` in `build/update-feed/`, on the image renamed `Snow-Globe-VERSION.dmg`, the release notes and the list as it was. `generate_appcast` signs the image and the list with the private key from the login keychain, embeds the notes in the new item, keeps every earlier item and makes no delta updates; it keeps a copy of the app in `~/Library/Caches/Sparkle_generate_appcast`. Further options go to `generate_appcast`, so `--ed-key-file FILE` signs with a key kept in a file instead. The script then checks the result, one line each, `ok` or `FAULT`: the new item names this version, build, length and download address; the list names the app's bundle identifier; the image's signature and the list's own hold under the public key inside the image's app; the build is higher than every earlier one; and every earlier item is still there, unchanged. Only if nothing is wrong does the result replace `appcast.xml`, in the working tree and not committed, and the image is left at `build/Snow-Globe-VERSION.dmg`. On a fault it exits 1 and `appcast.xml` stays as it was. It uploads nothing.

The list is an RSS feed signed as a whole. For each release, newest first, it gives the version and the build number, a date, the oldest macOS it runs on (14.0), the release notes, and the image's download address, length and signature. It says nothing about who reads it.

**Publishing a release.** Attach `build/Snow-Globe-VERSION.dmg` to a GitHub release of this repository whose tag is VERSION, so that it can be downloaded from `https://github.com/skibumstevo/Snow-Globe/releases/download/VERSION/Snow-Globe-VERSION.dmg`, the address the list gives. Then commit `appcast.xml` and push it to `main`, last: the app reads the list at `https://raw.githubusercontent.com/skibumstevo/Snow-Globe/main/appcast.xml`, so that push is what offers the update. Pushed before the image is attached, the list would offer a download that is not there.

**Releasing your own copy.** Change `SUFeedURL` in `Examples/SnowGlobeDemo/Info.plist` to the address of your own list and `SUPublicEDKey` to your own public key, and the two addresses at the top of `scripts/update-feed.sh`: where your images are downloaded from, and your project's page. The list names the bundle identifier of the app in the image, the one your `Config/Local.xcconfig` gives, and the app takes only a list that names its own.

`./scripts/check-release.sh IMAGE` looks at any disk image: every check that `release.sh` makes of the image, one line each, `ok` or `FAULT`, and an exit status of 1 if there was a fault. Besides the signatures and Apple's tickets, it checks that the image holds the app, the link, the window's picture and the Finder's record and nothing else, that the picture and the record are the repository's, and that the license inside the app and inside the screen saver is the repository's. Every program inside the app other than the app's and the screen saver's own, found by walking the bundle (Sparkle's framework and its helpers), must be signed by a Developer ID Application certificate of the app's team, with a secure timestamp and the hardened runtime, and carry no entitlement that needs a provisioning profile. The app must not carry `com.apple.security.cs.disable-library-validation`; Sparkle's license inside the app must be the repository's `LICENSE-Sparkle`; and every update setting in `Examples/SnowGlobeDemo/Info.plist` must stand in the app's Info.plist with the same value. Its last check loads the screen saver with `scripts/check-saver.sh`, which runs the screen saver's code, so it does that only for an image of your own: one in which nothing else was found wrong, and whose app and screen saver are signed with the Developer ID Application certificate of a team in this Mac's keychain. For any other image it says that the screen saver was not loaded and why, and exits 1: with faults, the image is not fit; without, the check is incomplete. It mounts the image read-only and out of the Finder's sight, and unmounts it again. It uploads nothing and changes nothing; `spctl` and `stapler validate`, which it runs, are macOS's own checks and may consult Apple.

### What is where

- `Sources/SnowGlobe`: the library, with its shaders in `Shaders/Particles.metal`.
- `Tests/SnowGlobeTests`: the library's tests, including the GPU checks.
- `Examples/SnowGlobeDemo`: the app. Its tests are in `Examples/SnowGlobeDemoTests` and run only through Xcode. Its update settings are in `Examples/SnowGlobeDemo/Info.plist`, which Xcode merges with the keys it makes itself.
- `Examples/SnowGlobeSaver`: the screen saver, `Snow Globe.saver`.
- `Config`: the signing settings, `Signing.xcconfig`, `Local.xcconfig.example`, and `AdHoc.entitlements`, which only a copy signed ad hoc carries.
- `scripts`: `build.sh`, `validate.sh`, `check-saver.sh`, `package.sh`, which makes the disk image, `release.sh`, which makes a release, `check-release.sh`, which checks a disk image, `update-feed.sh`, which adds a release to the list of updates, with its check `update-feed.swift`, `make-icon.py`, which makes the app icon, and `draw-disk-image-background.py` and `make-disk-image-window.py`, which make the two files in `scripts/disk-image/` that give the disk image's window its look.
- `appcast.xml`, the list of updates the app reads, which `update-feed.sh` writes, and `release-notes/`, the notes of each release. Both are there once a first release has been made.
- `LICENSE-Sparkle`: Sparkle's license.

## The app

### The first launch

A first launch is a start that finds neither a remembered tuning nor a chosen activity source: the very first start on a Mac, and the start after **Reset Settings…**. The app then makes the choices itself: the globe floats, 300 points across (less on a screen with less room), and follows Claude; everything else is at its default. No controls window opens. The welcome opens in the middle of the screen with the globe to its right, their middles level; on a screen too narrow for both, the globe stands at the right edge and the welcome as near the middle as that leaves. A globe whose place is still remembered opens there, with the welcome beside it. Launch options win over the first launch's choices as over remembered ones: `--embedded` keeps the globe in the controls, which then open with the welcome in front of them, and `--activity-source manual` starts with Manual.

The welcome has three pages in one window, all one height. The first is a welcome in words: what the globe does, what it follows right now, that everything else is under the snowflake in the menu bar, and what the app reads. The second shows how to move and size the globe. The third is the key of what the globe shows, with two switches under it: **Differentiate without color**, and **Open at login**, off until you switch it on. **Continue** and **Back** turn the pages, and a click on one of the dots at the bottom goes straight to its page. **Done** (or Return on the last page, Escape, the close button or Close in the Window menu) closes it. **Welcome to Snow Globe** in the snowflake menu opens it again at its first page, beside the floating globe (to its left where there is room, else to its right, else in the middle of the screen), or brings it to the front as it is if it is open.

While the welcome is open the app remembers its page. If the app quits then, whoever quits it (you, macOS after a change of Screen Recording permission, a restart of the Mac, a crash), the next start opens the welcome again at that page. Closing it yourself forgets the page, and the next start opens nothing by itself. A first launch is one case of this: it writes down its choices and the welcome's first page at once.

The welcome and the controls share the one Open at login and the one setting Differentiate without color, so each shows what the other did.

### The controls

The controls window, opened by **Show Controls**, shows the globe and its controls. **Activity source** chooses what drives the globe. While it is Claude, a key under the line that says what the app sees shows the three signs, Working, Needs you and Finished, with the switch **Differentiate without color** at its end (on a row of its own in a narrow window); the key's help tells the rest. **Free-floating globe** moves the globe into its own panel on the desktop. **Frame rate** (Display, 60, 30) lowers the drawing rate to save power; the snow moves at the same speed. The **Screen saver** line installs the screen saver. Below them are motion sensitivity and **Shake globe**, **Glass effect**, the simulated connection, **Attach file / Remove / Send** for context particles, the effort slider and the particle sliders.

The app keeps a **menu-bar item** (a snowflake): Show Controls, Welcome to Snow Globe, Activity Source, Reset Settings… and Quit, Update Screen Saver… while the installed screen saver comes from another build (see The screen saver), and Check for Updates… in a copy that takes updates, with **Update to Snow Globe VERSION…** above everything else while an update waits (see Updates). Closing the controls window does not quit the app. **Open at login** (in the controls and on the welcome's third page) is off until you switch it on; if macOS wants approval, a line says so with a button to System Settings › General › Login Items.

The app remembers its tuning, the floating globe's place and size, the activity source, Differentiate without color once it has been changed in the app, the welcome's page while the welcome is open, and a **Later** given to the question about updating the screen saver. **Reset Settings…** asks first, then forgets all of these and restarts the app, which then starts as at a first launch, with the welcome. It does not change Open at login, nor whether Snow Globe may send notifications, which macOS keeps. An installed screen saver stays installed and goes back to its default look. In a copy that takes updates, the reset also forgets the answer to whether to check for updates automatically (see Updates).

### What the globe follows

**Manual:** the sliders and buttons drive the globe. Claude is not read or watched, and what the app had seen of Claude is forgotten.

**Claude:** the globe follows the Claude Code sessions on this Mac. The manual controls then show the live values and cannot be changed. A line under the picker says what the app sees, for example "3 sessions, 1 working, 1 needs you".

- **Working.** The effort rises with the number of streams: `1 − e^(−0.35 × streams)`. Streams are the busy sessions, or the transcripts (sessions and sub-agents) written in the last 10 seconds, whichever is more.
- **A session at work:** a small blue bead riding the stream, from the first moment the app sees the session working, also for one that was working when the app started. When the session asks you something, its bead grows into the amber particle in place; when it finishes, into the mint one. It fades if the session stops in any other way.
- **Sessions open, none working:** a calm idle cloud.
- **A session that needs you** (Claude asks a question or for permission): an amber particle that pulses slowly. It appears at once, even for a session that was already waiting when the app started, and stays as long as the session waits. When you answer and the session works again, the particle breaks up into the stream and a new bead appears for the session. If the turn ends instead (you denied, or interrupted), it stops pulsing and turns mint, a finished particle.
- **A session that finishes:** a mint particle that does not pulse. It breaks up when the session works again, and a new bead appears; it fades if the session ends or after 30 minutes. Sessions already finished when following starts get no particle.
- **Quiet.** With no session, or every session idle for 10 minutes and none needing you or finished, the snow settles. While any session needs you or has finished, the globe stays up and calm so its particles stay in view.
- **Sub-agents at work.** While sub-agents' transcripts are being written, some of the crossing rings (those the snow opens beside its main ring as the effort rises) show half of their grains in violet: as many of those rings, counted from the last to appear, as the sub-agents make up of the streams at work. The main ring stays white. Sessions working alone show no violet, nor does the transcript of a session that has just finished, which still counts for ten seconds. A transcript is a sub-agent's when a folder named `subagents` is on its path; nothing is opened. Sub-agents make no particle and no flurry.
- **Differentiate without color.** The key under the line shows the three signs: normally a small blue bead, an amber disc and a mint disc. With the switch on, they differ in shape as well: a session that needs you is a solid particle that pulses and sends out a thin ripple about every 1.2 seconds, and one that has finished is an open ring, its middle clear; a session at work is the small bead, as before. The colors stay. Sub-agents at work show only by color, the violet in the crossing rings. The screen saver shows the same. Until the switch is changed in the app it follows the Mac's own setting of that name (System Settings › Accessibility › Display), also when that changes while the app runs; once changed in the app, by the switch in the controls or in the welcome, the app keeps its own choice until Reset Settings. Showing the welcome does not change it.
- **Six places.** The globe shows six particles at most: those that need you first, then the finished ones, then the beads, the oldest first within each. Sessions at work beyond the free places show only in the snow.
- **The snow** is white while the globe follows Claude, so that color in it always says something; its speed and density do not change. For five seconds after something has just happened, flecks of the snow take its color and fade back to white: blue when a session starts work (also one beyond the six places), amber when one comes to need you, mint when one finishes. An answer shows nothing but its breakup. What was already so when following began, at launch, when Claude is chosen or when Claude is found again, shows no color. With Manual the snow has its full colors, and the manual controls' file particles their six colors.

The Privacy section says exactly what this reads.

### The floating globe

**Free-floating globe** puts the globe in a borderless panel above ordinary windows, on every Space and beside full-screen apps. The controls stay in their own window. The panel keeps the same globe, so nothing restarts. A first launch starts with the globe floating (see The first launch). When the globe was floating at the last quit, the next launch (at login too) shows only the floating globe and the menu-bar item.

- **Drag** the sphere to move it. A press that moves no more than three points is a click, not a drag.
- **Scroll or pinch** over the sphere to resize it: finger up (or the wheel away) for bigger. Sizes run from 80 points to what fits the screen, and the **Globe size** slider follows. After each swipe the globe keeps hold of the gesture for 1.25 seconds, so the next swipe counts even where the globe has moved out from under the pointer, and the page beneath does not scroll. A click in that moment may be lost.
- **Double-click** to send it to the center of the screen at full size. Double-click again to send it back to its place and size.
- **Its spot.** A globe that grows near a screen edge shifts inward to stay on screen, and comes back to exactly the same spot as it shrinks. Dragging sets a new spot.
- **Glass transparency** sets the glass from solid to clear. **Glass effect** bends the particles, and the desktop behind the globe, through the curved glass. Seeing the desktop through the glass needs Screen Recording permission: press **Enable desktop refraction** to be asked. Without it the globe still bends its own particles.

### The screen saver

The app carries `Snow Globe.saver`: the snow alone, filling the screen, with no glass and no edge. It shows what the app's globe shows: the same effort, the same particles and beads in the same colors, and while the app follows Claude the same white snow with the same flecks of color when something has just happened. Its snow never settles, because settled snow with no glass would leave a black screen; it shows a calm cloud instead. While the app is not running it shows the same calm cloud.

The **Screen saver** line in the controls says whether it is installed. Its button reads **Set Up…**, **Options…** when it is installed, or **Update…** when the installed copy comes from another build. The button opens a panel:

- **Install** copies the screen saver to `~/Library/Screen Savers`.
- **Update** replaces a copy from another build. The app and the screen saver talk to each other, so they should be of one build.
- **Remove** moves the installed copy to the Trash.
- **Size** runs from 100% (the whole cloud fits the screen's height) to 300%; the default is 170%.
- **Open System Settings** opens the place where you choose it: System Settings › Wallpaper › Screen Saver… on macOS 26 and later, System Settings › Screen Saver before that. The app does not choose the screen saver for you and changes no system setting.

Replacing the app leaves an installed screen saver as it was. So when the app starts and finds one from another build, it asks once whether to update it: **Update Screen Saver** does what Update in the panel does, and **Later** is remembered until the next build of the app, which asks again. Where no screen saver is installed it asks nothing. The update is offered at any time as well: by **Update Screen Saver…** in the snowflake menu, there while the installed copy comes from another build, and by the controls' Screen saver line.

The installer touches one item only, `Snow Globe.saver` in that folder, and only if it is a Snow Globe screen saver and a real folder. Anything else with that name, or a link, is left alone. After installing, updating or removing, the app ends this user's screen saver helper processes (`legacyScreenSaver`), so the next start loads the new copy. A preview showing at that moment goes blank until it is shown again. If System Settings was open, quit and reopen it to see the new entry.

The screen saver takes the globe's shape, particle count, particle size, idle speed, trail length and frame rate. Changes show the next time it starts.

### Updates

A copy built for release looks for updates of itself with Sparkle, in Sparkle's own windows. **Check for Updates…** stands in the snowflake menu, before Reset Settings…, and in the Snow Globe menu, under About Snow Globe. Sparkle enables it while a check can start.

- **The question.** At the app's first start Sparkle asks nothing and looks for nothing. At the second start Sparkle asks, in a window of its own, "Check for updates automatically?", with **Check Automatically** and **Don’t Check**. With **Check Automatically** it looks at once and then once a day; with **Don’t Check**, only when **Check for Updates…** is chosen. The window offers nothing else: this app lets Sparkle neither download and install updates by itself nor send a system profile. Reset Settings forgets the answer; the app restarts, and the question comes at the start after that.
- **An update** is shown in Sparkle's window **Software Update**, which names the new version and the one installed, shows the release notes, and offers **Install Update**, **Skip This Version** and **Remind Me Later**. Nothing is downloaded or installed before **Install Update** is chosen.
- **Signed.** The app takes a list of updates only if it is signed with the private half of the key whose public half is in its Info.plist, and names the app's bundle identifier. It opens a downloaded image only after checking the image's signature under the same key, and it takes a disk image only, never an installer package. A release's app and image are also signed with the Developer ID and notarized (see Release).
- **When Sparkle finds an update by itself,** it shows its window only while Snow Globe is the active app, or as soon as it becomes so, and clicking the floating globe does not make it active. So while such an update waits, the app shows a sign of its own: a dot on the snowflake in the menu bar, **Update to Snow Globe VERSION…** as the first line of the snowflake menu, and one notification, "Snow Globe VERSION is available." The line, a click on the notification and the app's Dock icon bring Sparkle's window to the front, as **Check for Updates…** does, and leave the controls as they are; Command-Tab brings it too, by making the app active. While Sparkle has an update open, found by a check of either kind, the Dock icon brings Sparkle's window forward again rather than the controls, and **Show Controls** in the snowflake menu opens the controls. The dot, the line and the notification go as soon as Sparkle's window has been seen, or once Install Update, Skip This Version or Remind Me Later is chosen in it. After **Remind Me Later** they come again when the next daily check finds the update again. **Check for Updates…** makes the app active and shows its answer at once, with no sign.
- **Notifications.** macOS asks once whether Snow Globe may send notifications: after **Check Automatically**, when Sparkle first plans its next check, or before the first notification if that comes sooner. The app asks only to show alerts: no sounds and no badge on its icon. After **Don’t Allow** no notification comes, and the dot and the line still show. The answer is changed in System Settings › Notifications › Snow Globe. After **Don’t Check** the question is never asked, since nothing is then looked for on a schedule.
- **After an update** Sparkle starts the new copy, which asks about a screen saver from another build as at any start (see The screen saver).
- **A copy without updates.** The app makes its updater only when its Info.plist names a build number, the address of the list (`SUFeedURL`) and the public key (`SUPublicEDKey`). A copy without them, such as one from a plain `./scripts/build.sh` or from Xcode, has no updater: no Check for Updates… in either menu, no question and no request.

### Launch options

Pass them with `open 'build/Build/Products/Release/Snow Globe.app' --args …`.

| Option | Effect |
| --- | --- |
| `--preview-activity 0…1` | Start at this effort |
| `--particle-limit 10…33600` | Particle limit at full effort |
| `--particle-size 0.5…20` | Particle size |
| `--glass-effect 0…1` | Glass effect; 0 is off |
| `--transparency 0…1` | Floating glass transparency |
| `--light` | Light appearance |
| `--disc` | Disc shape instead of ring |
| `--disconnected` | Start with the snow settled |
| `--floating` | Start with the floating globe |
| `--embedded` | Start with the globe in the controls, even if it was floating |
| `--activity-source manual\|claude` | Start with this source |
| `--settle-after SECONDS` | Following Claude, settle after this long with nothing at work (default 600) |
| `--activity-log PATH` | Following Claude, write each second's counts to this file (never ids, names or paths) |
| `--window-info PATH` | Write the controls window's size and state to this file |
| `--reset-settings` | Forget every remembered setting before starting |

Options given at launch win over remembered settings. A mistyped option, a missing value or a value that is not a number is reported on standard error and in the system log. Numbers out of range are brought into range.

## The library, for another app

### Adding the package

Add this repository as a Swift package, not Scott's release: his release does not have what this README describes. With a checkout beside your project:

```swift
dependencies: [.package(path: "../Snow-Globe")],
targets: [.target(name: "MyApp", dependencies: [.product(name: "SnowGlobe", package: "Snow-Globe")])]
```

In Xcode, use **File › Add Package Dependencies… › Add Local…**. To add it by URL instead, use this repository's URL. A local package's identity is its folder name, so change `package:` if the folder has another name. Swift Package Manager supplies the code and the shaders; do not add `Sources/` or `Particles.metal` to your app's target.

### The SwiftUI view

```swift
import SnowGlobe

SnowGlobeView(activity: effort, isConnected: connected)
    .frame(width: 280, height: 280)
```

`activity` runs from 0 (idle) to 1 (full effort); the globe smooths it itself. Keep the view's identity stable: changing its `.id(...)` restarts the simulation. The sphere uses about 89% of the shorter side of its frame. Below 360 points across, particles, trails and glow are scaled down so a small globe does not turn into a white blur. `SnowGlobeView` also takes `configuration`, `speechMeter`, `glassBackdrop`, `motion`, `contextItems`, `contextItemsDescription`, `flurries`, `accent`, `isPaused`, `visibility` and `onError`.

Set `isConnected` to `false` when your agent disconnects: the particles fall, slide against the glass and settle. On reconnect they rise into the current for `activity`; set `activity` to 0 first for a calm arrival. `isConnected` is only a picture: the package opens no connection.

### The configuration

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

### Context items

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
- Change the hue or the form on the same id while the item is pending, and the particle eases into it in about 0.4 seconds, size and color together. A particle that is breaking up or fading keeps the look it had.
- Use stable, unique ids. The view's accessibility value counts the attached files, unless the host says what its items are with `contextItemsDescription`.
- The globe considers the first `SnowGlobeContextItem.maxListed` (64) items of a list, and no item whose id is longer than `SnowGlobeContextItem.maxIDLength` (256) bytes of UTF-8. What it does not consider is as if it were not listed: it gets no particle and is not counted. So the particles' bookkeeping and the work of each frame stay within a fixed bound whatever the list; a new list costs one comparison with the last.

### Flurries

A flurry is a passing sign that something has just happened: for five seconds part of the snow takes its hue and fades back to its own color. List flurries as you list context items, by name and hue, and pass the whole list on every update.

```swift
flurries.append(SnowGlobeFlurry(id: "event-\(number)", hue: 0.42))   // part of the snow turns mint for a moment
SnowGlobeView(activity: effort, contextItems: files, flurries: flurries)
```

- A flurry begins when the globe is first given its name and lasts `SnowGlobeFlurry.duration` (5 seconds), whatever the list says afterwards. A name that stays listed does not begin again, but one dropped and listed again may, so give no name twice; drop a flurry from the list once its time is over.
- `saturation` (0 to 1) is how deep its color is; without one it is `SnowGlobeFlurry.defaultSaturation`, 0.6.
- The globe shows two at a time; a third takes the older one's place.
- A globe made while a flurry is listed begins it then. `SnowGlobeNSView` takes the same list as its `flurries` property.
- The globe considers the last `SnowGlobeFlurry.maxListed` (16) flurries of a list, the newest when the list runs from oldest to newest, and none whose id is longer than `SnowGlobeFlurry.maxIDLength` (256) bytes of UTF-8; what it does not consider is as if it were not listed. It tracks no more than those and the two newest still running, so its bookkeeping and the work of each frame stay within a fixed bound whatever the list; a new list costs one comparison with the last.

### Accents

An accent marks a share of the activity as being of a second kind. The snow circulates in a main ring and, as the activity grows, in up to four crossing rings. The crossing rings that carry the accent's share, counted from the last one to appear, show part of their grains in a pale shade of its hue; the main ring never does.

```swift
SnowGlobeView(activity: effort, accent: SnowGlobeAccent(hue: 0.76, share: 0.5))   // half of the activity, in violet
```

- `share` runs from 0 to 1. With a share of 0, or at an activity too low for crossing rings, nothing shows.
- Pass the accent as it is on every update, and nil when there is none; a change of the share eases in over about a second. `SnowGlobeNSView` takes it as its `accent` property.

### Speech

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

### Motion

```swift
@State private var motion = GlobeMotion()
SnowGlobeView(isConnected: connected, motion: motion)
```

With `motion`, moving the window on macOS stirs the snow: starting, stopping and turning push it; a steady glide does not. `motion.shake()` gives a repeatable shake. `motion.update(acceleration:gravity:)` takes device motion (x right, y up, z toward the viewer; acceleration in globe radii per second squared, without gravity). Keep one `GlobeMotion` per globe. Without it the globe ignores motion.

### The floating panel (macOS)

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

`Options` holds `size` (64 to 3,000 points), `level`, `appearsOnAllSpaces`, `frameAutosaveName` (save the place in UserDefaults and restore it) and `gestureSizeRange` (the sizes a scroll, pinch or double-click may reach, also limited to `largestSize`, what fits the screen). The panel provides the drag, scroll, pinch and double-click described under *The floating globe*. `userDidResize` reports each size the user chose, once; sizes set through `options` are never reported. `hide()` takes the panel off screen; moving the same hosting view between the panel and a window keeps the globe's history. The first time it is shown, the panel takes its saved place if `frameAutosaveName` has one; otherwise `show(_:beside:)` puts it to the right of the window given (without one, to the right of the main screen's middle), and `show(_:centeredAt:)` centers it on the point given. Either way it is kept inside the visible frame, and that first place is its home, which resizing and the double-click go back to. Later showings leave it where it is.

`DesktopGlassCapture` fills the backdrop with the desktop under the panel. It never asks for Screen Recording by itself: call `enable()` from a control the user presses. Its `state` and `message` say how it stands. `GlassBackdrop` also takes your own BGRA Display P3 pixel buffers.

### The AppKit view (macOS)

`SnowGlobeNSView` is the same globe for hosts that are not SwiftUI, with the same inputs as properties. `invalidate()` stops it and frees its renderer (about 140 MB) at once.

```swift
let globe = SnowGlobeNSView(frame: bounds, activity: 0.3, configuration: settings, visibility: .presentation)
```

`visibility` (also on `SnowGlobeView`) says how the globe tells whether anybody can see it: `.window` (the default) trusts the window's reports and pauses while it is covered; `.presentation` asks Core Animation whether its frames reach a screen and reports it, but goes on drawing either way, since the report can be wrong (on a busy Mac the confirmations can stay away from frames that are shown); `.unchecked` does not ask. Under `.presentation`, `isUnseen` is true after two seconds with no frame confirmed, `onUnseenChange` reports each change, and `frameCounts` gives the frames drawn, confirmed on screen and reported not shown. What an unseen globe means is the host's to decide.

### How it renders

- The simulation runs at a fixed 120 steps a second on the GPU; drawing follows the display.
- The globe stops drawing and simulating while `isPaused` is true, while nobody can see it, while the screens sleep, and while disconnected snow lies settled. Resuming does not jump.
- Each globe keeps 33,600 particle slots with 256 history samples each for curved trails, about 140 MB in all, whatever `particleCount` is. Profile before showing many globes.
- Highlights above white use `rgba16Float` and extended-linear Display P3 on displays with headroom.
- Shaders load from the package's own bundle (`Bundle.module`). Keep that bundle with the app.

## Privacy

The library and the screen saver contain no network code. The app sends nothing off the Mac except Sparkle's requests for updates, described under **Looking for updates** below; a copy without an updater makes none.

**Following Claude** (only while **Activity source** is **Claude**) reads two things. A first launch chooses Claude by itself (see The first launch), and its welcome says in a sentence what is read; choosing Manual stops it.

- **The status files `~/.claude/sessions/*.json`.** Other files in that folder (such as `.key` files) are listed by name and never opened. Only regular files of at most 64 KiB are read. A link in place of a status file is not followed; the sessions folder itself may be reached through a link. Each status file is parsed whole; it also holds things like the session's working folder and name. Five fields are used: `pid`, `sessionId`, `status`, `statusUpdatedAt` and `procStart`, plus the file's modification time. `status` has three known values, `busy`, `idle` and `waiting`. Beside `waiting`, Claude writes a `waitingFor` field saying why; it can hold a command or a file path, so it is never used or kept. Nothing else from the file is kept past that reading, shown or logged.
- **Which transcripts were written recently.** Under `~/.claude/projects`, FSEvents reports the path of every changed file. Only `.jsonl` paths are kept, in memory, for at most about 11 seconds of the Mac's awake time, and all of them are forgotten at once when the source is switched to Manual. Of these paths two numbers are used: how many there are, and how many have a folder named `subagents` on them, which makes a transcript a sub-agent's.

For each status file, the app asks macOS whether its process is running and when it started (so that a reused process id is not taken for the session). A process this user may not signal belongs to someone else and is not counted. The session id is used only to follow one session over time; it is never shown or logged. The names of unreadable files are never shown or logged; the summary line gives only their number.

It never opens, reads or parses a transcript, writes nothing under `~/.claude` and changes no Claude setting. These files are internal to Claude Code and may change without notice. The app tolerates a missing folder, missing or renamed fields, unreadable files and unknown `status` values: an unknown value counts as working only if its file changed in the last 10 seconds, and a file with no `status` yet is a session starting. The summary line shows what the app sees, so a change of format shows rather than failing silently. If the transcript folder cannot be watched, the summary line says so and the app tries again after 5 seconds, then less often, at most every 2 minutes. Claude Code's documented hooks would be the supported alternative; they would need a change to Claude's settings.

**What the app tells its screen saver.** The app listens at all times for a screen saver that asks. For as long as a screen saver has a cloud that draws and the displays are awake, it posts a distributed notification with no content every two seconds. While the app hears these, it answers with what its globe shows, whatever the activity source: the effort (0 to 1), whether the snow is up, how strongly the snow's own colors show (0 to 1), and for each particle the app's own name for it (such as `claude-3`), whether it was answered, its emphasis (`normal`, `attention` or `ripple`), its hue and its form (`large`, `bead` or `ring`); for each flurry the app's own name for it, its hue and its saturation; and, while sub-agents are at work, the accent's hue and share. No session ids, no paths, no text from Claude, at most sixteen particles and at most four flurries. The message carries its version, 5. After six seconds without a question the app falls silent. The app and a screen saver from different builds do not understand each other's messages; the screen saver then shows its calm cloud until it is updated. While it is asked, the app keeps itself out of App Nap so that its reading of Claude keeps up; this keeps neither the Mac nor its display awake. Its own globe, behind the screen saver, stops drawing and stops capturing the desktop meanwhile (on macOS 14 and 15 the small preview in System Settings asks too, so the globe also stops while that preview shows). It starts again when the screen saver is dismissed: the system's notices that a session is over end the watch at once, and without them it ends by itself after six seconds.

Distributed notifications are open to every program that runs as the same user on this Mac. Any of them can hear the answer, **and any of them can ask for it and will be answered**: the app cannot tell a screen saver from another program that says it is watching. Such a program learns how many Claude sessions are at work, what share of the work is sub-agents', and when sessions finish or wait for you. It needs no permission for that. Answering only while a system screen saver helper runs would narrow this, but the app would then depend on recognizing those helpers.

Such a program can also post what the app and the screen saver listen for:

- **That it is watching.** The app then holds its own globe still and stays out of App Nap, as it does for a screen saver, for as long as the program goes on posting.
- **A state of its own.** A screen saver that is showing draws it as it would the app's answer, until the next message, or for six seconds if none follows. Only what passes the checks on every message is drawn: the length, the version, at most sixteen particles and four flurries, and every number brought into its range.
- **The system's notices that a screen saver session is over**, `com.apple.screensaver.willstop` and `com.apple.screensaver.didstop`. A screen saver that is showing freezes its cloud and, two seconds later, goes black until its next session (the small preview in System Settings on macOS 14 and 15 goes on).

Nothing in a distributed notification says who posted it, so none of these can be told from the real ones; the screen saver's sandbox leaves it no other way to hear the app. None of them reads anything, unlocks anything or reaches past the lock screen, and none goes beyond what any program running as you can already do: end the app or the screen saver's helper outright, or replace the screen saver in `~/Library/Screen Savers`.

**The desktop behind the glass.** The floating globe shows the desktop through its glass only with macOS Screen Recording permission, which the app asks for only when you press **Enable desktop refraction** in the controls. While it captures, macOS shows its purple Screen Recording icon in the menu bar. It captures only while the globe floats with Glass effect above zero, and pauses while the globe is paused or its snow is resting. It captures the display under the globe, leaving out the globe's own window, at up to 30 frames a second and at most 4,096 pixels on the long edge. It captures no audio, saves nothing and sends nothing. It keeps only the latest frame in memory, and lets go of that frame ten seconds after the capture pauses. The resting globe keeps the picture it last drew; when it wakes after that, the glass shows the desktop unbent for a moment, until the first new frame arrives.

**The screen saver** reads one file and nothing else: `~/Library/Application Support/Snow Globe/ScreenSaver.json`, its look. The app writes it only while a Snow Globe screen saver is installed. Only a regular file of at most 64 KiB is read; a link in its place is not followed, and anything else there gives the default look. It holds only numbers and switches: size, shape, particle count, particle size, idle speed, trail length, frame rate, and `checksPresentation` (see Troubleshooting). Reset Settings removes it. The screen saver writes nothing, captures nothing and does not read Claude.

**The system log.** The app writes a line when a screen saver starts or stops watching: the effort as a percentage, the number of particles, whether the snow is up, and how many answers were sent in how many seconds. The screen saver writes a line when the app starts or stops answering, and, under category `screensaver`, what its check saw: when none of a cloud's frames is being confirmed on screen, with the frames drawn, confirmed and reported not shown; whether another of its views is then tried or the cloud draws on; after how long a frame is confirmed again; and, when a session ends, how long the cloud was up, the same three counts and how many times it went unseen. Only the first three times a cloud goes unseen are written; later ones are counted in the last line. They are marked public so they can be read: `/usr/bin/log show --last 1h --predicate 'subsystem == "SnowGlobe"'`. Launch option mistakes go to the log under the app's bundle identifier, category `launch`.

**Looking for updates** (only in a copy that has an updater; see Updates):

- **When.** Never at the first start, and never before the question at the second start has been answered. After **Check Automatically**, Sparkle asks for the list at once, then whenever a day has passed since it last asked, while the app runs, and at a start that comes more than a day after the last time. After **Don’t Check** it asks on no schedule. **Check for Updates…** asks each time it is chosen.
- **Of which hosts.** The list is asked of `raw.githubusercontent.com`, at the address in `SUFeedURL`. An image is asked of `github.com`, at the address the list gives, and only after **Install Update** is chosen.
- **What a request carries.** An HTTPS request with no query and no body. Sparkle sets two headers: the user agent, `Snow Globe/VERSION Sparkle/2.11.0`, with the app's version, and for the list `Accept: application/rss+xml,*/*;q=0.1`. It sets no other header. The list is always fetched afresh, never answered from a local cache. No system profile is sent: the app does not turn on Sparkle's system profiling, so the question has no box for it and the list's address gets no parameters.
- **What GitHub therefore learns:** as from any request, the address it comes from and the time; from the user agent, that it is Snow Globe, its version and Sparkle's. GitHub also counts how many times each release's image has been downloaded and gives that number to anyone who asks its API; the number says nothing about who.
- **The release notes** come inside the list, as Markdown, under its signature. Sparkle draws them as text in a text view, not in a web view, and makes no request to show them.
- **What Sparkle keeps on the Mac.** In the app's preferences: `SUHasLaunchedBefore`, set at the first start; `SUEnableAutomaticChecks`, the answer to the question; `SUSendProfileInfo`, always NO; `SULastCheckTime`; `SUSkippedVersion`, `SUSkippedMajorVersion` and `SUSkippedMajorSubreleaseVersion`, after **Skip This Version**; `SUUpdateGroupIdentifier`, a random number made at the first check on the schedule, which Sparkle uses on the Mac to stagger releases rolled out in phases and never sends; `SUInitialFailedFeedSigningValidationDate`, only while a list fails its signature check; and the update window's place, `NSWindow Frame SUUpdateAlert2`. A downloaded image lies in `~/Library/Caches/BUNDLE-ID/org.sparkle-project.Sparkle/`, where BUNDLE-ID is the app's bundle identifier: first in `PersistentDownloads`, then in `Installation`, where the installer opens it and which it removes when it ends. A folder left in either is removed, once it is ten days old, when a later download finishes or a later installation begins.

**The notification** about a waiting update is made by the app on this Mac and shown by macOS; nothing is sent for it. It names only the new version.

**Other files.** The app keeps its settings in its own preferences, where Sparkle keeps its own as well. The files named by `--activity-log` and `--window-info` are written only when those options are given.

## Troubleshooting

**The build fails compiling shaders.** Install Xcode's Metal Toolchain: `xcodebuild -downloadComponent MetalToolchain`.

**`swift test` fails before compiling, naming a Metal toolchain folder that does not exist.** Delete `.build/out/Intermediates.noindex/XCBuildData` and run it again.

**A blank globe or an initialization error.** The Mac needs a Metal GPU, and the package's resource bundle must be inside the app. `onError` receives the error.

**No HDR sparkle.** The window must be on an HDR display with headroom. A screenshot cannot show it.

**The screen saver is not in System Settings' list.** Quit System Settings and open it again.

**A few seconds in, the screen saver's cloud starts afresh, once or twice.** On a system that keeps several views of the screen saver, its check may have taken a view that is shown for one that is not, and tried another. Set `"checksPresentation": false` in its look file; the newest view then draws.

**Desktop refraction is asked for after every build.** The app is signed ad hoc. Sign it with your own identity (see Signing). macOS also asks once when a copy signed with another certificate replaces the installed one.

**A copy you built has no Check for Updates… line.** It was built without a build number (see Build) or without the update settings, so it has no updater (see Updates). Built with `CURRENT_PROJECT_VERSION=N`, it has one, and reads the list that `SUFeedURL` names.

**`log show` says "too many arguments".** In zsh, `log` is a built-in command. Use `/usr/bin/log`.

**Speech keeps going after the audio ends.** Store `meter.store(.zero, sessionActive: false)` on completion and on cancel.

## License

Snow Globe is under the [BSD 3-Clause License](LICENSE): Copyright (c) 2026, swryder, and, for what this fork adds, Copyright (c) 2026, Stephen Perry. The license travels inside the app and inside the screen saver.

The app includes Sparkle 2.11.0, which is under its own license: [`LICENSE-Sparkle`](LICENSE-Sparkle), byte for byte Sparkle's `LICENSE` at that version. It travels inside the app as `Contents/Resources/LICENSE-Sparkle`.
