# Google sign-in for Rocket

## iPhone and iPad

An iOS build uses a Google **iOS** OAuth client registered for its exact bundle identifier. On a configured build, choose **Connect Gmail** and review the permissions in Google's sign-in window. If you see **Gmail setup**, use the [personal Xcode build instructions](../Apps/iOS/README.md#enable-gmail-in-a-personal-build) or ask the maintainer for a [configured preview](ios/DISTRIBUTION.md#google-sign-in). The desktop JSON import below is specific to the Mac.

For two accounts in different organizations, a [private preview](ios/DISTRIBUTION.md#private-previews) can include a separate Personal client for each account. Choose the matching label in Rocket and sign in as the account that created that client. If Google reports `client_user_mismatch`, check that both selections match. Workspace administrators can still restrict Gmail or Contacts access. To replace a testing grant, tap the existing address in Settings and reconnect once. Keep the app installed and the mailbox connected.

For optional cloud sorting, open **Settings → Triage → Gemini Decision 2**. Choose **Google sign-in** and check the project that Google will bill. Use the [Cloud setup](#gemini-decision-2) below for billing, API access and permissions. The iOS client requests Cloud access separately from Gmail. It never needs a desktop client file. Alternatively, choose **API key** and use a [Gemini API key](https://aistudio.google.com/apikey) from a paid project.

**Sign in and test** or **Test and save** sends a fictional message to the Gemini Decisions API. Google may charge for it. Rocket saves a successful connection in this device’s Keychain. Choose **Use for new mail** and confirm to share excerpts of eligible new messages. The checkmark in **Triage** moves to Gemini. Selecting **Local rules** stops sharing. Sorting existing mail requires a separate choice. Replacing the connection turns sharing off for that provider.

## Connect a personal Gmail account

Open **Get started** or **Settings → Connections → Add Gmail Account**. Choose **Use a browser agent** to preview and copy instructions, or **Set up manually**. The agent can prepare the form and check the APIs. Review Google’s terms, download the credentials and approve Gmail access yourself. Keep the JSON file, tokens and screenshots of the credentials out of chat.

1. Open [Google Cloud Personal mode](https://console.cloud.google.com/auth/overview/personal?clientType=desktop) with the Google account you want to connect. Use a new project for Rocket. Choose **Desktop app**.
2. Review the terms and continue if you agree. Choose **Download JSON** before closing the confirmation dialog. Keep the file private and outside the checkout.
3. Check the account and project ID on each page. Enable the [Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com) and [People API](https://console.cloud.google.com/apis/library/people.googleapis.com) in the same project.
4. Drop the JSON into Rocket or use the file chooser. Check the filename and project ID, then select **Sign in with Google**. Review the requested access in your browser. Contacts and Other contacts are optional.

[Google’s Personal mode](https://support.google.com/cloud/answer/15544987?hl=en) only allows the account that created the app. To add a second address, repeat the steps in a new Personal project under that account. If Google reports `client_user_mismatch`, check which account is selected in your browser. A work or school account may require administrator approval. [Google’s audience guide](https://support.google.com/cloud/answer/15549945?hl=en) explains how Personal mode differs from External testing.

If a client is already configured on this Mac, **Use saved OAuth credentials** is available on first launch and in Settings when adding an account. Importing a different JSON file uses that client for this sign-in. In Settings, **Advanced** supports manual client details or a temporary token.

To sign in again with an existing mailbox, choose **Manage → Reconnect → Use Keychain credentials**. This looks up the OAuth client for the selected mailbox only. You can also import a replacement JSON file or reopen the guide with **Get new OAuth credentials**.

## Gemini Decision 2

On Mac, new inboxes start with **Settings → Triage → Gemini Decision 2 → Google sign-in** selected and all sources off. Gemini sign-in is independent of Gmail. The [Google Cloud Decisions API](https://docs.cloud.google.com/gemini/platform/models/capabilities/decisions/developer-guide) uses a billed Cloud project. A Gemini app subscription alone does not provide this access.

1. Choose a [Cloud project](https://console.cloud.google.com/projectselector2/home/dashboard) with billing enabled. Enable the [Gemini platform API](https://console.cloud.google.com/apis/library/aiplatform.googleapis.com). Your account needs `aiplatform.endpoints.predict` and `serviceusage.services.use` on that project. Google’s guide lists the Agent Platform User and Service Usage Consumer roles.
2. Use a configured desktop client or create one in [Google Auth Platform](https://console.cloud.google.com/auth/overview). Configure the audience, add your account as a test user if needed, and add `https://www.googleapis.com/auth/cloud-platform` under **Data Access**. This scope authorizes broad Cloud access within your account’s permissions. Use an account with limited permissions. Rocket uses this grant only for Gemini triage. No Gmail or Contacts scopes are needed.
3. For a custom client, create a **Desktop app** under [Clients](https://console.cloud.google.com/auth/clients). Download the JSON and choose **Import Desktop Client…** or **Change Client…** in Triage. Keep the download private. Check the **Cloud project ID** that will receive the charges. It can differ from the OAuth client’s project.
4. Click **Sign In with Google**. After browser consent, Rocket tests the project with a fictional approval request. Only a successful result saves the grant to Keychain. Then enable individual sources. Existing Gmail requires a separate confirmation.

If a grant expires or is revoked, choose **Change…** and sign in again. **Disconnect…** removes the local Gemini grant and turns off all sources. To revoke access at Google, review [Google Account connections](https://myaccount.google.com/connections). Revoking a shared OAuth app there may affect other grants for that app.

## Create a Gmail test client

1. Select a dedicated [Google Cloud project](https://console.cloud.google.com/projectselector2/home/dashboard). Enable the [Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com) in the project that owns the desktop client. Enable the [People API](https://console.cloud.google.com/apis/library/people.googleapis.com) for profile photos and contacts.
2. In [Google Auth Platform](https://console.cloud.google.com/auth/overview), configure the app name, support email, audience and developer email. Review the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy). For external testing, keep the audience in **Testing** and add each approved tester in [Audience](https://console.cloud.google.com/auth/audience).
3. Configure the following scopes under [Data Access](https://console.cloud.google.com/auth/scopes). Use the exact values requested by [GoogleAccess](../Sources/RocketCore/Google.swift).
4. In [Clients](https://console.cloud.google.com/auth/clients), create a **Desktop app** client. Download its JSON into a private location outside the checkout. Import it in Rocket. A web client or service account cannot be substituted.
5. Test granting and declining Contacts during Google consent. Verify that cancelling consent leaves prior credentials intact. Use a controlled mailbox to verify a send, Archive, Reopen and a reversible Gmail read-status change before a pilot. Pin a conversation and check it on a second device, then unpin it and try both manual Priority choices. For first sign-in, leave Gmail triage and **Run an agent on new mail** off.

| OAuth scope | Use in Rocket |
| --- | --- |
| `https://www.googleapis.com/auth/gmail.modify` | Read Inbox and Sent, refresh threads, download attachments, check the primary [sending address and name](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.settings.sendAs/list), send messages after the Undo countdown, [update Inbox and read status](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/batchModify) and [create labels](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.labels/create) for pins, snoozes, manual Priority choices and automatic Priority results. |
| `https://www.googleapis.com/auth/userinfo.profile` | Read the account holder’s name and profile photo from the People API. |
| `https://www.googleapis.com/auth/contacts.readonly` | Requested by default. Read saved contacts’ names, addresses and photos for exact matches and recipient suggestions. |
| `https://www.googleapis.com/auth/contacts.other.readonly` | Read email addresses and profile photos from [Other contacts](https://developers.google.com/people/api/rest/v1/otherContacts/list) for photo matching only. |

Signing in uses the [installed-app browser flow](https://developers.google.com/identity/protocols/oauth2/native-app) with an ephemeral IPv4 loopback port, PKCE and a fresh state value. Rocket keeps grants in macOS Keychain. Users can decline either Contacts permission and still use Gmail. Existing accounts need to reconnect for Other contacts. To revoke the grant itself, use [Google Account connections](https://myaccount.google.com/connections).

Google can approve sign-in even when the Gmail API is disabled. Rocket checks your Gmail profile before saving the connection. If that check reports a disabled API, choose **Open Gmail API in Google Cloud**. Check that the selected project matches the `project_id` in the desktop client JSON, enable the API, then wait a few minutes and sign in again with the same client.

## Packaging

For a local installation you can place the downloaded JSON at `~/Library/Application Support/Rocket/GoogleDesktopClient.json` (use the `Rocket Preview` directory for Preview). Restrict the file to your user. A bundled configuration takes precedence. Never commit the download or store a user token in it.

To build an app with a configured desktop client, run this in the checkout before signing.

```sh
ROCKET_GOOGLE_CLIENT="$HOME/private/desktop-client.json" ./scripts/build-app.sh release
```

The packaging script copies only the installed client ID and client secret fields. Anyone with the binary can recover these desktop client values. Never include a confidential web client, service account, access token or refresh token. The signing build needs its own configuration. A file on one developer’s Mac does not configure CI.

## Public distribution

Google lists Gmail modify as a [restricted scope](https://developers.google.com/workspace/gmail/api/auth/scopes). Before public distribution, review the [verification and assessment requirements](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification) for the actual deployment, including optional submission of email to cloud-backed models. Prepare a verified website, accurate privacy disclosures, scope justifications, a consent walkthrough and a deletion procedure. Complete the applicable review before advertising public Google sign-in. Keep the testing client separate from production.

See [local storage](../SECURITY.md), [message processing](TRIAGE.md) and the [pilot checklist](PILOT.md).
