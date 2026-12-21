<p align="center"><img src="docs/images/icon.png" width="128" alt=""></p>

<!-- GitHub allows no styles here: the empty paragraph and the line break give the rule under the title room. -->
<h1 align="center">Snow Globe<p></p></h1>

<br>

<p align="center"><b>A sphere on your Mac's desktop that shows what Claude Code is doing.</b><br>
One glance tells you whether your sessions are working, waiting for you, or done.</p>

<p align="center"><img src="docs/images/hero.png" width="880" alt="The globe floating over a window on a desktop: a blue bead for a session at work, an amber particle for one that needs you, a mint one for one that has finished."></p>

<p align="center"><a href="https://github.com/skibumstevo/Snow-Globe/releases/latest/download/Snow-Globe.dmg"><img src="docs/images/download.svg" width="520" alt="Download Snow Globe for Mac"></a></p>

<p align="center">macOS 14 or later · Apple silicon and Intel · free and open source · signed and notarized</p>

<p align="center"><sub>A fork of <a href="https://github.com/Tessera-Technology/Snow-Globe">Snow Globe by Scott Ryder</a>, who made the globe and its library.</sub></p>

## What it shows

<table>
<tr>
<td width="33%" align="center" valign="top"><img src="docs/images/working.png" width="270" alt=""><br><b>Working</b><br>A small blue bead for a session at work.</td>
<td width="33%" align="center" valign="top"><img src="docs/images/needs-you.png" width="270" alt=""><br><b>Needs you</b><br>Amber, pulsing slowly, when a session asks you something.</td>
<td width="33%" align="center" valign="top"><img src="docs/images/finished.png" width="270" alt=""><br><b>Finished</b><br>Mint when a session has finished.</td>
</tr>
</table>

The snow stays white, so that color always means something. Flecks of it take a color for a few seconds when something has just happened, and part of it turns violet while sub-agents are at work. The snow settles when no session is open, and when every session has been idle for ten minutes with none waiting for you or just finished. [The manual](docs/manual.md#what-the-globe-follows) has every sign.

## Install

1. Download the disk image and open it.
2. Drag Snow Globe to Applications and start it from there.
3. The globe floats on your desktop and follows Claude Code by itself. A short welcome says what it shows and how to move and size it.

<p align="center"><img src="docs/images/welcome.png" width="460" alt="The welcome's first page."></p>

## Also in the box

- **A screen saver** that shows what the globe shows. You install it from the app.
- **Signs that need no color:** switch on Differentiate without color.
- **Desktop refraction:** the glass can bend the desktop behind it. It needs Screen Recording permission and stays off until you allow it.
- **Updates:** Snow Globe asks before it ever looks, and installs nothing without you.

## Privacy

- Snow Globe reads Claude Code's status files on this Mac and notices which transcripts were written recently. It never opens a transcript.
- It sends nothing off your Mac. The updater is the one exception: it asks for the list of updates if you allow that, and downloads an update when you choose to install it.
- Desktop refraction is drawn through the glass and nothing else: nothing is saved or sent.

The full account is in [Privacy](docs/privacy.md).

## More

- [The manual](docs/manual.md): everything the app and the screen saver do.
- [For developers](docs/library.md): the globe as a Swift package for your own app.
- [Building, testing and releasing](docs/building.md).
- [Troubleshooting](docs/troubleshooting.md).

## Credits and license

The globe and its library are by Scott Ryder ([Tessera-Technology/Snow-Globe](https://github.com/Tessera-Technology/Snow-Globe)). This fork starts from his release 1.1.0 and adds the floating globe, following Claude Code, the screen saver and the updater. Both are under the [BSD 3-Clause License](LICENSE): Copyright (c) 2026, swryder, and, for what this fork adds, Copyright (c) 2026, Stephen Perry. The license travels inside the app and inside the screen saver. The app includes [Sparkle](https://sparkle-project.org) 2.11.0, under [its own license](LICENSE-Sparkle).
