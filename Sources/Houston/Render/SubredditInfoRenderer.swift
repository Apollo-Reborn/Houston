// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A `SubredditsInfoByIds` node as a partial legacy `t5`
/// (`spec/endpoints/api-info.md` "Subreddit IDs"). Only the fields that node
/// has a real value for are rendered; every other legacy key is left out,
/// not defaulted.
enum SubredditInfoRenderer {
    struct Failure: Error {
        let reason: String
    }

    static func thing(_ node: JSONObject) throws -> JSONObject {
        let typename = JSON.string(node["__typename"]) ?? "nothing"
        guard typename == "Subreddit" else { throw Failure(reason: "a subreddit node is a \(typename)") }
        guard let fullname = JSON.string(node["id"]), fullname.hasPrefix("t5_") else {
            throw Failure(reason: "a subreddit node has no t5_ id")
        }

        var data: JSONObject = ["name": fullname, "id": String(fullname.dropFirst(3))]
        if let name = JSON.string(node["name"]) {
            data["display_name"] = name
            data["display_name_prefixed"] = "r/" + name
            data["url"] = "/r/" + name + "/"
        }
        let styles = JSON.object(node["styles"])
        data["icon_img"] = JSON.string(JSON.path(styles, "legacyIcon", "url")) ?? ""
        data["community_icon"] = JSON.string(styles?["icon"]).map(legacyIconSize) ?? ""
        data["primary_color"] = JSON.string(styles?["primaryColor"])?.lowercased() ?? ""
        data["key_color"] = JSON.string(styles?["legacyPrimaryColor"])?.lowercased() ?? ""
        if let subscribers = JSON.double(node["subscribersCount"]) { data["subscribers"] = Int(subscribers.rounded()) }
        if let subscribed = JSON.bool(node["isSubscribed"]) { data["user_is_subscriber"] = subscribed }
        return ["kind": "t5", "data": data]
    }

    /// GraphQL's icon URL with its query replaced by `?width=256`, the size
    /// legacy asks for (`spec/things.md` "Subreddit", `community_icon`).
    static func legacyIconSize(_ url: String) -> String {
        let base = url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url
        return base + "?width=256"
    }
}
