# `/r/<sub>/about.json`

A subreddit's details: header, sidebar, subscription state.

## Calls

One round of two calls, sent together (they're independent):

1. `SubredditsForNames` with `names: ["<sub>"]`. Copy the other variables from `subreddit-feed/replay-desktop-web/*-SubredditsForNames.request.json`. The call takes a list, so subscription details for many subreddits can share one call ([`subreddits-mine.md`](subreddits-mine.md)).
2. `FetchStructuredStyleAndWidgets` with `name: "<sub>"`, `subredditIconSize: {"width": 256}`, `includeHeaderIcon: false` and `headerIconSize: null`, as in `subreddit-feed-sorts/replay-desktop-web/02-FetchStructuredStyleAndWidgets.request.json`. Only its `subredditInfoByName.styles.icon` is used: `community_icon` at 256 px (see "Reply").

Why the second call: `SubredditsForNames` sends `styles.icon` at 64 px and takes no size variable, while legacy's `community_icon` is 256 px. `FetchStructuredStyleAndWidgets` takes the size as a variable; the iOS app sends `{"width": 256}` when it opens a subreddit page, and the website-token replay got the same 256 px URL, signed. Of everything Apollo shows a subreddit icon in, only the tweak's subreddit header draws it large (96 pt) and opens it full screen ([`apollo-notes.md`](../apollo-notes.md) "Subreddit icons"), and that header reads `about.json`. Decision: the extra call is worth it here and not in [`api-info.md`](api-info.md), whose icons are drawn at 16 to 28 pt. Sizes other than 256 haven't been tried; a larger `width` for the full-screen view needs a replay before it's used.

**Store:** a fresh `SubredditsForNames` node and a fresh 256 px icon for the subreddit together answer with no call. A fresh node without a stored icon (it came from subscription details, or the icon call failed) sends only `FetchStructuredStyleAndWidgets`; a stored icon without a fresh node sends only `SubredditsForNames`. Both lifetimes are 10 minutes (README "Store").

**Cost:** two GraphQL calls per `about.json`, one round, so no extra wait. Opening a subreddit sends one `about.json`. The tweak's own subreddit info cache also reads `about.json` for the subreddits it shows; whether those requests reach Houston is the tweak's choice, and if they do, it doubles their GraphQL cost.

The rest of `FetchStructuredStyleAndWidgets` (sidebar widgets, rules, moderators), `GetModerators`, highlights and topics the app also loads belong to separate legacy endpoints or direct features; they aren't part of `about.json`.

## Reply

`{"kind": "t5", "data": {…}}`, rendered per [`things.md`](../things.md) "Subreddit", except `community_icon`: `FetchStructuredStyleAndWidgets`'s `subredditInfoByName.styles.icon`, passed through exactly as sent (README "Signed media URLs"). When that call fails or its `styles.icon` is null, `community_icon` falls back to `SubredditsForNames`'s 64 px `styles.icon` (decision: a safe partial reply, [`transport.md`](../transport.md) "Replies and failures"; a smaller icon is better than declining the whole request). An unknown name (empty `subredditsInfoByNames`), a private subreddit the user can't see, a banned or a quarantined one haven't been captured on either side: decline so the `.json` route answers.

## Fixtures

| Fixture | Covers |
|---|---|
| `subreddit-feed/*` | The private test subreddit (contributor, own flair template, no styles); `expected/r-testsubreddit-about.json` |
| `subreddit-feed-sorts/*` | A large public subreddit with styles (icon, banner, colours); `expected/r-oddlysatisfying-about.json` (replay). `02-FetchStructuredStyleAndWidgets` gives its 256 px icon, the same image (host and path) as `01-SubredditsForNames`'s 64 px one |

## Test notes

`subscribers` drifts between calls; legacy leaves `accounts_active` out of all three `about.json` files while GraphQL has `activeCount` (0 for the test subreddit), so tests skip it; legacy's `is_crosspostable_subreddit: null` counts as `false`. Banner fields: tests compare `banner_background_image` and `mobile_banner_image` by host and path, since their queries differ from legacy's (`things.md` "Subreddit"). The tweak's subreddit header draws `mobile_banner_image`, then `banner_background_image`, then `banner_img`, so with none of them sent it shows no banner.
