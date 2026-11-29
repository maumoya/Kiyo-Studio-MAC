# Contributing

Reports from other cameras, Intel Macs and older macOS versions are the most useful thing you can send.

1. Open an issue first for anything bigger than a typo, so we agree on the change.
   For a camera report, paste `kiyoctl list` and `kiyoctl show`, plus your macOS version and Mac model.
2. Branch, change, then build and test with a camera plugged in:
   ```sh
   make
   make test    # saves your camera settings first and puts them back
   ```
3. New or changed behavior needs a check in `test.sh`.
4. Open a PR. CI must be green. Mauricio Alonso Moya Tapia (@maumoya) reviews and merges.

Keep it one C file with no dependencies. Plain words in messages and docs. Commits name only their human authors.
Never add anything that reads or writes camera firmware.
