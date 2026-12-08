// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// `GET /r/<sub>/about.json`: a subreddit's details
/// (`spec/endpoints/subreddit-about.md`).
///
/// 1. A `SubredditsForNames` node fresh in the store (10 minutes) is rendered
///    at once.
/// 2. Otherwise one `SubredditsForNames` call with `names: ["<sub>"]`; its
///    node is stored under the subreddit's lowercased name and rendered as a
///    whole `t5` (`SubredditRenderer`).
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

    private static let callKey = "about"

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
        let stored = store.fresh(.subreddits, account: request.account, key: subreddit.lowercased(), now: request.now)
        if let node = JSON.object(stored) {
            return .reply(status: 200, body: try render(node))
        }
        return .calls([PlannedCall(key: callKey, operation: Operations.subredditsForNames,
                                   variables: ["names": [subreddit]])], state: [:])
    }

    static func resume(_ request: LegacyRequest, store: Store, state: JSONObject,
                       results: [String: Any]) throws -> EndpointResult {
        let subreddit = try requestedName(request)
        guard let nodes = JSON.array(results[callKey]) else {
            throw Decline(.failed, "SubredditsForNames: subredditsInfoByNames isn't a list")
        }
        // Reddit treats names without regard to case; nodes for other names are ignored.
        let wanted = subreddit.lowercased()
        guard let node = nodes.compactMap(JSON.object).first(where: {
            JSON.string($0["name"])?.lowercased() == wanted
        }) else {
            throw Decline(.failed, "SubredditsForNames has no subreddit for \(subreddit)")
        }
        let body = try render(node)
        store.put(.subreddits, account: request.account, key: wanted, value: node, now: request.now)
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

    /// The `t5`, unless the node is one of the cases only legacy answers.
    private static func render(_ node: JSONObject) throws -> JSONObject {
        if JSON.bool(node["isQuarantined"]) == true {
            throw Decline(.failed, "\(name): a quarantined subreddit hasn't been captured")
        }
        if JSON.string(node["type"]) == "PRIVATE", JSON.bool(node["isContributor"]) != true,
           JSON.isNull(node["modPermissions"]) {
            throw Decline(.failed, "\(name): a private subreddit the viewer can't see hasn't been captured")
        }
        do {
            return try SubredditRenderer.thing(node)
        } catch let error as SubredditRenderer.Failure {
            throw Decline(.failed, "\(name): \(error.reason)")
        }
    }
}
