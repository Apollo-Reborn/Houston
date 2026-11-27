# `/message/inbox.json`, `/message/unread.json`

Comment replies, post replies and username mentions. Private messages aren't here: they moved to chat (see [`message-messages.md`](message-messages.md)).

**Partial fit:** the notification feed has the list and read state, but each item needs a second lookup for the comment itself.

The lookup is the same focused read the Reddit app makes when a reply notification is opened (`inbox-open-reply/ios-2026.46.0-2026-11-26`), now captured and replayed with the web token (`inbox-open-reply/replay-desktop-web`, `focused-count-ios/replay-desktop-web`).

## Request

`GET /message/<where>.json?limit=25&mark=<bool>&raw_json=1` (Apollo's `messagesInCategory:…markRead:` sends `mark`). The background unread check and the inbox screen both use it, close together, so one notification page answers both (README "Store and cache", 30 s).

## Calls

1. `GetInboxNotificationFeedV2` with `pageSize: 20` (copy from `inbox/replay-desktop-web/*-GetInboxNotificationFeedV2.request.json`), `after` on later pages. Reply root `notificationInboxV2.elements`.
2. Keep items whose `context.messageType` is `COMMENT_REPLY`, `POST_REPLY` or `USERNAME_MENTION`; drop the rest (`GAMIFICATION_REMINDER`, announcements), and drop any type not named here silently (decision: an unknown type never declines the page). For `unread.json`, keep only items with `readAt == null`.
3. **Comment lookup**, per kept item not in the store: iOS `PostInfoByIdComments` (variables copied from `inbox-open-reply/ios-2026.46.0-2026-11-26/05-PostInfoByIdComments.request.json`), with `id` = the post, `focusedCommentContext: {commentId}`, `numParents: 3`, `maxDepth: 10`, `sort: CONFIDENCE`, `callerContext: {referrer: INBOX}`, and **`count: 1`**.
   - The app sends `count: 200`. Decision: `count: 1`, since it returns only what the lookup needs.
   - Observed (`focused-count-ios/replay-desktop-web`, on a depth-9 reply): `count` 1 and 5 gave the same 5 entries (16 KB): 2 ancestors, the focused comment, a stub for its replies and one sibling-branch stub, with none of the rest of the thread. The ancestors don't count against `count`. With `numParents: 3` only 2 ancestors came back (depths −2 and −1; the second one's own parent wasn't returned), so `numParents` isn't the number of ancestors returned. The lookup only needs the focused comment's `parentId`, so it doesn't depend on it.
   - With `count: 200` the same lookup also lists the thread's other top-level comments (`inbox-open-reply/replay-desktop-web/03`).
   - Decision: iOS rather than Android's `PostComments`, because it's the same client as the notification feed. Android's smallest focused form was 17 entries and 38 KB (`focused-count-android`).
   - **Use:** take the focused comment (by ID) and its `parentId`, and `postInfoById.subreddit`; ignore everything else. The lookup's post node has no `title` and no `commentCount`: its keys are only `authorCommunityBadge`, `commentForest`, `id`, `isNsfw`, `subreddit` and `suggestedCommentSort` (`inbox-open-reply/replay-desktop-web/03`, `inbox-open-reply/ios-2026.46.0-2026-11-26/05`, `focused-count-ios/replay-desktop-web/01`), so step 4 fetches the posts. Observed: the parent and the reply match legacy's `context=3` read of the same reply (`inbox-open-reply/replay-desktop-web`: same IDs, authors and parents).
   - **Depths aren't the same convention between calls.** Absolute at `count: 200` (parent 0, reply 1, `inbox-open-reply`), relative to the focused comment at `count: 1` (ancestors −2 and −1, the comment 0, `focused-count-ios`). The lookup doesn't render depths, so it ignores them.
4. **Post fetch**, for `link_title` and `num_comments`: one `FeedPostDetailsByIds` (as in [`api-info.md`](api-info.md) "Calls") with every distinct post of the reply's items that isn't in the post store (README "Store and cache", 30 s). Every item's post ID is known from the notification (the table below), so the batch goes out in the same round as the lookups. Decision. Decision: a batch per page rather than the app's one `PostInfoById` per opened item (`inbox-open-reply/ios-2026.46.0-2026-11-26/06`, `inbox-open-reply/replay-desktop-web/04`, which do hold `title` and `commentCount`). A `POST_REPLY` item's `context.post.title` is the post title already (`PostInboxNotificationContext`), but it has no comment count, so its post goes in the batch too. Decision: if the post fetch fails, the reply goes out with `link_title` from `context.post.title` where there is one, else `""`, and `num_comments` absent: Apollo's message model reads `link_title` but not `num_comments` ([`apollo-notes.md`](../apollo-notes.md) "Inbox"). This is a named partial reply ([`transport.md`](../transport.md) "Replies and failures").

IDs per item:

| Type | Comment ID | Post ID |
|---|---|---|
| `COMMENT_REPLY` | `comment.id` (also `context.comment.id`) | parsed from `deeplinkUrl`: its context (`CommentInboxNotificationContext`) has only `comment` and `messageType`, no `post` |
| `POST_REPLY` | `comment.id` | `context.post.id` (`PostInboxNotificationContext`) |
| `USERNAME_MENTION` | parsed from `deeplinkUrl`: `/r/<sub>/comments/<post>/<slug>/<comment>/` (`comment` is null; `BasicInboxNotificationContext`) | from the same URL |

`deeplinkUrl`'s **path** is `/r/<sub>/comments/<post>/<slug>/<comment>/` for all three (`inbox/replay-desktop-web/*-GetInboxNotificationFeedV2.response.json`); parsing it gives the subreddit too. Match the path only and ignore the query string: the comment reply's URL ends in `?context=1`. A URL whose path doesn't match: drop the item.

Cost: 1 call for the page, plus 1 lookup per new item (about 16 KB each), plus 1 post batch when any post isn't stored, plus the marks for `mark=true` ("Marking read"). Decision: a looked-up comment stays in the store for about **2 minutes**, not longer, so a replier's edit doesn't lag in the inbox list; and a fresh `/comments` thread read that holds the same comment updates the stored entry. No operation that fetches comments by ID in a batch has been captured; if one turns up, it replaces step 3. Decision: at most 10 new lookups per legacy request; the kept items past that go to the next page (page sizes are free), carried in the `after` token (below). For `unread.json`, a notification page whose items are all read gives an empty page, which would end Apollo's list: fetch the next notification page, at most 3 notification calls in all, before replying with `after: null`.

**Rounds.** Decision: the notification calls come first, one per round (each needs the previous cursor), and only while the pages so far hold no kept item; then the lookups and the post batch together in one round; then, for `mark=true`, the marks. That's 3 notification rounds + 1 + 1 = 5; a page emptied by dropped lookups can take it to 7 ("When a lookup fails"), within README's 8-round cap.

**When a lookup fails.** Decision, none of it captured:
- **The comment is gone:** a null `postInfoById`, the focused comment missing from `trees`, or HTTP 403. The item is dropped from the reply, not the page. This is a named partial reply ([`transport.md`](../transport.md) "Replies and failures"): legacy leaves deleted comments out of the inbox too, so a gone comment has nothing to render.
- **HTTP 401:** retried once with a new token, as every step (README "Steps"); a second 401 declines the whole request `failed`.
- **HTTP 429:** declines the whole request `rate-limited` (the tweak pauses the account either way, [`transport.md`](../transport.md)).
- **Anything else** (5xx, timeout, `errors`): declines the whole request `failed`, so `.json` answers. A transient failure doesn't make items vanish from the list.
- **Every lookup got HTTP 403:** declines the whole request `failed`, even though each 403 alone only drops its item. A blocked account would otherwise show an empty inbox.
- **A page emptied by dropped items:** continue as `unread.json` does with an all-read page: fetch the next notification page and look its items up, within the same 3 notification calls and 10 lookups, before replying with an empty page and `after: null`. Apollo ends the list on an empty page. With this, the longest path is 3 × (notification + lookups) + marks = 7 rounds.

## Reply

A `Listing` of `t1` items with `was_comment: true`, so Apollo builds its comment-reply message model ([`apollo-notes.md`](../apollo-notes.md) "Inbox") (`inbox/replay-desktop-web/expected/message-inbox.json`). Fields Apollo reads:

| Legacy | Source |
|---|---|
| `kind` | `"t1"` |
| `id` | the comment's ID without `t1_` |
| `created_utc` | the looked-up comment's `createdAt`. Not the notification's `sentAt`, which is 1 to 7 s later than legacy's value (`inbox/replay-desktop-web`); an item whose lookup failed isn't rendered ("When a lookup fails") |
| `was_comment` | `true` |
| `new` | `readAt == null`. Observed: legacy's `new` is a separate read state. After the reply was marked read with `MarkNotificationAsRead`, legacy `inbox.json` still showed it `new: true` (`inbox-open-reply/replay-desktop-web`). Houston follows GraphQL's state, the one the Reddit app shows, so tests don't compare `new` with legacy's |
| `subject` | `"comment reply"`, `"post reply"`, `"username mention"` by type |
| `type` | `comment_reply`, `post_reply`, `username_mention`. Apollo's model doesn't read it ([`apollo-notes.md`](../apollo-notes.md) "Inbox"), but send it as legacy does |
| `author` | the looked-up comment's `authorInfo.displayName` (an iOS node) |
| `dest` | the request's `username` (README "Interface") |
| `body` | the looked-up comment's `content.markdown` |
| `body_html` | `null` |
| `parent_id` | the looked-up comment's tree entry `parentId`, or the post when it's null (`context.comment.parent.id` gives the same for a comment reply) |
| `context` | the comment's permalink + `?context=3` (legacy: `/r/<sub>/comments/<post>/<slug>/<comment>/?context=3`) |
| `link_title` | the fetched post's `title` (step 4); `context.post.title` for a `POST_REPLY` is the same |
| `num_comments` | the fetched post's `commentCount` (step 4; legacy sends it; Apollo's message model doesn't read it, see [`apollo-notes.md`](../apollo-notes.md)) |
| `name` | `t1_` + the comment's ID (legacy sends it; not read by the model, which builds the fullname from `kind` and `id`) |
| `subreddit` | the post's subreddit name (the lookup's `postInfoById.subreddit.name`, or from `deeplinkUrl`) |
| `likes` | the looked-up comment's `voteState` |
| `distinguished` | the looked-up comment's `distinguishedAs`, lowercased |
| `replies` | `""` |
| `first_message`, `first_message_name` | `null` |

Order: the notification feed's order (newest first), as legacy.

`after`: a stored token (README "Cursors"), or `null` when nothing is carried and the last notification call had `hasNextPage` false. Decision: the token holds
- the GraphQL cursor to continue from: the last notification call's `pageInfo.endCursor`, kept as given (it decodes to the last notification's `id` followed by `|`, `inbox/replay-desktop-web`);
- the kept notification items not yet returned (past the 10-lookup budget), as the feed returned them, in order;
- the endpoint (`inbox` or `unread`), since the two filter differently; a token used with the other endpoint is treated as missing.

The next request returns the carried items first (looked up within its own 10-lookup budget), and calls the feed with the cursor only when none are left. Lifetime: README "Store and cache". A missing token gives an empty page with `after: null`, as every token.

## Marking read

`mark=true` asks legacy to mark the returned items read. The GraphQL equivalent is **`MarkNotificationAsRead`** with `{input: {notificationId}}`, the notification's `id` from the feed. Observed:
- the app sends it when it opens an item (`inbox-open-reply/ios-2026.46.0-2026-11-26/03`);
- it works with the desktop-web token, replying `{markNotificationAsRead: {ok: true, errors: null}}` (`inbox-open-reply/replay-desktop-web/02`).

Decision: with `mark=true`, send one `MarkNotificationAsRead` per unread item the reply returns (at most 20, one notification page), all in one round after the lookups and the post fetch, and render those items with `new` as they were before marking (legacy marks the items it returns, which still show as new in that reply). The marks are fire-and-forget: they're the last round's steps, the reply is built before them (it's kept in `state`, README "Interface"), and whatever comes back, Houston then sends that reply. A failed mark, a 401 or 429 included, is never retried and never declines the reply: the item stays unread in GraphQL and is marked again on the next `mark=true` read. A 429 on a mark still pauses the account, because the tweak pauses on any HTTP 429 it sees on a step, whatever Houston then answers ([`transport.md`](../transport.md) "Replies and failures", Decision). A 401 on a mark isn't retried with a new token. So `mark=true` costs one extra round. Decision: after an `ok: true` mark, set `readAt` (to now) on the stored notification item, so an `unread.json` read within the feed page's 30 s lifetime doesn't show it unread, and evict the account's stored `GetAccount`, so `/api/v1/me`'s `has_mail` is fetched again ([`api-me.md`](api-me.md) "Store"). Not captured: 20 marks in one round; only single marks were sent.

`UpdateInboxActivitySeenStateV2` (`{lastSentAt}`, sent when the app opens the inbox) is "seen", the badge, not "read"; legacy has no equivalent, and Houston doesn't send it. Decision. `/api/read_message` and `/api/read_all_messages` aren't covered.

## Fixtures

| Fixture | Covers |
|---|---|
| `inbox/ios-2026.46.0-2026-11-24` | The app's notification feed: a mention, a comment reply, a post reply and a reminder |
| `inbox/replay-desktop-web` | Web token; `expected/message-inbox.json` and `message-unread.json` (the same three replies, all `new`) |

| `inbox-open-reply/ios-2026.46.0-2026-11-26` | The app opening an unread comment reply: the feed, `UpdateInboxActivitySeenStateV2`, `MarkNotificationAsRead`, the focused lookup (`count: 200`) and the post |
| `inbox-open-reply/replay-desktop-web` | The same with the web token (one `MarkNotificationAsRead`, no seen-state call), with legacy `inbox.json?mark=false` and the reply's `context=3` read |
| `focused-count-ios/replay-desktop-web` | The lookup at `count` 1 and 5 on a depth-9 reply |
