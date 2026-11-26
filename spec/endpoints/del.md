# `/api/del`

Deletes the user's own post or comment. Apollo's form (`write-comment/ios-2026.46.0-2026-11-24/meta.json`): `id` (a fullname), `api_type=json`, `raw_json=1`.

## Calls

| `id` | Mutation |
|---|---|
| `t1_…` | `DeleteComment` with `pk: <id>` |
| `t3_…` | `DeletePost` with `pk: <id>` |

`pk` is a top-level variable, not inside `input`. Replies carry `ok` and `errors`.

## Reply

`{}` on `ok: true` (`write-comment/ios-2026.46.0-2026-11-24/expected/api-del*.json`). On `ok: false`, decline.

Store: drop the comment entity, or evict the post (decision: evicting is simplest; the next read fetches the post again and gets its deleted form).

## Fixtures

`write-comment/*` (two comment deletes, with Apollo's replies) and `write-submit/*` (a post delete; Apollo's own delete wasn't captured because its submit failed).
