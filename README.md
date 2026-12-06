# Tethrd

Share your Android phone's internet with your Mac over a USB cable, the way USB tethering works on a Windows PC.

## Goal (v1)

Plug the phone into the Mac with a cable → the Mac gets internet from the phone. Nothing else yet.

## Parts

- `android/` — phone app (Kotlin): runs the relay that carries the Mac's traffic out through the phone's connection.
- `mac/` — Mac app (Swift): connects over the cable (ADB) and routes the Mac's traffic through the phone.

Target devices: Samsung Galaxy S26 Ultra + MacBook (Apple Silicon).
