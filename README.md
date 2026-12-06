# Wasl (وصل)

*Wasl* is Arabic for "connection".

Connect your Android phone to your Mac with a USB cable and use it from the Mac: its internet, its files, its camera, its screen.

## Roadmap

Features are built one at a time, in this order:

1. **USB tethering**: the Mac gets internet from the phone over the cable, like USB tethering on a Windows PC. *(current)*
2. **File transfer**: move files between the phone and the Mac with drag and drop.
3. **Phone camera as Mac webcam**: use the phone's camera in Mac apps.
4. **Phone screen on Mac**: see and fully control the phone from the Mac.
5. More to come.

## Parts

- `mac/core/`: the engine (Rust). Speaks RNDIS to the phone in userspace and gives the Mac a network connection. Runs as a background service with admin rights.
- `mac/app/`: the menu bar app (SwiftUI). One status line and one on/off button.
- `android/`: phone app (Kotlin), for later features.

Build the Mac app: `mac/build.sh` → `mac/build/Wasl.app`.

## Credits

The engine in `mac/core/` started from [muta](https://github.com/jost-s/macos-usb-tether-android) by Jost Schulte (MIT, see `mac/core/LICENSE-muta`).

For now everything runs over the USB cable (ADB). A Wi-Fi connection is planned later.

Target devices: Samsung Galaxy S26 Ultra and MacBook (Apple Silicon).
