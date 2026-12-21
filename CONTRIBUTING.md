# Contributing

Open [Rocket.xcworkspace](Rocket.xcworkspace) in Xcode 26 or later. **Rocket** runs the Swift package on My Mac. **Rocket-iOS** targets iPhone and iPad. Both use Swift 6. A Mac build can also start from [Package.swift](Package.swift), and the [iOS project](Apps/iOS/Rocket.xcodeproj) opens without fetching Mac dependencies.

## Where changes belong

| Directory | Contents |
| --- | --- |
| [Apps/macOS/Rocket](Apps/macOS/Rocket) | Mac entry point, SwiftUI and AppKit, onboarding, local integrations and updater |
| [Apps/iOS/Rocket](Apps/iOS/Rocket) | Touch interface, navigation, system sign-in and device services |
| [Apps/Shared](Apps/Shared) | App state, accounts, message delivery, attachments, sync and search used by both targets |
| [Sources/RocketCore](Sources/RocketCore) | Swift mail model, storage, connectors and rules. The [macOS](Sources/RocketCore/macOS) subfolder holds the CLI, reports and desktop-only integrations. |
| [Sources/RocketMetal](Sources/RocketMetal) | Local search encoder, optional d3 download and Mac Metal runtime |
| [Sources/LoginKeychain](Sources/LoginKeychain) and [Sources/PublicHTTPS](Sources/PublicHTTPS) | Native Mac helpers for Keychain and HTTPS |
| [Resources](Resources) | Shared artwork, Mac app packaging, licenses and bundled skills |

Both apps organize views under `Mail`, `Reader`, `Compose`, `People` and `Settings`. Put reusable logic in RocketCore and keep platform adapters in the apps. SwiftPM and Xcode both compile the files in `Apps/Shared` directly. The iOS target links RocketCore as a static library and excludes its macOS subfolder.

## Build and test

Use the [Mac build guide](Apps/macOS/README.md#build-from-source) or the [iOS build and test commands](Apps/iOS/README.md#build-and-test). Changes to shared sources need both test suites. Mac tests live in [Tests](Tests). Mobile tests live in [RocketTests](Apps/iOS/RocketTests) and [RocketUITests](Apps/iOS/RocketUITests).

Run these from the repository root for the Mac app.

```sh
swift test --no-parallel --disable-keychain --force-resolved-versions -Xswiftc -warnings-as-errors
./scripts/build-app.sh debug
open build/Rocket.app
```

Format changed Swift files with `xcrun swift-format format --in-place`. See the [Mac release guide](docs/RELEASING.md) for distribution builds and the [iOS distribution guide](docs/ios/DISTRIBUTION.md) for internal previews.

To include the offline MiniLM retrieval tests, run `./scripts/search-model.sh` before `swift test`. The script caches the verified test model under `.build/`. The Swift test job runs it automatically. App builds omit the model. To test related results in the app, choose **Settings → General → Semantic search → Download & Enable**. Once indexing finishes, search the sample inbox for **shipping status** and check for Parcel Post.

Use fixture data and stub transports in tests. Avoid real credentials, raw inbox files and personal screenshots. For a new connector, cover both imports and outbound requests, verify the exact reply destination, and include at least one failure case. Keep Gmail delivery behind Send and the Undo countdown. Require confirmation before sending replies through any new connector.

For interface changes, check both appearances, sample reset, an empty list and a long subject. Try keyboard navigation and a resized window on Mac. Check a small phone, large Dynamic Type, rotation during a reply and the split view on iPad. Describe the behavior you verified and any remaining limitations.

## Local Preview

For development with a connected mailbox, use a trusted checkout and run

```sh
./scripts/build-app.sh debug --preview
open build/Rocket.app
```

Quit Preview before replacing it. Keep `--preview` for both debug and release configurations. It uses `app.rocket.preview` and the `~/Library/Application Support/Rocket Preview` data folder. Changing just the bundle ID or signing the finished app again with `codesign --sign -` loses the stable identity.

On first use, the script creates **Rocket Preview Local Development**, a self-signed, code-signing-only certificate with a non-extractable private key in the login keychain. The script grants signing access to `/usr/bin/codesign` and leaves system certificate trust and existing account permissions alone. Preview builds cannot be packaged for distribution by this option.

If Preview shows **Gmail needs Keychain access**, choose **Allow Access** to initiate a read. Automatic sync uses a noninteractive lookup. The small LoginKeychain compatibility target also covers the file-based login keychain. It restores the previous interaction policy immediately after the lookup and leaves the item's access list alone.

macOS may ask for approval once per existing Preview credential. Check that the request is for the expected app and item. **Always Allow** lets subsequent builds with the same [signing requirement](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/AboutCS/AboutCS.html) retain that approval. Only use this identity for code you trust with those credentials. To retire it, remove the named certificate and its private key in Keychain Access. A new identity will require fresh approvals.
