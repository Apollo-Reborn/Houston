# `/user/<name>/overview.json`

A user's posts and comments together, newest first. Apollo's default profile tab. There's no overview operation: Houston merges the two lists.

## Calls

Both, for the same user:

- posts: `ProfileFeedSdui` (`sort: NEW`) + `FeedPostDetailsByIds`, as in [`user-submitted.md`](user-submitted.md);
- comments: `UserComments` (`sort: NEW`, `range: ALL`), as in [`user-comments.md`](user-comments.md).

The two are independent and can go out together. Only `sort=new` is covered; decline the others.

## Merging

1. Keep a buffer of fetched posts and one of fetched comments, each with its own GraphQL cursor and `hasNextPage`.
2. Repeatedly take the newer head (`createdAt`) of the two buffers; refill a buffer from its operation when it runs empty and has more.
3. Stop at `limit` items, or when both lists are exhausted.

In both replays this reproduced the legacy first page exactly: the same 25 items in the same order (`user/replay-desktop-web`: 24 comments and 1 post; `user-self/replay-desktop-web`).

## Cursor

Legacy's `after` is the last item's fullname (`t3_…` or `t1_…`), but continuing needs both GraphQL cursors and the leftovers in both buffers. So `after` is a stored token (README "Cursors"), e.g. `t3_hz-<key>`, holding:

- the posts cursor and the comments cursor,
- the leftovers of each buffer.

A missing token gives an empty page with `after: null` (README "Cursors"). Overview data lives 2 minutes; Apollo's next page usually comes within that, and the user can pull to refresh otherwise.

The merged walk shares the store with [`user-submitted.md`](user-submitted.md) and [`user-comments.md`](user-comments.md): switching tabs within the lifetime costs no calls.

## Reply

A `Listing` mixing `t3` and `t1`, rendered as in those two specs.

## Fixtures

`user/*` and `user-self/*` hold all four calls and `expected/user-*-overview.json` (replays).
