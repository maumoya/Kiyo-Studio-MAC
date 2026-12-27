# Changelog

## 0.5.4

- Release 0.5.4: app and `kiyoctl --version` 0.5.3 build 31 → 0.5.4 build 32; the first release that carries the full Mac app, `KiyoStudio-0.5.4.zip`, signed with a Developer ID and notarized by Apple (Mac apps in a release: 0 → 1). `driver/release.sh` now exports with manual signing and a Developer ID provisioning profile (`KIYO_PROFILE`, default "Kiyo Studio Developer ID"), because the camera's system-extension entitlement needs one and automatic signing needs an Apple account in Xcode.
- Release workflows: releases here are immutable, so the tag now makes a draft with the source zip and the pkg; the owner adds the notarized app zip, and `app-release.yml` writes SHA256SUMS, signs both and publishes the draft as its last step.
- Removing the camera now says it was removed (or that a restart finishes the removal), not "Kiyo Pro camera installed". The yellow header note reads RESTART TO FINISH, as it now covers a removal too.
- Header: only one camera button shows, from what macOS says about the extension (`extSystem`): REMOVE CAMERA when it is installed, INSTALL CAMERA when it is not (camera buttons shown: 2 → 1). The state is asked again when an install or removal finishes. Window: the 960 pt minimum width now holds (the SwiftUI hosting view had replaced `NSWindow.minSize` with the content's own minimum; 782 → 960 pt).
- Header: INSTALL → INSTALL CAMERA and REMOVE → REMOVE CAMERA (they install and remove the virtual camera, not the app), and a CHECK FOR UPDATES button at the top (same check as the APP tab), matching Kiyo-Studio-WIN#29. Narrow window: CHECK FOR UPDATES leaves the header first, then the camera buttons shorten back to INSTALL / REMOVE; checked by rendering the header at 960, 1180 and 1400 pt with GAMER off and active.

## 0.5.3

- Release 0.5.3: app and `kiyoctl --version` 0.5.2 build 30 → 0.5.3 build 31; the release now carries the pkg. Releases here are immutable, so the v0.5.2 run published the zip first and the `gh release upload` of the pkg failed (HTTP 422). `.github/workflows/release.yml` is now one macOS job that builds the zip and `KiyoStudio-<version>.pkg`, signs both, and publishes them with `KiyoStudio-<version>.pkg.SHA256SUMS` and both `.intoto.jsonl` in one `gh release create` (the Kiyo-Studio-WIN pattern). Assets in a release: 2 → 5; pkg in the release: 0 → 1; release jobs 2 → 1. App code changed: 0 lines.

## 0.5.2

- Release 0.5.2: app and `kiyoctl --version` 0.5.1 build 29 → 0.5.2 build 30, first release with the macOS installer `KiyoStudio-0.5.2.pkg` (installers in a release 0 → 1, #61) and the Windows chamfered chips on every Mac chip (rounded chips 10 → 0, #60).
- macOS installer: `make pkg` / `installer/build-pkg.sh` builds `dist/KiyoStudio-<version>.pkg` (pkgbuild + productbuild, TERMS.md as the license page, kiyoctl + kiyo-sharp universal to `/usr/local/bin`, `uninstall.sh` + login agent plist + TERMS.md to `/usr/local/share/kiyo-studio`). The release workflow builds it on a macOS runner and attaches it with `KiyoStudio-<version>.pkg.SHA256SUMS` and its own attestation (`.pkg.intoto.jsonl`). Installers in a release: 0 → 1; size 139,928 bytes (local build); build time 1 s. Unsigned (no Developer ID Installer secret in the repo). `installer/uninstall.sh` removes the files the receipt lists, stops a `com.kiyoctl.watch` agent, forgets the receipt; `--data` removes settings. CI (`installer` job): build, `sudo installer -target /`, check files, version and both architectures, uninstall, check everything is gone; install time and size go to the job summary. One version source: `version.h` (`KIYO_VERSION`, `KIYO_BUILD`); `kiyoctl.c` and `driver/genproj.py` read it (copies 2 → 1, generated Xcode project unchanged byte for byte); `scripts/check-version.sh` fails CI on drift and the release on a tag that does not match.
- Chips look like Windows: one shared SwiftUI shape, `ChamferedRect` (the Windows `angular()` polygon: cut top-left and bottom-right corners, 5 pt cut, 1 pt line), and one modifier, `chamferChip`, now draw every chip: KIYO PRO CAMERA and GAMER status chips, LIVE, the source chip, the pin button and pin chips, the effect chips, the chip picker and outline buttons. ON chips: neon line on dark green; OFF: red line on dark red (Windows C_NEON / C_DANGER). Rounded chips (`Capsule` / `RoundedRectangle` on chips): 10 → 0. Panels, thumbnails, the progress bar and the rename field stay rounded (not chips). Screenshots: `docs/img/topbar-before.jpg`, `docs/img/topbar-after.jpg`. Tests: `quick-test.sh mac --full` 4/4 pass.
- Web page (`docs/index.html`): "What the app does" shows the same two real screenshots on the Mac and Windows pages (`studio-win-fx.jpg`, `kiyo-studio-skin-metrics.jpg`); drawn or blurred pictures 3 → 0 on the Mac page, 2 → 0 on the Windows page; the old page copies left `docs/img` (the README copies in `assets/` stay). Score card rows are the same on both pages (focus move, 15 camera controls, 0 drivers or admin rights kiyoctl needs) with a note: Mac suite (`make test`) 10 checks, Windows suite (`test.ps1`) 9 checks. Measured numbers changed: 0. App code changed: 0 lines.
- Web page (`docs/index.html`): HD logo and an All features link in the top menu, a green "Want your own driver? Reach out" line, Mac and Windows pages now have the same sections (in real life, app, kiyoctl, FAQ; sections each page was missing: 2 → 0), one versions line format on both, search keywords and a Razer easter egg (Konami code). App code changed: 0 lines.
- GAMER: while a game is in front, other background apps of yours run at Darwin background priority (`PRIO_DARWIN_BG`); they go back to normal when the game quits, on GAMER off, on app quit, on power off and after a crash (journal `~/.kiyo-gamer-journal`, replayed at launch and by `kiyoctl watch`). Turn it on or off with the header chip (`GAMER: OFF / ON / ACTIVE · N apps lowered`, hover lists them), the APP tab Gamer card (Auto-detect, My games, Never lower for, Keep at full speed), ⌃⌥G, a pin (`sw:GAMER`) or `kiyoctl gamer on|off|status|stats|restore`. Never lowered: system, security tools (LuLu, Little Snitch, Objective-See, Malwarebytes), VISION (Guardian), Kiyo, the game and the app in front. Measured on this Mac: one sweep 975 ms → 9.0 ms (one `sysctl` process list plus a per-process decision cache, in place of a code-signing check per process), rescans 11 ms → 0.24 ms, 207 apps lowered and 207 restored; cost with GAMER off or no game: 0 (no polling, front-app events only). No renice fallback: raising nice back needs root, so a reniced app could not be restored. Tests: `make test-gamer` (33 checks, also in CI).
- Plan: GAMER setting (`docs/GAMER-PLAN.md`), plan only, no app code. Covers how a running game is detected, what gets lowered (`PRIO_DARWIN_BG`, as `taskpolicy -b`), the never list (system, security, Kiyo), safety (easy off, restore on exit, crash journal), the overhead budget (off: 0; game running: < 0.3% of one core, < 2 MB) and the keep-or-cut rule (ship only at +3% FPS or better). App code changed: 0 lines.

- Same look as Kiyo Studio for Windows: the six main tabs now have a thin divider between them and tighter letter spacing (tracking 1.3 → 0.6, 10.5 pt), so neighbouring names no longer run together ("CAMERA EFFECTS"); dividers 0 → 5. COACH gets the Windows START / REPEAT buttons, always in view above the BIOS / MAC / WINDOWS / INSTALLER picker (START turns into STOP while coaching; REPEAT says the current step again). Coach buttons with the coach off: 0 → 2; the old SAY IT AGAIN button (shown only while on) is now REPEAT.
- Pin any feature: right-click any switch (Mirror, Follow me, Eye contact, Detection, Skin metrics, the 8 gestures, Coach, Talk) or background tile > Pin to screen. Pinnable features: 5 switches → 17 switches + 5 backgrounds (plus tabs and areas, as before). The fixed quick-switch row and the pinned row are now one row that starts with a pin badge; hover it for how to pin, turn on, turn off and unpin. Rows over the picture: 4 → 3. Existing installs keep their pins; the old quick switches are added once as default pins (up to 10).
- Menu bar click model: click opens the mini preview (as before), double-click opens Kiyo Studio, right-click (or Control-click) shows only your pinned favorites with a check mark for switches that are on, Option-click shows the full menu. With no pins the menu says how to pin (right-click a switch in Studio > Pin to screen). Pinned switches (MIRROR, EYE CONTACT, FOLLOW ME, BLUR, SCREEN COACH) now flip from the menu and from the pin chips; tab and sub-tab pins open Studio there. Clicks to flip a pinned switch: about 4 (open Studio, tab, switch) → 2 (right-click, item).
- Kiyo Studio: BLUR quick switch; APP tab **Installed parts** card: Kiyo Pro camera (UPDATE / REMOVE), app version (UPDATE = check now), launch at login (REMOVE), everything (UNINSTALL ALL).

## 0.5.1

- Release 0.5.1: `kiyoctl --version` 0.4.0 → 0.5.1 (it lagged the app), app 0.5.0 build 28 → 0.5.1 build 29.

- Kiyo Studio: EFFECTS → PRESETS has a Screen Focus Memory row (SAVE / LOAD SCREEN FOCUS, running `kiyoctl preset screen save` / `kiyoctl preset screen`); UNINSTALL ALL now also removes `~/.kiyoctl-screen`.
- README: "Screen Focus Memory" section name and a real Kiyo photo of a laptop screen taken right after `kiyoctl preset screen` (desktop labels pixelated).
- `kiyoctl preset screen save` keeps the sharp screen settings (exposure and the focus autofocus found) in `~/.kiyoctl-screen`; `kiyoctl preset screen` then loads them instead of starting from a guess (`fresh` ignores them). Live: sharpness 152 before, 9.5 after a reset to defaults, 148 to 152 after `preset screen` (focus 198 back in 3 s, no 42 s autofocus).
- `kiyoctl autofocus` lands reliably: it comes down one motor step at a time from 2 fine steps above the peak and stays on the first stop within 10% of the fine-pass peak; after a miss it aims for 95% of the best score a landing actually reached (the fine pass can read high: 1758 against landings of 1583, which failed all 3 tries; with this fix the relock landed at 99% of the peak in 42 s). Before, it made a homed jump to the best number and checked it against the coarse peak, which could be a one-off spike (1245 against a repeatable 706), so it failed after 3 tries (61 s, exit 1). Live on a filmed screen: every run with the screen lit landed, 3 of 3 at a 90% bar (93–98% of the peak) and 3 of 3 at the 95% bar (95–132%: the screen changed during one fine pass), and the score held for 15 s after; 35–44 s per run (was 61 s, failing); settle per stop 800 → 500 ms. With nothing to focus on (best stop under 4x the softest: 2.6x measured on a dark screen) it now stops with an error in 18 s instead of locking a soft picture.
- Autofocus on bright text (a BIOS or terminal screen): only big blown-out blobs count as glare now, a square of side 2r+1 (r = width/160, 12 at 1080p) that is 90% blown, plus a 2 px rim. Thin white text also reaches luma 235, and masking every blown pixel threw away the text edges, the real focus signal. Live 1080p sweep of a BIOS screen (focus 120–255): before, the peak sat at 220 (93.4, blurry); after, at 200 (405.8, the sharp stop by eye, 3.1x the old pick). `make test-sharp` adds a bright-text scene that fails the old mask (peak at the screen grain, stop 6) and passes the new one (text, stop 2); the lamp-glare scene still passes. Cost: 0.4 → 2.6 ms per 1080p frame.
- `kiyoctl preset screen`: manual exposure 1.5 ms (was 0.3 ms, which gave a black frame on a Razer Kiyo: mean luma 3, focus score 0.4). Filming a BIOS screen, blown pixels drop from 11.8% (auto exposure) to 2.0% and the text no longer glows.
- `kiyo-sharp` prints the median of its 6 frames (was the max, so one odd frame won and `kiyoctl autofocus` could not land: best seen 651.4, landings 117–261). Live on a BIOS screen: 5 reads at one stop 129.2–133.6 (±2%); autofocus now lands at 196 (326.1, peak 276.0) and `test.sh` passes.
- APP tab: new SHOW ICON IN MENU BAR switch, under LAUNCH AT LOGIN. It adds or removes the menu bar icon at once and is remembered (`ShowMenuBarIcon`, on by default). With the icon off, the Dock icon or opening the app again shows the window. Live test on a fresh build: menu bar items with the icon on 1, off 0, on again 1 (relaunch reads the saved choice). Menu bar toggle 0 → 1.
- Release signing: both release workflows now sign with GitHub's attest action (pinned by commit SHA, as in Kiyo Studio for Windows) instead of the slsa-github-generator workflow, which only works when referenced by tag. OpenSSF Scorecard Pinned-Dependencies: 7 (3 of 5 third-party actions pinned) → expected 10 (all pinned). The `.intoto.jsonl` file is now a Sigstore bundle; `scripts/install.sh` checks it with `gh attestation verify` (no GitHub login needed; tested signed out on the Windows v0.4.1 release: pass, tampered zip and wrong repository: fail) and keeps slsa-verifier for releases up to v0.4.0.
- Autofocus ignores glare (parity with Kiyo Studio for Windows): `kiyo-sharp` and `kiyo-sharp --grid` leave out points within 2 px of a blown-out pixel (luma 235 or more), whose rim does not follow focus; a grid zone that is mostly glare reads 0; when glare covers over 3/4 of the picture every point counts, as before. The scores moved to `sharp.h` (plain C). New `make test-sharp` (runs in CI) sweeps a drawn scene: before, the peak sat on the glare (stop 6, 1749.8 vs 203.2 at the subject); after, on the subject (stop 2, 121.1 vs 2.4 at the glare, 49.8x).
- Fuzzing: the camera-id, --roi and profile-line parsers moved to parse.h (no behaviour change) and are fuzzed with ClusterFuzzLite and AddressSanitizer on every pull request (2 min) and on main (10 min). Local run: 200,008 inputs, 0 crashes (ASan+UBSan).
- CHECK bench: new `extras/check-bench/app.sh` runs the in-app bench in a fresh app copy and quits only that copy, by its PID (was: an ad-hoc launcher quit every running Kiyo Studio, the owner's live app included). Test: bench pid 23176 quit, the live app (pid 9336, same app path) kept running.
- CHECK bench: a bench copy no longer runs the camera auto-upgrade or the daily update check, so it cannot update the installed Kiyo Pro camera under the owner (was: a newer bench build updated build 26 to 28 and showed Terms).
- Kiyo Studio camera pill: no longer says NOT INSTALLED while the Kiyo Pro camera extension is active. When the in-app camera lookup misses, it asks macOS for the extension's real state every 5 s and shows STARTING, RESTART NEEDED, NEEDS APPROVAL or NOT INSTALLED (CHECKING… at launch). Live check on build 28: CHECKING… → ON.
- CHECK: the ASUS USB2.0 webcam now reads (0 → 7.3 fps): a camera that sends no frame in 2.5 s is reopened in its raw (YUY2) format, as on TEST. The 720p preset falls back to High where a camera lacks it.
- CHECK: one missed face frame no longer blanks the score (only a gap over 2 s does). The bench also writes frames with a face, mean brightness, frame size and device format.
- CAMERA › CAMERAS: TEST and COMPARE now sit under the camera list on one screen (sub-tabs 4 → 2: CAMERAS, CAPABILITIES).
- CHECK bench: a missing camera or one sending no frames now writes an error at once (was: hung, or 0 fps with no error).
- Kiyo Pro (1532:0e05) lens settings through the Razer extension unit: `kiyoctl razer fov wide|medium|narrow` (103/90/80 degrees; `kiyoctl fov` uses the lens on a Kiyo Pro), `hdr on|off`, `hdr-mode dark|bright`, `af responsive|passive`, `save-to-camera --yes`. Works while other apps film. `--bytes --pro` prints the commands without a camera. Kiyo Studio: KIYO PRO LENS card on CAMERA > CAMERAS. Unmeasured on a Kiyo Pro yet.
- Camera build 26: hand pose (gestures) runs at full rate only while a hand was seen in the last 1.5 s; otherwise a scan 4 times a second. Bench, 1080p at 30 fps with face landmarks: hand runs 14.4/s -> 3.7/s, CPU 7.25% -> 5.8% of one core.
- LOOK AGE (STYLE skin metrics): new estimate from Apple Vision's image feature print of a level face crop plus a small linear read-out fitted on FairFace (CC BY 4.0). Held-out error: 13.7 → 7.5 years MAE (10,801 faces). OS frameworks only, no model file; frames stay in memory. Bench: `extras/age-bench`.
- Kiyo Studio checks GitHub once a day for a newer release and shows a banner (GET IT / LATER). Off switch on the APP tab: "Check for updates daily".
- `scripts/install.sh`: one-line install or update of kiyoctl. It checks the zip's SHA-256 against the release's signed SLSA provenance before it builds; `--check` only reports.
- docs/PARITY-kiyo-control.md: option-by-option gap table against f0ns/kiyo-control.
- `kiyoctl info`: model, USB speed, firmware, zoom range in degrees, pan/tilt and Razer-control support, USB 3 tip. `kiyoctl models` lists the known Razer models.
- `kiyoctl pantilt <pan> <tilt>|center`, `kiyoctl fov wide|medium|narrow` (with degrees, clamped to the camera) and `kiyoctl zoom-preset <1-5> [save]|list`. `save`/`load` now keep pan/tilt and the zoom presets.
- `kiyoctl razer <setting> <value>`: Kiyo Pro Ultra settings (mirror, 2D/3D noise reduction, metering, EV, ISO, shutter, face focus, tracking, lens correction, `save-to-camera --yes`). It refuses on other models; `--bytes` prints the command without a camera. Never touches firmware.
- Kiyo Studio: "Zoom presets" menu (recall presets 1–5), Backups list on the APP tab with RESTORE, preview shows resolution and warns on USB 2, and CONTROL THIS ONE picks which Kiyo the sliders drive.
- Backups: keep the newest 20 by date (was 100 by name).

## 0.5.0
- CHECK tab: pick a call window (Zoom, Meet, Teams, FaceTime, a browser) and read a live score, with reasons,
  for how likely the other person's video is generated or face-swapped. Signals: skin pulse (rPPG, 0.7–3 Hz on
  forehead and cheeks), blink rate, landmark jitter, blend seams at the face edge, noise and DCT mismatch between
  face and background, lighting direction face versus scene. Apple frameworks only (ScreenCaptureKit, Vision,
  Accelerate); no outside model.
- A heuristic, never proof: call apps compress and filter video. Frames stay in memory on this Mac; nothing is
  saved or uploaded. Needs Screen Recording permission for the call window.
- Test on a camera: the same check on a plain Razer Kiyo or the Kiyo Pro with a STYLE character on.
- `extras/check-bench`: command-line bench of the same analyzer (score, CPU %, fps).
- Build 20: CHECK shows an AI ↔ REAL scale (needle) and one diverging bar per sign: left (red) leans AI or
  edited, right (green) leans real; longer bars count more. A suspicion scale, not a probability.
- Build 20: pulse read in 1.6 s overlapping windows (steadier on webcams); "no readable pulse" now counts as
  neutral instead of suspicious. Razer Kiyo real face: score 25.3 → 23.6 (lower = more real).

## 0.4.1
- CAMERA tab > Source: pick any physical camera (USB such as the Razer Kiyo or an ASUS webcam, built-in, Continuity Camera) to feed Kiyo Pro and all its effects. Kiyo Pro itself is never listed, so it cannot film itself. The pick is saved in the profile; if that camera is unplugged, Kiyo Pro falls back to the Razer Kiyo and switches back when it returns.
- CAMERA tab > Test: live fps, frame drops, resolution, megapixels, aspect ratio, pixel format, raw and JPEG bitrate, PNG and JPEG frame size, unique colours, average RGB, lightness, luminosity, brightness, hue, saturation, noise and a quality score with its formula shown. Frames are measured in memory and never saved.
- CAMERA tab > Compare: tests every camera for 5 s and shows the results side by side. `KiyoDriver --compare out.json` does the same without a window; add `--kiyo-pro` to test the Kiyo Pro camera itself as a client sees it.
- Cameras that send only damaged MJPEG (seen on an ASUS USB2.0 webcam: every 720p frame dropped by macOS) now get a raw YUY2 retry, in the Test panel and as a Kiyo Pro source: ASUS 0 fps -> 7.5 fps at 640x480, 0 drops (build 19).

## 0.4.0
- APP tab: "Use in calls" card. Pick the Kiyo Pro camera in any call app or website to send the edited picture; TEST IN BROWSER opens webcamtests.com.
- STYLE tab (FUN and LOOKS merged): six original characters (wizard, caped strongman, tech suit, speedy fox, mechanic, bug hero) that follow your mouth, eyes and brows.
- Try-on: skin tone, haircut and hair colour, clothes (kept on you by the person mask).
- Cosmetic skin view: texture and evenness. Not a medical check; see a dermatologist about spots that change.
- Camera scan (APP tab): shows only what your camera can do; ring light, gyro and stabilization are not controllable over USB.
- Quality: Fast send (720p capture) or Best (1080p).
- Picture badges now stay inside the video.

- Docs say it plainly: this is a real Mac camera driver now (Kiyo Studio's Kiyo Pro camera, a CoreMediaIO
  system extension, no kernel extension). The header, badges, result card, FAQ and SECURITY no longer say
  "no driver"; kiyoctl itself still needs no install. The README shows real Kiyo Studio screenshots.
- Terms and clean uninstall: `TERMS.md` says what the software does and does not do (no selling, no data or
  prompt injection, no personal data transfer, no telemetry), the no-liability terms, and Razer's and
  NVIDIA's rights. Kiyo Studio shows them at first launch and before every install, and `make install` asks
  you to type OK (or `ACCEPT_TERMS=1`); nothing installs until you accept. **UNINSTALL ALL** (or
  `KiyoDriver uninstall`) removes the camera, its saved settings and every file Kiyo Studio and kiyoctl wrote,
  then trashes the app; `make uninstall-data` removes kiyoctl's settings and guard log.
- `kiyoctl guard`: watches every camera on the Mac (real and virtual) through CoreMediaIO and logs each
  camera-on, camera-off, camera plugged in or removed, and which app uses it (from the menu-bar camera
  light's app list). `--notify` adds a macOS notification.
- Tamper-evident guard log at `~/.kiyoctl-guard.log`: each line carries the SHA-256 of the one before.
  `kiyoctl guard verify` names the first changed, added or removed line; `kiyoctl guard log [n]` prints it.
- Kill switch: `kiyoctl privacy on|off|toggle|status`, the "Camera off" item in the Kiyo Studio menu and
  the global hotkey Control-Option-Command-K. When on, the Kiyo Pro camera sends apps a black "Camera off"
  picture and closes the real camera (its light goes off); the choice survives a restart. Every switch is
  written to the guard log with what triggered it.
- Allow-list: `kiyoctl allow add|remove|list|off`. When set, only the listed apps (by code-signing ID;
  "com.google.Chrome" also covers its helpers) get the Kiyo Pro camera, and Kiyo Studio is always allowed.
  An app that is turned away gets no camera, and the guard logs `app-blocked` and raises an alert. List
  changes are logged as `allow-list` (from kiyoctl) and `allow-list-changed` (from anywhere).
- Bypass warning: `kiyoctl guard` warns (`bypass`) when the real Razer Kiyo runs while the Kiyo Pro is not
  in use or the kill switch is on, so an app that skips the Kiyo Pro is no longer silent.
- Setting watch: `kiyoctl guard` logs `setting-changed` when a camera setting changes behind your back
  (settings driven by an auto mode are skipped).
- Per-app profiles: with `kiyoctl guard` running, `~/.kiyoctl.d/<app>` (a `kiyoctl save` file) is loaded
  when that app starts using the camera (`profile-loaded`).
- Signature self-check: Kiyo Studio and the Kiyo Pro camera check their own code signature at run time
  (strict, Apple-issued chain, same Team ID on both; the Team ID is read from the signature, never stored
  in the source). The menu shows "Signed ✓"; a camera that fails sends the plain picture with no effects.
  `kiyoctl guard selftest [app]` runs the same checks on the installed app and logs the result.
- No network for frames: CI fails if any target gains a network entitlement or the camera code uses a
  networking API (`check-no-network.sh`).
- Hardened release: `driver/release.sh` builds a Developer ID signed, notarized and stapled Kiyo Studio
  with the hardened runtime, debug symbols stripped (dSYM kept privately) and a light anti-debug
  (`PT_DENY_ATTACH`, release builds only), and writes `SHA256SUMS`. The "App release" workflow re-hashes
  the uploaded zip and signs the list with SLSA provenance. `kiyoctl verify SHA256SUMS [app]` checks an
  installed app against it.
- The 0.4 roadmap (Guard security, anti-cloning, market gaps) is in `docs/ROADMAP-0.4.md`.

## 0.3.1

- Install status line shows the camera version and build.

## 0.3.0

- Kiyo Studio: a "Kiyo Pro" virtual camera (macOS camera extension) with on-device effects: background blur or replace (your own file or picture link, or one click on a picture from the free Zoom and Microsoft Teams galleries shown in the app, with a credit line), studio light, neon, follow me.
- Camera choice: pick which camera Kiyo Studio films from.
- Version panel: shows the app and camera build, and what is new.
- Eye contact: a gentle gaze warp moves your eyes toward the lens, on the Mac.
- Switches over the picture: mirror, eye contact, follow me, Screen Coach.
- Fun: redrawn dog, cat and bunny skins (original art: fur, rim light, glossy nose), shades, crown, hand gestures.
- Tears: fewer false alarms. An open mouth never counts as a pout; a pout needs the mouth corners down and the mouth narrower than your usual face, held for about half a second.
- Screen Coach tab: films a BIOS or update screen, reads each step out loud and points at the key. Never runs the update or presses keys.
- Live status chips (FPS, faces, gesture) now update every second.
- Active effect chips on the picture: click one to open its settings, click its X to turn it off.
- Upgrade: a newer app swaps in its camera; the app says "restart needed" and offers RESTART MAC, because macOS starts a swapped camera only at boot.
- Removed the KiyoBar menu-bar app. Kiyo Studio (the Mac app with the Kiyo Pro virtual camera) replaces it; `kiyoctl` stays for the command line.

## 0.2.0

- `kiyoctl straight`: seats the Kiyo lens straight. It kicks the focus to 232, sets 197, checks that a 3×3 sharpness grid of the picture is even, and tries up to 6 times. `--check` only reports (`lens straight`, `crooked` or `unknown`), `--hold s` watches without touching the lens, `--roi l,t,r,b` limits the grid to part of the picture. A straight result is saved to `~/.kiyoctl`.
- Tilt-zone guard: on the Kiyo, focus 178–195 half-lifts the lens and tilts it, so one side goes soft. `kiyoctl focus` refuses those values unless you add `--force`; `kiyoctl set focus-abs` warns.
- `save` and `load` swap a tilt-zone focus for 197, and `load` re-seats the Kiyo lens with a kick.
- `kiyo-sharp --grid [s] [--roi l,t,r,b]` streams the 3×3 grid. Zones with no edges (a dark, flat or covered picture) are left out, so they never count as a crooked lens.
- KiyoBar: a "Lens straight / crooked" label and a "Straighten lens" button. The app now bundles `kiyo-sharp` and asks for camera access (frames stay in memory on the Mac).

## 0.1.1

- The watcher applies saved settings when it starts, not only on replug.
- Safer inputs: out-of-range and unknown values are refused before anything is sent to the camera.
- Auto exposure falls back to a mode the camera supports.
- README: table of tested cameras.

## 0.1.0

- First version: `list`, `show`, `get`, `set`, `focus`, `autofocus`, `preset`, `save`, `load`, `watch`.
- `kiyo-sharp`, the sharpness meter `autofocus` uses.
- `KiyoBar.app`, optional menu-bar sliders.
