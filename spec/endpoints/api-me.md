# `/api/v1/me`

The signed-in account: name, karma, mail and moderator flags. Apollo fetches it with `-[RDKClient currentUserWithCompletion:]`, which parses the whole reply with `+[MTLJSONAdapter modelOfClass:fromJSONDictionary:error:]` into `RDKMe`, and `-[RDKClient updateCurrentUserWithCompletion:]` passes the result to `-[RDKClient updateCurrentUserWithNewUser:]`, which copies it onto `currentUser` ([`apollo-notes.md`](../apollo-notes.md) "Key paths per model").

## Request

`GET /api/v1/me?api_type=json&raw_json=1` (`me/ios-2026.46.0-2026-11-26/meta.json`). Decision: any `api_type` and `raw_json` values are accepted and ignored. Anything else declines (`unsupported`): another query parameter, another method, and other path forms such as `/api/v1/me.json` (not seen from Apollo).

`/api/me.json` isn't covered. Apollo never requests it (the path isn't in its binary); in API-Key-Free mode it's Apollo-Reborn's own session probe, which checks that the cookie session works and reads the `modhash`. `GetAccount` can't answer either: it proves the token, not the cookie, and has no `modhash`. Decision: Houston declines it (`unsupported`, as for any path not in the README's Endpoints table) and it stays on `.json`.

**What an API-Key-Free account gets without Houston** (`me/ios-2026.46.0-2026-11-26`): the tweak sends `/api/v1/me` to www with the session cookie, and Reddit answers HTTP 200 with only a `features` object (feature flags and experiment variants) and no account fields (`expected/api-v1-me.json`). `RDKMe` parses that into a model whose properties are all empty, and `updateCurrentUserWithNewUser:` copies it with no check, so each refresh resets `currentUser`'s `linkKarma`, `commentKarma`, `hasMail`, `hasModeratorMail`, `hasVerifiedEmailAddress`, `isGold`, `isFriend`, `isMod`, `over18`, `inboxCount` and `totalCoins` to zero or `NO`. Users don't see it, because the tweak covers what's visible by other routes: the signed-in account is built from `/api/me.json`, the profile's karma comes from `/user/<name>/about.json`, and the Inbox badge from the inbox requests. Translating this endpoint makes `currentUser` correct, except `inboxCount` and `totalCoins`, which still reset to 0 on every refresh: no key in `RDKMe`'s or `RDKUser`'s key paths fills `inboxCount`, and `coins` is a Decision `0` (below). No visible feature is known to depend on it, which is why it's last among the reads.

## Calls

One round: `GetAccount` with `environment: "PRODUCTION"` and `includeIsActionNeeded: true` (copy `me/ios-2026.46.0-2026-11-26/01-GetAccount.request.json`; the same variables in `launch/*`). Reply root `identity`.

- A fresh stored `GetAccount` for the account (README "Store and cache") answers without a call.
- Decision: if `identity`, or any field the table below reads (or an object on its path, such as `identity.redditor.karma`), is null or missing → decline `failed`.
- Decision: if `identity.redditor.name` isn't the request's `username` (compared case-insensitively), decline `failed` and store nothing, so one account's identity never lands on another's `currentUser`.
- Every other reply per [`transport.md`](../transport.md): a stale hash declines `stale-hash`, a 429 `rate-limited`, other `errors` `failed`, and a 401 is retried once with a new token (README "Steps").

## Reply

A JSON object with the account's fields at the top level. Decision: unwrapped, with no `data` envelope. `currentUserWithCompletion:` parses the reply itself as an `RDKMe`, whose key paths have no `data.` prefix, so a `{kind, data}` envelope would leave every property empty. The OAuth reply's own shape isn't captured: the only legacy replies with account fields are `/api/me.json`'s (`{kind: "t2", data: {…}}`, `launch/replay-desktop-web/expected/api-me.json`, `me/ios-2026.46.0-2026-11-26/expected/api-me.json`), and tests compare against their `data`.

The keys `RDKMe` reads, with `n` = `identity` and `r` = `identity.redditor`:

| Key | From | Notes |
|---|---|---|
| `kind` | Decision: `"t2"` | `RDKThing`'s key path, inherited and unprefixed. Not in `/api/me.json`'s `data`; sent so a fullname built from `currentUser` is right |
| `name` | `r.name` | Matches in both fixtures |
| `id` | `r.id` without `t2_` | Legacy's `id` has no prefix (`000001` against `t2_000001`) |
| `created_utc` | `n.createdAt`, as epoch seconds (a number) | Both fixtures' times are scrubbed to the same fixed value, so the conversion is checked but the source isn't |
| `link_karma` | `r.karma.fromPosts` | Matches (1) |
| `comment_karma` | `r.karma.fromComments` | Matches (0) |
| `has_mail` | `n.inbox.unreadCount > 0` | Observed both ways: 0 → `false` (`launch/replay-desktop-web`), 2 → `true` with legacy `inbox_count: 2` (`me/ios-2026.46.0-2026-11-26`) |
| `has_mod_mail` | Decision: `n.modMail.isUnread` | `false` against `false` in both. Which modmail it counts, and `true`, aren't captured (legacy's `new_modmail_exists` is `null` in both) |
| `is_mod` | Decision: `n.isModerator` | `false` against `false` in both; `true` isn't captured |
| `has_verified_email` | Decision: `n.isEmailVerified` | `true` against `true`, but so is `r.isVerified` in every fixture, so the fixtures can't tell them apart. The legacy key means a verified email (`things.md` "User" uses `isVerified` for other users, whose email isn't visible) |
| `is_gold` | Decision: `false` | `GetAccount` has no `isGilded` (the field `things.md` "User" uses). Legacy `false` with an empty `n.paymentSubscriptions`; a Premium account isn't captured |
| `is_friend` | Decision: `false` | Always `false` for oneself; legacy `false` |
| `coins`, `gold_creddits`, `awardee_karma`, `awarder_karma` | Decision: `0` | No GraphQL field; legacy has 0 for all four |

Left out (Decision):
- `over_18` and `pref_no_profanity`: Apollo parses them but never uses them ([`apollo-notes.md`](../apollo-notes.md) "Key paths per model"); a missing key leaves the property at `NO`, and `updateCurrentUserWithNewUser:` copies that `NO` onto `currentUser` on every refresh (legacy has `over_18: true` in both fixtures), which nothing reads.
- `data.subreddit.user_is_subscriber`, inherited from `RDKUser` (whether one follows a user), which has no meaning for oneself and no `data.` object here.
- `features`, `modhash` and legacy's other keys (`inbox_count`, `total_karma`, `subreddit`, `snoovatar_img`, …), which `RDKMe` doesn't read. A `features` object from a cookie `/api/v1/me` is never stored or merged.
- Everything else under `identity`: never rendered. In particular `email`, `phoneNumber`, `linkedIdentities` and `preferences` (which holds `preferredLanguages`) are personal data Apollo doesn't read.

Decision: a suspended account (`n.isSuspended: true`) renders like any other; what legacy returns for one isn't captured.

## Store

`GetAccount` is stored for the account (README "Store and cache"). Decision: 30 s, so the mail flags stay close to the inbox; an `ok: true` `MarkNotificationAsRead` evicts it, since the unread count has changed ([`message-inbox.md`](message-inbox.md) "Marking read").

Decision: reads marked outside Houston (`/api/read_message`, `/api/read_all_messages`, or `mark=true` on an inbox read Houston declined) don't evict it, so `has_mail` can stay `true` for up to 30 s after them. An inbox reply doesn't update the stored `GetAccount` either: the notification feed holds unread types the inbox drops (gamification items in `inbox-open-reply`), so its unread items needn't match `unreadCount`.

## Fixtures

| Fixture | Covers |
|---|---|
| `me/ios-2026.46.0-2026-11-26` | Apollo's `/api/v1/me` request and its cookie reply (`features` only), the tweak's `/api/me.json`, and the Reddit app's `GetAccount`, with two unread inbox items |
| `launch/ios-2026.46.0-2026-11-24` | `GetAccount` at the app's start, no unread mail |
| `launch/replay-desktop-web` | `GetAccount` with the desktop-web token, and `/api/me.json` (`expected/api-me.json`) |

## Test notes

- Compare against `expected/api-me.json`'s `data`, keyed by the table above, values and JSON types. `created_utc` is the same scrubbed time on both sides, so an exact compare checks the conversion (not the source); compare it as a number, since Foundation may write `1577836800.0` as `1577836800`.
- Expected differences: `kind` is Houston's only (not in `data`); `over_18`, `pref_no_profanity`, `inbox_count`, `modhash` and legacy's other unread keys are legacy's only. A keyed diff skips them.
- `link_karma` and `comment_karma` can change between the GraphQL call and the legacy call; compare loosely.
- Check that the reply has no `data` key, and that no `identity` field outside the table (above all `email`) appears in it.

## Not captured

- The OAuth reply of `/api/v1/me` (an API-key account, or a replay to `oauth.reddit.com`).
- `has_mod_mail: true`, `is_mod: true`, a suspended account, and a Premium account.
