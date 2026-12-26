# Releasing Rocket for Mac

For iPhone and iPad builds, use the [iOS distribution guide](ios/DISTRIBUTION.md). The Mac release workflow and the Expo preview profile have separate signing and distribution steps.

## Automatic releases

Merging a pull request into `maccman/rocket` on `main` schedules a patch release once [Build and test](https://github.com/maccman/rocket/actions/workflows/ci.yml) passes on the merged commit. Swift tests and release packaging run in parallel on separate Macs. Both jobs must pass. The workflow also runs on PRs and direct pushes. Its 14-day test builds have automatic updates turned off.

[Schedule release](https://github.com/maccman/rocket/actions/workflows/schedule-release.yml) checks the successful main push against GitHub's merged PR record. It ignores direct pushes, PR test builds, stale commits and previously tagged commits. If several PRs land before CI finishes, the newest passing main build includes the earlier merges. Once a tag exists, its version is reserved even while signing is in progress.

The scheduler increments the highest stable tag by one patch, for example `v0.8.0` to `v0.8.1`. Each component ranges from 0 to 999. Patch 999 rolls over to the next minor version. `scripts/version.sh` computes the Sparkle build number as `major × 1,000,000 + minor × 1,000 + patch + 1`. Run `./scripts/next-release.sh` from an up-to-date checkout with all tags to preview the decision without writing to GitHub.

[Release](https://github.com/maccman/rocket/actions/workflows/release.yml) runs entirely in GitHub Actions. GitHub starts a fresh Mac for each job. Only the signing job receives the Apple credentials, so no developer Mac needs to be online.

1. The first job checks the tag, main history and version order. It retrieves the app from the successful `ci.yml` push to `main` for the exact tagged commit. It verifies GitHub's artifact digest and the ZIP checksum. PR builds are ineligible.
2. The signing job checks the archive paths, signature, bundle identity and CI build number. It applies the tagged version, build number and update settings, verifies them and stamps the source revision before importing the Apple identity. It then signs, notarizes and staples the app and DMG. Official builds require the configured Apple team.
3. The publishing job verifies both packages, signs and verifies the Sparkle update and compares all four asset digests with GitHub before publishing the draft as latest.

### Scheduling credentials

Restrict the `release-scheduler` GitHub environment to the `main` branch. Its `RELEASE_TAG_KEY` secret is the private half of a write deploy key registered only with Rocket. A push with GitHub’s built-in workflow token would not start Release. The [creation rule](https://github.com/maccman/rocket/rules/29568165) allows administrators and deploy keys to create `v*` tags. GitHub applies that permission to **all** write deploy keys on this repository. Keep the scheduler as the sole write key. A [separate rule](https://github.com/maccman/rocket/rules/29513763) restricts tag updates and deletions to administrators.

### Manual releases and recovery

For an explicit version, run the following from a clean checkout after a direct push to main passes CI. The command uses the owner's GitHub CLI login and creates a new protected tag.

```sh
git switch main
git pull --ff-only
./scripts/publish.sh v0.9.0
```

If scheduling failed before a tag was created, rerun **Schedule release** for the current passing main commit. If the tag exists, rerun **Release** on that tag. A retry can reuse an unpublished workflow draft targeting that exact commit. Inspect any other draft manually. Never move a published tag or rerun an older version after a newer release has shipped.

If the main build is missing or expired, or main CI needed multiple attempts, Release tests and rebuilds from the tag without signing credentials. As in CI, Swift tests run one at a time because AppKit and Gmail tests share the main actor. Release still requires successful main CI. A provenance or digest mismatch stops the release. Investigate the mismatch before retrying.

Run `./scripts/test-release.sh` to exercise scheduling, artifact selection and draft checks against a temporary local repository and stubbed GitHub calls. On Rocket CI this also checks the actual test ZIP through signing preparation without Apple credentials.

## Update signing

Release builds read [the latest signed appcast](https://github.com/maccman/rocket/releases/latest/download/appcast.xml) from GitHub. The feed points to a versioned ZIP. Sparkle requires the app's bundle identifier and a signed feed, then verifies the ZIP before extraction. The app checks every 12 hours and can install on quit. Users can manage these options in Settings or use **Rocket → Check for Updates…**.

GitHub’s `release` environment is restricted to `v*` tags. Its `SPARKLE_PRIVATE_KEY` secret is used only by the step that signs and verifies the appcast. The corresponding public key is in `Resources/UpdatePublicKey.txt`. The original signing Mac also holds a copy in Keychain. Match its public key to the checked-in key before signing locally. Back up this key securely. Replacing the public key alone will break updates for existing installs. Follow [Sparkle’s key rotation guidance](https://sparkle-project.org/documentation/).

For a fork, use your own bundle identifier, repository, release environment and Sparkle signing key. Use the tools shipped with the pinned Swift package after resolving dependencies. Never commit exported private keys.

```sh
swift package --disable-keychain resolve
tools=.build/artifacts/sparkle/Sparkle/bin
"$tools/generate_keys" --account your.unique.account
"$tools/generate_keys" --account your.unique.account -p > Resources/UpdatePublicKey.txt
```

Use Keychain Access to securely back up the generated private key and set its value as the `SPARKLE_PRIVATE_KEY` environment secret. [Sparkle’s publishing guide](https://sparkle-project.org/documentation/publishing/) describes its signing format.

## Apple signing and notarization

Rocket's protected `release` environment holds the public `APPLE_TEAM_ID` variable and the secrets below. Rocket uses the Developer ID Application certificate for the configured team, the bundle identifier `app.rocket` and the disk image identifier `app.rocket.dmg`. Keep the team, bundle identifier and update key stable across Rocket releases. The workflow checks the certificate, team, bundle identifier, source revision, versions, update settings, embedded public key and notarization tickets. Missing credentials stop an official release.

| Secret | Value |
| --- | --- |
| APPLE_CERTIFICATE_P12_BASE64 | Base64-encoded Developer ID Application .p12 with private key |
| APPLE_CERTIFICATE_PASSWORD | Password protecting that export |
| APPLE_SIGNING_IDENTITY | Full Developer ID Application identity |
| ASC_KEY_ID | App Store Connect team API key identifier |
| ASC_ISSUER_ID | Team issuer UUID |
| ASC_PRIVATE_KEY_BASE64 | Base64-encoded contents of the .p8 key |

The signing runner uses a temporary keychain. It signs nested framework components and the app with the hardened runtime before submitting to Apple. See [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

### Independent forks

The automatic scheduler runs only for `maccman/rocket`. Forks can push version tags to run `scripts/release.sh` with their own bundle ID, update settings and signing credentials. Set the environment variable `REQUIRE_NOTARIZATION` to `true` to prevent publication if all Apple credentials are removed. Otherwise a fork without Apple credentials builds with ad hoc signatures and warns about Gatekeeper. Partial credentials always stop publication.

## Local packaging and verification

```sh
swift test --no-parallel --disable-keychain --force-resolved-versions -Xswiftc -warnings-as-errors
./scripts/build-app.sh release --version 0.3.0 --build-number 3001 --zip --dmg --checksums
(cd build && shasum -a 256 -c SHA256SUMS.txt)
codesign --verify --deep --strict --verbose=2 build/Rocket.app
hdiutil verify build/Rocket-0.3.0-macOS.dmg
```

For local Developer ID signing, provide `SIGN_IDENTITY` and a `NOTARY_PROFILE` previously saved with `xcrun notarytool store-credentials`. For a release rehearsal only, set `UPDATE_REPOSITORY` to the chosen GitHub owner/repository when packaging, then run `scripts/appcast.sh 0.3.0` with that variable and `SPARKLE_ACCOUNT` set to the appropriate Keychain account. The script signs both artifacts and verifies them without publishing.

To independently verify a downloaded update ZIP against the public key, put it next to the downloaded appcast and run the following from the matching checkout. This validates the ZIP signature and expected enclosure metadata. Sparkle separately checks the feed signature during the in-app update.

```sh
swift scripts/verify-update.swift /path/to/downloads maccman/rocket 0.3.0
```
