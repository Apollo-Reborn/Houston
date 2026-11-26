# `/message/inbox.json`, `/message/unread.json`

Comment replies, post replies and username mentions. Private messages aren't here: they moved to chat (see [`message-messages.md`](message-messages.md)).

**Partial fit:** the notification feed has the list and read state, but each item needs a second lookup for the comment itself.

**Blocked on a capture; built last.** The lookup is a focused read of the reply (`comments.md` "Single thread"), and a focused read of a reply hasn't been captured, so the lookup's reply shape is unknown. Decision: until that capture exists, Houston declines both endpoints (`code: "unsupported"`) and the inbox stays on `.json`. The rest of this file is the design for when it can be built.

## Request

`GET /message/<where>.json?limit=25&mark=<bool>&raw_json=1` (Apollo's `messagesInCategory:…markRead:` sends `mark`). The background unread check and the inbox screen both use it, close together, so one notification page answers both (README "Store and cache", 30 s).

## Calls

1. `GetInboxNotificationFeedV2` with `pageSize: 20` (copy from `inbox/replay-desktop-web/*-GetInboxNotificationFeedV2.request.json`), `after` on later pages. Reply root `notificationInboxV2.elements`.
2. Keep items whose `context.messageType` is `COMMENT_REPLY`, `POST_REPLY` or `USERNAME_MENTION`; drop the rest (`GAMIFICATION_REMINDER`, announcements). For `unread.json`, keep only items with `readAt == null`.
3. **Comment lookup**, per kept item not in the store: `PostInfoByIdComments` with the post's ID, `focusedCommentContext: {commentId}`, `numParents: 0` and `count: 1` (the focused-read form in [`comments.md`](comments.md)). It returns the comment (author, full body, parent, vote, distinguished) and the post's title and subreddit in one call. `numParents: 0` and `count: 1` haven't been captured; confirm with a replay that they cut the reply down, else use the captured `numParents: 3` and pick the comment by ID.

IDs per item:

| Type | Comment ID | Post ID |
|---|---|---|
| `COMMENT_REPLY` | `comment.id` (also `context.comment.id`) | parsed from `deeplinkUrl`: its context (`CommentInboxNotificationContext`) has only `comment` and `messageType`, no `post` |
| `POST_REPLY` | `comment.id` | `context.post.id` (`PostInboxNotificationContext`) |
| `USERNAME_MENTION` | parsed from `deeplinkUrl`: `/r/<sub>/comments/<post>/<slug>/<comment>/` (`comment` is null; `BasicInboxNotificationContext`) | from the same URL |

`deeplinkUrl`'s **path** is `/r/<sub>/comments/<post>/<slug>/<comment>/` for all three (`inbox/replay-desktop-web/*-GetInboxNotificationFeedV2.response.json`); parsing it gives the subreddit too. Match the path only and ignore the query string: the comment reply's URL ends in `?context=1`. A URL whose path doesn't match: drop the item.

Cost: 1 call for the page plus 1 per new item; items already looked up stay in the store (comments rarely change; 10 minutes). No operation that fetches comments by ID in a batch has been captured; if one turns up, it replaces step 3. Decision: at most 10 new lookups per legacy request; the items past that go to the next page (page sizes are free). A lookup that fails for one item (the comment was deleted, a 403, a null root) drops that item, not the page. For `unread.json`, a notification page whose items are all read gives an empty page, which would end Apollo's list: fetch the next notification page, within the same 10-lookup budget and at most 3 notification calls, before replying with `after: null`.

## Reply

A `Listing` of `t1` items with `was_comment: true`, so Apollo builds its comment-reply message model ([`apollo-notes.md`](../apollo-notes.md) "Inbox") (`inbox/replay-desktop-web/expected/message-inbox.json`). Fields Apollo reads:

| Legacy | Source |
|---|---|
| `kind` | `"t1"` |
| `id` | the comment's ID without `t1_` |
| `created_utc` | the looked-up comment's `createdAt`. The notification's `sentAt` is 1 to 7 s later than legacy's value (`inbox/replay-desktop-web`); use it only if the lookup failed |
| `was_comment` | `true` |
| `new` | `readAt == null` |
| `subject` | `"comment reply"`, `"post reply"`, `"username mention"` by type |
| `type` | `comment_reply`, `post_reply`, `username_mention`. Apollo's model doesn't read it ([`apollo-notes.md`](../apollo-notes.md) "Inbox"), but send it as legacy does |
| `author` | the looked-up comment's `authorInfo.displayName` |
| `dest` | the signed-in user's name |
| `body` | the looked-up comment's `content.markdown` |
| `body_html` | `null` |
| `parent_id` | the looked-up comment's parent (`context.comment.parent.id` for a comment reply; the post for a post reply or a top-level mention) |
| `context` | the comment's permalink + `?context=3` (legacy: `/r/<sub>/comments/<post>/<slug>/<comment>/?context=3`) |
| `link_title` | the looked-up post's `title` (the lookup's `postInfoById.title`); `context.post.title` for a `POST_REPLY` is the same and may be used before the lookup |
| `num_comments` | the looked-up post's `commentCount` (legacy sends it; Apollo's message model doesn't read it, see [`apollo-notes.md`](../apollo-notes.md)) |
| `name` | `t1_` + the comment's ID (legacy sends it; not read by the model, which builds the fullname from `kind` and `id`) |
| `subreddit` | the post's subreddit name (the lookup's `postInfoById.subreddit.name`, or from `deeplinkUrl`) |
| `likes` | the looked-up comment's `voteState` |
| `distinguished` | the looked-up comment's `distinguishedAs`, lowercased |
| `replies` | `""` |
| `first_message`, `first_message_name` | `null` |

Order: the notification feed's order (newest first), as legacy.

`after`: a stored token for the notification cursor (README "Cursors"). The cursor decodes to the last notification's `id` followed by `|` (`inbox/replay-desktop-web`); Houston keeps it as given.

## Marking read

`mark=true` asks legacy to mark the returned items read. The app's equivalent hasn't been captured (opening the inbox sent `UpdateInboxActivitySeenStateV2`, which is "seen", not "read"). Until it is: with `mark=true`, Houston still answers but leaves read state alone, and unread counts may linger in Apollo (check this in the simulator when the endpoint is first run). `/api/read_message` and `/api/read_all_messages` aren't covered.

## Fixtures

| Fixture | Covers |
|---|---|
| `inbox/ios-2026.46.0-2026-11-24` | The app's notification feed: a mention, a comment reply, a post reply and a reminder |
| `inbox/replay-desktop-web` | Web token; `expected/message-inbox.json` and `message-unread.json` (the same three replies, all `new`) |

No fixture holds a comment lookup for an inbox item yet; the edge scenarios' focused reads (`edge-deleted-comment`, `edge-removed-comment`) show the call's shape.
