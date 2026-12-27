<p align="center">
  <img src="assets/header.png" alt="Kiyo Studio for Mac, finally in focus: focus, exposure, white balance and zoom on a Mac, plus a real Mac camera driver (Kiyo Studio's Kiyo Pro camera, a macOS system extension, no kernel extension). By Mauricio Alonso Moya Tapia" width="100%">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-10.13%2B-7c5cfc?logo=apple&logoColor=white" alt="macOS 10.13 and later">
  <a href="#results-measured-2026-11-29"><img src="https://img.shields.io/badge/live%20checks%20on%20a%20Kiyo-10%20%2F%2010-2da44e" alt="10 of 10 live checks pass on a Razer Kiyo"></a>
  <a href="#kiyo-studio-mac-app-and-kiyo-pro-camera"><img src="https://img.shields.io/badge/Mac%20camera%20driver-Kiyo%20Pro%20%C2%B7%20no%20kext-2da44e" alt="A real Mac camera driver: the Kiyo Pro camera, a system extension, no kernel extension"></a>
  <a href="https://github.com/maumoya/Kiyo-Studio-MAC/actions/workflows/ci.yml"><img src="https://github.com/maumoya/Kiyo-Studio-MAC/actions/workflows/ci.yml/badge.svg" alt="CI build"></a>
  <img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license">
  <a href="https://opensource.org/license/mit"><img src="https://img.shields.io/badge/Open%20Source-OSI%20approved%20license-3DA639?logo=opensourceinitiative&logoColor=white" alt="Open Source: OSI-approved MIT license"></a>
  <img src="https://img.shields.io/badge/privacy-no%20tracking%20%C2%B7%20no%20data%20collected-7c5cfc" alt="Privacy: no tracking, no data collected">
  <a href="https://scorecard.dev/viewer/?uri=github.com/maumoya/Kiyo-Studio-MAC"><img src="https://api.scorecard.dev/projects/github.com/maumoya/Kiyo-Studio-MAC/badge" alt="OpenSSF Scorecard"></a>
</p>

<p align="center">
  <img src="docs/img/kiyo-studio-live.png" alt="Kiyo Studio live on a Mac: the owner on a Razer Kiyo Pro at 1920x1080, 30 FPS, with the crown mask, the peace gesture detected and the Kiyo Pro camera pill showing ON" width="100%">
  <br><sub>Real capture, not a mockup: Kiyo Pro at 1080p30, crown mask, peace gesture detected, camera pill ON.</sub>
</p>

<p align="center">
  <img src="docs/img/kiyo-studio-skin-metrics.png" alt="Kiyo Studio Analysis tab live: face box, Skin View set to Even, Skin Metrics showing look age 36, texture 10, fine lines 8, red spots 3" width="100%">
  <br><sub>Real capture: Analysis tab with Skin View (Even) and Skin Metrics, look age 36. A cosmetic estimate for fun, not a measurement or a diagnosis.</sub>
</p>

<p align="center">
  <img src="assets/demo.gif" width="720" alt="Demo: a Kiyo filming a computer screen looks blocky and soft on one side; after make install, kiyoctl straight seats the lens at focus 197, the 3x3 sharpness grid turns even, and a 120 s live-stream check matches 228 of 228 frames. Drawn animation (made by assets/make-demo.py, no real camera frames) using numbers from a real run.">
</p>

<p align="center">
  <a href="#results-measured-2026-11-29"><img src="assets/result-card.svg" alt="10 of 10 live checks pass on a Razer Kiyo; the focus move landed on target 3 of 3 times in 7.8 seconds; 15 camera controls; 1 real Mac camera driver, the Kiyo Pro camera, with no kernel extension (measured 2026-11-29)" width="760"></a>
</p>

# kiyoctl: Razer Kiyo driver and camera settings for Mac

**Versions available:** **Mac** (this repo) · [Windows](https://github.com/maumoya/Kiyo-Studio-WIN) (in development) · iOS (coming soon) · [Website](https://maumoya.github.io/Kiyo-Studio-MAC/) · [All features (Mac + Windows)](https://claude.ai/artifact/CbgLqDQTNU7mcRVJZ5XCSH)

The missing **Razer Kiyo Mac driver** software: camera controls for the **Razer Kiyo webcam** on macOS
(MacBook, iMac, Mac mini, Apple Silicon and Intel): focus, exposure, white balance, zoom and the rest.
Razer ships no Mac software for this camera (Razer Synapse does not support it on macOS), so on a Mac it
is stuck on auto everything. This fixes that, and it fixes the Kiyo's blurry, crooked focus.

- **A real Mac camera driver.** Kiyo Studio installs the **Kiyo Pro** camera: a macOS camera driver (a
  CoreMediaIO system extension that macOS asks you to allow; no kernel extension) that Zoom, Teams, Meet,
  FaceTime and OBS can pick.
- **kiyoctl**: one small C file, no dependencies, no admin rights, for the camera's own settings.
- Works **while another app is using the camera** (Zoom, OBS, Chrome, FaceTime).
- Works with most other USB (UVC) webcams too.
- Includes a focus move that copes with the Kiyo's focus motor (see [The Kiyo focus motor](#the-kiyo-focus-motor)).
- **Kiyo Studio** Mac app: the Kiyo Pro camera driver with on-device effects, and a watcher that puts your settings back when the camera is replugged. See [what it looks like](#what-kiyo-studio-looks-like).

Not affiliated with or endorsed by Razer Inc. It never touches the camera's firmware.

## FAQ: Razer Kiyo on Mac

**Does the Razer Kiyo need a driver on Mac?**
No driver is needed to *see* the picture: the Kiyo is a standard USB (UVC) webcam and macOS shows it in
FaceTime, Photo Booth, Zoom, Teams, OBS and Chrome. What macOS lacks is any way to *change its settings*.
kiyoctl is that missing piece and needs no install. For more, this project now ships a real Mac driver:
Kiyo Studio's **Kiyo Pro** camera, a macOS camera extension (a system extension, not a kernel extension)
that adds effects, a privacy kill switch and an app allow-list for every app that uses the camera.

**Is there Razer Synapse for Mac for the Kiyo?**
No. Razer Synapse does not offer Kiyo camera settings on macOS. kiyoctl and Kiyo Studio
give you the same controls: focus, exposure, gain, white balance, brightness, contrast, saturation,
sharpness, gamma, hue, backlight compensation, zoom and flicker (50/60 Hz).

**Why is my Razer Kiyo blurry on a Mac?**
Auto focus hunts, and the Kiyo's floating lens can sit crooked so one side is soft. Run
`kiyoctl straight` (seats the lens straight at focus 197 and checks a 3x3 sharpness grid) or
`kiyoctl autofocus` (finds the sharpest focus and locks it). See [Straight focus](#straight-focus-kiyo).

**How do I turn off auto focus or auto exposure on a Razer Kiyo on Mac?**
`kiyoctl focus 197` turns auto focus off and sets the focus. `kiyoctl set auto-exposure-mode 1` turns
auto exposure off. `kiyoctl save` keeps your settings, and the watcher puts them back after a replug.

**Razer Kiyo not detected or not working on MacBook?**
Run `kiyoctl list`. See [Troubleshooting](#troubleshooting) for ports, camera permission and the
locked-screen black picture.

**Does it work with the Kiyo Pro, Kiyo X or other webcams?**
It works with most USB (UVC) webcams. The Kiyo focus fixes are measured on the original Razer Kiyo
(USB id 1532:0e03); Kiyo Pro and Kiyo X are UVC cameras too but are not measured here yet.

**Can I use another webcam (ASUS, built-in, iPhone) with Kiyo Studio's effects?**
Yes. On the CAMERA tab, **Source** feeds the Kiyo Pro camera from any physical camera, and **Test** and
**Compare** measure each one (fps, drops, quality score) on this Mac. kiyoctl's settings work on most UVC webcams.

**Can it tell if someone in my video call is a deepfake?**
Kiyo Studio's CHECK tab gives a live AI to REAL scale for the other person's video, with the signs behind it
(skin pulse, blinks, blend seams, lighting). It runs on this Mac only and is a heuristic, never proof.

**Is there a Razer Kiyo driver for iPhone or iPad (iOS)?**
No app can change USB camera settings on iOS or iPadOS. The Kiyo works there with its automatic
settings only. See [What it cannot do](#what-it-cannot-do).

**Is it safe?**
Open source (MIT), one C file, no admin rights, no network, no data collected, never touches firmware.

## Install

You need the Xcode command line tools (`xcode-select --install`).

Read [TERMS.md](TERMS.md) first: it says what kiyoctl and Kiyo Studio do and do not do (no selling, no data
or prompt injection, no personal data transfer, no telemetry), that the author is not liable, and that Razer
and NVIDIA keep the rights to their names and look. Nothing installs until you accept them.

```sh
make                 # builds kiyoctl and kiyo-sharp (Apple silicon + Intel)
sudo make install    # shows TERMS.md and asks you to type OK, then copies both to /usr/local/bin (optional)
```

For a script, read TERMS.md once, then `sudo make install ACCEPT_TERMS=1`. Without OK or `ACCEPT_TERMS=1`
nothing is copied.

One line, also to update later (checks the release zip against its signed SLSA provenance with
`gh attestation verify` from [GitHub CLI](https://cli.github.com) (`brew install gh`, no login needed), then
builds and runs `make install`; it stops if gh is missing unless you set `ALLOW_UNVERIFIED=1`; releases up to
v0.4.0 are checked with [slsa-verifier](https://github.com/slsa-framework/slsa-verifier) instead; `--check`
only says whether an update is out):

```sh
curl -fsSL https://raw.githubusercontent.com/maumoya/Kiyo-Studio-MAC/main/scripts/install.sh | sh
```

### Installer (.pkg)

From the next release on, each [release](https://github.com/maumoya/Kiyo-Studio-MAC/releases) also has
`KiyoStudio-<version>.pkg`: double-click it, read and agree to the terms, and it puts `kiyoctl` and
`kiyo-sharp` (Apple silicon + Intel) in `/usr/local/bin`, plus `uninstall.sh`, the optional
`com.kiyoctl.watch.plist` login agent and TERMS.md in `/usr/local/share/kiyo-studio`. No compiler needed.
The Kiyo Studio app is a separate download, from 0.5.4 on: unzip `KiyoStudio-<version>.zip` and drag
`KiyoDriver.app` to Applications. It is signed with a Developer ID and notarized by Apple.

- **Unsigned, honestly**: the repo has no Developer ID Installer certificate yet, so macOS says the package
  is from an unidentified developer. Right-click the .pkg > **Open** > **Open** (macOS 15 and later: try to open
  it once, then System Settings > Privacy & Security > **Open Anyway**).
- **Check it first** (both files are on the release page):
  `shasum -a 256 -c KiyoStudio-<version>.pkg.SHA256SUMS` and
  `gh attestation verify KiyoStudio-<version>.pkg --bundle KiyoStudio-<version>.pkg.intoto.jsonl -R maumoya/Kiyo-Studio-MAC`.
- **Uninstall**: `sudo sh /usr/local/share/kiyo-studio/uninstall.sh` removes exactly the files the package
  receipt lists and forgets the receipt. To remove your settings too, run it with `--data` (no sudo) first.
- **Build it yourself**: `make pkg` writes `dist/KiyoStudio-<version>.pkg` (version from `version.h`).

### Uninstall everything

- **Kiyo Studio**: click **UNINSTALL ALL** (or run `KiyoDriver.app/Contents/MacOS/KiyoDriver uninstall`). It
  removes the Kiyo Pro camera (after it erases its own saved settings: kill switch, allow-list, effects), your
  profiles, backups and background pictures, the app's settings, caches and launch at login, kiyoctl's
  settings, per-app settings and guard log, then moves the app to the Trash.
- **kiyoctl**: `sudo make uninstall` removes the two programs; `make uninstall-data` (no sudo) removes
  `~/.kiyoctl`, `~/.kiyoctl.d` and `~/.kiyoctl-guard.log`.

What stays, honestly: macOS's own system log (unified log) keeps a few lines about the camera install and
removal and clears them by itself; no app can delete them. The camera is fully gone after the next restart.
Empty the Trash to finish.

## Use

```sh
kiyoctl list                       # cameras that are plugged in
kiyoctl show                       # every control: value, range, default
kiyoctl set brightness 140
kiyoctl get zoom-abs
kiyoctl focus 196                  # manual focus, the reliable way
kiyoctl straight                   # seat the Kiyo lens straight (kick to 232, set 197, check, retry)
kiyoctl straight --check           # only say whether the lens sits straight
kiyoctl focus auto                 # hand focus back to the camera
kiyoctl autofocus                  # find the sharpest focus and lock it
kiyoctl preset screen              # steady picture for filming a monitor
kiyoctl preset default             # factory values
kiyoctl save                       # write the current settings to ~/.kiyoctl
kiyoctl load                       # put them back
kiyoctl watch                      # stay running; reload ~/.kiyoctl whenever the camera is plugged in
kiyoctl guard --notify             # stay running; log and announce every camera use and the app behind it
kiyoctl privacy on                 # kill switch: apps get a black "Camera off" picture, real camera closed
kiyoctl allow add us.zoom.xos      # allow-list: only listed apps get the Kiyo Pro camera (allow off = all)
kiyoctl info                       # model, USB speed, firmware, zoom range in degrees, pan/tilt support
kiyoctl models                     # the Razer models kiyoctl knows
kiyoctl fov wide                   # wide, medium or narrow field of view (clamped to the camera)
kiyoctl pantilt center             # or: kiyoctl pantilt <pan> <tilt>
kiyoctl zoom-preset 2 save         # store the current zoom and pan/tilt as preset 2; recall with: zoom-preset 2
kiyoctl razer mirror on            # Kiyo Pro Ultra settings; refuses on other models, never touches firmware
kiyoctl razer fov narrow           # Kiyo Pro lens: fov wide|medium|narrow (103/90/80 degrees), hdr on|off,
kiyoctl razer hdr on               #   hdr-mode dark|bright, af responsive|passive (unmeasured, see below)
kiyoctl razer save-to-camera --yes # keep them across a replug (camera settings memory, not firmware)
kiyoctl -d 046d:085c show          # pick another camera by vendor:product
```

`kiyoctl show --json` prints the same data for scripts.

### Keep settings after a replug or restart

The camera forgets everything when it loses power. Save once, then let the watcher reload it. The watcher
applies your settings when it starts (so also at login, with the camera already plugged in) and again every
time the camera is plugged in:

```sh
kiyoctl save
cp extras/com.kiyoctl.watch.plist ~/Library/LaunchAgents/
launchctl load ~/Library/LaunchAgents/com.kiyoctl.watch.plist
```

## Guard: who used your camera

`kiyoctl guard` watches **every** camera on the Mac (not only the Kiyo), through the same CoreMediaIO
list every app sees, and writes each event to `~/.kiyoctl-guard.log`:

```text
2026-11-30T02:43:48-0500  app-on         app=com.apple.PhotoBooth
2026-11-30T02:43:49-0500  camera-on      camera=Razer Kiyo; uid=0x13300015320e03; apps=com.apple.PhotoBooth
2026-11-30T02:43:57-0500  camera-off     camera=Razer Kiyo; uid=0x13300015320e03; apps=com.apple.PhotoBooth
```

- `camera-on` / `camera-off`: a camera started or stopped sending pictures to any app.
- `app-on` / `app-off`: an app joined or left the list behind the green camera light in the menu bar.
- `camera-added` / `camera-removed`: a camera (real or virtual) was plugged in, installed or taken away.
- `--notify` also shows a macOS notification for each one.

The log is **hash-chained**: every line holds the SHA-256 of the line before it. `kiyoctl guard verify`
recomputes the chain and names the first line that was changed, added or removed. `kiyoctl guard log 20`
prints the last 20 events.

Honest limits:
- macOS has no public call that says which app opened a camera. Guard reads the line the menu-bar camera
  light (ControlCenter) writes to the system log. If a macOS update stops writing it, apps show as `?` and
  the camera events keep working.
- Someone who can edit your files can also rebuild the whole chain. `verify` prints the last hash: keep it
  somewhere else (a note, a message to yourself) to catch that, and to catch a cut-off end.
- Guard records names and times only. It never opens a camera and never sees a picture.

To start it at login, copy `extras/com.kiyoctl.watch.plist`, change the label and the arguments to
`guard`, and load it the same way as the watcher above.

### Kill switch

`kiyoctl privacy on` (or **Camera off** in the Kiyo Studio menu, or **Control-Option-Command-K** anywhere)
turns the Kiyo Pro camera off without quitting your call: apps keep a camera, but it shows a black
"Camera off" picture, and the real camera is closed, so its light goes out. `kiyoctl privacy off` brings
the picture back; `toggle` and `status` do what they say. The setting survives a restart. Each switch is
a `privacy-on` / `privacy-off` line in the guard log, with what triggered it (`via=cli`, `menu`, `hotkey`).

Honest limits: the switch covers apps that use the **Kiyo Pro** camera. An app that opens the plain
"Razer Kiyo" directly bypasses it; `kiyoctl guard` warns when that happens (see below). kiyoctl also sends
the standard USB privacy-shutter command to every camera; the Kiyo ignores it, some other webcams obey it.

### Allow-list, bypass warning, setting watch

`kiyoctl allow add us.zoom.xos` lets only the apps you list use the Kiyo Pro camera; `allow list` shows the
list and the last app turned away, `allow remove <id>` drops one, `allow off` lets every app in again. Apps
are named by code-signing ID (`codesign -dv /Applications/zoom.us.app` prints it as `Identifier=`); an ID
also covers its helpers (`com.google.Chrome` covers `com.google.Chrome.helper`). Kiyo Studio is always
allowed. While `kiyoctl guard` runs, it also:

- logs `app-blocked` and alerts when the allow-list turns an app away,
- logs `bypass` and alerts when the real Razer Kiyo runs while the Kiyo Pro is idle or the kill switch is
  on (an app went around both), and `bypass-end` when it stops,
- logs `setting-changed` (`brightness 128->200`) when a camera setting changes behind your back,
- loads `~/.kiyoctl.d/<app>` (a file made with `kiyoctl save`), if there is one, when that app starts using
  the camera, and logs `profile-loaded`.

`kiyoctl guard selftest` checks the installed Kiyo Studio and its camera: a valid signature, one signer on
both, and no network entitlement on either. Kiyo Studio runs the same check at launch and shows **Signed ✓**
in its menu (or what failed); a camera that fails its own check keeps sending the plain picture but runs no
effects.

Honest limits: a turned-away app gets no camera at all (one picture goes to every app, so there is no black
picture for just one of them). The bypass warning cannot fire while apps use both cameras at once. The
setting watch cannot tell who made a change, and auto-driven settings (focus, exposure, white balance on
auto) are skipped. Any program running as you can change the allow-list or the kill switch, and a
program that signs itself can claim a listed app's ID; the guard logs every change (`allow-list-changed`,
`kill-switch-changed`). macOS Camera permission stays the real gate.
The signature check catches damaged and casually re-signed copies; someone who rebuilds the app can also
remove the check, so it is not copy protection.

### Check an official build

From 0.5.4 on, each release has the notarized app, `KiyoStudio-<version>.zip` (earlier ones ship the `kiyoctl` CLI
only). It comes with `SHA256SUMS` (the hash of the zip and of every file in the app),
signed by this repo's release workflow with SLSA provenance (Sigstore, GitHub's attest action; check it with
`gh attestation verify SHA256SUMS --bundle KiyoStudio-<tag>.intoto.jsonl -R maumoya/Kiyo-Studio-MAC`). After installing, run:

    kiyoctl verify SHA256SUMS            # checks /Applications/KiyoDriver.app
    kiyoctl verify SHA256SUMS path/to/KiyoDriver.app

It prints `CHANGED` or `MISSING` for each file that differs and logs the result in the guard log. Those release
builds are signed with a Developer ID, notarized by Apple, stripped of debug symbols and built with the
hardened runtime, so macOS itself refuses a modified copy. Release builds also turn away a debugger that
tries to attach (a speed bump, not a lock).

## Kiyo Studio (Mac app and "Kiyo Pro" camera)

Kiyo Studio installs a real Mac camera driver: the **Kiyo Pro** camera, a CoreMediaIO camera extension (a
system extension that macOS asks you to allow in System Settings; no kernel extension) that any app (Zoom,
Teams, Meet, FaceTime, OBS) can pick. Every effect runs on the Mac; camera frames never leave it.

### What Kiyo Studio looks like

Real screenshots of Kiyo Studio 0.5.0 (camera build 21) on a Mac. The controls are the app as it is; the picture area shows a
drawn demo picture (marked DEMO PICTURE, not a camera frame and not a real person), because camera frames
never leave the Mac and never go into this repository.

| Camera > Source: any camera feeds Kiyo Pro | Camera > Test: live numbers, nothing saved |
|---|---|
| <img src="assets/studio-camera.png" alt="Kiyo Studio CAMERA tab, Source sub-tab: pick the physical camera (Razer Kiyo or an ASUS USB2.0 webcam) that feeds the Kiyo Pro camera; Kiyo Pro never lists itself" width="100%"> | <img src="assets/studio-test.png" alt="Kiyo Studio CAMERA tab, Test sub-tab on a Razer Kiyo: 30 fps, 0 frame drops, 1920x1080, 2.07 MP, 16:9, pixel format, raw and JPEG bitrate, unique colours, average RGB, lightness, luminosity, brightness, hue, saturation, noise and a score of 91 of 100 with its formula" width="100%"> |
| **Style: masks, frames, gestures, analysis** | **Check: is the face in a call real?** |
| <img src="assets/studio-style.png" alt="Kiyo Studio STYLE tab: detection switch, sub-tabs Masks, Frames, Gestures and Analysis; pets (dog, cat, bunny, shades, crown) and characters (wizard, strongman, tech suit, fox, mechanic, bug hero)" width="100%"> | <img src="assets/studio-check.png" alt="Kiyo Studio CHECK tab: call check heuristic note, call window picker with SHOW ALL WINDOWS and CHECK WINDOW, and Select a camera with Razer Kiyo or Kiyo Pro and RUN ANALYSIS" width="100%"> |

The app has six main tabs (CAMERA, EFFECTS, STYLE, COACH, CHECK, APP); each one has sub-tabs you move through
with the left and right arrows.

Build it with Xcode: `cd driver && python3 genproj.py && ./build.sh`, then open `KiyoDriver.app` and click **INSTALL**.
The first launch and every install show the terms ([TERMS.md](TERMS.md)); nothing installs until you click
**OK, accept and install**. **UNINSTALL ALL** removes everything (see [Uninstall everything](#uninstall-everything)).
Signing needs your own Apple team ID (set it in your environment; it is never stored in this repo).

- **Camera** (sub-tabs Source, Capabilities, Test, Compare, Device): every Kiyo control (focus, exposure, white
  balance, zoom), a **Zoom presets** menu (presets 1 to 5), profiles, straight lens. The preview shows the
  resolution and warns when the Kiyo runs on USB 2; with two Kiyos, **CONTROL THIS ONE** picks which one the
  sliders drive. Device shows firmware, USB, driver and every camera.
  - **Source**: feed the Kiyo Pro camera from any physical camera (a USB webcam such as the Razer Kiyo or an
    ASUS webcam, the built-in camera, Continuity Camera). If that camera is unplugged, Kiyo Pro falls back to
    the Razer Kiyo and switches back when it returns. Kiyo Pro never lists itself.
  - **Test**: live fps, frame drops, resolution, pixel format, bitrate, colour, noise and a quality score with
    its formula shown. Frames are measured in memory and never saved.
  - **Compare**: tests every camera for 5 seconds and shows them side by side (`KiyoDriver --compare out.json`
    does the same without a window; `--kiyo-pro` tests the Kiyo Pro camera as a call app sees it).
  - Cameras that send only damaged MJPEG get a raw YUY2 retry (an ASUS USB2.0 webcam went from 0 to 7.5 fps).
- **Effects** (sub-tabs Razer Kiyo, Presets, Screen): blur or replace the background. Use your own picture (a file or a picture link), or pick one from
  the free [Zoom](https://www.zoom.com/en/products/virtual-meetings/features/virtual-background-library/) and
  [Microsoft Teams](https://adoption.microsoft.com/en-us/microsoft-teams/custom-backgrounds-gallery/)
  background pages. Studio light, neon, sharpen, follow me (auto framing). Quality: Fast send (720p) or Best (1080p).
- **Style** (sub-tabs Masks, Frames, Gestures, Analysis, with a Detection switch on top): six original characters (wizard, caped strongman, tech suit,
  speedy fox, mechanic, bug hero) that follow your mouth, eyes and brows; dog, cat and bunny skins, shades and
  crown; frames drawn over the picture; hand gestures (heart, thumbs up, peace, rock on, and wave, clap and
  hands-up confetti) and a crying pout; **Nudge** shakes the Kiyo Pro picture with a short buzz; try-on (skin
  tone, haircut and hair colour, clothes) and a cosmetic skin view with skin metrics (texture, fine lines, red
  spots, look age). Not a medical check.
- **Check**: pick a call window (Zoom, Meet, Teams, FaceTime, a browser) and read a live AI to REAL scale for
  how likely the other person's video is generated or face-swapped, with one bar per sign (skin pulse, blinks,
  landmark jitter, blend seams, noise mismatch, lighting). Apple frameworks only, no outside model; frames stay
  in memory on this Mac. A heuristic, never proof. `extras/check-bench` runs the same analyzer from the command line.
- **Switches** over the picture: mirror, eye contact, follow me, Screen Coach, and the **Camera off** kill switch
  (also Control-Option-Command-K).
- **Coach**: Screen Coach. Point the Kiyo at a screen you cannot capture (a BIOS or firmware update, a boot
  menu). It reads each step out loud and points at the key to press. It never runs an update or presses a key.
- **App**: launch at login, the last 3 backups with **RESTORE** (older ones on click), a camera scan that shows only what your camera can do, and a **Use in calls** card
  (pick Kiyo Pro in a call app; TEST IN BROWSER opens a webcam test page).
- **Updates**: Kiyo Studio checks GitHub once a day and shows a banner (GET IT / LATER); turn it off on the APP
  tab with "Check for updates daily". A newer app swaps in its camera by itself; macOS starts a swapped camera
  only after a restart, so the app says "Restart to finish the update" and offers a **RESTART MAC** button.

### What is new in Kiyo Studio

| Version | What you get |
|---|---|
| 0.5.4 | **The full Mac app to download**: `KiyoStudio-0.5.4.zip` holds the Kiyo Studio app with its camera, signed with a Developer ID and notarized by Apple, so no Xcode is needed. Mac apps in a release: 0 → 1 |
| 0.5.4 | **One camera button, and no clipped header**: the top shows **INSTALL CAMERA** only while the Kiyo Pro camera is not installed, and **REMOVE CAMERA** only while it is. The window now stops at 960 pt wide (it could shrink to 782 pt and clip the header). Camera buttons shown: 2 → 1; minimum width: 782 → 960 pt. Removing the camera now says it was removed, not installed |
| 0.5.4 | **Clear header buttons, same as Windows**: INSTALL → **INSTALL CAMERA**, REMOVE → **REMOVE CAMERA** (they add and remove the virtual camera; the app stays), and **CHECK FOR UPDATES** now sits at the top too. Header buttons: 4 → 5. When the window is narrow, CHECK FOR UPDATES steps out first (still on the APP tab), then the camera labels shorten, so nothing covers the camera and GAMER chips at the 960 pt minimum width. Picture: [header-camera-buttons](docs/img/header-camera-buttons.png) |
| 0.5.3 | **The release now carries the pkg**: `KiyoStudio-0.5.3.pkg`, its SHA256SUMS and signed provenance are published in the same step as the source zip (v0.5.2 shipped without the pkg because releases here cannot be changed after publishing). Assets in a release: 2 → 5. App code changed: 0 lines |
| 0.5.2 | **macOS installer**: each release gets `KiyoStudio-<version>.pkg` (kiyoctl + kiyo-sharp, terms shown before install, `uninstall.sh` included) with its own SHA256SUMS and signed provenance; installers in a release 0 → 1, 137 KB, CI installs it, checks the files and version, and uninstalls it on every pull request. Unsigned for now: right-click > Open. One version source: `version.h` (copies 2 → 1, CI fails on drift) |
| 0.5.2 | **Same chips as Windows**: every chip and chip button (KIYO PRO CAMERA, GAMER, LIVE, the source chip, the pin button and pins, MIRROR, FOLLOW ME, BLUR and the other effect chips) now has the Windows cut corners in place of round ends, drawn by one shared shape (`ChamferedRect`, 5 pt cut, 1 pt line, neon on / red off). Rounded chips: 10 → 0. Before: [topbar-before](docs/img/topbar-before.jpg), after: [topbar-after](docs/img/topbar-after.jpg) |
| Web page | **Real pictures, same score card**: the "What the app does" section on the Mac and Windows pages now shows the same two real, unedited screenshots (effects and controls on Windows; skin view on a Mac) in place of drawn demo and blurred shots (demo or blurred pictures: Mac page 3 → 0, Windows page 2 → 0). The score cards use the same three rows on both pages and say which suite they count: Mac suite (`make test`) 10 checks, Windows suite (`test.ps1`) 9 checks. Measured numbers changed: 0. Page only: app code changed: 0 lines |
| Web page | **Website refresh**: HD logo and an **All features** link in the top menu, a green *Want your own driver? Reach out* line, the same sections on the Mac and Windows pages (in real life, app, kiyoctl, FAQ), a plain versions line (Mac · Windows · iOS coming soon) and a small easter egg for Razer. Page only: app code changed: 0 lines |
| 0.5.2 | **GAMER**: chip in the header, APP tab card, ⌃⌥G or `kiyoctl gamer on` / `off`; while a game is in front your other background apps run at low priority and go back when it ends (sweep 975 → 9 ms, rescan 11 → 0.24 ms, 0 cost while off; security tools, VISION and Kiyo never lowered) |
| Plan | **GAMER setting (plan)**: one switch that lowers your other background apps while a game runs and restores them when it ends; never touches system or security apps (VISION Guardian, XProtect) or Kiyo itself; budget under 0.3% of one core and 2 MB; ships only if a measured run gains 3% or more FPS. See [GAMER-PLAN](docs/GAMER-PLAN.md). The full Gamer and Dev profiles belong to the FrostPRO 6000 cooler driver |
| 0.5.2 | Same look on Mac and Windows: tab dividers (0 → 5) so all six tab names read clearly; COACH has START / REPEAT buttons like Windows (buttons with the coach off: 0 → 2) |
| 0.5.1 | Autofocus ignores glare: `kiyo-sharp` leaves out blown-out spots (lamps, windows, ring-light reflections), so the focus peak follows you, not the glare; bright thin text (a BIOS screen) still counts, only big blobs are glare (live BIOS sweep: peak 220 blurry → 200 sharp; drawn scene: peak moved from glare stop 6 to subject stop 2, subject 49.8x the glare stop; `make test-sharp`) |
| 0.5.1 | CHECK bench (`extras/check-bench/app.sh`) quits only the app copy it launched, by PID; your open Kiyo Studio keeps running |
| 0.5.1 | CHECK bench copy skips the camera auto-upgrade and update check, so it never updates your installed Kiyo Pro camera |
| 0.5.0 build 21 | six main tabs with sub-tabs; STYLE frames, Nudge, wave, clap and confetti gestures, skin metrics; zoom presets menu, backups with RESTORE, USB 2 warning, Kiyo picker; `kiyoctl info`, `models`, `fov`, `pantilt`, `zoom-preset`, `razer` (35 of 35 [options](docs/PARITY-kiyo-control.md) matched) |
| 0.5.0 | **CHECK** tab: a live AI to REAL scale for the other person's video in a call |
| 0.4.1 | **CAMERA** tab: any camera as the source, a live camera test and a 5 s compare of every camera |
| 0.4.0 | **STYLE** tab (characters, try-on, skin view), camera scan, Use in calls, Fast or Best quality |
| 0.4 Guard | kill switch, app allow-list, bypass warning, tamper-evident camera log, signed releases with `kiyoctl verify`, terms before install, **UNINSTALL ALL** |
| next | pin any feature: right-click any switch or background > Pin to screen (5 → 22 pinnable features); one pin row with a hover guide replaces the quick-switch row (4 → 3 rows over the picture) |
| next | menu bar clicks: click = mini preview, double-click = Studio, right-click = your pinned favorites (a pinned switch flips in 2 clicks: right-click, then the item; was about 4: open Studio, pick the tab, find the switch), Option-click = full menu; BLUR quick switch; APP tab **Installed parts** card with UPDATE, REMOVE and UNINSTALL ALL per item |
| next | daily update check with an off switch; one-line `scripts/install.sh`; the camera pill shows the real Kiyo Pro camera state (ON, STARTING, NEEDS APPROVAL, RESTART NEEDED, NOT INSTALLED) and refreshes every 5 s |

Full details: [CHANGELOG.md](CHANGELOG.md).

## The Kiyo focus motor

Measured on a Kiyo (USB `1532:0e03`), and the reason this tool exists:

1. **The motor keeps no absolute position.** The number you set is a drive level, not a place.
   The same number gives a different picture depending on where the lens came from.
2. **There is a cliff just below the sharp point.** Two steps under the sharpest value the picture
   goes soft, and stepping back up does **not** bring it back. Neither does jumping to the top of the range.
3. **Auto focus can leave it stuck soft** for the same reason, at every manual value afterwards.

What does work, every time: drive the lens to the bottom of its range (home), then to the top, then
walk **down** to the value you want. `kiyoctl focus N`, `kiyoctl load` and `kiyoctl autofocus` all do
this. It takes about eight seconds; that is the motor, not the program.

If your Kiyo's picture is soft at every focus value, run `kiyoctl autofocus`, or `kiyoctl focus N` with a
value near the top third of the range, and it will come back.

## Straight focus (Kiyo)

Between focus values of about 178 and 195, the Kiyo lens is half lifted and can tilt, so one side of
the picture goes soft. From 196 up, it floats straight. Below 178, it rests on its stop: even, but soft.

`kiyoctl straight` kicks the focus to 232, sets 197, and measures sharpness in a 3×3 grid over the
picture. If the grid is even (the softest zone is at least 0.45 of the sharpest), the lens is straight
and 197 goes into `~/.kiyoctl`. If not, it tries again, up to 6 times. Where the lens lands is partly
random, so a second run a minute later can succeed after a first one fails.

```sh
kiyoctl straight                                  # seat and check, up to 6 tries
kiyoctl straight --check                          # report only: exit 0 straight, 1 crooked, 3 unknown
kiyoctl straight --roi 0.20,0.17,0.79,0.78        # judge only that part of the picture (fractions)
kiyoctl straight --hold 120                       # then watch for 120 s without touching the lens
```

The grid needs edges to judge, so aim the camera at something detailed, such as a screen full of
text. Zones that are dark or flat are left out; if too many are, the answer is `unknown`, not
`crooked`. `kiyoctl focus 178` to `195` is refused on the Kiyo unless you add `--force`.

## Autofocus that locks

`kiyoctl autofocus` sweeps the focus range from far to near in a coarse pass, then a fine pass around
the best stop, then lands by coming down one step at a time and stays on the first stop within 10% of
the fine peak (after a miss, 95% of the best landing seen), and locks it (auto focus off). With nothing to focus on (screen off, lens covered) it
stops with an error instead of locking a soft picture. The camera then stops hunting, which is what you want for a fixed subject such as a
desk, a document or a screen.

It needs a sharpness number at each stop. By default it runs `kiyo-sharp`, which grabs a few frames and
measures edge strength in the middle of the picture. Frames stay in memory; nothing is saved or sent.
macOS will ask once whether your terminal may use the camera.

If the camera is busy in an app that will not share it, or you want to judge sharpness your own way,
pass any command that prints one number (bigger = sharper):

```sh
kiyoctl autofocus --score "python3 my_sharpness.py"
```

## Filming a screen (Screen Focus Memory)

<p align="center"><img src="docs/img/kiyo-screen-focus.jpg" alt="Razer Kiyo photo of a laptop screen, sharp after kiyoctl preset screen" width="100%"><br><sub>Real capture: a Razer Kiyo filming a laptop screen right after <code>kiyoctl preset screen</code> (saved focus 198, back in 3 s). Desktop labels pixelated for privacy.</sub></p>

Auto exposure turns bright text on a screen into a glow. `kiyoctl preset screen` switches to a short
manual exposure and turns auto focus off, so the picture stops pumping when the screen content changes.
Then run `kiyoctl autofocus` once and `kiyoctl preset screen save`: from then on `kiyoctl preset screen`
puts that exact sharp focus back (`kiyoctl preset screen fresh` starts over).
In Kiyo Studio the same two steps are buttons: EFFECTS → PRESETS → Screen Focus Memory (SAVE / LOAD SCREEN FOCUS). If colors drift, fix the white balance too:
`kiyoctl set auto-white-balance-temp 0` and `kiyoctl set white-balance-temp 4600`.
Turn the ring light off (it is a physical dial on the camera; software cannot switch it) to avoid a glare ring.

## Troubleshooting

| Problem | Fix |
|---|---|
| `no camera found` | `kiyoctl list`. Try another port or cable; pick a camera with `-d vid:pid`. |
| Picture soft at every focus value | `kiyoctl autofocus`, or `kiyoctl focus N`. See the focus motor notes above. |
| One side or the background is blurred | Turn off **Portrait** in the macOS Video menu (green camera icon in the menu bar). That is macOS, not the camera. |
| A value will not change | Its auto mode is on. Turn that off first: `kiyoctl set auto-exposure-mode 1`, `kiyoctl set auto-white-balance-temp 0`. `kiyoctl focus N` turns auto focus off for you. |
| Settings gone after replug | Use `kiyoctl save` and the watcher (above). |
| `kiyo-sharp: no camera access` | System Settings > Privacy & Security > Camera, allow your terminal. |
| Black picture, or the app says the camera cannot start | The Mac is locked. macOS stops every camera while the screen is locked; unlock and reopen the camera. `kiyoctl` controls still work meanwhile. |
| Flicker under room lights | `kiyoctl set power-line-frequency 1` (50 Hz) or `2` (60 Hz). |

## What it cannot do

- **iPhone and iPad:** not possible. iOS and iPadOS give apps no way to send control requests to a USB
  camera, so no app can do this there. An iPad shows the Kiyo with its automatic settings only.
- **The ring light:** brightness is the physical dial on the camera. There is no USB control for it.
- **Firmware:** this tool never reads or writes firmware.

## How it works

A USB webcam follows the USB Video Class (UVC) standard: the camera's "video control" interface takes
small get/set requests for each control. `kiyoctl` finds that interface with IOKit and sends the requests
directly. It does not open or claim the camera, which is why it works beside any video app. It asks the
camera which controls it has and what their ranges are, so nothing is hard-coded per model.

### Razer extension unit (Kiyo Pro and Kiyo Pro Ultra)

Field of view, HDR and autofocus mode on the Kiyo Pro (`1532:0e05`), and the Kiyo Pro Ultra's picture
settings, are not standard UVC controls. They sit in a Razer extension unit (GUID
`23e49ed0-1178-4f31-ae52-d2fb8a8d3b48`): `kiyoctl` finds its unit id in the USB descriptor and writes an
8-byte command to selector 1, the same way as every other control, so it works while Zoom or OBS hold the
camera. `kiyoctl razer --bytes [--pro] <setting> <value>` prints the exact bytes and sends nothing.

The byte values follow the protocol documented by
[soyersoyer/cameractrls](https://github.com/soyersoyer/cameractrls) (Linux, LGPL-3.0) and
[CremboC/kiyoctl](https://github.com/CremboC/kiyoctl) (macOS, MIT), both from USB captures of Razer Synapse 3.
`kiyoctl`'s code is its own (C, IOKit); no code was copied from either project.

| Kiyo Pro setting | Command | Status |
|---|---|---|
| Field of view 103 / 90 / 80 degrees | `kiyoctl razer fov wide\|medium\|narrow` (also `kiyoctl fov ...`) | **unmeasured**: bytes checked in CI, not yet run on a Kiyo Pro |
| HDR on / off, HDR mode dark / bright | `kiyoctl razer hdr on\|off`, `hdr-mode dark\|bright` | **unmeasured** |
| Autofocus mode responsive / passive | `kiyoctl razer af responsive\|passive` | **unmeasured** |
| Save to camera memory | `kiyoctl razer save-to-camera --yes` | **unmeasured** |

The camera cannot report these values back, so `kiyoctl` shows what it sent, not a reading. A Kiyo Pro
owner's `kiyoctl razer fov narrow` result is welcome in an issue.

### Tested

| Camera | USB id | Result |
|---|---|---|
| Razer Kiyo | `1532:0e03` | every control, focus move, autofocus, save / load, watcher |
| ASUS USB2.0 Webcam | `1bcf:2885` | list, show, set, save / load (it has no focus motor) |

Tested on macOS 27, Apple silicon. Everything is built for both Apple silicon and Intel, but it has not
been run on an Intel Mac or on an older macOS yet. Reports from other macOS versions and cameras are welcome.

| Part | Runs on | Note |
|---|---|---|
| `kiyoctl` | macOS 10.13 and later | all the controls |
| `kiyo-sharp` | macOS 10.15 and later | only `kiyoctl autofocus` needs it; building it needs the macOS 14 SDK (Xcode 15) or newer |

```sh
make test    # live test on a plugged-in camera; saves your settings first and puts them back
```

## Results (measured 2026-11-29)

One Razer Kiyo (`1532:0e03`) and one ASUS USB2.0 Webcam (`1bcf:2885`) on macOS 27, Apple silicon,
`kiyoctl` 0.1.1 (the straight-focus row: 0.2.0). Small sample: one unit of each camera, one Mac.

| What | Result | How it was measured |
|---|---|---|
| Live checks on the Kiyo | 10 of 10 pass | `make test` with the camera plugged in |
| Focus move lands on the target | 3 of 3, 7.8 s each | `kiyoctl focus 190` three times (0.1.1; 0.2.0 needs `--force` there, it is in the tilt zone), then `kiyoctl get focus-abs` |
| Lens straight after `kiyoctl straight` | try 1 of 6, then even for 120 s: 228 of 228 frames, softest zone 32, sharpest 62 | `kiyoctl straight 197 --roi 0.20,0.17,0.79,0.78 --hold 120`, filming a screen of text |
| Camera controls you can read and set | 15 on the Kiyo, 12 on the ASUS | `kiyoctl show --json` |
| Drivers, kernel extensions or admin rights kiyoctl needs to run | 0 | it links only IOKit and CoreFoundation, which ship with macOS (the optional Kiyo Pro camera driver is Kiyo Studio's) |

Not measured yet: an Intel Mac, macOS older than 27, and other Kiyo units. The sharpness gain from
`kiyoctl autofocus` depends on the scene, so no number is claimed for it here.

## Other tools worth knowing

- [uvc-util](https://github.com/jtfrey/uvc-util) - a general UVC command-line tool for macOS.
- [CameraController](https://github.com/Itaybre/CameraController) - a menu-bar app for UVC cameras.

Both are good general tools. `kiyoctl` adds the Kiyo focus-motor handling, an autofocus that locks, a
screen preset and a replug watcher.

## Security

Found a problem? Report it privately: see [SECURITY.md](SECURITY.md). Changes are listed in
[CHANGELOG.md](CHANGELOG.md); how to help is in [CONTRIBUTING.md](CONTRIBUTING.md).

## About the author

Hi, I'm **Mauricio Alonso Moya Tapia** ([@maumoya](https://github.com/maumoya)). I built kiyoctl because
my Razer Kiyo was stuck soft on a Mac, Razer ships no Mac software for it, and nothing I found handled
its focus motor. If you have the same camera and the same problem, this is for you.

More of my work: [skill-forger-e2e](https://github.com/maumoya/skill-forger-e2e), which takes an agent
skill from "works on my machine" to a secured, installable repo, and
[adhd-status](https://github.com/maumoya/adhd-status), an ADHD-friendly status board skill for Claude Code.

Say hi or follow my work on [LinkedIn](https://www.linkedin.com/in/mba-mmoyat/).

## License

MIT. Copyright (c) 2026 Mauricio Alonso Moya Tapia. See [LICENSE](LICENSE).
LOOK AGE uses weights fitted on FairFace (CC BY 4.0, Kärkkäinen and Joo, WACV 2021); see
[extras/age-bench](extras/age-bench/README.md).
"Razer" and "Kiyo" are trademarks of Razer Inc., used here only to say which camera this works with.
