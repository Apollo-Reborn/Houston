# `/api/save`, `/api/unsave`

Saves and unsaves a post or a comment. Apollo's form (`write-save/ios-2026.46.0-2026-11-24/meta.json`): `id` (a fullname), `api_type=json`, `raw_json=1`; `category` (save folders, Reddit Premium) isn't translated: decline a request that sets it.

## Calls

| `id` | Mutation | `saveState` |
|---|---|---|
| `t3_…` | `UpdatePostSaveState` with `input: {postId, saveState}` | `SAVED` for save, `NONE` for unsave |
| `t1_…` | `UpdateCommentSaveState` with `input: {commentId, saveState}` | same |

Replies carry `ok` and `errors`.

## Reply

`{}` on `ok: true` (`write-save/ios-2026.46.0-2026-11-24/expected/api-save*.json`, `api-unsave*.json`). On `ok: false`, decline. Store: set `isSaved` on the entity.

## Fixtures

`write-save/ios-2026.46.0-2026-11-24` (post and comment, save and unsave, with Apollo's replies) and `write-save/replay-desktop-web` (web token, all `ok: true`).
