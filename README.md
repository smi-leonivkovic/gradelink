# GradeLink

DaVinci Resolve's clean feed without extra hardware. Two ways to use it:

- **One Mac:** the clean feed in a floating, resizable window next to your other apps. 9:16 for vertical timelines or 16:9.
- **Two Macs:** a MacBook Pro's XDR panel as an uncompressed full-screen grading display for another Mac, over one Thunderbolt cable.

GradeLink adds a virtual display, Resolve puts its clean feed on it, and GradeLink shows that picture. No codec in between.

## Install

Needs macOS 15 or later and Apple's developer tools (`xcode-select --install`). There is no ready-made download yet, the script builds it on your Mac.

```sh
git clone https://github.com/smi-leonivkovic/gradelink.git
cd gradelink
scripts/install.sh
```

It installs to `~/Applications` and opens GradeLink in the menu bar. To update: `git pull`, then the script again. It also creates a local signing certificate, so macOS keeps your permissions across updates.

## One Mac

1. Open GradeLink and choose **On This Mac**. Later you switch between 9:16 and 16:9 in the menu bar.
2. macOS asks for **Screen Recording**. Allow it, then choose the window in the menu again.
3. Press **Show Clean Feed Here** in the window. The first time macOS asks for **Accessibility**, because the button presses Resolve's own menu item.

Without Accessibility, choose it in Resolve yourself: Workspace > Video Clean Feed > GradeLink. The button needs Resolve in English.

The window plays live while Resolve is in front. Resolve hides its clean feed as soon as another app is in front, so the window keeps the last frame. Point at it and press **Back to Resolve** to go on. Clicking or dragging the window itself doesn't take Resolve out of front.

The window is only the picture. Its close button appears when you point at it, a right-click has positions and stats.

In the menu bar under **Settings**:

- **Start with Resolve** opens the window when Resolve starts and closes it when Resolve quits. It also switches on **Open at Login**, because GradeLink has to be running to notice.
- **Pick Clean Feed Automatically** presses the button for you, once per start of Resolve. Needs Accessibility.
- **Frame Rate** matches the display to your timeline. **Color** switches between SDR and HDR (PQ). Both restart the window.

**Window Position** puts the window into a corner, onto a side or into the center of the screen it is on. A right-click on the window has the same list. Let go of the window near an edge and it snaps there, hold Option to place it freely. Window managers such as Rectangle work too when you drag the window to an edge. Their keyboard shortcuts don't, because they act on the app in front and that stays Resolve.

Resize it to any shape: wider than tall switches to 16:9, taller than wide to 9:16. Resolve gets one square 1920 x 1920 display for both, so nothing changes there. After an update from 0.1, restart Resolve once: until then it keeps its old feed size, and 16:9 has fewer pixels.

The window remembers its place and size per format. The picture is scaled to the window, so use it for framing and reference, not for 1:1 pixels.

## Two Macs

1. Install GradeLink on both and connect them with a Thunderbolt cable.
2. On the MacBook, choose **On Another Mac**. With the cable connected, the menu shows this Mac's address.
3. On the Mac with Resolve, choose **Send to a MacBook…** and enter that address. Allow **Screen Recording**.
4. In Resolve: Workspace > Video Clean Feed > GradeLink.

`Esc` on the MacBook ends it, and both Macs go back to how they were. `S` shows stats.

- **Pick Clean Feed Automatically** in the sender's menu does step 4 for you. Needs Accessibility and Resolve in English.
- Sending from a laptop has no menu entry yet: `gradelink send --to <address>`.
- **Format** in the sender's menu: full panel for the 14-inch (3024 x 1964) or 16-inch MacBook Pro (3456 x 2234), or a window. The 16-inch size is untested, reports welcome.
- SDR uses the MacBook's own display preset and brightness. **SDR reference brightness** switches to HDTV Video (BT.709-BT.1886), fixed at 100 nits. HDR always switches to HDR Video (P3-ST 2084).
- The picture uses the full panel, so the notch covers part of 3:2 and vertical pictures. `--below-notch yes` starts below it.
- `--hz 50` fits 25 fps (default), `48` for 24, `60` for 30.
- With an SSH key on the MacBook, the sender can start GradeLink there by itself: `gradelink send --to <address> --ssh <host>`, once. `scripts/deploy.sh <host>` installs a build over SSH.

The command line tool is `~/Applications/GradeLink.app/Contents/MacOS/gradelink`.

## Resolve settings

**Use Mac display color profiles for viewers** must be on, for HDR also **Use 10-bit precision in viewers if available**.

## When something doesn't work

| What you see | What to do |
| --- | --- |
| The window stays black with a hint | Do what the hint says. It follows what Resolve is doing. |
| GradeLink isn't in Resolve's menu | Start GradeLink first, then restart Resolve. |
| "macOS sends no picture of the GradeLink display" | Log out and back in. macOS sometimes stops capturing new displays, and only that clears it. |
| The button says it can't find the menu | Open a project in Resolve, and set its language to English. |
| Windows of other apps vanish | They are on the GradeLink display. GradeLink brings them back by itself once it has Accessibility. |

For a bug report: menu bar > **Settings** > **Show Log**. The file is `~/Library/Logs/GradeLink.log`.

## Measured, two Macs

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
- No authentication or encryption. With two Macs the socket is pinned to `bridge0`, so whoever is on the cable can send a picture. On one Mac it stays on the loopback interface.
- One direction only: no mouse or keyboard back.
- Not a replacement for a calibrated reference monitor on a DeckLink or UltraStudio for final HDR delivery.

## License

MIT. The use of `CGVirtualDisplay` follows [DeskPad](https://github.com/Stengo/DeskPad) (MIT).
