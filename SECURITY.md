# Security policy

## Reporting a vulnerability

If you find a problem, for example a way to make `kiyoctl` write outside `~/.kiyoctl` and `~/.kiyoctl-guard.log`, run something
it should not, or send a request that could harm a camera, report it privately through GitHub's
[private vulnerability reporting](https://github.com/maumoya/Kiyo-Studio-MAC/security/advisories/new).
You will get an answer within 7 days.

## Supported versions

Only the latest version on `main` is supported.

## What this tool does and does not do

- It sends standard USB Video Class control requests to a camera. It never reads or writes firmware.
- kiyoctl installs no kernel extension and no driver, and needs no admin rights to run. Kiyo Studio installs
  one camera driver, the Kiyo Pro camera (a CoreMediaIO system extension, never a kernel extension), only
  after you accept the terms and allow it in System Settings; **UNINSTALL ALL** removes it.
- It makes no network connection. `kiyo-sharp` reads camera frames in memory only; nothing is saved or sent.
- `kiyoctl guard` never opens a camera. It listens to CoreMediaIO's "running somewhere" flag for every
  camera and reads one public system-log line (the menu-bar camera light's app list, via `/usr/bin/log`).
  It writes only `~/.kiyoctl-guard.log` (mode 600), each line chained to the one before with SHA-256, so
  `kiyoctl guard verify` finds any edited, added or removed line. It cannot stop someone with write access
  from rebuilding the whole chain; keep the last hash that `verify` prints somewhere else for that.
- The kill switch (`kiyoctl privacy`, the Studio menu item, the Control-Option-Command-K hotkey) is one
  custom property on the Kiyo Pro camera. The camera extension stays sandboxed with no network access; the
  hotkey is a Carbon hot key, so Kiyo Studio needs no Accessibility permission and sees no other keys.
  It does not cover apps that open the real camera directly; `kiyoctl guard` warns when one does. Like
  the allow-list, any program running as you can switch it off (CoreMediaIO does not tell the camera who
  set a property); `kiyoctl guard` logs every change as `kill-switch-changed`.
- The allow-list is another custom property on the Kiyo Pro camera; the extension checks each app's
  code-signing ID (from macOS, not from the app) before it starts the stream, and keeps the list in its
  own sandboxed defaults. It is not a lock against your own account: any program running as you can change
  it or wipe it, and the guard logs every change. A program that signs itself (ad hoc) can also claim a
  listed app's ID, so the list keeps out apps that are not trying to get around it, not ones that are.
  macOS Camera permission (System Settings > Privacy & Security > Camera) is the real gate. Per-app profiles run `kiyoctl load` on files in `~/.kiyoctl.d`,
  which only your account can write.
- Signature self-check: Kiyo Studio and the camera extension validate their own code signature at run time
  (strict validation, `anchor apple generic`, same Team ID on both). The Team ID is never in the source;
  release builds may embed only its SHA-256 (`KIYO_TEAM_HASH`). A modified or re-signed copy shows "Not
  genuine" in the menu, and its camera runs no effects. It is a tamper signal, not DRM: whoever can change
  the binary can remove the check. `kiyoctl guard selftest` runs the same checks from outside.
- Release hardening (`driver/release.sh`): Developer ID signature, hardened runtime with no
  `get-task-allow`, Apple notarization and stapling, debug symbols stripped (the dSYM stays private), and
  `SHA256SUMS` for every file, signed in CI with SLSA provenance (Sigstore, GitHub's attest action, pinned
  by commit SHA). `kiyoctl verify` checks an
  installed app against it. Release builds also call `PT_DENY_ATTACH` and log a debugger found at launch:
  a speed bump that a skilled reverser gets around in minutes, not a protection to rely on. There is no
  obfuscation, license server or phoning home.
- Terms and uninstall: `TERMS.md` is shown before any install. **UNINSTALL ALL** asks the camera to erase its
  own saved settings (a `kwp` property; its defaults live in its own sandbox), deactivates it, and deletes
  every path Kiyo Studio and kiyoctl write for the user (the list is `Uninstaller.paths` in
  `driver/Host/Terms.swift`). Only the macOS unified log keeps lines about it; no app can delete those.
- No network for frames: CI runs `check-no-network.sh`, which fails if any target's entitlements ask for
  network access or the camera code uses a networking API.
- Fuzzing: ClusterFuzzLite fuzzes the text parsers in `parse.h` (camera ids, `--roi`, profile lines) with
  AddressSanitizer on every pull request and on main (`.github/workflows/cflite.yml`).
