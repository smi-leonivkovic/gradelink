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

Open **GradeLink on the MacBook**. The Studio notices it over the cable, creates the display and sends its picture. `Esc` ends it, and both Macs go back to how they were.

Or from the Studio: when you connect the MacBook while its app is closed, the Studio asks **Use the MacBook as a grading monitor?** and starts the app there over SSH.

For this GradeLink waits in the Studio's menu bar and opens at login.

In Resolve: Workspace > Video Clean Feed > GradeLink. **Use Mac display color profiles for viewers** must be on, for HDR also **Use 10-bit precision in viewers if available**.

- Resolve hides its clean feed whenever another app is in front. GradeLink holds the last picture until Resolve is back, so playback in the background shows a still.
- Format, in the Studio's menu: **Full MacBook panel** (3024 x 1964, 1:1 pixels), **Vertical window, 9:16** (1080 x 1920) or **Wide window, 16:9** (1920 x 1080). The window formats open a resizable window that keeps its aspect ratio and floats above other apps, so the MacBook stays usable next to it. They never change the MacBook's resolution or preset, and the picture is scaled to the window. Closing the window ends it. Changing the format restarts the stream, so pick Video Clean Feed > GradeLink in Resolve again.
- Only the MacBook, Resolve running on it: menu bar **This MacBook: vertical window, 9:16** or **wide window, 16:9**, or `gradelink local --format vertical|wide`. Then pick Video Clean Feed > GradeLink in Resolve. The window plays live while Resolve is in front. Resolve hides its clean feed when another app is in front, and the window then keeps the last frame. It stays black until the feed shows for the first time.
- SDR uses the MacBook's own display preset and brightness. **SDR reference brightness** in the Studio's menu switches to HDTV Video (BT.709-BT.1886), fixed at 100 nits. HDR always switches to HDR Video (P3-ST 2084).
- The picture uses the full 3024 x 1964, so the notch covers part of 3:2 and vertical pictures. `--below-notch yes` starts below it.
- On the MacBook `S` shows stats.

## Set up once

Needs macOS 15 or later, Xcode on the Mac that builds, and SSH with a key from the Studio to the MacBook.

```sh
scripts/make-signing-identity.sh                     # once, so macOS keeps the permission across builds
scripts/deploy.sh <ssh host of the MacBook>          # builds, installs to ~/Applications on the MacBook
cp -R dist/GradeLink.app ~/Applications/
~/Applications/GradeLink.app/Contents/MacOS/gradelink send --to <MacBook's Thunderbolt Bridge IP> --ssh <ssh host>
```

Address and host are remembered. macOS asks once for Screen Recording on the Studio.

`--hz 50` fits 25 fps (default), `48` for 24, `60` for 30.

## Test pattern

Menu > Test pattern. Top to bottom: color bars, gray, red, green and blue ramps with every 10-bit code, ten gray patches, noise.

Patches for a meter, left to right. HDR: 0, 1, 5, 10, 48, 100, 203, 400, 600, 1000 nits. SDR: ten equal steps from code 0 to 1023, sRGB curve.

## What we learned about macOS

- `CGVirtualDisplay` has an 8-bit framebuffer unless the mode is created with `transferFunction: 1`. So SDR uses an HDR display too.
- ScreenCaptureKit's SDR range is off by up to 7 codes on that display. The HDR range is exact.
- 10-bit Display P3 can't hold gamma 2.4 shadows: 107 of 1024 levels are lost. Half float holds all of them.
- In PQ, linear 1.0 is 100 nits. Values up to 5000 nits came through unclipped.
- `SCStreamFrameInfo.displayTime` lies in the future. Latency measured from it looks like zero.
- ScreenCaptureKit buffers kept for a while (to hold or send a frame) make it deliver buffers it never drew again: now and then a frame showed a picture from seconds before, in SDR and HDR. GradeLink copies every frame and gives the buffer back at once. With `queueDepth` 4 instead of 8, capture also stalled for about 1.1 s now and then.
- The tag `CGColorSpace.itur_709` decodes with gamma 2.4 on macOS 27, not 1.961. Material with an explicit 1.961 profile comes through as 1.961.

## Limits

- `CGVirtualDisplay` and the preset switch (`MonitorPanel`) are private APIs. A macOS update can break them.
- No authentication or encryption. The socket is pinned to `bridge0`, so whoever is on the cable can send a picture.
- One direction only: no mouse or keyboard back.
- Not a replacement for a calibrated reference monitor on a DeckLink or UltraStudio for final HDR delivery.

## License

MIT. The use of `CGVirtualDisplay` follows [DeskPad](https://github.com/Stengo/DeskPad) (MIT).
