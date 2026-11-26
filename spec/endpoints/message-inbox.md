# `/message/inbox.json`, `/message/unread.json`

Comment replies, post replies and username mentions. Private messages aren't here: they moved to chat (see [`message-messages.md`](message-messages.md)).

**Partial fit:** the notification feed has the list and read state, but each item needs a second lookup for the comment itself.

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

`deeplinkUrl` is `https://www.reddit.com/r/<sub>/comments/<post>/<slug>/<comment>/` for all three (`inbox/replay-desktop-web/*-GetInboxNotificationFeedV2.response.json`); parsing it gives the subreddit too. A URL that doesn't match this form: drop the item.

Cost: 1 call for the page plus 1 per new item; items already looked up stay in the store (comments rarely change; 10 minutes). No operation that fetches comments by ID in a batch has been captured; if one turns up, it replaces step 3. Because page sizes are free, Houston may cap a page at the items it could look up within a budget (say 10 new lookups) and return the rest on the next page.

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

`after`: a stored token for the notification cursor (README "Cursors").

## Marking read

`mark=true` asks legacy to mark the returned items read. The app's equivalent hasn't been captured (opening the inbox sent `UpdateInboxActivitySeenStateV2`, which is "seen", not "read"). Until it is: with `mark=true`, Houston still answers but leaves read state alone, and unread counts may linger in Apollo (check this in the simulator when the endpoint is first run). `/api/read_message` and `/api/read_all_messages` aren't covered.

## Fixtures

| Fixture | Covers |
|---|---|
| `inbox/ios-2026.46.0-2026-11-24` | The app's notification feed: a mention, a comment reply, a post reply and a reminder |
| `inbox/replay-desktop-web` | Web token; `expected/message-inbox.json` and `message-unread.json` (the same three replies, all `new`) |

No fixture holds a comment lookup for an inbox item yet; the edge scenarios' focused reads (`edge-deleted-comment`, `edge-removed-comment`) show the call's shape.
