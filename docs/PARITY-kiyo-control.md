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
| 2 | Pan / tilt | ❌ | 🔨 | PR B: `kiyoctl pan/tilt` |
| 3 | 5 zoom presets per profile | ❌ | 🔨 | PR B: `kiyoctl preset 1-5` |
| 4 | Presets in the menu bar | ❌ | 🔨 | PR C |
| 5 | FOV presets Wide / Medium / Narrow with degrees | ❌ | 🔨 | PR B: `kiyoctl fov` |
| 6 | Auto focus on/off, manual focus | ✅ | ✅ | `auto-focus`, `focus-abs` |
| 7 | AF mode Standard / Face (Pro Ultra) | ❌ | 🔨 | PR B (XU, 0E08 only) |
| 8 | Auto exposure, exposure time | ✅ | ✅ | `auto-exposure-mode`, `exposure-time-abs` |
| 9 | Gain | ✅ | ✅ | `gain` |
| 10 | ISO 100–6400 (Pro Ultra) | ❌ | 🔨 | PR B (XU) |
| 11 | Shutter 1/2000–1/10 s (Pro Ultra) | ❌ | 🔨 | PR B (XU) |
| 12 | Metering average / center / face (Pro Ultra) | ❌ | 🔨 | PR B (XU) |
| 13 | Exposure compensation −3…+3 EV (Pro Ultra) | ❌ | 🔨 | PR B (XU) |
| 14 | White balance auto / temperature | ✅ | ✅ | `auto-white-balance-temp`, `white-balance-temp` |
| 15 | Brightness, contrast, saturation, sharpness | ✅ | ✅ | PU controls |
| 16 | Anti-flicker 50/60 Hz | ✅ | ✅ | `power-line-frequency` |
| 17 | Backlight compensation / HDR | ✅ | ✅ | `backlight-compensation` |
| 18 | Face tracking responsive / smooth (Pro Ultra) | ❌ | 🔨 | PR B (XU) |
| 19 | Lighting: stylized (Pro Ultra) | ❌ | 🔨 | PR B (XU) |
| 20 | Mirror in camera (Pro Ultra) | ❌ (app mirror only) | 🔨 | PR B (XU) |
| 21 | 2D / 3D noise reduction (Pro Ultra) | ❌ | 🔨 | PR B (XU) |
| 22 | Lens distortion correction (Pro Ultra) | ❌ | 🔨 | PR B (XU, after stream restart) |
| 23 | SAVE settings into camera memory (Pro Ultra) | ❌ | 🔨 | PR B (XU) |
| 24 | Profiles: save / revert / reset | ✅ | ✅ | `save`, `load`, `reset`, CAMERA tab |
| 25 | Backups: last 20, restore one | ❌ (folder only) | 🔨 | PR D |
| 26 | Re-apply on plug-in | ✅ | ✅ | `kiyoctl watch`, app re-apply |
| 27 | Re-apply after Mac wakes | ❌ | 🔨 | PR D |
| 28 | Menu bar app | ✅ | ✅ | Kiyo Studio menu |
| 29 | Launch at login | ✅ | ✅ | APP tab (SMAppService) |
| 30 | Preview with resolution + fps readout, USB 3 hint | ❌ | 🔨 | PR D |
| 31 | Firmware version readout | ✅ | ✅ | APP tab "FW" |
| 32 | Device info (model, USB speed, firmware) | ❌ | 🔨 | PR B: `kiyoctl info` |
| 33 | Model table, per-model feature gating | ❌ | 🔨 | PR B |
| 34 | Pick between two Kiyos | ✅ (CLI `-d`) | 🔨 app | PR D |
| 35 | Daily update check, off switch, banner | ❌ (manual button) | ✅ | PR A: `driver/Host/Updates.swift` |
| 36 | One-line install / update | ❌ | ✅ | PR A: `scripts/install.sh` |
| 37 | Donate button | — | ➖ | Not a camera option; out of scope |

Count: we had **14 of 36** options before this work (row 37 dropped).
