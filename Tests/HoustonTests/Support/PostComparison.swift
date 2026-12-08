// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Compares a rendered post's `data` with legacy's, field by field, following
/// `spec/endpoints/api-info.md` "Test notes" and the test rules in
/// `spec/things.md` "Post":
///
/// - only the fields Apollo reads (the "Post" table) are compared;
/// - scores, comment counts and upvote ratios are compared loosely;
/// - URLs are compared by host and path;
/// - text fields only when the legacy reply was fetched with `raw_json=1`;
/// - `selftext_html` only as present or null: legacy's is the text's HTML,
///   Houston's a fixed stand-in;
/// - fields legacy isn't consistent about, or that GraphQL has no source
///   for, are skipped where the spec says so.
struct PostComparison {
    /// Compare text fields (false for legacy replies fetched without `raw_json=1`).
    var compareText: Bool
    /// The request's `username`, to recognise the viewer's own posts.
    var viewer: String

    private(set) var mismatches: [String] = []

    init(compareText: Bool, viewer: String) {
        self.compareText = compareText
        self.viewer = viewer
    }

    /// Fields compared exactly.
    static let exactFields = [
        "id", "name", "domain", "author", "subreddit", "subreddit_id", "subreddit_type", "likes", "is_self",
        "over_18", "spoiler", "locked", "stickied", "archived", "hidden", "saved", "visited",
        "is_original_content", "is_crosspostable", "contest_mode", "distinguished", "edited",
        "removed_by_category", "suggested_sort", "send_replies", "can_mod_post", "created_utc",
        "all_awardings", "view_count", "num_reports", "approved_by", "banned_by", "banned_at_utc",
        "mod_note", "mod_reason_by", "mod_reason_title", "approved", "removed", "spam", "ignore_reports",
        "user_reports", "mod_reports", "selftext_html", "author_cakeday",
        // For the tweak's parsers (`spec/things.md` "Fields for the tweak's
        // parsers"). `is_gallery` and `crosspost_parent` are sent only on
        // galleries and crossposts: absent on both sides is equal, on one side
        // a mismatch.
        "created", "subreddit_name_prefixed", "thumbnail_width", "thumbnail_height", "is_video",
        "is_gallery", "crosspost_parent",
        // Flair colours (`spec/things.md` "Flair colours"); the template IDs
        // are absent or present on both sides alike.
        "link_flair_background_color", "link_flair_text_color", "link_flair_type", "link_flair_template_id",
        "author_flair_background_color", "author_flair_text_color", "author_flair_type",
        "author_flair_template_id",
    ]

    /// Defaults for moderator data, which legacy sometimes leaves out.
    static let moderatorFields: Set<String> = [
        "view_count", "num_reports", "approved_by", "banned_by", "banned_at_utc", "mod_note", "mod_reason_by",
        "mod_reason_title", "approved", "removed", "spam", "ignore_reports", "user_reports", "mod_reports",
    ]

    /// Left out unless the viewer can moderate the post; then `false`.
    static let moderatorFlags: Set<String> = ["approved", "removed", "spam", "ignore_reports"]

    static let textFields = ["title", "selftext", "author_flair_text", "link_flair_text"]

    mutating func compare(_ actual: [String: Any], _ expected: [String: Any], at path: String) {
        let id = expected["id"] as? String ?? "?"
        let at = "\(path) t3_\(id)"
        let deleted = expected["author"] as? String == "[deleted]" && expected["selftext"] as? String == "[deleted]"
        let removed = !(expected["removed_by_category"] is NSNull) && expected["removed_by_category"] != nil
        let isProfile = expected["subreddit_type"] as? String == "user"
        let ownPost = expected["author"] as? String == viewer

        var skip: Set<String> = []
        // GraphQL doesn't return a deleted post's score, vote or subreddit type.
        if deleted { skip.formUnion(["likes", "subreddit_type"]) }
        // Legacy sends the real setting for other people's posts; GraphQL has only the viewer's.
        if !ownPost { skip.insert("send_replies") }
        // Legacy sends it only when true; false is fine.
        if expected["author_cakeday"] == nil { skip.insert("author_cakeday") }
        // Legacy sends the text's HTML and Houston a fixed stand-in
        // (`spec/things.md` "Self text"), so the strings aren't compared: only
        // that both sides have one, or neither.
        skip.insert("selftext_html")
        if (actual["selftext_html"] is String) != (expected["selftext_html"] is String) {
            mismatches.append("\(at) selftext_html: \(describe(actual["selftext_html"])) vs legacy "
                + describe(expected["selftext_html"]))
        }
        // Legacy sometimes sends null colours for a flair whose template has
        // no background, where Houston sends "" (`spec/things.md` "Flair
        // colours"); and once a null link text colour with a background set.
        for side in ["link", "author"] where expected["\(side)_flair_background_color"] is NSNull
            && actual["\(side)_flair_background_color"] as? String == "" {
            skip.formUnion(["\(side)_flair_background_color", "\(side)_flair_text_color"])
        }
        if expected["link_flair_text_color"] is NSNull,
           let background = expected["link_flair_background_color"] as? String, !background.isEmpty {
            skip.insert("link_flair_text_color")
        }

        for field in PostComparison.exactFields where !skip.contains(field) {
            if PostComparison.moderatorFlags.contains(field) {
                // Absent on both sides, or equal.
                if expected[field] == nil {
                    if actual[field] != nil { mismatches.append("\(at) \(field): rendered, legacy leaves it out") }
                    continue
                }
            } else if expected[field] == nil && PostComparison.moderatorFields.contains(field) {
                // Legacy leaves some other moderator fields out too.
                continue
            }
            equal(actual[field], expected[field], "\(at) \(field)")
        }
        if compareText {
            for field in PostComparison.textFields {
                equal(actual[field], expected[field], "\(at) \(field)")
            }
            richtext(actual["author_flair_richtext"], expected["author_flair_richtext"], "\(at) author_flair_richtext")
            richtext(actual["link_flair_richtext"], expected["link_flair_richtext"], "\(at) link_flair_richtext")
        }

        // Loose: scores, counts, ratios move between the two calls.
        if !deleted {
            loose(actual["score"], expected["score"], "\(at) score")
            loose(actual["ups"], expected["ups"], "\(at) ups")
        }
        loose(actual["num_comments"], expected["num_comments"], "\(at) num_comments")
        if let a = actual["upvote_ratio"] as? Double, let e = (expected["upvote_ratio"] as? NSNumber)?.doubleValue {
            if abs(a - e) > 0.25 { mismatches.append("\(at) upvote_ratio: \(a) vs \(e)") }
        } else {
            mismatches.append("\(at) upvote_ratio missing")
        }
        equal(actual["downs"], 0, "\(at) downs")

        // URLs by host and path; a ProfilePost's slug isn't compared.
        if isProfile {
            upToID(actual["permalink"], expected["permalink"], id, "\(at) permalink")
            upToID(actual["url"], expected["url"], id, "\(at) url")
        } else {
            equal(actual["permalink"], expected["permalink"], "\(at) permalink")
            url(actual["url"], expected["url"], "\(at) url")
        }

        // Thumbnail: legacy isn't consistent for NSFW self posts and removed self posts.
        let isSelf = expected["is_self"] as? Bool ?? false
        let nsfw = expected["over_18"] as? Bool ?? false
        if !(isSelf && (nsfw || removed)) {
            url(actual["thumbnail"], expected["thumbnail"], "\(at) thumbnail")
        }

        // post_hint: absent and null are the same.
        equal(actual["post_hint"] ?? NSNull(), expected["post_hint"] ?? NSNull(), "\(at) post_hint")
        preview(actual["preview"], expected["preview"], "\(at) preview")
        media(actual["media"], expected["media"], "\(at) media")
        gallery(actual, expected, at)
        poll(actual["poll_data"], expected["poll_data"], "\(at) poll_data")

        // A crosspost's parent, rendered with the same table.
        let actualParents = actual["crosspost_parent_list"] as? [[String: Any]] ?? []
        let expectedParents = expected["crosspost_parent_list"] as? [[String: Any]] ?? []
        if actualParents.count != expectedParents.count {
            mismatches.append("\(at) crosspost_parent_list: \(actualParents.count) vs \(expectedParents.count)")
        } else {
            for (a, e) in zip(actualParents, expectedParents) { compare(a, e, at: "\(at) crosspost parent") }
        }
    }

    // MARK: - Helpers

    private mutating func equal(_ actual: Any?, _ expected: Any?, _ what: String) {
        if !PostComparison.same(actual, expected) {
            mismatches.append("\(what): \(describe(actual)) vs legacy \(describe(expected))")
        }
    }

    private mutating func loose(_ actual: Any?, _ expected: Any?, _ what: String) {
        guard let a = (actual as? NSNumber)?.doubleValue, let e = (expected as? NSNumber)?.doubleValue else {
            return mismatches.append("\(what): \(describe(actual)) vs legacy \(describe(expected))")
        }
        if abs(a - e) > max(10, abs(e) * 0.2) { mismatches.append("\(what): \(a) vs legacy \(e)") }
    }

    private mutating func url(_ actual: Any?, _ expected: Any?, _ what: String) {
        guard let a = actual as? String, let e = expected as? String,
              let ac = URLComponents(string: a), let ec = URLComponents(string: e), ec.host != nil
        else { return equal(actual, expected, what) }
        if ac.host != ec.host || ac.path != ec.path { mismatches.append("\(what): \(a) vs legacy \(e)") }
    }

    private mutating func upToID(_ actual: Any?, _ expected: Any?, _ id: String, _ what: String) {
        func cut(_ value: Any?) -> String? {
            guard let text = value as? String, let range = text.range(of: "/comments/\(id)/") else {
                return value as? String
            }
            return String(text[..<range.upperBound])
        }
        if cut(actual) != cut(expected) { mismatches.append("\(what): \(describe(actual)) vs legacy \(describe(expected))") }
    }

    private mutating func richtext(_ actual: Any?, _ expected: Any?, _ what: String) {
        // Absent and [] are the same.
        equal(actual ?? [Any](), expected ?? [Any](), what)
    }

    /// `preview.images[0]`: id, sizes, URLs by host and path, and `variants`.
    mutating func preview(_ actual: Any?, _ expected: Any?, _ what: String) {
        let a = (actual as? [String: Any])?["images"] as? [[String: Any]]
        let e = (expected as? [String: Any])?["images"] as? [[String: Any]]
        guard let ea = e?.first else {
            if a != nil { mismatches.append("\(what): rendered, legacy has none") }
            return
        }
        guard let aa = a?.first else { return mismatches.append("\(what): missing") }
        equal(aa["id"], ea["id"], "\(what) id")
        sized(aa["source"], ea["source"], "\(what) source")
        let ar = aa["resolutions"] as? [Any] ?? [], er = ea["resolutions"] as? [Any] ?? []
        if ar.count != er.count {
            mismatches.append("\(what) resolutions: \(ar.count) vs legacy \(er.count)")
        } else {
            for (index, pair) in zip(ar, er).enumerated() {
                sized(pair.0, pair.1, "\(what) resolutions[\(index)]", croppedHeights: true)
            }
        }
        // `enabled` isn't compared: legacy sends both values with no pattern.
        // Nor are `obfuscated` and `nsfw` variants, which Houston doesn't build
        // and Apollo doesn't read.
        let av = aa["variants"] as? [String: Any] ?? [:]
        let ev = (ea["variants"] as? [String: Any] ?? [:]).filter { $0.key != "obfuscated" && $0.key != "nsfw" }
        if Set(av.keys) != Set(ev.keys) {
            return mismatches.append("\(what) variants: \(av.keys.sorted()) vs legacy \(ev.keys.sorted())")
        }
        for (key, expectedVariant) in ev {
            let a = av[key] as? [String: Any] ?? [:], e = expectedVariant as? [String: Any] ?? [:]
            sized(a["source"], e["source"], "\(what) variants.\(key).source")
            let ar = a["resolutions"] as? [Any] ?? [], er = e["resolutions"] as? [Any] ?? []
            if ar.count != er.count {
                mismatches.append("\(what) variants.\(key).resolutions: \(ar.count) vs legacy \(er.count)")
                continue
            }
            for (index, pair) in zip(ar, er).enumerated() {
                sized(pair.0, pair.1, "\(what) variants.\(key).resolutions[\(index)]", croppedHeights: true)
            }
        }
    }

    /// `croppedHeights`: legacy crops tall preview renditions to twice their
    /// width (`crop=smart`); GraphQL's keep the image's own ratio. A legacy
    /// height of exactly twice the width then only bounds Houston's from below.
    private mutating func sized(_ actual: Any?, _ expected: Any?, _ what: String, croppedHeights: Bool = false) {
        let a = actual as? [String: Any] ?? [:], e = expected as? [String: Any] ?? [:]
        for key in ["width", "height", "x", "y"] where e[key] != nil {
            if croppedHeights, key == "height", let eh = e[key] as? Int, let ew = e["width"] as? Int, eh == 2 * ew,
               let ah = a[key] as? Int, ah >= eh {
                continue
            }
            equal(a[key], e[key], "\(what) \(key)")
        }
        for key in ["url", "u", "gif", "mp4"] where e[key] != nil { url(a[key], e[key], "\(what) \(key)") }
    }

    private mutating func media(_ actual: Any?, _ expected: Any?, _ what: String) {
        let e = (expected as? [String: Any])?["reddit_video"] as? [String: Any]
        let a = (actual as? [String: Any])?["reddit_video"] as? [String: Any]
        guard let ev = e else {
            if a != nil { mismatches.append("\(what): reddit_video rendered, legacy has none") }
            return
        }
        guard let av = a else { return mismatches.append("\(what): reddit_video missing") }
        // fallback_url: Houston keeps the packaged-media URL by design, and has
        // none when GraphQL's `packagedMedia` holds no MP4s.
        for key in ["hls_url", "scrubber_media_url", "width", "height", "duration", "is_gif"] {
            equal(av[key], ev[key], "\(what) reddit_video.\(key)")
        }
    }

    private mutating func gallery(_ actual: [String: Any], _ expected: [String: Any], _ at: String) {
        let e = (expected["gallery_data"] as? [String: Any])?["items"] as? [[String: Any]]
        let a = (actual["gallery_data"] as? [String: Any])?["items"] as? [[String: Any]]
        if let e = e {
            guard let a = a, a.count == e.count else {
                return mismatches.append("\(at) gallery_data: \(a?.count ?? 0) items vs legacy \(e.count)")
            }
            for (index, pair) in zip(a, e).enumerated() {
                for key in ["media_id", "id", "caption", "outbound_url"] {
                    equal(pair.0[key], pair.1[key], "\(at) gallery_data[\(index)].\(key)")
                }
            }
        } else if a != nil {
            mismatches.append("\(at) gallery_data rendered, legacy has none")
        }

        let em = expected["media_metadata"] as? [String: [String: Any]] ?? [:]
        let am = actual["media_metadata"] as? [String: [String: Any]] ?? [:]
        if Set(em.keys) != Set(am.keys) {
            return mismatches.append("\(at) media_metadata keys: \(am.keys.sorted()) vs legacy \(em.keys.sorted())")
        }
        for (key, ev) in em {
            let av = am[key]!
            for field in ["status", "e", "m", "id"] { equal(av[field], ev[field], "\(at) media_metadata.\(key).\(field)") }
            // s: only x and y for gallery images (legacy's s.u is a resized copy).
            let es = ev["s"] as? [String: Any] ?? [:], ss = av["s"] as? [String: Any] ?? [:]
            for field in ["x", "y"] { equal(ss[field], es[field], "\(at) media_metadata.\(key).s.\(field)") }
            let ep = ev["p"] as? [Any] ?? [], ap = av["p"] as? [Any] ?? []
            if ep.count != ap.count {
                mismatches.append("\(at) media_metadata.\(key).p: \(ap.count) vs legacy \(ep.count)")
            } else {
                for (index, pair) in zip(ap, ep).enumerated() {
                    sized(pair.0, pair.1, "\(at) media_metadata.\(key).p[\(index)]")
                }
            }
        }
    }

    private mutating func poll(_ actual: Any?, _ expected: Any?, _ what: String) {
        guard let e = expected as? [String: Any] else {
            if actual != nil { mismatches.append("\(what): rendered, legacy has none") }
            return
        }
        guard let a = actual as? [String: Any] else { return mismatches.append("\(what): missing") }
        for key in ["total_vote_count", "user_selection", "voting_end_timestamp"] {
            equal(a[key], e[key], "\(what).\(key)")
        }
        let ao = a["options"] as? [[String: Any]] ?? [], eo = e["options"] as? [[String: Any]] ?? []
        if ao.count != eo.count { return mismatches.append("\(what).options: \(ao.count) vs \(eo.count)") }
        for (index, pair) in zip(ao, eo).enumerated() {
            for key in ["id", "text", "vote_count"] where compareText || key != "text" {
                equal(pair.0[key], pair.1[key], "\(what).options[\(index)].\(key)")
            }
        }
    }

    private func describe(_ value: Any?) -> String {
        guard let value = value else { return "<absent>" }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text.count > 200 ? String(text.prefix(200)) + "…" : text
        }
        return "\(value)"
    }

    /// JSON equality, with booleans distinct from numbers and every number
    /// compared by value (legacy sends `1.0` where GraphQL sends `1`).
    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (nil, _), (_, nil): return false
        case (_ as NSNull, let y): return y is NSNull
        case (_, _ as NSNull): return false
        case let (x as String, y as String): return x == y
        case let (x as NSNumber, y as NSNumber):
            let xb = CFGetTypeID(x) == CFBooleanGetTypeID(), yb = CFGetTypeID(y) == CFBooleanGetTypeID()
            return xb == yb && x.doubleValue == y.doubleValue
        case let (x as [Any], y as [Any]):
            return x.count == y.count && zip(x, y).allSatisfy { same($0.0, $0.1) }
        case let (x as [String: Any], y as [String: Any]):
            return Set(x.keys) == Set(y.keys) && x.allSatisfy { same($0.value, y[$0.key]) }
        default:
            return false
        }
    }
}
