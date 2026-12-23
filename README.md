# Photobooth

An iPad app that runs a photo booth by itself. Guests tap the screen, a Sony camera takes the
photos, and a printer hands them a 4×6. I built it for my own booth, which is called SnapSpot.

This is a personal project that I run on my own hardware. The source is available for
noncommercial use. See [License](#license).

## What it does

- **Photos.** Single shots, collages and strips, with a countdown, pose hints and a print at the end.
- **GIFs.** Boomerang and stop motion.
- **Video messages.** Guests can record a message for the guestbook.
- **Nonstop.** One session after another until the guests walk away.
- **Looks.** Twelve themes that change the screens and the prints.
- **A layout builder.** Arrange photos, text, stickers and a host's logo on the print.
- **An Operator Mode.** Behind a PIN: event setup, test sessions, device status, gallery and export.
  The PIN starts as 1234, so change it.
- **A remote.** The same app on a phone can watch and control the booth over the local network.
- **Protected events.** Guest photos and videos are encrypted on the iPad and need the event's
  password to open. There is a recovery key too.
- **A party reel.** Makes a highlight video from an event.

Two extras are off until you set them up:

- **An AI assistant** that helps design layouts and artwork. It uses your own OpenAI API key, which is
  kept in the Keychain.
- **QR codes** that let guests download their photo. See [Photo sharing](#photo-sharing).

## Hardware

| Part | What the code supports |
|---|---|
| iPad | iPadOS 26 or later, with USB-C |
| Camera | A Sony camera with the "PC Remote" USB mode. I use an A7 III. |
| Backup camera | The iPad's front camera, used when the Sony isn't available |
| Capture card | Optional. A USB (UVC) HDMI card, for a smoother preview and for video messages |
| Printer | Any printer or print queue that takes JPEG over IPP, or any AirPrint printer |

My printer is a DNP DS40. It has no network port, so a Raspberry Pi shares it with the iPad. That part
has its own project: [dnp-pi-server](https://github.com/soccerdude288/dnp-pi-server).
For other printers, set the roll size in Printer settings.

### Setting up the camera

1. Set USB Connection to **PC Remote**.
2. On the A7 III, set PC Remote Settings → Still Img. Save Dest. to **PC+Camera**.
3. Set the auto power off time to its longest value.
4. If you use a capture card, set HDMI Info. Display to **Off**. Otherwise the camera's menus show up in the video.
5. Turn the camera on, plug it in, and allow camera access when the iPad asks.

## How it's put together

It's a SwiftUI app with no third-party packages.

| Path | What it holds |
|---|---|
| `PhotoboothPOC/PTP.swift`, `CameraController.swift` | Talking to the Sony camera over USB |
| `PhotoboothPOC/HDMICapture.swift` | Video from the capture card |
| `PhotoboothPOC/Kiosk/Flow` | The guest session, from tap to print |
| `PhotoboothPOC/Kiosk/Composite` | Drawing the prints |
| `PhotoboothPOC/Kiosk/Printing` | The print queue, IPP and AirPrint |
| `PhotoboothPOC/Kiosk/Remote` | The booth and phone ends of the remote |
| `PhotoboothPOC/Kiosk/Storage` | Events, encryption, export and recovery |
| `PhotoboothTests`, `PhotoboothPOCUITests` | Unit and UI tests |

A few choices that shaped it:

- **The camera gets one command at a time.** Everything goes through a single loop.
- **A broken part shouldn't stop the party.** If the Sony drops out, the front camera can take over.
  If the printer runs out, prints wait in a queue.
- **Everything has a fake.** The simulator can't see USB cameras, so it uses a pretend camera and printer.
  You can try the guest flow without any hardware.

The camera control follows what the [libgphoto2](https://github.com/gphoto/libgphoto2) project
worked out about Sony's protocol. Thank you to its authors. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Building

You need a Mac with Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

```sh
xcodegen generate
open PhotoboothPOC.xcodeproj
```

Pick an iPad simulator and run. That needs no signing.

For a real iPad, copy the settings file, fill in your own bundle ID prefix and Apple team ID, then
generate the project again:

```sh
cp Config/Local.example.xcconfig Config/Local.xcconfig
xcodegen generate
```

Change signing there, not in Xcode. The project file is remade each time.

## Tests

```sh
xcodebuild test -project PhotoboothPOC.xcodeproj -scheme PhotoboothPOC \
  -destination 'platform=iOS Simulator,name=<an iPad simulator>' \
  -only-testing:PhotoboothTests
```

Leave out the last line to run the UI tests as well. `CameraFlowUITests` needs a real iPad
and camera, and skips itself in the simulator.

`scripts/screenshots.sh` takes a picture of every screen, and `scripts/diff-shots.py` compares two sets
(it needs Pillow). `scripts/log-server.py` receives logs from an iPad on the same network. It has no password,
so only run it on a network you trust.

## Photo sharing

The booth can upload a photo and show a QR code for it. **The server for this isn't included.** No address is
built in, and the feature stays off until you add one in Operator Mode → Device & tools → QR code sharing,
along with an upload token.

If you want to write your own, it needs one endpoint. `POST /upload` gets a JPEG with the token in an
`X-Upload-Token` header, and answers `201` with `{"id", "url", "imageUrl"}`. The QR code opens `url`.
It should answer `401` for a wrong token and `400` for an empty body.

## Limits

- I have only used it with my own hardware. Other Sony cameras may need changes.
- The app reads the camera's exposure settings but can't change them. Set those on the camera.
- Some DS40 details haven't been checked against the printer. The code marks them as unverified.
- The app is only in English.

## License

[PolyForm Noncommercial 1.0.0](LICENSE). You can read, use, change and share this for noncommercial
purposes. Commercial use isn't covered.

Fonts and a few other items have their own terms, listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Made by Taylor Earl.
