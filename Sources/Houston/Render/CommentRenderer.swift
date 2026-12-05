// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Renders the entries of a comment forest (`CommentForest`) as legacy JSON:
/// comments (`t1`), kept tombstones, `more` stubs and deep-thread stubs
/// (`spec/things.md` "Comment", "`DeletedComment`", "`more` stub").
///
/// Only the fields Apollo reads are rendered (`spec/README.md` "What Apollo
/// reads"). Rendering a `more` stub stores its key, and every rendered comment
/// is stored as an entity (`spec/README.md` "Store and cache").
struct CommentRenderer {
    struct Failure: Error {
        var reason: String
    }

    /// What every comment of one post shares.
    struct PostContext {
        /// The post's fullname: `link_id`, and `parent_id` at depth 0.
        var fullname: String
        /// The post's `subreddit.name` and `.id`; nil where neither the post
        /// nor the stub's key has one.
        var subreddit: String?
        var subredditID: String?
        /// The post's author, only where the full post is at hand
        /// (`spec/things.md` "Comment", `link_author`).
        var linkAuthor: String?
        /// The post's `created_utc`, which an iOS `DeletedComment` (it has no
        /// `createdAt`) takes; nil where the full post isn't at hand.
        var createdUTC: Double?
    }

    let store: Store
    let account: String
    let now: TimeInterval
    let post: PostContext
    /// The thread's `sortType`, stored with every stub key.
    let sort: String

    // MARK: - Listings

    /// A legacy `Listing` of `children`.
    static func listing(_ children: [Any], dist: Any = NSNull()) -> JSONObject {
        [
            "kind": "Listing",
            "data": [
                "after": NSNull(),
                "before": NSNull(),
                "dist": dist,
                "modhash": "",
                "geo_filter": "",
                "children": children,
            ] as JSONObject,
        ]
    }

    /// The entries as a tree: the things directly under the root (the post,
    /// or in a single-thread read the top ancestor shown), each comment with
    /// its `replies` (`spec/endpoints/comments.md` "Building the tree").
    func nested(_ entries: [CommentForest.Entry]) throws -> [JSONObject] {
        var indexByID: [String: Int] = [:]
        for (index, entry) in entries.enumerated() {
            if let id = entry.id { indexByID[id] = index }
        }
        var children: [Int: [Int]] = [:]
        var roots: [Int] = []
        for (index, entry) in entries.enumerated() {
            if entry.depth == 0 {
                roots.append(index)
            } else if let parent = entry.parentID.flatMap({ indexByID[$0] }) {
                children[parent, default: []].append(index)
            }
            // An entry below the root whose parent isn't in the list has
            // nowhere to go; pruning never leaves one.
        }
        func thing(_ index: Int) throws -> JSONObject {
            let entry = entries[index]
            guard entry.kind == .comment || entry.kind == .tombstone else { return try stub(entry) }
            let replies = try (children[index] ?? []).map(thing)
            return try comment(entry, replies: replies.isEmpty ? "" : CommentRenderer.listing(replies))
        }
        return try roots.map(thing)
    }

    /// The entries as `/api/morechildren`'s flat list: every comment on its
    /// own with `replies: ""`, stubs where they sit in the list
    /// (`spec/endpoints/morechildren.md` "Reply").
    func flat(_ entries: [CommentForest.Entry]) throws -> [JSONObject] {
        try entries.map { entry in
            entry.kind == .comment || entry.kind == .tombstone ? try comment(entry, replies: "") : try stub(entry)
        }
    }

    // MARK: - Stubs

    /// A `more` stub with a new key in the store, or a deep-thread stub.
    private func stub(_ entry: CommentForest.Entry) throws -> JSONObject {
        let parent = entry.parentID ?? post.fullname
        if entry.kind == .deep {
            // Legacy's "continue this thread" stub. Apollo reads only its
            // `count` and `parent_id`; it gets no key, since Apollo never
            // sends it back.
            return ["kind": "more", "data": [
                "count": 0, "name": "t1__", "id": "_", "parent_id": parent, "depth": entry.depth,
                "children": [Any](),
            ] as JSONObject]
        }
        guard let cursor = JSON.string(entry.payload["cursor"]), !cursor.isEmpty else {
            throw Failure(reason: "a MoreComments entry without a cursor")
        }
        // Apollo treats a stub with `count: 0` as "Continue thread…" and never
        // loads it, so a loadable stub without a usable count shows 1.
        var count = JSON.int(entry.payload["count"]) ?? 0
        if count < 1 || JSON.bool(entry.payload["isTooDeepForCount"]) == true { count = 1 }
        let key = CommentStubKey(post: post.fullname, cursor: cursor, sort: sort, parent: parent, depth: entry.depth,
                                 subreddit: post.subreddit, subredditID: post.subredditID)
        let id = key.mint(store: store, account: account, now: now)
        return ["kind": "more", "data": [
            "count": count, "name": "t1_" + id, "id": id, "parent_id": parent, "depth": entry.depth,
            "children": [id],
        ] as JSONObject]
    }

    // MARK: - Comments

    /// Fields Apollo reads that the comment nodes have no source for, with a
    /// normal non-moderator reply's values (`spec/things.md` "Comment").
    private static let defaults: JSONObject = [
        "body_html": NSNull(),
        "downs": 0,
        "gilded": 0,
        "all_awardings": [Any](),
        "removed": false,
        "spam": false,
        "approved": false,
        "ignore_reports": false,
        "approved_by": NSNull(),
        "banned_by": NSNull(),
        "banned_at_utc": NSNull(),
        "mod_note": NSNull(),
        "mod_reason_by": NSNull(),
        "mod_reason_title": NSNull(),
        "user_reports": [Any](),
        "mod_reports": [Any](),
    ]

    /// `{"kind": "t1", "data": {…}}` for a comment or a kept tombstone, stored
    /// as an entity on the way.
    private func comment(_ entry: CommentForest.Entry, replies: Any) throws -> JSONObject {
        guard let fullname = entry.id else { throw Failure(reason: "a comment without an ID reached the renderer") }
        let node = entry.payload
        var comment = CommentRenderer.defaults
        comment["id"] = String(fullname.dropFirst(3))
        comment["name"] = fullname
        comment["parent_id"] = entry.parentID ?? post.fullname
        comment["link_id"] = post.fullname
        comment["subreddit"] = JSON.orNull(post.subreddit)
        comment["subreddit_id"] = JSON.orNull(post.subredditID)
        if let author = post.linkAuthor { comment["link_author"] = author }
        comment["depth"] = entry.depth

        if JSON.string(node["__typename"]) == "DeletedComment" {
            try fillDeleted(&comment, node)
        } else {
            try fillComment(&comment, node, tombstone: entry.kind == .tombstone)
        }

        // The entity: the comment on its own, whatever tree it was read in
        // (so without `depth`, which a single-thread read renumbers).
        var entity = comment
        entity["replies"] = ""
        entity["depth"] = nil
        store.put(.comments, account: account, key: fullname, value: entity, now: now)

        comment["replies"] = replies
        return ["kind": "t1", "data": comment]
    }

    /// A `Comment` node: live, or a removed one that's kept as a placeholder.
    private func fillComment(_ comment: inout JSONObject, _ node: JSONObject, tombstone: Bool) throws {
        comment["created_utc"] = try timestamp(node["createdAt"], field: "createdAt")
        comment["edited"] = try edited(node["editedAt"])

        let score = JSON.number(node["score"]) ?? 0
        comment["score"] = score
        comment["ups"] = score
        comment["score_hidden"] = JSON.bool(node["isScoreHidden"]) ?? false
        comment["likes"] = PostRenderer.likes(node["voteState"])
        comment["saved"] = JSON.bool(node["isSaved"]) ?? false
        comment["stickied"] = JSON.bool(node["isStickied"]) ?? false
        comment["locked"] = JSON.bool(node["isLocked"]) ?? false
        comment["archived"] = JSON.bool(node["isArchived"]) ?? false
        comment["distinguished"] = JSON.orNull(PostRenderer.lowercased(node["distinguishedAs"]))
        // Android's node has no `commentPrivateInfo`: `true` there.
        comment["send_replies"] = JSON.bool(JSON.path(node, "commentPrivateInfo", "isSendRepliesEnabled")) ?? true
        comment["collapsed_reason_code"] = JSON.orNull(CommentRenderer.collapsedReason(node["initiallyCollapsedReason"]))

        if tombstone {
            // Legacy's placeholder for a removed comment that has replies
            // (`spec/README.md` "Deleted and removed content").
            comment["author"] = "[deleted]"
            comment["author_cakeday"] = false
            comment["author_flair_text"] = NSNull()
            comment["author_flair_richtext"] = [Any]()
            comment["body"] = CommentRenderer.placeholderBody(node["removedByCategory"])
            comment["removed_by_category"] = JSON.orNull(PostRenderer.lowercased(node["removedByCategory"]))
            return
        }

        // Author: iOS sends `displayName`, Android `name`. A deleted account
        // is a `DeletedRedditor` (`[deleted]`, `t2_0`) and has no fullname.
        if let author = JSON.object(node["authorInfo"]) {
            let name = JSON.string(author["displayName"]) ?? JSON.string(author["name"])
            comment["author"] = name ?? "[deleted]"
            if name != nil, name != "[deleted]", JSON.string(author["__typename"]) != "DeletedRedditor",
               let authorID = JSON.string(author["id"]), authorID != "t2_0" {
                comment["author_fullname"] = authorID
            }
            comment["author_cakeday"] = JSON.bool(author["isCakeDayNow"]) ?? false
        } else {
            comment["author"] = "[deleted]"
            comment["author_cakeday"] = false
        }
        let flair = JSON.object(node["authorFlair"])
        comment["author_flair_text"] = JSON.orNull(JSON.string(flair?["text"]))
        comment["author_flair_richtext"] = PostRenderer.flairRichtext(flair?["richtext"])

        // `spec/things.md` "Inline media in comments": the uploaded images and
        // GIFs embedded in the text become URLs, and every image and GIF gets
        // a `media_metadata` entry, without which Apollo can't draw a Giphy GIF.
        let richtextMedia = JSON.path(node, "content", "richtextMedia")
        comment["body"] = CommentRenderer.body(JSON.string(JSON.path(node, "content", "markdown")) ?? "",
                                               richtextMedia: richtextMedia)
        let media = CommentRenderer.inlineMedia(richtextMedia)
        if !media.isEmpty { comment["media_metadata"] = media }
    }

    /// A kept `DeletedComment` (`spec/things.md` "`DeletedComment`"): it
    /// carries almost nothing, so everything else takes the table's values.
    private func fillDeleted(_ comment: inout JSONObject, _ node: JSONObject) throws {
        if !JSON.isNull(node["createdAt"]) {
            comment["created_utc"] = try timestamp(node["createdAt"], field: "createdAt")
        } else if let created = post.createdUTC {
            // iOS has no `createdAt` on a `DeletedComment`: the post's.
            comment["created_utc"] = created
        } else {
            throw Failure(reason: "a DeletedComment without createdAt, and no post time to give it")
        }
        comment["author"] = "[deleted]"
        comment["author_cakeday"] = false
        comment["author_flair_text"] = NSNull()
        comment["author_flair_richtext"] = [Any]()
        comment["body"] = CommentRenderer.placeholderBody(node["removedByCategory"])
        comment["score"] = 0
        comment["ups"] = 0
        comment["likes"] = NSNull()
        // iOS names the reason; Android only says whether it's collapsed.
        if let reason = CommentRenderer.collapsedReason(node["initiallyCollapsedReason"]) {
            comment["collapsed_reason_code"] = reason
        } else {
            comment["collapsed_reason_code"] = JSON.bool(node["isInitiallyCollapsed"]) == true ? "DELETED" : NSNull()
        }
        comment["edited"] = false
        comment["distinguished"] = NSNull()
        comment["removed_by_category"] = NSNull()
        for flag in ["score_hidden", "saved", "stickied", "locked", "archived"] { comment[flag] = false }
        comment["send_replies"] = true
    }

    // MARK: - Fields

    /// `"[deleted]"` for `DELETED` (or no category), `"[removed]"` otherwise.
    static func placeholderBody(_ category: Any?) -> String {
        guard let category = JSON.string(category), category != "DELETED" else { return "[deleted]" }
        return "[removed]"
    }

    /// `initiallyCollapsedReason` as legacy's `collapsed_reason_code`, which
    /// reports a moderator removal as `DELETED`.
    static func collapsedReason(_ value: Any?) -> String? {
        guard let reason = JSON.string(value) else { return nil }
        return reason == "MOD_REMOVED" ? "DELETED" : reason
    }

    /// Whether a `richtextMedia` entry is a GIF (`true`) or a still image
    /// (`false`), the two kinds Houston renders (`spec/things.md` "Inline
    /// media in comments"); nil for any other asset type. Android's
    /// `PostComments` reports every GIF as an `ImageAsset`, which only its
    /// `mimetype` (compared case-insensitively) tells from a still image.
    private static func isGIF(_ asset: JSONObject) -> Bool? {
        switch JSON.string(asset["__typename"]) {
        case "AnimatedImageAsset": return true
        case "ImageAsset": return JSON.string(asset["mimetype"])?.lowercased() == "image/gif"
        default: return nil
        }
    }

    /// `body`: `markdown` with every embed of an uploaded image or GIF
    /// replaced by that entry's `url`, as legacy does (`spec/things.md`
    /// "Inline media in comments"). An embed is `![`, any text without `]`
    /// or a line break, `](`, the ID and `)`. Everything else stays as it is:
    /// Giphy embeds (legacy keeps them, and Apollo draws them from
    /// `media_metadata`), embeds whose ID isn't a rendered entry's or whose
    /// entry has no `url`, and embeds with anything more between the
    /// parentheses.
    static func body(_ markdown: String, richtextMedia: Any?) -> String {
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

    /// `media_metadata` from `content.richtextMedia`: one entry per still
    /// image and per GIF, keyed by its `id` (`spec/things.md` "Inline media
    /// in comments"). Comments have their own table, not the posts' ("Inline
    /// media in self text"): a GIF is an `AnimatedImage` whichever asset type
    /// reports it, and has `s.mp4` only when the entry has an `mp4Url`, which
    /// Android's `ImageAsset` doesn't. Any other asset type is left out.
    static func inlineMedia(_ value: Any?) -> JSONObject {
        var metadata: JSONObject = [:]
        for asset in (JSON.array(value) ?? []).compactMap(JSON.object) {
            guard let mediaID = JSON.string(asset["id"]), let gif = isGIF(asset) else { continue }
            var source: JSONObject = [
                "x": JSON.orNull(JSON.number(asset["width"])),
                "y": JSON.orNull(JSON.number(asset["height"])),
            ]
            if gif {
                source["gif"] = JSON.orNull(JSON.string(asset["url"]))
                // Without an `mp4Url` there's no `s.mp4` at all, not a null
                // one: Apollo takes a Giphy GIF's URL from `s.mp4`, else from
                // `s.gif` (`spec/apollo-notes.md` "Inline media in comments").
                if let mp4 = JSON.string(asset["mp4Url"]) { source["mp4"] = mp4 }
            } else {
                source["u"] = JSON.orNull(JSON.string(asset["url"]))
            }
            metadata[mediaID] = [
                "status": JSON.orNull(PostRenderer.lowercased(asset["status"])),
                "e": gif ? "AnimatedImage" : "Image",
                "m": JSON.orNull(JSON.string(asset["mimetype"])),
                "s": source,
                "p": PostRenderer.sizedRenditions(asset),
                "id": mediaID,
            ] as JSONObject
        }
        return metadata
    }

    private func timestamp(_ value: Any?, field: String) throws -> Double {
        guard let text = JSON.string(value), let seconds = Timestamp.legacySeconds(text) else {
            throw Failure(reason: "a comment's \(field) isn't a timestamp")
        }
        return seconds
    }

    /// `false`, or the epoch seconds of `editedAt`.
    private func edited(_ value: Any?) throws -> Any {
        if JSON.isNull(value) { return false }
        return try timestamp(value, field: "editedAt")
    }
}
