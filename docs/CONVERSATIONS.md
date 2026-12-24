# One conversation, two audiences

Open **November invoice** in the sample inbox to try switching between chat and email in one composer. Use **Help → Sample Inbox → Reset Samples** if your samples predate this layout. Resetting replaces your sample edits.

## Connect a mailbox

Open **Settings → Connections** or press **⌘4** to connect Gmail. Rocket sends from the connected primary address. For a support inbox use the Gmail account that owns that address. This version does not send as an alias.

In **People**, add a colleague or agent, verify the exact email address and select **On my team**. Imported contacts require an explicit selection. A shared domain alone never adds a person. Group contacts cannot be chosen for team posts. Check who can read any role address or mailbox before adding it.

## Reading a conversation

Conversations open at the bottom with the latest message above the composer. Scroll up to the **New messages** divider to see where unread messages start. When you search for a sender’s email address, Rocket takes you to their last matching message.

Rocket clears the sidebar dot when a new reply stays in view briefly in the active window. Replies stay unread while you’re in another app or reading further up the thread. Rocket keeps your place until you scroll down or click the new-message button to catch up. Press **⇧U** to mark the conversation unread for later. Read status [syncs through Gmail](CONNECTIONS.md#what-syncs-through-gmail). Opening a Search result leaves Gmail unchanged.

Private agent notes appear in chronological order alongside emails and team messages. If you reply after a note marked **Only you**, your reply appears below it as soon as the **Undo** countdown starts. The note stays private.

Each email starts with the sender, recipients and time. Rocket highlights changes to the audience. Click the recipient names to check the full addresses. Teammates’ chat messages appear on the left and yours appear on the right. Consecutive messages from the same person can share a name and avatar when the audience stays the same. Hover over the reply arrow beside the timestamp to see the recipient’s name.

After a group exchange, a colleague on your work domain may reply or forward a note just to you. Rocket highlights that email in green and labels it **Direct to you** when Gmail authenticates the sender and your mailbox is the only visible recipient. Click the label to check the addresses. Normal email reply rules still apply. Only approved teammates can participate in a locked **Team only** discussion.

Rocket shortens long links next to descriptive text to show the destination domain. Hover over a link to see its full address or right-click and choose **Copy Link**. Search still finds text inside the full address. To copy the original email with all its links, right-click the message and choose **Copy Full Message**.

Use **earlier messages** to expand long threads. Click **Show forwarded message** below the sender’s note to read the full forward in place, even when the original email is in another thread.

In a **Team only** discussion, Rocket shows the last two emails in a forward above your teammate’s note. Click the count of earlier messages to read the rest. If Rocket can’t tell who wrote each part, use **Show forwarded message** below the note instead. People quoted in the forward don’t join the discussion or receive your replies.

To see a folded signature or quoted reply, click the recipients beside the sender’s name (for example, **to you**) and choose **Show Original**. Choose **Done** to return to the same spot. The same popover offers **Copy Full Message**. You can also right-click a folded email for both actions.

When Gmail provides both plain text and HTML, Rocket keeps the plain text and checks the HTML for a marked signature. It folds the matching lines in the reading copy. Search and **Copy Full Message** still include the signature. Older messages can pick up this change the next time Gmail supplies the full thread.

The sidebar shows a snippet of the latest message, including team posts and your own replies. To hide snippets, turn off **Show Previews** in the **View** menu.

Summaries start off. In **Settings → General → AI Summaries**, choose **On Request** to show a **Summarize** button or **Automatic** to let Apple Intelligence prepare summaries on this Mac for conversations visible in Priority. When you open a conversation, Rocket shows the summary immediately if it's ready and still matches the messages. Otherwise, the open conversation gets priority. Rocket keeps summaries in memory until you quit or they drop out of the cache.

**AI Summary** starts with the latest update or question. A simple exchange may need only one sentence. Longer threads can show up to four points covering who agreed to what, any conditions or deadlines, and what’s still open. Click the heading to collapse or expand it. Use **Copy Summary** to copy all the points. Turn off **Start expanded** in General if you prefer to open the summary yourself.

Rocket uses excerpts from the latest email and up to nine earlier emails. **External email** means team discussions are excluded. **Includes direct email** means the conversation also contains mail marked **Direct to you**. Team discussions, private notes, drafts and attachments always stay out. Check the original messages before acting. Rocket never inserts a summary into your reply.

In Automatic mode, Rocket leaves standalone messages of 60 characters or fewer for you to summarize on request. Choosing **Off** hides the controls, cancels pending work and clears the summary cache.

## Write to the right audience

The composer opens on the latest incoming email. If you started the conversation and nobody has replied yet, you can keep writing to the recipients of your last sent email. If the last activity was a team post, the composer opens in **Team**. Conversations without teammates show just the email composer.

- Choose **Reply** or **Team** to switch audiences. Each has its own draft. A dot marks a draft on the other side of the switch. Outside a text field, press **R** to reply to the latest incoming email or **T** to write to the team.
- To answer an earlier email, click its reply arrow or the pencil on a saved draft. Choose **Reply to latest** to return. Each email keeps its own reply text.
- Replies start with the recipient rows collapsed. Click **To**, **Cc** or **Bcc** to edit that row, or press **⇧⌘T**, **⇧⌘C** or **⇧⌘B**. Outside a text field, **A** opens the recipients for the latest incoming message.
- Type a name, email address or @handle, or paste a list of addresses. Use ↑ and ↓ to select a suggestion and Return to add it. Tab and Shift-Tab move between fields. Escape clears an unfinished edit, then returns to the message.
- Drag a recipient between rows or click a name to edit the address or move it. Click × to remove someone. Click the undo arrow to reverse a change. **Sender only** drops all copies, including Bcc. **Restore group** brings the previous list back while you’re editing the same reply.
- Address edits apply to this reply. Use **Team** to change who gets team messages and default copies on future replies.
- **Team** keeps your selection or the participants from the latest team discussion. For a new discussion, Rocket preselects approved teammates on the latest email’s To and Cc lines and includes the sender if authenticated and on your team. Click the names to change who receives the separate team email. It contains only what you write.
- Type `@` in a message to find someone by name or handle. The list starts with people in the conversation and recent contacts. Check the address, then click a suggestion or use the arrow keys and press Return or Tab. Escape closes the list. Choosing a suggestion adds the recipient and shows their handle in blue while you write and in the thread after you send. The email itself stays plain text. Pasting text into the message body never adds recipients.
- Mentioning a teammate adds them to the conversation team unless you’ve customized this reply’s recipients. In that case the mention applies only to this draft. Choosing **Switch to external** moves the current Team draft to email. The people you choose receive the text you’re writing, without past messages or notes. Any existing customer draft stays separate. In an email reply, new external recipients go on Cc.
- Check the recipients before sending. Editing the handle in the text doesn’t remove the recipient. Click the × next to an added external address to remove it, or edit the conversation team from the recipient list. Everyone who receives the email can read the handles in the message body.
- Click the up arrow or press **⌘Return**. Your reply slides into the thread and you can start typing the next message immediately. Send becomes available again when delivery finishes.
- Rocket waits five seconds before sending. Click **Undo** in the toolbar notification or press **Z** outside a text field to restore the original draft and recipients. The notification stays at the top when you switch conversations. In narrow windows it appears just below the toolbar. If you’ve started another message, Undo saves that draft separately in **Drafts** without recipients.
- Drop files on the reply box, click the paperclip or paste a file or screenshot. A Team draft keeps its own attachments. Remove them before switching that message to an external recipient.
- For a separate reply draft, choose **Open Full Email Editor** in the conversation menu. That editor keeps a separate draft once you make changes. Press Escape to close an untouched reply without saving a draft.

### Clean up a draft

Hover over the sparkles in the composer to see **Clean Up**. Click once to edit the draft with Codex CLI. Click again while it runs to cancel, or keep typing to discard the pending edit. When the revised text appears, click **Undo Cleanup** before making further edits to restore your original wording. Review the message before sending.

Clean Up always uses Codex, even when your default assistant is Claude. Install Codex CLI and sign in with `codex login` in Terminal. Change the prompt or choose **Restore Default** in **Settings → Agents → Clean Up**. An empty prompt uses the default. You can specify the Codex executable in **Agents → Advanced**.

### Review a suggested reply

When you [run an agent on new mail](MCP.md#run-an-agent-on-new-mail), the agent reviews eligible incoming Gmail messages automatically. If a reply is warranted and the agent has enough information, its suggestion appears in the reply composer. Opening a conversation does not start a new review.

Set the tone in **Settings → Agents → Writing preferences**. With style matching on, the agent may also see excerpts from up to three recent replies you sent directly to this person from the same account.

From **Team**, click **Review suggested reply** to switch audiences. You can edit, dismiss or send the suggestion. Editing the recipients saves the visible suggestion as an editable draft. A new message invalidates a pending suggestion. Sending always requires your action.

Rocket saves drafts locally. Incoming mail cannot change the target while you write. If the recipient list changes, check the new addresses before sending. Rocket verifies the message and addresses again before sending. An unclear recipient list or a different Reply-To address requires checking the original in Gmail. If delivery is uncertain, open **Drafts → Check Sent** before retrying.

### Who gets a copy

New external replies default to **Reply All**. The sender goes on **To**. Other external addresses from that email’s To and Cc go on **Cc** once each. Rocket excludes your connected mailbox address. Other aliases can still appear.

The composer also copies the teammates selected for this conversation. Until you choose them, Rocket uses the latest linked team discussion and approved teammates on the email you’re answering. A teammate goes on **Cc** only if every external recipient has already seen that address in From, To or Cc in this conversation. Otherwise, Rocket uses **Bcc**. Private team posts and ambiguous headers never establish visibility.

[Gmail delivers to To, Cc and Bcc](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/send). A blind recipient can [reveal their own address by replying to all](https://www.rfc-editor.org/rfc/rfc5322.html#section-5).

## How the timeline is assembled

The first team post starts a separate email with a distinct subject. Its `X-Rocket-Team-V1` header carries the SHA-256 digest of a customer email’s Message-ID. The link header identifies the conversation and grants no permissions. Team replies use only team mail as their parent. A customer reply references only the chosen customer message. The composer never copies a thread transcript, files, private notes or another draft into a reply.

Rocket joins the threads locally when it finds a unique matching conversation in that mailbox. It checks the visible addresses of each team email against the account and approved team list. Incoming team mail must also pass the app’s Gmail domain authentication check. This check cannot prove who controls a mailbox. Ambiguous links, missing headers, unknown participants and mismatched accounts can leave a discussion as a separate thread.

Each teammate sees only the emails their own account received or sent. A teammate with only the team email can participate without receiving the customer’s conversation. Rocket has no central copy, organization-wide roster or shared read status.

## Coordinating replies

With teammates selected and a blank team composer, **I’ll reply** fills in a short team note. Send it through the usual team flow. Rocket displays the latest volunteer until the next customer exchange. Only recognized team messages count. This indication is advisory and can arrive late. If a new team message arrives during the countdown, Rocket stops the customer reply and keeps the draft even if the recipients stayed the same.

## Shared requests

Expand [requests](REQUESTS.md) at the top of the conversation to see owners, due dates, replies and outcomes. Archiving leaves these details in the thread.
