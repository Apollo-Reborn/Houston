# `/api/submit`

Submits a post. Moving it to GraphQL fixes a real failure: on the alt, Apollo's cookie `/api/submit` returned `BAD_CAPTCHA` (`write-submit/ios-2026.46.0-2026-11-24/expected/api-submit.json`), while `CreateSubredditPost` with the web token went through. Reddit asks some accounts for a captcha (likely by age, karma or standing), probably many newer API-Key-Free accounts, so submit is worth building before the other writes.

Apollo's form for a text post (`write-submit/ios-2026.46.0-2026-11-24/meta.json`): `sr`, `kind=self`, `title`, `text`, `sendreplies=true`, `api_type=json`, `raw_json=1`, with `validate_on_submit=True` in the URL query. Booleans are the strings `"true"`/`"false"`, and `nsfw` and `spoiler` were left out when off: parse a missing boolean as false, except `sendreplies`, which defaults to true. Other fields (`url`, `flair_id`, `flair_text`) come from Reddit's API documentation, not a capture.

## Calls

`CreateSubredditPost` with `input`:

| Input | From |
|---|---|
| `subredditName` | `sr` |
| `title` | `title` |
| `content.richText` | `text`, converted from markdown ([`richtext.md`](../richtext.md)), serialised as a JSON string (observed, `write-submit/replay-desktop-web/01`) |
| `discussionType` | `COMMENT` |
| `isNsfw`, `isSpoiler`, `isSendReplies` | `nsfw`, `spoiler`, `sendreplies` |
| `isCommercialCommunication` | `false` |
| `correlationId` | a new UUID |

Decision: link, image, video, gallery and poll posts aren't built until their inputs are captured. Only text posts (`kind=self`) have been captured (`write-submit/*`, `write-markdown/*`). Link, image, video, gallery and poll posts, and post flair, need their inputs captured: decline them until then. Decline text posts too until the markdown converter exists.

## Reply

`CreateSubredditPost` returns `ok`, `errors`, `fieldErrors` and `post` in full. Legacy's success reply wasn't captured (the alt's submit failed). Sources: Reddit's API documentation, not a capture. The documented form is `{"json": {"errors": [], "data": {"url": "<permalink URL>", "id": "<id without t3_>", "name": "t3_…"}}}`; build it from `post.url`, `post.id`. Confirm what Apollo reads from it with a capture on an account that can submit, before the GraphQL route is turned on for submit.

On `ok: false` or `fieldErrors`, reply `{"json": {"errors": [[<code>, <message>, <field>]]}}` with the GraphQL message (as in [`comment.md`](comment.md)).

Store: add the post (rendered from `post` per [`things.md`](../things.md) "Post").

## Fixtures

`write-submit/ios-2026.46.0-2026-11-24` (the app's submit and delete, plus Apollo's `BAD_CAPTCHA` reply) and `write-submit/replay-desktop-web` (the web token's submit, `ok: true`).
