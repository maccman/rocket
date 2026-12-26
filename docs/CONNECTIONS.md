# Connecting your accounts

Open **Settings → Connections** with ⌘4. The Settings window opens alongside the inbox. Rocket checks each Gmail account against its mailbox profile before saving its credentials in Keychain. A successful import does not establish write access. If a send fails, check the original conversation before retrying.

The multi-account version starts with a fresh local inbox. Reconnect your accounts in **Settings → Connections**. Earlier inbox files remain on disk. Local drafts, notes and settings from those files are not imported.

## Gmail

1. Choose **Add Gmail Account**. The same guide opens on first launch. For [Google OAuth credentials](GOOGLE.md#connect-a-personal-gmail-account), choose **Copy instructions** for a browser agent or **Set up manually**. If you already have the Desktop app JSON, choose **I have a JSON file**.
2. Import the JSON directly into Rocket. Check the Google Cloud project, then choose **Sign in with Google** and use the account that created the Personal project.
3. Review access to Gmail and your profile. Contacts and Other contacts are optional, read-only permissions for names, photos and address suggestions. To change them later, choose **Manage → Reconnect**. The browser redirects to an ephemeral loopback port. Rocket checks the state value and uses PKCE.

Each Personal project works with one Google account. For another mailbox, repeat the guide using that account in Google Cloud. If your Mac already has a configured OAuth client, **Use saved OAuth credentials** lets you use it where supported. You can also enter a client ID and secret or a temporary access token under **Advanced**. A temporary token cannot refresh itself.

Mail from both accounts appears together. Use **View → Filter → Gmail account** to narrow the list or search results. Press ⌘R to refresh all active accounts. Each account’s **Manage** menu lets you sync, pause, reconnect or disconnect that address independently.

To refresh a connection, choose **Manage → Reconnect → Use Keychain credentials**. Rocket looks up the OAuth client saved for that mailbox. Review it, then sign in again with the same Google account. Reconnecting preserves import progress. If Keychain has no client for this address, choose a Desktop app JSON file or select **Get new OAuth credentials**.

Hold **⌥ Option** in the combined list to see each Gmail account’s domain in place of the date. For accounts that share a domain, Rocket shows the username or, if needed, the address. Hover over an avatar to check the full address. When you reply, **From** shows which account will send the message.

With **Settings → General → Check for messages → Automatically**, Rocket checks Gmail every 10 seconds while active and every minute while running in the background. It also checks when you open Rocket, return to it or wake your Mac. A paused account, a retry delay or a scheduled import batch keeps its own timing.

Choose **Manually** to check only on request. On upgrade, manual sync stays manual and fixed intervals become **Automatically**.

Each mailbox starts with [mailbox access and new mail agents](MCP.md#run-an-agent-on-new-mail) off. Set permissions for each address in **Settings → Agents → Mailbox access**.

The **Gmail** choice in **Settings → Triage** applies to all syncing accounts. If you already use a cloud or CLI provider for Gmail, it will receive excerpts of new incoming mail from any account you add.

Rocket opens the local inbox before reading credentials. If macOS requires Keychain approval, choose **Allow Access** in the inbox or press ⌘R for **Sync Now**. You can continue reading local conversations while sync waits.

### What syncs through Gmail

Connect the same Gmail account on your Mac, iPhone or iPad. Each device checks Gmail directly and picks up changes on its next sync. There’s no separate Rocket account or sync server.

- **Archive** and **Send & Archive** remove the messages from Gmail’s Inbox and leave them in **All Mail**. Archiving leaves their read status alone. **Undo** or **Reopen** restores the messages Rocket archived. Rocket also follows moves in Gmail. A conversation stays in Inbox while any message still has the `INBOX` label.
- **Read status** follows Gmail’s `UNREAD` label. Opening an unread conversation or reading a new reply in the active window marks those messages read. **Mark as Unread** marks the latest incoming message. Changes apply to the messages you saw, so a reply that arrives while you’re offline keeps its own status. Opening a Search result leaves Gmail unchanged.
- **Pin to Priority** uses `Rocket/Pinned` across replies. **Mark as Priority** and **Not Priority** use `Rocket/Priority` and `Rocket/Not Priority` on the current message. The next reply gets a fresh review. Rocket creates each [Gmail label](https://developers.google.com/workspace/gmail/api/guides/labels) the first time you need it and hides it from Gmail’s lists by default. Existing local choices stay on that device until you change them.
- **Snooze** moves an Inbox conversation and its replies to **Later** in Rocket. Gmail keeps its Inbox, read and star labels. Changing the time, choosing **Unsnooze** or using **Undo** syncs the same way. An archive in Gmail takes precedence over a snooze.
- **Stars** in Gmail bring an Inbox conversation into Priority unless you’ve marked it **Not Priority**. A pin takes precedence. Gmail’s Important label alone doesn’t qualify.

Rocket saves pending changes on this device and retries them on sync. Resume a paused account or use **Sync Now** if you check mail manually. Reconnect older read/send-only accounts to allow changes. Disconnecting removes any unsynced changes for that account. Earlier archives and moves made by sorting rules or agents stay on this device.

Rocket stores the return time in a hidden Gmail label such as `Rocket/Snoozed/2026-12-26T170000Z` (17:00 UTC). Conversations due at the same instant reuse a label. Each device shows the local time. Once it has synced the snooze, it can return the conversation to Rocket’s Inbox unread even offline, or when you next open the app. This reminder leaves Gmail’s read status alone. Later snoozes let Rocket clean up hidden timestamp labels it created on that device once they are at least a day past due. Snoozes made before this update stay local until rescheduled.

### Share automatic Priority from your Mac

On the Mac that sorts your mail, open **Settings → Triage → Share automatic Priority with iPhone and iPad**. Turn on the Gmail account you also use on the phone or tablet. This starts off for each account. Rocket shares eligible decisions already made on recent mail and new decisions as they finish. It uses the seven-day Priority window.

The Mac adds `Rocket/Auto Priority` or `Rocket/Auto Other` to the latest incoming message. These labels are hidden in Gmail’s lists by default. Anyone with mailbox access can see or change them. Turning off sharing stops future uploads and leaves existing labels in Gmail. Paused accounts wait for you to resume sync. If you check manually, choose **Sync Now** after sorting finishes.

On its next sync, the iPhone or iPad uses that result and skips another AI review of the same message. A new reply needs its own decision. If the phone checks before the Mac finishes, it uses your selected sorting method. Choose **Local rules** on the phone to leave AI review to the Mac. A late result can stop work in progress but cannot retract an excerpt already sent.

Manual choices still take priority. Drafts, private notes, agent tags, rules, learned examples, scores and categories stay on each device. The two views can differ in order and local filtering. Choose **All** to compare active conversations.

### Initial download

When you connect a Gmail account, Rocket downloads the 20 newest Inbox conversations across all categories and Inbox conversations with stars, pins, manual Priority choices or active snoozes, regardless of age. Each conversation includes the full thread.

Rocket then downloads missing conversations from the last 30 days of Inbox and Sent, newest first. Existing accounts start this one-time import on their next sync. Inbox mail appears in **All** and Sent-only conversations appear in Search. With Gmail triage enabled for Apple Intelligence or d3, each batch joins the local review queue. Outstanding requests from the last seven days can appear in Priority. You can also pin a conversation in **All** to put it in Priority. Importing older mail won’t trigger cloud triage or automatic drafting.

Each batch checks for new mail, sent messages and changes before downloading older conversations. Starring an older Inbox conversation in Gmail brings it into Priority, even if it was only available in Search. Rocket saves progress on this Mac and continues in batches of up to eight conversations. If Google limits the import, Rocket retries after a delay. Reconnecting keeps your place. In manual mode, use **Continue Import** or **Sync Now** for each batch. The sidebar shows import progress separately from AI review.

### Gmail search

Press **⌘K** and choose **All**, or press **⌘F**. Type an address like `anna@example.org` to search conversations on this Mac. To look beyond synced mail, check the address or account count beside **Search Gmail** and click it or press **⇧⌘F**. This sends the current query to Gmail. You can also use Gmail operators such as `from:anna@example.org before:2025/01/01`. Gmail can match a sender [anywhere in the conversation](https://developers.google.com/workspace/gmail/api/guides/threads).

Use **View → Filter → Gmail account** to limit the search to one address. Otherwise Rocket searches the active Gmail accounts with available access. Paused accounts and accounts awaiting Keychain permission are skipped. Clear incompatible filters such as a local category to see **Search Gmail**. The account picker at the bottom controls bulk imports only.

The sidebar shows up to eight Gmail matches per account at a time, followed by any additional local matches. Use **More** beside Gmail to keep looking. A cloud marks a conversation you haven’t downloaded. Opening it saves the full thread in local search and leaves Gmail’s read status alone. Search never starts triage or automatic drafting. Local results remain available offline. Choose **Retry** for failed accounts or **Local only** to drop the Gmail results. Editing the query starts a fresh local search.

### Import earlier mail

To go further back, press ⌘F, select the account at the bottom of Search and choose **Load Earlier Mail**. Review the dates and confirm. Each confirmation goes back another 30 days from the earliest window already covered. Rocket searches Inbox and Sent and normally skips conversations already on this Mac. This import keeps your search terms on this Mac. These additional imports stay in Search and out of unread counts and AI triage until you move a conversation to Inbox, star it in the Gmail Inbox or receive a reply.

If [Gmail’s sync history](https://developers.google.com/workspace/gmail/api/guides/sync) expires, Rocket rechecks the last 30 days of Inbox, stars and Rocket labels. It verifies missing conversations before removing them from Inbox. For older gaps or missed sent mail, use **Load Earlier Mail** to search backwards from the recovery point. Rocket also refreshes matching conversations on this Mac to recover missed replies.

### Sending mail

Compose with ⌘N. The sender defaults to the first connected Gmail account or the one selected in the current account filter. Use the address at the top of the composer to change it. Replies and saved reply drafts stay with the account that received the conversation. Use simple email addresses or @handles separated by commas. Rocket sends from the connected primary address. It uses the name set for that address in Gmail’s **Send mail as** settings, then your Google profile name if the setting is blank. If neither name is available, the sender is just your email address. Check the recipients and attachment names in the editor. After you click **Send**, you have five seconds to click **Undo** in the toolbar notification and edit the draft before Rocket submits it to Gmail. Reply All includes visible To and Cc recipients and excludes your primary address. Check aliases manually. View plain text or a text rendering of HTML. New drafts and attachment copies stay on this Mac. The outgoing file limit is 18 MB combined. Encrypted content, complex address formats and remote Gmail drafts should be handled in Gmail.

Everyone who receives the email can see the names in **To**, including any nicknames you saved. Rocket checks **People** first, then the sending account’s saved Google Contacts. For replies, it can also use a name from authenticated mail sent by that address in the same thread. If it can’t find a name, it sends the address alone. **Cc** and **Bcc** use addresses alone.

**To** and **Cc** suggest people you’ve emailed from the selected account. Each send counts once per visible recipient and carries half as much weight every 30 days. Start typing to also find authenticated senders, even if you never replied. Typing `Sam Lee` finds `sam.lee@example.org` even when the email has no display name.

In **New Message**, type at least two characters to include matches from mail synced to this Mac from your other Gmail accounts. Each of those matches shows its mailbox. Click a match or use the arrow keys and Return to choose it. Check **From** before sending. It stays on the account you selected. Replies search only the current mailbox. Archived conversations and earlier mail you imported count in both cases.

If a delivery is uncertain, use **Drafts → Check Sent**. Rocket checks for matching sent messages. Inspect Sent in Gmail before retrying if a match is missing. Gmail can accept a message before it becomes searchable. A negative check keeps the delivery locked. **Review Again** warns of a possible duplicate and reopens the draft for review. It never resends automatically. Disconnecting Gmail also removes its local drafts and delivery records.

**People** stores local handles. The directory menu imports or exports a JSON array like the one below. Choose Human, Agent, Role or Group for each entry. Duplicate handles are rejected. Review address changes before sending and only import directories you trust.

```json
[
  {"name":"Finance","handle":"cfo","email":"finance@example.org","kind":"Agent"},
  {"name":"Marketing","handle":"cmo","email":"marketing@example.org","kind":"Human"}
]
```

See Google’s [desktop flow](https://developers.google.com/identity/protocols/oauth2/native-app) and [thread guide](https://developers.google.com/workspace/gmail/api/guides/threads).

## Claude Code and Codex

Install [Claude Code](https://code.claude.com/docs/en/quickstart) or [Codex CLI](https://developers.openai.com/codex/cli/) and sign in from Terminal. Check that `claude --help` or `codex exec --help` runs. Recent versions with the options used by [Agent.swift](../Sources/RocketCore/macOS/Agent.swift) are required. Choose your **Default assistant** under **Settings → Agents → Writing preferences**. Under **Agents → Advanced**, expand a tool to choose its executable in Finder or enter an absolute path. Choose **Use Automatic Detection** to clear an override. Automatic detection prefers the copy of Codex inside ChatGPT when installed. Detection checks for a binary only. To use a signed-in CLI for priority and categories, choose it separately in [Settings → Triage](TRIAGE.md).

Manual requests include up to 20 recent messages and your writing preferences. The writing menu can include your current draft when revising it.

For automatic suggestions, [run an agent on new mail](MCP.md#run-an-agent-on-new-mail) for each Gmail mailbox you choose. Existing hooks keep their settings. The retired priority drafting switch grants no access and starts no agent.

The new mail agent uses **Writing preferences** when suggesting a reply. Its conversation context excludes unsent drafts, team discussions and private notes. Turn on **Match my writing style** to include excerpts of up to three recent direct replies you sent to that person from the same mailbox. The agent can use them as examples of tone. Style matching and new mail agents start off. Your CLI may contact its model provider and use your plan or API quota.

## Disconnecting

Choose **Manage → Pause Sync** to keep data and stop automatic imports. **Resume Sync** checks for updates. Temporary failures retry with backoff when polling is enabled. Reconnect if access expires.

Choose **Manage → Disconnect and Remove Data** to remove a credential, local imports, pending drafts, private notes and sorting rules associated with that account. Other Gmail accounts keep their own messages and settings. Copy any drafts and notes you want to keep first. Revoke the app or token in the provider’s own settings to terminate authorization there.

## Conversation photos

Rocket checks for a custom photo set in **People → … → Choose Photo**, then a unique Apple Contacts match if authorized, then your own Google profile or a saved Google contact. It can also match photos by email address in Google’s **Other contacts**. Rocket uses **Other contacts** only for photos. Someone listed there can also appear in suggestions through your mail history. Google may have no photo for a sender.

For an existing connection, choose **Settings → Connections → Gmail → Manage → Reconnect** and allow Other contacts. Rocket refreshes Google contacts when you connect or open the app. Use **Manage → Refresh Contacts** to refresh manually.

Official releases ask for Apple Contacts access when you connect your first account. If you already have an account, the request can appear when you first open the upgraded app. Rocket only asks if macOS has no previous decision. Change access in **System Settings → Privacy & Security → Contacts**. If you previously turned off Apple Contacts photos in Rocket, that choice still applies even when macOS allows access. Local builds, Preview and sample-only inboxes skip Apple Contacts. Google Contacts permissions are separate.

Rocket automatically looks up BIMI logos for incoming Gmail messages that pass DMARC and have no contact photo. Messages imported before this feature need their headers refreshed by Gmail sync before they qualify. This lookup can reveal the sender domain and request time to outside services. See [privacy and limitations](../SECURITY.md#brand-logos). Rocket shows initials when a logo is unavailable.

## Reading attachments

Gmail sync reads message text and attachment information. It makes no separate attachment download calls. [Gmail message parts](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages.attachments) can contain the file itself. Rocket keeps those bytes with the message when present.

Opening a conversation lets Rocket fetch visible photos and PDFs up to 8 MB each from Gmail to generate thumbnails. It waits briefly as you scroll and limits concurrent automatic downloads to three. Other files download when you preview, drag, save or reattach them, or forward the email. Forwarding includes the visible files from the latest external email. Review the list before sending. Rocket never loads web images embedded in HTML mail. Detected signature logos and tracking pixels are omitted from the gallery. Use **Email details** to inspect them on an external message.

- Click a file or press **Space** when it has keyboard focus to open Quick Look.
- Drag to Finder or hover and use the download arrow. Right-click also offers **Save As…** and **Attach to New Message…**. Choose **Save All…** to save the visible files together. Rocket numbers duplicate filenames to preserve existing files.
- Downloaded preview files share a 100 MB session cache. Files larger than the cache require **Save As…**. A saved copy remains in the location you chose after the cache is cleared.
