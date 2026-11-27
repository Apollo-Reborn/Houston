// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A persisted GraphQL operation: its name, its query hash, and the variables
/// every request of it sends (copied from the fixture request the endpoint
/// spec names). Endpoints set the variables that change per request.
struct GraphQLOperation {
    let name: String
    let hash: String
    let baseVariables: JSONObject
    /// The key under `data` that holds the operation's result.
    let root: String

    /// The JSON body of `spec/transport.md` "The request".
    func body(setting variables: JSONObject) -> JSONObject {
        var merged = baseVariables
        for (key, value) in variables { merged[key] = value }
        return [
            "operationName": name,
            "variables": merged,
            "extensions": ["persistedQuery": ["version": 1, "sha256Hash": hash]],
        ]
    }
}

/// How requests go over the wire (`spec/transport.md`).
enum Transport {
    /// Houston always emits this host; switching to `cf.gql-fed.reddit.com`
    /// is the tweak's business.
    static let host = "gql-fed.reddit.com"
    static let path = "/"
    static let method = "POST"
    /// Houston emits only these; the tweak adds the token and `user-agent`.
    static let headers: [String: String] = [
        "content-type": "application/json",
        "accept": "application/json",
    ]

    /// What one step's reply means.
    enum Outcome {
        /// HTTP 200 with `data` holding the root and no `errors`. The value is
        /// the root, `NSNull` when it's null.
        case success(Any)
        /// HTTP 401: send the step again with a new token (once).
        case unauthorized
        /// Anything that declines the request.
        case decline(Decline)
    }

    /// Classifies a reply per the "Replies and failures" table.
    static func classify(status: Int, headers: [String: String], body: Data, operation: GraphQLOperation) -> Outcome {
        switch status {
        case 200:
            break
        case 401:
            return .unauthorized
        case 429:
            return .decline(Decline(.rateLimited, "\(operation.name): HTTP 429"))
        case 0:
            return .decline(Decline(.failed, "\(operation.name): no HTTP reply"))
        default:
            return .decline(Decline(.failed, "\(operation.name): HTTP \(status)"))
        }

        if let contentType = headers["content-type"]?.lowercased(), !contentType.contains("json") {
            return .decline(Decline(.failed, "\(operation.name): reply isn't JSON (\(contentType))"))
        }
        guard let document = JSON.object(JSON.parse(body)) else {
            return .decline(Decline(.failed, "\(operation.name): reply isn't a JSON object"))
        }

        if let errors = document["errors"], !JSON.isNull(errors) {
            let list = JSON.array(errors) ?? [errors]
            if !list.isEmpty {
                if list.contains(where: isPersistedQueryNotFound) {
                    return .decline(Decline(.staleHash, "\(operation.name): PersistedQueryNotFound"))
                }
                let message = list.compactMap { JSON.string(JSON.path($0, "message")) }.first ?? "errors"
                return .decline(Decline(.failed, "\(operation.name): \(message)"))
            }
        }

        guard let data = JSON.object(document["data"]) else {
            return .decline(Decline(.failed, "\(operation.name): reply has no data"))
        }
        guard let root = data[operation.root] else {
            return .decline(Decline(.failed, "\(operation.name): reply has no \(operation.root)"))
        }
        return .success(root)
    }

    /// `PersistedQueryNotFound` or `PERSISTED_QUERY_NOT_FOUND` as the message or
    /// `extensions.code`, or a message saying the persisted query is unknown
    /// (`spec/transport.md` "Failures").
    private static func isPersistedQueryNotFound(_ error: Any) -> Bool {
        let code = JSON.string(JSON.path(error, "extensions", "code")) ?? ""
        let message = JSON.string(JSON.path(error, "message")) ?? ""
        let names: Set<String> = ["PersistedQueryNotFound", "PERSISTED_QUERY_NOT_FOUND"]
        if names.contains(code) || names.contains(message) { return true }
        let lowered = message.lowercased()
        return lowered.contains("persisted query")
            && (lowered.contains("not found") || lowered.contains("unknown"))
    }
}
