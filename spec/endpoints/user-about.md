# `/user/<name>/about.json`

A user's profile header: karma, age, moderator and follow state. Apollo also fetches it for a post's author when a thread opens (every `edge-*` and `post-detail` scenario has an `expected/user-*-about.json`).

## Calls

`GetRedditorByNameApollo` with `name` (copy the other variables from `user/replay-desktop-web/01-GetRedditorByNameApollo.request.json`). Reply root `redditorInfoByName`.

## Reply

`{"kind": "t2", "data": {…}}`, rendered per [`things.md`](../things.md) "User". In `user/replay-desktop-web` the karma, `is_gold`, `is_mod`, `has_verified_email` and `created_utc` all matched legacy.

`[deleted]` (Apollo asks for it when a post's author is deleted: `edge-deleted/ios-2026.46.0-2026-11-24/expected/user-5bdeleted-5d-about.json`) never reaches GraphQL: Houston answers it without a call, with the reply that fixture holds: HTTP 404, `{"message": "Not Found", "error": 404}`. Unknown and suspended users: not captured. Decision: a null `redditorInfoByName` declines with `code: "not-found"`; any other failure per [`transport.md`](../transport.md) (`failed`).

## Fixtures

| Fixture | Covers |
|---|---|
| `user/*` | An active user (moderator, gold, verified); `expected/user-user_1-about.json` (replay) |
| `user-self/*` | The alt itself; `expected/user-houston_test_user-about.json` (replay; its `created_utc` is scrubbed) |
| `edge-*/*`, `post-detail/*` | Post authors' `about.json`, with no matching `GetRedditorByNameApollo` call; use them as extra field checks once replays add the call |
