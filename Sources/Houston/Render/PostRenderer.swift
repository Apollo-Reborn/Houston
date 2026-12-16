// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Renders a GraphQL post node as a legacy `t3` (`spec/things.md` "Post").
///
/// Handles `SubredditPost`, `ProfilePost` and `DeletedSubredditPost`; any
/// other `__typename` is a `Failure` (the API changed). Only the fields Apollo
/// reads are rendered (`spec/README.md` "What Apollo reads").
struct PostRenderer {
    struct Failure: Error {
        var reason: String
    }

    /// For a deleted post's `subreddit_type`, read from a stored subreddit.
    let store: Store
    let account: String
    let now: TimeInterval

    /// `{"kind": "t3", "data": {…}}`.
    func thing(_ node: JSONObject) throws -> JSONObject {
        ["kind": "t3", "data": try data(node, crosspostDepth: 0)]
    }

    /// The legacy `data` object.
    func data(_ node: JSONObject, crosspostDepth: Int) throws -> JSONObject {
        switch JSON.string(node["__typename"]) {
        case "SubredditPost":
            return try livePost(node, profile: false, crosspostDepth: crosspostDepth)
        case "ProfilePost":
            return try livePost(node, profile: true, crosspostDepth: crosspostDepth)
        case "DeletedSubredditPost":
            return try deletedPost(node)
        case let other:
            throw Failure(reason: "a post node of type \(other ?? "nil")")
        }
    }

    // MARK: - Live posts

    private func livePost(_ node: JSONObject, profile isProfile: Bool, crosspostDepth: Int) throws -> JSONObject {
        let fullname = try id(node)
        let shortID = String(fullname.dropFirst(3))
        var post = PostRenderer.moderationDefaults
        post["id"] = shortID
        post["name"] = fullname
        post["created_utc"] = try timestamp(node["createdAt"], field: "createdAt")
        post["created"] = post["created_utc"]
        post["title"] = JSON.string(node["title"]) ?? ""
        post["domain"] = JSON.orNull(JSON.string(node["domain"]))

        let isSelf = JSON.bool(node["isSelfPost"]) ?? false
        let isNsfw = JSON.bool(node["isNsfw"]) ?? false
        let isSpoiler = JSON.bool(node["isSpoiler"]) ?? false
        post["is_self"] = isSelf
        post["over_18"] = isNsfw
        post["spoiler"] = isSpoiler

        // Author.
        if let author = JSON.object(node["authorInfo"]) {
            let name = JSON.string(author["displayName"]) ?? JSON.string(author["name"])
            post["author"] = name ?? "[deleted]"
            if name != nil, let authorID = JSON.string(author["id"]) { post["author_fullname"] = authorID }
            post["author_cakeday"] = JSON.bool(author["isCakeDayNow"]) ?? false
        } else {
            post["author"] = "[deleted]"
            post["author_cakeday"] = false
        }
        let authorFlair = JSON.object(node["authorFlair"])
        post["author_flair_text"] = JSON.orNull(JSON.string(authorFlair?["text"]))
        post["author_flair_richtext"] = PostRenderer.flairRichtext(authorFlair?["richtext"])
        if let flair = authorFlair {
            post["author_flair_background_color"] = PostRenderer.flairBackground(flair)
            post["author_flair_text_color"] = JSON.orNull(PostRenderer.flairTextColor(flair))
            post["author_flair_type"] = JSON.string(flair["type"]) ?? "text"
            post["author_flair_template_id"] = JSON.orNull(JSON.string(JSON.path(flair, "template", "id")))
        } else {
            post["author_flair_background_color"] = NSNull()
            post["author_flair_text_color"] = NSNull()
            post["author_flair_type"] = "text"
            post["author_flair_template_id"] = NSNull()
        }

        // Where it was posted.
        var permalink = JSON.string(node["permalink"])
        var url = JSON.string(node["url"])
        if isProfile {
            guard let profile = JSON.object(node["profile"]) else {
                throw Failure(reason: "a ProfilePost without a profile")
            }
            post["subreddit"] = JSON.orNull(JSON.string(profile["name"]))
            post["subreddit_id"] = JSON.orNull(JSON.string(profile["id"]))
            post["subreddit_type"] = "user"
            post["can_mod_post"] = !JSON.isNull(profile["modPermissions"])
            if let rewritten = permalink.flatMap(PostRenderer.profilePermalink) {
                permalink = rewritten
                if isSelf { url = "https://www.reddit.com" + rewritten }
            }
        } else {
            let subreddit = JSON.object(node["subreddit"])
            post["subreddit"] = JSON.orNull(JSON.string(subreddit?["name"]))
            post["subreddit_id"] = JSON.orNull(JSON.string(subreddit?["id"]))
            post["subreddit_type"] = JSON.orNull(PostRenderer.lowercased(subreddit?["type"]))
            post["can_mod_post"] = subreddit.map { !JSON.isNull($0["modPermissions"]) } ?? false
        }
        post["permalink"] = JSON.orNull(permalink)
        post["subreddit_name_prefixed"] = JSON.orNull(PostRenderer.prefixed(post["subreddit"]))

        // A gallery whose first item links out opens that link.
        let galleryItems = JSON.array(JSON.path(node, "gallery", "items"))?.compactMap(JSON.object) ?? []
        if let outbound = galleryItems.first.flatMap({ JSON.string($0["outboundUrl"]) }) {
            url = outbound
        }
        post["url"] = JSON.orNull(url)

        // Score and state.
        let score = JSON.number(node["score"]) ?? 0
        post["score"] = score
        post["ups"] = score
        post["downs"] = 0
        post["likes"] = PostRenderer.likes(node["voteState"])
        post["upvote_ratio"] = JSON.double(node["upvoteRatio"]) ?? 1.0
        post["num_comments"] = JSON.number(node["commentCount"]) ?? 0
        post["locked"] = JSON.bool(node["isLocked"]) ?? false
        post["stickied"] = JSON.bool(node["isStickied"]) ?? false
        post["archived"] = JSON.bool(node["isArchived"]) ?? false
        post["hidden"] = JSON.bool(node["isHidden"]) ?? false
        post["saved"] = JSON.bool(node["isSaved"]) ?? false
        post["is_original_content"] = JSON.bool(node["isOriginalContent"]) ?? false
        post["is_crosspostable"] = JSON.bool(node["isCrosspostable"]) ?? false
        post["contest_mode"] = JSON.bool(node["isContestMode"]) ?? false
        post["distinguished"] = JSON.orNull(PostRenderer.lowercased(node["distinguishedAs"]))
        post["edited"] = try edited(node["editedAt"])
        post["removed_by_category"] = JSON.orNull(PostRenderer.lowercased(node["removedByCategory"]))
        post["suggested_sort"] = JSON.orNull(PostRenderer.commentSort(node["suggestedCommentSort"]))
        post["send_replies"] = JSON.bool(JSON.path(node, "authorOnlyInfo", "isReceivingPostReplies")) ?? true

        // Post flair.
        let flair = JSON.object(node["flair"])
        post["link_flair_text"] = JSON.orNull(JSON.string(flair?["text"]))
        post["link_flair_richtext"] = PostRenderer.flairRichtext(flair?["richtext"])
        if let flair = flair {
            post["link_flair_background_color"] = PostRenderer.flairBackground(flair)
            post["link_flair_text_color"] = JSON.orNull(PostRenderer.flairTextColor(flair))
            post["link_flair_type"] = JSON.string(flair["type"]) ?? "text"
            // Left out without a template ID, as legacy does.
            if let templateID = JSON.string(JSON.path(flair, "template", "id")) {
                post["link_flair_template_id"] = templateID
            }
        } else {
            post["link_flair_background_color"] = ""
            post["link_flair_text_color"] = "dark"
            post["link_flair_type"] = "text"
        }

        // Text.
        let selftext = PostRenderer.selftext(node, shortID: shortID)
        post["selftext"] = selftext
        post["selftext_html"] = PostRenderer.selftextHTML(for: selftext)

        // Media.
        post["thumbnail"] = PostRenderer.thumbnail(node, deleted: false)
        let dimensions = JSON.object(JSON.path(node, "thumbnail", "dimensions"))
        post["thumbnail_width"] = JSON.orNull(JSON.number(dimensions?["width"]))
        post["thumbnail_height"] = JSON.orNull(JSON.number(dimensions?["height"]))
        let ownMedia = JSON.object(node["media"])
        post["is_video"] = JSON.object(ownMedia?["streaming"]) != nil
        // Legacy sends `is_gallery` only on galleries.
        if !JSON.isNull(node["gallery"]) { post["is_gallery"] = true }
        let crosspostParent = JSON.string(JSON.path(node, "crosspostRoot", "type")) == "POST"
            ? JSON.object(JSON.path(node, "crosspostRoot", "post")) : nil
        if PostRenderer.isEmptyMedia(ownMedia), let parent = crosspostParent {
            // A crosspost with no media of its own shows its parent's still as
            // a link: legacy gives `post_hint: "link"` and `media: null` even
            // when the parent is a Reddit-hosted video
            // (`api-info-batch-size/replay-desktop-web`, `t3_000002w`). With no
            // parent still (a text post), `preview` and `post_hint` are left out.
            if let preview = PostRenderer.preview(JSON.object(parent["media"])) {
                post["preview"] = preview
                post["post_hint"] = "link"
            }
            post["media"] = NSNull()
        } else {
            if let hint = PostRenderer.postHint(ownMedia, isSelf: isSelf) { post["post_hint"] = hint }
            if let preview = PostRenderer.preview(ownMedia) { post["preview"] = preview }
            post["media"] = JSON.orNull(PostRenderer.redditVideo(ownMedia).map { ["reddit_video": $0] })
        }

        var mediaMetadata = PostRenderer.inlineMediaMetadata(JSON.path(node, "content", "richtextMedia"))
        if !galleryItems.isEmpty {
            post["gallery_data"] = ["items": galleryItems.map(PostRenderer.galleryItem)]
            for item in galleryItems {
                if let media = JSON.object(item["media"]), let mediaID = JSON.string(media["id"]) {
                    mediaMetadata[mediaID] = PostRenderer.galleryMetadata(media)
                }
            }
        }
        if !mediaMetadata.isEmpty { post["media_metadata"] = mediaMetadata }

        if let poll = JSON.object(node["poll"]) { post["poll_data"] = try pollData(poll) }

        // A crosspost carries its parent, rendered the same way (one level).
        if let parent = crosspostParent, crosspostDepth == 0 {
            let rendered = try data(parent, crosspostDepth: 1)
            post["crosspost_parent_list"] = [rendered]
            post["crosspost_parent"] = JSON.orNull(JSON.string(rendered["name"]))
        }
        PostRenderer.addModeratorFlags(&post)
        return post
    }

    // MARK: - Deleted posts

    /// `spec/things.md` "`DeletedSubredditPost`": the node has only a few
    /// fields, and everything else takes legacy's values for a deleted post.
    private func deletedPost(_ node: JSONObject) throws -> JSONObject {
        let fullname = try id(node)
        var post = PostRenderer.moderationDefaults
        post["id"] = String(fullname.dropFirst(3))
        post["name"] = fullname
        post["created_utc"] = try timestamp(node["createdAt"], field: "createdAt")
        post["created"] = post["created_utc"]
        post["edited"] = try edited(node["editedAt"])
        post["title"] = JSON.string(node["title"]) ?? ""
        post["num_comments"] = JSON.number(node["commentCount"]) ?? 0
        post["is_self"] = JSON.bool(node["isSelfPost"]) ?? false
        post["suggested_sort"] = JSON.orNull(PostRenderer.commentSort(node["suggestedCommentSort"]))

        post["author"] = "[deleted]"
        post["author_cakeday"] = false
        post["selftext"] = "[deleted]"
        post["selftext_html"] = PostRenderer.selftextHTML(for: "[deleted]")
        post["domain"] = ""
        post["url"] = ""
        let permalink = JSON.string(node["permalink"])
            ?? JSON.string(node["url"]).flatMap { URLComponents(string: $0)?.path }
        post["permalink"] = JSON.orNull(permalink)

        let subreddit = JSON.object(node["subreddit"])
        let subredditName = JSON.string(subreddit?["name"])
        post["subreddit"] = JSON.orNull(subredditName)
        post["subreddit_id"] = JSON.orNull(JSON.string(subreddit?["id"]))
        post["subreddit_type"] = subredditName.flatMap(storedSubredditType) ?? "public"
        post["can_mod_post"] = subreddit.map { !JSON.isNull($0["modPermissions"]) } ?? false
        post["subreddit_name_prefixed"] = JSON.orNull(PostRenderer.prefixed(post["subreddit"]))

        post["removed_by_category"] = NSNull()
        post["distinguished"] = NSNull()
        post["link_flair_text"] = NSNull()
        post["link_flair_richtext"] = [Any]()
        post["author_flair_text"] = NSNull()
        post["author_flair_richtext"] = [Any]()
        // Legacy's values on a deleted post (`spec/things.md`
        // "`DeletedSubredditPost`"): no `link_flair_template_id` or
        // `author_flair_type`.
        post["link_flair_background_color"] = ""
        post["link_flair_text_color"] = "dark"
        post["link_flair_type"] = "text"
        post["author_flair_background_color"] = ""
        post["author_flair_text_color"] = "dark"
        post["author_flair_template_id"] = NSNull()
        for flag in ["over_18", "spoiler", "locked", "stickied", "archived", "saved", "hidden",
                     "is_original_content", "is_crosspostable", "contest_mode"] {
            post[flag] = false
        }
        post["send_replies"] = true
        post["score"] = 0
        post["ups"] = 0
        post["downs"] = 0
        post["likes"] = NSNull()
        post["upvote_ratio"] = 1.0
        post["thumbnail"] = "default"
        post["thumbnail_width"] = NSNull()
        post["thumbnail_height"] = NSNull()
        post["is_video"] = false
        post["media"] = NSNull()
        PostRenderer.addModeratorFlags(&post)
        return post
    }

    /// The `type` of a stored `SubredditsForNames` entry, lowercased. Never a
    /// call just for this.
    private func storedSubredditType(_ name: String) -> String? {
        let node = store.fresh(.subreddits, account: account, key: name.lowercased(), now: now)
        return PostRenderer.lowercased(JSON.path(node, "type"))
    }

    // MARK: - Fields shared by both

    /// Fields Apollo reads that GraphQL has no source for, with a normal
    /// non-moderator reply's values (`spec/things.md` "Post", last rows).
    private static let moderationDefaults: JSONObject = [
        "visited": false,
        "link_flair_css_class": NSNull(),
        "all_awardings": [Any](),
        "view_count": NSNull(),
        "num_reports": NSNull(),
        "approved_by": NSNull(),
        "banned_by": NSNull(),
        "banned_at_utc": NSNull(),
        "mod_note": NSNull(),
        "mod_reason_by": NSNull(),
        "mod_reason_title": NSNull(),
        "user_reports": [Any](),
        "mod_reports": [Any](),
        "parent_whitelist_status": NSNull(),
    ]

    /// Legacy leaves `approved`, `removed`, `spam` and `ignore_reports` out of
    /// posts the viewer can't moderate, and sends them `false` (with
    /// `num_reports: 0`) on posts it can (`spec/things.md` "Post"). Call it
    /// once `can_mod_post` is set.
    static func addModeratorFlags(_ post: inout JSONObject) {
        guard JSON.bool(post["can_mod_post"]) == true else { return }
        post["num_reports"] = 0
        for flag in ["approved", "removed", "spam", "ignore_reports"] { post[flag] = false }
    }

    private func id(_ node: JSONObject) throws -> String {
        guard let id = JSON.string(node["id"]), id.hasPrefix("t3_") else {
            throw Failure(reason: "a post node without a t3_ id")
        }
        return id
    }

    private func timestamp(_ value: Any?, field: String) throws -> Double {
        guard let text = JSON.string(value), let seconds = Timestamp.legacySeconds(text) else {
            throw Failure(reason: "a post's \(field) isn't a timestamp")
        }
        return seconds
    }

    /// `false`, or the epoch seconds of `editedAt`.
    private func edited(_ value: Any?) throws -> Any {
        if JSON.isNull(value) { return false }
        return try timestamp(value, field: "editedAt")
    }

    static func lowercased(_ value: Any?) -> String? {
        JSON.string(value)?.lowercased()
    }

    /// `suggestedCommentSort`, lowercased; `BLANK` is null.
    static func commentSort(_ value: Any?) -> String? {
        guard let sort = JSON.string(value), sort != "BLANK" else { return nil }
        return sort.lowercased()
    }

    static func likes(_ value: Any?) -> Any {
        switch JSON.string(value) {
        case "UP": return true
        case "DOWN": return false
        default: return NSNull()
        }
    }

    /// `spec/things.md` "Self text". Text with embedded uploaded images, GIFs
    /// or videos gets their URLs where the embeds were ("Inline media in self
    /// text"), since Apollo can only draw a URL in a post's text; a poll's
    /// text too, before its link.
    static func selftext(_ node: JSONObject, shortID: String) -> String {
        let markdown = JSON.string(JSON.path(node, "content", "markdown")).map {
            InlineMedia.replacingEmbeds(in: $0, richtextMedia: JSON.path(node, "content", "richtextMedia"),
                                        thingID: shortID)
        }
        let contentIsNull = JSON.isNull(node["content"])
        if let category = JSON.string(node["removedByCategory"]), contentIsNull {
            return category == "DELETED" ? "[deleted]" : "[removed]"
        }
        if !JSON.isNull(node["poll"]) {
            return (markdown ?? "") + "\n\n[View Poll](https://www.reddit.com/poll/\(shortID))"
        }
        return markdown ?? ""
    }

    /// What a post with text sends as `selftext_html` (`spec/things.md`
    /// "Self text", "`selftext_html`"): the same string for every post, which
    /// says nothing about the text. Apollo shows a post's text only when
    /// `selftext` and `selftext_html` are both present and not empty, and
    /// parses the markdown only when the HTML holds a tag other than `div`
    /// and `p` (`spec/apollo-notes.md` "Bodies and HTML").
    static let selftextHTMLStandIn = #"<!-- SC_OFF --><div class="md"><span></span></div><!-- SC_ON -->"#

    /// `selftext_html` for a post whose `selftext` is `selftext`: null when
    /// it's empty, else the stand-in. For every row of the "Self text" table,
    /// the poll link and the `[deleted]` and `[removed]` placeholders included.
    static func selftextHTML(for selftext: String) -> Any {
        selftext.isEmpty ? NSNull() : selftextHTMLStandIn
    }

    /// A rewritten `ProfilePost` permalink: `/user/<name>/…` becomes
    /// `/r/u_<name>/…`, keeping the rest (including GraphQL's `_` slug).
    static func profilePermalink(_ permalink: String) -> String? {
        let prefix = "/user/"
        guard permalink.hasPrefix(prefix) else { return nil }
        let rest = permalink.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        return "/r/u_" + rest[..<slash] + rest[slash...]
    }

    /// `*_flair_background_color` from `template.backgroundRGBA`
    /// (`spec/things.md` "Flair colours"): `#RRGGBB00` → `"transparent"`, any
    /// other alpha → `#rrggbb`; no colour or no template → `""`.
    static func flairBackground(_ flair: JSONObject) -> String {
        guard let rgba = JSON.string(JSON.path(flair, "template", "backgroundRGBA")), rgba.count >= 7 else { return "" }
        if rgba.count == 9, rgba.hasSuffix("00") { return "transparent" }
        return String(rgba.prefix(7)).lowercased()
    }

    /// `*_flair_text_color`: the template's `textColor`, else the flair's,
    /// lowercased (`dark` or `light`).
    static func flairTextColor(_ flair: JSONObject) -> String? {
        (JSON.string(JSON.path(flair, "template", "textColor")) ?? JSON.string(flair["textColor"]))?.lowercased()
    }

    /// Flair rich text as legacy's flat list: GraphQL sends a JSON string
    /// holding either that list or a `{"document": […]}` whose `par` elements
    /// hold the list. `[]` when there's none.
    static func flairRichtext(_ value: Any?) -> [Any] {
        guard let text = JSON.string(value), let data = text.data(using: .utf8), let parsed = JSON.parse(data)
        else { return [] }
        var elements: [Any] = []
        if let list = JSON.array(parsed) {
            elements = list
        } else if let document = JSON.array(JSON.path(parsed, "document")) {
            for block in document where JSON.string(JSON.path(block, "e")) == "par" {
                elements.append(contentsOf: JSON.array(JSON.path(block, "c")) ?? [])
            }
        }
        return elements.compactMap { element -> JSONObject? in
            guard let element = JSON.object(element), let kind = JSON.string(element["e"]) else { return nil }
            var flat: JSONObject = ["e": kind]
            for key in ["t", "a", "u"] {
                if let value = JSON.string(element[key]) { flat[key] = value }
            }
            return flat
        }
    }

    // MARK: - Media

    /// `spec/things.md` "Thumbnail".
    static func thumbnail(_ node: JSONObject, deleted: Bool) -> String {
        if let url = JSON.string(JSON.path(node, "thumbnail", "url")) { return url }
        if JSON.bool(node["isNsfw"]) == true { return "nsfw" }
        if JSON.bool(node["isSpoiler"]) == true { return "spoiler" }
        if deleted { return "default" }
        if JSON.bool(node["isSelfPost"]) == true { return "self" }
        return "default"
    }

    /// `subreddit_name_prefixed`: `r/<name>`, or `u/<name>` for a profile's
    /// `u_<name>`.
    static func prefixed(_ subreddit: Any?) -> String? {
        guard let name = JSON.string(subreddit) else { return nil }
        return name.hasPrefix("u_") ? "u/" + name.dropFirst(2) : "r/" + name
    }

    /// No still, video, animation or stream.
    static func isEmptyMedia(_ media: JSONObject?) -> Bool {
        guard let media = media else { return true }
        return ["still", "streaming", "video", "animated"].allSatisfy { JSON.isNull(media[$0]) }
    }

    /// `spec/things.md` "Media", `post_hint`.
    static func postHint(_ media: JSONObject?, isSelf: Bool) -> String? {
        guard let media = media else { return nil }
        switch JSON.string(media["typeHint"]) {
        case "IMAGE", "GIFVIDEO": return "image"
        case "VIDEO": return "hosted:video"
        default: break
        }
        if !JSON.isNull(media["video"]) { return "rich:video" }
        let hasStill = !JSON.isNull(media["still"])
        if hasStill { return isSelf ? "self" : "link" }
        return nil
    }

    /// The sizes GraphQL renders, smallest first.
    static let sizes = ["small", "medium", "large", "xlarge", "xxlarge", "xxxlarge"]

    /// `{url, width, height}` from a `MediaSource` (`url`, `dimensions`).
    static func source(_ value: Any?) -> JSONObject? {
        guard let source = JSON.object(value), let url = JSON.string(source["url"]) else { return nil }
        return [
            "url": url,
            "width": JSON.orNull(JSON.number(JSON.path(source, "dimensions", "width"))),
            "height": JSON.orNull(JSON.number(JSON.path(source, "dimensions", "height"))),
        ]
    }

    /// `{source, resolutions}` from a set of renditions named `<prefix>source`,
    /// `<prefix>small`, … (`still` uses no prefix, `animated` uses `gif_` and
    /// `mp4_`).
    private static func renditions(_ media: JSONObject, prefix: String) -> JSONObject? {
        guard let source = source(media[prefix + "source"]) else { return nil }
        let resolutions = sizes.compactMap { self.source(media[prefix + $0]) }
            .sorted { (JSON.int($0["width"]) ?? 0) < (JSON.int($1["width"]) ?? 0) }
        return ["source": source, "resolutions": resolutions]
    }

    /// `preview` from `media.still`, with `variants.gif` and `variants.mp4`
    /// from `media.animated`; `variants` is `{}` for a still image.
    /// `media.obfuscated` (`variants.nsfw`/`obfuscated`) isn't read. `enabled`
    /// is always `true`: legacy sends both values with no pattern to follow.
    static func preview(_ media: JSONObject?) -> JSONObject? {
        guard let media = media, let still = JSON.object(media["still"]),
              var image = renditions(still, prefix: "")
        else { return nil }
        var variants: JSONObject = [:]
        if let animated = JSON.object(media["animated"]) {
            if let gif = renditions(animated, prefix: "gif_") { variants["gif"] = gif }
            if let mp4 = renditions(animated, prefix: "mp4_") { variants["mp4"] = mp4 }
        }
        image["variants"] = variants
        image["id"] = JSON.orNull(JSON.string(media["previewMediaId"]))
        return ["images": [image], "enabled": true]
    }

    /// `media.reddit_video` for a Reddit-hosted video.
    static func redditVideo(_ media: JSONObject?) -> JSONObject? {
        guard let media = media, JSON.string(media["typeHint"]) == "VIDEO",
              let streaming = JSON.object(media["streaming"])
        else { return nil }
        let scrubber = JSON.string(streaming["scrubberMediaUrl"])
        var hls = JSON.string(streaming["hlsUrl"])
        if let scrubber = scrubber, let slash = scrubber.lastIndex(of: "/") {
            hls = scrubber[..<slash] + "/HLSPlaylist.m3u8"
        }
        return [
            "hls_url": JSON.orNull(hls),
            "fallback_url": JSON.orNull(fallbackURL(media)),
            "scrubber_media_url": JSON.orNull(scrubber),
            "width": JSON.orNull(JSON.number(JSON.path(streaming, "dimensions", "width"))),
            "height": JSON.orNull(JSON.number(JSON.path(streaming, "dimensions", "height"))),
            "duration": JSON.orNull(JSON.number(streaming["duration"])),
            "is_gif": JSON.bool(streaming["isGif"]) ?? false,
        ]
    }

    /// `packagedMedia.muxedMp4s.recommended.url`, else the largest
    /// `playbackMp4s` permutation.
    private static func fallbackURL(_ media: JSONObject) -> String? {
        if let url = JSON.string(JSON.path(media, "packagedMedia", "muxedMp4s", "recommended", "url")) {
            return url
        }
        let permutations = JSON.array(JSON.path(media, "packagedMedia", "playbackMp4s", "permutations")) ?? []
        func area(_ permutation: Any) -> Int {
            (JSON.int(JSON.path(permutation, "source", "dimensions", "width")) ?? 0)
                * (JSON.int(JSON.path(permutation, "source", "dimensions", "height")) ?? 0)
        }
        let largest = permutations.max { area($0) < area($1) }
        return JSON.string(JSON.path(largest, "source", "url"))
    }

    /// One `gallery_data.items` entry; `caption` and `outbound_url` are left
    /// out when null.
    static func galleryItem(_ item: JSONObject) -> JSONObject {
        var entry: JSONObject = [
            "media_id": JSON.orNull(JSON.string(JSON.path(item, "media", "id"))),
            "id": JSON.orNull(JSON.string(item["id"]).flatMap { Int($0) } as Any?),
        ]
        if let caption = JSON.string(item["caption"]) { entry["caption"] = caption }
        if let outbound = JSON.string(item["outboundUrl"]) { entry["outbound_url"] = outbound }
        return entry
    }

    /// `{u, x, y}` from a `MediaSource`.
    private static func uxy(_ value: Any?) -> JSONObject? {
        guard let source = JSON.object(value), let url = JSON.string(source["url"]) else { return nil }
        return [
            "u": url,
            "x": JSON.orNull(JSON.number(JSON.path(source, "dimensions", "width"))),
            "y": JSON.orNull(JSON.number(JSON.path(source, "dimensions", "height"))),
        ]
    }

    /// The sized renditions an asset has, in ascending width, as `{u, x, y}`.
    /// Comments' inline media use it too (`CommentRenderer.inlineMedia`).
    static func sizedRenditions(_ media: JSONObject) -> [JSONObject] {
        sizes.compactMap { uxy(media[$0]) }.sorted { (JSON.int($0["x"]) ?? 0) < (JSON.int($1["x"]) ?? 0) }
    }

    /// `media_metadata[<id>]` for a gallery item's `media`. An animated item
    /// (an `AnimatedImageAsset`) takes the inline animated shape, `e:
    /// "AnimatedImage"` with `s.gif` and `s.mp4`, which is legacy's for the
    /// GIF gallery in `subreddit-feed/*` (`expected/r-testsubreddit-best.json`).
    static func galleryMetadata(_ media: JSONObject) -> JSONObject {
        let animated = JSON.string(media["__typename"]) == "AnimatedImageAsset"
        var source: JSONObject = [
            "x": JSON.orNull(JSON.number(media["width"])),
            "y": JSON.orNull(JSON.number(media["height"])),
        ]
        if animated {
            source["gif"] = JSON.orNull(JSON.string(media["url"]))
            source["mp4"] = JSON.orNull(JSON.string(media["mp4Url"]))
        } else {
            source["u"] = JSON.orNull(JSON.string(media["url"]))
        }
        return [
            "status": JSON.orNull(lowercased(media["status"])),
            "e": animated ? "AnimatedImage" : "Image",
            "m": JSON.orNull(JSON.string(media["mimetype"])),
            "s": source,
            "p": sizedRenditions(media),
            "id": JSON.orNull(JSON.string(media["id"])),
        ]
    }

    /// `media_metadata` for media inline in self text, from
    /// `content.richtextMedia` (`spec/things.md` "Inline media in self text"):
    /// one entry per image or GIF; a `VideoAsset` or any other type gets none.
    static func inlineMediaMetadata(_ value: Any?) -> JSONObject {
        var metadata: JSONObject = [:]
        for asset in (JSON.array(value) ?? []).compactMap(JSON.object) {
            guard let mediaID = JSON.string(asset["id"]), InlineMedia.isGIF(asset) != nil else { continue }
            let animated = JSON.string(asset["__typename"]) == "AnimatedImageAsset"
            var source: JSONObject = [
                "x": JSON.orNull(JSON.number(asset["width"])),
                "y": JSON.orNull(JSON.number(asset["height"])),
            ]
            if animated {
                source["gif"] = JSON.orNull(JSON.string(asset["url"]))
                source["mp4"] = JSON.orNull(JSON.string(asset["mp4Url"]))
            } else {
                source["u"] = JSON.orNull(JSON.string(asset["url"]))
            }
            metadata[mediaID] = [
                "status": JSON.orNull(lowercased(asset["status"])),
                "e": animated ? "AnimatedImage" : "Image",
                "m": JSON.orNull(JSON.string(asset["mimetype"])),
                "s": source,
                "p": sizedRenditions(asset),
                "id": mediaID,
            ] as JSONObject
        }
        return metadata
    }

    /// `spec/things.md` "Poll".
    private func pollData(_ poll: JSONObject) throws -> JSONObject {
        let options: [JSONObject] = (JSON.array(poll["options"]) ?? []).compactMap(JSON.object).map { option in
            var entry: JSONObject = [
                "id": JSON.orNull(JSON.string(option["id"])),
                "text": JSON.orNull(JSON.string(option["text"])),
            ]
            if let count = JSON.number(option["voteCount"]) { entry["vote_count"] = count }
            return entry
        }
        var end: Any = NSNull()
        if let text = JSON.string(poll["votingEndsAt"]) {
            guard let milliseconds = Timestamp.milliseconds(text) else {
                throw Failure(reason: "a poll's votingEndsAt isn't a timestamp")
            }
            end = NSNumber(value: milliseconds)
        }
        return [
            "options": options,
            "total_vote_count": JSON.number(poll["totalVoteCount"]) ?? 0,
            "user_selection": JSON.orNull(JSON.string(poll["selectedOptionId"])),
            "voting_end_timestamp": end,
        ]
    }
}
