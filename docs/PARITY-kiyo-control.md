# Parity with kiyo-control

kiyo-control (f0ns/kiyo-control, MIT) is another macOS control app for Razer Kiyo cameras.
This page lists every option a user can reach in it and shows whether kiyoctl / Kiyo Studio has it.
No code was copied (clean room). Only facts are reused: USB IDs, UVC selectors and the Razer
extension-unit (XU) command bytes, which are hardware facts.

Status: ✅ we have it · 🔨 in progress (PR named) · ➖ dropped (reason given).

## Fact sources

| Fact | Source |
|---|---|
| UVC Camera Terminal / Processing Unit selectors (zoom 0x0B, pan/tilt 0x0D = two signed int32) | USB Video Class 1.5 spec, section 4.2.2.1 |
| Razer USB vendor 0x1532; product IDs 0E03 Kiyo, 0E05 Kiyo Pro, 0E08 Kiyo Pro Ultra, 0E0A Kiyo V2 Pro, 0E0C Kiyo V2 X | `system_profiler SPUSBDataType` on real devices; f0ns README device table |
| XU unit 6, GUID 23e49ed0-1178-4f31-ae52-d2fb8a8d3b48, command selector 1, reply selector 2, 8-byte commands | soyersoyer/cameractrls issue #19 (Kiyo Pro Ultra capture); f0ns README |
| XU command bytes (mirror, 2D/3D noise reduction, metering, EV, ISO, shutter, AF mode, tracking, lens correction, save to camera) | cameractrls issue #19; f0ns README protocol notes |
| FOV: Wide = zoom 100, Medium = 140, Narrow = 200; full width 2·atan(2·tan 22°) | f0ns README (presets); geometry ours |
| Which models answer XU commands (Pro Ultra only) | f0ns README model table |

The plugged-in test camera is an original Kiyo (0E03). XU commands cannot be live-tested on it; they
are gated to 0E08 and a 0E03 run proves the gate refuses them.

## Options

| # | Option (kiyo-control) | Us before | Us after | Where |
|---|---|---|---|---|
| 1 | Zoom slider | ✅ | ✅ | `kiyoctl set zoom-abs`, CAMERA tab |
| 2 | Pan / tilt | ❌ | ✅ | `kiyoctl pantilt <pan> <tilt>` / `center`, saved by `save` |
| 3 | 5 zoom presets per profile | ❌ | ✅ | `kiyoctl zoom-preset 1-5 [save]`, kept in the profile |
| 4 | Presets in the menu bar | ❌ | ✅ | Kiyo Studio menu → Zoom presets (PR C) |
| 5 | FOV presets Wide / Medium / Narrow with degrees | ❌ | ✅ | `kiyoctl fov wide\|medium\|narrow` (clamps to the model's zoom range) |
| 6 | Auto focus on/off, manual focus | ✅ | ✅ | `auto-focus`, `focus-abs` |
| 7 | AF mode Standard / Face (Pro Ultra) | ❌ | ✅ | `kiyoctl razer face-focus` (0E08 only)¹ |
| 8 | Auto exposure, exposure time | ✅ | ✅ | `auto-exposure-mode`, `exposure-time-abs` |
| 9 | Gain | ✅ | ✅ | `gain` |
| 10 | ISO 100–6400 (Pro Ultra) | ❌ | ✅ | `kiyoctl razer iso` (0E08 only)¹ |
| 11 | Shutter 1/2000–1/10 s (Pro Ultra) | ❌ | ✅ | `kiyoctl razer shutter` (0E08 only)¹ |
| 12 | Metering average / center / face (Pro Ultra) | ❌ | ✅ | `kiyoctl razer metering` (0E08 only)¹ |
| 13 | Exposure compensation −3…+3 EV (Pro Ultra) | ❌ | ✅ | `kiyoctl razer ev` (0E08 only)¹ |
| 14 | White balance auto / temperature | ✅ | ✅ | `auto-white-balance-temp`, `white-balance-temp` |
| 15 | Brightness, contrast, saturation, sharpness | ✅ | ✅ | PU controls |
| 16 | Anti-flicker 50/60 Hz | ✅ | ✅ | `power-line-frequency` |
| 17 | Backlight compensation / HDR | ✅ | ✅ | `backlight-compensation` |
| 18 | Face tracking responsive / smooth (Pro Ultra) | ❌ | ✅ | `kiyoctl razer tracking` (0E08 only)¹ |
| 19 | Lighting: stylized (Pro Ultra) | — | ➖ | Dropped: no source confirms the byte layout, and sending guessed bytes to a camera is unsafe. Re-open if a capture shows them |
| 20 | Mirror in camera (Pro Ultra) | ❌ (app mirror only) | ✅ | `kiyoctl razer mirror` (0E08 only)¹ |
| 21 | 2D / 3D noise reduction (Pro Ultra) | ❌ | ✅ | `kiyoctl razer denoise-2d` / `denoise-3d` (0E08 only)¹ |
| 22 | Lens distortion correction (Pro Ultra) | ❌ | ✅ | `kiyoctl razer lens-correction` (0E08 only, after stream restart)¹ |
| 23 | SAVE settings into camera memory (Pro Ultra) | ❌ | ✅ | `kiyoctl razer save-to-camera --yes` (0E08 only)¹ |
| 24 | Profiles: save / revert / reset | ✅ | ✅ | `save`, `load`, `reset`, CAMERA tab |
| 25 | Backups: last 20, restore one | ❌ (folder only) | ✅ | APP tab → Backups, RESTORE (keeps newest 20) (PR C) |
| 26 | Re-apply on plug-in | ✅ | ✅ | `kiyoctl watch`, app re-apply |
| 27 | Re-apply after Mac wakes | ✅ | ✅ | App re-applies on wake (already there) |
| 28 | Menu bar app | ✅ | ✅ | Kiyo Studio menu |
| 29 | Launch at login | ✅ | ✅ | APP tab (SMAppService) |
| 30 | Preview with resolution + fps readout, USB 3 hint | ❌ (fps only) | ✅ | Preview shows W×H, fps and a USB 2 warning (PR C) |
| 31 | Firmware version readout | ✅ | ✅ | APP tab "FW" |
| 32 | Device info (model, USB speed, firmware) | ❌ | ✅ | `kiyoctl info` (also zoom range in degrees, USB 3 tip) |
| 33 | Model table, per-model feature gating | ❌ | ✅ | `kiyoctl models`; `razer` refuses on non-0E08 cameras |
| 34 | Pick between two Kiyos | ✅ (CLI `-d`) | ✅ | CAMERA tab → CONTROL THIS ONE (PR C) |
| 35 | Daily update check, off switch, banner | ❌ (manual button) | ✅ | PR A: `driver/Host/Updates.swift` |
| 36 | One-line install / update | ❌ | ✅ | PR A: `scripts/install.sh` |
| 37 | Donate button | — | ➖ | Not a camera option; out of scope |

Count: we had **15 of 35** options before this work (rows 19 and 37 dropped); **30 of 35** after PR A and PR B; **35 of 35** after PR C.

¹ Pro Ultra extension-unit command. The bytes are checked offline with `kiyoctl razer --bytes …`
(no camera needed); there is no Pro Ultra here to test them live. On the 0E03 the command refuses.
