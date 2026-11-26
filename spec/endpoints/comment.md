# `/api/comment`

Posts a comment: a top-level reply to a post, or a reply to a comment. Apollo's form (`write-comment/ios-2026.46.0-2026-11-24/meta.json`): `thing_id` (the parent's fullname), `text` (markdown), `api_type=json`, `raw_json=1`.

## Calls

`CreateComment` with `input: {content: {richText: <document>}, postId: <thing_id>}` when the parent is a post, or `parentId: <thing_id>` when it's a comment (`write-comment/*`, calls 01 and 04). `<document>` is the rich-text document **serialised as a JSON string**, not a nested object: observed in every write fixture (`write-comment/*/01`, `02`; `write-submit/replay-desktop-web/01`). Copy the other variables from `write-comment/replay-desktop-web/01-CreateComment.request.json`.

**`richText` is a rich-text document, not markdown**, and the mutation takes nothing else that has been seen. Houston converts Apollo's `text` with its markdown-to-rich-text converter; the format and the server's own conversions are in [`richtext.md`](../richtext.md) and the `markdown-sample` fixture. Until the converter exists, decline: the `.json` route works for comments.

## Reply

`CreateComment` returns `ok`, `errors`, `fieldErrors` and `commentInfo`, the new comment in full. Legacy's reply is small, and it's all Apollo gets; Apollo reads it as a comment and ignores the HTML ([`apollo-notes.md`](../apollo-notes.md) "Writes") (`write-comment/ios-2026.46.0-2026-11-24/expected/api-comment.json`):

```json
{"json": {"errors": [], "data": {"things": [{"kind": "t1", "data": {"id": "t1_…", "parent": "t3_…", "link": "t3_…", "contentText": "<markdown>", "contentHTML": "…", "content": "…", "replies": ""}}]}}}
```

| Legacy | Source |
|---|---|
| `id` | `commentInfo.id`, **with** the `t1_` prefix (legacy sends the fullname here) |
| `parent` | `commentInfo.parent.id`, or `commentInfo.postInfo.id` when `parent` is null |
| `link` | `commentInfo.postInfo.id` |
| `contentText` | `commentInfo.content.markdown` (the server's rendering of the rich text; legacy echoes the text Apollo sent) |
| `contentHTML`, `content` | `""`: Apollo doesn't read them |
| `replies` | `""` |

On `ok: false` or `fieldErrors`, reply in legacy's error form, `{"json": {"errors": [[<code>, <message>, <field>]]}}`, with the code `"SUBMIT_VALIDATION"` and the GraphQL message. Decision: that code is a placeholder (only `BAD_CAPTCHA` has been captured as a legacy error, `write-submit/ios-2026.46.0-2026-11-24/expected/api-submit.json`), and `errors[].code` from GraphQL, `null` in the one captured failure, isn't used; the exact legacy codes for GraphQL's failures haven't been mapped.

Store: keep the comment as an entity (built per [`things.md`](../things.md) "Comment" from `commentInfo`), so a later `editusertext` of it finds its `parent` and `link`. Decision. No thread is answered from the store (README "Store and cache"), so nothing is inserted into a tree; Apollo shows the new comment from this reply. Whether the next `PostComments` read already holds it hasn't been captured.

## Fixtures

`write-comment/ios-2026.46.0-2026-11-24` (top-level comment, edit, delete, a reply to a comment, delete; with Apollo's `api-comment*.json`, `api-editusertext.json`, `api-del*.json`) and `write-comment/replay-desktop-web`. `write-markdown/ios-2026.46.0-2026-11-24` has the app's own conversion of formatted markdown.
