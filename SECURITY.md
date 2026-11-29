# Security policy

## Reporting a vulnerability

If you find a problem, for example a way to make `kiyoctl` write outside `~/.kiyoctl`, run something
it should not, or send a request that could harm a camera, report it privately through GitHub's
[private vulnerability reporting](https://github.com/maumoya/Razer-Kiyo-Driver-Mac-iOS/security/advisories/new).
You will get an answer within 7 days.

## Supported versions

Only the latest version on `main` is supported.

## What this tool does and does not do

- It sends standard USB Video Class control requests to a camera. It never reads or writes firmware.
- It installs no kernel extension and no driver, and needs no admin rights to run.
- It makes no network connection. `kiyo-sharp` reads camera frames in memory only; nothing is saved or sent.
