# Rocket for iPhone and iPad

Open [Rocket.xcworkspace](../../Rocket.xcworkspace) or the standalone [Rocket.xcodeproj](Rocket.xcodeproj) in Xcode 26 or later. Choose **Rocket-iOS**, select an iPhone or iPad running iOS or iPadOS 26 or later and press **Run**. A simulator needs no signing team, Gmail account or provider key.

<p align="center">
  <img src="Screenshots/inbox.webp" width="31%" alt="The Priority inbox with search and compose at the bottom.">
  <img src="Screenshots/chat.webp" width="31%" alt="A team conversation with Maya and a photo preview.">
  <img src="Screenshots/reply.webp" width="31%" alt="A suggested reply to Anna with two people on Bcc. Team mail and a private note appear above it.">
</p>

## Install an internal preview

Open your Expo build link in Safari on a registered device. Tap **Install**, confirm and open Rocket from the Home Screen. It runs independently of Expo Go and your Mac. A build only installs on devices included in its signing profile.

Choose **Connect Gmail** if the build has a Google iOS client for your account. A preview that opens with **Gmail setup** instead supports the sample inbox. The [distribution guide](../../docs/ios/DISTRIBUTION.md) covers new devices, signing and Google configuration.

In a private preview, choose the matching account label before signing in to Google. Rocket shows only the remaining option when you connect a second mailbox. If you used a testing build, install the update over it. Open **Settings → Accounts**, tap your address and choose **Reconnect for private sign-in** once per account. Reconnecting keeps local mail, drafts and notes. Disconnecting deletes that account’s local data.

## Try the sample inbox

1. Choose **Try the sample inbox**. Open **Trail guide cover** and tap the photo to preview it. Send a team message with **Simulate send**, then tap **Undo** within five seconds.
2. Open **November invoice**. Green locks mark a separate team email. **Only you** marks a private note. Choose **Review suggested reply**, then tap the recipient summary. See who is on Bcc or choose **Sender only**. Switching between **Team** and **Reply** keeps separate drafts. Tap the diagonal arrows to expand a long draft. Tap **Done** to return to the conversation and review it before sending.
3. Tap **Search mail** and enter `invoice`. Choose an excerpt to jump to that message. Mail stays on this device during local search. With an account connected, **Search Gmail** explicitly sends a query to Google.
4. Swipe left on a conversation for **Archive** and **Snooze**. Tap the mailbox title to find **Later**, **Drafts**, **People** or **Settings**. On iPad, open conversations alongside the list.
5. Tap the compose button to write a local draft. Choose a photo or a file, up to 18 MB total. Use the checklist to assign a request to a recipient in **To**. After connecting Gmail, select an account in **From** to send a local draft.

A simulated reply stays in its sample conversation, even with Gmail connected. Resetting samples removes edits to fictional conversations. It leaves connected accounts and separate drafts alone.

Type `@ma` in a team message to see matching teammates. Tapping a suggestion can add an address. Typing or pasting a handle by itself leaves the recipient list alone. Team messages only suggest teammates. Customer replies keep hidden copies out of the suggestion list.

In **Archive**, open **Paper stock**. Tap the two-message preview above Maya’s note to read the whole forwarded exchange. Quoted senders stay out of your team reply. Searching for `letterpress` reveals the matching line in the original email.

<p align="center">
  <img src="Screenshots/ipad.webp" width="74%" alt="On iPad, the selected message stays highlighted in the inbox alongside the open conversation.">
</p>

## Enable Gmail in a personal build

1. Choose a unique app bundle identifier. With the account you want to connect, use [Personal mode](https://console.cloud.google.com/auth/overview/personal?clientType=ios) to create an **iOS** OAuth client for that bundle ID. Enable the Gmail API and People API in that project. Only the account that created the Personal app can sign in.
2. Copy the part before `.apps.googleusercontent.com` from the client ID. For example, the prefix of `123-example.apps.googleusercontent.com` is `123-example`. For multiple private accounts, see [private previews](../../docs/ios/DISTRIBUTION.md#private-previews).
3. For a **Debug** build, create an untracked `Apps/iOS/Local.xcconfig` alongside [Configuration.xcconfig](Configuration.xcconfig). Replace these example values. Include your signing team for a physical device.

```xcconfig
ROCKET_BUNDLE_ID = org.example.Rocket
GOOGLE_CLIENT_ID_PREFIX = 123-example
DEVELOPMENT_TEAM = YOURTEAMID
```

4. Rebuild, open **Connect Gmail** or **Settings → Add Gmail account**, then sign in. Gmail access is required for sync and sending. Google contact permissions are optional. Device contact photos have a separate opt-in under **Privacy**.

The app derives both the client ID and the callback scheme from the same build setting. It uses the system web authentication session, a per-attempt state value and PKCE. See the [iOS redirect configuration](https://github.com/openid/AppAuth-iOS/blob/master/Examples/README-Google.md). Keep Mac desktop client JSON, secrets, tokens and provider keys out of the build. The **Release** configuration uses the registered preview bundle ID. A fork distributing under a different team needs its own Release identifier and matching iOS OAuth client.

## On this device

- In **Priority**, tap the filter button and turn on **Newest first** to sort by date. Turn it off to sort by importance. Rocket remembers your sort order and whether you chose **Priority** or **All** on this device.
- Archive, Move to Inbox and read status [sync through Gmail](../../docs/CONNECTIONS.md#what-syncs-through-gmail) across iPhone, iPad and Mac. Opening unread mail in Inbox marks it read in Gmail. Rocket uses Gmail labels for pins, snoozes and manual Priority choices. Snoozing leaves the conversation in Gmail’s Inbox. Learning, rules, drafts, notes and people stay on this device.
- Rocket stores the local mailbox in Application Support and excludes it from backup. Keychain holds account credentials and optional provider keys.
- Pull down to check for mail. An account filter limits the check, progress and warnings to that account. With automatic checks on, the pull checks current mail while the 30-day import continues separately. With automatic checks off, pull down or tap **Continue importing Gmail** to advance the import. **Settings → Accounts** lets you pause sync, load older mail or remove a local account. Disconnecting deletes that account’s downloaded mail and unsent drafts on this device.
- **Send** gives you five seconds to undo. Rocket requests [time to finish an explicit delivery](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time) if you leave the app. If delivery is uncertain, open **Drafts → Check Sent** before trying again. Relaunching never submits an unsent draft automatically.
- **Writing** uses Apple Intelligence when available. Suggested subjects and draft replies use the on-device model. Writing Tools are available through the system text selection menu. When unavailable, you can still write, edit and send. **Search by meaning** uses the device’s English sentence embedding when available. Keyword search works independently.
- The iOS app has no shell command runner, agent hooks, MCP server, updater or Mac dependency.

## Badges and Priority alerts

After you connect Gmail, choose **Allow** when Rocket asks about notifications. The Home Screen badge counts unread **Priority** conversations across accounts. Linked team replies count once with their conversation. Changing the inbox view or filtering by account leaves the badge alone. Sample conversations appear in the app’s unread totals but never affect the icon or send alerts.

Rocket waits for sorting, then alerts you to new unread Priority mail. Tap the alert to open the conversation. Reading, archiving or snoozing it clears the alert. Older mail can change the count without sending a banner.

Tap the mailbox title and open **Settings → Inbox & Appearance**. Tap **Priority notifications** to change badges, sounds and previews in iOS Settings. If alerts are quiet, check Focus and make sure **Check automatically** is on.

## Background checks

Turn on **Check automatically** in Rocket and **Background App Refresh** in **iOS Settings → General**. Rocket checks when you open it, retries offline checks when the network returns and asks for time to finish a check if you switch apps. [iOS chooses when to run scheduled checks](https://developer.apple.com/documentation/backgroundtasks/choosing-background-strategies-for-your-app). There’s no push relay. Open **Settings → Accounts** and tap an address to see **Last background check**, including the time and whether the device was locked.

**Check mail while locked** starts off for every account. Turn it on in that account’s settings if you want scheduled downloads with the screen locked. After the first unlock following a restart, Rocket can access the account’s existing Google credential with all granted permissions, the address and sync progress while locked. The saved inbox, drafts, notes and AI keys keep their existing protection.

While locked, Rocket only reads Gmail. Each check can download up to eight new conversations per account into [protected files](../../SECURITY.md#iphone-and-ipad). When Rocket can run after unlock, it verifies the account and sync position, updates the inbox, applies sorting and handles alerts. Remaining conversations continue on the next sync. Turning off the switch, pausing the account or turning off automatic checks restores unlock-only access.

## Triage and AI summaries

Tap the mailbox title and open **Settings**. Use **Triage** to choose which messages appear in Priority. Use **AI Summaries** to catch up on a conversation.

If you [share automatic Priority from your Mac](../../docs/CONNECTIONS.md#share-automatic-priority-from-your-mac), Rocket reuses the result for the same Gmail message. A new reply or a message that arrives before its Mac result uses the method you choose here. Choose **Local rules** to leave AI sorting to the Mac.

<p align="center">
  <img src="Screenshots/triage.webp" width="31%" alt="Local rules has the only checkmark in a list of five ways to sort new mail.">
  <img src="Screenshots/gemini.webp" width="31%" alt="Gemini Decision 2 offers Google sign-in and API key setup. Use for new mail is disabled until setup is complete.">
  <img src="Screenshots/summary.webp" width="31%" alt="A simulated summary of Anna’s request appears above the original messages in November invoice.">
</p>

- **Triage** shows one checkmark under **Sort new mail with**. Start with **Local rules** or tap **Apple Intelligence** on a supported device. For a cloud service, open its row, connect it, tap **Use for new mail** and review what you’ll share. Going back or cancelling keeps the current choice. Select **Local rules** to stop cloud sorting while keeping saved connections.
- **Gemini Decision 2** supports a separate [Google Cloud sign-in](../../docs/GOOGLE.md#iphone-and-ipad) or an AI Studio key. OpenAI and Jev use keys. Testing sends a fictional message and may incur charges. Sharing excerpts of eligible new mail requires separate consent across syncing accounts. Sorting older mail requires an explicit batch. You can stop a batch in progress.
- **AI Summaries** is off by default. Choose **On Request** to tap **Summarize** in a conversation. **Automatic** prepares summaries for visible Priority conversations and longer threads you open. Turn off **Show preview** to show just the heading. Tap the heading to read or copy the full summary. Apple Intelligence uses up to ten recent messages on the device. Team discussions, private notes, attachments and drafts stay out.

The screenshots use fictional mail, an example project ID and a simulated summary.

## Build and test

The Xcode project compiles [RocketCore](../../Sources/RocketCore) as a static library and shares [mail, identity, sync, delivery and search code](../Shared) with the Mac app. The SwiftUI views, system sign-in, lifecycle and language model adapters live under [Rocket](Rocket). The Mac app continues to build through Swift Package Manager.

```sh
xcodebuild -project Apps/iOS/Rocket.xcodeproj -scheme Rocket-iOS \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -parallel-testing-enabled NO test
xcodebuild -project Apps/iOS/Rocket.xcodeproj -scheme Rocket-iOS \
  -destination 'generic/platform=iOS' -configuration Release \
  CODE_SIGNING_ALLOWED=NO build
```

Run these from the repository root. Substitute any installed iPhone simulator running iOS 26 or later. The tests use fictional mail and stubbed service responses. They do not require a live account.

See the [mail designs](../../docs/ios/MOCKUPS.md) and [settings designs](../../docs/ios/SETTINGS.md).
