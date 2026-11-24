# `/api/vote`

Votes on a post. Legacy form parameters (Reddit's documented API): `id` (a fullname) and `dir` (`1`, `0`, `-1`).

## Calls

`UpdatePostVoteState` with `input: {postId: <id>, voteState: UP | NONE | DOWN}` for `dir` `1`, `0`, `-1`. Reply `updatePostVoteState`: `ok`, `errors`, `voteState`.

**Comment votes** (`id` starting `t1_`) need the comment's vote mutation, which hasn't been captured. Decline them until a capture shows it; the tweak keeps the `.json` route (cookie writes on www work with `X-Modhash`).

## Reply

On `ok: true`: `{}`, as legacy (`write-vote/ios-2026.46.0-2026-11-24/expected/api-vote*.json`). On `ok: false`: decline, so the tweak retries on `.json` and Apollo sees a legacy error if that fails too.

Store: set the post's `voteState` and adjust its `score` by the difference, so a re-render within the store lifetime shows the vote.

## Fixtures

`write-vote/ios-2026.46.0-2026-11-24` (up, down, none, with Apollo's three `/api/vote` replies) and `write-vote/replay-desktop-web` (the same mutations with the web token, all `ok: true`).
