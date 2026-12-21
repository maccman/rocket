# Local agent notifications

A scheduled check can leave a message in Rocket even if the app is closed. Any process running as your Mac user with access to the helper and queue can post. A cloud-only runner cannot reach this local folder.

## Set up a local agent

1. Open the copy of Rocket that should receive reports. Choose **Settings → Agents → Manage Skills → Install CLI**. The link at `~/.local/bin/rocket` points to this app wherever you installed it. If you have both Rocket and Preview, they have separate inboxes. Check the destination before choosing **Relink CLI…**. The link is shared by all local jobs.
2. Choose **Agents → Advanced → Test Delivery**. Rocket runs the linked command and checks for the exact test message in this inbox. Find it in **All** and press **E** to archive. **Copy Example** copies an absolute path for a shell or scheduler. When the link is unavailable, the copied example uses the current app’s bundled command directly.
3. In **Manage Skills**, select **Claude Code**, **Codex**, or **Other folder**. Choose **Sync Reports** or install one skill. Repeat for each agent you use. The default folders are [`~/.claude/skills`](https://code.claude.com/docs/en/skills) and [`~/.agents/skills`](https://developers.openai.com/codex/skills/). For a custom location choose the parent directory that should contain each named skill folder. Install **rocket-inbox** separately for inbox access or **rocket-mail** for an agent that operates its own mailbox.

### Choose the appropriate skill

| Skill | Use it for |
| --- | --- |
| [rocket-notify](../Resources/Skills/rocket-notify/SKILL.md) | One result, reminder, blocker or decision request |
| [rocket-scheduled-report](../Resources/Skills/rocket-scheduled-report/SKILL.md) | Recurring checks and digests in a stable thread |
| [rocket-inbox](../Resources/Skills/rocket-inbox/SKILL.md) | Review customer email and suggest replies through the [CLI or MCP](MCP.md) |
| [rocket-mail](../Resources/Skills/rocket-mail/SKILL.md) | Receive and answer [email requests](AGENT-MAIL.md) in an agent’s own mailbox |

A job that reviews mail and posts a digest can use both `rocket-inbox` and `rocket-scheduled-report`. Keep Rocket’s inbox window open for inbox access. If the mailbox is unavailable, the CLI can still queue a failure report. Keep private correspondence out of notifications.

Example instruction for an existing [Claude Code Desktop scheduled task](https://code.claude.com/docs/en/desktop-scheduled-tasks)

> Use the rocket-scheduled-report skill at the end of each run. Record every check using --status success or --status failure. Use source claude, agent “Morning CI” and thread “main-ci”. Include the failing check and a link to the run. Use the workflow run ID for deduplication. Leave “Only alert on changes” enabled. Report delivery failures in the task result.

Run the task once while present to review any permissions. Start a new session if the agent has cached its skill list. Installing a skill never creates a schedule or changes system notification settings. Local reports have no reply box. A decision request should include where to answer, what is paused and the recommended next step. Wait for actual approval in the original workflow. For a tracked answer from a person or agent, use an [email request](REQUESTS.md).

## Post from the shell

```sh
"$HOME/.local/bin/rocket" notify --attention fyi "Report complete" "Your March summary is ready." --agent "Finance"
"$HOME/.local/bin/rocket" notify --attention action "Wait for QA?" "Reply in the Release 43 task in Codex. Shipping is paused."

printf '%s\n' 'The checkout test timed out. Please review the log.' | \
  "$HOME/.local/bin/rocket" notify --source claude --agent "Morning CI" \
  --thread main-ci --id run-813 --status failure --title "Checkout test failed"
```

- Use positional title and message, or `--title` and `--body`. Omitting the message reads UTF-8 text on stdin. Use stdin for output from other tools and avoid putting sensitive data in command arguments. The encoded entry must fit in 1 MB.
- `--agent` names the sender. `--source` accepts `claude`, `codex` or `local`. A custom name defaults to local. Source and name are labels supplied by the caller.
- With `--thread`, keep the source, agent and key stable to append to one thread. A new event reopens a closed thread. Hidden and snoozed threads keep their state. Without a thread, each new event is a separate message.
- Use `--attention fyi` for information in **All** or `--attention action` for a request in Priority. FYIs stay unread in **All**. Priority shows decisions and alerts. Each update can specify its own attention. Explicit attention bypasses AI classification. Your rules take precedence.
- For recurring checks, supply `--thread daily --status success` or `--thread daily --status failure`. This bypasses model classification. Use only one of `--status` and `--attention` on a report. Each run is saved. With **Only alert on changes** enabled, repeats keep the current read and archive state. A failure raises the priority of the report. Recovery lowers its priority and keeps it in **All**. You can turn this behavior off in the row menu.
- Use a different `--id` per event and reuse it only on retries. Its scope is the source, agent and optional thread. Omitting it creates a fresh ID.
- A successful exit means the message is queued. Rocket saves the thread before removing the queue file. It checks on launch, on activation, on ⌘R and every 30 seconds while open. The CLI also signals an open app immediately. The bundled `rocket-report` helper accepts plain-text reports from Claude and Codex.

Use **View options → Agent reports only** in **All** to focus on local reports. You can combine this with **Unread only**, source and category filters. Only unread reports visible in **Priority** count toward the [Dock badge](GUIDE.md#dock-badge-and-priority-alerts). Reading an action clears its unread indicator and leaves its priority intact. A thread stays in the inbox until you take action. Use **Archive** to close it or the **Snooze** clock to choose when it returns. Rocket stores messages locally and never executes them. A new run adds to the original report history.

If a report is malformed or oversized, Rocket moves the original to **Rejected Reports** in Application Support. Choose **Show Files**, correct the file in place, then choose **Retry**. Symbolic links are ignored.

## Optional priority and categories

When neither flag is supplied, reports start in Needs you. Enable **Agent notifications** in **Settings → Triage** to send new notification subjects and excerpts to your selected triage provider for classification. The app can rank and categorize messages without changing your agents or their schedules. Read [automatic triage](TRIAGE.md) for the data sent, setup and fallback behavior.

## Keep skills current

Settings compares each bundled file to the selected local copy when you open Skills, return to the app or click **Check Again**. **Update available** means the last installed file is intact and the bundled content changed. **Locally edited** means the installed file changed. **Different copy** indicates an existing file with no matching installation record.

Choose **Resync…** for one file or **Resync Reports…** to update changed reporting skills and install missing ones. The inbox and dedicated mailbox skills update individually.

Review the listed files, then choose **Back Up and Overwrite**. Rocket backs up replaced files under `~/Library/Application Support/Rocket/Skill Backups`. Click **Show Backups** to recover the original. A file changed during review requires a fresh check. Rocket skips linked skill folders and files and leaves unrelated files alone.

If you move the app, use **Relink CLI** to point its existing command at the new location. The CLI stays inside the app so it updates with Rocket.
