# Distribute a Rocket iOS preview

[Expo Application Services](https://docs.expo.dev/build/internal-distribution/) builds and signs the SwiftUI app for registered iPhones and iPads. The [preview profile](../../Apps/eas.json) uses ad hoc distribution and a medium macOS worker. The [build steps](../../Apps/.eas/build/preview.yml) use the existing Xcode scheme. Expo Go, a JavaScript runtime and CocoaPods are unnecessary.

Use Xcode for [local development](../../Apps/iOS/README.md#build-and-test). An internal build is only needed to install a preview on a physical device.

## Google sign-in

Create an [iOS OAuth client](https://developers.google.com/identity/sign-in/ios/start-integrating) for the Release bundle identifier in the same Google Cloud project that enables [Gmail](https://console.cloud.google.com/apis/library/gmail.googleapis.com) and [People](https://console.cloud.google.com/apis/library/people.googleapis.com). Check the [audience](https://console.cloud.google.com/auth/audience) and the app name Google shows during consent. An internal app is restricted to its Workspace organization. If an external app is in testing, add the intended accounts as test users.

The Rocket preview uses `app.reflect.rocket` and the team in [app.json](../../Apps/app.json). Register a separate iOS client alongside any desktop client. Leave the App Store ID empty for an unpublished app.

Use the prefix before `.apps.googleusercontent.com` in the public iOS client ID. From `Apps`, set it **only for this project** in the preview environment. Replace the example value.

```sh
npx --yes eas-cli@28.5.0 env:set preview --scope project \
  --name GOOGLE_CLIENT_ID_PREFIX --value 123-example --visibility plaintext
```

The workflow writes this value to the worker’s temporary `Local.xcconfig`. Xcode expands the identifier and reversed callback scheme in [Info.plist](../../Apps/iOS/Info.plist). A build without this setting leads with the sample inbox. Changing it requires a new build. Never upload desktop client JSON, a client secret, refresh tokens or a developer’s local configuration.

The app requests [Gmail modify](https://developers.google.com/workspace/gmail/api/auth/scopes), profile and optional read-only contact permissions. Check [Google’s verification requirements](https://support.google.com/cloud/answer/13464323) before expanding the audience. Signing a build for a phone does not give it access to a mailbox.

To prefill an editable billing project for [Gemini Decision 2](../GOOGLE.md#iphone-and-ipad), set `GEMINI_PROJECT_ID` in the same preview environment. This is a public project ID. Leave it unset to show an empty field. Cloud authorization and permission to sort mail both happen on the device.

## Build

1. Confirm the registered devices are included in Rocket’s provisioning profile. For a new device, use [Expo device registration](https://docs.expo.dev/build/internal-distribution/#manage-devices), then update Rocket’s profile or re-sign a compatible build. Device registration alone does not change an existing IPA.
2. Set the version and build number on the Rocket app target. Keep the marketing version in [app.json](../../Apps/app.json) in sync. Run the unit and UI tests.
3. From the repository root, enter the Expo project and check the account. The project is [@maccman/rocket](https://expo.dev/accounts/maccman/projects/rocket). A fork needs its own project, app identifier and signing credentials.

```sh
cd Apps
npx --yes eas-cli@28.5.0 whoami
npx --yes eas-cli@28.5.0 project:info
npx --yes eas-cli@28.5.0 build --platform ios --profile preview \
  --non-interactive --freeze-credentials
```

[.easignore](../../.easignore) limits the upload to native app inputs, shared Swift sources, artwork and Expo configuration. Run `python3 scripts/test-ios-preview.py` from the repository root to build the tracked preview files with a stand-in client ID and check the callback. When adding source folders or assets, inspect the actual archive too.

```sh
# From Apps
work="$(mktemp -d)"
npx --yes eas-cli@28.5.0 build:inspect --platform ios --profile preview \
  --stage archive --output "$work/upload"
xcodebuild -project "$work/upload/Apps/iOS/Rocket.xcodeproj" -scheme Rocket-iOS \
  -destination 'generic/platform=iOS' -configuration Release CODE_SIGNING_ALLOWED=NO build
```

## Verify and share

Confirm the Expo build finished and opens an **Install** page. Check the signed IPA for the correct identifier, build number, Apple team, device list, Google configuration and expiration. Send the Expo build page privately to the testers. Raw artifact URLs can expire. Share neither device identifiers nor provisioning profiles in issues or pull requests.

On the registered device, open the link in Safari, choose **Install** and try the [sample inbox](../../Apps/iOS/README.md#try-the-sample-inbox). For a configured build, connect a permitted account, check the name on Google’s consent screen, try declining optional contacts and confirm the inbox still syncs. Test reconnect and removal with a disposable account.
