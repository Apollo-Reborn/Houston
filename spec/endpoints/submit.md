# `/api/submit`

Submits a post. Moving it to GraphQL fixes a real failure: on the alt, Apollo's cookie `/api/submit` returned `BAD_CAPTCHA` (`write-submit/ios-2026.46.0-2026-11-24/expected/api-submit.json`), while `CreateSubredditPost` with the web token went through. Reddit asks some accounts for a captcha (likely by age, karma or standing), probably many newer API-Key-Free accounts, so the plan moves submit ahead of the other writes in phase 6.

Legacy form parameters (Reddit's documented API): `sr`, `kind` (`self`, `link`, `image`, …), `title`, `text` or `url`, `nsfw`, `spoiler`, `sendreplies`, `flair_id`, `flair_text`, `api_type=json`.

## Calls

`CreateSubredditPost` with `input`:

| Input | From |
|---|---|
| `subredditName` | `sr` |
| `title` | `title` |
| `content.richText` | `text`, converted from markdown ([`richtext.md`](../richtext.md)) |
| `discussionType` | `COMMENT` |
| `isNsfw`, `isSpoiler`, `isSendReplies` | `nsfw`, `spoiler`, `sendreplies` |
| `isCommercialCommunication` | `false` |
| `correlationId` | a new UUID |

Only text posts (`kind=self`) have been captured (`write-submit/*`, `write-markdown/*`). Link, image, video, gallery and poll posts, and post flair, need their inputs captured: decline them until then. Decline text posts too until the markdown converter exists.

## Reply

`CreateSubredditPost` returns `ok`, `errors`, `fieldErrors` and `post` in full. Legacy's success reply wasn't captured (the alt's submit failed). Reddit's documented form is `{"json": {"errors": [], "data": {"url": "<permalink URL>", "id": "<id without t3_>", "name": "t3_…"}}}`; build it from `post.url`, `post.id`. Confirm what Apollo reads from it with a capture on an account that can submit, before phase 6 ships it.

On `ok: false` or `fieldErrors`, reply `{"json": {"errors": [[<code>, <message>, <field>]]}}` with the GraphQL message (as in [`comment.md`](comment.md)).

Store: add the post (rendered from `post` per [`things.md`](../things.md) "Post").

## Fixtures

`write-submit/ios-2026.46.0-2026-11-24` (the app's submit and delete, plus Apollo's `BAD_CAPTCHA` reply) and `write-submit/replay-desktop-web` (the web token's submit, `ok: true`).
