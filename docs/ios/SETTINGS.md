# Settings on iPhone

These 21 design studies cover the four Mac settings tabs, the sample inbox and the decisions that need a separate screen on a phone. The people, keys and sync states are fictional. See also [the mail screens](MOCKUPS.md).

## Settings, Inbox & Appearance, Search

![The settings list with two accounts, appearance and inbox controls, and a local semantic search example](settings.webp)

Open Settings from the mailbox menu. Put accounts first so a paused connection or sign-in problem is visible immediately. Keep appearance and message density together. Explain search by meaning with a result that lacks the exact keywords. Removing the index leaves the original messages searchable.

## Connect, manage and disconnect Gmail

![Google consent overview, Maya’s connection and the disconnect confirmation](accounts.webp)

Start sign-in in a system browser session using an iOS OAuth client. Contacts are optional. Pausing keeps downloaded mail and drafts. Disconnecting names the account and explains exactly which local data will go away.

## Writing and reply style

![On-device writing, a reply style editor and the fallback when Apple Intelligence is unavailable](writing.webp)

Select text in the composer for the system’s Writing Tools. Request a reply in context, then review its text and recipients before sending. Keep instructions and the choice to use prior replies under Reply Style. If the model is unavailable, leave the editor fully usable. Never switch writing to a remote assistant automatically.

## AI Summaries

The implemented app has a separate **AI Summaries** page. Start with **Off**, offer **On Request** for a single conversation, and let people choose whether to show a preview in **Automatic** mode. Use Apple Intelligence on the device. Open the full summary in a sheet so the latest reply stays in place.

## Triage, rules and priority

![Sorting controls, rules for one account, and a new rule that archives studio receipts](sorting.webp)

Local rules work from the start. A rule targets one mailbox and matches a sender or a phrase. Show the destination before saving it. Keep personal priority feedback separate from these explicit rules.

## Choosing a provider and sorting existing mail

![On-device and API choices, a fictional key test and an optional pass over older conversations](providers.webp)

The [implemented Triage screen](../../Apps/iOS/README.md#triage-and-ai-summaries) lists Local rules, Apple Intelligence, Gemini Decision 2, OpenAI and Jev together. One checkmark shows the method for new mail. Opening a cloud option leaves the current choice in place. Gemini supports Google Cloud sign-in and an AI Studio key. Testing a connection sends a fictional message. Choose **Use for new mail** and confirm before sharing eligible messages. Reviewing existing conversations is a separate action, with a small batch first and a way to stop.

## Privacy, sample mail and About

![App switcher privacy and device contacts, a sample inbox walkthrough, and About Rocket](privacy.webp)

Keep device contacts distinct from Google contacts. Explain where mail, credentials and search queries go. Sample messages and simulated sends stay separate from real accounts. Put the guide, source and support links together under About.

## Learning and confirmation

![Priority feedback totals, permission to share excerpts with Gemini, and a sample reset warning](consent.webp)

Show the provider, scope across accounts, data shared and possible charges before enabling cloud sorting. Explain what survives each reset. Preserve connected mailboxes and drafts when resetting the sample.

## What changes from the Mac

| Mac control | iOS design |
| --- | --- |
| General, sidebar background and scheduled refresh | System appearance, a small inbox tint, previews and row density. Pull to refresh. **Sync this account** includes automatic checks and iOS Background App Refresh while locked. Manage [Priority alerts and the app badge](../../Apps/iOS/README.md#badges-and-priority-alerts) in system settings. |
| Search model download | Use the device’s English language model when available. Keep keyword search available independently. |
| Sparkle updates | Leave installation and updates to iOS. |
| Connections and desktop credentials file | Configure the iOS client once at build time. Use Google sign-in and manage each mailbox in its own view. Show the last [background check](../../Apps/iOS/README.md#background-checks) and explain the extra access before opting in to locked downloads. |
| Default writing assistant and cleanup command | On-device summaries, subjects and reply suggestions. Edit selected text with iOS Writing Tools. |
| Mailbox access, skills, agent notifications and Advanced | Omit shell commands, executable paths, local agent servers, skill installation and unattended mailbox hooks. No companion Mac or remote command relay is required. |
| Triage engines and model files | Automatically reuse [Priority results from the Mac](../CONNECTIONS.md#share-automatic-priority-from-your-mac). Start with rules for other mail. Offer Apple Intelligence on supported devices and direct, opt-in API connections. Use a separate system sign-in for Gemini with an editable Google Cloud project ID. Leave desktop tools and local model downloads on the Mac. |
| Sample Inbox | Show, hide or reset samples alongside Settings. Confirm deletion separately. |
