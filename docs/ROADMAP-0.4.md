# kiyoctl 0.4 roadmap: Guard (security) and market gaps

Status: **approved by the owner 2026-11-30.** Built in 5 small PRs (section 5).
Scope: driver security and the market-gap ranking. Camera scan, themes, masks and try-on belong to
the Kiyo Studio 0.4 work and are not repeated here.

## 1. Where kiyoctl stands (research, 2026-11-30)

Checked against Razer Synapse, Logi Tune, Camo, OBS, NVIDIA Broadcast, Elgato (now Elgato Studio),
Airtime (was mmhmm), Opal, Insta360 Link Controller and macOS itself (Center Stage, Portrait, Studio
Light, Edge Light, Reactions, Presenter Overlay), plus the camera-privacy tools OverSight and
Micro Snitch.

- Synapse has no Kiyo controls on macOS, Elgato dropped its virtual camera, NVIDIA Broadcast is
  Windows only. On a Mac the real rivals are Camo and small open-source Kiyo apps.
- **No camera app on the market guards the camera.** Privacy tools (OverSight, Micro Snitch) only
  say "the camera is on". None of them:
  1. keeps a tamper-evident log of which app used the camera,
  2. warns when an app opens the raw camera and skips the protected virtual camera,
  3. records or reverts camera-setting changes made by another app,
  4. enforces an allow-list at the virtual camera (others get black frames),
  5. turns the camera off on a schedule.
  kiyoctl already controls the camera and ships a camera extension, so it can do all five.

### Ranked feature gaps (demand x can be built without a kext or SIP change)

| # | Gap | Who has it | Track |
|---|-----|-----------|-------|
| 1 | Camera-use monitor + alerts (names the app) | OverSight, Micro Snitch (alert only) | **Guard (this plan)** |
| 2 | Privacy kill switch + hotkey (virtual camera sends black) | Camo, Insta360 | **Guard** |
| 3 | Bypass warning + allow-list at the virtual camera | nobody | **Guard** |
| 4 | Per-app profiles (preset applied when Zoom/OBS opens the camera) | Camo, Logi Tune | Guard reuses the monitor; profile itself = small add-on |
| 5 | LUT import (.cube) | Camo, OBS, Logi Tune | Studio follow-up |
| 6 | Digital auto-framing (Vision face crop in the 4K sensor) | Synapse V2 Pro, Logi, Camo, Center Stage | Studio follow-up |
| 7 | Background blur / replace (Vision person segmentation) | Camo, Insta360, Portrait | Studio follow-up |
| 8 | Relight / key light | Logi RightLight, Camo, NVIDIA (Win) | Studio follow-up |
| 9 | Menu-bar quick panel + global hotkeys | Camo, Logi | with Guard (kill switch needs it) |
| 10 | Local recording | Camo, OBS, Elgato | later |
| 11 | Overlays / lower thirds | Camo, OBS, Airtime | later |
| 12 | Gesture control (Vision hand pose) | Camo, Insta360, Reactions | later |

Gaps 5-12 go to a separate list for the Studio threads; this plan builds 1-4 and 9 plus anti-cloning.

## 2. Guard: anti-hacking through the driver

All built from Apple frameworks only (CoreMediaIO, Security, os.log, IOKit). **No new library**, so
no admission is needed; any later library goes through `security/THREAT_MODEL.md` first.

| Piece | How | Proof it works |
|-------|-----|----------------|
| G1 Camera-use monitor | Listener on `kCMIODevicePropertyDeviceIsRunningSomewhere` for every camera; the app that holds it is named from the CoreMediaIO client list / unified log. Menu-bar alert + local log. | Open the Kiyo in Photo Booth, then FaceTime: alert names each app within 2 s. |
| G2 Tamper-evident use log | Each event appended to `~/.kiyoctl/guard.log` with a SHA-256 hash chain (each line hashes the previous one). `kiyoctl guard verify` checks the chain; `kiyoctl guard log` prints it. | Edit one line by hand: verify fails at that line. |
| G3 Kill switch | Menu bar + global hotkey + `kiyoctl privacy on/off`. The Kiyo Pro virtual camera sends a black "camera off" frame; the UVC privacy control is also set where the camera supports it. | Kill on while Zoom shows Kiyo Pro: picture goes black in under 1 frame, comes back on off. |
| G4 Bypass warning + allow-list | If an app opens the raw Kiyo instead of Kiyo Pro, alert ("this app skips your kill switch"). Optional allow-list: apps not on it get black frames from Kiyo Pro. | Chrome on the raw Kiyo raises the warning; an app off the list gets black. |
| G5 Setting-change watch | Poll/listen to UVC controls; if another app changes focus/exposure, log it and offer "put mine back". | Change focus in another tool: logged, restored on click. |
| G6 No network for frames | The camera extension stays sandboxed with **no** network entitlement (true today); CI fails if any target gains `network.client/server` or a networking import appears in camera code. `kiyoctl guard selftest` prints the entitlements it runs with. | CI check + selftest output. |
| G7 Signature self-verify | At launch the app and the extension check their own code signature (`SecStaticCodeCheckValidity`, strict) and refuse to start effects if it fails; menu shows "Signed ✓". | Flip one byte in a copy: app reports "tampered", extension refuses. |

## 3. Anti-cloning (anti-REA), honest version

The code is MIT and public, so anyone may legally fork it. The goal is not to stop forks; it is that
**a clone or a tampered copy can never pass as the official build**, and that the official binaries
are not a free kit for repackaging with malware.

| Piece | How | Worth it? |
|-------|-----|-----------|
| C1 Developer ID + notarization + hardened runtime | Release builds signed with a Developer ID certificate, hardened runtime on, notarized and stapled. Today builds use an Apple Development certificate. | **Yes, the core.** Gatekeeper blocks altered copies. Needs an owner step (certificate). |
| C2 Runtime Team ID check | Host and extension read their own signing info at runtime and check: same Team ID on both, Apple-anchored chain, matching designated requirement. **The Team ID is never written in the source**: it comes from the signature at run time and is compared between the two parts (and, for releases, against a SHA-256 hash injected by the release build, not the ID itself). | **Yes.** A re-signed clone fails, because its two halves or its hash won't match. |
| C3 Integrity hashes | Release workflow publishes `SHA256SUMS` signed with Sigstore (the SLSA provenance already exists for the zip; extend it to the app). `kiyoctl verify` checks the installed app against it. | **Yes**, cheap, builds on what is already there. |
| C4 Stripped release | Release config: `strip -x`, dead-code strip, no debug symbols in the shipped binary (dSYM kept privately), Swift reflection metadata trimmed. | **Yes, modest.** Smaller and less handy for repackagers; the source is public anyway. |
| C5 Anti-debug | `PT_DENY_ATTACH` + `P_TRACED` check in release builds only; off in Debug. Hardened runtime without `get-task-allow` already blocks attaching for most users. | **Partly theater.** Stops casual attaching only; a skilled reverser bypasses it in minutes. Ship it light, never rely on it. |
| C6 Not doing | Obfuscation, license servers, phoning home, kernel tricks, anything that touches SIP or driver signing. | Theater or harmful; breaks the "no network, no tracking" promise. |

Status (PR 5): C1, C3, C4 and C5 are built in `driver/release.sh`, `.github/workflows/app-release.yml` and
`kiyoctl verify`. C1's signing and notarization wait on the owner's Developer ID certificate and notarytool
profile; until then `KIYO_DRY_RUN=1 ./driver/release.sh` builds the same way with the Apple Development
certificate and marks the output NOT FOR RELEASE. C4's Swift reflection-metadata trimming is not done: it can
break `String(describing:)` and the source is public anyway.

## 4. Council round

The `llm-council` question was checked (`ok: true`) and is ready, but not sent yet: the owner types
`y` to send it. Its answer will be added here before building and may reorder the table above.

## 5. Small PRs (after the owner's OK)

1. **PR 1 Guard monitor:** G1 + G2 (`kiyoctl guard`, menu alert, hash-chained log).
2. **PR 2 Kill switch:** G3 + menu-bar quick panel and hotkey (gap 9).
3. **PR 3 Bypass + allow-list + setting watch:** G4 + G5 (+ per-app profile hook, gap 4).
4. **PR 4 No-network + self-verify:** G6 CI check, G7 signature check, C2 Team ID check.
5. **PR 5 Hardened release:** C1 notarization pipeline, C3 signed SHA256SUMS + `kiyoctl verify`, C4 strip, C5 light anti-debug. Then tag v0.4.0.

Each PR: tests + a live check on the Kiyo, README/SECURITY.md updated, no AI credit lines,
camera frames never saved or sent.

## 6. Owner steps needed

- OK this plan (or reorder it).
- Send the council question (`y`).
- For PR 5: a Developer ID Application certificate and a notarization credential in the keychain
  (stays on the Mac, never in the repo).
