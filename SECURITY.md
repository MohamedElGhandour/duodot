# Security

## Report a problem

Please don't open a public issue for a security problem. [Report it privately](https://github.com/MohamedElGhandour/duodot/security/advisories/new) instead. Only the maintainer can see it.

Include the Duodot version, your macOS version, and the steps to make it happen. Remove IP addresses and serial numbers from logs and screenshots first.

Duodot is a one-person project, so an answer can take a few days.

## Which versions get fixes

Only the [latest version](https://github.com/MohamedElGhandour/duodot/releases/latest).

## What to look at

The most sensitive part is the engine ([`mac/core`](mac/core)). It runs as root and reads data that a USB device controls. These matter most:

- A USB device or a phone that can run code on the Mac, crash the engine, or change routes or DNS beyond its own connection.
- A phone that is used without being allowed first.
- Another program on the Mac that can use Duodot to get admin rights.

## Known limits

- The app isn't signed with an Apple developer certificate, so macOS can't confirm who made it. Download it only from this repo or its website.
- A phone is recognized by its USB serial number. A device that already knows an allowed phone's number could copy it.
