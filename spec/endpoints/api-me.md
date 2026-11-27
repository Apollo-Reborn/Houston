# `/api/v1/me`

The signed-in account: name, karma, mail and moderator flags. Apollo's `-[RDKClient updateCurrentUserWithNewUser:]` copies the reply onto `currentUser`.

## Request

`GET /api/v1/me?api_type=json&raw_json=1` (`me/ios-2026.46.0-2026-11-26/meta.json`). Decision: any `api_type` and `raw_json` are accepted and ignored; any other query parameter declines (`unsupported`).

`/api/me.json` isn't covered: in API-Key-Free mode it's the tweak's own session probe (it checks the cookie session and reads the modhash, which `GetAccount` doesn't have), so it must reach Reddit. Decision: Houston declines it (`unsupported`) and it stays on `.json`.

**What an API-Key-Free account gets without Houston** (`me/ios-2026.46.0-2026-11-26`): the tweak sends `/api/v1/me` to www with the session cookie, and Reddit answers HTTP 200 with only a `features` object (feature flags and experiment variants) and no account fields (`expected/api-v1-me.json`). So Apollo's own identity refresh fills nothing. Users don't see it, because the tweak covers what matters by other routes: the signed-in account is built from `/api/me.json`, the profile's karma comes from `/user/<name>/about.json`, and the Inbox badge from the inbox requests. Translating this endpoint makes `currentUser` correct (`has_mod_mail`, `is_mod` and `has_verified_email` stay stale today); no visible feature is known to depend on it, which is why it's last among the reads.

## Calls

One round: `GetAccount` with `environment: "PRODUCTION"` and `includeIsActionNeeded: true` (copy `me/ios-2026.46.0-2026-11-26/01-GetAccount.request.json`; the same variables in `launch/*`). Reply root `identity`.

- A fresh stored `GetAccount` for the account (README "Store and cache") answers without a call.
- A null `identity`, or any top-level `errors` → decline `failed`. A 401 is retried once with a new token (README "Steps"); other failures per [`transport.md`](../transport.md).

## Reply

A JSON object with the account's fields at the top level. Decision: unwrapped, with no `kind`/`data` envelope, because Apollo's `RDKMe` reads these keys without a `data.` prefix ([`apollo-notes.md`](../apollo-notes.md) "Key paths per model"). The OAuth reply's own shape isn't captured: the only legacy replies with account fields are `/api/me.json`'s (`{kind: "t2", data: {…}}`, `launch/replay-desktop-web/expected/api-me.json`, `me/ios-2026.46.0-2026-11-26/expected/api-me.json`), and tests compare against their `data`.

The keys `RDKMe` reads, with `n` = `identity` and `r` = `identity.redditor`:

| Key | From | Notes |
|---|---|---|
| `name` | `r.name` | Matches in both fixtures |
| `id` | `r.id` without `t2_` | Legacy's `id` has no prefix (`000001` against `t2_000001`) |
| `created_utc` | `n.createdAt`, as epoch seconds (a number with `.0`, as legacy) | Both fixtures' times are scrubbed to the same fixed value, so the conversion is checked but the source isn't |
| `link_karma` | `r.karma.fromPosts` | Matches (1) |
| `comment_karma` | `r.karma.fromComments` | Matches (0) |
| `has_mail` | `n.inbox.unreadCount > 0` | Observed both ways: 0 → `false` (`launch/replay-desktop-web`), 2 → `true` with legacy `inbox_count: 2` (`me/ios-2026.46.0-2026-11-26`) |
| `has_mod_mail` | `n.modMail.isUnread` | `false` against `false` in both; `true` not captured (Decision) |
| `is_mod` | `n.isModerator` | `false` against `false` in both; `true` not captured |
| `has_verified_email` | `n.isEmailVerified` | Matches (`true`) |
| `is_gold` | Decision: `false` | Legacy `false` with an empty `n.paymentSubscriptions`; a Premium account isn't captured |
| `is_friend` | Decision: `false` | Always `false` for oneself; legacy `false` |
| `coins`, `gold_creddits`, `awardee_karma`, `awarder_karma` | Decision: `0` | No GraphQL field; legacy has 0 for all four |

Left out (Decision):
- `over_18` and `pref_no_profanity`: Apollo parses them but never uses them ([`apollo-notes.md`](../apollo-notes.md) "Key paths per model"); a missing key leaves the property at `NO`.
- `features`, `modhash` and legacy's other keys (`inbox_count`, `total_karma`, `subreddit`, `snoovatar_img`, …), which `RDKMe` doesn't read.
- Everything else under `identity`: never rendered. In particular `email`, `phoneNumber` and `linkedIdentities` are personal data Apollo doesn't read.

A suspended account (`n.isSuspended: true`) still renders: legacy returns the account then too (not captured; Decision).

## Store

`GetAccount` is stored for the account (README "Store and cache"). Decision: 30 s, so the mail flags stay close to the inbox; an `ok: true` `MarkNotificationAsRead` evicts it, since the unread count has changed.

## Fixtures

| Fixture | Covers |
|---|---|
| `me/ios-2026.46.0-2026-11-26` | Apollo's `/api/v1/me` request and its cookie reply (`features` only), the tweak's `/api/me.json`, and the Reddit app's `GetAccount`, with two unread inbox items |
| `launch/ios-2026.46.0-2026-11-24` | `GetAccount` at the app's start, no unread mail |
| `launch/replay-desktop-web` | `GetAccount` with the desktop-web token, and `/api/me.json` (`expected/api-me.json`) |

## Test notes

- Compare against `expected/api-me.json`'s `data`, keyed by the table above; skip `created_utc`'s value (scrubbed), check its type.
- `link_karma` and `comment_karma` can change between the GraphQL call and the legacy call; compare loosely.
- Check that no `identity` field outside the table (above all `email`) appears in the reply.

## Not captured

- The OAuth reply of `/api/v1/me` (an API-key account, or a replay to `oauth.reddit.com`).
- `has_mod_mail: true`, a suspended account, and a Premium account.
