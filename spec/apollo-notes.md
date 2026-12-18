# What Apollo does with legacy replies

The spec's claims about Apollo's own behaviour (which fields it reads, how it pages, what it sends back), each with where it comes from, so a maintainer can check it in a disassembler. Everything here comes from static analysis of the Apollo binary that Apollo-Reborn patches (checked 2026-11-24), not from running it. Sources are ObjC selectors and model key paths; Apollo's networking layer is its own fork of RedditKit, with class prefix `RDK`, and its UI is Swift (classes named below by their Swift names).

Claims that weren't checked are listed at the end; the spec marks those places as unverified.

## Models

**Claim:** Apollo reads exactly the key paths in each model's `+JSONKeyPathsByPropertyKey` and nothing else from a legacy object ([`README.md`](README.md) "What Apollo reads", every table in [`things.md`](things.md)).

**Source:** RedditKit's models are Mantle models (`MTLJSONSerializing`). Each class's `+JSONKeyPathsByPropertyKey` returns a constant dictionary of property → key path, and a subclass adds its own with `mtl_dictionaryByAddingEntriesFromDictionary:`. `+[MTLJSONAdapter modelOfClass:fromJSONDictionary:error:]` reads only those paths.

| Model | Used for | Key paths of note |
|---|---|---|
| `RDKThing` | everything | `data.id`, `kind` (no `name`: the fullname is built from `kind` and `id`). The tweak's own parsers do read `name`; see below the table |
| `RDKCreated` | everything dated | `data.created_utc` |
| `RDKVotable` | posts, comments | `data.ups`, `data.downs`, `data.score`, `data.likes` |
| `RDKLink` | `t3` | the full list is under "Key paths per model" below; includes `data.selftext_html`, `data.send_replies`, `data.media.reddit_video`, `data.preview.images`, `data.preview.reddit_video_preview`, `data.crosspost_parent_list`, `data.gallery_data.items`, `data.media_metadata`, `data.poll_data` |
| `RDKComment` | `t1` | the full list is below; includes `data.body_html`, `data.link_author`, `data.link_title`, `data.replies`, and `data.contentText`, `data.contentHTML`, `data.link`, `data.parent` (write replies). No `data.depth`, no `data.num_comments` |
| `RDKMoreComments` | `more` | `data.children`, `data.count`, `data.name`, `data.parent_id` |
| `RDKSubreddit` | `t5` | the full list is below |
| `RDKUser`, `RDKMe` | `t2` | the full list is below; `data.subreddit.user_is_subscriber` for following; `RDKMe` reads the same keys without `data.` (for `/api/v1/me`: `-[RDKClient currentUserWithCompletion:]` parses the whole reply with `+[MTLJSONAdapter modelOfClass:fromJSONDictionary:error:]` as an `RDKMe`, not through `+[RDKObjectBuilder objectFromJSON:]`, which would give an `RDKUser` for `t2`) |
| `RDKMessage`, `RDKCommentReplyMessage` | inbox | see "Inbox" |
| `RDKTrophy` | trophies | `data.name`, `data.description`, `data.icon_70`, `data.icon_40`, `data.award_id`, `data.url` |
| `RDKPoll`, `RDKPollOption` | `poll_data` | `options`, `total_vote_count`, `user_selection`, `voting_end_timestamp`; options `id`, `text`, `vote_count` |
| `RDKVideo` | `reddit_video` | `hls_url`, `fallback_url`, `scrubber_media_url`, `width`, `height`, `duration`, `is_gif` |
| `RDKLinkPreviewMedia`, `RDKLinkPreviewItem` | `preview.images[]` | `source`, `resolutions`, `variants.gif.*`, `variants.mp4.*`; items `url`, `width`, `height` |
| `RDKGalleryItemImage` | `media_metadata` items | `x`, `y`, `u`, `mp4` |

**The tweak reads `data.name`.** Besides Apollo's models, the Apollo-Reborn tweak parses some of Houston's replies itself and keys posts by `data.name`:
- Community Highlights enriches its cards with `/api/info.json?id=t3_…&raw_json=1` (`ApolloHLParseInfoListing` in `src/ApolloSubredditHighlights.xm` maps `data.name` to an item). Seen in the simulator on a busy subreddit, with Houston's reply lacking `name`: `info enrich status=200 ids=5 resolved=0`, and every card after the second lost its comment count and flair; `resolved=5` once the tweak fell back to `kind` + `id`.
- Request coalescing (`ApolloHoustonCutListing` in `src/ApolloHouston.xm`) cuts a joining lookup's children out of a larger listing by `data.name`.

The tweak now falls back to `kind` + `id` in both places, but Houston sends `name` anyway ([`things.md`](things.md) "Post", "Comment").

**The tweak reads flair colours.** `ApolloFlairColors.xm` hooks `MTLJSONAdapter` and reads `link_flair_background_color`, `link_flair_text_color`, `author_flair_background_color` and `author_flair_text_color` from the raw JSON of every model, though Apollo's flair model drops the colours. Without them, posts from Houston's replies showed flair without colours ([`things.md`](things.md) "Flair colours").

### Key paths per model

Each model's own `+JSONKeyPathsByPropertyKey` dictionary, decoded from the binary (2026-11-24). A model also reads its parent's paths, as marked. These lists are the source of truth for the field tables in [`things.md`](things.md); a field a table needs that isn't here is something Houston sends only for fidelity. Two consequences the reviews asked about: comments have no `collapsed` key (only `data.collapsed_reason_code`), and users have no `icon_img` or `snoovatar_img` key.

- **`RDKThing`**: `data.id`, `kind`.
- **`RDKCreated`** (plus `RDKThing`'s): `data.created_utc`.
- **`RDKVotable`** (plus `RDKCreated`'s): `data.downs`, `data.likes`, `data.score`, `data.ups`.
- **`RDKLink`** (plus `RDKVotable`'s): `data.all_awardings`, `data.approved`, `data.approved_by`, `data.archived`, `data.author`, `data.author_cakeday`, `data.author_flair_richtext`, `data.author_flair_text`, `data.banned_at_utc`, `data.banned_by`, `data.can_mod_post`, `data.contest_mode`, `data.crosspost_parent_list`, `data.crosspost_parent_list.media.reddit_video`, `data.distinguished`, `data.domain`, `data.edited`, `data.gallery_data.items`, `data.hidden`, `data.ignore_reports`, `data.is_crosspostable`, `data.is_original_content`, `data.is_self`, `data.link_flair_css_class`, `data.link_flair_richtext`, `data.link_flair_text`, `data.locked`, `data.media.reddit_video`, `data.media_metadata`, `data.mod_note`, `data.mod_reason_by`, `data.mod_reason_title`, `data.mod_reports`, `data.num_comments`, `data.num_reports`, `data.over_18`, `data.parent_whitelist_status`, `data.permalink`, `data.poll_data`, `data.post_hint`, `data.preview.images`, `data.preview.reddit_video_preview`, `data.removed`, `data.removed_by_category`, `data.rpan_video`, `data.saved`, `data.score`, `data.selftext`, `data.selftext_html`, `data.send_replies`, `data.spam`, `data.spoiler`, `data.stickied`, `data.subreddit`, `data.subreddit_id`, `data.subreddit_type`, `data.suggested_sort`, `data.thumbnail`, `data.title`, `data.upvote_ratio`, `data.url`, `data.user_reports`, `data.view_count`, `data.visited`.
- **`RDKComment`** (plus `RDKVotable`'s): `controversiality`, `data.all_awardings`, `data.approved`, `data.approved_by`, `data.archived`, `data.author`, `data.author_cakeday`, `data.author_flair_richtext`, `data.author_flair_text`, `data.author_fullname`, `data.banned_at_utc`, `data.banned_by`, `data.body`, `data.body_html`, `data.collapsed_reason_code`, `data.contentHTML`, `data.contentText`, `data.distinguished`, `data.edited`, `data.gilded`, `data.ignore_reports`, `data.link`, `data.link_author`, `data.link_id`, `data.link_title`, `data.locked`, `data.media_metadata`, `data.mod_note`, `data.mod_reason_by`, `data.mod_reason_title`, `data.mod_reports`, `data.parent`, `data.parent_id`, `data.removed`, `data.replies`, `data.saved`, `data.score`, `data.score_hidden`, `data.send_replies`, `data.spam`, `data.stickied`, `data.subreddit`, `data.subreddit_id`, `data.user_reports`.
- **`RDKMoreComments`** (plus `RDKThing`'s): `data.children`, `data.count`, `data.name`, `data.parent_id`.
- **`RDKSubreddit`** (plus `RDKCreated`'s): `data.accounts_active`, `data.allow_images`, `data.allow_videogifs`, `data.allow_videos`, `data.can_assign_user_flair`, `data.community_icon`, `data.community_rules`, `data.description`, `data.description_html`, `data.display_name`, `data.header_img`, `data.header_title`, `data.icon_img`, `data.is_crosspostable_subreddit`, `data.is_enrolled_in_new_modmail`, `data.key_color`, `data.over18`, `data.primary_color`, `data.public_description`, `data.public_traffic`, `data.spam_comments`, `data.spam_links`, `data.spam_selfposts`, `data.submission_type`, `data.submit_link_label`, `data.submit_text`, `data.submit_text_html`, `data.submit_text_label`, `data.subreddit_type`, `data.subscribers`, `data.title`, `data.url`, `data.user_flair_template_id`, `data.user_is_banned`, `data.user_is_contributor`, `data.user_is_moderator`, `data.user_is_subscriber`, `data.user_sr_flair_enabled`, `data.whitelist_status`.
- **`RDKUser`** (plus `RDKCreated`'s): `data.awardee_karma`, `data.awarder_karma`, `data.coins`, `data.comment_karma`, `data.gold_creddits`, `data.has_mail`, `data.has_mod_mail`, `data.has_verified_email`, `data.is_friend`, `data.is_gold`, `data.is_mod`, `data.link_karma`, `data.name`, `data.over_18`, `data.pref_no_profanity`, `data.subreddit.user_is_subscriber`.
- **`RDKMe`** (plus `RDKUser`'s): `awardee_karma`, `awarder_karma`, `coins`, `comment_karma`, `created_utc`, `gold_creddits`, `has_mail`, `has_mod_mail`, `has_verified_email`, `id`, `is_friend`, `is_gold`, `is_mod`, `link_karma`, `name`, `over_18`, `pref_no_profanity`.
- **`RDKMessage`** (plus `RDKCreated`'s): `data.author`, `data.body`, `data.body_html`, `data.dest`, `data.distinguished`, `data.first_message`, `data.first_message_name`, `data.new`, `data.replies`, `data.subject`, `data.subreddit`, `data.was_comment`.
- **`RDKCommentReplyMessage`** (plus `RDKMessage`'s): `data.context`, `data.distinguished`, `data.likes`, `data.link_title`, `data.parent_id`.
- **`RDKTrophy`** (plus `RDKThing`'s): `data.award_id`, `data.description`, `data.icon_40`, `data.icon_70`, `data.name`, `data.url`.
- **`RDKMultireddit`**: `data.can_edit`, `data.copied_from`, `data.created_utc`, `data.description_html`, `data.description_md`, `data.display_name`, `data.name`, `data.path`, `data.subreddits`, `data.visibility`.

`controversiality` on `RDKComment` has no `data.` prefix, so it never matches a legacy comment. `RDKMessage`'s `type` property is mapped from `data.author` (see "Inbox").

Parsed but never used: `over_18` and `pref_no_profanity` on `RDKUser`/`RDKMe`. `over_18` fills the `over18` property, whose getter `isOver18` is called only by `-[RDKClient updateCurrentUserWithNewUser:]`. That method copies a freshly fetched user's `linkKarma`, `commentKarma`, `inboxCount`, `totalCoins`, `hasVerifiedEmailAddress`, `hasMail`, `hasModeratorMail`, `isGold`, `isFriend`, `isMod` and `over18` onto `currentUser` (`-[RDKClient updateCurrentUserWithCompletion:]` calls it with whatever `currentUserWithCompletion:` parsed, with no check), and nothing reads `currentUser`'s `over18` afterwards: the `isOver18` selector has no other call site in the app, for any class. `pref_no_profanity` fills `noProfanity`, whose getter is never called. Apollo's NSFW behaviour comes from its own settings. (Checked for direct calls only; a run-time key lookup wouldn't show, and the only references to the key names are the models' key-path tables.)

`+[RDKObjectBuilder classForObjectKind:]` maps `t1`–`t6`, `LabeledMulti`, `LabeledMultiDescription`, `modaction` and `more` to classes; other kinds give nil and the object is dropped (`+[RDKObjectBuilder objectFromJSON:]`).

## Listings and paging

| Claim | Source |
|---|---|
| A listing needs `kind: "Listing"` and `data.children` | `-[RDKClient objectsFromListingResponse:]` checks `kind` against `Listing`, then builds each of `data.children` with `objectFromJSON:` |
| `after` is opaque; Apollo never sends `count` | `+[RDKPagination paginationFromListingResponse:]` stores `data.after` and `data.before` as strings (and returns nil when both are null); `-[RDKPagination dictionaryValue]` sends back only `limit`, `after` (or `before`), `t` and `sort` |
| Page sizes are free | Nothing compares a page's item count with `limit`: `PostsViewController`'s page completion (the closure that calls `setLimit:`, `setTimeMethod:` and `setUserContentSortingMethod:` on the new `RDKPagination`) only checks whether a pagination came back and whether the page had items |
| An empty page ends a feed, even with an `after` | The same completion treats "no pagination" or "no new links" as the end of the feed |
| The one place Apollo builds an `after` itself is debug-only | `PostsViewController` builds an `RDKPagination` with `setAfter:` (a post's bare `identifier`) only on the path gated by `appStoreReceiptURL`'s last component being `sandboxReceipt` (TestFlight and debug builds) |

## Bodies and HTML

**Claim:** Apollo renders bodies from the markdown; the HTML only switches on a plain-text fast path ([`README.md`](README.md) "HTML fields are left out, except a post's"). A post is different in one way: without HTML its text isn't shown at all.

**Source:** Swift `MarkdownNode` has `source` and `sourceHTML` properties, set together from `selfText`/`selfTextHTML` (posts) and `body`/`bodyHTML` (comments). When `sourceHTML` is non-nil and the regex `isReallyHTMLRegex` (in `CommentBodyHelper.swift`, pattern `\\|\:\w+\:|<(?!/?(?:div|p|!))`) finds no match in it, the node shows the markdown source as plain text (blank-line runs collapsed). Otherwise, and always when `sourceHTML` is nil, it parses the markdown.

**A post's body needs both strings.** The two places that build a post's body node read `selfText`, then `selfTextHTML`, and leave the body out when either is nil or empty: the comments header (`CommentsHeaderCellNode`; the function at `0x100568f58`, the checks from `0x100569908`) and the feed cell (the function at `0x1003a0a24`, the checks from `0x1003a1454`). Each sends `selfText` and branches away on nil, sends `selfTextHTML` and branches away on nil, then tests each string's count for zero. Comments and the sidebar have no such check.

Observed in the simulator on 2026-12-01, with Houston's replies and a post whose `selftext` was 1,347 characters:

| `selftext_html` | Feed | Above the comments |
|---|---|---|
| `null` | no text, and an empty block where it goes | no text |
| HTML with only `div` and `p` tags | the text | the text as plain markdown (`[label](url)` shown as typed) |
| the stand-in of [`things.md`](things.md) "Self text" | the text | the text, formatted (links, a list, bold) |

The same replies' comments (`body_html: null`) and sidebar (`description_html: null`) drew formatted: quotes, bold, headings, lists, a table. So `null` is right for those and wrong for a post ([`things.md`](things.md) "Self text" has what Houston sends).

## Comment trees

| Claim | Source |
|---|---|
| `morechildren` carries one stub, unchanged | `-[RDKClient moreComments:forLink:sort:completion:]` builds `link_id` (the link's `fullName`), `children` (the stub's `children` joined with `,`), `id` (the stub's `fullName`, i.e. `data.name`), `sort`, `limit_children` (`false`, sent as `0`) and `api_type=json`, and POSTs them through `postMoreCommentsListingTaskWithPath:parameters:completion:` |
| Apollo never splits or merges the stubs it sends | Both callers pass a parsed `RDKMoreComments`: `CommentsViewController`'s "load more" tap (which also records it in `queuedMoreComments`) and its batch fetch (`beginBatchFetching`, `completeBatchFetching:`), which takes the last item of `CommentTree.flatCommentsCache` |
| Apollo builds stubs of its own, but never sends them | `CommentTree` collapses a top-level comment's replies into a local `RDKMoreComments` it creates itself: `setIdentifier:` with `fakeMC` + the comment's ID, `setParentID:` with `t1_` + the comment's ID, `setAvailableLocally:` `YES`, `setCount:` with the number of hidden replies, and `setDepth:` 1; the replies are kept in `topCommentIDToReplies`. This is the **only** place `availableLocally` is set. Tapping such a stub (the tap path checks `-[RDKMoreComments availableLocally]`) expands the stored replies locally; it never calls `morechildren` and has nothing to do with legacy's stubs |
| The batch fetch only requests a stub with `count > 0` | The batch-fetch path checks `-[RDKMoreComments count]` before calling |
| A stub with `count: 0` is "Continue thread…" and opens the parent's thread | `MoreCommentsCellNode` labels a stub "Continue thread…" when `-[RDKMoreComments count]` is 0 ("1 more reply" when it's 1). `CommentsViewController`'s tap handler checks `count` first: when it's below 1 and `parentID` starts with `t1` (and is longer than 3 characters), it pushes a new comments view for the link's `identifier` and the comment `parentID` minus its `t1_` prefix, i.e. a `/comments/<post>/_/<comment>.json` read. Otherwise it goes on to the load-more path above. So for Houston's deep stub **only `count: 0` and `parent_id` = the depth-9 comment matter**; its `id`, `name` and `children` aren't read on this path (legacy's `"_"`, `"t1__"`, `[]` are kept for fidelity). Traced statically (2026-11-26); not yet tried in the simulator. Houston answers that read with the single-thread rule in [`comments.md`](endpoints/comments.md) "Single thread". |
| `morechildren` replies are flat things placed by `parent_id` | The completion parses `json.data.things[]` with `-[RDKClient objectsFromDataThingsListingResponse:]` |

## Writes

| Claim | Source |
|---|---|
| `/api/comment` and `/api/editusertext` replies are read as an `RDKComment` | `objectsFromDataThingsListingResponse:` on `json.data.things[]` |
| Their HTML isn't read | `RDKComment`'s `submissionContentHTML` (key path `data.contentHTML`) has no callers besides its declaration |

## Inbox

| Claim | Source |
|---|---|
| A `t1` with `was_comment: true` becomes a comment-reply message | `+[RDKObjectBuilder objectFromJSON:]` picks `RDKMessage` for a `t1` that has `data.was_comment`; `+[RDKMessage classForParsingJSONDictionary:]` then picks `RDKCommentReplyMessage` when it's true |
| Legacy `type` isn't read | `RDKMessage`'s `type` property is mapped from `data.author` with a transformer that compares it with `+[RDKClient sharedClient].currentUser.username` (sent or received) |
| `RDKCommentReplyMessage` reads `context`, `distinguished`, `link_title`, `parent_id`, `likes` | its `+JSONKeyPathsByPropertyKey`, on top of `RDKMessage`'s `author`, `was_comment`, `distinguished`, `first_message`, `first_message_name`, `body`, `body_html`, `dest`, `replies`, `subject`, `subreddit`, `new` |
| The Inbox looks up the parents of comment replies through `/api/info.json` | On each page of All, Unread, Comment Replies and Mentions, Apollo collects the `parent_id`s of the comment-reply messages (mixed `t1_` and `t3_`), removes duplicates, and fetches up to 100 through `-[RDKClient thingsByFullNames:completion:]`. This is the only place Apollo sends `t1_` IDs to `/api/info.json` |
| From those parents it reads only `name` and `body_html` | `name` matches a parent to its message; results that aren't an `RDKComment` (the `t3_` parents) are dropped. `body_html` becomes a one-line quote in the reply's title through `-[NSString(StripHTML) stripHTMLToNumberOfLines:]`, which removes tags first, then decodes entities. `body` is stored on the message but never shown |
| A missing parent drops the quote; an empty `body_html` shows an empty one | Without a matching parent the title reads "replied to your comment on the post …" |
| Swift only uses `messagesInCategory:pagination:markRead:completion:` | `messageInboxWithPagination:markRead:completion:` and `unreadMessagesWithPagination:markRead:completion:` have no Swift callers |

## Subreddit icons

| Claim | Source |
|---|---|
| Apollo fetches subreddit icons by `t5_` fullname through `/api/info.json` | `PostsViewController` (feed pages, only when the defaults bool `ShowSubredditIconsForPosts` is on), `PostsSearchResultsViewController`, `SavedPostsCommentsViewController`, `ProfileViewController` and `RedditListViewController` (the subreddit list, in batches of 100, up to 5; every subscription, followed users' profile subreddits included) all call `-[RDKClient thingsByFullNames:completion:]` with `t5_` IDs only, and run identical completions. RedditKit adds `raw_json=1` and `api_type=json` to every request |
| From each `RDKSubreddit` they read only the name, icon and colour | `name` (`data.display_name`); `iconURL`, which is `communityIconURL` (`data.community_icon`) when non-empty, else `iconImageURL` (`data.icon_img`); `redesignColorHexcode` (`data.primary_color`; the getter strips `#`, and empty gives nil), else `oldSiteColorHexcode` (`data.key_color`). They're written into `SubredditIconTracker`, keyed by the lowercased name |
| Results are matched by name only | Not by ID or position, so the reply's order and any extra entries don't matter. An entry whose name is nil is skipped |
| A missing subreddit, an empty icon or a failed request leaves the letter placeholder | An empty icon stores Apollo's "no icon" marker and drops the colour |
| These icons are drawn at 16 to 28 pt, and none opens full size | From the nodes' setup and layout (2026-11-30): `PostInfoNode.subredditIconNode` (the feed's info row) 16 pt in Compact, 24 pt in Large; `LargePostCellNode` and `CompactPostCellNode` `upperSubredditIconNode` (Show Subreddit at Top) 16 pt; `CrosspostNode.subredditIconNode` 24 pt; `RedditListTableViewCell.subredditIcon` (the subreddit list) 28 pt. None of them adds a tap target or gesture |
| The icon is scaled to the node's pixels before it's drawn, so a larger download costs no memory on screen | Observed at runtime (2026-11-30, iOS 26 simulator, the Large layout): the rounding step that draws each icon onto the theme colour opens its context at the image's own `size` times the screen scale, and the image arrived at 48×48 px for a 16 pt icon whether the download was 64 or 256 px. The subreddit list redraws its icon at 28×28 pt itself |
| A feed icon over 550,000 bytes isn't shown | Before downloading an uncached icon, `PostInfoNode` sends a HEAD request and shows the letter placeholder when `Content-Length` is over 550,000. The top-of-post icon in Compact skips the check |
| The only large subreddit icon is the tweak's | Apollo-Reborn's subreddit header draws the icon at 96 pt and opens it full screen; it reads `community_icon` from `/r/<sub>/about.json` |
| Apollo never sends `sr_name` | `subredditsByNames:` and `subredditsByFullNames:` have no callers. The `sr_name` lookups seen in the simulator come from the tweak's weekly icon refresh, which reads `community_icon` and `icon_img` |

## Subscriptions and timing

| Claim | Source |
|---|---|
| Subscriptions are walked in pages of 100, one after another | the Swift helpers around `subscribedSubredditsInCategory:pagination:completion:` start with `+[RDKPagination paginationWithLimit:]` 100 and request the next page from each completion |
| The refresh timer starts the walk for every account at once | `refreshSubscriptionTimerTickedWithTimer:` loops over `AccountManager`'s accounts and calls `subscribedSubredditsInCategory:pagination:completion:` for each |
| A message check runs alongside the subscription walk | the launch/refresh routine that starts the subscription walk also calls `messagesInCategory:pagination:markRead:completion:` (with no pagination) without waiting for the walk. That the inbox screen and this check overlap is an inference from both using the same call, not traced |

## Inline media in comments

What Apollo reads from a comment's `media_metadata` to draw the images and GIFs embedded in its `body` ([`things.md`](things.md) "Inline media in comments"). Checked in the binary on 2026-12-05.

| Claim | Source |
|---|---|
| A Giphy embed's URL comes from the entry whose key starts with `giphy`: `s.mp4` if it's a string, else `s.gif` | `-[RDKComment inlineGiphyIDsToURLs]` (`0x1000118fc`) builds the ID → URL table that way; `-[RDKComment mp4OrGIFURLForInlineGiphyWithID:]` (`0x100011620`) does the same for one `giphy\|<id>` key |
| Any other embed's URL is `s.u` of the entry keyed by the embed's ID | `-[RDKComment inlineRedditImageIDsToURLs]` (`0x100010f70`) takes `s.u` from every entry that has it as a string; an entry with only `s.gif` or `s.mp4` gives no URL |
| A Giphy GIF's thumbnail is `p[0].u` of the Giphy entry whose `s.mp4` or `s.gif` is the URL on show | `-[RDKComment thumbnailURLForInlineGiphyWithRedditURL:]` (`0x1000111ac`) |
| None of these reads `status`, `e`, `m`, `t` or `ext` | the same four methods |

Observed in the simulator on 2026-12-05, in Apollo with the Apollo-Reborn tweak (which draws a comment's images inline), with Houston's reply for one thread edited by hand:

| The comment's `body` and `media_metadata` entry | Shown |
|---|---|
| `![gif](giphy\|<id>)`, no entry (Houston's reply before this was specified) | the text "[Unknown Image]" |
| `![gif](giphy\|<id>)`, `{e: "AnimatedImage", s: {x, y, gif}}` | the GIF; a tap opens it in the media viewer |
| the same with `s.mp4` set to the GIF's URL as well, with legacy's `t` and `ext` added, or as `{e: "Image", s: {x, y, u}}` | the GIF, the same |
| `![gif](<id>)` (an uploaded GIF), `{e: "AnimatedImage", s: {x, y, gif}}` | "[Unknown Image]" |
| the same with `s.u` added | the GIF |
| the GIF's `i.redd.it` URL where the embed was, `{e: "AnimatedImage", s: {x, y, gif}}` | the GIF; a tap opens it in the media viewer |
| `![img](<id>)` (an uploaded image), `{e: "Image", s: {x, y, u}}` | the image, with a link reading "Image" under it |
| the image's `i.redd.it` URL where the embed was, the same entry | the image alone, which is how legacy's reply for the same comment is drawn |

Observed in the simulator on 2026-12-16, on one public thread:

| The comment's `body` | Shown |
|---|---|
| Houston's, `![video](<id>)` with no `media_metadata` entry | "[Unknown Image]" |
| Legacy's, `https://reddit.com/link/<comment>/video/<id>/player`, `media_metadata: null` | the video, playable inline |

The tweak handles that URL itself: it takes the asset ID from the path and plays `https://v.redd.it/<id>/HLSPlaylist.m3u8`, and draws a poster from the DASH manifest, so it needs no `media_metadata` (`ApolloInlineImages.xm`, `ApolloRedditVideoCommentHLSURL`).

## Inline media in self text

Observed in the simulator on 2026-12-15, in Apollo with the Apollo-Reborn tweak, on one public text post whose body is an uploaded image followed by text:

| Reply | Shown where the image goes |
|---|---|
| Houston's, `selftext` `![img](<id>)` with an `{e: "Image", s: {x, y, u}}` entry in `media_metadata` | the text "[Unknown Image]" |
| Legacy's, `selftext` with the signed `preview.redd.it` URL where the embed was | the image |
| Houston's after the fix, `selftext` with the `i.redd.it` URL where the embed was | the image, the same as legacy's |
| Houston's, two `![gif](<id> "<caption>")` embeds left as they were (a second public post, 2026-12-16) | "[Unknown Image]" for each (legacy's text there is `[<caption>](https://i.redd.it/<id>.gif)`) |

`RDKLink` has `mediaMetadata` but none of `RDKComment`'s embed lookups (`inlineRedditImageIDsToURLs`, `inlineGiphyIDsToURLs`), which fits: in self text only a URL draws an image.

Houston's reply with the two captioned GIFs written as `[<caption>](https://i.redd.it/<id>.gif)`, and the video comment above written as its `reddit.com/link/…/player` URL, were checked in the simulator on 2026-12-16: each GIF drew inline with its caption as a link under it, and the video drew and played inline. This matches the tweak's code (`ApolloInlineImages.xm`): it draws a link to an image or GIF inline and keeps the link text as a caption, dropping it only when the text is the URL itself or the word "gif".
## Not checked

Places where the spec needed an Apollo fact and none was established. Each is marked in the spec; check them in the simulator (or the binary) before relying on them:

- What `context` Apollo sends on the `/comments/<post>/_/<comment>.json` read it opens for "Continue thread…" (none captured; [`comments.md`](endpoints/comments.md) defaults to 3).
- Whether Apollo uses `send_replies` for comments at all, given that Android's `PostComments` doesn't carry it ([`things.md`](things.md) "Comment").
- Whether Apollo uses `send_replies` for posts that aren't the viewer's ([`things.md`](things.md) "Post").
- Whether Apollo derives anything from a `fallback_url` of the form `DASH_<n>.mp4` ([`things.md`](things.md) "Media").
- Whether Apollo reads the slug in a permalink, or only the IDs ([`things.md`](things.md) "`ProfilePost`").
- Whether any screen depends on the order of `/subreddits/mine/*` ([`subreddits-mine.md`](endpoints/subreddits-mine.md)).
- Whether any screen shows `link_author` in a user's comment list ([`user-comments.md`](endpoints/user-comments.md)).
- Keys Swift reads straight from raw dictionaries rather than through a model (for example inside `media_metadata` and `gallery_data` items). Short keys are compiled into the code rather than stored as strings, so a string search can't rule them out.
- What Apollo reads from a successful `/api/submit` reply ([`submit.md`](endpoints/submit.md)), and whether it uses `parent`/`link` from an `editusertext` reply ([`editusertext.md`](endpoints/editusertext.md)).
- The legacy shape of `/api/v1/user/<name>/trophies` ([`user-trophies.md`](endpoints/user-trophies.md)) comes from Reddit's API documentation plus `RDKTrophy`'s keys, not from a capture.
