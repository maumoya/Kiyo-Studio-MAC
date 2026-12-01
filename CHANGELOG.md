# Changelog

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

## 0.4.0
- APP tab: "Use in calls" card. Pick the Kiyo Pro camera in any call app or website to send the edited picture; TEST IN BROWSER opens webcamtests.com.
- STYLE tab (FUN and LOOKS merged): six original characters (wizard, caped strongman, tech suit, speedy fox, mechanic, bug hero) that follow your mouth, eyes and brows.
- Try-on: skin tone, haircut and hair colour, clothes (kept on you by the person mask).
- Cosmetic skin view: texture and evenness. Not a medical check; see a dermatologist about spots that change.
- Camera scan (APP tab): shows only what your camera can do; ring light, gyro and stabilization are not controllable over USB.
- Quality: Fast send (720p capture) or Best (1080p).
- Picture badges now stay inside the video.

- `kiyoctl guard`: watches every camera on the Mac (real and virtual) through CoreMediaIO and logs each
  camera-on, camera-off, camera plugged in or removed, and which app uses it (from the menu-bar camera
  light's app list). `--notify` adds a macOS notification.
- Tamper-evident guard log at `~/.kiyoctl-guard.log`: each line carries the SHA-256 of the one before.
  `kiyoctl guard verify` names the first changed, added or removed line; `kiyoctl guard log [n]` prints it.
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
