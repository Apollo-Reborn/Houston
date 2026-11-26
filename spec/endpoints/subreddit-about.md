# `/r/<sub>/about.json`

A subreddit's details: header, sidebar, subscription state.

## Calls

`SubredditsForNames` with `names: ["<sub>"]`. Copy the other variables from `subreddit-feed/replay-desktop-web/*-SubredditsForNames.request.json`. The call takes a list, so subscription details for many subreddits can share one call ([`subreddits-mine.md`](subreddits-mine.md)).

The sidebar widgets (`FetchStructuredStyleAndWidgets`), moderators (`GetModerators`), highlights and topics the app also loads are separate legacy endpoints or direct features; they aren't part of `about.json`.

## Reply

`{"kind": "t5", "data": {…}}`, rendered per [`things.md`](../things.md) "Subreddit". An unknown name (empty `subredditsInfoByNames`), a private subreddit the user can't see, a banned or a quarantined one haven't been captured on either side: decline so the `.json` route answers.

## Fixtures

| Fixture | Covers |
|---|---|
| `subreddit-feed/*` | The private test subreddit (contributor, own flair template, no styles); `expected/r-testsubreddit-about.json` |
| `subreddit-feed-sorts/*` | A large public subreddit with styles (icon, banner, colours); `expected/r-oddlysatisfying-about.json` (replay) |

## Test notes

`subscribers` drifts between calls; legacy leaves `accounts_active` out of all three `about.json` files while GraphQL has `activeCount` (0 for the test subreddit), so tests skip it; legacy's `is_crosspostable_subreddit: null` counts as `false`. `header_img` was a different image in one pairing (`legacyBannerBackgroundImage`); confirm with a fresh replay before treating it as a bug.
