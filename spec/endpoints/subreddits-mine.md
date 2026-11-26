# `/subreddits/mine/subscriber.json`, `/subreddits/mine/moderator.json`

The user's subscriptions and moderated subreddits. Apollo walks them in pages of 100 (`limit=100`, then `after` until it's null), one page after another ([`apollo-notes.md`](../apollo-notes.md) "Subscriptions and timing"), and its refresh timer starts the subscriber walk for every signed-in account at once. An account with 1,900 subscriptions spent about 80 legacy requests per walk.

## Calls

One `CommunityDrawerItemsV2` with `pageSize: 1000`, empty page cursors and an empty `recentlyVisitedSubredditIds` (copy from `launch/replay-desktop-web/*-CommunityDrawerItemsV2.request.json`). It returns both lists at once:

- subscriber: `identity.subscribedSubredditInfos.edges[].node`
- moderator: `identity.redditor.moderatedSubreddits.edges[].node`

Each list has its own `pageInfo`; when `hasNextPage` is true, call again with that list's cursor (`subscribedSubredditsPageCursor` or `moderatedSubredditsPageCursor`) until it's false. With 1000 per call, nearly every account needs one call for everything.

**Cache:** one reply answers both endpoints and every page of a walk for 60 s (README "Store and cache"). Because page sizes are free (README "What Apollo reads"), the first legacy page returns **every** subreddit with `after: null`, so Apollo's walk ends after one request.

`/subreddits/mine/contributor.json` isn't in the drawer reply; decline it.

## Reply

A `Listing` of `t5`, `after: null`, `before: null`.

The drawer node is thin: `id`, `name`, `prefixedName`, `type`, `isNsfw`, `isQuarantined`, `isSubscribed`, `isFavorite`, `modPermissions` and `styles` (with `icon`, `legacyIcon`, `primaryColor`, `legacyPrimaryColor`, banners). From it, render per [`things.md`](../things.md) "Subreddit":

| Legacy | From the drawer |
|---|---|
| `id`, `display_name`, `url` (`/r/<name>/`), `subreddit_type`, `over18` | `id`, `name`, `type`, `isNsfw` |
| `user_is_subscriber` | `isSubscribed` (`true` for the subscriber list) |
| `user_is_moderator` | `modPermissions != null`, and `true` for every item of the moderator list |
| `icon_img`, `community_icon`, `key_color`, `primary_color` | `styles`, as in [`things.md`](../things.md) |

Not in the drawer: `subscribers`, `title`, `public_description`, `created_utc`, `submit_text`, `accounts_active`, flair settings and the other `about.json` fields. Decision: render them as defaults ([`things.md`](../things.md) "Subreddit", "Defaults when the node is partial": `subscribers: 0`, `title: ""`, `public_description: ""`, `created_utc: 0`, …), and check in the simulator whether any of Apollo's subscription screens shows them. If one does, fill them with `SubredditsForNames` in batches of names (it takes a list; batches above 1 name haven't been captured, so confirm the limit with a replay first) and cache them for 10 minutes.

**Order.** Legacy and the drawer return the same subreddits in different orders (`launch/replay-desktop-web`: 5 subreddits, neither alphabetical). Render in drawer order, and check in the simulator whether any Apollo screen depends on legacy's order (not checked).

## Fixtures

| Fixture | Covers |
|---|---|
| `launch/ios-2026.46.0-2026-11-24` | The app's drawer call |
| `launch/replay-desktop-web` | Web token; `expected/subreddits-mine-subscriber.json` (`limit=100`, the same 5 subreddits) |

No fixture has a moderated subreddit or more than one page; the moderator list is empty in both.

## Test notes

Compare as sets of `display_name`, then per subreddit the fields the drawer provides.
