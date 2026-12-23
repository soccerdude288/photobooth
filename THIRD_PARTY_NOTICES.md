# Third-party notices

The license in [LICENSE](LICENSE) covers my own work in this project. It does not cover the
items below, which keep their own terms.

## libgphoto2

Sony doesn't publish how its cameras are controlled over USB. I learned the command sequence,
the property codes and the layout of the property list from
[libgphoto2](https://github.com/gphoto/libgphoto2), whose authors worked them out. It is
licensed under the GNU LGPL. libgphoto2 itself is not included or linked here.

These files draw on it, and their comments say where:

- `PhotoboothPOC/PTP.swift`
- `PhotoboothPOC/CameraController.swift`
- `PhotoboothPOC/Kiosk/Devices/SonyMainCamera.swift`
- `PhotoboothPOC/Kiosk/Devices/CameraAudit/`

## Fonts

The fonts in `PhotoboothPOC/Kiosk/Theme/Fonts` are under the SIL Open Font License 1.1. Each
license, with its copyright line, is in `PhotoboothPOC/Kiosk/Theme/Fonts/licenses`.

Bricolage Grotesque, Cormorant Garamond, DM Serif Display, Fredoka, Josefin Sans, Jost,
Lilita One, Ms Madi, Plus Jakarta Sans, Poiret One, Space Grotesk, Space Mono.

## Images

The sample photo of three people, the olive paper texture and the botanical drawings in
`Assets.xcassets` were made with an AI image generator. The people in the sample photo aren't real.

## Names

SnapSpot and its logos are the name and artwork of my own booth. Please use your own if you run
one. Sony, DNP, Canon, AirPrint, iPad and other product names belong to their owners. This
project isn't affiliated with any of them.
