# Rich text

Reddit's GraphQL API carries comment and post bodies as a rich-text JSON document: `content.richtext` in replies (a string holding the JSON), and `content.richText` in the inputs of `CreateComment`, `UpdateComment` and `CreateSubredditPost`. Replies also have `content.markdown`, the server's markdown rendering of the same document. Legacy replies carry `body`/`selftext` (markdown) and `body_html`/`selftext_html`.

Writes take rich text only: even the Reddit iOS app's markdown editor converts to rich text on the device before sending. So a client that starts from markdown, as Apollo does, has to convert markdown to rich text itself.

Sources:
- [`fixtures/markdown-sample`](../fixtures/markdown-sample/) is the reference: a post and a comment with markdown covering every syntax Reddit supports, written through the legacy route and read back through GraphQL. Their `richtext` is the server's own conversion, and the post and the comment came out identical.
- [`fixtures/write-markdown`](../fixtures/write-markdown/) holds two documents built by the iOS app's own converter.

## Document

```json
{"document": [ <block>, <block>, … ]}
```

Every node is an object whose `e` gives its type. Container nodes hold their children in `c`.

## Blocks

| `e` | Markdown | Fields | Children (`c`) |
|---|---|---|---|
| `par` | a paragraph | | inline nodes |
| `h` | `#` … `######` | `l`: level 1–6 | `raw` nodes (no inline formatting) |
| `blockquote` | `>` | | blocks; a nested `>>` is a `blockquote` inside one |
| `list` | `-`, `*`, `+`, or `1.` | `o`: `true` ordered, `false` bulleted | `li` nodes |
| `li` | one item | | blocks, usually a `par`, then a nested `list` for sub-items |
| `code` | a fenced block, or one indented four spaces | | one `raw` node per line, indentation kept, no formatting applied |
| `table` | a pipe table | `h`: header cells, each `{"a": "L" \| "C" \| "R", "c": [inline]}` | rows, each a list of cells `{"c": [inline]}` |
| `hr` | `***` (other forms not sampled) | | none |

`raw` is `{"e": "raw", "t": "<text>"}`: literal text, never formatted.

Lists keep no starting number. A list written as `5.`, `6.` after another ordered list, with only a blank line between them, was merged into the first list.

## Inline nodes

| `e` | Markdown | Fields |
|---|---|---|
| `text` | plain and formatted text | `t`: the text; `f`: format runs, optional |
| `link` | `[text](url)`, or a bare URL | `t`: the visible text; `u`: the URL. A bare URL becomes a link whose `t` is the URL. Relative URLs (`/r/…`) stay relative |
| `spoilertext` | `>!text!<` | `c`: inline nodes (formatting inside works) |
| `r/` | `r/name` | `t`: the subreddit name; `l`: `false` in every sample |
| `u/` | `u/name` | `t`: the username; `l`: `false` in every sample |
| `br` | a line ending in two spaces, or in `\` | none |

## Format runs

A `text` node's `f` is a list of `[flags, start, length]`, each covering `length` characters of `t` from `start`. The markdown markers aren't in `t`: `**bold** text` is `{"t": "bold text", "f": [[1, 0, 4]]}`.

`flags` is a bitmask:

| Flag | Markdown |
|---|---|
| 1 | bold (`**…**`, `__…__`) |
| 2 | italic (`*…*`, `_…_`) |
| 8 | strikethrough (`~~…~~`) |
| 32 | superscript (`^word`, `^(several words)`) |
| 64 | inline code (`` `…` ``) |

Overlapping styles are split into runs with combined flags. For example, `***bold italic***` is one run with flags 3, and `**bold with *nested italic* inside**` becomes three runs: 1, 3, 1. The sample had no runs with other values (4, 16), so their meaning is unknown.

Example, from `markdown-sample`:

```text
Plain paragraph with **bold**, *italic*, ***bold italic***, ~~strikethrough~~, `inline code`, and **bold with *nested italic* inside**.
```

```json
{"e": "par", "c": [{"e": "text",
  "t": "Plain paragraph with bold, italic, bold italic, strikethrough, inline code, and bold with nested italic inside.",
  "f": [[1, 21, 4], [2, 27, 6], [3, 35, 11], [8, 48, 13], [64, 63, 11], [1, 80, 10], [3, 90, 13], [1, 103, 7]]}]}
```

## Text handling

- **Escapes are resolved.** `\*not italic\*` becomes `*not italic*` in `t`, with no format run. The same goes for `\#`, `\>`, `1\.`, `\~~` and `\^`.
- **HTML entities are decoded:** `&amp;` becomes `&`, and `&nbsp;` becomes U+00A0.
- Unicode and emoji pass through unchanged.
- A `snake_case_word` stays plain: underscores inside a word aren't emphasis.
- Inline code containing a backtick (written with double backticks) is one run with flag 64 over the text, backtick included.

## Going the other way

The server's `content.markdown` for a document uses `*` for bullets, `>quote` without a space, and escapes characters that would otherwise be markup. For example, a literal backtick in a `text` node comes back as `` \` ``.

## Not covered yet

- Images, GIFs and other media in bodies (`richtextMedia` in replies), and emoji in flair.
- Whether `f` offsets count UTF-16 code units or code points. The sample's emoji were in text with no format runs.
- What `l` on `r/` and `u/` nodes means. It was `false` for both `r/name` and `u/name`; a `/r/name` form might set it.
- Flags 4 and 16.

### Phase-3 prerequisites for the converter

`comment`, `editusertext` and `submit` decline until the converter exists, and it can't be finished until these are answered, by a `markdown-sample` replay or from a capture (none of them is settled by the fixtures):
1. Whether `f` offsets and lengths count UTF-16 code units or code points (above).
2. What flags 4 and 16 are (above).
3. How a link with formatting inside it (`[**bold** text](url)`) is written: format runs inside the link's `t`, or the link split into several nodes.
4. How a list inside a quote, and a quote inside a list item, nest.
5. How inline formatting inside table cells is written (format runs per cell, or something else).
6. What `l` on `r/` and `u/` nodes means (above).

Until each is answered, a body that needs it declines rather than guessing (decision); the converter can ship earlier for bodies that use only what the sample settles.
## The iOS app's converter

The app's markdown editor produces the same node types for what it supports: paragraphs, emphasis, strikethrough, links, quotes, lists and spoilers. It doesn't support code: inline code and fenced blocks were sent as plain text with the backticks in it, which the server then escapes in `content.markdown`. Use the server's conversion in `markdown-sample` as the reference, not the app's.
