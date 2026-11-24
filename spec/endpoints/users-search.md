# `/users/search.json`

User search.

## Calls

`SearchDynamic` with `query` and `searchComponentOptions` `pane: people` (copy from `search/replay-desktop-web/08-SearchDynamic.request.json`). Results are `SearchAuthor` children with the user under `author`; **5 per page**.

Paging as in [`search.md`](search.md). A legacy page of 25 would take 5 calls; legacy itself returned only 23 users and `after: null` for the captured query, so stop at `hasNextPage: false` and don't chase a full page beyond 5 calls (page sizes are free).

## Reply

A `Listing` of `t2`. `author` carries `id`, `name`, `displayName`, `icon`, `karma.total` and `profile`; render per [`things.md`](../things.md) "User" with `link_karma` = `karma.total` and `comment_karma: 0` (the split isn't in the result), other fields defaulted. The order matched legacy's in the replay.

## Fixtures

`search/*` (call 11 in the iOS capture, 08 in the replay); `search/replay-desktop-web/expected/users-search.json` (23 users).
