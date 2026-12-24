<p align="center"><img src="docs/images/icon.png" alt="Duodot icon: two black dots joined by a line" width="96"></p>
<h1 align="center">Duodot</h1>

<p align="center">
  <b>Your Android phone, connected to your Mac with one USB cable.</b><br>
  Use the phone's internet on the Mac, browse its files and photos, and see how much data you use.
</p>

<p align="center"><a href="https://mohamedelghandour.github.io/duodot/"><b>Website and download</b></a></p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-1fb267?logo=apple&logoColor=white">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-native-111111">
  <img alt="Rust engine" src="https://img.shields.io/badge/engine-Rust-b7410e?logo=rust&logoColor=white">
  <img alt="SwiftUI app" src="https://img.shields.io/badge/app-SwiftUI-0a84ff?logo=swift&logoColor=white">
  <img alt="No phone app needed" src="https://img.shields.io/badge/phone%20app-not%20needed-6e6e73">
</p>

<p align="center"><sub>Two dots, one line: your phone, your Mac and the cable between them. Built and tested with a Galaxy S26 Ultra and an Apple Silicon MacBook.</sub></p>

---

## Interface

<p align="center"><img src="docs/images/screen-internet.png" alt="Duodot's main window: Connected, Your Mac is online through your phone, with this connection's data, the month's total and the phone's IP address" width="100%"></p>

A white window with the phone's features down the left. **Internet** shows whether your Mac is online through the phone, with one button to turn it on or off. Below it, **This connection** counts what you've downloaded and uploaded and how long you've been connected, and the **month** card keeps a total for every month.

The antenna is grey with a slash until the phone connects, then turns green. A short sound plays when the link comes up (Glass) and when it drops (Funk). While the window is open Duodot is in the Dock and Cmd-Tab; close it and Duodot stays as an icon in the menu bar.

## How to use it

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/images/screen-panel.png" width="380" alt="The menu bar panel: Connected, the IP address and a Turn off button"><br><b>1. Turn it on</b><br><sub>Click <b>Turn on</b> once and enter your Mac password. The engine is installed and starts with your Mac from then on.</sub></td>
    <td align="center" width="50%"><img src="docs/images/screen-guide.png" width="420" alt="Step-by-step screens: Settings, Connections, Mobile Hotspot and Tethering, USB tethering"><br><b>2. Plug in the phone</b><br><sub>Duodot turns on USB tethering for you. If it can't, it shows you exactly where to tap on the phone.</sub></td>
  </tr>
</table>

That's it: every app on the Mac, games included, now goes online through the phone. When the phone is plugged in, Duodot puts it **before Wi-Fi**, so you don't have to turn Wi-Fi off.

## Features

### Internet over the cable

- **Like USB tethering on Windows.** Android tethers with RNDIS, which macOS has no driver for. Duodot adds the missing driver in userspace: no kernel extension, no changes to macOS security settings, no app on the phone.
- **Fast enough for games.** Connects in under half a second. On a Galaxy S26 Ultra: about **16 ms** ping and **200 Mbit/s** download, sometimes up to **600 Mbit/s**. It depends on the phone's 5G or Wi-Fi signal and on the cable: going past 480 Mbit/s takes a USB 3 cable. TCP, UDP and DNS all go through it.
- **Phone first.** While the phone is connected it's the Mac's main route, even with Wi-Fi on. Unplug it and the Mac goes back to Wi-Fi by itself.
- **Turns tethering on for you.** With USB debugging on and the Mac approved, Duodot switches the phone to USB tethering whenever you plug it in. The switch for this is in Settings. USB debugging is [optional](#usb-debugging-is-optional).
- **Shows you how to set up the phone.** **Full experience** walks through turning on USB debugging, and **Internet only** through turning on USB tethering by hand, both with drawn Samsung screens. The guide opens by itself for new users whose phone doesn't connect, and any time from the Internet, Files and Settings pages. If you're online without USB debugging, a small hint says what you're missing. Picking the full experience also downloads `adb` from Google if the Mac doesn't have it, after checking Google's signature. Without internet, that waits until the phone is connected.

### Usage

- **This connection:** download, upload and how long you've been connected.
- **Every month:** the month's total with a small bar for each month; the arrows go back through earlier months.
- The engine counts the bytes itself, so the numbers match what really went through the phone.

### Files and photos

- **Files:** browse the phone's folders from the Mac and drag files both ways, to and from Finder, over the same cable. Your internet keeps working while files move.
- **Gallery:** the phone's photos and videos, newest first and grouped by month. Thumbnails load as you scroll and are kept on the Mac, so photos you've seen show up at once. Open a photo or video right inside Duodot.

### Coming next

| Feature | Status |
|---|---|
| Phone screen on the Mac, with mouse and keyboard control | Planned |
| Phone camera as a Mac webcam | Planned |
| The same features over Wi-Fi, without the cable | Later |

## How it works

```mermaid
flowchart LR
  phone["Android phone<br/>USB tethering (RNDIS) + USB debugging"] -- USB cable --> engine
  subgraph mac["Mac"]
    engine["Duodot engine (Rust)<br/>RNDIS, DHCP, byte counts"] --> utun["utun network interface"]
    utun --> apps["Every app on the Mac"]
    ui["Duodot app (SwiftUI)<br/>status, usage, files, gallery"] -. status socket .-> engine
    ui -. adb .-> phone
  end
```

- **Engine** ([`mac/core`](mac/core), Rust): claims the phone's RNDIS interface, runs its own ARP and DHCP, and exposes the link as a `utun` interface. macOS then routes traffic and DNS through it like any other network. It runs as a background service (`app.duodot.core`) with admin rights and reports its state on `/var/run/duodot.sock`.
- **App** ([`mac/app`](mac/app), SwiftUI): the window and the menu bar icon. It reads the engine's status and talks to the phone over ADB to turn on tethering and to move files.
- **Design system** ([`mac/app/Tokens.swift`](mac/app/Tokens.swift)): every size, space and color comes from one file, and [`mac/scripts/check-tokens.sh`](mac/scripts/check-tokens.sh) stops the build if a raw value sneaks in.

## Get started

**Just want the app?** [Download the latest version](https://github.com/MohamedElGhandour/duodot/releases/latest/download/Duodot.zip) and follow the [install steps](https://mohamedelghandour.github.io/duodot/#install). To build it yourself:

**You need:** a Mac with Apple Silicon (macOS 14 or later), an Android phone with USB tethering, a USB cable, the Rust toolchain and the Xcode command line tools. For auto-tethering and Files: USB debugging on the phone and `adb`, which Duodot can install for you.

1. **Build** the app:

   ```bash
   mac/build.sh
   ```

2. **Open** it:

   ```bash
   open mac/build/Duodot.app
   ```

3. Click **Turn on** and enter your Mac password.
4. **Plug in the phone.** If USB debugging is on, tick **Always allow from this computer** and tap **Allow**. If it's off, turn on USB tethering on the phone.
5. In Duodot, click **Allow this phone** and enter your Mac password. You do this once per phone.

## USB debugging is optional

The internet connection doesn't need USB debugging. Duodot uses it, through `adb`, for two extras: turning on USB tethering for you, and the Files page.

| | With USB debugging | Without it |
|---|---|---|
| Internet through the phone | Yes | Yes |
| Files and photos | Yes | No |
| Turning on tethering | Duodot does it | The phone does it, or you do |

USB debugging gives an approved computer a lot of control over the phone, so only allow it on your own Mac.

### Use Duodot without USB debugging

1. On the phone, open **Settings → Developer options** and turn off **USB debugging**. Keep Developer options itself on. (Can't see it? Tap **Build number** seven times; it's under **About phone**, on Samsung in **Software information**.)
2. Still in Developer options, tap **Default USB configuration** and choose **USB tethering**.
3. In Duodot, open **Settings** and turn off **Turn on USB tethering for me**.
4. Unplug the cable, unlock the phone and plug it back in.

Tethering should now start when you plug in. Many phones apply this setting only while unlocked, and some ignore it. If yours does, turn on USB tethering by hand each time; on Samsung it's in **Settings → Connections → Mobile Hotspot and Tethering**.

### "Allow USB debugging?" keeps appearing

Tick **Always allow from this computer** before you tap **Allow**. Without the tick, the approval covers one connection only. Switching to tethering reconnects the phone, so it can ask a second time.

Android may also ask again after about a week without connecting. To stop that, turn on **Disable adb authorization timeout** in Developer options.

## Project layout

| Path | What's there |
|---|---|
| [`mac/core`](mac/core) | Tethering engine (Rust) |
| [`mac/app`](mac/app) | Mac app (SwiftUI): window, menu bar, Files, Gallery, design tokens |
| [`mac/icon`](mac/icon) | The app icon |
| [`mac/build.sh`](mac/build.sh) | Builds `mac/build/Duodot.app` |
| [`mac/release.sh`](mac/release.sh) | Builds the app and publishes it as a GitHub release |
| [`docs`](docs) | The website and its images |

## Security

The engine runs as root because it creates a network interface and changes routes and DNS. Its code was security-reviewed before use; the serious finding (a phone could take over the Mac's routes) is fixed.

- **Only phones you allow are used.** Any USB device can pretend to be a tethering phone, so Duodot asks before it uses a new one. It recognizes a phone by its USB serial number, which a device that already knows it could copy. The list is in `/Library/Application Support/Duodot/phones`; delete that file to forget every phone.
- **DNS settings are temporary.** macOS removes them as soon as the engine stops, even if it crashes.

Found a security problem? [Report it privately](SECURITY.md).

Every finding from that review is fixed. Duodot is still new and little tested, so treat it as experimental.

## Credits

The engine started from [muta](https://github.com/jost-s/macos-usb-tether-android) by Jost Schulte, MIT licensed (see [`mac/core/LICENSE-muta`](mac/core/LICENSE-muta)).

## License

Duodot is [MIT licensed](LICENSE). The parts that come from muta stay under [muta's own MIT license](mac/core/LICENSE-muta).
