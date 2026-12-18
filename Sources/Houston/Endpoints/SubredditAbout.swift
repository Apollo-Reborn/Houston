// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// `GET /r/<sub>/about.json`: a subreddit's details
/// (`spec/endpoints/subreddit-about.md`).
///
/// One round of two calls sent together: `SubredditsForNames` with
/// `names: ["<sub>"]`, rendered as a whole `t5` (`SubredditRenderer`), and
/// `FetchStructuredStyleAndWidgets` with `name`, for `community_icon` at
/// 256 px. The second call is `optional`: when it fails or sends no icon,
/// `community_icon` keeps `SubredditsForNames`'s 64 px icon.
///
/// The store keeps both for 10 minutes, per account, under the subreddit's
/// lowercased name: the node in `subreddits`, the 256 px icon apart in
/// `subredditIcons`. Each one that's fresh saves its call; with both fresh
/// the reply goes out with no call.
///
/// Legacy answers what hasn't been captured: a name the reply has no
/// subreddit for (an empty list or a null, which is also what a profile's
/// `u_<name>` gets), a quarantined subreddit, and a private one the viewer
/// is neither a contributor nor a moderator of decline `failed`. So does a
/// banned one, as far as GraphQL shows it as one of those. `/r/all`,
/// `/r/popular` and names that aren't a subreddit's decline `unsupported`
/// without a call.
enum SubredditAbout: Endpoint {
    static let name = "subreddit-about"

    private static let namesKey = "about"
    private static let styleKey = "style"

    /// The subreddit a path asks about, or nil when it isn't `/r/<sub>/about.json`.
    static func subreddit(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0].isEmpty, parts[1] == "r", !parts[2].isEmpty, parts[3] == "about.json"
        else { return nil }
        return parts[2]
    }

    static func handles(method: String, path: String) -> Bool {
        method == "GET" && subreddit(path) != nil
    }

    static func start(_ request: LegacyRequest, store: Store) throws -> EndpointResult {
        let subreddit = try requestedName(request)
        let key = subreddit.lowercased()
        let node = JSON.object(store.fresh(.subreddits, account: request.account, key: key, now: request.now))
        let icon = JSON.string(JSON.path(store.fresh(.subredditIcons, account: request.account, key: key,
                                                     now: request.now), "icon"))
        if let node = node, let icon = icon {
            return .reply(status: 200, body: try render(node, icon: icon))
        }

        var calls: [PlannedCall] = []
        var state: JSONObject = [:]
        if let node = node {
            // The node travels in state, so a store entry that expires
            // between rounds can't lose it.
            state["node"] = node
        } else {
            calls.append(PlannedCall(key: namesKey, operation: Operations.subredditsForNames,
                                     variables: ["names": [subreddit]]))
        }
        if let icon = icon {
            state["icon"] = icon
        } else {
            calls.append(PlannedCall(key: styleKey, operation: Operations.fetchStructuredStyleAndWidgets,
                                     variables: ["name": subreddit], optional: true))
        }
        return .calls(calls, state: state)
    }

    static func resume(_ request: LegacyRequest, store: Store, state: JSONObject,
                       results: [String: Any]) throws -> EndpointResult {
        let subreddit = try requestedName(request)
        let wanted = subreddit.lowercased()

        let node: JSONObject
        let fetchedNode: Bool
        if let stored = JSON.object(state["node"]) {
            node = stored
            fetchedNode = false
        } else {
            guard let nodes = JSON.array(results[namesKey]) else {
                throw Decline(.failed, "SubredditsForNames: subredditsInfoByNames isn't a list")
            }
            // Reddit treats names without regard to case; nodes for other names are ignored.
            guard let found = nodes.compactMap(JSON.object).first(where: {
                JSON.string($0["name"])?.lowercased() == wanted
            }) else {
                throw Decline(.failed, "SubredditsForNames has no subreddit for \(subreddit)")
            }
            node = found
            fetchedNode = true
        }

        // The 256 px icon: stored, or from this round's style call. Absent
        // when that call failed (its key stays out of `results`) or sent no
        // icon; the reply then keeps the node's 64 px one.
        let fetchedIcon = JSON.string(JSON.path(results[styleKey], "styles", "icon"))
        let icon = JSON.string(state["icon"]) ?? fetchedIcon

        let body = try render(node, icon: icon)
        if fetchedNode {
            store.put(.subreddits, account: request.account, key: wanted, value: node, now: request.now)
        }
        if let fetchedIcon = fetchedIcon, let id = JSON.string(node["id"]) {
            // With the subreddit's ID, so `forget` finds it by fullname.
            store.put(.subredditIcons, account: request.account, key: wanted,
                      value: ["id": id, "icon": fetchedIcon] as JSONObject, now: request.now)
        }
        return .reply(status: 200, body: body)
    }

    /// The subreddit name in the path. `/r/all` and `/r/popular` are feeds,
    /// not subreddits, and anything that isn't a subreddit's name (a
    /// multireddit, say) has no `about.json` the spec covers.
    private static func requestedName(_ request: LegacyRequest) throws -> String {
        guard let subreddit = subreddit(request.path) else {
            throw Decline(.unsupported, "\(name): \(request.path) isn't an about.json path")
        }
        guard SubredditListing.isSubredditName(subreddit) else {
            throw Decline(.unsupported, "\(name): \(subreddit) isn't a subreddit name")
        }
        if ["all", Popular.subreddit].contains(subreddit.lowercased()) {
            throw Decline(.unsupported, "\(name): r/\(subreddit.lowercased()) isn't a subreddit")
        }
        return subreddit
    }

    /// The `t5`, unless the node is one of the cases only legacy answers,
    /// with `community_icon` set to the 256 px `icon` when there is one.
    private static func render(_ node: JSONObject, icon: String?) throws -> JSONObject {
        if JSON.bool(node["isQuarantined"]) == true {
            throw Decline(.failed, "\(name): a quarantined subreddit hasn't been captured")
        }
        if JSON.string(node["type"]) == "PRIVATE", JSON.bool(node["isContributor"]) != true,
           JSON.isNull(node["modPermissions"]) {
            throw Decline(.failed, "\(name): a private subreddit the viewer can't see hasn't been captured")
        }
        do {
            var thing = try SubredditRenderer.thing(node)
            if let icon = icon, var data = JSON.object(thing["data"]) {
                // As sent: the query carries Reddit's signature.
                data["community_icon"] = icon
                thing["data"] = data
            }
            return thing
        } catch let error as SubredditRenderer.Failure {
            throw Decline(.failed, "\(name): \(error.reason)")
        }
    }
}
