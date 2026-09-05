# Stable 1.5.1 validation — 2026-09-05

Source base: `4ca97b3` (stable 1.5). Working branch: `codex/stable-fixes`.
The original `PhotoPrintEditor` checkout with the Vision experiment was not edited.

## Completed

- 13 Swift Testing regression tests passed (`zsh scripts/test.sh`).
- Tests cover invalid numeric inputs, unit conversion, free-layout preservation, grid geometry on every paper size/orientation, smaller paper, atomic write rollback, direct A0 PDF, PNG pixel size/DPI, fill/fit geometry, latest import winning, ordered imports and Clear, rejected network URLs, blur/reset export, and stable stacking during selection.
- Release compilation succeeded with Swift 6.3.3, macOS 15.4 SDK, deployment target macOS 13, ARM64.
- Tests ran with the macOS 26.5 SDK and the installed Swift Testing framework. System access was required for Core Image and NSItemProvider; the sandbox-only run failed on those services.
- App bundle and embedded Sparkle passed codesign verification.
- DMG passed hdiutil checksum verification.
- Update verifier accepted the existing signed 1.5 feed/archive and rejected a modified feed, modified archive and incorrect tag.
- Shell syntax and git diff whitespace checks passed.

## Artifacts

- `dist/Photo_Editor.app`: 1.5.1, build 9.
- `Releases/Photo_Editor-1.5.1-macOS-arm64.dmg`: 2942573 bytes.
- SHA-256: `30e3d4808de580243643ab88fb2ae482c319b62bc6fb60430a3f9c70e5baa381`.

## Not performed

- GUI interaction: Computer Use permissions were unavailable. Switching views is corrected by retaining both models in ContentView, but was not tested through live clicks.
- Installation into /Applications was not performed. GitHub publication is handled separately from local validation.
- No runtime matrix across macOS versions and no exhaustive large-photo memory benchmark.

The 1.5.1 appcast and stable-update archive were signed using the existing Keychain account. The native verifier accepted both signatures and confirmed version 1.5.1, build 9; hdiutil verified the signed update archive. The public key and permanent update URL are unchanged.
