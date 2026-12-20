# Troubleshooting

This page lists problems that can come up and what to do about each.

[Back to Snow Globe](../README.md)

**The build fails compiling shaders.** Install Xcode's Metal Toolchain: `xcodebuild -downloadComponent MetalToolchain`.

**`swift test` fails before compiling, naming a Metal toolchain folder that does not exist.** Delete `.build/out/Intermediates.noindex/XCBuildData` and run it again.

**A blank globe or an initialization error.** The Mac needs a Metal GPU, and the package's resource bundle must be inside the app. `onError` receives the error.

**No HDR sparkle.** The window must be on an HDR display with headroom. A screenshot cannot show it.

**The screen saver is not in System Settings' list.** Quit System Settings and open it again.

**A few seconds in, the screen saver's cloud starts afresh, once or twice.** On a system that keeps several views of the screen saver, its check may have taken a view that is shown for one that is not, and tried another. Set `"checksPresentation": false` in its look file; the newest view then draws.

**Desktop refraction is asked for after every build.** The app is signed ad hoc. Sign it with your own identity (see [Signing](building.md#build)). macOS also asks once when a copy signed with another certificate replaces the installed one.

**A copy you built has no Check for Updates… line.** It was built without a build number (see [Build](building.md#build)) or without the update settings, so it has no updater (see [Updates](manual.md#updates)). Built with `CURRENT_PROJECT_VERSION=N`, it has one, and reads the list that `SUFeedURL` names.

**`log show` says "too many arguments".** In zsh, `log` is a built-in command. Use `/usr/bin/log`.
