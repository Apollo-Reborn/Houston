// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Renders a GraphQL `Subreddit` node as a whole legacy `t5`
/// (`spec/things.md` "Subreddit"): every field Apollo's subreddit model
/// reads, from a `SubredditsForNames` node.
///
/// A field whose source the node doesn't have takes the default in "Defaults
/// when the node is partial". `SubredditInfoRenderer` is the other one: the
/// partial `t5` for `/api/info.json`, with no defaults.
enum SubredditRenderer {
    struct Failure: Error {
        let reason: String
    }

    /// `{"kind": "t5", "data": {…}}`.
    static func thing(_ node: JSONObject) throws -> JSONObject {
        let typename = JSON.string(node["__typename"]) ?? "nothing"
        guard typename == "Subreddit" else { throw Failure(reason: "a subreddit node is a \(typename)") }
        guard let fullname = JSON.string(node["id"]), fullname.hasPrefix("t5_") else {
            throw Failure(reason: "a subreddit node has no t5_ id")
        }
        guard let name = JSON.string(node["name"]) else {
            throw Failure(reason: "a subreddit node has no name")
        }

        var data: JSONObject = [
            "id": String(fullname.dropFirst(3)),
            // Not in Apollo's model, but legacy sends it and the tweak's own
            // parsers key things by it, as for posts.
            "name": fullname,
            "display_name": name,
            "url": JSON.string(node["path"]) ?? "/r/\(name)/",
            "created_utc": JSON.string(node["createdAt"]).flatMap(Timestamp.legacySeconds) ?? 0,
            "title": JSON.string(node["title"]) ?? "",
            "public_description": JSON.string(node["publicDescriptionText"]) ?? "",
            "description": JSON.string(JSON.path(node, "description", "markdown")) ?? "",
            "submit_text": JSON.string(node["submitText"]) ?? "",
            // Apollo renders from the markdown (`spec/README.md` "HTML fields are left out").
            "description_html": NSNull(),
            "submit_text_html": NSNull(),
            "subscribers": JSON.double(node["subscribersCount"]).map { Int($0.rounded()) } ?? 0,
            "accounts_active": JSON.orNull(JSON.number(node["activeCount"])),
            "over18": JSON.bool(node["isNsfw"]) ?? false,
            "subreddit_type": JSON.string(node["type"])?.lowercased() ?? "public",
            "user_is_subscriber": JSON.bool(node["isSubscribed"]) ?? false,
            "user_is_contributor": JSON.bool(node["isContributor"]) ?? false,
            "user_is_banned": JSON.bool(node["isUserBanned"]) ?? false,
            "user_is_moderator": !JSON.isNull(node["modPermissions"]),
            "user_sr_flair_enabled": JSON.bool(JSON.path(node, "authorFlairSettings", "isEnabled")) ?? false,
            "can_assign_user_flair": JSON.bool(JSON.path(node, "authorFlairSettings", "isSelfAssignable")) ?? false,
            "user_flair_template_id": JSON.orNull(JSON.string(JSON.path(node, "authorFlair", "template", "id"))),
            "is_crosspostable_subreddit": JSON.orNull(JSON.bool(node["isCrosspostDestination"])),
            // No source in the node; legacy's values for a subreddit that sets none.
            "header_title": "",
            "submit_link_label": "",
            "submit_text_label": "",
            "public_traffic": false,
            "is_enrolled_in_new_modmail": NSNull(),
        ]

        // What may be posted: `submission_type` from links and text, images
        // (and GIFs, which follow images) and videos by their own types.
        if let allowed = JSON.array(node["allowedPostTypes"])?.compactMap(JSON.string) {
            switch (allowed.contains("LINK"), allowed.contains("TEXT")) {
            case (true, false): data["submission_type"] = "link"
            case (false, true): data["submission_type"] = "self"
            default: data["submission_type"] = "any"
            }
            data["allow_images"] = allowed.contains("IMAGE")
            data["allow_videos"] = allowed.contains("VIDEO")
            data["allow_videogifs"] = allowed.contains("IMAGE")
        } else {
            data["submission_type"] = "any"
            data["allow_images"] = true
            data["allow_videos"] = true
            data["allow_videogifs"] = true
        }

        let styles = JSON.object(node["styles"])
        data["icon_img"] = JSON.string(JSON.path(styles, "legacyIcon", "url")) ?? ""
        // As GraphQL sends it: the image host checks the query's signature
        // (`spec/README.md` "Signed media URLs").
        data["community_icon"] = JSON.string(styles?["icon"]) ?? ""
        // The banners, as GraphQL sends them (signed like the icon); `""`
        // when null, as legacy. The tweak's subreddit header draws
        // `mobile_banner_image`, then `banner_background_image`, then `banner_img`.
        data["banner_img"] = JSON.string(styles?["legacyBannerBackgroundImage"]) ?? ""
        data["banner_background_image"] = JSON.string(styles?["bannerBackgroundImage"]) ?? ""
        data["mobile_banner_image"] = JSON.string(styles?["mobileBannerImage"]) ?? ""
        data["banner_background_color"] = JSON.string(styles?["bannerBackgroundColor"])?.lowercased() ?? ""
        // Legacy's old-style header image, which no GraphQL field carries.
        data["header_img"] = NSNull()
        data["key_color"] = JSON.string(styles?["legacyPrimaryColor"])?.lowercased() ?? ""
        data["primary_color"] = JSON.string(styles?["primaryColor"])?.lowercased() ?? ""

        return ["kind": "t5", "data": data]
    }
}
