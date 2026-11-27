# `/api/v1/me` (and `/api/me.json`)

The signed-in account: name, karma, mail flags. **Not translated yet: Houston declines it.**

`GetAccount` is the app's operation for this (`launch/*`, `me/*`, with only `environment: "PRODUCTION"` and `includeIsActionNeeded: true`). `launch/replay-desktop-web/expected/api-me.json` and `me/ios-2026.46.0-2026-11-26/expected/` hold the legacy replies for the same account.

**What an API-Key-Free account gets today** (`me/ios-2026.46.0-2026-11-26`, Apollo at launch): Apollo sends `GET /api/v1/me?api_type=json&raw_json=1`, which the tweak sends to www with the session cookie. Reddit answers HTTP 200 with only a `features` object (feature flags and experiment variants) and no account fields, so Apollo's own identity refresh fills nothing. Users don't see this, because the tweak covers what matters by other routes: it builds the signed-in account from `/api/me.json` (its session probes, also in this capture), the profile's karma comes from `/user/<name>/about.json`, and the Inbox badge from the inbox requests. `RDKMe` fields those routes don't cover (for example `has_mod_mail`, `is_mod`, `has_verified_email` on `currentUser`) stay stale; no visible feature is known to depend on them.

So a translation would make `currentUser` correct rather than fix a visible bug, and it isn't urgent: it stays late in the build order.

When it's written, it renders Apollo's `RDKMe` model, which reads the user keys without a `data.` prefix plus `id` and `created_utc` ([`apollo-notes.md`](../apollo-notes.md) "Models"). The mail flags (`has_mail`, `has_mod_mail`) come from here.

Apollo parses `over_18` and `pref_no_profanity` but never uses them ([`apollo-notes.md`](../apollo-notes.md) "Key paths per model"), so no preferences operation is needed for them. Decision: leave both out; a missing key leaves Apollo's property at `NO`, the same as `false`.

**Unread mail.** Observed in `me/ios-2026.46.0-2026-11-26`, with two unread items: `GetAccount`'s `identity.inbox.unreadCount` was 2 while legacy `/api/me.json` had `has_mail: true` and `inbox_count: 2`, so `has_mail` is `unreadCount > 0`. `identity.modMail.isUnread` and `has_mod_mail` were both `false` there and in `launch/*`; that pairing is likely but `true` hasn't been seen.

**Shape.** `/api/me.json` on www returns the account wrapped as `{kind: "t2", data: {…}}`. On `oauth.reddit.com` with an OAuth access token, `/api/v1/me` returns the account fields; whether unwrapped, as `RDKMe`'s key paths suggest, isn't captured (an API-key account or a replay to `oauth.reddit.com` would show it). The same fields appear in both.
