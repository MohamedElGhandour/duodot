<div align="center">

# Wasl · وصل

**Your Android phone, connected to your Mac.**
Use the phone's internet on your Mac over a USB cable, the way USB tethering works on a Windows PC.
Files, camera and screen are next.

*Wasl* (وصل) is Arabic for "connection".

![Wasl main window, connected to a Samsung phone](docs/screenshot.png)

</div>

## Features

| Feature | Status | What it does |
|---|---|---|
| **Internet (USB tethering)** | ✅ Works | Your Mac gets internet from the phone over the cable. All apps, games and UDP included. |
| Auto-start tethering | ✅ Works | Wasl switches the phone into USB tethering for you (needs USB debugging), or shows step-by-step screens if it can't. |
| Files | 🔜 Planned | Drag and drop files between the phone and the Mac. |
| Camera | 🔜 Planned | Use the phone's camera as a Mac webcam. |
| Screen | 🔜 Planned | See and control the phone from the Mac. |
| Wi-Fi connection | 🔜 Later | Everything above without the cable. |

Measured on a Galaxy S26 Ultra and an Apple Silicon MacBook: connects in under half a second, **~16 ms** ping, **~200 Mbit/s** download (results in [`memo/tests.md`](memo/tests.md)).

## How it works

Android's USB tethering speaks **RNDIS**, a Microsoft protocol. Windows has a driver for it; macOS doesn't, so plugging the phone into a Mac does nothing. Wasl adds the missing piece in userspace, with no kernel extension and no changes to macOS security settings:

```mermaid
flowchart LR
  phone["Android phone<br/>USB tethering (RNDIS)"] -- USB cable --> engine
  subgraph mac["Mac"]
    engine["Wasl engine (Rust)<br/>speaks RNDIS, gets an IP by DHCP"] --> utun["utun network interface"]
    utun --> apps["Every app on the Mac"]
    ui["Wasl app (SwiftUI)<br/>status, on/off, auto-tethering"] -. status .-> engine
  end
```

- **Engine** (`mac/core`, Rust): claims the phone's RNDIS interface, which macOS leaves unclaimed, runs its own ARP and DHCP, and exposes the link as a `utun` network interface. macOS then routes traffic and DNS through it like any other network. It runs as a background service with admin rights.
- **App** (`mac/app`, SwiftUI): a white window and a menu bar icon showing the status, with one on/off button. It can switch the phone into tethering over ADB.
- **No phone app** is needed for internet: the phone's own tethering does the work.

## Get started

**You need:** a Mac with Apple Silicon (macOS 13 or later), an Android phone with USB tethering, a USB cable, and the Rust toolchain plus Xcode command line tools to build.

1. **Build** the app:

   ```bash
   mac/build.sh
   ```

2. **Open** it:

   ```bash
   open mac/build/Wasl.app
   ```

3. Click **Turn on** and enter your Mac password. This installs the engine as a background service that starts at boot.
4. **Plug in the phone.** Wasl turns on USB tethering for you if USB debugging is on and the Mac is approved; otherwise it shows you where to tap. To make the phone do it on its own every time: *Developer options → Default USB configuration → USB tethering*.

Turn **Wi-Fi off** on the Mac if you want all traffic to go through the phone; macOS prefers Wi-Fi when both are connected.

## Project layout

| Path | What's there |
|---|---|
| [`mac/core`](mac/core) | Tethering engine (Rust) |
| [`mac/app`](mac/app) | Mac app (SwiftUI) |
| [`mac/build.sh`](mac/build.sh) | Builds `mac/build/Wasl.app` |
| [`memo/`](memo) | Decisions, research, tests and the security review |

## Security

The engine runs as root because it creates a network interface and changes routes and DNS. Its code was security-reviewed before use; the serious finding (a phone could take over the Mac's routes) is fixed. Four smaller items are still open and listed in [`memo/security-review.md`](memo/security-review.md). Fix them before sharing builds with others.

## Credits

The engine started from [muta](https://github.com/jost-s/macos-usb-tether-android) by Jost Schulte, MIT licensed (see [`mac/core/LICENSE-muta`](mac/core/LICENSE-muta)).
