# Building, testing and releasing

This page describes how to build, test, package and release Snow Globe.

[Back to Snow Globe](../README.md)

## Requirements

- **Building** needs Xcode's Metal Toolchain component to compile the shaders. Building the app fetches the Sparkle package from `github.com/sparkle-project/Sparkle`: exactly version 2.11.0, at the revision pinned in `Package.resolved`, and its prebuilt framework, checked against the SHA-256 in Sparkle's own manifest. Xcode keeps them under `build/SourcePackages` and in its cache, `~/Library/Caches/org.swift.swiftpm`.

## Build

```sh
./scripts/build.sh MARKETING_VERSION=1.2.0 CURRENT_PROJECT_VERSION=N
```

N is the build number. This builds a universal Release app (Apple silicon and Intel), with the screen saver inside it, at `build/Build/Products/Release/Snow Globe.app`, then checks its signature. Extra arguments go to `xcodebuild` as build settings. A plain `./scripts/build.sh` works too, but the app then has no version number, and so no updater (see [Updates](manual.md#updates)).

To run it: `open 'build/Build/Products/Release/Snow Globe.app'`.

**Signing.** `Config/Signing.xcconfig` signs the app ad hoc ("to run locally"), so it builds on any Mac without a certificate. To sign with your own Apple Development certificate, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and fill in your identity, team and bundle identifier. Git ignores that file, and the build picks it up by itself. Keep the same identity and bundle identifier from build to build: macOS then remembers the app's Screen Recording permission. An ad hoc app is asked again after every rebuild.

Signed ad hoc, the app carries the entitlement `com.apple.security.cs.disable-library-validation` (`Config/AdHoc.entitlements`): under the hardened runtime, macOS lets a program load only libraries signed by its own team, and an ad hoc app has no team, so it would refuse Sparkle's framework and the app would not start. When a team is set, by `Config/Local.xcconfig` or by `scripts/release.sh`, the app carries no entitlements file and library validation stays on.

**The Xcode project.** Open `Snow Globe.xcodeproj` and run the **Snow Globe** scheme on My Mac. The project file is the only description of the project; change it in Xcode or by hand. The app uses the library as a local package (`.`): there is no copy of the renderer or the shaders in the app.

## Test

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

## Package

A disk image holds the app and a link to `/Applications`. Opened, its window shows the two side by side as large icons, on a picture of dusk in a snow globe with an arrow from the app to Applications and a line saying to drag it there. The license is inside the app and inside the screen saver.

```sh
./scripts/package.sh
```

It takes the app that `scripts/build.sh` built, makes `build/Snow Globe.dmg` from it (replacing an image already there) and checks the image with `hdiutil verify`. It leaves nothing else behind. `hdiutil` warns that the form it uses is deprecated; it still makes the image.

The window's look comes from two files kept in `scripts/disk-image/`, which `package.sh` copies into the image, hidden:

- `background.tiff`, the picture, at 720 × 440 and at twice that for sharp displays. `python3 scripts/draw-disk-image-background.py` draws it again; it needs Pillow.
- `DS_Store`, the Finder's record of how the window looks: its place and size, no toolbar or sidebar, the size of the icons and their names, the picture and where each icon stands. It goes into the image as `.DS_Store`. It holds nothing else: the picture is found by the volume's name and its path inside the volume, and the record has no dates, no volume or disk identifiers and nothing of the Mac that made it. `python3 scripts/make-disk-image-window.py` writes it from the layout's numbers, without the Finder.

So making an image needs neither the Finder nor a screen. The two scripts are run only when the window's layout or its picture changes.

## Release

A release is a disk image that another Mac opens without anyone getting around macOS's checks on downloaded software. The app, its screen saver and the image are signed with a Developer ID Application certificate; Apple's notary service checks the app and then the image; and Apple's ticket is stapled to both, so that a copy of the app dragged out of the image opens on a Mac that is offline.

It needs three things, once:

- **The certificate.** In Xcode: Settings › Accounts, the team, Manage Certificates, then + and Developer ID Application. It needs a paid Apple Developer account. The release is signed for the certificate's own team; `Config/Local.xcconfig` gives the bundle identifier, as for any signed build (see [Signing](#build)).
- **The notary sign-in**, kept in the keychain under a name of your choosing: `xcrun notarytool store-credentials NAME`. It asks for the Apple Account, the team and an app-specific password (made at account.apple.com) and keeps them in the keychain.
- **The update key**, which signs every update and the list of updates (see [Updates](manual.md#updates)). Sparkle's `generate_keys`, in `build/SourcePackages/artifacts/sparkle/Sparkle/bin/` once a build has fetched the package, makes an Ed25519 key pair. It keeps the private half in the login keychain, as the item "Private key for signing Sparkle updates" (service `https://sparkle-project.org`, account `ed25519`), and prints the public half, which goes into `Examples/SnowGlobeDemo/Info.plist` as `SUPublicEDKey`. `generate_keys -p` prints the public half again; `generate_keys -x FILE` writes the private half to a file, to keep a copy; `generate_keys -f FILE` puts it into the keychain of another Mac.

Each release needs a build number higher than that of every earlier release, and `release-notes/VERSION.md`, where VERSION is the app's version (1.2.0, not the build number): a few lines of Markdown for the person who is offered the update.

Then one command makes the release:

```sh
./scripts/release.sh NAME MARKETING_VERSION=1.2.0 CURRENT_PROJECT_VERSION=N
```

It builds the app signed for release. It then signs the helpers inside Sparkle's framework (`Installer.xpc`, `Downloader.xpc`, `Autoupdate` and `Updater.app`), then the framework, then the app again, each on its own (never with `--deep`), with the Developer ID Application certificate, a secure timestamp and the hardened runtime, as Sparkle's documentation does it. `Autoupdate` comes from Sparkle with the entitlement `com.apple.application-identifier`, which needs a provisioning profile that a release does not have; it is signed without it. Before anything goes to Apple, `release.sh` checks that every program inside the app carries this team's Developer ID Application signature, and stops if one does not. A plain `scripts/build.sh` leaves Sparkle's helpers signed ad hoc, as Sparkle ships them; only `release.sh` signs them.

Then it sends the app to Apple's notary service and waits for the answer, staples the ticket, makes the image with `scripts/package.sh`, signs it, sends it to Apple and staples it in the same way, and checks the result. Last, it adds the image to the list of updates with `scripts/update-feed.sh` (below). It stops at the first thing that fails; when Apple refuses a submission it prints Apple's log of it. If only the last step stops (when there are no release notes yet, for example), the image is finished at `build/Snow Globe.dmg`, and `./scripts/update-feed.sh "build/Snow Globe.dmg"` alone does that step again. `release.sh` uploads the app and the image to Apple and nothing else. It gives the image's path, size and SHA-256.

`./scripts/update-feed.sh IMAGE` adds a finished release image to `appcast.xml`, the list of updates that the app reads. It reads the version, the build number, the bundle identifier and the public key from the app inside the image, which it mounts read-only, out of the Finder's sight. It runs Sparkle's `generate_appcast` in `build/update-feed/`, on the image renamed `Snow-Globe-VERSION.dmg`, the release notes and the list as it was. `generate_appcast` signs the image and the list with the private key from the login keychain, embeds the notes in the new item, keeps every earlier item and makes no delta updates; it keeps a copy of the app in `~/Library/Caches/Sparkle_generate_appcast`. Further options go to `generate_appcast`, so `--ed-key-file FILE` signs with a key kept in a file instead. The script then checks the result, one line each, `ok` or `FAULT`: the new item names this version, build, length and download address; the list names the app's bundle identifier; the image's signature and the list's own hold under the public key inside the image's app; the build is higher than every earlier one; and every earlier item is still there, unchanged. The image is then left at `build/Snow-Globe-VERSION.dmg`, and the same bytes at `build/Snow-Globe.dmg`; the last check is that the two are the same. Only if nothing is wrong does the result replace `appcast.xml`, in the working tree and not committed. On a fault it exits 1 and `appcast.xml` stays as it was. It uploads nothing.

The list is an RSS feed signed as a whole. For each release, newest first, it gives the version and the build number, a date, the oldest macOS it runs on (14.0), the release notes, and the image's download address, length and signature. It says nothing about who reads it.

**Publishing a release.** Attach both images, `build/Snow-Globe-VERSION.dmg` and `build/Snow-Globe.dmg`, to a GitHub release of this repository whose tag is VERSION. The first can then be downloaded from `https://github.com/skibumstevo/Snow-Globe/releases/download/VERSION/Snow-Globe-VERSION.dmg`, the address the list gives. The second is the same image under a name that never changes, so that `https://github.com/skibumstevo/Snow-Globe/releases/latest/download/Snow-Globe.dmg`, the front page's download link, always gives the newest release. Then commit `appcast.xml` and push it to `main`, last: the app reads the list at `https://raw.githubusercontent.com/skibumstevo/Snow-Globe/main/appcast.xml`, so that push is what offers the update. Pushed before the image is attached, the list would offer a download that is not there.

**Releasing your own copy.** Change `SUFeedURL` in `Examples/SnowGlobeDemo/Info.plist` to the address of your own list and `SUPublicEDKey` to your own public key, and the two addresses at the top of `scripts/update-feed.sh`: where your images are downloaded from, and your project's page. The list names the bundle identifier of the app in the image, the one your `Config/Local.xcconfig` gives, and the app takes only a list that names its own.

`./scripts/check-release.sh IMAGE` looks at any disk image: every check that `release.sh` makes of the image, one line each, `ok` or `FAULT`, and an exit status of 1 if there was a fault. Besides the signatures and Apple's tickets, it checks that the image holds the app, the link, the window's picture and the Finder's record and nothing else, that the picture and the record are the repository's, and that the license inside the app and inside the screen saver is the repository's. Every program inside the app other than the app's and the screen saver's own, found by walking the bundle (Sparkle's framework and its helpers), must be signed by a Developer ID Application certificate of the app's team, with a secure timestamp and the hardened runtime, and carry no entitlement that needs a provisioning profile. The app must not carry `com.apple.security.cs.disable-library-validation`; Sparkle's license inside the app must be the repository's `LICENSE-Sparkle`; and every update setting in `Examples/SnowGlobeDemo/Info.plist` must stand in the app's Info.plist with the same value. Its last check loads the screen saver with `scripts/check-saver.sh`, which runs the screen saver's code, so it does that only for an image of your own: one in which nothing else was found wrong, and whose app and screen saver are signed with the Developer ID Application certificate of a team in this Mac's keychain. For any other image it says that the screen saver was not loaded and why, and exits 1: with faults, the image is not fit; without, the check is incomplete. It mounts the image read-only and out of the Finder's sight, and unmounts it again. It uploads nothing and changes nothing; `spctl` and `stapler validate`, which it runs, are macOS's own checks and may consult Apple.

## What is where

- `Sources/SnowGlobe`: the library, with its shaders in `Shaders/Particles.metal`.
- `Tests/SnowGlobeTests`: the library's tests, including the GPU checks.
- `Examples/SnowGlobeDemo`: the app. Its tests are in `Examples/SnowGlobeDemoTests` and run only through Xcode. Its update settings are in `Examples/SnowGlobeDemo/Info.plist`, which Xcode merges with the keys it makes itself.
- `Examples/SnowGlobeSaver`: the screen saver, `Snow Globe.saver`.
- `Config`: the signing settings, `Signing.xcconfig`, `Local.xcconfig.example`, and `AdHoc.entitlements`, which only a copy signed ad hoc carries.
- `scripts`: `build.sh`, `validate.sh`, `check-saver.sh`, `package.sh`, which makes the disk image, `release.sh`, which makes a release, `check-release.sh`, which checks a disk image, `update-feed.sh`, which adds a release to the list of updates, with its check `update-feed.swift`, `make-icon.py`, which makes the app icon, and `draw-disk-image-background.py` and `make-disk-image-window.py`, which make the two files in `scripts/disk-image/` that give the disk image's window its look.
- `appcast.xml`, the list of updates the app reads, which `update-feed.sh` writes, and `release-notes/`, the notes of each release. Both are there once a first release has been made.
- `LICENSE-Sparkle`: Sparkle's license.

## License

Snow Globe is under the [BSD 3-Clause License](../LICENSE): Copyright (c) 2026, swryder, and, for what this fork adds, Copyright (c) 2026, Stephen Perry. The license travels inside the app and inside the screen saver.

The app includes Sparkle 2.11.0, which is under its own license: [`LICENSE-Sparkle`](../LICENSE-Sparkle), byte for byte Sparkle's `LICENSE` at that version. It travels inside the app as `Contents/Resources/LICENSE-Sparkle`.
