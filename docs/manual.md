# The manual

This page describes everything the Snow Globe app and its screen saver do.

[Back to Snow Globe](../README.md)

## Requirements

- **The app and the screen saver:** macOS 14 or later. They are built and tested with Xcode 27.3. The app links Sparkle 2.11.0; the screen saver and the library do not.
- An HDR (EDR) display shows highlights above white. Other displays work.

## The first launch

A first launch is a start that finds neither a remembered tuning nor a chosen activity source: the very first start on a Mac, and the start after **Reset Settings…**. The app then makes the choices itself: the globe floats, 300 points across (less on a screen with less room), and follows Claude, with Snow Globe's icon in the Dock alone; everything else is at its default. No controls window opens. The welcome opens in the middle of the screen with the globe to its right, their middles level; on a screen too narrow for both, the globe stands at the right edge and the welcome as near the middle as that leaves. A globe whose place is still remembered opens there, with the welcome beside it. Launch options win over the first launch's choices as over remembered ones: `--embedded` keeps the globe in the controls, which then open with the welcome in front of them, and `--activity-source manual` starts with Manual.

The welcome has four pages in one window, all one height. The first is a welcome in words: what the globe does, what it follows right now, that everything else is in the globe's menu, on a right-click, and what the app reads. The second shows the three gestures that move and size the globe: drag, scroll or pinch, and double-click. The third is the key of what the globe shows, with the switch **Differentiate without color** under it. The fourth has a few options: **Open at login**, off until you switch it on; **Menu bar icon**, which adds the snowflake beside the Dock icon (off: the Dock icon alone); and **Screen saver**, with the Screen saver line's first button (Install, Update or a grayed-out Installed), and while a Snow Globe screen saver is installed a line on where to choose it, with **Open System Settings**. Where the app carries no screen saver that row is not shown. **Continue** and **Back** turn the pages, and a click on one of the dots at the bottom goes straight to its page. **Done** (or Return on the last page, Escape, the close button or Close in the Window menu) closes it. **Welcome to Snow Globe** in the app's menu opens it again at its first page, beside the floating globe (to its left where there is room, else to its right, else in the middle of the screen), or brings it to the front as it is if it is open.

While the welcome is open the app remembers its page. If the app quits then, whoever quits it (you, macOS after a change of Screen Recording permission, a restart of the Mac, a crash), the next start opens the welcome again at that page. Closing it yourself forgets the page, and the next start opens nothing by itself. A first launch is one case of this: it writes down its choices and the welcome's first page at once.

The welcome and the controls share the one Open at login, the one setting Differentiate without color and the one installed screen saver, so each shows what the other did.

## The controls

The controls window, opened by **Show Controls**, shows the globe and its controls. **Activity source** chooses what drives the globe. While it is Claude, a key under the line that says what the app sees shows the three signs, Working, Needs you and Finished, with the switch **Differentiate without color** at its end (on a row of its own in a narrow window); the key's help tells the rest. **Free-floating globe** moves the globe into its own panel on the desktop. **Frame rate** (Display, 60, 30) lowers the drawing rate to save power; the snow moves at the same speed. The **Screen saver** line installs the screen saver. Below them are motion sensitivity and **Shake globe**, **Glass effect**, the simulated connection, **Attach file / Remove / Send** for context particles, the effort slider and the particle sliders.

A right-click on the globe (Control-click, or a two-finger click) opens the app's menu: Show Controls, Welcome to Snow Globe, Activity Source, Reset Settings… and Quit Snow Globe, Update Screen Saver… while the installed screen saver comes from another build (see [The screen saver](#the-screen-saver)), and Check for Updates… in a copy that takes updates, with **Update to Snow Globe VERSION…** above everything else while an update waits (see [Updates](#updates)). The Dock icon and the snowflake have the same menu (the Dock's Quit is macOS's own). **Show in** (Dock, Menu bar, Both) says where Snow Globe's icon is; it starts with the Dock, and a Mac that used Snow Globe before keeps both. With the menu bar alone the app has no Dock icon, no place in Command-Tab and no menu bar of its own. Closing the controls window does not quit the app. **Open at login** (in the controls and on the welcome's fourth page) is off until you switch it on; if macOS wants approval, a line says so with a button to System Settings › General › Login Items.

The app remembers its tuning, the floating globe's place and size, where Snow Globe's icon is, the activity source, Differentiate without color once it has been changed in the app, the welcome's page while the welcome is open, and a **Later** given to the question about updating the screen saver. **Reset Settings…** asks first, then forgets all of these and restarts the app, which then starts as at a first launch, with the welcome. It does not change Open at login, nor whether Snow Globe may send notifications, which macOS keeps. An installed screen saver stays installed and goes back to its default look. In a copy that takes updates, the reset also forgets the answer to whether to check for updates automatically (see [Updates](#updates)).

## What the globe follows

**Manual:** the sliders and buttons drive the globe. Claude is not read or watched, and what the app had seen of Claude is forgotten.

**Claude:** the globe follows the Claude Code sessions on this Mac. The manual controls then show the live values and cannot be changed. A line under the picker says what the app sees, for example "3 sessions, 1 working, 1 needs you".

- **Working.** The effort rises with the number of streams: `1 − e^(−0.35 × streams)`. Streams are the busy sessions, or the transcripts (sessions and sub-agents) written in the last 10 seconds, whichever is more.
- **A session at work:** a small blue bead riding the stream, from the first moment the app sees the session working, also for one that was working when the app started. When the session asks you something, its bead grows into the amber particle in place; when it finishes, into the mint one. It fades if the session stops in any other way.
- **Sessions open, none working:** a calm idle cloud.
- **A session that needs you** (Claude asks a question or for permission): an amber particle that pulses slowly. It appears at once, even for a session that was already waiting when the app started, and stays as long as the session waits. When you answer and the session works again, the particle breaks up into the stream and a new bead appears for the session. If the turn ends instead (you denied, or interrupted), it stops pulsing and turns mint, a finished particle.
- **A session that finishes:** a mint particle that does not pulse. It breaks up when the session works again, and a new bead appears; it fades if the session ends or after 30 minutes. Sessions already finished when following starts get no particle.
- **Quiet.** With no session, or every session idle for 10 minutes and none needing you or finished, the snow settles. While any session needs you or has finished, the globe stays up and calm so its particles stay in view.
- **Sub-agents at work.** While sub-agents' transcripts are being written, some of the crossing rings (those the snow opens beside its main ring as the effort rises) show half of their grains in violet: as many of those rings, counted from the last to appear, as the sub-agents make up of the streams at work. The main ring stays white. Sessions working alone show no violet, nor does the transcript of a session that has just finished, which still counts for ten seconds. A transcript is a sub-agent's when a folder named `subagents` is on its path, and it belongs to the session named by the folder just before that one; nothing is opened. Sub-agents make no particle and no flurry. With **Differentiate without color** on, they also show as small dots behind their session's particle (below).
- **Differentiate without color.** The key under the line shows the three signs: normally a small blue bead, an amber disc and a mint disc. With the switch on, they differ in shape as well: a session that needs you is a solid particle that pulses and sends out a thin ripple about every 1.2 seconds, and one that has finished is an open ring, its middle clear; a session at work is the small bead, as before. Two signs of the snow get a shape too. After a change, one thin ring leaves once and widens over about a second and a half: from the session's particle when one session's particle changed, and from the middle of the globe when several changed at once or the session has no place among the six. And a session's sub-agents at work are small dots, pale violet (darker on the light glass), strung out behind its particle along the way it has come, one for each sub-agent whose transcript is being written, up to four; they stay with the session's particle when it comes to need you or has finished, standing clear of the larger particle or the ring, and fade when the particle breaks up or fades. The ring is faint in dense snow and on the light glass, and the dots are easiest to see on a particle toward the front of the globe. The welcome's key then names them **A wide ripple** and **Trailing dots**. The colors stay, the flecks and the violet included. The screen saver shows the same. Until the switch is changed in the app it follows the Mac's own setting of that name (System Settings › Accessibility › Display), also when that changes while the app runs; once changed in the app, by the switch in the controls or in the welcome, the app keeps its own choice until Reset Settings. Showing the welcome does not change it.
- **Six places.** The globe shows six particles at most: those that need you first, then the finished ones, then the beads, the oldest first within each. Sessions at work beyond the free places show only in the snow.
- **The snow** is white while the globe follows Claude, so that color in it always says something; its speed and density do not change. For five seconds after something has just happened, flecks of the snow take its color and fade back to white: blue when a session starts work (also one beyond the six places), amber when one comes to need you, mint when one finishes. With **Differentiate without color** on, the same moment also sends one wide ripple (above). An answer shows nothing but its breakup. What was already so when following began, at launch, when Claude is chosen or when Claude is found again, shows no color. With Manual the snow has its full colors, and the manual controls' file particles their six colors.

The [Privacy](privacy.md) page says exactly what this reads.

## The floating globe

**Free-floating globe** puts the globe in a borderless panel above ordinary windows, on every Space and beside full-screen apps. The controls stay in their own window. The panel keeps the same globe, so nothing restarts. A first launch starts with the globe floating (see [The first launch](#the-first-launch)). When the globe was floating at the last quit, the next launch (at login too) shows only the floating globe and the app's icon.

- **Drag** the sphere to move it. A press that moves no more than three points is a click, not a drag.
- **Scroll or pinch** over the sphere to resize it: finger up (or the wheel away) for bigger. Sizes run from 80 points to what fits the screen, and the **Globe size** slider follows. After each swipe the globe keeps hold of the gesture for 1.25 seconds, so the next swipe counts even where the globe has moved out from under the pointer, and the page beneath does not scroll. A click in that moment may be lost.
- **Double-click** to send it to the center of the screen at full size. Double-click again to send it back to its place and size.
- **Right-click** the sphere for the app's menu.
- **Its spot.** A globe that grows near a screen edge shifts inward to stay on screen, and comes back to exactly the same spot as it shrinks. Dragging sets a new spot.
- **Glass transparency** sets the glass from solid to clear. **Glass effect** bends the particles, and the desktop behind the globe, through the curved glass. Seeing the desktop through the glass needs Screen Recording permission: press **Enable desktop refraction** to be asked. Without it the globe still bends its own particles.

## The screen saver

The app carries `Snow Globe.saver`: the snow alone, filling the screen, with no glass and no edge. It shows what the app's globe shows: the same effort, the same particles and beads in the same colors, and while the app follows Claude the same white snow with the same flecks of color when something has just happened; with **Differentiate without color** on, the same shapes, wide ripples and the dots behind the particles included. Its snow never settles, because settled snow with no glass would leave a black screen; it shows a calm cloud instead. While the app is not running it shows the same calm cloud.

The **Screen saver** line in the controls has two buttons. The first says whether it is installed:

- **Install** copies the screen saver to `~/Library/Screen Savers`, then opens the screen saver's options.
- **Update**, when the installed copy comes from another build, replaces it. The app and the screen saver talk to each other, so they should be of one build.
- **Installed**, grayed out, when this build's copy is installed.

Install is grayed out too when something else is in the way or the app carries no screen saver; a line under it says which. The same button is on the welcome's last page, where Install installs without opening the options; the line under it then says where to choose the screen saver, with **Open System Settings**. **Options…**, at the right, opens a panel while a screen saver is installed, and is grayed out while none is:

- **Remove** moves the installed copy to the Trash, and closes the panel.
- **Size** runs from 100% (the whole cloud fits the screen's height) to 300%; the default is 170%.
- **Open System Settings** opens the place where you choose it: System Settings › Wallpaper › Screen Saver… on macOS 26 and later, System Settings › Screen Saver before that. The app does not choose the screen saver for you and changes no system setting.

Replacing the app leaves an installed screen saver as it was. So when the app starts and finds one from another build, it asks once whether to update it: **Update Screen Saver** does what Update on the Screen saver line does, and **Later** is remembered until the next build of the app, which asks again. Where no screen saver is installed it asks nothing. The update is offered at any time as well: by **Update Screen Saver…** in the app's menu, there while the installed copy comes from another build, by the controls' Screen saver line, and by the same button on the welcome's last page.

The installer touches one item only, `Snow Globe.saver` in that folder, and only if it is a Snow Globe screen saver and a real folder. Anything else with that name, or a link, is left alone. After installing, updating or removing, the app ends this user's screen saver helper processes (`legacyScreenSaver`), so the next start loads the new copy. A preview showing at that moment goes blank until it is shown again. If System Settings was open, quit and reopen it to see the new entry.

The screen saver takes the globe's shape, particle count, particle size, idle speed, trail length and frame rate. Changes show the next time it starts.

## Updates

A copy built for release looks for updates of itself with Sparkle, in Sparkle's own windows. **Check for Updates…** stands in the app's menu, before Reset Settings…, and in the Snow Globe menu, under About Snow Globe. Sparkle enables it while a check can start.

- **The question.** At the app's first start Sparkle asks nothing and looks for nothing. At the second start Sparkle asks, in a window of its own, "Check for updates automatically?", with **Check Automatically** and **Don’t Check**. With **Check Automatically** it looks at once and then once a day; with **Don’t Check**, only when **Check for Updates…** is chosen. The window offers nothing else: this app lets Sparkle neither download and install updates by itself nor send a system profile. Reset Settings forgets the answer; the app restarts, and the question comes at the start after that.
- **An update** is shown in Sparkle's window **Software Update**, which names the new version and the one installed, shows the release notes, and offers **Install Update**, **Skip This Version** and **Remind Me Later**. Nothing is downloaded or installed before **Install Update** is chosen.
- **Signed.** The app takes a list of updates only if it is signed with the private half of the key whose public half is in its Info.plist, and names the app's bundle identifier. It opens a downloaded image only after checking the image's signature under the same key, and it takes a disk image only, never an installer package. A release's app and image are also signed with the Developer ID and notarized (see [Release](building.md#release)).
- **When Sparkle finds an update by itself,** it shows its window only while Snow Globe is the active app, or as soon as it becomes so, and clicking the floating globe does not make it active. So while such an update waits, the app shows a sign of its own: **Update to Snow Globe VERSION…** as the first line of the app's menus, a badge on the Dock icon and a dot on the snowflake where each is shown, and one notification, "Snow Globe VERSION is available." Without a Dock icon Sparkle puts its window up at once, but behind other apps' windows, and the sign stays until it is seen. The line, a click on the notification and the app's Dock icon bring Sparkle's window to the front, as **Check for Updates…** does, and leave the controls as they are; Command-Tab brings it too, by making the app active. While Sparkle has an update open, found by a check of either kind, the Dock icon brings Sparkle's window forward again rather than the controls, and **Show Controls** in the app's menu opens the controls. The line, the badge, the dot and the notification go as soon as Sparkle's window has been seen, or once Install Update, Skip This Version or Remind Me Later is chosen in it. After **Remind Me Later** they come again when the next daily check finds the update again. **Check for Updates…** makes the app active and shows its answer at once, with no sign.
- **Notifications.** macOS asks once whether Snow Globe may send notifications: after **Check Automatically**, when Sparkle first plans its next check, or before the first notification if that comes sooner. The app asks to show alerts and a badge on its icon, no sounds. After **Don’t Allow** no notification comes, and the line, and the dot where the snowflake is, still show. The answer is changed in System Settings › Notifications › Snow Globe. After **Don’t Check** the question is never asked, since nothing is then looked for on a schedule.
- **After an update** Sparkle starts the new copy, which asks about a screen saver from another build as at any start (see [The screen saver](#the-screen-saver)).
- **A copy without updates.** The app makes its updater only when its Info.plist names a build number, the address of the list (`SUFeedURL`) and the public key (`SUPublicEDKey`). A copy without them, such as one from a plain `./scripts/build.sh` or from Xcode, has no updater: no Check for Updates… in any menu, no question and no request.

## Launch options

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
