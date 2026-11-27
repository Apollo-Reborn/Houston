# `/api/v1/me` (and `/api/me.json`)

The signed-in account: name, karma, mail flags. **Not translated yet: Houston declines it.**

`GetAccount` is the app's operation for this (`launch/*`, with only `environment: "PRODUCTION"` and `includeIsActionNeeded: true`), and `launch/replay-desktop-web/expected/api-me.json` is Apollo's legacy reply for the same account. A mapping hasn't been written: the legacy endpoint is cheap, called rarely, and still works on `.json`. `/api/v1/me` itself (no `.json`) isn't imported by the scrubber yet, so the replay fetched `/api/me.json`.

When it's written, it renders Apollo's `RDKMe` model, which reads the user keys without a `data.` prefix plus `id` and `created_utc` ([`apollo-notes.md`](../apollo-notes.md) "Models"). The mail flags (`has_mail`, `has_mod_mail`) come from here.

Apollo parses `over_18` and `pref_no_profanity` but never uses them ([`apollo-notes.md`](../apollo-notes.md) "Key paths per model"), so no preferences operation is needed for them. Decision: leave both out; a missing key leaves Apollo's property at `NO`, the same as `false`.

Still to capture before the mapping is written:
- **The real reply.** `/api/v1/me` is an OAuth endpoint: on `oauth.reddit.com` with an OAuth access token it returns the account fields. On www with only a cookie it returns just a `features` object (feature flags and experiments), with no account fields. `/api/me.json` on www returns the account wrapped as `{kind: "t2", data: {…}}`. Whether the OAuth reply is unwrapped, as `RDKMe`'s key paths suggest, isn't captured.
- **Unread mail.** `GetAccount`'s `identity.inbox.unreadCount` and `identity.modMail.isUnread` are 0 and `false` in `launch/*`, matching legacy's `false` flags, so which field drives `has_mail` isn't shown.
