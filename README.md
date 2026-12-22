<p align="center"><img src="docs/logo.png" width="148" alt="SuperNotch icon: an orange S made by cutting two Mac notches into a square"></p>
<h1 align="center">SuperNotch for Mac</h1>
<p align="center"><b>Your MacBook's notch, put to work.</b><br>
Music, calendar, battery, AI limits, your GitHub graph and a focus timer, one hover away.</p>
<p align="center">
  <img src="docs/badges/macos.svg" alt="macOS 14 or later">
  <img src="docs/badges/chip.svg" alt="Apple silicon">
  <img src="docs/badges/swift.svg" alt="SwiftUI and AppKit">
  <a href="LICENSE"><img src="docs/badges/license.svg" alt="MIT license"></a>
</p>
<p align="center">
  <a href="https://github.com/clankclankclankclank/supernotch/releases/latest"><b>Download for Mac</b></a>
  &nbsp;·&nbsp; <a href="#install">Install</a>
  &nbsp;·&nbsp; <a href="#privacy">Privacy</a>
  &nbsp;·&nbsp; <a href="#build-from-source">Build</a>
</p>

<p align="center"><img src="docs/demo.gif" width="860" alt="The Mac notch opening into music, AI usage, battery, GitHub and focus timer pages"></p>

Move the pointer to the notch and the panel opens. Move away and it closes. There is no Dock icon and no window to manage.

SuperNotch is a free, open source Mac app written in Swift with SwiftUI and AppKit. It runs on every Mac with Apple silicon: MacBook Pro, MacBook Air, iMac, Mac mini and Mac Studio. On a Mac or display without a notch, it sits at the top center of the screen.

## What your notch can do

### Music and your day
See and control whatever is playing on your Mac, from a YouTube video in your browser to Spotify or Apple Music. Today's events and open reminders sit beside it.

<p align="center"><img src="docs/home.png" width="720" alt="Now playing controls next to today's calendar events and reminders in the Mac notch"></p>

### Mac and AirPods battery
Your Mac's charge and time left, next to the left, right and case levels of your AirPods. Other Bluetooth devices appear when macOS reports their battery. Added in 1.2.

<p align="center"><img src="docs/battery.png" width="720" alt="Mac battery beside AirPods left, right and case levels"></p>

### Claude and Codex limits
See how much of your 5-hour and weekly limits you have used. The white mark shows how far through the window you are, so you can tell if you are burning through it too fast.

<p align="center"><img src="docs/usage.png" width="720" alt="Claude Code and Codex usage bars side by side"></p>

### Your GitHub graph
The last year of contributions in GitHub's own colors. Hover over a day for its count, or click to open it on your profile. Review requests, your pull requests and assigned issues are one tab away.

<p align="center"><img src="docs/github.png" width="720" alt="GitHub contribution graph for the last year"></p>

### Focus timer
Pick 5, 25 or 50 minutes. The countdown sits beside the notch while it runs and disappears when it stops.

<p align="center"><img src="docs/focus.png" width="720" alt="Focus timer counting down"></p>

### Make it yours
Drag the shortcuts along the bottom of the panel to rearrange them. In Settings, click one to show or hide it, and choose one of two panel sizes. There are also YouTube channel stats and a Siri button. Finder and Tools are off until you turn them on.

<p align="center"><img src="docs/settings.png" width="720" alt="Settings with a tile for each shortcut"></p>

<sub>Screenshots use invented sample data on a drawn desktop.</sub>

### Tools

Added in 1.2. Press **Control–Option–N** to open the notch from the keyboard. Use ← and → to change pages and Esc to leave. Turn on **Tools** in Settings for four more pages, or reach them with the arrow keys.

- **Live** shows the focus clock, partial downloads in a folder you choose and commands started with the included helper. Try `./notch-job "Build" ./build.sh` from this repository. The installed helper lives in `SuperNotch.app/Contents/Resources/notch-job`.
- **Actions** takes an `owner/repository` and shows its last ten GitHub Actions runs. Private repositories need Actions read access. You can use the GitHub CLI connection.
- **Clips** is a clipboard history, off by default. It keeps up to 20 copies in memory. Search text, URLs or image dimensions and time, then click to copy again. Clear or switch it off to erase history. Some sensitive copies lack a privacy marker and can appear here.
- **Layouts** lets you choose which page to show when an app becomes active.

On Claude and Codex pages, **Recent** estimates the limit time from changing readings in the last hour or day. Until enough readings arrive, the estimate uses the whole window. Neither estimate is a guarantee.

## Install

You need a Mac with Apple silicon (M1 or newer) and macOS 14 Sonoma or later. A notch is optional.

1. Download the DMG from [the latest release](https://github.com/clankclankclankclank/supernotch/releases/latest) and drag SuperNotch onto Applications.
2. Open it. macOS will say it cannot check the app, because it is not registered with Apple. Click **Done**.
3. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to SuperNotch.

The panel shows itself for a few seconds on first launch. Quit with the power button in the panel.

After an update, macOS asks you to approve the new version, may ask for permissions again, and GitHub needs reconnecting. That is the cost of not having an Apple developer certificate.

## Privacy

There is no SuperNotch account, server or tracking. Clipboard items and recent quota samples disappear on quit. Layouts, the chosen folder and the Actions repository are saved locally. The Live page reads partial download names and sizes. The helper stores a temporary task label, PID and start time while the command runs.

- **GitHub:** choose **Connect GitHub** and enter a short code on github.com. The sign-in stays in your Mac's Keychain and has read-only access to issues and pull requests. If you use the `gh` command-line tool, you can pick that sign-in instead.
- **Claude and Codex:** usage comes from files those tools already keep on your Mac. While a Claude usage page is open, SuperNotch also runs Claude Code's own `/usage` command to refresh the numbers.
- **YouTube:** an API key you enter goes only to Google and is forgotten when you quit.
- **Now playing:** read from macOS on your Mac, and never stored or sent. Choosing Spotify or Music directly adds shuffle and repeat for Spotify, and asks for permission first.
- **Calendar and Reminders:** read on your Mac, after you allow it.
- **Battery:** read from macOS when you open the page. Nothing is stored.

## Build from source

Apple's Command Line Tools are enough. You do not need Xcode.

```bash
git clone https://github.com/clankclankclankclank/supernotch.git
cd supernotch
./build.sh
build/SuperNotch.app/Contents/MacOS/SuperNotch --test
open build/SuperNotch.app
```

To pack a DMG, run `./release.sh`. If you publish your own version, register your own GitHub App and put its Client ID in `Info.plist`.

## Help other Mac users find it

If SuperNotch earns its place in your notch, a star helps the next Mac user find it. [Bug reports and ideas](https://github.com/clankclankclankclank/supernotch/issues) are welcome.

## Credits

Released under the [MIT license](LICENSE). Claude, OpenAI and GitHub marks come from [Simple Icons](https://simpleicons.org) and belong to their owners. SuperNotch is not affiliated with Anthropic, OpenAI, GitHub, Google, Spotify or Apple.
