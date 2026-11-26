# `/api/editusertext`

Edits a comment (or a self post's text). Apollo's form (`write-comment/ios-2026.46.0-2026-11-24/meta.json`): `thing_id`, `text` (markdown), `api_type=json`, `raw_json=1`.

## Calls

For a comment: `UpdateComment` with `input: {commentId: <thing_id>, content: {richText: <document>}}` (`write-comment/*`, call 02), with `<document>` serialised as a JSON string, as for [`comment.md`](comment.md). The markdown conversion is the same as for [`comment.md`](comment.md); decline until the converter exists.

Editing a post's text (`thing_id` starting `t3_`) needs the post edit mutation, which hasn't been captured: decline.

## Reply

`UpdateComment` returns `ok`, `errors`, `fieldErrors` and the new `content`. Render legacy's small reply (`write-comment/ios-2026.46.0-2026-11-24/expected/api-editusertext.json`) as for [`comment.md`](comment.md): `id` = `thing_id`, `contentText` = `content.markdown`. `parent` and `link` aren't in `UpdateComment`'s reply: take them from the stored comment. Decision: when the comment isn't stored, leave `parent` and `link` out and fetch nothing: the form has only `thing_id` and the reply has no post, so Houston has no value to send (Apollo already holds the comment it edited; whether it uses these two fields after an edit hasn't been checked).

Store: replace the comment's body and set `editedAt` to now.

## Fixtures

`write-comment/*`, call 02, with Apollo's `expected/api-editusertext.json`.
