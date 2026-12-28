# Releasing UpdateBar

UpdateBar is distributed directly as a signed and notarized Apple Silicon ZIP
attached to a GitHub Release. Homebrew is intentionally deferred until the app
has a stable release cadence.

## Prerequisites

- Apple Developer Program membership.
- A **Developer ID Application** certificate and private key in the local
  keychain or in the release workflow's imported keychain.
- An App Store Connect API key authorized to submit notarization requests, or a
  local `notarytool` keychain profile.
- Xcode and XcodeGen.

If the checkout does not have a Developer ID Application identity, the release
script stops before archiving and explains what is missing.

## Local release

Commit the generated Xcode project, package resolution, release version and source. Stage a signed candidate or build the final notarized ZIP and appcast using an empty output directory.

```sh
TEAM_ID=T26T3G8C7Q ./scripts/release-macos.sh --stage
TEAM_ID=T26T3G8C7Q NOTARY_PROFILE=offload-notary RELEASE_NOTES_FILE=/path/to/notes.md \
  ./scripts/release-macos.sh --notarize
./scripts/release-macos.sh --preflight /path/to/UpdateBar.app
```

The script builds a committed source snapshot, verifies the freshly extracted signed ZIP and checks the Sparkle public key against the login Keychain. Sparkle’s EdDSA private key is in the login Keychain under **Private key for signing Sparkle updates** (account `ed25519`). Keep the mode-600 backup at `~/Code Support/Certificates/sparkle-eddsa-private-key` outside the repo. Restore it with Sparkle’s `generate_keys -f` and rerun preflight. Losing both the key and backup strands installed Sparkle copies.

## GitHub release

Create a draft against the exact source tag. Upload the signed versioned ZIP, its checksum, the provenance manifest and `appcast.xml`. Include `UpdateBar.zip` with the same ZIP bytes for classic clients. Verify the uploaded asset digests before publishing the draft as latest. Verify the appcast at `releases/latest/download/appcast.xml` and the exact signed enclosure at its tag-specific URL after publication.

The 0.1.8 bridge preserves `com.erole.UpdateBar`, the app filename and Developer ID. Test build 10 against the final ZIP with the classic ReleaseCheck tool, then verify that the live app installs and relaunches build 11 and clears the classic startup receipt.

[Refresh 0.1.8](https://github.com/erikrole/updatebar/releases/tag/v0.1.8) shipped from `bfabfc7e4d972aa614f9f4a4bc55eaeba03d4bd5`. The Release suite reported 113 tests, five skipped and zero failures. Notarization `68d147de-2fd2-4895-b1ec-fd3a10689ef3` was accepted. Public build 10 installed and relaunched into the exact build 11, cleared its classic receipt, and passed Gatekeeper. The native Check for Refresh Updates action reported 0.1.8 up to date from the public appcast.

[Refresh 0.1.9](https://github.com/erikrole/updatebar/releases/tag/v0.1.9) (build 12) shipped on 2026-12-13 from `db05e98b0343820bbc17cc907c86ca415881060e`. Debug and Release suites each reported 119 tests, five skipped, zero failures. Notarization `28e60201-f547-4f80-90e8-320711f44540` was accepted; uploaded asset digests matched local files, and `releases/latest/download/appcast.xml` serves 0.1.9 (12). Installed over 0.1.8 in /Applications, passed Gatekeeper, and launched with the item hidden under Tweaks' rule while only Open-only updates were pending. The public 0.1.8 (11) ZIP, reinstalled in /Applications, found 0.1.9 through Sparkle, installed and relaunched into build 12 (executable identical to the notarized release, Gatekeeper accepted).

[Refresh 0.1.10](https://github.com/erikrole/updatebar/releases/tag/v0.1.10) (build 13) shipped on 2026-12-22 from `8f163c17cc1f517057c0686bd21ade67185bd0a9`. Debug and Release suites each reported 168 tests, five skipped, zero failures. Notarization `1f3650ef-9a62-4263-a5d4-9acfcfd43d7e` was accepted. Before publication, the draft's assets were downloaded on a second Mac: digests matched, Gatekeeper accepted the app, and the ZIP's Sparkle signature verified against the public key in 0.1.9. `releases/latest/download/appcast.xml` serves 0.1.10 (13). The in-app update from 0.1.9 and unattended installs of real updates were not tested.

[Refresh 0.1.11](https://github.com/erikrole/updatebar/releases/tag/v0.1.11) (build 14) shipped on 2026-12-28 from `a62dd1c82bce810345ecafbc6fcfc31d594ac0bc`. Debug and Release suites each passed 185 tests, with five opt-in live tests skipped and zero failures. Apple accepted notarization `54874b2e-d2bb-47c1-883c-2ac6e9da3891`. A second Mac verified all five draft downloads, the stapled ticket, Gatekeeper and the Sparkle signature against the installed 0.1.10 public key. After publication, all five public files matched the draft byte for byte. The latest appcast serves 0.1.11 (14) and its signed ZIP has SHA-256 `f0dfc6661bf782e7e224f81d3bcccd37850e9caa2c87129678b717af15a32167`. No live app installation or relaunch was performed.

Version 0.1.1 (build 3) was published on 2026-10-23 at
https://github.com/erikrole/UpdateBar/releases/tag/v0.1.1. It requires Apple Silicon
and macOS 27 or later. The tag points to `eec5fb77b98a1a72d62442a51a26e1b7299c2df3`.

Do not commit certificates, private keys, provisioning assets, or notarization
credentials.

Version 0.1.2 (build 4) was signed, notarized, installed, and published on 2026-10-23:
https://github.com/erikrole/UpdateBar/releases/tag/v0.1.2. Its source commit is
`a1d588f1d57281eb403b3266d9a068700abd5cd6`. See
[release notes](release-notes-0.1.2.md) for the Homebrew relaunch fix and verification.

## Verified updater release: 0.1.3 (build 5)

Published October 23, 2026 at [UpdateBar 0.1.3](https://github.com/erikrole/UpdateBar/releases/tag/v0.1.3). Source commit: `5675bd0287983d492af9548a4a1cadf39ed0556e`. The app and its owned extensions/helpers require macOS 27.0 in Info.plist and Mach-O. The arm64 ZIP is Developer ID signed with Team `T26T3G8C7Q`, accepted by Apple notarization, stapled, and accepted by Gatekeeper after fresh extraction. ZIP/checksum/provenance digests match GitHub. Host tests: 99 reported, 5 skipped, zero failures. AppUpdater’s live download/verification path also passed for this public release.
