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

- `android/`: phone app (Kotlin).
- `mac/`: Mac app (Swift).

For now everything runs over the USB cable (ADB). A Wi-Fi connection is planned later.

Target devices: Samsung Galaxy S26 Ultra and MacBook (Apple Silicon).
