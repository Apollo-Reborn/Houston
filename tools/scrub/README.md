# Fixture scrubber

Turns a Proxyman HAR export into a fixture folder with no tokens, cookies, device IDs, account identity or other people's writing, and checks fixtures for anything that slipped through. Python 3.9+, standard library only.

```bash
python3 tools/scrub/scrub.py import capture.har --scenario post-detail --source ios-2026.47 \
    --date 2026-11-23 --account-type api-key-free-ratelimited --out fixtures/
python3 tools/scrub/scrub.py check fixtures/
python3 -m unittest discover tools/scrub/tests
```

## Before the first import

Copy `scrub.local.example.json` to `scrub.local.json` (gitignored) and fill in the real values for every account you capture with:

| Key | Used for |
|---|---|
| `accounts[]` | `username`, `user_id` (`t2_…`), `email`, `display_name`, `extra_ids` (e.g. the profile subreddit's `t5_…`), `avatar_urls`. The first account becomes `houston_test_user` / `t2_000001`, the second `houston_test_alt` / `t2_000002`. |
| `keep_text_subreddits` | Real names (any case) of subreddits whose post and comment text is kept as is (your private test subreddit). Text everywhere else is replaced. |
| `subreddit_renames` | Optional `{"RealName": "FakeName"}` if the test subreddit's name itself shouldn't be published. A subreddit named like one of the accounts gets `houston_test_sub` unless it's renamed here (in `subreddit`, `*SubredditName`, `r/…`, `self.<name>` domains, old-reddit `data-subreddit="…"`, MetadataCell `detailsLink`, and a Subreddit's `title` when it's just the name); plain-text mentions of that name (without `r/`) still become the account's placeholder. |
| `extra_secrets` | Any other exact strings to remove (and to fail the check on). |

Configured usernames, display names and `subreddit_renames` keys of 4 or more characters are matched anywhere, in any case, including inside words, URLs and title slugs (`r<name>_lounge`), both when importing and in `check`. In a lowercase slug the placeholder is lowercased too, and a subreddit placeholder wins over the account one. Names shorter than 4 characters are only matched as whole words, to avoid false positives; put such a name in `extra_secrets` if it must never appear (matched anywhere, any case).

Without this file the import still runs, but the capturing account's name is only caught where it appears in a known field, and `check` can't look for it.

## What `import` does

- **Keeps** GraphQL calls (`gql-fed.reddit.com`, `cf.gql-fed.reddit.com`, `gql.reddit.com`, `/svc/shreddit/graphql`) `GET` legacy `.json` reads on `www`/`oauth`/`old.reddit.com`, `POST /api/morechildren.json` (a read), and Apollo's legacy writes `POST /api/vote`, `/api/save`, `/api/unsave`, `/api/comment`, `/api/editusertext`, `/api/del`, `/api/submit`. Their form bodies are kept as parsed fields under `form` in `meta.json`, with `uh` dropped (the `X-Modhash` header is dropped by the header allowlist). Fullnames in `id`/`thing_id` and the subreddit in `sr` get the import's placeholders; `text`/`title` follow the keep-text rule for the subreddit (from `sr`, or the post/comment named). Everything else in the HAR is dropped.
- **Writes** `fixtures/<scenario>/<source>-<date>/`: `meta.json` (client, version, date, account type, hosts, scrubber version, and every call in capture order), `NN-<operationName>.request.json` / `.response.json`, and `expected/<endpoint-slug>.json` for each legacy reply.
- **Headers:** only `content-type`, `accept` and `x-ratelimit-used/remaining/reset` survive.
- **Requests:** method, host, path, query, `operationName`, `variables`, `extensions.persistedQuery` (and a raw `query` string, if the client sent one instead of a hash). Query parameters that look like secrets are dropped; `csrf_token` and similar body keys are removed.
- **Tokens and secrets:** JWTs, `Bearer`/`Basic` values, emails, and keys such as `token_v2`, `loid*`, `csrf_token`, `modhash`, `*Token`, push tokens and device/vendor IDs are removed or blanked. UUID-shaped tokens (e.g. `pdpConsistencyToken`) become a fixed UUID.
- **People:** other users become `user_1`, `user_2`, … everywhere they appear (fields, `u/…`, `/user/…`, `u_…`). Profile display names, bios and user-chosen flair text are replaced. User flair richtext keeps its element list on both sides: GraphQL `authorFlair.richtext` (a JSON string) and legacy `author_flair_richtext` have their text elements' `t` replaced and their emoji `a`/`u` kept, so the two match.
- **Text:** titles (Android's `postTitle` too), bodies, markdown, richtext, HTML, previews, subreddit descriptions and permalink title slugs are replaced with placeholders unless the subreddit is on `keep_text_subreddits`. Inbox and chat messages are always replaced. When a reply doesn't say which subreddit it belongs to, the text is replaced (a legacy comment's `subreddit` also tells the importer its post's subreddit, so a GraphQL comment on a deleted post follows the same rule). Literal tombstone bodies (`[removed]`, `[deleted]`, bare or in md HTML) are never replaced. Server-driven post cells (`CellGroup` in feeds, related posts and crosspost inner posts) each take their subreddit from their own `MetadataCell` (`r/<name>`) or `groupId`; inside `RelatedPostsFeedUnit` and `CrossPostCell` nothing is inherited from the page, so an unknown group's `TitleCell`/`PreviewTextCell`/video titles are replaced. Mod-written subreddit rules (`SubredditRule` name and violation reason) and moderators' `AuthorFlair` text in sidebar widgets count as other people's text. In user operations (`GetRedditorByNameApollo`, `UserComments`, `UserTrophies`, `Profile…`) the `name`/`username` variable is a username and gets that user's placeholder. A GraphQL request's `name`/`subredditName` variable tells the importer which subreddit a reply such as `FetchStructuredStyleAndWidgets` belongs to.
- **Account fields:** email, phone, country, geo and similar personal keys are redacted (`GetAccount`, `/api/me.json`, prefs). The capturing account's creation time (`Identity.createdAt`, `created`/`created_utc` in its own `t2`) becomes 2020-01-01T00:00:00Z. Its profile subreddit `u_<name>` becomes `u_houston_test_user`.
- **IDs:** every `t1_`–`t9_` ID seen in the scenario gets one fake base36 ID, used in every file (requests, replies, `expected/`), including bare IDs in `id` fields, permalinks, URLs (IDs seen only in a `/comments/<post>/<slug>/<comment>/` path or a `redd.it/<post>` link are learned from there), legacy `more` stubs (`children`, `id`, `name`, `parent_id`) and `morechildren`'s `children`, `id` and `link_id` (IDs listed only there are remapped too), and composite IDs such as `t3_<id>_comment_forest` or `CarouselVideoPostComponentt3_<id>` (a fullname glued to a CamelCase word). Fullnames after `_` in old-reddit HTML (`thing_t1_<id>`, from `/api/comment` and `/api/editusertext` replies) are replaced too. A bare ID with no `t1_`–`t9_` prefix followed by `_` is left alone, so snake_case words aren't touched. Base64 strings that decode to text (feed cursors) are decoded, rewritten and re-encoded; `commenttree:<post>,…` comment cursors are rewritten too.
- **Rich-text mentions:** in rich-text documents (serialised `richtext` strings, escaped or not, and parsed documents), a `u/` element's `t` gets the user's placeholder and an `r/` element's `t` follows the subreddit rules (renamed or `houston_test_sub` only when needed). Only that value changes; the rest of the string is kept byte for byte.
- **Self-post domains:** a post's `domain` is normally `self.<its subreddit>` and follows the subreddit rules. When it names something else (`self.u_<user>`, or a user's name), it gets that user's placeholder. `check` flags a `self.` domain that names neither the post's subreddit nor a placeholder. It also flags a post's `title`/`postTitle` that isn't a placeholder when its subreddit doesn't keep text.
- **Poll options:** option IDs (`optionId`, `selectedOptionId`, `PostPollOption.id`, legacy `poll_data` `options[].id`, `user_selection`, `resolved_option_id`) become zero-padded numbers (`00000001`, …), the same in requests, GraphQL replies and legacy replies. Options without an `id` (Android's post fragment) are left as they are.
- **Media:** URLs on Reddit's media hosts keep their host, extension and `width`/`height`/`format`/`auto`/`crop` parameters; the path becomes `houstonmediaNNNN` and `s=` signatures are dropped. The same media ID in `previewMediaId`, `media_metadata` keys and similar fields gets the same placeholder. An all-lowercase last path segment (an emoji or subreddit name, as in emoji URLs) is never treated as a media ID.
- **Debug table:** the real → placeholder table is written to `fixtures/<scenario>/<source>-<date>.map.local.json` (gitignored).
- **Fails closed:** output goes to a temporary folder first; if `check` finds anything there, the folder is deleted and the import exits non-zero.

## What `check` does

`check.py` shares no code with the import. It scans every file (JSON paths in the report) for JWTs, `Bearer`/`Basic` values, `token_v2`, `reddit_session`, `csrf_token`, `loid`, `session_tracker`, cookie headers, `Authorization`, device-ID and `x-reddit-*` headers, push tokens, email addresses, and any header outside the allowlist. A post `CellGroup` whose `MetadataCell` says `r/<name>` must have placeholder `TitleCell`/`PreviewTextCell`/video titles unless `<name>` is a kept subreddit: `houston_test_sub*`, `HoustonPrivateTest` or `TestSubreddit` by default, plus `keep_text_subreddits` and their renames when `scrub.local.json` exists. Comment IDs in a legacy `more` stub's `children` or a morechildren `form.children` must start with `0` (every fixture ID is a zero-padded counter); anything else is reported as an unscrubbed comment ID. A user operation's (`User…`, `GetRedditor…`, `Profile…`, `…Trophies`) `name`/`username` variable must be a placeholder (`user_N`, `houston_test_…`). Fullnames in old-reddit HTML (`thing_`, `id-`, `report-`, `form-`, `data-fullname=`) must be placeholders. A rich-text `u/` element's `t` must be a placeholder username. Poll option IDs must be zero-padded placeholders. In old-reddit HTML, `data-subreddit` must match `data-subreddit-prefixed`. An `AuthorFlair.richtext` must be an element list, not a `{"document": …}` body placeholder. Post and comment IDs in `/comments/…` paths and `redd.it/…` links must be placeholders (start with `0`). A search result's `SearchAuthor…Presentation` `name` must be a placeholder too. Likewise a fullname glued to a CamelCase word (`…Componentt3_<id>`) must not be a real ID. It also decodes base64 strings and scans the result.

If `scrub.local.json` exists it also fails on the real usernames, IDs, emails, display names and extra secrets listed there (names of 4+ characters as substrings in any case, shorter ones as whole words). **CI won't have that file**, so in CI only the pattern checks run. Run `check` locally with the config before opening a pull request.

`*.local.json` files are skipped with a note; pass `--strict` (as CI should) to fail if one is present.

## Not handled yet

- Opaque cursors: comment `more.cursor` values of the `…:ex:…` form are binary-encoded; any IDs inside them are left as they are.
- Non-`.json` legacy paths (`oauth.reddit.com/api/v1/me`, `/r/x/hot` without `.json`) aren't imported.
- Image and video content behind kept media hosts isn't fetched or checked; only URLs are rewritten. External link URLs (non-Reddit hosts) are kept apart from signature-like query parameters.
- Usernames mentioned in plain text are replaced only in `u/name` and `/user/name` form (other users) or anywhere (configured accounts). Text in allowlisted subreddits that names someone else without `u/` keeps the name.
- A bare ID shorter than five characters is only replaced when it is a whole value (e.g. an `id` field), to avoid touching ordinary words.
- WebSocket traffic, protobuf bodies and HAR entries without a text body are skipped.
