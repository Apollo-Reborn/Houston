// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Media embedded in a comment's or a post's text (`content.richtextMedia`),
/// as both renderers read it: which entries are GIFs and still images, and
/// the text with their embeds (and videos') replaced by URLs (`spec/things.md` "Inline
/// media in comments" and "Inline media in self text").
enum InlineMedia {
    /// Whether a `richtextMedia` entry is a GIF (`true`) or a still image
    /// (`false`), the two kinds Houston renders (`spec/things.md` "Inline
    /// media in comments"); nil for any other asset type. Android's
    /// `PostComments` reports every GIF as an `ImageAsset`, which only its
    /// `mimetype` (compared case-insensitively) tells from a still image.
    static func isGIF(_ asset: JSONObject) -> Bool? {
        switch JSON.string(asset["__typename"]) {
        case "AnimatedImageAsset": return true
        case "ImageAsset": return JSON.string(asset["mimetype"])?.lowercased() == "image/gif"
        default: return nil
        }
    }

    /// `markdown` with every embed of an uploaded image, GIF or video
    /// replaced as legacy does in a comment's `body` (`spec/things.md`
    /// "Inline media in comments"); a post's `selftext` follows the same rule
    /// ("Inline media in self text"). An embed is `![`, any text without `]`
    /// or a line break, `](`, the ID, optionally a space and a caption in
    /// double quotes (without `"`, `[`, `]` or a line break), and `)`. An
    /// image or GIF becomes its `url`, a `VideoAsset` the
    /// `reddit.com/link/<thingID>/video/<id>/player` URL; with a caption, the
    /// URL becomes `[<caption>](<URL>)`. An empty caption counts as none,
    /// since a link with no text would show nothing to tap. Everything else stays as it is:
    /// Giphy embeds (legacy keeps them, and Apollo draws them in a comment
    /// from `media_metadata`), embeds whose ID isn't a matched entry's or
    /// whose image or GIF has no `url`, and embeds with anything else between
    /// the parentheses.
    ///
    /// `thingID` is the comment's ID without `t1_`, or in self text the
    /// post's without `t3_`.
    static func replacingEmbeds(in markdown: String, richtextMedia: Any?, thingID: String) -> String {
        // The ID that follows `](` in an embed to replace, with the URL to write.
        var replacements: [(id: [Character], url: String)] = []
        for asset in (JSON.array(richtextMedia) ?? []).compactMap(JSON.object) {
            guard let mediaID = JSON.string(asset["id"]), !mediaID.hasPrefix("giphy|") else { continue }
            let url: String?
            if isGIF(asset) != nil {
                url = JSON.string(asset["url"])
            } else if JSON.string(asset["__typename"]) == "VideoAsset" {
                url = "https://reddit.com/link/\(thingID)/video/\(mediaID)/player"
            } else {
                url = nil
            }
            if let url = url { replacements.append((Array(mediaID), url)) }
        }
        guard !replacements.isEmpty else { return markdown }

        let text = Array(markdown)
        var result = ""
        var index = 0
        // The first `]` or line break at or after the last `![` looked at.
        // It only moves forward, so text full of `![` is still read once.
        var stop = 0
        scan: while index < text.count {
            if text[index] == "!", index + 1 < text.count, text[index + 1] == "[" {
                if stop < index + 2 {
                    stop = index + 2
                    while stop < text.count, text[stop] != "]", !text[stop].isNewline { stop += 1 }
                }
                if stop + 1 < text.count, text[stop] == "]", text[stop + 1] == "(" {
                    let start = stop + 2
                    for replacement in replacements where text[start...].starts(with: replacement.id) {
                        guard let (caption, end) = embedEnd(text, after: start + replacement.id.count) else { continue }
                        if let caption = caption, !caption.isEmpty {
                            result += "[\(caption)](\(replacement.url))"
                        } else {
                            result += replacement.url
                        }
                        index = end
                        continue scan
                    }
                }
            }
            result.append(text[index])
            index += 1
        }
        return result
    }

    /// What may follow an embed's ID, read from `position`: `)`, or a space,
    /// a caption in double quotes and `)`. Returns the caption (nil without
    /// one) and the index just past the `)`, or nil when anything else
    /// follows. A caption has no `"`, `[`, `]` or line break, so the scan
    /// stops at the next embed's `[`.
    private static func embedEnd(_ text: [Character], after position: Int) -> (caption: String?, end: Int)? {
        guard position < text.count else { return nil }
        if text[position] == ")" { return (nil, position + 1) }
        guard text[position] == " ", position + 1 < text.count, text[position + 1] == "\"" else { return nil }
        var close = position + 2
        while close < text.count, !"\"[]".contains(text[close]), !text[close].isNewline { close += 1 }
        guard close + 1 < text.count, text[close] == "\"", text[close + 1] == ")" else { return nil }
        return (String(text[(position + 2)..<close]), close + 2)
    }
}
