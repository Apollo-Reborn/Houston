# `/users/search.json`

User search.

## Calls

iOS `SearchDynamic` (decision: this endpoint stays on the iOS operation on purpose; no Android people search was extracted) with `query` and `searchComponentOptions` `pane: people` (copy from `search/replay-desktop-web/13-SearchDynamic.request.json`). Results are `SearchAuthor` children with the user under `author`; **5 per page**.

Decision: this endpoint uses the **fill to `limit`** mode of [`search.md`](search.md), capped at 5 search calls per page. A legacy page of 25 would take 5 calls; legacy itself returned only 23 users and `after: null` for the captured query, so stop at `hasNextPage: false` and don't chase a full page beyond 5 calls (page sizes are free).

## Reply

A `Listing` of `t2`. `author` carries `id`, `name`, `displayName`, `icon`, `karma.total` and `profile`; render per [`things.md`](../things.md) "User", with `created_utc` from `author.profile.createdAt` and the rest defaulted. Decision: `link_karma` = `karma.total` and `comment_karma: 0`, since the result has only the total; legacy's split differs (`search/replay-desktop-web/expected/users-search.json`: the totals match, the split doesn't). `icon_img`, which legacy also sends, isn't in Apollo's user model ([`apollo-notes.md`](../apollo-notes.md) "Models"), so it's left out. The order matched legacy's in the replay.

## Fixtures

`search/*` (call 11 in the iOS capture, 13 in the replay); `search/replay-desktop-web/expected/users-search.json` (23 users).
