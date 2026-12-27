# Automatic triage

Rocket can classify incoming agent notifications and Gmail messages. Every source starts with local sorting. You can enable just **Agent notifications** and keep all connected accounts on local sorting.

## How Rocket sorts Gmail

**Priority** opens by default when you connect Gmail. Rocket starts with the 20 newest Inbox conversations and every starred Inbox conversation, then fills in the last 30 days of Inbox and Sent. **All** shows every active conversation in time order. Search includes Promotions, Hidden and Archive.

Priority shows up to 12 conversations by default, each on its own row. An important reply can appear even when nobody needs to act. Routine reminders can stay in All. Use **Not Priority** to remove a conversation from this view. Most Gmail conversations age out after seven days. Pins, stars, drafts, returned snoozes and manual choices can stay longer.

Rocket ranks recent reviewed mail, including imports, using the model’s relevance score when available. Sender history and previous replies inform ranking on your Mac. Apple’s general information label alone cannot promote an imported message. Imported mail goes to a cloud classifier only if you explicitly review it there. Your Mac automatically [shares the Priority result with iPhone and iPad](CONNECTIONS.md#share-automatic-priority-from-your-mac) through Gmail.

New mail starts in the inbox unless a rule, an assigned request or your own activity takes precedence. Before AI review, Gmail categories, list headers and unsubscribe links help keep automated messages out of Priority. You can find these active messages in **All**. Words in the subject or body cannot move mail to Hidden or flag it as urgent. Your own phrase rules still apply.

With **Local Rules Only**, Rocket uses this initial view. Enable AI to identify requests, alerts and substantive answers from message content. If AI fails, new mail keeps its initial placement.

**Newsletters** (⌘7) collects editorial publications and digests. **Updates** (⌘8) collects receipts, delivery confirmations and other automated notices. **Promotions** (⌘9) collects cold pitches, offers and marketing campaigns. A newsletter that includes an ad still belongs in Newsletters when its main purpose is editorial.

These lists include active mail from **All** and mail Rocket filtered automatically. Choose **Move to Inbox** to remove a conversation from a list. You can also use **Move to Promotions** for individual conversations or **Always sort** for future messages from a sender. Snoozes, archives and manual choices take precedence.

With Gmail triage enabled, the model identifies the kind of mail independently of topic and priority. At 70% confidence or higher, that choice takes precedence over delivery hints. A receipt can appear in Updates even if it has an unsubscribe link, and you can still filter for Finance. Until a confident answer arrives, Rocket checks existing predictions and delivery hints on this Mac. Automated notices and Gmail’s Updates or Social labels point to Updates. Gmail’s Promotions label points to Promotions, including for older classifications that grouped campaigns and newsletters together. List headers and unsubscribe links alone point to Newsletters. Rocket never opens unsubscribe links to sort mail. These views use existing mail without sending it for a new cloud review.

Triage skips conversations when you sent the latest message. Once a reply arrives, Rocket can classify that reply. On-device models may use part of the previous message for context.

A Gmail star on any message keeps the conversation in Priority unless you move it. Gmail’s Important label alone cannot flag a task. With cloud triage enabled for Gmail, Rocket sends excerpts of new mail automatically, including mail from contacts, replies in existing conversations, starred or important messages and mail with attachments. It skips messages with recognizable passcodes. Rocket sends only the subject and latest message excerpts, without attachment contents or separate earlier messages. Reading or pinning a conversation leaves it eligible for cloud triage. A pin keeps it at the top of Priority.

When Gmail supplies an [`OTP-Token` header](https://datatracker.ietf.org/doc/draft-goto-otp-token/) or the earlier [`One-Time-Code` header](https://datatracker.ietf.org/doc/html/draft-wells-origin-bound-one-time-codes-00), Rocket skips cloud triage for that message. It saves only a flag for the header. The header also prevents automatic cold outreach filtering. The original subject and body may still contain the code. Rocket checks the subject and full message text for recognizable passcodes before sending an excerpt. It rechecks after login or credential lookup and before a retry. Detection can still miss sensitive messages.

Gemini Decision 2, OpenAI Decisions and Jev each assess attention, category, kind of email, automation, consequences of missing a message, direct requests and substantive answers in one call. The CLI options use the same questions. For incoming Gmail, Gemini also scores whether the recipient would want this message in Priority. The extra question uses the same excerpt.

### Priority learning

For an unpinned Gmail conversation in Inbox, choose **Not Priority** or **Mark as Priority** from the row, reader toolbar or Quick Lookup. Press ⇧P to do the same from the keyboard. The change applies to the current message. It leaves the conversation in **All** and preserves its read status and stars. A new reply gets a fresh review. Use **Pin to Priority** (P) to keep a conversation at the top across replies. Rocket [syncs these choices with Gmail labels](CONNECTIONS.md#what-syncs-through-gmail). Each device learns only from feedback you give on that device.

**Undo** (Z) reverses the change and removes its influence on future mail. **Show fewer like this** or **Show more like this** gives that example twice the weight. Reading, pinning, archiving and snoozing never count as feedback.

Rocket compares incoming messages from the same sender in the same Gmail account and uses the kind of mail, such as an update or newsletter. It looks for recurring subjects by ignoring case, spacing, numbers and email addresses. For example, “Build 42 succeeded” matches “Build 43 succeeded” and stays separate from “Build 44 failed”.

- One example can adjust the order in Priority. Only one example per other conversation counts for each sender and kind. Opposite corrections cancel each other out.
- Three positive votes can bring similar recent mail into Priority. Three negative votes can leave a recurring notice in All only when the subject pattern also matches and AI has identified an update or newsletter with at least 70% confidence. With Local Rules Only, unreviewed mail can move down the list.
- Three negative votes for the same pattern can lower the rank of noncritical automated requests while keeping them in Priority. Ongoing exchanges, starred mail, consequential alerts and explicit sorting choices are protected. Learning can apply to recent reviewed imports. It skips unreviewed imports, archived mail and Hidden.

Rocket keeps up to 500 corrections on this Mac across accounts. Each includes message and account identifiers, time, the two predictions, your choice and, for eligible incoming mail, the sender, kind and a hash of the normalized subject. The history contains no message bodies or raw subjects. It stays out of provider requests. Feedback carries half weight after 30 days, a quarter after 60 and no weight after 90. The next correction discards expired history. Disconnecting an account removes its feedback. **Settings → Triage → Reset Learning** clears history and measurements for all accounts while keeping individual placements.

### Cold outreach

Gmail AI triage moves clear unsolicited sales, recruiting, partnership or fundraising pitches to **Promotions**. Previously filtered pitches move there on upgrade without another model request. A shared background, a personal greeting or a question about scheduling an introduction can all be part of a pitch. The model is instructed to keep referrals, requested proposals, customer inquiries and uncertain cases visible.

Providers with confidence scores must identify outreach with at least 85% confidence. Apple Intelligence requires agreement between the initial classification and a separate check for unsolicited pitches. Rocket checks available contacts, the local directory and addresses in To and Cc on synced messages you sent. An unfamiliar sender alone is never enough to filter a message. Someone asking for a demo of your product may be a prospective customer, so Rocket protects those inquiries. Starred mail, threads you replied to, drafts, team discussions and manual choices stay protected. Correspondence outside the synced history may be missing.

When Apple Intelligence is available, Rocket can also check eligible inbox messages from the last 30 days on this Mac. This check covers older predictions that lack a mail kind. It uses the subject and latest message excerpt. Attachment contents stay out of classification. This local check requires a clear pitch without signs of a referral, invitation or customer inquiry. Unavailable or refused results leave mail in place.

Filtered pitches stay out of Inbox, Newsletters and Updates. Turning off Gmail in **Settings → Triage** stops new classifications and preserves earlier moves.

**Hidden** keeps conversations you hide, messages hidden by rules and other automatically filtered updates. Open either mailbox from **Go** or use search. Choose **Move to Inbox** to restore a conversation. Sorting leaves Gmail’s Inbox and read status alone. The Mac uses hidden Gmail labels to share eligible Priority decisions. To apply the correction to future messages, choose **Always sort** for that sender and select **Inbox** or **Needs you**.

## Choose how to sort

Open **Settings → Triage → Sort with**. New inboxes offer **Gemini Decision 2** with **Google sign-in** selected. All sources start off in new inboxes. Existing inboxes keep their selected provider. Local sorting works without an account. Changing providers or connection methods turns off all sources.

### Gemini Decision 2

Gemini answers a separate Priority question for incoming Gmail with both connection methods. Rocket uses a 50% relevance threshold for personal correspondence, or 40% for a known sender or prior exchange. A substantive answer score of at least 85% also qualifies. Confident newsletter, promotion and cold pitch classifications stay out of the automatic shortlist.

Automated notices need at least 50% relevance. They also need either an outstanding request score of at least 85% or a consequence score of at least 70% paired with 75% relevance or a 60% request score. Your explicit choices take precedence. Changing providers does not automatically resubmit previously reviewed mail.

Choose **Google sign-in** and follow the [Cloud project and desktop client setup](GOOGLE.md#gemini-decision-2). Check the project ID, then click **Sign In with Google**. Rocket tests a fictional message before saving the grant to Keychain. Google Cloud bills that project. Gmail sign-in stays separate. Switching from d3 unloads the local model and leaves the downloaded file on your Mac.

For an [AI Studio key](https://aistudio.google.com/apikey), choose **API key** and click **Test and Save**. [Gemini API pricing](https://aistudio.google.com/docs/pricing#gemini-decision-2) applies, including the test. A successful test confirms access only. Check the project’s billing status before enabling sources. Under [Google’s unpaid service terms](https://aistudio.google.com/docs/terms#unpaid-services), reviewers may read inputs and Google may use them to improve products. Keep personal, confidential and sensitive information out of unpaid services.

### Apple Intelligence

1. Select **Apple Intelligence** under **Settings → Triage → Sort with**. Rocket shows whether the system model is ready on this Mac. No API key or separate Rocket model download is required.
2. Click **Test** to classify a fictional message. You can do this before enabling any sources.
3. Enable the sources you want. Apple Intelligence uses the same local Gmail eligibility and history window as d3. It can see short excerpts from the latest and previous messages, plus delivery hints. Attachment contents stay out of classification.

Apple Intelligence returns labels. Rocket shows the category without a confidence percentage. When the first review suggests incoming Gmail for Priority, Rocket checks the same excerpt in a fresh on-device session. The second check decides what the recipient still needs to do. It can remove announcements, confirmations and optional steps from Priority while leaving the conversation in **All**. Personal replies and important alerts can still appear in Priority without requiring a reply.

For an action label, the first review must find an outstanding request and label it action or urgent. The second check must also find a direct request or an urgent problem requiring action. Rocket excludes newsletter questions, promotions and cold pitches. Apple Intelligence may misclassify or decline a message. A refusal leaves the conversation in place and the queue continues. If the model becomes unavailable, Rocket keeps local sorting and never sends the message to a different provider.

### On-device AI

1. Click **Download Model**. Rocket downloads the [3.7 GB d3-mini Q4_K_M model](https://huggingface.co/ggml-org/vllm-d3-mini-GGUF/tree/8b29fd3b87373ea85fa59cc2f26251c1591d771a) from Hugging Face. You can close Settings during the download or cancel it. Rocket verifies the file before installing it.
2. Click **Test** for a fictional Gmail message. The first run loads the model. Later messages reuse it until five minutes of inactivity.
3. Enable **Gmail** or other sources individually. To delete the weights, click **Remove…**. This disables all sources for d3 and preserves prior results.

Rocket calls llama.cpp through Metal in the app. After setup, classification works offline. There is no API key, server or provider fallback. Gmail synchronization and optional drafting are separate. Leave **Run an agent on new mail** off to avoid automatic sharing with a writing assistant.

For Gmail, d3 scores attention, category, kind of email, outstanding requests, substantive answers and relevance to Priority. Delivery hints inform the model. A mailing-list header or unsubscribe link cannot veto its result. Only clear cold pitches leave the inbox for Promotions with d3.

For Gemini and d3, the relevance score contributes up to six points. Personal correspondence gets one point. Material consequences, an established exchange with a substantive answer or request, and recency can each add up to one point. Recency declines over seven days. A tie favors the newest conversation. Pins and explicit Priority choices outrank predictions.

A message needs an actionable label, at least 15% relevance and at least 80% combined probability of urgent or action needed to enter Needs you. A strong outstanding request score (at least 85%) lowers that action threshold to 70%.

### Other cloud providers

| Option | Setup | Usage |
| --- | --- | --- |
| Codex CLI · ChatGPT | Run `codex login` in Terminal and choose ChatGPT. Check `codex login status`. | [Codex uses your ChatGPT plan](https://learn.chatgpt.com/docs/auth). Triage requires access to GPT-6 Luna. |
| Claude Code | Run `claude auth login` in Terminal and sign in with your Claude account. Check `claude auth status`. | [Claude print mode uses plan limits](https://support.claude.com/en/articles/15036540-use-the-claude-agent-sdk-with-your-claude-plan). |
| Jev · API Key | Enter a [TypeSafe API key](https://console.typesafe.ai/keys), then click **Test and Save**. Rocket tests a fictional message and saves the key in Keychain on success. | [TypeSafe AI charges for input tokens](https://typesafe.ai/pricing), including the test. |
| OpenAI Decisions · API Key | Enter a project [OpenAI API key](https://platform.openai.com/api-keys) and click **Test and Save**. The key is saved in macOS Keychain after a successful test. | [API usage is billed separately](https://developers.openai.com/api/docs/quickstart). |

For either CLI, click **Test** to classify a fictional approval request. No API key is needed in Rocket. Your installed CLI signs in directly with its provider and sends data to its cloud service. Plan limits, workspace policies and any enabled extra usage charges apply. Rocket checks the login method before each classification. If the CLI is signed out, reports an API key, or fails, sorting stays local. Rocket never falls back to a different provider.

Use an up-to-date CLI. Automatic detection prefers the Codex executable bundled with ChatGPT when available. You can override either path in **Settings → Agents → Advanced**. The writing assistant is a separate choice.

## Turn on individual sources

Turn on the connected sources you want. After connecting your first mailbox, turn on Gmail here if you want Rocket to classify your mail. **Gmail** covers all syncing mailboxes, including any you add later. Mailbox access in **Settings → Agents** is independent of triage.

If an earlier version excluded a mailbox from cloud triage or used keyword filters, Rocket pauses cloud and CLI triage for Gmail on upgrade. Turn **Gmail** back on to share new incoming mail across accounts. Mailboxes previously excluded from MCP stay off in **Agents**.

To try triage with a notification, enable **Agent notifications**, then choose **Settings → Agents → Advanced → Send Test Report to Inbox**. You can also send a fictional test from Terminal after installing the CLI in **Settings → Agents → Manage Skills**.

```sh
"$HOME/.local/bin/rocket" notify \
  "Deploy blocked" "The checkout tests failed. Please review the build log now." \
  --source claude --agent "Morning CI" --thread main-ci
```

Open **Inbox** (⌘1). In **View options**, choose **Agent reports only**. Use the category menu to focus on a single type of message. You can also search by category with ⌘F. The categories are Decision, Blocker, Review, Task, Scheduling, Finance, Update and Other.

## Sort mail already in Rocket

With Gmail enabled for Apple Intelligence or d3, Rocket automatically catches up on eligible mail from the past 30 days when you open the app, enable triage or resume a mailbox. It starts with likely personal conversations and adds eligible mail as each batch syncs. Previously completed reviews carry over. With Apple Intelligence enabled, older Apple task suggestions still in Priority receive the second check once on this Mac. Rocket skips pins, stars and manual choices. Enabling triage does not download older mail.

In **Settings → Triage**, **in progress** counts conversations the model is reviewing now. **Waiting** counts the rest of the queue. When idle, the pane shows how many conversations you can review manually, including older mail. If Apple Intelligence skips a message, Rocket keeps it in place and lets you retry it manually. It skips the same revision on further automatic passes during this session.

Choose **Newest 25** for a smaller pass or triage the full count shown. If there are 25 or fewer, a single option covers them all. Apple Intelligence and d3 process the excerpts on this Mac. Cloud providers receive the same excerpts as for new mail and the same quota and billing terms apply. Cloud and CLI review of existing mail always requires confirmation in **Triage Existing Mail** and only covers the selection you confirm. If the first import is still running, you can return for the rest later.

Rocket skips manually hidden, archived, snoozed, moved and rule-sorted conversations. Team discussions, drafts and other work in progress stay protected. Cloud review includes previously unclassified mail from contacts and existing exchanges. On-device review can also revisit older predictions and untouched mail hidden by the old keyword filters. It restores the latter to the inbox only when it finds work or relevant news. Cloud providers never review hidden Gmail.

New arrivals go ahead of waiting older mail. Progress appears in Settings and in the sidebar. Click **AI triage** to open its settings. **Stop** keeps completed results and cancels outstanding work on existing mail. Automatic catch-up pauses until you restart Rocket or start another pass. A provider may already have processed requests in flight. Run the action again to sort remaining eligible messages.

## Timing and routing

The app imports new items immediately using its local rules. A running Rocket receives a signal from the local command. If the app is closed, processing starts on its next launch. By default, Rocket checks Gmail every 10 seconds while active and every minute in the background. Choose manual sync in **Settings → General → Check for messages**, or press ⌘R to check now.

For [local reports](AGENT-NOTIFICATIONS.md), `--attention fyi` keeps a report in **All** and `--attention action` puts it in **Priority**. Use `--status` instead for pass/fail checks. Both flags bypass AI classification, including category assignment, and respect your sorting rules. The **Settings → Agents → Advanced → Test Delivery** check uses an FYI. Omit both flags to test AI triage.

Each eligible incoming thread gets a priority and category. With Gmail, the classifier also estimates whether a message asks for work or provides a substantive answer. Predictions never assign an owner, link a reply or resolve a request. Explicit [email requests](REQUESTS.md), matching replies and authenticated observer updates keep their local routing.

- The CLI queue runs one classification at a time. [Codex exec](https://learn.chatgpt.com/docs/non-interactive-mode) and [Claude print mode](https://code.claude.com/docs/en/headless) return structured JSON. Confidence values are model estimates. Starting a fresh process per message can take several seconds.
- [Gemini Decisions](https://aistudio.google.com/docs/decisions-api) uses `gemini-decision-2`. [Jev](https://docs.typesafe.ai/api/system-one) uses TypeSafe AI’s System One API with `jev-latest`. Each provider handles up to four concurrent requests. Each request contains a single message excerpt, even when sorting existing Gmail. Rocket uses the selected choice’s confidence for attention, category and the kind of email. For Gmail, four yes/no questions return the probability of “yes” for each additional signal.
- The optional [OpenAI Decisions API](https://developers.openai.com/api/docs/guides/decisions) uses `gpt-6-luna` with up to four concurrent requests. A single arrival is sent immediately. When several eligible Gmail messages arrive in the same import, Rocket groups up to eight in a synchronous request. Each gets seven named questions. Each question contains only its own message excerpt alongside instructions. The common input contains no email text. This reduces request count and repeats some text, so token use and cost can increase. It does not use the asynchronous Batch API.
- In either queue, new local notifications go ahead of waiting account imports.

| Attention | Priority | Account messages | Agent notifications |
| --- | --- | --- | --- |
| Time-sensitive | 4 | Needs you | Needs you |
| Action needed | 3 | Needs you | Needs you |
| For information | 2 | Inbox | Inbox |
| Routine update | 1 | Inbox by default. Low-risk Gmail can go to Promotions or Hidden. | Inbox |

For providers with numeric confidence scores, Rocket uses a category at 70% confidence or higher. Cloud routing to Needs you or Inbox normally requires 80% confidence in the attention label. Priority is assessed separately.

For incoming Gmail, Gemini can also route a message to Needs you when it chooses Action needed or Time-sensitive and scores the outstanding request at least 85%. This applies to both Gemini connection methods.

Separately from cold outreach, cloud providers can hide routine mail when all of these checks pass.

- Routine and automated each score at least 95%.
- A consequential miss scores at most 5%. A direct request and a substantive answer each score at most 10%.
- The category is Update, Finance or Other with at least 70% confidence.
- The thread is still eligible when the answer arrives. Rocket won’t hide a message as routine if it recognizes the sender or conversation, sees a star or Important label, or finds an attachment.

These scores are thresholds for routing. They do not guarantee accuracy. The model cannot hide agent notifications, close threads, mark mail as read, grant approval, start an agent or send replies. For automatic suggestions, [run an agent on new mail](MCP.md#run-an-agent-on-new-mail) for a Gmail mailbox. New deliveries trigger the agent independently of triage and Priority.

Rocket classifies only incoming mail and agent reports. It skips threads with matching rules, snoozed threads, samples and your own replies. A new message can reopen a previously closed thread. Rocket discards stale results when the thread changes or you move it. A burst of queued reports for the same task yields one decision for the latest report at import.

## Data and failures

- Each cloud classification uses the source type, up to 320 UTF-8 bytes of the subject and 1,600 bytes of the latest incoming message. Rocket folds recognizable signatures and quotes first. Rocket strips web and `mailto:` links from Gmail excerpts. It does not send list headers, contact lists, agent names or account identifiers as separate fields. The excerpt itself can contain private information, including quoted text. Review your chosen provider’s data policies before enabling sensitive sources.
- Turning on a source by itself does not send existing items to a cloud provider. During initial import the Mac can review downloaded history on the device. The Mac shares only the Priority result through Gmail. Gmail history confirms new arrivals by message ID within each mailbox, even when a message appeared in the initial listing first. Label changes alone do not trigger cloud requests. Pending agent reports are eligible on import. Existing classifications stay visible after switching off a source.
- Turn a source off to cancel pending work. Changing providers, switching connection methods or editing the active CLI path turns off all sources. Gemini OAuth, Gemini API keys, OpenAI and Jev have separate Keychain entries and source permissions. Switching providers keeps saved credentials. Select the relevant connection and click **Remove** or **Disconnect** to delete its local credential. Replacing a credential also resets source selection. To revoke access, use the provider’s console.
- API requests time out after five seconds. CLI login checks allow ten seconds and classifications allow 45 seconds. Rocket retries missing or malformed grouped OpenAI results once individually. A refusal keeps local sorting. Transport, quota and authentication failures pause the queue for a minute without automatically retrying each message. Rocket remembers up to 50 skipped automatic inputs in memory. For an interrupted manual pass, use **Triage Existing Mail** again after the cooldown. **Settings → Triage → Retry skipped classifications** submits only unchanged messages still allowed for the same provider and source. Quitting drops this retry list.

## Test the OpenAI Decisions API in Terminal

The [official OpenAI CLI](https://developers.openai.com/api/reference/cli) is optional. With `OPENAI_API_KEY` configured for your shell, run this from the repository root. It makes one billable request with the sample data. The key saved by Rocket stays in Keychain.

```sh
brew install openai/tools/openai
openai decisions create < docs/decisions-example.json
```

The app’s OpenAI API test and the example use the same input and questions. A test checks they stay in sync.

## Compare grouped and individual OpenAI requests

The benchmark uses 40 synthetic messages and a simulated 50 ms transport delay. It checks routing parity and reports wall time, peak requests in flight and encoded request bytes. Simulated timings measure scheduling overhead and request count. They cannot predict model accuracy, latency or billing.

```sh
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
work="$(mktemp -d)"
swift build --disable-keychain --target PublicHTTPS
swiftc -parse-as-library -O -swift-version 6 -package-name rocket \
  -module-name RocketCore -I .build/debug/PublicHTTPS.build \
  .build/debug/PublicHTTPS.build/PublicHTTPS.c.o -lcurl \
  Sources/RocketCore/*.swift Sources/RocketCore/macOS/*.swift \
  scripts/benchmark-triage.swift -o "$work/triage"
"$work/triage"
```

For a billed comparison using the same synthetic inputs, set `OPENAI_API_KEY` in your shell and run `"$work/triage" --live`. This makes 40 individual and five grouped requests, plus possible fallback requests. Neither mode reads your inbox or Keychain. Review the results on representative messages before interpreting any speedup.

## Benchmark the native model

After downloading the model, run this optional test from the repository root. It reads the installed model file and classifies synthetic messages in a fresh in-memory inbox. It reports the first call, warm median, 95th percentile, routing misses and false alarms. These examples are a small regression check. They cannot establish accuracy on your mail.

~~~sh
ROCKET_D3_FOLDER="$HOME/Library/Application Support/Rocket" \
  swift test --disable-keychain -c release --filter nativeBenchmark
~~~

For a Preview installation, use the Rocket Preview support folder instead.
