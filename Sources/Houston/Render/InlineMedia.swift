// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Media embedded in a comment's or a post's text (`content.richtextMedia`),
/// as both renderers read it: which entries are GIFs and still images, and
/// the text with their embeds replaced by URLs (`spec/things.md` "Inline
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

    /// `markdown` with every embed of an uploaded image or GIF replaced by
    /// that entry's `url`, as legacy does in a comment's `body`
    /// (`spec/things.md` "Inline media in comments"); a post's `selftext`
    /// follows the same rule ("Inline media in self text"). An embed is `![`,
    /// any text without `]` or a line break, `](`, the ID and `)`. Everything
    /// else stays as it is: Giphy embeds (legacy keeps them, and Apollo draws
    /// them in a comment from `media_metadata`), embeds whose ID isn't a
    /// rendered entry's or whose entry has no `url`, and embeds with anything
    /// more between the parentheses.
    static func replacingEmbeds(in markdown: String, richtextMedia: Any?) -> String {
        // What follows `](` in an embed to replace, with the URL to write.
        var replacements: [(rest: [Character], url: String)] = []
        for asset in (JSON.array(richtextMedia) ?? []).compactMap(JSON.object) {
            guard let mediaID = JSON.string(asset["id"]), !mediaID.hasPrefix("giphy|"), isGIF(asset) != nil,
                  let url = JSON.string(asset["url"]) else { continue }
            replacements.append((Array(mediaID + ")"), url))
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
                    let rest = text[(stop + 2)...]
                    for replacement in replacements where rest.starts(with: replacement.rest) {
                        result += replacement.url
                        index = stop + 2 + replacement.rest.count
                        continue scan
                    }
                }
            }
            result.append(text[index])
            index += 1
        }
        return result
    }
}
