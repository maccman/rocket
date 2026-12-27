# Distribute a Rocket iOS preview

[Expo Application Services](https://docs.expo.dev/build/internal-distribution/) builds and signs the SwiftUI app for registered iPhones and iPads. Automatic and manual previews use the `Rocket-iOS` scheme, Release configuration, ad hoc distribution and a medium macOS worker. Expo Go, a JavaScript runtime and CocoaPods are unnecessary.

Use Xcode for [local development](../../Apps/iOS/README.md#build-and-test). An internal build is only needed to install a preview on a physical device.

## Automatic previews from GitHub

The [iOS preview workflow](../../Apps/.eas/workflows/ios-preview.yml) requests one internal build on a push to `main` that changes Swift source in the iOS app, `Apps/Shared` or the top level of `Sources/RocketCore`. The [path filters](https://docs.expo.dev/eas/workflows/syntax/#onpush) match whole files, so an edit inside a conditional block of a shared file counts. Mac-only directories, test targets, documentation, artwork and build settings alone do not trigger a preview. Pull requests and tags also leave signing idle.

The workflow uses [Expo’s Xcode builder](https://docs.expo.dev/eas/workflows/pre-packaged-jobs/#build-an-xcode-project) to select the stored ad hoc credentials for `app.reflect.rocket`. After checkout, it runs `python3 prepare_ios.py iOS` from `Apps` with the `preview` environment. There is no store submission. Keep the image, scheme and configuration in sync with the manual build. Run `python3 scripts/test-ios-preview.py` to check the signing identifier against the built app without signing it.

In [Expo’s GitHub settings](https://expo.dev/accounts/maccman/projects/rocket/github), connect `maccman/rocket` with **Base directory** set to `Apps`. The [Expo GitHub App](https://docs.expo.dev/build/building-from-github/) needs access to that repository. Avoid adding a second dashboard trigger for the same pushes. The workflow paths are relative to the repository root so changes in `Sources/RocketCore` also count.

From `Apps`, check the connection and validate the workflow before changing triggers.

```sh
npx --yes eas-cli@28.5.0 integrations:github:status
npx --yes eas-cli@28.5.0 workflow:validate .eas/workflows/ios-preview.yml
```

After a merge, match the commit on the [Expo builds page](https://expo.dev/accounts/maccman/projects/rocket/builds) before sharing a link or starting another build. Use the manual build command below for changes to configuration, environment variables or artwork alone. Update the workflow filters when adding Swift source folders to the iOS targets. Keep all required build inputs in [.easignore](../../.easignore).

## Google sign-in

Register an [iOS OAuth client](https://developers.google.com/identity/sign-in/ios/start-integrating) for the Release bundle identifier `app.reflect.rocket` and the team in [app.json](../../Apps/app.json). Leave the App Store ID empty for an unpublished app. Enable [Gmail](https://console.cloud.google.com/apis/library/gmail.googleapis.com) and [People](https://console.cloud.google.com/apis/library/people.googleapis.com) in each client’s project. Keep desktop credentials separate.

### Private previews

[Google Personal mode](https://support.google.com/cloud/answer/15549945?hl=en) limits each client to its creator and avoids the seven-day expiration for external test users. Existing Internal or External projects cannot convert to Personal. Workspace policies and other reasons for reauthorization still apply.

1. Sign in to [Personal mode onboarding](https://console.cloud.google.com/auth/overview/personal?clientType=ios) with the first mailbox. Create a project and an iOS client. Verify the creator in **Audience** and enable both APIs. Repeat under each additional Google account. Adding another owner to the first project will not work.
2. In the **preview** environment of the Rocket EAS project, set `GOOGLE_PERSONAL_CLIENTS` as a **sensitive** string. Use a JSON array in the order the profiles should appear. The first client also handles the optional, separate Google Cloud sign-in for Gemini. That account needs access to the selected billing project.
3. Give each entry a short, distinct label, the public ID prefix before `.apps.googleusercontent.com` and the SHA-256 fingerprint of the primary Gmail address. Trim and lowercase the address before hashing it as UTF-8 without a trailing newline. For example, run `printf %s hello@example.org | shasum -a 256` and copy the 64 hex digits.

Replace the placeholders before saving the variable.

```json
[
  {"name":"Personal","prefix":"123-example","match":"<first fingerprint>"},
  {"name":"Work","prefix":"456-example","match":"<second fingerprint>"}
]
```

The [build script](../../Apps/prepare_ios.py) replaces the shared client and registers one callback per private client. A malformed list stops the build. The labels, client IDs and fingerprints are visible in the installed app. Fingerprints help route reconnects and can be guessed from known addresses. Google enforces access. Rocket checks the Gmail profile before writing a credential to Keychain.

After updating in place, reconnect each existing mailbox once from Settings. Connecting a new mailbox uses the remaining profile. Keep the prior OAuth project available to older installations.

### Shared previews

For a single shared client, leave `GOOGLE_PERSONAL_CLIENTS` unset. Check the [audience](https://console.cloud.google.com/auth/audience) and the app name Google shows during consent. An internal app is restricted to its Workspace organization. External testing requires an explicit tester list and Gmail reauthorization every seven days.

Use the prefix before `.apps.googleusercontent.com` in the public iOS client ID. From `Apps`, set it **only for this project** in the preview environment. Replace the example value.

```sh
npx --yes eas-cli@28.5.0 env:set preview --scope project \
  --name GOOGLE_CLIENT_ID_PREFIX --value 123-example --visibility plaintext
```

### Build configuration

The worker generates `Preview.xcconfig` and, for private builds, `Preview-Info.plist` from [Info.plist](../../Apps/iOS/Info.plist). A build without either client setting leads with the sample inbox. Changing clients requires a new build. Never upload desktop client JSON, a client secret, refresh tokens or a developer’s local configuration.

The app requests [Gmail modify](https://developers.google.com/workspace/gmail/api/auth/scopes), profile and optional read-only contact permissions. Check [Google’s verification requirements](https://support.google.com/cloud/answer/13464323) before expanding the audience. Signing a build for a phone does not give it access to a mailbox.

To prefill an editable billing project for [Gemini Decision 2](../GOOGLE.md#iphone-and-ipad), set `GEMINI_PROJECT_ID` in the same preview environment. This is a public project ID. Leave it unset to show an empty field. Cloud authorization and permission to sort mail both happen on the device.

## Manual build

Choose one build path. To test the GitHub workflow, open [Workflows](https://expo.dev/accounts/maccman/projects/rocket/workflows), choose **Run workflow**, load the reviewed commit hash and select `ios-preview.yml`. The CLI steps below use the [preview profile](../../Apps/eas.json) and [custom build steps](../../Apps/.eas/build/preview.yml). Each path requests a separate signed build.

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

[.easignore](../../.easignore) limits the upload to native app inputs, shared Swift sources, artwork and Expo configuration. Run `python3 scripts/test-ios-preview.py` from the repository root to check sample and shared configuration, build the tracked preview files with two fictional Personal clients and verify both callbacks. When adding source folders or assets, inspect the actual archive too.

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

### Check background mail on a physical device

Use a passcode-protected device and a disposable mailbox. The simulator can exercise the download and replay paths, but it does not report the file protection attributes used by the hardware.

1. Turn on Background App Refresh in iOS. Connect a Gmail account in Rocket and complete the first sync. Confirm **Settings → Accounts → [address]** shows **Sync this account** on and **Last background check**.
2. Use the same account on the Mac and leave the phone on **Local rules**. Use a fresh test conversation and let the Mac sort it. Verify the result label appears in Gmail without changing any sharing settings.
3. Leave Rocket in the background and lock the phone. Allow iOS to schedule a check. After unlocking, inspect **Last background check** for that account. Verify **While locked** and a timestamp inside the locked interval. A later unlocked check replaces that status. The system can defer it.
4. For a completed locked download, verify that the conversation appears once on unlock with the Mac’s Priority choice. Check that a new reply gets its own result. Pause the account and verify that background downloads stop. Resume sync and repeat the locked check without changing any other setting.
