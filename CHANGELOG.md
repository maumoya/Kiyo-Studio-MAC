# Changelog

## 0.3.0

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
