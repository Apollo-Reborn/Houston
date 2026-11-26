# What Apollo does with legacy replies

The spec's claims about Apollo's own behaviour (which fields it reads, how it pages, what it sends back), each with where it comes from, so a maintainer can check it in a disassembler. Everything here comes from static analysis of the Apollo binary that Apollo-Reborn patches (checked 2026-11-24), not from running it. Sources are ObjC selectors and model key paths; Apollo's networking layer is its own fork of RedditKit, with class prefix `RDK`, and its UI is Swift (classes named below by their Swift names).

Claims that weren't checked are listed at the end; the spec marks those places as unverified.

## Models

**Claim:** Apollo reads exactly the key paths in each model's `+JSONKeyPathsByPropertyKey` and nothing else from a legacy object ([`README.md`](README.md) "What Apollo reads", every table in [`things.md`](things.md)).

**Source:** RedditKit's models are Mantle models (`MTLJSONSerializing`). Each class's `+JSONKeyPathsByPropertyKey` returns a constant dictionary of property → key path, and a subclass adds its own with `mtl_dictionaryByAddingEntriesFromDictionary:`. `+[MTLJSONAdapter modelOfClass:fromJSONDictionary:error:]` reads only those paths.

| Model | Used for | Key paths of note |
|---|---|---|
| `RDKThing` | everything | `data.id`, `kind` (no `name`: the fullname is built from `kind` and `id`) |
| `RDKCreated` | everything dated | `data.created_utc` |
| `RDKVotable` | posts, comments | `data.ups`, `data.downs`, `data.score`, `data.likes` |
| `RDKLink` | `t3` | the post table in [`things.md`](things.md); includes `data.selftext_html`, `data.send_replies`, `data.media.reddit_video`, `data.preview.images`, `data.preview.reddit_video_preview`, `data.crosspost_parent_list`, `data.gallery_data.items`, `data.media_metadata`, `data.poll_data` |
| `RDKComment` | `t1` | the comment table; includes `data.body_html`, `data.link_author`, `data.link_title`, `data.replies`, and `data.contentText`, `data.contentHTML`, `data.link`, `data.parent` (write replies). No `data.depth`, no `data.num_comments` |
| `RDKMoreComments` | `more` | `data.children`, `data.count`, `data.name`, `data.parent_id` |
| `RDKSubreddit` | `t5` | the subreddit table |
| `RDKUser`, `RDKMe` | `t2` | the user table; `data.subreddit.user_is_subscriber` for following; `RDKMe` reads the same keys without `data.` (for `/api/v1/me`) |
| `RDKMessage`, `RDKCommentReplyMessage` | inbox | see "Inbox" |
| `RDKTrophy` | trophies | `data.name`, `data.description`, `data.icon_70`, `data.icon_40`, `data.award_id`, `data.url` |
| `RDKPoll`, `RDKPollOption` | `poll_data` | `options`, `total_vote_count`, `user_selection`, `voting_end_timestamp`; options `id`, `text`, `vote_count` |
| `RDKVideo` | `reddit_video` | `hls_url`, `fallback_url`, `scrubber_media_url`, `width`, `height`, `duration`, `is_gif` |
| `RDKLinkPreviewMedia`, `RDKLinkPreviewItem` | `preview.images[]` | `source`, `resolutions`, `variants.gif.*`, `variants.mp4.*`; items `url`, `width`, `height` |
| `RDKGalleryItemImage` | `media_metadata` items | `x`, `y`, `u`, `mp4` |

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

**Claim:** Apollo renders bodies from the markdown; the HTML only switches on a plain-text fast path ([`README.md`](README.md) "HTML fields are left out").

**Source:** Swift `MarkdownNode` has `source` and `sourceHTML` properties, set together from `selfText`/`selfTextHTML` (posts) and `body`/`bodyHTML` (comments). When `sourceHTML` is non-nil and the regex `isReallyHTMLRegex` (in `CommentBodyHelper.swift`, pattern `\\|\:\w+\:|<(?!/?(?:div|p|!))`) finds no match in it, the node shows the markdown source as plain text (blank-line runs collapsed). Otherwise, and always when `sourceHTML` is nil, it parses the markdown.

## Comment trees

| Claim | Source |
|---|---|
| `morechildren` carries one stub, unchanged | `-[RDKClient moreComments:forLink:sort:completion:]` builds `link_id` (the link's `fullName`), `children` (the stub's `children` joined with `,`), `id` (the stub's `fullName`, i.e. `data.name`), `sort`, `limit_children` (`false`, sent as `0`) and `api_type=json`, and POSTs them through `postMoreCommentsListingTaskWithPath:parameters:completion:` |
| Apollo never builds, splits or merges stubs | Both callers pass a parsed `RDKMoreComments`: `CommentsViewController`'s "load more" tap (which also records it in `queuedMoreComments`) and its batch fetch (`beginBatchFetching`, `completeBatchFetching:`), which takes the last item of `CommentTree.flatCommentsCache` |
| The batch fetch only requests a stub with `count > 0` | The batch-fetch path checks `-[RDKMoreComments count]` before calling |
| A deep-thread stub opens the parent's thread | The tap path checks `-[RDKMoreComments availableLocally]` and a `parentID` starting with `t1`; it then opens the thread for `parentID` (`substringFromIndex:3`) instead of calling `morechildren`. What sets `availableLocally` (presumably `count == 0` with no children) wasn't traced; legacy's form of that stub is in [`things.md`](things.md) "Deep-thread stubs" |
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
| Swift only uses `messagesInCategory:pagination:markRead:completion:` | `messageInboxWithPagination:markRead:completion:` and `unreadMessagesWithPagination:markRead:completion:` have no Swift callers |

## Subscriptions and timing

| Claim | Source |
|---|---|
| Subscriptions are walked in pages of 100, one after another | the Swift helpers around `subscribedSubredditsInCategory:pagination:completion:` start with `+[RDKPagination paginationWithLimit:]` 100 and request the next page from each completion |
| The refresh timer starts the walk for every account at once | `refreshSubscriptionTimerTickedWithTimer:` loops over `AccountManager`'s accounts and calls `subscribedSubredditsInCategory:pagination:completion:` for each |
| A message check runs alongside the subscription walk | the launch/refresh routine that starts the subscription walk also calls `messagesInCategory:pagination:markRead:completion:` (with no pagination) without waiting for the walk. That the inbox screen and this check overlap is an inference from both using the same call, not traced |

## Not checked

Places where the spec needed an Apollo fact and none was established. Each is marked in the spec; check them in the simulator (or the binary) before relying on them:

- Whether Apollo uses `send_replies` for posts that aren't the viewer's ([`things.md`](things.md) "Post").
- Whether Apollo derives anything from a `fallback_url` of the form `DASH_<n>.mp4` ([`things.md`](things.md) "Media").
- Whether Apollo reads the slug in a permalink, or only the IDs ([`things.md`](things.md) "`ProfilePost`").
- Whether any screen depends on the order of `/subreddits/mine/*` ([`subreddits-mine.md`](endpoints/subreddits-mine.md)).
- Whether any screen shows `link_author` in a user's comment list ([`user-comments.md`](endpoints/user-comments.md)).
- Keys Swift reads straight from raw dictionaries rather than through a model (for example inside `media_metadata` and `gallery_data` items). Short keys are compiled into the code rather than stored as strings, so a string search can't rule them out.
- What Apollo reads from a successful `/api/submit` reply ([`submit.md`](endpoints/submit.md)), and whether it uses `parent`/`link` from an `editusertext` reply ([`editusertext.md`](endpoints/editusertext.md)).
- The legacy shape of `/api/v1/user/<name>/trophies` ([`user-trophies.md`](endpoints/user-trophies.md)) comes from Reddit's API documentation plus `RDKTrophy`'s keys, not from a capture.
