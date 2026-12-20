<h1 align="center"><img src="docs/icon.png" width="88" alt=""><br>Rocket</h1>

<p align="center">
  <strong>Email that feels like chat.</strong> All your Gmail accounts in one native Mac app.
</p>

<p align="center">
  <a href="https://rocket.app/download"><img src="docs/download-mac.svg" width="200" alt="Download Rocket for Mac"></a><br>
  macOS 26+ · Apple silicon · Free · <a href="LICENSE">MIT&nbsp;license</a>
</p>

[![Rocket inbox illustration. Maya asks which print to hang at the show, and you reply just below her photos.](docs/rocket-inbox.png)](https://rocket.app/#demo)

<p align="center">
  <a href="https://rocket.app/#demo">Try the demo</a> ·
  <a href="docs/GUIDE.md">User guide</a> ·
  <a href="https://github.com/maccman/rocket/releases/latest">Release notes</a>
</p>

Conversations open at the latest message, with signatures and quoted replies folded away. Type your answer underneath and press **⌘Return**. Your reply appears in the thread immediately. You have five seconds to click **Undo** in the notification at the top of the window.

**Priority** picks out conversations that need your attention. Press **⇧P** to add or remove a thread. [Rocket learns from your choices](docs/TRIAGE.md#priority-learning). Switch to **All** to see every active conversation, newest first.

## Try it without an account

[Download Rocket](https://rocket.app/download), drag it into Applications and open **November invoice** in the sample inbox. Anna needs the invoice reissued under Pine Studio LLC. Can she keep the original invoice number?

Choose **Team** to check with Finance, then switch to **Reply** to answer Anna. Try **Simulate send** to see your reply in the thread without emailing anyone.

When you use Gmail, Rocket sends the [team discussion](docs/CONVERSATIONS.md) as a separate email and keeps it out of your reply to the customer.

## Connect Gmail

1. Click **Get started** on first launch, or choose **Settings → Connections → Add Gmail Account**.
2. Choose **Copy instructions** for a browser agent or **Set up manually**. Both paths help you [create Google OAuth credentials](docs/GOOGLE.md#connect-a-personal-gmail-account) for a Desktop app.
3. Download the JSON file from Google Cloud and import it directly into Rocket. Keep it out of chat.
4. Click **Sign in with Google** and choose the account that created the credentials. Repeat for each Gmail account.

With multiple accounts, hold **Option** in the inbox to see which address received each message. Rocket replies from the same account.

Rocket imports starred Inbox conversations and the last 30 days of Inbox and Sent. Press **⌘F** to search locally or choose [Search Gmail](docs/CONNECTIONS.md#gmail-search) for older mail.

Can’t remember the exact words? Turn on [semantic search](docs/GUIDE.md#search-by-meaning) and try “shipping status” to find an email that says “out for delivery.”

## Where your mail goes

Rocket connects directly to Gmail without a separate Rocket account. Your Mac stores synced messages and drafts in plain text, and Keychain holds your credentials. Archiving and snoozing in Rocket leave your Gmail inbox unchanged.

AI is optional. Apple Intelligence can summarize threads on your Mac. If you ask [Claude Code or Codex](docs/CONNECTIONS.md#claude-code-and-codex) for a draft, the tool may share messages with its provider. You decide what to send.

[Privacy and security](SECURITY.md) · [Keyboard shortcuts](docs/GUIDE.md#keyboard-shortcuts) · [Agent integrations](docs/GUIDE.md#connect-an-agent)

## Build from source

With Xcode 26 and Swift 6.2 or later, run these commands from the repository root.

```sh
./scripts/build-app.sh release
open build/Rocket.app
```

Local builds have automatic updates turned off. For a separate development inbox, use [Rocket Preview](CONTRIBUTING.md#local-preview).

[Contributing](CONTRIBUTING.md) · [Report a bug](https://github.com/maccman/rocket/issues) · [Credits](THIRD_PARTY.md) · [MIT license](LICENSE)
