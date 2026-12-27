# Rocket user guide

[Download for Mac](https://rocket.app/download) · [Connect Gmail](CONNECTIONS.md) · [Keyboard shortcuts](#keyboard-shortcuts) · [Privacy and security](../SECURITY.md)

- [Try the sample inbox](#try-the-sample-inbox)
- [Connect your accounts](#connect-your-accounts)
- [Find a conversation](#find-a-conversation)
- [Read and reply](#read-and-reply)
- [Write a new message](#write-a-new-message)
- [Sort your inbox](#sort-your-inbox)
- [Use a writing assistant](#use-a-writing-assistant)
- [Connect an agent](#connect-an-agent)
- [Update Rocket](#update-rocket)

## Try the sample inbox

Drag Rocket into Applications, open it and choose **Try the sample inbox**. Click **Connect Gmail** when you’re ready. If you already connected Gmail, choose **Help → Sample Inbox** and turn on **Show sample inbox**. **Reset Samples** restores the original examples and replaces your edits to them.

1. Open **November invoice**. In **Team**, ask Maya to check the company name on the PDF. Click **Simulate send**, then **Undo** in the notification at the top of the window within five seconds to keep editing.
2. Choose **Reply**. Review the suggested reply, then edit or dismiss it. Click Anna’s name to check the recipients or switch to **Sender Only**. Both sample replies stay on your Mac.
3. Open **Marketing budget** and expand the requests. Choose **Resolve** beside **Estimate the impact on runway** and enter a sample outcome. Marketing’s question stays open.

[How team discussions and customer replies travel over Gmail](CONVERSATIONS.md)

## Connect your accounts

Choose **Get started** or press **⌘4** and choose **Add Gmail Account**. The guide helps you [create Google OAuth credentials](GOOGLE.md#connect-a-personal-gmail-account) with a browser agent or by hand. Download the Desktop app JSON from Google Cloud, import it into Rocket and sign in with the same account. Connecting your first account hides the samples.

On first launch, continue to **Priority** to choose Apple Intelligence, the optional d3 download or local rules. For d3, select **Download model**, then **Use d3 when ready** to continue setup while Rocket downloads the model. Viewing download progress leaves your sorting preferences unchanged.

You can skip the assistant step. Setting up writing tools checks your CLI sign-in, links the Rocket command and installs the **rocket-inbox** skill. **Suggest replies to new mail** requires a separate mailbox choice and approval. **Show agent notifications** controls whether reports appear in the inbox and whether unread Priority reports count toward the Dock badge. Reports still arrive and remain available through Search and the agent report filter.

**Finish later** saves your place. Use the inbox reminder or **Help → Set Up Rocket** to return. If you leave during Google sign-in, import the JSON again when you come back.

Repeat for each additional address. Rocket starts with the 20 newest Inbox conversations and all starred Inbox conversations. It then downloads the last 30 days of Inbox and Sent in the background, checking for new mail and changes before each batch. The inbox shows mail from all connected accounts. Use **View → Filter → Gmail account** to see one address. Choose the sender at the top of a new message. Replies use the account that owns the thread.

By default, Rocket checks Gmail every 10 seconds while active, every minute in the background and as soon as you return or wake your Mac. Use **⌘R** to refresh immediately. Temporary failures retry with increasing delays. Open **Settings → Connections → Manage** to reconnect or pause a mailbox without losing local work. New messages can reopen a closed thread. Local edits and snoozes survive refreshes.

Rocket keeps a local history even if a message disappears from Gmail. Archive, Reopen, read status, pins, snoozes and manual Priority choices [sync through Gmail](CONNECTIONS.md#what-syncs-through-gmail) across Mac, iPhone and iPad. Your Mac also [shares automatic Priority decisions](CONNECTIONS.md#share-automatic-priority-from-your-mac) with iPhone and iPad. Snoozing hides a conversation in Rocket and leaves it in Gmail’s Inbox.

Team discussions and shared requests travel by email. Each teammate sees the messages their own account received or sent. [How Rocket combines the threads](CONVERSATIONS.md#how-the-timeline-is-assembled)

### Dock badge and Priority alerts

The Dock badge counts unread **Priority** conversations across all accounts, including those beyond the first 12. Switching views or filtering by account doesn’t change the count. A linked team discussion counts once with its conversation. The **Priority** and **All** tabs show unread totals in the unfiltered inbox. Sample messages count only inside the app.

Choose **Allow** when macOS asks about notifications. Keep the inbox window open, including in the background. Rocket waits for sorting to finish before alerting you to new unread Gmail messages in **Priority**. Click a banner to open the conversation. Importing older mail or moving a conversation into Priority can change the count without sending an alert.

Check **Settings → General → Priority notifications** in Rocket to see whether alerts and the badge are enabled. To change banners, sounds, previews or the badge, open **System Settings → Notifications → Rocket**. If alerts are quiet, check Focus and make sure **Check for messages** in Rocket is set to **Automatically**. [Set up notifications on iPhone and iPad](../Apps/iOS/README.md#badges-and-priority-alerts).

## Find a conversation

To find older mail, press **⌘K** with **All** selected or **⌘F** and type a sender’s address or a phrase. Typing searches this Mac. In **⌘F**, select an excerpt to jump to that message. Use **⌘G** and **⇧⌘G** to move between matching messages in the conversation. **J** and **K** move between conversations. Choose **Search Gmail** (⇧⌘F) to send the query to the indicated Gmail accounts. Open a result to keep that conversation in local search. To import another 30 days, use **Load Earlier Mail** in ⌘F. [How Gmail search works](CONNECTIONS.md#gmail-search)

### Search by meaning

Choose **Settings → General → Semantic search → Download & Enable**. Rocket downloads and verifies MiniLM (25 MB). Keyword search works throughout. Turning semantic search off keeps the model and index. To delete both, click the info button and choose **Remove Model**.

Try **shipping status** in the sample inbox with **⌘F** or **⌘K**. Rocket can find Parcel Post’s delivery message even though those words don’t appear in it. Word matches come first. **Related** results use an English model that runs offline on this Mac. Open one to jump to the relevant message. Related results fill in as Rocket indexes your conversations in the background.

### Browse the inbox

- In **Inbox**, choose **Priority** for a shortlist of up to 12 conversations, or **All** for every active conversation, newest first. For Gmail, choose **Not Priority** or **Mark as Priority** (⇧P) to [teach Rocket](TRIAGE.md#priority-learning) what belongs there. **Pin to Priority** keeps a conversation at the top across replies. Priority includes recent direct mail from teammates and agent decisions and alerts.
- In **Priority**, open **View options** in the sidebar to sort by **Importance** or **Most recent**. Rocket remembers your sort order and your choice of **Priority** or **All** on this Mac.
- Press **E** to archive a conversation in Rocket and Gmail, or **⌘Z** to undo. Archived conversations leave both inbox views and stay searchable. Click the **Inbox** heading to open **Archive**, **Later**, **Hidden** and other mailboxes.
- Press **⌘K** and search for Anna. Press **Tab** for actions such as **Discuss with Team**, or **Return** to open the conversation. To search your full local history, click the magnifying glass in the sidebar or press **⌘F**. The search field opens above the reading pane. Use **View options** in the sidebar toolbar to filter by account, source, category, unread status or agent reports. Use **View → Layout** to change the row layout or hide previews.
- Click the sidebar button or press **⌃⌘S** to switch between the full list and avatars. **View → Sidebar → Automatic** switches to avatars below 1,000 points. Search temporarily expands the list without changing your saved layout. The **Go** menu includes Promotions, Later and Hidden.
- The sidebar is transparent by default. To add a tint, go to **Settings → General → Sidebar background**, choose **Gradient**, and click the color swatch. Rocket remembers your color when you switch back to **Transparent**.

## Read and reply

Conversations open at the bottom unless you open a search match. In threads with six or more messages, Rocket shows the latest three and any earlier unread messages. Select **earlier messages** to read back from the beginning. Search results and conversations with an inline draft include the full history. Click the recipients beside a sender to check addresses. The composer starts on the most recent incoming email unless the last message was a team post. External replies default to **Reply All**. Click the reply arrow on an earlier email to answer that message instead.

Rocket folds recognized signatures and quoted replies. Click the recipients next to the sender’s name and choose **Show Original** to read the full email without losing your place. **Copy Full Message** and search include the original. Replies between quoted lines stay visible.

When someone adds a note above a forwarded email, Rocket keeps the note visible. Click **Show forwarded message** to read the rest in place. A forward with no note stays open unless it repeats a visible email. Only then can Rocket group likely copies of attachments by filename, type and size without downloading them.

If you enable summaries, **AI Summary** at the top of a conversation leads with the latest email. Longer exchanges can include up to four points covering decisions, deadlines and open questions. Click the heading to hide or show the summary, or right-click to copy it. Rocket includes email marked **Direct to you**. Team discussions, drafts and attachments stay out of the summary. Choose **On Request** in **Settings → General → AI Summaries** for a **Summarize** button on Macs with Apple Intelligence.

Click an attachment or focus it and press **Space** for Quick Look. Drag it to Finder, choose **Save As…** or use **Save All…** for several files. Right-click a file and choose **Attach to New Message…** to send a copy. Photos and PDF pages load as you scroll. [How attachments are downloaded](CONNECTIONS.md#reading-attachments)

### Reply to a message

Press **R** to reply or **T** to write to your team. Check the recipients before you send. [How to switch between a customer reply and a team discussion](CONVERSATIONS.md#write-to-the-right-audience)

Your message appears in the conversation immediately. Rocket holds it on this Mac for five seconds. Click **Undo** in the **Message sent** notification to resume editing. Dismissing the notification leaves the send scheduled. Closing the main window or quitting during the countdown leaves an unsent draft. Rocket keeps local drafts and uncertain deliveries in **Drafts**. Choose **Check Sent** before attempting to send again. [Gmail setup and directory format](CONNECTIONS.md)

## Write a new message

Press **⌘N** or click the rightmost sidebar button to start a fresh message. Earlier drafts stay in **Drafts** (⌘5). Choose a recent contact, type an email address or search by @handle.

If you have multiple Gmail accounts, click a sending address at the top or press **⌃Tab** and **⌃⇧Tab** to cycle through them.

Click **×** on the active draft in the sidebar to discard it. Click **Undo** to restore it. To keep the draft for later, switch conversations or press **Esc** (twice if you’re editing a field).

In **To** or **Cc**, press **Return** after an address or choose a suggestion, then keep typing to add more people. You can also type or paste addresses separated by commas, semicolons, spaces or line breaks. Click an address to edit it or **×** to remove it. When the field after the last address is empty, press **Delete** to edit that address or **Return** to start writing.

Type your message at the bottom. After you pause, Apple Intelligence suggests a subject on this Mac. It updates as you edit the message. Click the suggestion to edit it or use **+** to add your own subject, Cc or attachments. Clear your subject to resume suggestions.

If you send before the suggestion appears or Apple Intelligence is unavailable, Rocket uses the first line or the filename for an attachment-only message. While a suggestion is pending, hover over Send to check the current subject. Check the recipients and files, then click the up arrow or press **⌘Return**.

### Attach files

Drop files from Finder onto Rocket’s window or Dock icon to start an unaddressed message. If a message editor is open, the files go into that draft. To attach files to a specific reply or Team discussion, drop them directly on its reply box and check the highlighted destination.

In the editor, click the paperclip, press **⇧⌘A**, or paste copied files or a screenshot with **⌘V**. Click a file to preview it, drag it to Finder to save a copy or use **×** to remove it. Rocket saves a copy with the draft. You can send just the files and use the suggested filename as the subject.

Attach up to 18 MB per message. To send a folder, compress it in Finder and attach the ZIP file.

### People and addresses

Choose **Go → People** to open the contact book. Press **⌘F** to find a name, handle, email address or contact type. Select a contact to copy their email address, edit their details or start a message. The profile shows up to three recent conversations from synced mail across accounts. Open one and press **Esc** to return to the profile.

In **To** and **Cc**, Rocket ranks people you’ve emailed from the selected account by how often and how recently you wrote to them. Type a name or address to find people who’ve emailed you, too. **New Message** also searches mail synced from your other Gmail accounts and shows which account each match came from. Choosing a recipient leaves **From** unchanged. Google Contacts supplies additional names, photos and address suggestions. Allow read-only **Other contacts** access for photos of people you’ve emailed but haven’t saved. If you’re already connected, choose **Gmail → Manage → Reconnect** to grant the new permission.

Set a custom photo in **People**. Official releases ask macOS for permission to match Apple Contacts photos once you have a connected account. Rocket respects earlier opt-outs. Local and Preview builds skip Apple Contacts. Rocket automatically checks for [BIMI brand logos](CONNECTIONS.md#conversation-photos) when a Gmail sender has no photo. The [Google setup guide](GOOGLE.md) covers desktop clients for developers.

### Requests and deadlines

Select text and choose **More → Add request** to give each recipient a separate question and due date. Expand the requests in the conversation to review replies. Choose **Resolve** to share the outcome with the original recipients. Anyone can answer with ordinary email. [Try a two-owner request](REQUESTS.md)

Use **More → Suggest requests** to extract questions from a draft with Claude Code or Codex. Check the owners and dates before adding them.

## Sort your inbox

- **Newsletters, Updates and Promotions.** Press **⌘7** for newsletters and digests, **⌘8** for receipts and account notices, or **⌘9** for cold pitches and marketing campaigns. These lists use [AI triage and local delivery hints](TRIAGE.md#how-rocket-sorts-gmail) and show the newest mail first. Choose **Move to Inbox** to take a conversation out of a list.
- **Triage.** Gmail starts in the inbox unless a rule, an assigned request or your own activity takes precedence. AI can flag work and important updates. Gmail labels, list headers and unsubscribe links help sort the initial view. Open a thread to see the reason. Create a phrase rule under the ••• menu, or use a sender rule for a connected account. The most recent matching rule wins. Manage rules in **Settings → Triage**.
- **Previews and summaries.** The full list shows the sender, subject and a single line from the latest message. Choose **View → Layout → Compact** for shorter rows. Summaries are off by default. Choose **Automatic** in **Settings → General → AI Summaries** to prepare summaries on this Mac for visible Priority conversations and longer threads you open.
- **Snooze.** Click the clock on a conversation or in the reader. Choose a preset or **Pick Date & Time…**. In **Go → Later**, the conversations due back soonest appear first. Use the clock again to change the time or choose **Unsnooze**. The conversation and its replies stay in **Later** until the chosen time. Once synced, each device can return it to Rocket’s Inbox unread, even offline. If Rocket is closed, it returns the next time you open the app.

### Automatic triage

Rocket keeps new Gmail in **All** during AI review. Open **Go → Promotions** for pitches and offers. **Go → Hidden** keeps conversations you hide, messages hidden by rules and other filtered updates. Search includes both mailboxes. Choose **Move to Inbox** to bring one back. Sorting leaves your Gmail mailbox unchanged.

Gmail AI triage moves clear sales, recruiting, partnership and fundraising pitches from unfamiliar senders to **Promotions**, even when they ask for a reply. Rocket checks contacts and sent mail available on this Mac. An unfamiliar sender alone is never enough.

New installs offer **Gemini Decision 2** under **Settings → Triage**. Rocket keeps sorting locally until you connect a provider and enable individual sources. With [Google sign-in](GOOGLE.md#gemini-decision-2), your Google Cloud project pays for decisions. You can also select **API key** and enter a [Google AI Studio key](https://aistudio.google.com/apikey). Use a paid project for private messages. Switching from d3 unloads the model and turns off all sources.

Other cloud options include **Jev · API Key** ([TypeSafe AI](https://docs.typesafe.ai/introduction/quickstart)), **OpenAI Decisions · API Key**, **Codex CLI · ChatGPT** and **Claude Code**. For enabled sources, cloud providers receive the source type, subject and an excerpt of the latest message. They can hide high-confidence, low-risk automated mail.

To sort with the system model, choose **Settings → Triage → Sort with → Apple Intelligence**. Click **Test** to try a fictional message, then enable the sources you want. Classification runs on this Mac without an API key. With Gmail enabled, Rocket catches up on eligible mail from the last 30 days at launch and as each batch syncs. Imported requests from the past seven days can appear in Priority if they still need a reply or action. If the model is unavailable, Rocket keeps local sorting.

For private sorting with d3 on Apple silicon, choose **Settings → Triage → Sort with → On-device AI · d3**. Click **Download Model** (3.7 GB), try **Test**, then enable **Gmail** or another source. The model runs on this Mac and reviews eligible incoming Gmail messages from the last 30 days at launch and as they sync for Inbox, Newsletters, Updates and Promotions when Gmail is enabled. No API key or separate app is needed.

Rocket shows incoming items immediately. With cloud triage enabled for Gmail, Rocket sends excerpts of new mail from all syncing accounts, including accounts you add later. It skips recognized passcodes and excludes attachment contents. If Gmail triage is paused after an upgrade, turn **Gmail** back on in **Settings → Triage** to allow the wider scope. To have a cloud provider sort older mail, choose [Settings → Triage → Triage Existing Mail](TRIAGE.md#sort-mail-already-in-rocket) and confirm the newest 25 or all eligible conversations. If the provider fails, Rocket keeps local sorting. [Setup, privacy and timing](TRIAGE.md)

## Use a writing assistant

Claude Code and Codex may send messages to a cloud provider. [What Rocket includes in a drafting request](CONNECTIONS.md#claude-code-and-codex)

- **Clean up a draft.** Click the sparkles in the composer to edit your text with Codex CLI. Click the undo arrow to restore the original. Edit the prompt in **Settings → Agents → Clean Up**.
- **Review suggested replies.** [Run an agent on new mail](MCP.md#run-an-agent-on-new-mail) to get automatic suggestions in the Gmail reply composer. Set your tone and optional style matching in **Settings → Agents → Writing preferences**. Only you can send.
- **Hand off a thread.** Use the ••• menu to share or export the imported conversation and current reply as Markdown. Private notes stay out of this export.

## Connect an agent

To receive [reports and notifications](#notifications-from-local-agents), you can leave mailbox access off. To let an agent read mail, start with the sample inbox.

Open **Settings → Agents**, choose Codex or Claude Code and click **Install CLI & Skill**. Rocket links its command at `~/.local/bin/rocket` and installs [rocket-inbox](../Resources/Skills/rocket-inbox/SKILL.md) for that agent. Start a new session. For another agent, use **Manage Skills** to install the CLI and choose a custom skills folder.

Try **Mailbox access → Try with Samples** and ask about Anna’s November invoice. You can also check it directly in Terminal.

```sh
"$HOME/.local/bin/rocket" accounts
"$HOME/.local/bin/rocket" inbox --account samples
"$HOME/.local/bin/rocket" read sample-support --account samples
```

Installation leaves mailbox access unchanged. For apps that require MCP, open **Settings → Agents → Advanced → Local MCP server**. The CLI works without registering an MCP server.

Every mailbox starts off. Select **Read only** or **Read and update** for each mailbox you want to share. All processes running as your Mac user share this access while the inbox window is open. Updates allow searchable tags, private notes, local archive and editable reply suggestions. Only you can send.

[People](MCP.md#manage-local-contacts) uses the highest permission across active connected mailboxes. **Read only** includes contacts and team membership. **Read and update** lets agents change both. Sample access leaves People private. Try `rocket contacts search "Lee"` or `rocket contacts --help`. Google and Apple address books stay unchanged.

To [run an agent on new mail](MCP.md#run-an-agent-on-new-mail), choose **Read and update** for a Gmail mailbox, then select Codex, Claude Code or Antigravity in the same settings. Add instructions for that mailbox, such as “Use my billing skill and leave a private note if an invoice needs review.” Each sync groups new mail by mailbox and starts one agent run per batch of up to 10 conversations. Each run uses a temporary MCP connection, even if you skip CLI and MCP setup. It stays off until you choose an agent. To let your agent check a knowledge base before suggesting replies, [choose additional MCP servers for that mailbox](MCP.md#give-a-mailbox-access-to-other-mcp-servers). Each selection starts with read-only tools.

[Connect a client and try the sample inbox](MCP.md)

For a teammate agent, sync `rocket-mail` under **Settings → Agents → Manage Skills**. Its runner needs a separate mailbox. [Agent mailbox setup and pilot checklist](AGENT-MAIL.md)

### Notifications from local agents

Open **Settings → Agents → Manage Skills** in the app that should receive reports. If the CLI is missing, choose **Install CLI**. Then select Claude Code, Codex or a custom folder and click **Sync Reports**. Check the link with **Agents → Advanced → Test Delivery**. Use `rocket-notify` for results and decisions or `rocket-scheduled-report` for recurring jobs. Install `rocket-inbox` and `rocket-mail` separately if needed.

```sh
"$HOME/.local/bin/rocket" notify --attention fyi "Release checks passed" "All 24 tests passed."
"$HOME/.local/bin/rocket" notify --attention action "Wait for QA?" "I recommend waiting. Reply in the Release 43 task in Codex."
```

By default, FYIs appear in **All** and action requests also appear in **Priority**. Omit `--attention` to allow optional AI triage. Local reports are one-way. Use an addressed email request for a conversation that needs a reply in Rocket.

Open **All** and use **View options → Agent reports only** to see every active report. Only unread reports visible in **Priority** count toward the Dock badge. Messages queue while Rocket is closed.

[Set up a scheduled task, prevent duplicate posts and resync stale skills](AGENT-NOTIFICATIONS.md)

## Keyboard shortcuts

Press **?** or **⌘/** for the shortcut guide. Use **J** or **K** to select a conversation, or open one. Press **Esc** to leave a text field before using single keys. These actions work in search results too.

| Keys | Action |
| --- | --- |
| E | Archive and advance to the next conversation, or reopen an archived one |
| ⌘Z or Z | Cancel a pending send or undo the last local action |
| U / ⇧I / ⇧U | Toggle read status / mark read / mark unread |
| L / ⇧L | Snooze until tomorrow at 9 AM and advance to the next conversation / pick a date and time |
| H / I | Hide / move back to Inbox |
| P | Pin or unpin in Priority |
| ⇧P | Mark a Gmail conversation as Priority or remove it from Priority |
| C or ⌘N | New message |
| ⌃Tab / ⌃⇧Tab | Next / previous sending address in New Message |
| R / A / T | Reply / edit recipients for the latest incoming email / focus team chat |
| F | Forward the latest external email and its visible attachments in a new, unaddressed draft. |
| V | Open the full Gmail reply editor or continue a saved reply |
| Esc | Leave the text field and keep your draft open. Press again to close the editor or go back. |
| ⇧⌘T / ⇧⌘C / ⇧⌘B | Edit To, Cc or Bcc inline. Tab and Shift-Tab move between rows. |
| ⇧⌘A / ⇧⌘C | Attach files to a message or reply / focus Cc in New Message or the full reply editor |
| Return | Start a new line in the message body, or accept a highlighted @mention |
| ⌘Return | Send email or simulate a sample reply |
| ⇧⌘Return | Send & Archive. Undo during the countdown cancels both actions. |
| ↑ ↓ or K J | Move through the current list |
| Hold ⌥ Option | Show Gmail accounts in place of dates in a combined inbox or search |
| O or Return / Esc | Open / leave a thread or field, or clear list filters |
| ⌘[ / ⌘] | Back / forward |
| ⌘K / Tab | Open Quick Lookup / show actions for a conversation |
| / or ⌘F | Search local conversations |
| ⌘G / ⇧⌘G | Next / previous matching message in the open search result |
| ⇧⌘F | Send the current search to Gmail from Search or Quick Lookup → All |
| ⌃⌘S / ⌘R | Toggle the avatar sidebar / sync |
| ⌘1 / ⌘2 / ⌘3 | Priority / All / Archive |
| ⌘4 / ⌘5 | Connections / Drafts |
| ⌘7 / ⌘8 / ⌘9 | Newsletters / Updates / Promotions |
| ⌘, | Settings |

Press **⌘Z** repeatedly to undo up to 30 recent actions in this session. This includes moves, snoozes, read status, pins, Priority corrections, discarded drafts and contact changes.

For five seconds after Send, **⌘Z** cancels the send from the empty message field. Once you start typing the next message, **⌘Z** undoes text edits. You can still click **Undo** in the toolbar notification during those five seconds.

Read shortcuts update Gmail. Opening an unread conversation in Inbox marks it read. Opening a Search result leaves Gmail unchanged.

## Update Rocket

Choose **Rocket → Check for Updates…** to check now. Official releases are signed and notarized. They use Sparkle to check every 12 hours while Rocket is running and can install updates when you quit. Change these settings in **Settings → General**.
