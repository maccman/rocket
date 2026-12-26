# Rocket for Mac

[![Download Rocket for Mac](../../docs/download-mac.svg)](https://rocket.app/download)

[Mac guide](../../docs/GUIDE.md) · [Release notes](https://github.com/maccman/rocket/releases/latest)

Rocket runs on macOS 26 or later. Open [Rocket.xcworkspace](../../Rocket.xcworkspace) and choose **Rocket** on **My Mac** to work on the desktop executable. Use the [build script](../../scripts/build-app.sh) for a complete app bundle with the icon, menus, resources and frameworks.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../../docs/readme/inbox-dark.webp">
    <img src="../../docs/readme/inbox.webp" alt="Rocket’s Priority inbox beside a team conversation with Maya about a trail guide cover. Her sunrise photo appears inline above the reply box.">
  </picture>
</p>

Open a thread and reply right below the latest message. Rocket folds away signatures and quoted text. Press **⌘Return** to send or **⇧⌘Return** to send and archive. Your reply appears immediately, with five seconds to click **Undo**.

**Priority** starts with up to 12 conversations that need your attention. Press **⇧P** to add or remove a thread. [Rocket learns from your choices](../../docs/TRIAGE.md#priority-learning). **All** shows every active thread, newest first.

## Try it without signing in

[Download Rocket](https://rocket.app/download), drag it into Applications and choose **Try the sample inbox**.

Open **November invoice**. Anna wants to change the company name but keep the invoice number. Read Finance’s **Team only** message, then click **Review suggested reply**. Edit the draft and choose **Simulate send** to see your reply in the thread without emailing anyone.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../../docs/readme/reply-dark.webp">
    <img src="../../docs/readme/reply.webp" alt="Anna’s question, a team message and a private note appear above a suggested reply addressed to Anna with two people on Bcc.">
  </picture>
</p>

With Gmail connected, **Team** sends a separate email. Your **Reply** to Anna leaves out the team discussion. Maya and Finance [get a copy on Bcc](../../docs/CONVERSATIONS.md#who-gets-a-copy) because Anna hasn’t seen their addresses in this thread. To reply just to Anna, expand the recipients and choose **Sender only**.

## Connect Gmail

1. Click **Get started** on the welcome screen or **Connect Gmail** in the sample inbox.
2. Choose **Copy instructions** for a browser agent or **Set up manually**. The [setup guide](../../docs/GOOGLE.md#connect-a-personal-gmail-account) walks you through creating Desktop app credentials and enabling the Gmail and People APIs.
3. Drop the JSON file from Google Cloud into Rocket. Keep it out of chat.
4. Click **Sign in with Google** and choose the account that created the credentials.

Repeat setup for each address in **Settings → Connections → Add Gmail Account**. Hold **Option** to see which account received each message. Rocket replies from that account.

## Find older mail

Rocket loads the 20 newest conversations in your Gmail inbox plus every starred conversation there. It then syncs the last 30 days of Inbox and Sent in the background.

**⌘F** searches synced mail on your Mac. Select a match to jump to that message, or choose [Search Gmail](../../docs/CONNECTIONS.md#gmail-search) to look further back. With [semantic search](../../docs/GUIDE.md#search-by-meaning) enabled, “shipping status” can find a message that says “out for delivery.”

## What stays on your Mac

Rocket connects directly to Gmail without a separate Rocket account. Your Mac stores synced mail and drafts in plain text. Keychain holds your credentials. Archive, Reopen, read status, pins, snoozes and manual Priority choices [sync through Gmail](../../docs/CONNECTIONS.md#what-syncs-through-gmail). Snoozing hides a conversation in Rocket and leaves it in Gmail’s Inbox. In **Settings → Triage**, you can [share automatic Priority results with iPhone and iPad](../../docs/CONNECTIONS.md#share-automatic-priority-from-your-mac) for each Gmail account.

AI is optional. Apple Intelligence can summarize conversations on your Mac. [Cloud sorting](../../docs/TRIAGE.md#choose-how-to-sort) sends message excerpts to the provider you choose. [Claude Code and Codex](../../docs/CONNECTIONS.md#claude-code-and-codex) can suggest replies and may share mail with their providers. Only you can send.

[Privacy and security](../../SECURITY.md) · [Connect an agent](../../docs/GUIDE.md#connect-an-agent) · [Keyboard shortcuts](../../docs/GUIDE.md#keyboard-shortcuts)

## Build from source

With Xcode 26 and Swift 6.2 or later, run these commands from the repository root.

```sh
./scripts/build-app.sh release
open build/Rocket.app
```

Local builds have automatic updates turned off. Use [Rocket Preview](../../CONTRIBUTING.md#local-preview) for a separate development inbox.
