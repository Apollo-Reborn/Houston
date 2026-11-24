# Objects

Field tables for the legacy objects every endpoint renders: posts (`t3`), comments (`t1`), `more` stubs, subreddits (`t5`) and users (`t2`). Each table lists **only the fields Apollo reads** (see [`README.md`](README.md) "What Apollo reads"); a renderer may leave every other legacy field out. Fields are under `data.` in the legacy object.

Sources are GraphQL paths relative to the object's node. "Default" means GraphQL has nothing and the renderer sends the given value. Conventions (IDs, timestamps, enums, votes, authors) are in [`README.md`](README.md) "Conventions".

## Post (`t3`)

GraphQL node: a `SubredditPost` (also `ProfilePost`, `DeletedSubredditPost`), from `FeedPostDetailsByIds.postsInfoByIds[]`, `PostInfoById.postInfoById`, a feed cell's post, or `CreateSubredditPost`'s `post`. Fixtures: `api-info/*` (5 posts plus 7 single reads, with `expected/api-info.json`), `api-info-deleted-removed-video/*`, and every `edge-*` scenario (post in the first listing of `expected/comments-*.json`).

| Legacy field | Source | Notes |
|---|---|---|
| `kind` | `"t3"` | |
| `id` | `id` without `t3_` | |
| `created_utc` | `createdAt` | |
| `title` | `title` | |
| `url` | `url` | Equal to legacy in the fixtures except for a few galleries and link posts with tracking parameters; take GraphQL's as is |
| `permalink` | `permalink` | |
| `domain` | `domain` | |
| `author` | `authorInfo.displayName` | `"[deleted]"` when `authorInfo` is null |
| `author_flair_text` | `authorFlair.text` | null when `authorFlair` is null |
| `author_flair_richtext` | `authorFlair.richtext` | Legacy wants the flat list `[{"e":"text","t":…}, {"e":"emoji","a":…,"u":…}]`. GraphQL's post `authorFlair.richtext` is a string holding either that list or a `{"document":[…]}` rich-text document; parse it, and for a document take the `par` element's children. `[]` when there's no flair |
| `author_cakeday` | `authorInfo.isCakeDayNow` | Legacy sends it only when true; sending `false` is fine |
| `subreddit` | `subreddit.name` | |
| `subreddit_id` | `subreddit.id` | |
| `subreddit_type` | `subreddit.type`, lowercased | |
| `score`, `ups` | `score` | `downs: 0` |
| `likes` | `voteState` | |
| `upvote_ratio` | `upvoteRatio` | A number (GraphQL sends `1` as an integer; either is fine). null on removed posts → `1.0` |
| `num_comments` | `commentCount` | |
| `is_self` | `isSelfPost` | |
| `selftext` | `content.markdown` | `""` for link posts. When `content` is null on a deleted or removed post: `"[deleted]"` or `"[removed]"` |
| `selftext_html` | `null` | See README "What Apollo reads" |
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
| `send_replies` | `authorOnlyInfo.isReceivingPostReplies` | Only present on your own posts; default `true` |
| `can_mod_post` | `subreddit.modPermissions != null` | |
| `link_flair_text` | `flair.text` | null without flair |
| `link_flair_richtext` | `flair.richtext` (a JSON string of the flat list) | Parse it; `[]` without flair |
| `link_flair_css_class` | default `null` | Not in GraphQL; legacy sends `""` or a class Apollo only uses for colours it also has from the template |
| `thumbnail` | see "Thumbnail" | |
| `post_hint` | see "Media" | |
| `preview` | see "Media" | Apollo reads `preview.images` and `preview.reddit_video_preview` |
| `media` | see "Media" | Apollo reads `media.reddit_video` |
| `media_metadata`, `gallery_data` | see "Gallery" | |
| `crosspost_parent_list` | `[ <crosspostRoot.post as a t3 data object> ]` when `crosspostRoot.type == "POST"`, else absent | `edge-crosspost`. The parent needs the same fields, rendered with this table |
| `poll_data` | see "Poll" | |
| `all_awardings` | `awardings[]`, see "Awards" | `[]` is acceptable: awards no longer exist on Reddit |
| `view_count`, `num_reports`, `approved_by`, `banned_by`, `banned_at_utc`, `mod_note`, `mod_reason_by`, `mod_reason_title` | default `null` | Moderators: `moderationInfo` (null for everyone else in the fixtures) is where they would come from; not captured as a moderator |
| `approved`, `removed`, `spam`, `ignore_reports` | default `false` | Same |
| `user_reports`, `mod_reports` | default `[]` | Same |
| `parent_whitelist_status` | default `null` | Ads only |
| `rpan_video` | absent | RPAN is gone |

### Thumbnail

| GraphQL | Legacy `thumbnail` |
|---|---|
| `thumbnail.url` set | that URL (`thumbnail_width`/`_height` from `thumbnail.dimensions` aren't read) |
| no thumbnail, `isNsfw` | `"nsfw"` |
| no thumbnail, `isSpoiler` | `"spoiler"` |
| no thumbnail, `isSelfPost` | `"self"` |
| otherwise | `"default"` |

From 200 posts paired across the fixtures; one image post had a thumbnail URL where legacy said `"default"`, which is harmless.

### Media

`post_hint` (paired across the fixtures: 32 images, 39 videos, 19 links, 17 self posts):

| GraphQL | Legacy `post_hint` |
|---|---|
| `media.typeHint == "IMAGE"` | `"image"` |
| `media.typeHint == "VIDEO"` (Reddit-hosted) | `"hosted:video"` |
| `media.video` set (an embed such as YouTube) | `"rich:video"` |
| not a self post, has `media.still` | `"link"` |
| self post with a preview | `"self"` |
| otherwise | absent |

`preview.images[0]` (one entry), from `media.still`:

- `source` = `{url, width, height}` from `still.source` (`url` and `dimensions`);
- `resolutions` = the other sizes present (`small`, `medium`, `large`, `xlarge`, `xxlarge`, `xxxlarge`; widths 108, 216, 320, 640, 960, 1080) in ascending width;
- `variants.gif` / `variants.mp4` for an animated image, from `media.animated` (`mp4_source` and its sizes); `variants.nsfw` / `variants.obfuscated` from `media.obfuscated` aren't read;
- `id` = `media.previewMediaId`. `enabled` isn't read.

`media.reddit_video` for a Reddit-hosted video (`media.typeHint == "VIDEO"`), from `media.streaming` (`edge-video`, `api-info-deleted-removed-video`):

| Legacy | Source |
|---|---|
| `hls_url` | `streaming.hlsUrl` |
| `fallback_url` | `packagedMedia.muxedMp4s.recommended.url`, else the largest `playbackMp4s.permutations[].source.url`. Legacy's is a `DASH_<height>.mp4` URL; with the web token `muxedMp4s.recommended` can be null |
| `scrubber_media_url` | `streaming.scrubberMediaUrl` |
| `width`, `height` | `streaming.dimensions` |
| `duration` | `streaming.duration` |
| `is_gif` | `streaming.isGif` |

`preview.reddit_video_preview` (a GIF-like video on a link post) has the same fields; not seen in a fixture yet.

### Gallery

`edge-gallery`. Legacy `gallery_data.items[]` = `{media_id: item.media.id, caption: item.caption, outbound_url: item.outboundUrl, id: Int(item.id)}` in order. `media_metadata[<media.id>]` = `{status: "valid", e: "Image" (or "AnimatedImage"), m: item.media.mimetype, s: {u, x, y}, p: [{u, x, y}…], id}`, with `s` from `media.url`/`width`/`height` and `p` from the sized renditions in ascending width. Apollo reads `media_metadata` itself for each item's `x`, `y`, `u` and `mp4`.

### Poll

`edge-poll`. `poll_data` = `{options: [{id, text, vote_count}], total_vote_count: poll.totalVoteCount, user_selection: poll.selectedOptionId, voting_end_timestamp: milliseconds(poll.votingEndsAt)}`. `vote_count` is null until the user has voted or the poll has ended, as in legacy.

### Awards

`awardings[]` → `all_awardings[]`: `{id: award.id, name: award.name, count: total, icon_url: award.icon_128.url, icon_width: 128, resized_icons: [{url, width, height}] from icon_16…icon_96}`. Optional: `[]` loses nothing current.

## Comment (`t1`)

GraphQL node: a `Comment` (or `DeletedComment`) from `PostInfoByIdComments.postInfoById.commentForest.trees[].node`, `UserComments.redditorInfoByName.comments.edges[].node`, or `CreateComment`/`UpdateComment` replies. Fixtures: `post-detail/*` (`expected/comments-0000004.json`), `edge-edited`, `edge-deleted-comment`, `edge-removed-comment`, `user/*` (`expected/user-*-comments.json`).

| Legacy field | Source | Notes |
|---|---|---|
| `kind` | `"t1"` | |
| `id` | `id` without `t1_` | |
| `created_utc` | `createdAt` | |
| `author` | `authorInfo.displayName` | `DeletedRedditor` has `displayName: "[deleted]"`; null `authorInfo` (removed) → `"[deleted]"` |
| `author_fullname` | `authorInfo.id` | Absent when `authorInfo` is null or its `id` is `t2_0` (`DeletedRedditor`) |
| `author_flair_text` | `authorFlair.text` | |
| `author_flair_richtext` | `authorFlair.richtext` | A `{"document":[…]}` string on comments; flatten as for posts. `[]` without flair |
| `author_cakeday` | `authorInfo.isCakeDayNow` | |
| `body` | `content.markdown` | `"[deleted]"` / `"[removed]"` for a tombstone kept because it has replies |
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
| `send_replies` | `commentPrivateInfo.isSendRepliesEnabled` | Only on your own comments; default `true` |
| `collapsed_reason_code` | `initiallyCollapsedReason` | Equal in the fixtures (`DELETED`, `LOW_SCORE`), except `MOD_REMOVED`, which legacy reports as `DELETED`; map it to `"DELETED"` |
| `gilded` | `awardings[].total` summed | `0` is acceptable |
| `all_awardings` | as for posts | |
| `parent_id` | the tree entry's `parentId`, or `parent.id` in `UserComments`; the post's fullname at depth 0 | |
| `link_id` | the post's fullname (`postInfoById.id`, or `postInfo.id` in `UserComments`) | |
| `link_title` | `postInfo.title` | Read in user and inbox listings; absent in threads |
| `link_author` | the post's `authorInfo.displayName` | Only where the post is at hand; else absent |
| `subreddit`, `subreddit_id` | the post's `subreddit.name`, `.id` | |
| `replies` | a `Listing` of child `t1`s and `more` stubs, or `""` when there are none | Built from the flat `trees` list (see [`comments.md`](endpoints/comments.md)) |
| `media_metadata` | from `content.richtextMedia` | Images and GIFs in comments; same shape as a gallery's. Absent when empty |
| `removed`, `spam`, `approved`, `ignore_reports` | default `false` | Moderator data, as for posts |
| `approved_by`, `banned_by`, `banned_at_utc`, `mod_note`, `mod_reason_by`, `mod_reason_title` | default `null` | |
| `user_reports`, `mod_reports` | default `[]` | |
| `contentText`, `contentHTML`, `link`, `parent` | only in `/api/comment` and `editusertext` replies, which carry nothing else | See [`comment.md`](endpoints/comment.md) |

## `more` stub

Legacy `{"kind": "more", "data": {count, name, id, parent_id, depth, children}}`. Apollo reads `count`, `name`, `parent_id` and `children` (and `depth` for indentation), and sends `name` and `children` back unchanged in `/api/morechildren` (one stub per request). Houston renders one stub per `MoreComments` tree entry:

| Legacy | Value |
|---|---|
| `parent_id` | the tree entry's `parentId`, or the post's fullname at depth 0 |
| `depth` | the tree entry's `depth` |
| `count` | `more.count` |
| `name` | `t1_` + a synthetic key, `hz-<key>` (see [`morechildren.md`](endpoints/morechildren.md)); `id` the same without `t1_` |
| `children` | `[ "hz-<key>" ]`: one synthetic ID. Apollo only joins and sends it back |

The deep-thread stub (`more.cursor` starting `deep_comment:`) renders as legacy's "continue this thread": `count: 0`, `children: []`, `id: "_"`, `name: "t1__"`. Apollo opens the parent comment's own thread for it instead of calling `morechildren`, so it needs no cursor.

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
| `subscribers` | `subscribersCount` | Sent as a float; send an integer |
| `accounts_active` | `activeCount` | |
| `over18` | `isNsfw` | |
| `subreddit_type` | `type`, lowercased | |
| `user_is_subscriber` | `isSubscribed` | |
| `user_is_contributor` | `isContributor` | |
| `user_is_banned` | `isUserBanned` | |
| `user_is_moderator` | `modPermissions != null` | Not seen as a moderator in a fixture yet |
| `user_sr_flair_enabled` | `authorFlairSettings.isEnabled` | |
| `can_assign_user_flair` | `authorFlairSettings.isSelfAssignable` | |
| `user_flair_template_id` | `authorFlair.template.id` | |
| `is_crosspostable_subreddit` | `isCrosspostDestination` | |
| `submission_type` | from `allowedPostTypes`: `"any"` if it holds both `LINK` and `TEXT`, `"link"` or `"self"` if only one | |
| `allow_images`, `allow_videos`, `allow_videogifs` | `allowedPostTypes` contains `IMAGE`, `VIDEO`, `IMAGE` | `subreddit-feed`: the test subreddit (no `VIDEO`) has `allow_videogifs: true`, so GIFs follow images |
| `icon_img` | `styles.legacyIcon.url` | `""` when null, as legacy |
| `community_icon` | `styles.icon` | GraphQL's URL asks for `width=64`, legacy's for `width=256`; replace the `width` parameter. `""` when null |
| `header_img` | `styles.legacyBannerBackgroundImage` | |
| `key_color` | `styles.legacyPrimaryColor`, lowercased | `""` when null |
| `primary_color` | `styles.primaryColor`, lowercased | `""` when null |
| `header_title`, `submit_link_label`, `submit_text_label`, `whitelist_status`, `community_rules`, `public_traffic`, `is_enrolled_in_new_modmail`, `spam_*` | default `null` / `false` | Not in `SubredditsForNames`; rules come from `/r/<sub>/about/rules`, which Apollo calls separately |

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
| `over_18` | `profileInfo.isNsfw` | |
| `has_verified_email` | `isVerified` | |
| `subreddit.user_is_subscriber` | `profileInfo.isSubscribed` | "Following"; legacy nests it in `subreddit` |
| `has_mail`, `has_mod_mail`, `coins`, `gold_creddits`, `pref_no_profanity` | only on `/api/v1/me`; defaults `false`/`0` | |

A suspended account shows up as `UnavailableRedditor` (seen as comment authors, with `isPermanentlySuspended: true`); what `GetRedditorByNameApollo` returns for one, and the matching legacy `about.json`, hasn't been captured.
