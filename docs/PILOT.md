# Pilot checklist

Use fictional messages, accounts approved for the exercise and a separate data directory. Record build, OS, scope choices and pass/fail results without copying addresses, bodies or tokens into bug reports.

## Local checks

- Queue a blocker, an action, an informational update and a routine update. With confident classifications, expect four unread reports across Inbox and two actions in Inbox. Reading an action clears only its unread indicator. Check manual corrections and undo.
- Repeat scheduled successes and failures with unique event IDs. Confirm repeated results do not reopen archived threads. Confirm a transition is visible. Correct one malformed queue file and retry.
- In a compact window, filter to agent reports. Press E before selecting anything, then use Down, E and Z. Check the selected row, available actions, counts and restored row. Test VoiceOver, dark appearance, increased contrast and reduced motion.
- In the invoice sample, alternate between team chat and email to Anna. Verify draft separation, the visible copy list and the volunteer note. Check unread positioning and new messages while reading history.
- Edit a private note and a draft, relaunch and check that both survive. Verify that an interrupted Gmail import continues from its saved progress.
- Measure cold and warm search on 20,000 synthetic threads. Record p95 and use Instruments to measure rendering stalls separately.

## Controlled Google accounts

- Check sign-in, partial consent, profile photos, read-only Google Contacts, cancellation, token expiry and reconnect. Confirm local builds, Preview and sample-only inboxes never request Apple Contacts access. In an official build, check the first foreground connection, an upgraded connected inbox, a prior explicit opt-out with macOS access granted, denial, revocation and the fallback after disconnecting the last account. Try duplicate addresses and a missing photo. Confirm photo suggestions cannot authorize recipients. Test a Gmail read-status change and reversal on a test conversation.
- Use a customer, support owner and teammate mailbox. Repeat with a controlled agent mailbox as the teammate. Compare actual received headers, recipients, bodies and attachments. Ensure team discussion and private notes stay off the customer wire. Check Cc for visible teammates and Bcc for private ones.
- Repeat with changed Reply-To, absent or ambiguous references and two concurrent drafts. Try Undo after navigating to another thread. New team mail during the countdown must stop a pending customer reply. Check that the ownership note remains advisory.
- Simulate a timeout after provider acceptance, delayed Sent indexing, an expired history cursor, disconnects, sleep and wake. Never retry delivery automatically. Review the delivery record after relaunch.

## Expansion decision

During a two-week pilot, track missed requests, unnecessary interruptions, wrong audiences, unintended duplicates and outage recovery. Review missed requests against the original thread. Require zero wrong-audience sends and zero unintended duplicates in the exercises before expanding. Record any remaining Google review requirements separately.

## Inbox benchmark

The fixture uses a disposable SQLite database with one synthetic email per thread. It measures the initial import, first save, reopen, one edit, a replay with unchanged revisions, batches of 100 read changes and 100 draft edits, inbox sorting and a batch of 500 local notifications. It checks file permissions and verifies that edits reach the search index.

Search timings include one first query per term and the 95th percentile across 20 subsequent queries. Only the first term builds the in-memory snapshot. The three terms exercise a rare match, no matches and a full page of 100 matches. These timings exclude rendering, debounce, networking and linked team discussions. Compare optimized builds on the same Mac with the same thread count.

```sh
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
work="$(mktemp -d)"
swift build --disable-keychain --target PublicHTTPS
swiftc -parse-as-library -O -swift-version 6 -package-name Rocket \
  -module-name RocketCore -I .build/debug/PublicHTTPS.build \
  .build/debug/PublicHTTPS.build/PublicHTTPS.c.o -lcurl \
  Sources/RocketCore/*.swift Sources/RocketCore/macOS/*.swift \
  scripts/benchmark-search.swift -o "$work/bench"
"$work/bench" 20000
```

## Linked inbox state benchmark

Run `./scripts/benchmark-inbox.sh` for three trials each at 10,000 and 50,000 visible conversations. Every tenth conversation also has an authenticated team thread. Each trial starts with a fresh model, fixed dates and IDs, and the All inbox. Cold open builds the conversation, list and unread caches. Cold search builds its own literal snapshot. The warm query repeats the linked match. Later actions open another unread thread, mark a third read, type five characters into a team draft and integrate two new conversations with one linked thread. The harness checks the results along the way.

Lines starting with `BENCH,` are CSV. Timings in milliseconds include reading back list and badge state after each mutation. Counts cover database generation changes, model conversation index builds, list builds, overview builds, full literal rebuilds and semantic jobs scheduled. The model counter excludes temporary indexes built inside core merge logic. Elapsed sync time includes that work. The harness disables disk writes, cancels background indexing before inference and excludes fixture setup, network, UI debounce and rendering.

Use separate scratch directories for the two optimized builds. In each checkout run the first command with a distinct label. Then alternate the second command between builds, reversing the order on the next pair. Keep the same Swift toolchain, Mac and fixtures. Monitor other CPU use and repeat contested pairs. Compare medians and ranges by size and action, keeping cold and warm results separate.

```sh
label=before  # Use after for the second build.
./scripts/benchmark-inbox.sh --scratch-path ".build/$label"
./scripts/benchmark-inbox.sh --scratch-path ".build/$label" --skip-build
```
