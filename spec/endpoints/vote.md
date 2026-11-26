# `/api/vote`

Votes on a post. Apollo's form (`write-vote/ios-2026.46.0-2026-11-24/meta.json`): `id` (a fullname), `dir` (`1`, `0`, `-1`), `api_type=json`, `raw_json=1`.

## Calls

`UpdatePostVoteState` with `input: {postId: <id>, voteState: UP | NONE | DOWN}` for `dir` `1`, `0`, `-1`. Reply `updatePostVoteState`: `ok`, `errors`, `voteState`.

**Comment votes** (`id` starting `t1_`) need the comment's vote mutation, which hasn't been captured. Decline them until a capture shows it, and decline any `id` that isn't `t3_` or any other `dir`; the tweak keeps the `.json` route (cookie writes on www work with `X-Modhash`).

## Reply

On `ok: true`: `{}`, as legacy (`write-vote/ios-2026.46.0-2026-11-24/expected/api-vote*.json`). On `ok: false`: decline, so the tweak retries on `.json` and Apollo sees a legacy error if that fails too. A vote is idempotent (it sets a state rather than toggling), so the retry is safe even if the mutation had applied. Don't update the store on `ok: false`. `errors[].code` was `null` in the only captured failure; it isn't used.

Decision: on `ok: true`, set the stored post's `voteState` and adjust its `score` by the difference (new vote − old vote), so a re-render within the store lifetime shows the vote. A post that isn't in the store is left alone.

## Fixtures

`write-vote/ios-2026.46.0-2026-11-24` (up, down, none, with Apollo's three `/api/vote` replies) and `write-vote/replay-desktop-web` (the same mutations with the web token, all `ok: true`).
