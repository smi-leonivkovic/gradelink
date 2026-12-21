# GradeLink

Use a MacBook Pro's XDR panel as an uncompressed grading display for a Mac Studio, over one Thunderbolt cable.

The Studio gets a virtual 3024 x 1964 display. Its picture is captured, sent without a codec over the Thunderbolt Bridge and copied byte for byte into a fullscreen Metal layer on the MacBook.

## Measured

Mac Studio M5 Max to MacBook Pro 14" M3 Pro, macOS 27, 50 Hz. "Error" is the pattern drawn on the Studio against the pixels handed to the MacBook's compositor, in 10-bit codes.

| | SDR | HDR (PQ) |
| --- | --- | --- |
| Pixel format | half float, Display P3 | 10-bit, P3-D65 PQ |
| Largest error | 0 (Rec.709-A ramp: 1) | 1 |
| Bandwidth | 19 Gbit/s | 9.5 Gbit/s |
| Draw to panel, median | 42 ms | 40 to 59 ms |
| Draw to panel, 99% | 51 ms | 47 to 67 ms |

The link itself carries about 36 Gbit/s. Repeat the measurement with `gradelink check`.

Not measured: the light coming off the panel. That needs a meter.

## Start

GradeLink waits in the Studio's menu bar and opens at login. Connect the MacBook by Thunderbolt and it asks **Use the MacBook as a grading monitor?** Yes

- creates the display and starts the receiver on the MacBook over SSH,
- switches the MacBook to its native resolution and the matching reference mode (HDTV Video for SDR, HDR Video for HDR).

Unplug it or choose Stop, and the display is gone and the MacBook has its own resolution and preset back. It asks again at the next connect.

Then in Resolve: Workspace > Video Clean Feed > GradeLink. **Use Mac display color profiles for viewers** must be on, for HDR also **Use 10-bit precision in viewers if available**.

SDR or HDR, test pattern, stop and Open at login are in the menu bar. On the MacBook `S` shows stats, `Esc` quits.

## Set up once

Needs macOS 15 or later, Xcode on the Mac that builds, and SSH with a key from the Studio to the MacBook.

```sh
scripts/deploy.sh <ssh host of the MacBook>          # builds, installs to ~/Applications on the MacBook
cp -R dist/GradeLink.app ~/Applications/
~/Applications/GradeLink.app/Contents/MacOS/gradelink send --to <MacBook's Thunderbolt Bridge IP> --ssh <ssh host>
```

Address and host are remembered. macOS asks once for Screen Recording on the Studio. The app is signed ad hoc, so it asks again after a rebuild. Set `CODESIGN_IDENTITY` to a real certificate to avoid that.

Options: `--hz 50` fits 25 fps (default), `48` for 24, `60` for 30. The picture is 3024 x 1890, below the notch. `--below-notch no` uses the full 3024 x 1964, where the notch covers part of 3:2 and vertical pictures.

## Test pattern

Menu > Test pattern. Top to bottom: color bars, gray, red, green and blue ramps with every 10-bit code, ten gray patches, noise.

Patches for a meter, left to right. HDR: 0, 1, 5, 10, 48, 100, 203, 400, 600, 1000 nits. SDR: ten equal steps from code 0 to 1023, sRGB curve.

## What we learned about macOS

- `CGVirtualDisplay` has an 8-bit framebuffer unless the mode is created with `transferFunction: 1`. So SDR uses an HDR display too.
- ScreenCaptureKit's SDR range is off by up to 7 codes on that display. The HDR range is exact.
- 10-bit Display P3 can't hold gamma 2.4 shadows: 107 of 1024 levels are lost. Half float holds all of them.
- In PQ, linear 1.0 is 100 nits. Values up to 5000 nits came through unclipped.
- `SCStreamFrameInfo.displayTime` lies in the future. Latency measured from it looks like zero.
- The tag `CGColorSpace.itur_709` decodes with gamma 2.4 on macOS 27, not 1.961. Material with an explicit 1.961 profile comes through as 1.961.

## Limits

- `CGVirtualDisplay` and the preset switch (`MonitorPanel`) are private APIs. A macOS update can break them.
- No authentication or encryption. The socket is pinned to `bridge0`, so whoever is on the cable can send a picture.
- One direction only: no mouse or keyboard back.
- Not a replacement for a calibrated reference monitor on a DeckLink or UltraStudio for final HDR delivery.

## License

MIT. The use of `CGVirtualDisplay` follows [DeskPad](https://github.com/Stengo/DeskPad) (MIT).
