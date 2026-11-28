// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// `GET /api/info.json?id=…`: posts or subreddits by fullname
/// (`spec/endpoints/api-info.md`).
///
/// Posts (`t3_`):
/// 1. Posts fresh in the store are rendered at once.
/// 2. The rest go in one `FeedPostDetailsByIds` batch (at most 100 IDs).
/// 3. IDs the batch leaves out (or answers with `null`) are fetched with
///    `PostInfoById`, at most 5; the rest are left out, as are IDs whose
///    `postInfoById` is null.
///
/// Subreddits (`t5_`): one `SubredditsInfoByIds` call for every ID, no store,
/// each subreddit rendered as a partial `t5`. A null node, or a requested ID
/// the reply leaves out, declines the whole request (`unsupported`).
///
/// The reply lists the things in request order. Comment IDs, other kinds and
/// requests mixing kinds decline.
enum APIInfo: Endpoint {
    static let name = "api-info"

    /// Legacy's own limit, and the most one batch carries.
    static let maxIDs = 100
    /// The most `PostInfoById` lookups for IDs a batch left out.
    static let maxLookups = 5

    static func handles(method: String, path: String) -> Bool {
        method == "GET" && path == "/api/info.json"
    }

    // State keys.
    private static let idsKey = "ids"
    private static let renderedKey = "rendered"
    private static let phaseKey = "phase"
    private static let batchKey = "batch"
    private static let subredditsKey = "subreddits"

    static func start(_ request: LegacyRequest, store: Store) throws -> EndpointResult {
        try checkQuery(request.query)
        let ids = try requestedIDs(request.query["id"])
        if ids.first?.hasPrefix("t5_") == true {
            let state: JSONObject = [idsKey: ids, renderedKey: JSONObject(), phaseKey: subredditsKey]
            return .calls([PlannedCall(key: subredditsKey, operation: Operations.subredditsInfoByIds,
                                       variables: ["ids": ids])], state: state)
        }
        var rendered: JSONObject = [:]
        var missing: [String] = []
        for id in ids {
            if let node = store.fresh(.posts, account: request.account, key: id, now: request.now) as? JSONObject {
                rendered[id] = try render(node, request: request, store: store)
            } else {
                missing.append(id)
            }
        }
        if missing.isEmpty { return reply(ids: ids, rendered: rendered) }

        let state: JSONObject = [idsKey: ids, renderedKey: rendered, phaseKey: batchKey]
        return .calls([PlannedCall(key: batchKey, operation: Operations.feedPostDetailsByIds,
                                   variables: ["ids": missing])], state: state)
    }

    static func resume(_ request: LegacyRequest, store: Store, state: JSONObject,
                       results: [String: Any]) throws -> EndpointResult {
        guard let ids = state[idsKey] as? [String], var rendered = JSON.object(state[renderedKey]),
              let phase = JSON.string(state[phaseKey])
        else { throw Decline(.failed, "api-info: malformed state") }

        if phase == subredditsKey {
            guard let nodes = JSON.array(results[subredditsKey]) else {
                throw Decline(.failed, "SubredditsInfoByIds: subredditsInfoByIds isn't a list")
            }
            // A null node may be a profile (`u_…`), which legacy answers, or a
            // subreddit that doesn't exist, which legacy leaves out. Houston
            // can't tell them apart, so the whole batch goes to legacy.
            if nodes.contains(where: { $0 is NSNull }) {
                throw Decline(.unsupported, "SubredditsInfoByIds answered a subreddit with null")
            }
            let wanted = Set(ids)
            for node in nodes {
                guard let node = JSON.object(node) else {
                    throw Decline(.failed, "SubredditsInfoByIds: a node isn't an object")
                }
                let child: JSONObject
                do {
                    child = try SubredditInfoRenderer.thing(node)
                } catch let error as SubredditInfoRenderer.Failure {
                    throw Decline(.failed, "api-info: \(error.reason)")
                }
                // Nodes for IDs nobody asked for are ignored.
                if let id = JSON.string(node["id"]), wanted.contains(id), rendered[id] == nil { rendered[id] = child }
            }
            // Fewer subreddits than IDs sent: as for a null, legacy may answer the rest.
            if let missing = ids.first(where: { rendered[$0] == nil }) {
                throw Decline(.unsupported, "SubredditsInfoByIds left out \(missing)")
            }
            return reply(ids: ids, rendered: rendered)
        }

        if phase == batchKey {
            guard let nodes = JSON.array(results[batchKey]) else {
                throw Decline(.failed, "FeedPostDetailsByIds: postsInfoByIds isn't a list")
            }
            for node in nodes {
                // A null element counts as a missing ID.
                guard let node = JSON.object(node) else { continue }
                try accept(node, request: request, store: store, into: &rendered)
            }
            let missing = ids.filter { rendered[$0] == nil }
            if missing.isEmpty { return reply(ids: ids, rendered: rendered) }

            let lookups = missing.prefix(maxLookups).map { id in
                PlannedCall(key: id, operation: Operations.postInfoById, variables: ["id": id])
            }
            var next = state
            next[renderedKey] = rendered
            next[phaseKey] = "lookups"
            return .calls(Array(lookups), state: next)
        }

        for (_, root) in results {
            // A null `postInfoById` leaves the ID out of the reply.
            guard let node = JSON.object(root) else { continue }
            try accept(node, request: request, store: store, into: &rendered)
        }
        return reply(ids: ids, rendered: rendered)
    }

    /// Stores and renders a post node, if it's one of the requested IDs.
    private static func accept(_ node: JSONObject, request: LegacyRequest, store: Store,
                               into rendered: inout JSONObject) throws {
        guard let id = JSON.string(node["id"]) else {
            throw Decline(.failed, "api-info: a post node has no id")
        }
        let child = try render(node, request: request, store: store)
        store.put(.posts, account: request.account, key: id, value: node, now: request.now)
        rendered[id] = child
    }

    private static func render(_ node: JSONObject, request: LegacyRequest, store: Store) throws -> JSONObject {
        do {
            return try PostRenderer(store: store, account: request.account, now: request.now).thing(node)
        } catch let error as PostRenderer.Failure {
            throw Decline(.failed, "api-info: \(error.reason)")
        }
    }

    private static func reply(ids: [String], rendered: JSONObject) -> EndpointResult {
        let children = ids.compactMap { rendered[$0] }
        return .reply(status: 200, body: [
            "kind": "Listing",
            "data": [
                "after": NSNull(),
                "before": NSNull(),
                "dist": children.count,
                "modhash": "",
                "geo_filter": "",
                "children": children,
            ] as JSONObject,
        ] as JSONObject)
    }

    /// Lookups other than by ID, which this endpoint doesn't cover.
    static let otherLookups = ["sr_name", "url"]
    /// The parameters an ID lookup may carry besides `id`.
    static let idLookupExtras: Set<String> = ["raw_json", "api_type"]

    /// Declines `unsupported` for a subreddit (`sr_name`) or URL (`url`)
    /// lookup, with or without `id`, and for a request without IDs that
    /// carries any parameter besides `id`, `raw_json` and `api_type`: it may
    /// be another lookup, so only a bare one gets the empty listing.
    static func checkQuery(_ query: [String: String]) throws {
        if let key = otherLookups.first(where: { query[$0] != nil }) {
            throw Decline(.unsupported, "api-info: \(key) lookups aren't covered")
        }
        if (query["id"] ?? "").isEmpty,
           let key = query.keys.sorted().first(where: { $0 != "id" && !idLookupExtras.contains($0) }) {
            throw Decline(.unsupported, "api-info: \(key) without id isn't covered")
        }
    }

    /// The kinds of fullname answered here.
    static let answeredKinds = ["t3_", "t5_"]

    /// The `id` parameter as a list of fullnames, duplicates removed (first
    /// position kept), all posts or all subreddits. Declines `unsupported` for
    /// more than 100 IDs, for a request mixing kinds, and for anything that
    /// isn't `t3_` or `t5_` followed by lowercase base 36, including comment
    /// (`t1_`) IDs and an empty entry such as a trailing comma.
    static func requestedIDs(_ parameter: String?) throws -> [String] {
        guard let parameter = parameter, !parameter.isEmpty else { return [] }
        var seen = Set<String>()
        var ids: [String] = []
        var kind: String?
        for part in parameter.split(separator: ",", omittingEmptySubsequences: false) {
            let id = String(part)
            guard let idKind = answeredKinds.first(where: { isPlainID(id, kind: $0) }) else {
                throw Decline(.unsupported, "api-info: \(id.isEmpty ? "an empty ID" : "\(id)") isn't a plain t3_ or t5_ ID")
            }
            if let kind = kind, kind != idKind {
                throw Decline(.unsupported, "api-info: \(kind) and \(idKind) IDs in one request")
            }
            kind = idKind
            if seen.insert(id).inserted { ids.append(id) }
        }
        guard ids.count <= maxIDs else {
            throw Decline(.unsupported, "api-info: \(ids.count) IDs, more than \(maxIDs)")
        }
        return ids
    }

    /// `kind` (`t3_`, `t5_`) followed by lowercase base 36.
    static func isPlainID(_ id: String, kind: String) -> Bool {
        guard id.hasPrefix(kind) else { return false }
        let rest = id.utf8.dropFirst(3)
        return !rest.isEmpty && rest.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) }
    }
}
