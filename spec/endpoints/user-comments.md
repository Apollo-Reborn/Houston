# `/user/<name>/comments.json`

A user's comments.

## Calls

`UserComments` with `name`, `sort: NEW`, `range: ALL`, and `after` on later pages (copy the rest from `user/replay-desktop-web/06-UserComments.request.json`). Reply root `redditorInfoByName.comments`; 25 comments per call. Decision: one call per legacy page whatever Apollo's `limit` (a `limit=100` page gets 25 comments; Apollo accepts any page size, README "What Apollo reads"). `pageInfo.endCursor` is the base64 of the last comment's fullname (`dDFf…` = `t1_…`), so `after` works like a feed cursor (README "Cursors").

| Legacy `sort` | GraphQL | Seen |
|---|---|---|
| `new` | `sort: NEW`, `range: ALL` | Yes |
| `hot`, `top`, `controversial` (with `t`) | not captured | Decline |

## Reply

A `Listing` of `t1`, `after` = the decoded `pageInfo.endCursor` (README "Cursors"; it is the last comment's fullname in every fixture), or `null` when `hasNextPage` is false. Each comment is rendered per [`things.md`](../things.md) "Comment", plus the post fields a user listing carries, from the node's `postInfo`:

| Legacy | Source |
|---|---|
| `link_id` | `postInfo.id` |
| `link_title` | `postInfo.title` |
| `subreddit`, `subreddit_id` | `postInfo.subreddit.name`, `.id`. When `postInfo` is a `DeletedSubredditPost` (it then has only `id`, `isNsfw` and `title`; `user-self/replay-desktop-web/04-UserComments.response.json`), `subreddit` comes from the comment's `permalink` (`/r/<sub>/comments/…`) and `subreddit_id` from a stored `SubredditsForNames` entry, else absent. Legacy still has both there (`expected/user-houston_test_user-comments.json`); tests skip `subreddit_id` for it |
| `parent_id` | `parent.id`, or `postInfo.id` when `parent` is null (a top-level comment) |
| `over_18` | `postInfo.isNsfw` |
| `replies` | `""` |

Legacy also sends `link_author`, `link_permalink`, `link_url` and `num_comments`; Apollo's comment model reads `link_author` only ([`apollo-notes.md`](../apollo-notes.md) "Models"), which `postInfo` doesn't carry. Leave it out (Apollo shows the comment without it) unless running it in the simulator shows a screen that needs it, in which case the posts can be batched through `FeedPostDetailsByIds`.

## Fixtures

| Fixture | Covers |
|---|---|
| `user/*` | Two pages of an active user's comments; `expected/user-user_1-comments.json` (replay, 25) |
| `user-self/*` | The alt's comments; `expected/user-houston_test_user-comments.json` |
