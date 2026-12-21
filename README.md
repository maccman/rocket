<h1 align="center"><img src="docs/icon.png" width="96" alt=""><br>Rocket</h1>

<p align="center">
  <strong>Email that feels like chat.</strong><br>
  A native Gmail client for Mac, iPhone and iPad.
</p>

<p align="center">
  <a href="https://rocket.app/download">Download for Mac</a> ·
  <a href="Apps/iOS/README.md">Try the iOS preview</a> ·
  <a href="https://rocket.app/#demo">Try the demo</a> ·
  <a href="docs/GUIDE.md">Mac guide</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/inbox-dark.webp">
    <img src="docs/readme/inbox.webp" width="74%" alt="The Mac inbox beside Maya’s conversation about a trail guide cover.">
  </picture>
  <img src="Apps/iOS/Screenshots/chat.webp" width="22.5%" alt="The same conversation on iPhone, with the photo inline and a team reply field at the bottom.">
</p>

Reply right below the latest message. Rocket folds away signatures and quoted text, keeps private notes separate from replies and gives you five seconds to undo a send.

## Choose your device

| App | Requirements | Get started |
| --- | --- | --- |
| [Mac](Apps/macOS/README.md) | macOS 26+, Apple silicon | [Download Rocket](https://rocket.app/download) or [build the app](Apps/macOS/README.md#build-from-source) |
| [iPhone and iPad](Apps/iOS/README.md) | iOS or iPadOS 26+ | [Run in Simulator](Apps/iOS/README.md#build-and-test) or use an [internal Expo preview](Apps/iOS/README.md#install-an-internal-preview) on a registered device |

Choose **Try the sample inbox** to explore Rocket without a Google account. Open **November invoice**, review the suggested reply and choose **Simulate send**. The conversation stays on your device. To use your own mail, follow the [Mac setup](docs/GOOGLE.md#connect-a-personal-gmail-account) or [iOS setup](Apps/iOS/README.md#enable-gmail-in-a-personal-build).

On Mac, use **⌘F** to search and **⌘Return** to send. On iPhone, swipe a conversation to archive or snooze it, then tap the mailbox title to switch folders or open Settings. On iPad, the list stays beside the open conversation when space allows.

## Build from source

Open [Rocket.xcworkspace](Rocket.xcworkspace) in Xcode 26 or later. Choose **Rocket** for My Mac or **Rocket-iOS** for an iPhone or iPad. Each app also builds on its own.

| Source | Responsibility |
| --- | --- |
| [Apps/macOS](Apps/macOS) | SwiftUI and AppKit, keyboard shortcuts, local tools and Sparkle updates |
| [Apps/iOS](Apps/iOS) | SwiftUI for iPhone and iPad, system sign-in, file and photo pickers, and device models |
| [Apps/Shared](Apps/Shared) | Account state, contacts, sync, search results, drafts and delivery |
| [Sources/RocketCore](Sources/RocketCore) | Mail model, storage, Gmail, conversations and inbox rules |
| [Sources](Sources) · [Tests](Tests) | Swift package targets, Mac integrations and test suites |

[Contributing](CONTRIBUTING.md) · [Privacy and security](SECURITY.md) · [Release notes](https://github.com/maccman/rocket/releases/latest) · [Report a bug](https://github.com/maccman/rocket/issues) · [Credits](THIRD_PARTY.md) · [MIT license](LICENSE)
