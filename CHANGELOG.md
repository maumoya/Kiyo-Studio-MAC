# Changelog

## 0.1.1

- The watcher applies saved settings when it starts, not only on replug.
- Safer inputs: out-of-range and unknown values are refused before anything is sent to the camera.
- Auto exposure falls back to a mode the camera supports.
- README: table of tested cameras.

## 0.1.0

- First version: `list`, `show`, `get`, `set`, `focus`, `autofocus`, `preset`, `save`, `load`, `watch`.
- `kiyo-sharp`, the sharpness meter `autofocus` uses.
- `KiyoBar.app`, optional menu-bar sliders.
