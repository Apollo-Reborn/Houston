# `/subreddits/search.json`

Subreddit search.

## Calls

iOS `SearchDynamic` (decision: this endpoint stays on the iOS operation on purpose; no Android community search was extracted, and this one already works without a details call) with `query` and `searchComponentOptions` `pane: communities` (copy from `search/replay-desktop-web/09-SearchDynamic.request.json`), `after` on later pages. Results are `SearchCommunity` children with the subreddit under `community`; **10 per page**.

Decision: this endpoint uses the **fill to `limit`** mode of [`search.md`](search.md) (not the adaptive mode posts use, because there's no details call and 3 calls give a full page): search calls until `limit` (3 calls for 25), then the leftovers and the cursor behind a stored token.

## Reply

A `Listing` of `t5`. `community` carries `id`, `name`, `path`, `prefixedName`, `publicDescriptionText`, `subscribersCount`, `isNsfw`, `isQuarantined`, `isSubscribed` and `styles` (`icon`, `legacyIcon`); render those per [`things.md`](../things.md) "Subreddit" and the rest with that section's "Defaults when the node is partial" (decision). If running it in the simulator shows Apollo's search results need more (`title`, `subreddit_type`), batch the names through `SubredditsForNames`.

The order matched legacy's in the replay.

## Fixtures

`search/*` (call 08 in the iOS capture, 09 in the replay); `search/replay-desktop-web/expected/subreddits-search.json` (25 subreddits).
