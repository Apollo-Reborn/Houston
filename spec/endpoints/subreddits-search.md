# `/subreddits/search.json`

Subreddit search.

## Calls

`SearchDynamic` with `query` and `searchComponentOptions` `pane: communities` (copy from `search/replay-desktop-web/05-SearchDynamic.request.json`), `after` on later pages. Results are `SearchCommunity` children with the subreddit under `community`; **10 per page**.

Paging as in [`search.md`](search.md): calls until `limit` (3 calls for 25), leftovers and the cursor behind a stored token.

## Reply

A `Listing` of `t5`. `community` carries `id`, `name`, `path`, `prefixedName`, `publicDescriptionText`, `subscribersCount`, `isNsfw`, `isQuarantined`, `isSubscribed` and `styles` (`icon`, `legacyIcon`); render those per [`things.md`](../things.md) "Subreddit" and default the rest. If running it in the simulator shows Apollo's search results need more (`title`, `subreddit_type`), batch the names through `SubredditsForNames`.

The order matched legacy's in the replay.

## Fixtures

`search/*` (call 08 in the iOS capture, 05 in the replay); `search/replay-desktop-web/expected/subreddits-search.json` (25 subreddits).
