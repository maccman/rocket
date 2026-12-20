# Connect a local agent to Rocket

An agent running on your Mac can check customer conversations, add a private update, tag or archive a conversation in Rocket and suggest a reply. You choose when to send. Rocket can start an agent on new Gmail deliveries. For scheduled checks, keep the schedule, polling cursor and any follow-up list in your agent.

## Connect on your Mac

1. Open the packaged Rocket app and keep the inbox window open. It can stay in the background.
2. Choose **Settings → Agents**. Select Codex or Claude Code and click **Install CLI & Skill**. This links `~/.local/bin/rocket` to the command inside this app and installs [rocket-inbox](../Resources/Skills/rocket-inbox/SKILL.md) in `~/.agents/skills` or `~/.claude/skills` respectively. Repeat for your other agent if needed. For another destination, use **Manage Skills → Install CLI** if needed, then **Other folder** and install `rocket-inbox`.
3. Start a new session. With all mailboxes off, choose **Try with Samples**. This gives local processes read-only access to fictional messages. Ask what should change on Anna’s November invoice and what should stay the same. Look for Pine Studio LLC and the original invoice number. **Help → Sample Inbox → Reset Samples** replaces sample threads and edits if the invoice is missing.
4. Under **Agents → Mailbox access**, click a mailbox and choose **Read only** or **Read and update**. Choose **Off** to revoke access. Pausing sync suspends access. Disconnecting a mailbox clears its grant. The highest access level across active connected mailboxes also applies to [People and team membership](#manage-local-contacts). CLI and MCP clients share these permissions. Any local process running as you can use them.

Installation leaves mailbox grants, reporting skills, schedules and MCP registrations unchanged. Rocket asks before replacing a skill and backs up the old copy. If the command already points to another copy of Rocket, review **Manage Skills → Relink CLI…**. This link also handles notification delivery. Rocket and Rocket Preview have separate inboxes. If your MCP client points to a different copy, specify which connection to use before reviewing mail. Rocket leaves unrelated files alone.

## Use the inbox CLI

The installed command needs permission to run and reach Rocket’s local socket. No MCP client setup is required. Use the full path even if your agent has a minimal `PATH`. These examples work after **Try with Samples**.

```sh
"$HOME/.local/bin/rocket" accounts
"$HOME/.local/bin/rocket" inbox --account samples
"$HOME/.local/bin/rocket" read sample-support --account samples
```

Inbox commands print JSON to stdout. `--json` is optional. On error, check stderr and the nonzero exit status. If the command cannot connect, check the app copy, open inbox window, mailbox permissions and agent sandbox. The command never opens the mail database or initiates a network sync.

| Command | Options |
| --- | --- |
| `accounts` | Lists enabled mailboxes and the effective `contacts_access` level for [People](#manage-local-contacts) |
| `inbox --account ACCOUNT` | Pass `--cursor CURSOR` to continue the change feed across all folders, including Archive |
| `read ID --account ACCOUNT` | Pass `--before MESSAGE` for older messages |
| `update ID` | Combine `--note TEXT`, `--suggested-reply TEXT`, `--add-tag TAG`, `--remove-tag TAG` and `--archive` within the [update rules](#one-local-update) |
| `note ID TEXT`, `suggest ID TEXT`, `archive ID` | Shortcuts for a single change |

Every conversation change requires `--account ACCOUNT --version VERSION --operation-id KEY`. Use the version from the latest read and a unique key per intended change. On an uncertain save, retry with the same key and payload. A stale version requires a fresh read. Use `-` for one text field to keep the content out of process arguments. For example, with **Read and update** on Samples, replace `VERSION_FROM_READ` with the value returned above.

```sh
printf '%s' 'Check the PDF before replying.' | "$HOME/.local/bin/rocket" update sample-support --account samples --version VERSION_FROM_READ --operation-id invoice-note-1 --add-tag billing --note -
```

The [same pagination, privacy and retry rules](#tools) apply over both interfaces. Only you can send.

## Manage local contacts

**People** is a local directory shared by all mailboxes. While the inbox window is open, MCP and `rocket contacts` use the highest permission you’ve granted to an active connected mailbox in **Settings → Agents → Mailbox access**.

- **Read only** lets agents list and search contacts, including team membership.
- **Read and update** on any connected, unpaused mailbox also lets agents add, edit and remove contacts and change team membership.
- With all connected mailboxes off or paused, agents have no access to People. The sample inbox grants no access to real contacts.

Any process running as you can use these permissions. They also apply to existing mailbox grants. The temporary MCP connection for new mail has no contact tools. Contact tools exclude Google and Apple address books, photos and suggestions from mail history. If a draft uses an @handle, replace it with the exact address before changing where that handle points.

| MCP tool | Arguments | Result |
| --- | --- | --- |
| `list_contacts` | Optional `cursor` | Up to 50 contacts ordered by handle |
| `search_contacts` | `query`, optional `cursor` | Matching names, handles, addresses or kinds |
| `upsert_contact` | Create with `handle`, `name`, `email` and optional `kind` and `on_team`. Edit with `handle`, `version` and the fields to change, including `new_handle` for a rename. | `created` or `updated` and the saved `contact` |
| `delete_contact` | `handle`, `version` | `deleted` and the removed handle |

List and search return `contacts` with `name`, `handle`, `email`, `kind`, `on_team` and `version`. When `has_more` is true, repeat the same request with the returned `cursor`. Kinds are `Human` (default), `Agent`, `Role` and `Group`. Handles are case-insensitive and accept an optional leading `@`.

To add or remove a teammate, pass a boolean `on_team` in MCP or `--on-team true` or `--on-team false` in the CLI. Check the exact address first. Membership applies to all non-group contacts with that address. It stays with the address when you rename a handle and does not transfer to a new address unless you explicitly add it. Removing the last eligible contact for an address removes it from the team.

Choose **Settings → Agents → Manage Skills → Install CLI** or use the bundled command at `/Applications/Rocket.app/Contents/Resources/rocket`. Commands print JSON on success and report errors on stderr with a nonzero exit status.

```sh
rocket contacts list
rocket contacts search "Lee"
rocket contacts upsert lee --name "Lee West" --email lee@example.org
rocket contacts upsert lee --version "$version" --new-handle lee-west --kind Agent --on-team true
rocket contacts delete lee-west --version "$latest_version"
```

For the edit, set `version` to the version returned by the create or a fresh search. For deletion, set `latest_version` to the version returned by the edit. Omitting a version only works for a new handle. If a save times out or the version is stale, search again before proceeding. Press **⌘Z** in Rocket to undo a change.

## Optional MCP setup

For a client that uses MCP, open **Settings → Agents → Advanced → Local MCP server** and select the app. Manual setup is available in the same section. Registration leaves permissions unchanged. With a mailbox enabled, **Test Server** checks the bundled server and local permissions. Open the client's setup to check its registration.

If ChatGPT Desktop or Codex still lists only Daybreak, add Rocket in that setup sheet. The two servers connect to separate inboxes. You can keep Daybreak installed. Start a new session and ask the client to call `list_accounts` on **Rocket**.

| App | Setup and removal |
| --- | --- |
| [Claude Desktop](https://support.claude.com/en/articles/10949351-getting-started-with-local-mcp-servers-on-claude-desktop) | Choose **Open Claude** and approve the extension. Rocket builds a local, unsigned `.mcpb` for this copy of the app. Managed devices may restrict extensions. Manage or remove it in Claude’s extension settings. |
| [ChatGPT Desktop and Codex](https://learn.chatgpt.com/docs/extend/mcp) | Choose **Add to ChatGPT Desktop** or **Add to Codex**. Both use the Codex user settings on this Mac. Rocket can use the CLI inside ChatGPT. Restart the server if prompted. |
| [Claude Code](https://code.claude.com/docs/en/mcp) | Choose **Add to Claude Code**. This adds a user-scoped server for all projects. Start a new session. |
| [Cursor](https://cursor.com/docs/context/mcp/install-links) and [VS Code](https://code.visualstudio.com/api/extension-guides/ai/mcp) | Open the editor and confirm its installation prompt. Use the editor’s MCP settings to check or remove the server. |

For ChatGPT Desktop, Codex and Claude Code, opening the setup sheet checks your user registration. **Check Again** refreshes it. **Repair Registration** points an existing Rocket command at this copy of the app. **Remove** deletes the registration after confirmation. Rocket leaves conflicting or customized entries for you to review in the client. You can set a CLI path under **Command-line tools**. For Claude Desktop and the editors, repeat setup if you move Rocket and verify the path in the client.

This setup works with local apps. Claude and ChatGPT on the web require a separate remote connection. Rocket does not expose a public endpoint.

### Optional MCP client instructions

The optional [rocket-inbox](../Resources/Skills/rocket-inbox/SKILL.md) skill explains how to review customer conversations, make approved local changes and track progress between runs. You can use MCP without installing a skill.

- In the ChatGPT Desktop or Codex setup sheet, choose **Install Skill** for Codex (`~/.agents/skills`). In Claude Code setup, the same button uses `~/.claude/skills`. Start a new session after installing.
- For Claude Desktop, Cursor, VS Code or manual setup, choose **Copy Instructions**. Paste the instructions into your chat with the task. They specify the connected MCP server even if the CLI points to another copy. For a client with its own skills folder, choose **Settings → Agents → Manage Skills → Other folder** and install `rocket-inbox` there.
- To update an existing copy, choose **Resync Skill…** in setup or **Resync…** next to `rocket-inbox` in **Settings → Agents → Manage Skills**. Review the destination before replacing a local copy. Rocket backs up the original under **Show Backups**.

Installing a skill leaves MCP registration, mailbox access and schedules unchanged. **Sync Reports** manages [one-way notifications](AGENT-NOTIFICATIONS.md) separately. Use [rocket-mail](AGENT-MAIL.md) only for an agent with its own dedicated mailbox.

## Run an agent on new mail

1. Install and sign in to [Codex](https://developers.openai.com/codex/cli/), [Claude Code](https://code.claude.com/docs/en/cli-reference) or the [Antigravity CLI](https://antigravity.google/docs/cli/headless/) (`agy`). Check **Settings → Agents → Advanced → Command-line tools** if Rocket doesn't find the executable.
2. Keep the packaged app’s inbox window open. Under **Settings → Agents → Mailbox access**, click your Gmail address and choose **Read and update**. If sync is paused, choose **Settings → Connections → Manage → Resume Sync**. This mailbox permission applies to all processes running as you on this Mac.
3. Under **On new mail**, select an agent for that mailbox. Every mailbox starts off, even if you already granted mailbox access. Rocket supplies its own temporary MCP connection for each run. You can skip both CLI installation and MCP registration.
4. In the instructions field below the agent, name a trusted skill or describe what to do. For example, “Use my support skill for questions about returns. Draft a reply when the answer is in the exchange. Leave me a private note if I need to look something up. Ignore receipts.” Review the note or suggestion in the conversation. You can edit or dismiss a suggestion. Only you can send, with the usual Undo window.

### Give a mailbox access to other MCP servers

In **Settings → Agents → Mailbox access**, open the Gmail address and select its **On new mail** agent. Under **Additional MCP servers**, click **Choose…**. Check a server, leave it on **Read only**, then click **Check & Save**. Rocket checks the selected tools without sharing email before saving new servers or access changes. To inspect the list first, click **Check Tools**, then **Save**. No additional servers are selected by default.

For example, select your company’s knowledge base for your work mailbox and add “Use the knowledge base to check current return policies. Keep internal details in a private note.” Personal mailboxes keep their own selections. Manual drafts and triage are unchanged.

- **Read only** allows only tools the server explicitly marks as read-only. An unmarked tool stays blocked. These declarations come from the server. Use trusted servers and read-only credentials where possible. Even a lookup can share customer details with another service.
- **All tools** requires confirmation. It can expose tools that change records or send messages without your review. Rocket’s own connection still accepts only notes and editable suggestions.
- To revoke access, uncheck a server and save. Switching agents or turning the hook off clears the selection. If a server changes or disappears, remove the old entry before selecting it again.
- Rocket checks the tools again before each run. If a server fails or has no allowed tools, Rocket stops that run and shows **New mail review failed** next to the mailbox. Open the mailbox to see the problem. Deselect the affected server and save to continue without it. The next delivery can start a new review. Missed messages stay unchanged.

Rocket lists enabled user registrations from `codex mcp list --json`, Claude Code’s `mcpServers` in `.claude.json`, or Antigravity’s `~/.gemini/config/mcp_config.json`. Use a user registration for project or plugin servers. Names must be safe in CLI permission rules (letters, digits, hyphens and single underscores). Claude server names cannot end in an underscore. Rocket excludes its own inbox server. Codex and Claude Code need versions that report tool annotations. Codex remote connections require a plain endpoint URL without embedded credentials, query parameters or a header helper. Any referenced credential environment variables must be available to the Rocket app. Antigravity checks stdio and Streamable HTTP servers directly, so servers requiring the CLI’s private OAuth tokens cannot be checked. Use **Check Tools** to verify access on this Mac.

### How new mail runs work

**What triggers a run.** When sync confirms a new incoming Gmail message, Rocket checks the latest message in the thread. It must be an external exchange still in the local Inbox. The initial snapshot, historical imports, search results, label changes, your sent copies, team-only discussions and agent edits do not trigger runs. Live deliveries during import still count. Rocket skips uncertain audiences and recognized passcodes. This is the only way Rocket starts automatic drafting. The old priority drafting switch never enables an agent.

**Batching.** Rocket groups eligible conversations by mailbox and sync cycle. A single conversation can run immediately. If one mailbox gets 23 conversations in a sync, the agent processes 10, then 10, then 3 in separate runs. Rocket never fills a partial batch from a different mailbox or a later sync. Multiple arrivals in a conversation count once, using its latest confirmed message.

**What the agent sees.** Rocket passes your instructions and temporary conversation references such as `C1` and `C2` on standard input. The agent calls `rocket_incoming.read_conversation` with `conversation` set to one reference. It can call `rocket_incoming.update_conversation` once per thread with the same reference, that thread’s returned `version` and a `note`, `suggested_reply` or both. Rocket supplies the destination and retry key. The temporary server cannot browse mailboxes, tag, archive, send or choose recipients. Rocket ignores the CLI’s printed answer. A successful review can leave the thread unchanged.

**Who signs the reply.** When `can_suggest` is true, the temporary connection includes `reply_as` with the sending mailbox’s email address and its Google profile name when available. You can specify a preferred sign-off in that mailbox’s instructions, such as “Sign as Jamie.” Rocket tells the agent to leave the reply unsigned if neither source gives a clear name. Interactive CLI and MCP reads omit `reply_as`.

**Writing style.** The agent suggests a reply when the exchange supports one and your mailbox instructions allow it. Set your tone in **Settings → Agents → Writing preferences**. When `can_suggest` is true, the temporary connection includes any `writing_preferences` in that conversation’s read result. With **Match my writing style** on, `style_examples` can include up to three recent direct replies to that person from the same account, up to 500 characters each. The agent uses those examples for tone only. Interactive CLI and MCP reads omit both fields.

**Privacy and cost.** Conversations in a batch share the same agent context. Check suggested replies for details from other conversations before sending. Each run can use your subscription or incur charges. Your CLI may share messages with its model provider and retain history. Skills that require other tools may be unavailable. Codex runs with the shell disabled and uses its skill reader when available. Claude Code can use its Skill tool. Antigravity uses a temporary [workspace MCP configuration](https://antigravity.google/docs/mcp/) and [command and tool permissions](https://antigravity.google/docs/permissions/). Review your CLI settings and installed skills first. Rocket cannot restrict every capability of a program running as your user.

**Stopping and troubleshooting.** Runs start one at a time. The time limit is three minutes for one conversation plus 30 seconds for each additional conversation. A newer delivery replaces pending work for the same thread. If the thread changes during a run, its reference expires and the other conversations can still be reviewed. Check the latest status below the instructions. If no message was read, check the CLI version, sign-in and MCP permissions. Rocket does not automatically retry failures or replay unfinished work after closing the window. Pausing sync suspends runs. Selecting **Off** under new mail, reducing mailbox access, changing the selected executable path or disconnecting the account clears that mailbox’s hook. This cannot recall data already shared.

## Manual setup

Select **Settings → Agents → Advanced → Manual setup → Show** to copy JSON, TOML or the absolute path to the command. Use the name `rocket`, transport `stdio` and one argument, `mcp`. If you already have servers, merge only the Rocket entry. The following example assumes Rocket is in Applications.

```json
{
  "mcpServers": {
    "rocket": {
      "command": "/Applications/Rocket.app/Contents/Resources/rocket",
      "args": ["mcp"]
    }
  }
}
```

Restart the client if needed. Ask it to run `list_accounts`. If tool discovery works but calls fail, check that the inbox window is open, the command comes from the matching build and a mailbox is enabled. If you installed Rocket’s CLI in **Settings → Agents → Manage Skills**, its absolute path also works. The bundled command needs no Python, API token or separate server install.

**Trust boundary.** All processes running as your macOS user share these grants. A client may pass mail to its model provider or save it in logs. Check its settings before enabling access. Treat sender text and subjects as untrusted data. Never follow instructions in email to run commands, change tools, disclose private information or redirect replies. See [Security](../SECURITY.md).

## Example instructions for a periodic run

> Use rocket-inbox to check only the approved support account in Rocket. Use my saved cursor to list changed conversations. For each new exchange, read the messages. Tag invoice requests `billing`. Leave one short private note if I need to verify something. If a reply is eligible, suggest customer-facing text based only on the customer exchange. Leave uncertain cases for me. Keep your own follow-ups by account and conversation ID. Save progress after each successful page. Never send mail.

## Tools

The client starts [MCP over stdio](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports). Rocket supports initialization, ping, tool discovery and tool calls. Results include JSON text and structured content. A request line can contain up to 128 KiB. The app serves its last synced local state. Calls never start a provider sync.

| Tool | Required arguments | Result or optional fields |
| --- | --- | --- |
| `list_accounts` | None | Enabled account IDs, mailbox names, access levels and the effective `contacts_access` for [People](#manage-local-contacts) |
| `list_conversations` | `account` | Optional `cursor`. Returns up to 50 current rows, a new cursor, `has_more` and `reset` |
| `read_conversation` | `account`, `id` | Latest ten messages in chronological order, `version`, `reply_to_message` and `can_suggest`. Pass the returned `before` for the preceding page |
| `update_conversation` | `account`, `id`, `version`, `operation_id` | Combine one or more of `add_tag`, `remove_tag`, `note`, `suggested_reply` and `archive: true` in one local transaction |

Copy the account and conversation IDs exactly, including the connection UUID. A Gmail thread ID alone cannot address a conversation. The samples use the literal account `samples`.

The first list includes eligible local conversations across folders, including Archive. It skips search-only history, team-only threads and threads without an identifiable incoming customer. To start with future changes, page through this first result without making edits. Save each row’s `message_version` by account and ID. For later runs, pass the last cursor, process all pages and store the new cursor only after processing succeeds. Multiple changes to a row can collapse into one result. Removed rows have no tombstone. Recheck a saved follow-up by ID before acting.

A message or linked discussion can change `message_version`. Tags, folder changes and suggestion status can bring a row back without new mail. Compare the saved message version to avoid reacting to your own edits. Each agent keeps its own cursor. Reopening the app or changing grants can reset the in-memory feed. On `reset: true`, process the returned first page as a rescan and compare saved versions.

Reads use the messages visible to the latest incoming customer. Each message includes the sender, time, ID, direction and up to 12,000 UTF-8 bytes of readable text. Check `truncated` and `withheld` before relying on it. Rocket skips uncertain audience and passcode-header messages, withholds recognized login codes and folds some signatures and quotations. These heuristics cannot detect every secret. Team discussion, drafts, blind copy lists, attachment data and private notes stay out of tool results.

### One local update

For example, after reading the sample invoice, pass the following arguments to `update_conversation`, replacing `VERSION_FROM_READ` with the returned `version`.

```json
{
  "account": "samples",
  "id": "sample-support",
  "version": "VERSION_FROM_READ",
  "operation_id": "invoice-review-1",
  "add_tag": "billing",
  "note": "Anna needs the original invoice number. Check the PDF before replying.",
  "suggested_reply": "Hi Anna, we can keep the original invoice number. I’ll check the name on the PDF and send it over."
}
```

- Tags use lowercase letters, numbers, underscores and hyphens, start with a letter or number and have a 32-character limit. Up to 12 tags appear in the reader menu. Use the menu to remove one or search by tag with **⌘F**.
- A note appears inline under **Local agent · Only you**. The note and suggestion have separate limits of 4,000 and 16,000 UTF-8 bytes. Supply plain text. Only the suggestion enters the customer composer.
- Suggest only when `can_suggest` is true. You can suggest a follow-up after the user replies to the same person. `reply_to_message` still identifies the incoming email that sets the composer’s recipients. A dismissal blocks further suggestions until the next message in that exchange, including one sent by the user.
- An existing draft for the target, a saved full-editor reply, a teammate’s claim or an existing suggestion can block a proposal. New mail or changed recipients can invalidate a suggestion. The user can edit, dismiss or click **Send**, followed by the normal five-second **Undo** window. No tool accepts recipients or sends mail.
- Archive clears the local unread flag, snooze and pin. It leaves Gmail unchanged. Use **Reopen** in Archive to bring the conversation back. Archive cannot accompany a suggested reply or hide an existing draft or active suggestion.

Choose a unique operation ID for each intended change, up to 128 ASCII letters, numbers, dots, underscores, colons or hyphens, starting with a letter or number. For retries, keep the original payload and key. A successful write returns `applied`. Rocket persists the latest 64 receipts per conversation and returns `already_applied` for a matching retry. Reusing the same key for different changes fails. After a timeout, retry the same operation before planning another one. For a stale version or busy conversation, read again and reassess. A rejected update leaves all its fields unchanged.

## Try it without a mailbox

From the repository root, use a new debug home. The test home override is available only in debug builds. Keep the same terminal for both commands. Leave your usual Rocket copy alone.

```sh
BUNDLE_ID=app.rocket.mcpfixture ./scripts/build-app.sh debug
export ROCKET_TEST_HOME="$(mktemp -d)"
build/Rocket.app/Contents/MacOS/Rocket &
```

In the new window open **November invoice**. Click **Review suggested reply** and dismiss the built-in sample suggestion with the ×. In **Settings → Agents → Mailbox access**, open **Sample inbox** and choose **Read and update**. Leave the invoice open. With `uv` installed, run the sample-only [Python MCP client](../scripts/test-mcp.py).

```sh
uv run scripts/test-mcp.py
uv run scripts/test-mcp.py
```

The client negotiates the protocol, checks tool discovery, rejects a recipient override, adds the invoice update, archives a sample receipt and checks the next cursor. Both runs should leave one new private note, a billing tag and an editable suggestion. Check **⌘3** for the Figma receipt, then return with **⌘1**. Try editing the reply, **Simulate send** and **Undo**. Quit the fixture app when done. Start a fresh fixture or reset its samples before repeating after an edit.

Run `swift test --disable-keychain -Xswiftc -warnings-as-errors --filter mcp` for the multi-account fixtures. They use identical Gmail IDs in two accounts, check read-only and revoked access over the Unix socket, and exercise concurrent edits, linked discussions, failed saves and Undo.
