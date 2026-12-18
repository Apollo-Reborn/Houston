# Objects

Field tables for the legacy objects every endpoint renders: posts (`t3`), comments (`t1`), `more` stubs, subreddits (`t5`) and users (`t2`). Each table lists **only the fields Apollo reads** (see [`README.md`](README.md) "What Apollo reads"; the source for each model's list is in [`apollo-notes.md`](apollo-notes.md) "Models"); a renderer may leave every other legacy field out. Fields are under `data.` in the legacy object.

Sources are GraphQL paths relative to the object's node. "Default" means GraphQL has nothing and the renderer sends the given value. Conventions (IDs, timestamps, enums, votes, authors) are in [`README.md`](README.md) "Conventions".

## Post (`t3`)

GraphQL node: a `SubredditPost` (also `ProfilePost` and `DeletedSubredditPost`, see the sections below the table), from `FeedPostDetailsByIds.postsInfoByIds[]`, `PostInfoById.postInfoById`, a feed cell's post, or `CreateSubredditPost`'s `post`. Fixtures: `api-info/*` (three batches and nine `PostInfoById` reads in the iOS capture, with `expected/api-info.json`), `api-info-deleted-removed-video/*`, and every `edge-*` scenario (post in the first listing of `expected/comments-*.json`).

| Legacy field | Source | Notes |
|---|---|---|
| `kind` | `"t3"` | |
| `id` | `id` without `t3_` | |
| `name` | `id` (the fullname, `t3_<id>`) | Legacy sends it on every post (every `t3` in the fixtures' `expected/` files equals `t3_` + `id`). Apollo's models don't read it, but the tweak's own parsers key posts by it ([`apollo-notes.md`](apollo-notes.md) "Models"). Live posts, `ProfilePost`, `DeletedSubredditPost` and `crosspost_parent_list` entries alike; compared in tests |
| `created_utc` | `createdAt` | |
| `created` | the same value as `created_utc` | Legacy's equals `created_utc` on all 936 pairs (below the table) |
| `title` | `title` | |
| `url` | `url`, except for a gallery whose first item has an `outboundUrl`: then that `outboundUrl` | Legacy does this for every such gallery: 9 of 9 in the replays and 3 of 3 in the iOS captures (so it isn't a scrubber artefact), e.g. `api-info/replay-desktop-web/expected/api-info.json` `children[6]`, `edge-gallery/*/expected/comments-0000004.json`; legacy's `url_overridden_by_dest` then holds GraphQL's `url` (not read by Apollo). Galleries without an outbound link keep GraphQL's `url` (6 of 6). It decides what Apollo opens on tap. Tests compare host and path, since some link posts carry tracking parameters |
| `permalink` | `permalink` | |
| `domain` | `domain` | |
| `author` | `authorInfo.displayName`, else `authorInfo.name` (Android nodes) | `"[deleted]"` when `authorInfo` is null or has neither. Decision: the fallback order |
| `author_fullname` | `authorInfo.id` | Not in Apollo's `RDKLink` read list ([`apollo-notes.md`](apollo-notes.md)); legacy sends it and rendering it is harmless. Absent when `author` is `"[deleted]"` |
| `author_flair_text` | `authorFlair.text` | null when `authorFlair` is null |
| `author_flair_richtext` | `authorFlair.richtext` | Legacy wants the flat list `[{"e":"text","t":…}, {"e":"emoji","a":…,"u":…}]`; emoji elements survive on the GraphQL side and every paired flair matches after flattening (e.g. `popular-feed/*/04-FeedPostDetailsByIds.response.json`). GraphQL's post `authorFlair.richtext` is a string holding either that list or a `{"document":[…]}` rich-text document; parse it, and for a document take the `par` element's children. `[]` when `authorFlair` is null or its `richtext` is null (a plain-text flair has `type: "text"` and no richtext; legacy sends `[]` then). Legacy leaves the key out on some objects with no flair; tests treat absent and `[]` as equal |
| `author_flair_background_color` | `authorFlair.template.backgroundRGBA` per "Flair colours" below; `null` without `authorFlair` | See below |
| `author_flair_text_color` | `authorFlair.template.textColor`, else `authorFlair.textColor`, lowercased; `null` without `authorFlair` | The template's, not the flair's: on 6 pairs (3 posts) `authorFlair.textColor` was `DARK` and the template's `LIGHT`, and legacy said `light`. With that order, 108 of 108 |
| `author_flair_type` | `authorFlair.type`; `"text"` without `authorFlair` | All pairs; legacy sent `"text"` on all 281 without flair |
| `author_flair_template_id` | `authorFlair.template.id`; `null` when it or `authorFlair` is null (the key is sent) | All pairs |
| `author_cakeday` | `authorInfo.isCakeDayNow` | Legacy sends it only when true; sending `false` is fine |
| `subreddit` | `subreddit.name` | `ProfilePost`: see below |
| `subreddit_name_prefixed` | `"r/"` + `subreddit`; when `subreddit` is `u_<name>` (a `ProfilePost`), `"u/"` + `<name>` | All 936 pairs |
| `subreddit_id` | `subreddit.id` | |
| `subreddit_type` | `subreddit.type`, lowercased | |
| `score`, `ups` | `score` | `downs: 0` |
| `likes` | `voteState` | |
| `upvote_ratio` | `upvoteRatio` | A number (GraphQL sends `1` as an integer; either is fine). null on removed posts → `1.0` |
| `num_comments` | `commentCount` | |
| `is_self` | `isSelfPost` | |
| `selftext` | see "Self text" below | |
| `selftext_html` | `null` when `selftext` is empty, else a fixed stand-in | See "Self text" below |
| `over_18` | `isNsfw` | |
| `spoiler` | `isSpoiler` | |
| `locked` | `isLocked` | |
| `stickied` | `isStickied` | |
| `archived` | `isArchived` | |
| `hidden` | `isHidden` | |
| `saved` | `isSaved` | |
| `visited` | default `false` | |
| `is_original_content` | `isOriginalContent` | |
| `is_crosspostable` | `isCrosspostable` | |
| `contest_mode` | `isContestMode` | |
| `distinguished` | `distinguishedAs`, lowercased | |
| `edited` | `editedAt` | |
| `removed_by_category` | `removedByCategory`, lowercased | `edge-removed`: `MODERATOR` → `"moderator"` |
| `suggested_sort` | `suggestedCommentSort`, lowercased; `BLANK` → null | `CONFIDENCE` → `"confidence"`, `QA` → `"qa"` |
| `send_replies` | `authorOnlyInfo.isReceivingPostReplies` | Only present on your own posts; default `true`. Legacy sends the author's real setting for other people's posts too (`false` in 15 posts across the feed fixtures), which GraphQL doesn't expose; tests skip this field for posts that aren't the viewer's |
| `can_mod_post` | `subreddit.modPermissions != null` (`profile.modPermissions` for a `ProfilePost`) | |
| `link_flair_text` | `flair.text` | null without flair |
| `link_flair_richtext` | `flair.richtext` (a JSON string of the flat list) | Parse it; `[]` without flair |
| `link_flair_background_color` | `flair.template.backgroundRGBA` per "Flair colours" below; `""` without `flair` | See below |
| `link_flair_text_color` | `flair.template.textColor`, else `flair.textColor`, lowercased; `"dark"` without `flair` | The same order as for author flair (the two never differed on link flair). Exception, a test skip: 1 post (2 pairs, `search`) where legacy sent `null` with a background set |
| `link_flair_type` | `flair.type`; `"text"` without `flair` | All pairs; legacy sent `"text"` on all 301 without flair |
| `link_flair_template_id` | `flair.template.id`; **left out** when it or `flair` is null, as legacy does | All pairs (301 without flair, and the one flair with no template ID) |
| `link_flair_css_class` | default `null` | Apollo reads it, but GraphQL has no source (no CSS-class field in any captured post node). Legacy sends `null` (574 of the 885 `expected/` posts), `""` (196) or an old-style class name (the rest). What Apollo does with it hasn't been checked. Tests skip it |
| `thumbnail` | see "Thumbnail" | |
| `thumbnail_width`, `thumbnail_height` | `thumbnail.dimensions.width` / `.height`; `null` for both when there's no thumbnail (the keys are always sent) | 588 of 588 with a thumbnail; legacy sent `null` for both on the 194 without |
| `is_video` | `true` when `media.streaming` is an object, else `false` (always sent) | 246 `true` (all `media.typeHint: VIDEO`), 536 `false` |
| `is_gallery` | `true` when `gallery` is non-null; otherwise **left out**, as legacy does | 53 `true`; legacy had no key on the other 729 |
| `post_hint` | see "Media" | |
| `preview` | see "Media" | Apollo reads `preview.images` and `preview.reddit_video_preview` |
| `media` | see "Media" | Apollo reads `media.reddit_video` |
| `media_metadata`, `gallery_data` | see "Gallery" | |
| `crosspost_parent_list` | `[ <crosspostRoot.post as a t3 data object> ]` when `crosspostRoot.type == "POST"`, else absent | `edge-crosspost`. The parent needs the same fields, rendered with this table |
| `crosspost_parent` | `"t3_"` + the `id` of the first `crosspost_parent_list` entry; absent when there's no parent list | All 936 pairs |
| `poll_data` | see "Poll" | |
| `all_awardings` | `[]` | Decision (see "Awards") |
| `view_count`, `approved_by`, `banned_by`, `banned_at_utc`, `mod_note`, `mod_reason_by`, `mod_reason_title` | default `null` | Moderators: `moderationInfo` (null for everyone else in the fixtures) is where they would come from; not captured as a moderator of a subreddit |
| `num_reports` | `null`; `0` when `can_mod_post` is true | Observed in every `expected/` post: `null` on all 883 the viewer can't moderate, `0` on the 2 it can (the viewer's own profile posts, `user-self/*`) |
| `approved`, `removed`, `spam`, `ignore_reports` | **absent**; `false` when `can_mod_post` is true | Observed: legacy leaves all four out on the 883 posts the viewer can't moderate, and sends `false` on the 2 it can (`user-self/*`). Real values for a subreddit moderator would come from `moderationInfo`; not captured |
| `user_reports`, `mod_reports` | default `[]` | Same |
| `parent_whitelist_status` | default `null` | Ads only |
| `rpan_video` | absent | RPAN is gone |

**Fields for the tweak's parsers.** `name`, `created`, `subreddit_name_prefixed`, `crosspost_parent`, `is_video`, `is_gallery`, `thumbnail_width` and `thumbnail_height` aren't read by Apollo's models; Houston sends them because legacy does and they're exact to derive, so the tweak's own parsers can rely on them (decision; [`apollo-notes.md`](apollo-notes.md) "Models"). All are compared in tests, and apply to live posts, `ProfilePost` and `crosspost_parent_list` entries alike. Evidence: checked on every GraphQL post node in the fixtures' `*.response.json` files paired by ID with legacy's `t3` in the same folder's `expected/` (936 nodes; 782 of them carry `media`, `gallery` and `thumbnail`, the rest are the thinner post nodes inside comment and inbox replies, which were checked only for the first four fields). No exception was found. Not part of this: flair colours, which differ between GraphQL and legacy and aren't decided.

### Flair colours

`ApolloFlairColors.xm` in the tweak reads `link_flair_background_color`, `link_flair_text_color` and the `author_flair_` pair from the raw JSON ([`apollo-notes.md`](apollo-notes.md) "Models"); Apollo's own flair model doesn't. Checked over the same pairs as "Fields for the tweak's parsers" (post nodes that carry `flair` and `authorFlair`, leaving out `SearchPosts`, whose node has no `backgroundRGBA`); all compared in tests, with the skips below.

| `template.backgroundRGBA` | Legacy `*_background_color` |
|---|---|
| `#RRGGBBFF` | its first 7 characters, lowercased (`#742DD2FF` → `#742dd2`): 174 of 174 |
| `#RRGGBB00` | `"transparent"`. Observed: all 8 fully transparent values in the fixtures are `#00000000`; legacy sent `"transparent"` for the one such template it has (`popular-feed/replay-desktop-web/expected/r-popular-hot.json`, against the iOS capture's node in the same scenario), and `SearchPosts`' own template field is `backgroundColor: "transparent"` |
| another alpha | Not observed. Decision: the first 7 characters, as for `FF` |
| `null` (or no template) | `""` (52 of 58: 36 link, 16 author) |

Exceptions, as test skips (decision; neither has a source in the node): 5 link flairs on one template in `user` where legacy sent `null` background and `null` text colour, although the same template gave `""` and `"dark"` on 9 other posts in that folder; and 1 flair with no template ID (`popular-feed`) where legacy sent `null` and `null`. Houston sends `""` and the text colour rule there. Tests skip both colour fields when legacy's background is `null` and the node's `backgroundRGBA` is null.

**Crosspost parents** (`crosspost_parent_list` entries) use the same rules. **`DeletedSubredditPost`:** see its table.

### Self text

| Post | `selftext` |
|---|---|
| Any post that isn't a poll and isn't deleted or removed | `content.markdown`, with each embed of an uploaded image, GIF or video replaced as in a comment's `body` ("Inline media in self text"), or `""` when `content` is null. This includes image, video and gallery posts with body text: 27 of them pair with legacy in the fixtures (12 image, 8 video, 7 gallery), every one equal, e.g. `api-info/replay-desktop-web/expected/api-info.json` `children[5]` and `children[6]`, `edge-gallery/*/expected/comments-0000004.json`. Link posts have no `content` |
| Poll post (`poll` set) | `(content.markdown ?? "") + "\n\n[View Poll](https://www.reddit.com/poll/<id>)"` (its embeds replaced as in the row above), with `<id>` the post ID without `t3_`. Only a poll **without** text is captured; the text-plus-link form for a poll with text is unverified. GraphQL's `content` is null for a poll post with no text (`edge-poll/replay-desktop-web/*-PostInfoById.response.json`); legacy's `selftext` is exactly that link (`edge-poll/*/expected/comments-0000004.json`) |
| `DeletedSubredditPost` | `"[deleted]"` |
| `removedByCategory` set and `content` null | `"[deleted]"` when `removedByCategory` is `DELETED`, else `"[removed]"` |

A null `content` means "deleted or removed" **only** for a `DeletedSubredditPost` or when `removedByCategory` is set; otherwise (a poll, a link post) it means no text.

**`selftext_html`.** `null` when `selftext` is empty. When it isn't, the same fixed string for every post:

```
<!-- SC_OFF --><div class="md"><span></span></div><!-- SC_ON -->
```

Apollo shows a post's text only when `selftext` and `selftext_html` are both present and not empty, and it parses the markdown only when the HTML holds a tag other than `div` and `p` ([`apollo-notes.md`](apollo-notes.md) "Bodies and HTML"). The stand-in meets both and says nothing about the text, so nothing is guessed. It goes with every row of the table above, the poll link and the `[deleted]` and `[removed]` placeholders included: legacy sends HTML with those too (`edge-poll/*/expected/comments-0000004.json`, `edge-deleted/*/expected/*.json`). Decision: a stand-in rather than HTML rendered from the rich-text document, until Houston has that renderer ([`api-info.md`](endpoints/api-info.md) "Comment IDs"); whatever reads the HTML's content (the tweak's Translation and share-link prefetch) finds none and goes by the markdown.

**Take post fields from `PostInfoById` or `FeedPostDetailsByIds`, not from the `postInfoById` inside a `PostComments` or `PostInfoByIdComments` reply.** That one is a partial post node (no `content`, no media): in `edge-crosspost/ios-2026.46.0-2026-11-24`, calls 06 and 07 have no `content` for the post whose `08-PostInfoById` has its text, which legacy shows (`expected/comments-0000023.json`).

### `ProfilePost`

A post on a user's profile rather than in a subreddit (`user-self/replay-desktop-web/03-FeedPostDetailsByIds.response.json`, `postsInfoByIds[11]`, `t3_00000g`, against `expected/user-houston_test_user-submitted.json`). Its `subreddit` is null; the profile is under `profile` (`id`, `name`, `modPermissions`, …).

| Legacy | Source |
|---|---|
| `subreddit` | `profile.name`, which already holds `u_<name>` (`user-self/replay-desktop-web/03-FeedPostDetailsByIds.response.json` `postsInfoByIds[11].profile.name`) |
| `subreddit_id` | `profile.id` |
| `subreddit_type` | `"user"` |
| `can_mod_post` | `profile.modPermissions != null` |
| `permalink` | GraphQL's is `/user/<name>/comments/<id>/_/`; legacy's is `/r/u_<name>/comments/<id>/<slug>/`. Decision: rewrite the prefix to `/r/u_<name>/` and keep GraphQL's `_` slug. Whether Apollo reads the slug hasn't been checked ([`apollo-notes.md`](apollo-notes.md) "Not checked"); tests compare up to the ID |
| `url` | the same rewrite for a self post (`https://www.reddit.com/r/u_<name>/comments/<id>/_/`); GraphQL's `url` as is otherwise |

### `DeletedSubredditPost`

Carries only `id`, `title`, `permalink`, `url`, `createdAt`, `editedAt`, `commentCount`, `isSelfPost`, `suggestedCommentSort` and a `subreddit` with only `id`, `name` and `modPermissions`. Every other field takes these values, which are legacy's in `api-info-deleted-removed-video/replay-desktop-web/expected/api-info.json` (`children[0]`):

| Legacy | Value |
|---|---|
| `author` | `"[deleted]"`, no `author_fullname` |
| `selftext` | `"[deleted]"` |
| `selftext_html` | the stand-in ("Self text") |
| `domain` | `""` |
| `url` | `""` (legacy's; GraphQL's URL is dropped) |
| `permalink` | `permalink`; when it's null (as in `edge-deleted/ios-2026.46.0-2026-11-24/01-PostInfoByIdComments.response.json`), the path of `url` |
| `subreddit_type` | the `type` of a stored `SubredditsForNames` entry for that subreddit name (never a call just for this); else `"public"`. Decision; legacy said `"private"` for the test subreddit, so tests skip `subreddit_type` on deleted posts |
| `removed_by_category`, `distinguished`, `link_flair_text`, `link_flair_css_class`, `author_flair_text`, `author_flair_css_class` | `null` (flair lists `[]`) |
| `link_flair_background_color`, `link_flair_text_color`, `link_flair_type` | `""`, `"dark"`, `"text"`; no `link_flair_template_id` |
| `author_flair_background_color`, `author_flair_text_color`, `author_flair_template_id` | `""`, `"dark"`, `null`; no `author_flair_type`. Legacy's on the one deleted post with a legacy reply (`api-info-deleted-removed-video`); a live post without author flair gets `null`, `null`, `"text"` instead |
| `over_18`, `spoiler`, `locked`, `stickied`, `archived`, `saved`, `hidden` and every other flag | `false` |
| `score` | `0`, `ups` `0` (legacy kept the real score and the viewer's vote, which GraphQL doesn't return) |
| `likes` | `null`. Legacy kept the viewer's vote (`true` on the one deleted post, `api-info-deleted-removed-video/*` and `edge-android`), but a `DeletedSubredditPost` has no `voteState`, so there's no source; decision. Tests skip `likes` on deleted posts |
| `upvote_ratio` | `1.0` |
| `thumbnail` | `"default"` |
| `id`, `name`, `num_comments`, `created_utc`, `created`, `edited`, `suggested_sort`, `title`, `is_self`, `subreddit_name_prefixed` | from the node as usual |
| `is_video` | `false` |
| `thumbnail_width`, `thumbnail_height` | `null` |
| `is_gallery`, `crosspost_parent` | absent (legacy's, on the one deleted post with a legacy reply) |

### Thumbnail

| GraphQL | Legacy `thumbnail` |
|---|---|
| `thumbnail.url` set | that URL. GraphQL's has more query parameters than legacy's (`?width=140&height=140&auto=…` against `?width=140`); tests compare host and path only |
| no thumbnail, `isNsfw` | `"nsfw"` |
| no thumbnail, `isSpoiler` | `"spoiler"` |
| no thumbnail, a `DeletedSubredditPost` | `"default"` |
| no thumbnail, `isSelfPost` | `"self"` |
| otherwise | `"default"` |

**Legacy isn't consistent for two cases, so tests skip `thumbnail` there:**

- **NSFW self posts:** `"nsfw"` in 5 pairings (`edge-nsfw/*`, `subreddit-feed/*`, `api-info/ios-2026.46.0-2026-11-24`) and `"self"` in 3 (`api-info/replay-desktop-web` `children[0]`, 2 in `user-self/replay-desktop-web`). Decision: `"nsfw"` (it comes first in the table).
- **Removed self posts** (`removedByCategory` set): `"default"` 3 times and `"self"` 3 times; the same removed post is `"self"` in the iOS capture and `"default"` in the replay (`api-info-deleted-removed-video`). Decision: no special row, so `"self"`.

Open question: the account's NSFW preference may have changed between the captures and the replays (`user-self`'s legacy `about.json` now says `over_18: true`), which would explain both. Nothing records it.

### Media

`post_hint` (paired across the fixtures: 32 images, 39 videos, 19 links, 17 self posts):

| GraphQL | Legacy `post_hint` |
|---|---|
| `media.typeHint == "IMAGE"` | `"image"` |
| `media.typeHint == "GIFVIDEO"` (an animated image: `media.still` and `media.animated`, no `streaming`) | `"image"`. Observed on the 2 such posts that have a legacy reply (`search-android/replay-android-web` `t3_000007b`, `t3_000009a`, in `expected/search-4.json` and `search-5.json`: `post_hint: "image"`, `media: null`, `variants` with `gif` and `mp4`). The 2 in `user/*` have no legacy reply |
| `media.typeHint == "VIDEO"` (Reddit-hosted) | `"hosted:video"` |
| `media.video` set (an embed such as YouTube) | `"rich:video"` |
| not a self post, has `media.still` | `"link"` |
| self post with a preview | `"self"` |
| otherwise | absent |

**Crossposts:** when a post's own `media` is empty and `crosspostRoot.post` is set, take `preview` from the parent's `media.still` (as below), send `post_hint: "link"` and `media: null`, whatever the parent is. Observed on one such post, a crosspost of a Reddit-hosted video (`api-info-batch-size/replay-desktop-web/02-FeedPostDetailsByIds.response.json`, `t3_000002w`, against `expected/r-oddlysatisfying-new.json`): legacy has the parent's still image as `preview` (same image, the parent itself has `post_hint: "hosted:video"`), `post_hint: "link"`, `media: null`, `secure_media: null` and `url` = the parent's `v.redd.it` URL. Decision: when the parent has no `media.still` either (a text post), leave `preview` and `post_hint` out; not captured against legacy (the two such crossposts in `following-feed/replay-desktop-web/04` aren't in its `expected/` files).

`preview.images[0]` (one entry), from `media.still`:

- `source` = `{url, width, height}` from `still.source` (`url` and `dimensions`);
- `resolutions` = the other sizes present (`small`, `medium`, `large`, `xlarge`, `xxlarge`, `xxxlarge`; widths 108, 216, 320, 640, 960, 1080) in ascending width, with GraphQL's `url`, `width` and `height` as they are. **Tall images differ:** legacy crops a rendition taller than 2 × its width to exactly 2 × width (its URL has `crop=smart`), while GraphQL keeps the image's ratio. Observed: of 973 renditions paired across the `replay-desktop-web` fixtures, 964 have the same height and 9 (on 2 tall posts: `api-info-batch-size` `t3_000002i`, 233 against legacy's 216 at width 108; `search` `t3_0000023`) are legacy's 2 × width. Decision: Houston doesn't crop (GraphQL's URLs aren't cropped either, so a cropped size would mismatch its image). Test rule: a rendition height above legacy's is accepted where legacy's is exactly 2 × width;
- `variants.gif` / `variants.mp4` for an animated image, from `media.animated` (`mp4_source` and its sizes). Observed on the 2 animated posts with a legacy reply (`search-android/replay-android-web` `t3_000007b`, `t3_000009a`): both variants match legacy, sizes included; `variants.nsfw` / `variants.obfuscated` from `media.obfuscated` aren't read;
- `id` = `media.previewMediaId`. `enabled` isn't read: decision, send `true` (legacy sends `false` on 413 of the 643 `expected/` posts with a preview and `true` on 230, with no pattern Houston can reproduce). `variants` is `{}` unless the post has `media.animated` (then `gif` and `mp4`, above), which is legacy's on 638 of 643. Decision: `media.obfuscated` alone also gives `{}`: legacy sends `obfuscated` (and `nsfw`) variants on 3 posts, but Apollo doesn't read them, so tests skip `variants.obfuscated` and `variants.nsfw`.

`media.reddit_video` for a Reddit-hosted video (`media.typeHint == "VIDEO"` with `media.streaming` present; decision: otherwise `media` is `null`, which includes embeds (`media.video`), whose legacy `oembed` form isn't specified), from `media.streaming` (`edge-video`, `api-info-deleted-removed-video`):

| Legacy | Source |
|---|---|
| `hls_url` | Decision: the directory of `streaming.scrubberMediaUrl` + `/HLSPlaylist.m3u8` (`https://v.redd.it/<id>/HLSPlaylist.m3u8`). That's legacy's URL in all 43 paired videos, and it isn't signed. `streaming.hlsUrl` is a signed `cf.v.redd.it/…/HLSPlaylist.m3u8?f=…&a=<expiry>,<sig>` URL that expires; use it only when `scrubberMediaUrl` is missing |
| `fallback_url` | `packagedMedia.muxedMp4s.recommended.url`, else the largest (by width × height) `playbackMp4s.permutations[].source.url`; else `null`. **Open question:** 5 videos in `api-info-batch-size/replay-desktop-web` have neither `muxedMp4s` nor `playbackMp4s`, so Houston sends `null` where legacy sends `v.redd.it/<id>/CMAF_<n>.mp4`. Not decided: whether to build a URL from the scrubber URL (which can't be done reliably, below), or fetch the media some other way, or accept `null`. Legacy's is a `v.redd.it/<id>/CMAF_<n>.mp4` (39 of 43 pairings) or `DASH_<n>.mp4` (4) URL, with `<n>` usually the smaller of width and height but not always (3 videos fit no rule), so it can't be built from the scrubber URL's base reliably; decision: keep the packaged-media URL. GraphQL's is a `packaged-media.redd.it` URL, and with the web token `muxedMp4s.recommended` can be null. Whether Apollo derives anything (an audio URL, say) from the `CMAF_<n>`/`DASH_<n>` form hasn't been checked ([`apollo-notes.md`](apollo-notes.md) "Not checked"); test video playback in the simulator |
| `scrubber_media_url` | `streaming.scrubberMediaUrl` |
| `width`, `height` | `streaming.dimensions` |
| `duration` | `streaming.duration` |
| `is_gif` | `streaming.isGif` |

`preview.reddit_video_preview` (a GIF-like video on a link post) has the same fields. Unverified: it isn't in any `expected/` file, so its GraphQL source isn't known; leave it out until a capture has one.

### Gallery

`edge-gallery`. Legacy `gallery_data.items[]` = `{media_id: item.media.id, id: Int(item.id), caption: item.caption, outbound_url: item.outboundUrl}` in order, with `caption` and `outbound_url` **absent when null** (legacy leaves them out in 27 of 35 items across `api-info`, `edge-gallery`, `following-feed`, `subreddit-feed` and `user-self`).

`media_metadata[<media.id>]` = `{status: "valid", e: "Image", m: item.media.mimetype, s: {u, x, y}, p: [{u, x, y}…], id}`, with `s` from `media.url`/`width`/`height` and `p` from the sized renditions in ascending width. Legacy's `s.u` is a `preview.redd.it/…?width=<w>&format=png&auto=webp` URL where GraphQL's `media.url` is the `i.redd.it` original; both load, and tests compare `x` and `y` only for `s`. An animated item (an `AnimatedImageAsset`) takes the inline animated shape instead: `e: "AnimatedImage"`, `s: {gif, mp4, x, y}` from `media.url`, `mp4Url`, `width` and `height`, and the same `p`. Captured: the GIF gallery in `subreddit-feed/replay-desktop-web` (`expected/r-testsubreddit-best.json`), two animated items whose legacy entries have exactly these keys. Apollo reads `media_metadata` itself for each item's `x`, `y`, `u` and `mp4`.

### Inline media in self text

Captured: `subreddit-feed/replay-desktop-web` (`expected/r-testsubreddit-best.json` `children[14]`) and `subreddit-feed/ios-2026.46.0-2026-11-24` (`expected/r-testsubreddit-best-2.json` `children[2]`): a self post with a GIF in its body. GraphQL's `content.markdown` is `![img](<media id>)` and `content.richtextMedia` has one `AnimatedImageAsset`; legacy has `selftext` `*Processing img <media id>...*` and a top-level `media_metadata`:

| `media_metadata[<id>]` | Source (`richtextMedia[]` entry) |
|---|---|
| `status` | `"valid"` for `status: VALID` |
| `e` | `"AnimatedImage"` for an `AnimatedImageAsset`, `"Image"` for an image asset (not captured) |
| `m` | `mimetype` |
| `s` | `{x: width, y: height, gif: url, mp4: mp4Url}` for an animated asset; `{x, y, u: url}` for an image |
| `p` | the sized renditions (`small`, `medium`, …) in ascending width, as `{x, y, u}` |
| `id` | `id` |

One entry per image or GIF in `richtextMedia`; a `VideoAsset` gets none (decision, as in comments: legacy sent `media_metadata: null` for a video comment, and the tweak plays a video from its URL alone).

Decision: `selftext` replaces each embed of an uploaded image, GIF or video by the same rule as a comment's `body` ("Inline media in comments": which embeds, which kinds, captions, and the `i.redd.it` URL where legacy has the signed preview), and keeps Giphy embeds and embeds with no matching entry as they are. Why: Apollo shows the text "[Unknown Image]" for an `![img](<id>)` embed in self text even with a valid `Image` entry in `media_metadata`, since a post, unlike a comment, has no lookup from an embed's ID to its media ([`apollo-notes.md`](apollo-notes.md) "Inline media in self text"). Legacy writes a URL where the embed was: the signed `https://preview.redd.it/<id>.<ext>?width=<w>&format=<ext>&auto=webp&s=…` for a still image (one public post, 2026-12-15, not in the fixtures), and Apollo draws that URL as the image. For the GIF in the captures above, legacy's text was the "Processing img" placeholder instead, which shows no GIF; Houston's URL is better there. `media_metadata` is still sent, as above. The `![img](<id>)` form isn't captured with a still image in self text; the replacement covers both kinds. Comments have their own rule ("Inline media in comments"): there legacy writes a URL where the embed was.

### Poll

`edge-poll`. `poll_data` = `{options: [{id, text, vote_count}], total_vote_count: poll.totalVoteCount, user_selection: poll.selectedOptionId, voting_end_timestamp: milliseconds(poll.votingEndsAt)}`. Each option's `vote_count` is **absent exactly when GraphQL's `voteCount` is null**, and `voteCount` otherwise (`api-info/*`, `edge-poll/*`, `subreddit-feed/*`; the ended poll in `subreddit-feed/*` has `voteCount: 0` and legacy `vote_count: 0`). `total_vote_count` is `0` when `totalVoteCount` is null.

### Awards

Decision: always `[]` (and `gilded: 0` on comments). No fixture has a non-empty `awardings`, and awards no longer exist on Reddit. If they're ever wanted, the unverified mapping would be `awardings[]` → `all_awardings[]`: `{id: award.id, name: award.name, count: total, icon_url: award.icon_128.url, icon_width: 128, resized_icons: [{url, width, height}] from icon_16…icon_96}`. Optional: `[]` loses nothing current.

## Comment (`t1`)

GraphQL node: a `Comment` (or `DeletedComment`) from `PostComments.postInfoById.commentForest.trees[].node` (Android, threads), `PostInfoByIdComments.postInfoById.commentForest.trees[].node` (iOS, inbox lookups), `UserComments.redditorInfoByName.comments.edges[].node`, or `CreateComment`/`UpdateComment` replies. Fixtures: `post-detail-android`, `deep-thread-android` and `edge-android` (`replay-android-web`; every field below checked against legacy on 137 shared edge comments (129 live, 6 `DeletedComment` and 2 removed `Comment`; `edge-android/10`, `12`, `13` and `14`)), `post-detail/*` (`expected/comments-0000004.json`), `edge-edited`, `edge-deleted-comment`, `edge-removed-comment`, `user/*` (`expected/user-*-comments.json`).

| Legacy field | Source | Notes |
|---|---|---|
| `kind` | `"t1"` | |
| `id` | `id` without `t1_` | |
| `name` | `t1_` + the comment's ID | Decision, for the same reason as posts: legacy sends it on every comment in a listing (every `t1` in the fixtures' `expected/` listings equals `t1_` + `id`), and the tweak's parsers may read it, though Apollo's models don't. Kept tombstones too ("`DeletedComment`"); compared in tests. Not in the `/api/comment` and `/api/editusertext` replies, whose shape is different ([`comment.md`](endpoints/comment.md)) |
| `created_utc` | `createdAt` | |
| `author` | Android: `authorInfo.name`; iOS: `authorInfo.displayName` | Observed: Android's `authorInfo` has `name` and no `displayName` (`android-comments-shape`); its `DeletedRedditor` has `name: "[deleted]"`, `id: "t2_0"`, and `UnavailableRedditor` (suspended) has the real name. Null `authorInfo` (removed) → `"[deleted]"` |
| `author_fullname` | `authorInfo.id` | Absent when `authorInfo` is null or its `id` is `t2_0` (`DeletedRedditor`) |
| `author_flair_text` | `authorFlair.text` | |
| `author_flair_richtext` | `authorFlair.richtext` | A `{"document":[…]}` string on comments; flatten as for posts, emoji included (verified on all 613 paired comments). `[]` when `authorFlair` or its `richtext` is null; tests treat absent and `[]` as equal |
| `author_cakeday` | `authorInfo.isCakeDayNow` | |
| `body` | `content.markdown`, with each embed of an uploaded image or GIF replaced by its URL ("Inline media in comments") | `"[deleted]"` / `"[removed]"` for a kept tombstone |
| `depth` | derived from the parent chain ([`morechildren.md`](endpoints/morechildren.md) "Reply") | Not in Apollo's comment model ([`apollo-notes.md`](apollo-notes.md) "Models"); Apollo places comments by `parent_id`. Legacy sends it in threads and `morechildren` replies, so Houston copies it there for fidelity and leaves it out elsewhere |
| `body_html` | `null` | |
| `score` | `score` | `ups = score`, `downs: 0` |
| `score_hidden` | `isScoreHidden` | |
| `likes` | `voteState` | |
| `saved` | `isSaved` | |
| `stickied` | `isStickied` | |
| `locked` | `isLocked` | |
| `archived` | `isArchived` | |
| `distinguished` | `distinguishedAs`, lowercased | |
| `edited` | `editedAt` | |
| `send_replies` | iOS: `commentPrivateInfo.isSendRepliesEnabled`; Android: none, default `true` | Observed: Android's comment node has no `commentPrivateInfo` and no `isOwnComment` (`android-comments-shape`). So on the Android route `send_replies` is `true` even on the viewer's own comments where they turned replies off. **Open question:** whether any `PostComments` include flag brings it back. Tests skip `send_replies` except on the viewer's own comments, recognised by `author` = the request's `username` (README "Interface"); on the Android route they skip it there too until the open question is settled |
| `collapsed_reason_code` | `initiallyCollapsedReason` | Equal in the fixtures (`DELETED`, `LOW_SCORE`), except `MOD_REMOVED`, which legacy reports as `DELETED`; map it to `"DELETED"` |
| `gilded` | `0` | Decision (see "Awards") |
| `all_awardings` | `[]` | Decision (see "Awards") |
| `parent_id` | the tree entry's `parentId`, or `parent.id` in `UserComments`; the post's fullname at depth 0 | |
| `link_id` | the post's fullname (`postInfoById.id`, or `postInfo.id` in `UserComments`) | |
| `link_title` | `postInfo.title` | Read in user and inbox listings; absent in threads |
| `link_author` | the post's `authorInfo.displayName`, from `PostInfoById` on the Android route (its comments reply's post node has no `authorInfo`, `android-comments-shape/replay-android-web/01`) | Only where the post is at hand; else absent |
| `subreddit`, `subreddit_id` | the post's `subreddit.name`, `.id` | |
| `replies` | a `Listing` of child `t1`s and `more` stubs, or `""` when there are none | Built from the flat `trees` list (see [`comments.md`](endpoints/comments.md)) |
| `media_metadata` | from `content.richtextMedia` ("Inline media in comments") | Absent when `richtextMedia` is empty or holds nothing Houston renders |
| (not rendered) | Android's `languageCode`, `content.typeHint` | Extra Android fields, observed in `android-comments-shape`; ignored |
| `removed`, `spam`, `approved`, `ignore_reports` | default `false` | Moderator data, as for posts |
| `approved_by`, `banned_by`, `banned_at_utc`, `mod_note`, `mod_reason_by`, `mod_reason_title` | default `null` | |
| `user_reports`, `mod_reports` | default `[]` | |
| `contentText`, `contentHTML`, `link`, `parent` | only in `/api/comment` and `editusertext` replies, which carry nothing else | See [`comment.md`](endpoints/comment.md) |

### Inline media in comments

A comment's uploaded images, uploaded GIFs and Giphy GIFs are in `content.richtextMedia`, and `content.markdown` embeds each one as `![img](<id>)` or `![gif](<id>)`, where `<id>` is the entry's `id`. A Giphy GIF's `id` is `giphy|<giphy id>`.

Captured, with legacy's `media_metadata` for the same comment in `expected/`: 16 pairs with a still image (`comment-sorts-android`, `count-check-android`, `focused-followup-android`, `post-detail-android`, `edge-crosspost`, `post-detail`) and 6 with a Giphy GIF (3 from Android's `PostComments`: `comment-sorts-android`, `count-check-android`, `post-detail-android`; 3 from the iOS app's `PostInfoByIdComments`: `edge-crosspost` and both `post-detail` sources). In all 22, legacy's `m`, `s.x` and `s.y` equal the entry's `mimetype`, `width` and `height`. The scrubber replaces a comment's whole text, so the fixtures don't show how either side writes the embed, and none has an uploaded GIF.

Observed on 2026-12-05 on one public thread (not in the fixtures): Android's `PostComments` with a desktop-web token, and legacy `/comments/<post>.json` with `raw_json=1` for the same comments a few minutes later. 4 comments with an uploaded image, 1 with an uploaded GIF, 4 with a Giphy GIF:

| The comment has | `content.markdown` | Its `richtextMedia` entry | Legacy `body` | Legacy `media_metadata[<id>]` |
|---|---|---|---|---|
| an uploaded image | `![img](<id>)` | `ImageAsset`, `mimetype` `image/png` or `image/jpeg`, `url` `https://i.redd.it/<id>.<ext>` | a URL where the embed was: the signed `https://preview.redd.it/<id>.<ext>?width=…&format=…&auto=webp&s=…`, the same string as `s.u` | `e: "Image"`, `s: {u, x, y}` |
| an uploaded GIF | `![gif](<id>)` | `ImageAsset`, `mimetype` `image/gif`, `url` `https://i.redd.it/<id>.gif`, no `mp4Url` | a URL where the embed was: `https://i.redd.it/<id>.gif`, the same string as `s.gif` | `e: "AnimatedImage"`, `s: {gif, mp4, x, y}`, with `mp4` a signed `https://preview.redd.it/<id>.gif?format=mp4&s=…` |
| a Giphy GIF | `![gif](giphy\|<giphy id>)` | `ImageAsset`, `mimetype` `image/gif`, `id` `giphy\|<giphy id>`, `url` a signed `https://external-preview.redd.it/….gif?…`, no `mp4Url` | the embed, unchanged | `e: "AnimatedImage"`, `t: "giphy"`, `ext: "https://giphy.com/gifs/<giphy id>"`, `s: {gif, mp4, x, y}` with both URLs signed, on 1 of the 4; only `{status: "invalid"}` on the other 3 |

The text around an embed was the same on both sides. So Android's `PostComments` reports every GIF as an `ImageAsset` with `mimetype: "image/gif"`; only the iOS app's operation sends an `AnimatedImageAsset`, which has an `mp4Url`.

**`body`** is `content.markdown` with every embed of an uploaded image, GIF or video replaced as legacy does. An embed is `![`, any text (or none) without `]` or a line break, `](`, the ID, optionally a space and a caption in double quotes (text without `"`, `[`, `]` or a line break), and `)`. An empty caption (`""`) counts as none: the embed becomes the bare URL, since a link with no text would show nothing to tap. It is replaced when the ID is the `id` of a `richtextMedia` entry that isn't a Giphy one (`id` starting `giphy|`) and is either an image or GIF of a kind in the table below that has a `url`, or a `VideoAsset`:

| The entry | Replaced with, without a caption | With a caption |
|---|---|---|
| An image or GIF | its `url` | `[<caption>](<url>)` |
| A `VideoAsset` | `https://reddit.com/link/<thing>/video/<id>/player`, where `<thing>` is the comment's ID (or, in self text, the post's) without its prefix | `[<caption>](<that URL>)` |

Everything else stays as it is: Giphy embeds (legacy keeps them), embeds whose ID isn't in `richtextMedia`, and an embed with anything else between the parentheses. For a still image Houston's URL is the `i.redd.it` original where legacy's is the signed preview of the same image; both load.

Observed (2026-12-16, public threads, not in the fixtures): a comment whose markdown is `![video](<id>)` with a `VideoAsset` entry (`mimetype` `video/mp4`, `dashUrl`, `hlsUrl`, `width`, `height`, no `url`) has legacy `body` `https://reddit.com/link/<comment>/video/<id>/player` and `media_metadata: null`; the tweak plays that URL from the asset ID alone ([`apollo-notes.md`](apollo-notes.md) "Inline media in comments"). A post whose markdown has `![gif](<id> "<caption>")` for two `AnimatedImageAsset` entries has legacy `selftext` `[<caption>](https://i.redd.it/<id>.gif)` for each. Not captured, decided by analogy: a caption on a still image or a video (the same link form), and a video in self text (`<thing>` is the post's ID; the tweak reads only the asset ID, so the ID there doesn't change what is drawn).

**`media_metadata[<id>]`** has one entry per `richtextMedia` entry of these kinds, keyed by its `id`. Other asset types are left out, `VideoAsset` included (legacy's `media_metadata` was null for the video comment above), and so is an entry with no `id`. An entry with no `url` (not observed) still gets its entry, with `s.u` or `s.gif` null as on posts; Apollo skips a source that isn't a string.

| | A still image: an `ImageAsset` whose `mimetype` isn't `image/gif` | A GIF: an `ImageAsset` with `mimetype: "image/gif"`, or an `AnimatedImageAsset` |
|---|---|---|
| `status` | `status`, lowercased (`"valid"` for `VALID`) | the same |
| `e` | `"Image"` | `"AnimatedImage"` |
| `m` | `mimetype` | the same |
| `s` | `{x: width, y: height, u: url}` | `{x: width, y: height, gif: url}`, and `mp4: mp4Url` when the entry has one |
| `p` | the sized renditions in ascending width, as `{x, y, u}` | the same |
| `id` | `id` | the same |

Compare `mimetype` case-insensitively. Decision: a GIF from Android's operation has no `s.mp4`. GraphQL has no source for it, and legacy's is a signed URL that can't be built from `url`. Legacy's `t` and `ext` on a Giphy entry are left out too. Apollo needs the entry itself: with none for an embed's ID it shows the text "[Unknown Image]" where the GIF goes, and with one it draws a Giphy GIF from `s.mp4`, else `s.gif` ([`apollo-notes.md`](apollo-notes.md) "Inline media in comments", which also has what was seen in the simulator for each form).

Tests: for every captured pair, compare `e`, `m`, `status`, `s.x` and `s.y` with legacy, and that `s.gif` (a GIF) or `s.u` (a still image) is the entry's `url`. Skip legacy's URLs (signed, and for other renditions), `p`, `t`, `ext` and `s.mp4`. The `body` rule has no fixture; test it on nodes built in the test.

Not covered: in 10 captured comments (counted per folder) legacy has a valid `Image` entry and `richtextMedia` is empty, so Houston sends no entry for them. Their text is scrubbed, so whether the markdown holds an embed for that image isn't known.

### `DeletedComment`

**Android** (`PostComments`, observed in `android-comments-shape`, `deep-thread-android`, `edge-android`, `big-thread-android`): it carries only `createdAt`, `isInitiallyCollapsed`, `moderationInfo` and `removedByCategory`, and **no `id`**. Recover its ID from the next entry: every returned tombstone had replies, so the next entry is its first child, at depth + 1, and that child's `parentId` is the tombstone's ID. Observed for all 41 tombstones on one 2,745-comment thread, seen in those four fixtures (the smaller threads have none). If the next entry isn't one level deeper, the tombstone has no visible child; drop it, which the tombstone rule would do anyway. The one exception is a focused read whose focus is that tombstone (entry 0, observed in `count-check-android/replay-android-web/06`, with `includeCommentTombstone` and without it in `tombstone-flag-android/02`; still no `id` either way): [`comments.md`](endpoints/comments.md) "Single thread" matches it by position.

**iOS** (`PostInfoByIdComments`): `id`, `isRemoved`, `removedByCategory`, `isAdminTakedown`, `moderationInfo` and the collapse fields, but no `createdAt` (`edge-video/ios-2026.46.0-2026-11-24/03-PostInfoByIdComments.response.json`, four of them).

When one is kept (it has replies), render it with these values. Legacy's are in `edge-video/ios-2026.46.0-2026-11-24/expected/comments-000004.json` and `deep-thread-android/replay-android-web/expected/`:

| Legacy | Value |
|---|---|
| `id` | Android: the recovered ID; iOS: `id` |
| `name` | `t1_` + that ID |
| `author`, `body` | `"[deleted]"`, no `author_fullname` |
| `created_utc` | Android: `createdAt`, which matched legacy in every pairing (`edge-android`, 6). iOS: decision: the post's `createdAt`, since iOS has none; tests skip it there |
| `score`, `ups` | Decision: `0` (legacy kept the real score; tests skip it). `downs: 0` |
| `likes` | `null` |
| `collapsed_reason_code` | `initiallyCollapsedReason` (iOS; `DELETED` there). Android has only `isInitiallyCollapsed`: decision: `"DELETED"` when it's true, else `null` |
| `edited` | `false` |
| `distinguished`, `removed_by_category` | `null` |
| `score_hidden`, `saved`, `stickied`, `locked`, `archived` and every other flag | `false` |
| `send_replies` | `true` |
| `gilded` | `0` |
| `parent_id`, `link_id`, `subreddit`, `subreddit_id`, `depth`, `replies` | as for any comment |

## `more` stub

Legacy `{"kind": "more", "data": {count, name, id, parent_id, depth, children}}`. Apollo reads `count`, `name`, `parent_id` and `children` (not `depth`: it works out depth from the tree) and sends `name` and `children` back unchanged in `/api/morechildren` (one stub per request) ([`apollo-notes.md`](apollo-notes.md) "Comment trees"). Houston renders one stub per `MoreComments` tree entry:

| Legacy | Value |
|---|---|
| `parent_id` | the tree entry's `parentId`, or the post's fullname at depth 0 |
| `depth` | derived from the parent chain, as for comments ([`morechildren.md`](endpoints/morechildren.md) "Reply") |
| `count` | `more.count` |
| `name` | `t1_` + a synthetic key, `hz-<key>` (see [`morechildren.md`](endpoints/morechildren.md)); `id` the same without `t1_` |
| `children` | `[ "hz-<key>" ]`: one synthetic ID. Apollo only joins and sends it back |

Decision (never observed: across every Android fixture, 1,358 stubs, `isTooDeepForCount` is always `false` and `count` is never 0): a stub above depth 10 with `isTooDeepForCount: true` or `count: 0` renders with `count: 1`, so Apollo shows a load-more row and calls `morechildren` instead of treating it as "Continue thread…".

**Deep-thread stubs.** Legacy shows comments down to depth 9; below that it has only a "continue this thread" stub at depth 10: `count: 0`, `children: []`, `id: "_"`, `name: "t1__"`, `parent_id` = the depth-9 comment (`edge-video/*/expected/comments-000004.json`, four of them, and no comment or other stub deeper than 9 in any `expected/` file). Apollo shows "Continue thread…" for any stub with `count: 0` and, on a tap, opens the thread of the comment in its `parent_id` instead of calling `morechildren`; only `count` and `parent_id` are read on that path ([`apollo-notes.md`](apollo-notes.md) "Comment trees"). Every deep stub Houston renders, including one it folds deeper comments into, has `count: 0`. Rule, by **absolute** depth (after a `morechildren` reply's depths are shifted, [`morechildren.md`](endpoints/morechildren.md)):

- A `MoreComments` entry at absolute depth 10 or more renders as this deep stub, whatever its cursor. Android's are `commenttree:…::10:d1:t1_<parent>` cursors (observed: 13 on the deep thread, `deep-thread-android`; none of the `deep_comment:` form). iOS used `deep_comment:t1_<id>` (`post-detail/replay-desktop-web/03`, `edge-video/replay-desktop-web/03`) and sometimes the `commenttree:…::10:d1:…` form (`post-detail/replay-desktop-web/06`).
- A comment at absolute depth 10 or more isn't rendered (a reply-chain load-more from a deep stub can reach past 9; no fixture shows one yet, since the deepest `morechildren` reply captured reaches depth 10 only with a stub); its depth-9 ancestor gets one deep stub instead, however many such comments it has.
- The deep stub's `parent_id` is the depth-9 comment (the entry's `parentId`, which the cursor also names). It gets no store entry: Apollo never sends it back.
- **In a single-thread read**, apply these limits to the depths **after** renumbering ([`comments.md`](endpoints/comments.md) "Single thread"). Observed: legacy shows the reply of a depth-9 focused comment inline, at renumbered depth 4 for `context=3` and 9 for `context=8`, though it's at absolute depth 10 (`focused-followup-android/replay-android-web/expected/`). In the GraphQL reply that comment is a depth-10 stub; the extra load-more turns it into the comment.

## Subreddit (`t5`)

GraphQL node: `SubredditsForNames.subredditsInfoByNames[]`, or a post's `subreddit`. Fixtures: `subreddit-feed/*` and `subreddit-feed-sorts/*` (`expected/r-*-about.json`).

| Legacy field | Source | Notes |
|---|---|---|
| `kind` | `"t5"` | |
| `id` | `id` without `t5_` | |
| `created_utc` | `createdAt` | |
| `display_name` | `name` | |
| `url` | `path` | `/r/<name>/` |
| `title` | `title` | |
| `public_description` | `publicDescriptionText` | |
| `description` | `description.markdown` | The sidebar |
| `description_html`, `submit_text_html` | `null` | |
| `submit_text` | `submitText` | |
| `subscribers` | `subscribersCount` | GraphQL sends a float; send an integer |
| `accounts_active` | `activeCount` | Legacy leaves this key out in all three `about.json` fixtures; tests skip it |
| `over18` | `isNsfw` | |
| `subreddit_type` | `type`, lowercased | |
| `user_is_subscriber` | `isSubscribed` | |
| `user_is_contributor` | `isContributor` | |
| `user_is_banned` | `isUserBanned` | |
| `user_is_moderator` | `modPermissions != null` | Not seen as a moderator in a fixture yet |
| `user_sr_flair_enabled` | `authorFlairSettings.isEnabled` | |
| `can_assign_user_flair` | `authorFlairSettings.isSelfAssignable` | |
| `user_flair_template_id` | `authorFlair.template.id` | |
| `is_crosspostable_subreddit` | `isCrosspostDestination` | Legacy sent `null` where GraphQL said `false` (`subreddit-feed-sorts`); tests treat `null` and `false` as equal |
| `submission_type` | from `allowedPostTypes`: `"any"` if it holds both `LINK` and `TEXT`, `"link"` or `"self"` if only one | |
| `allow_images`, `allow_videos`, `allow_videogifs` | `allowedPostTypes` contains `IMAGE`, `VIDEO`, `IMAGE` | `subreddit-feed`: the test subreddit (no `VIDEO`) has `allow_videogifs: true`, so GIFs follow images |
| `icon_img` | `styles.legacyIcon.url` | `""` when null, as legacy |
| `community_icon` | `styles.icon`, unchanged | GraphQL's URL is `…?width=64&frame=1&auto=webp&s=…` (64 px), legacy's `…?width=256&s=…` (256 px). Decision: pass it through as GraphQL sends it; never rewrite or strip the query, which carries Reddit's signature (README "Signed media URLs"; an unsigned `?width=256` gets 403, [`api-info.md`](endpoints/api-info.md) "Subreddit IDs"). Tests compare host and path. `""` when null. Exception: [`subreddit-about.md`](endpoints/subreddit-about.md) takes it from `FetchStructuredStyleAndWidgets` at 256 px |
| `banner_img` | `styles.legacyBannerBackgroundImage` | The same URL as legacy (`subreddit-lookup`, `subreddit-feed-sorts`). `""` when null, as legacy |
| `banner_background_image` | `styles.bannerBackgroundImage`, unchanged | Same host and path as legacy; the query differs (legacy `?width=4000&s=…`, GraphQL `?frame=1&auto=webp&s=…`), and both are signed, so pass it through (README "Signed media URLs"). `""` when null |
| `mobile_banner_image` | `styles.mobileBannerImage`, unchanged | Same host and path as legacy; legacy sends it with no query, GraphQL with a signed one. Pass it through. `""` when null |
| `banner_background_color` | `styles.bannerBackgroundColor`, lowercased | `""` when null |
| `header_img` | none: `null` | Legacy's `header_img` is the old-style header image, a different image from every GraphQL `styles` field (`subreddit-lookup`, `subreddit-feed-sorts`). An earlier version of this row took `legacyBannerBackgroundImage`, which is legacy's `banner_img`. Apollo reads `header_img` as `RDKSubreddit.headerImageURL` |
| `key_color` | `styles.legacyPrimaryColor`, lowercased | `""` when null |
| `primary_color` | `styles.primaryColor`, lowercased | `""` when null |
| `header_title`, `submit_link_label`, `submit_text_label` | default `""` | Not in `SubredditsForNames`. `""` is legacy's value for a subreddit that sets none (`subreddit-feed/*`); the busy one sets them (`subreddit-feed-sorts`), so tests skip these three |
| `public_traffic` | default `false` | As legacy in all three `about.json` fixtures |
| `is_enrolled_in_new_modmail` | default `null` | As legacy in all three |
| `whitelist_status`, `community_rules`, `spam_comments`, `spam_links`, `spam_selfposts` | absent | Legacy leaves them out in all three; rules come from `/r/<sub>/about/rules`, which Apollo calls separately |

**`/api/info.json` by `t5_` ID** renders a partial subreddit from `SubredditsInfoByIds` instead, with the fields its node carries and no defaults ([`api-info.md`](endpoints/api-info.md) "Subreddit IDs").

**Defaults when the node is partial.** Decision: the drawer (`subreddits-mine`) and search (`subreddits-search`) nodes carry only some of these sources. Every field the table maps from a source the node lacks takes: `""` for `title`, `public_description`, `description`, `submit_text`, `icon_img`, `community_icon`, `header_img`, `key_color` and `primary_color`, `0` for `subscribers` and `created_utc`, `"public"` for `subreddit_type`, `"any"` for `submission_type`, `true` for `allow_images`, `allow_videos` and `allow_videogifs`, `false` for every `user_is_*`, `user_sr_flair_enabled`, `can_assign_user_flair` and `over18`, and `null` for `user_flair_template_id`, `accounts_active` and `is_crosspostable_subreddit`. The rows above whose source is a default apply as written. These are placeholders, not legacy's values for a given subreddit; whether Apollo shows any of them on those screens is to check in the simulator ([`subreddits-mine.md`](endpoints/subreddits-mine.md)).

## User (`t2`)

GraphQL node: `GetRedditorByNameApollo.redditorInfoByName`. Fixtures: `user/*`, `user-self/*` (`expected/user-*-about.json`), and the `user-*-about.json` files every post scenario fetched for its author.

| Legacy field | Source | Notes |
|---|---|---|
| `kind` | `"t2"` | |
| `id` | `id` without `t2_` | |
| `created_utc` | `profileInfo.createdAt` | The profile subreddit's creation time; equal to legacy for `user/replay-desktop-web` (the `user-self` value is scrubbed) |
| `name` | `name` | |
| `link_karma` | `karma.fromPosts` | |
| `comment_karma` | `karma.fromComments` | |
| `awarder_karma`, `awardee_karma` | default `0` | |
| `is_gold` | `isGilded` | |
| `is_mod` | `moderatedSubreddits.edges` not empty | |
| `is_friend` | default `false` | Friends no longer exist |
| `subreddit.over_18` | `profileInfo.isNsfw` | The profile is NSFW; legacy nests it in `subreddit` (`user/replay-desktop-web/expected/user-user_1-about.json`) |
| `over_18` | default absent | Legacy sends a top-level `over_18` only on the signed-in user's own profile (`user-self`: `true`, the account's NSFW preference, while `profileInfo.isNsfw` is `false`). No captured GraphQL field holds it, and Apollo never uses it ([`apollo-notes.md`](apollo-notes.md) "Key paths per model"). Leave it out |
| `has_verified_email` | `isVerified` | |
| `subreddit.user_is_subscriber` | `profileInfo.isSubscribed` | "Following"; legacy nests it in `subreddit` |
| `has_mail`, `has_mod_mail`, `coins`, `gold_creddits`, `pref_no_profanity` | only on `/api/v1/me`; defaults `false`/`0` | |

A suspended account shows up as `UnavailableRedditor` (seen as comment authors, with `isPermanentlySuspended: true`); what `GetRedditorByNameApollo` returns for one, and the matching legacy `about.json`, hasn't been captured.
