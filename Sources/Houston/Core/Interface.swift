// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The `code` of a `decline` output (`spec/README.md` "Decline codes").
enum DeclineCode: String {
    case unsupported
    case staleHash = "stale-hash"
    case rateLimited = "rate-limited"
    case notFound = "not-found"
    case failed
}

/// A `decline`: Houston gives no answer and the tweak's next route answers.
struct Decline: Error, Equatable {
    var code: DeclineCode
    var reason: String

    init(_ code: DeclineCode, _ reason: String) {
        self.code = code
        self.reason = reason
    }
}

/// One round's input, read from the entry point's dictionary
/// (`spec/README.md` "Interface", "Input").
struct RoundInput {
    struct Response {
        var status: Int
        var headers: [String: String]
        var body: Data
    }

    var account: String
    var username: String
    var method: String
    var path: String
    var query: [String: String]
    var form: [String: String]
    var now: TimeInterval
    var state: Data?
    /// By step `id`.
    var responses: [String: Response]?

    /// The legacy request this round belongs to.
    var request: LegacyRequest {
        LegacyRequest(account: account, username: username, method: method, path: path, query: query,
                      form: form, now: now)
    }

    /// Reads the input dictionary. Missing optional keys get their empty
    /// values; a missing `account`, `method` or `path`, or a value of the wrong
    /// type, is a `failed` decline.
    static func read(_ input: NSDictionary) throws -> RoundInput {
        func string(_ key: String, required: Bool) throws -> String {
            switch input[key] {
            case let value as String: return value
            case nil where !required: return ""
            default: throw Decline(.failed, "input: \(key) is missing or isn't a string")
            }
        }
        func strings(_ key: String) throws -> [String: String] {
            guard let raw = input[key] else { return [:] }
            guard let dictionary = raw as? [String: String] else {
                throw Decline(.failed, "input: \(key) isn't a dictionary of strings")
            }
            return dictionary
        }

        let now: TimeInterval
        switch input["now"] {
        case let number as NSNumber: now = number.doubleValue
        case nil: now = Date().timeIntervalSince1970
        default: throw Decline(.failed, "input: now isn't a number")
        }

        var state: Data?
        if let raw = input["state"] {
            guard let data = raw as? Data else { throw Decline(.failed, "input: state isn't data") }
            state = data
        }

        var responses: [String: Response]?
        if let raw = input["responses"] {
            guard let list = raw as? [Any] else { throw Decline(.failed, "input: responses isn't an array") }
            var byID: [String: Response] = [:]
            for item in list {
                guard let entry = item as? [String: Any], let id = entry["id"] as? String else {
                    throw Decline(.failed, "input: a response has no id")
                }
                // Absent values default (no reply: status 0); a value of the
                // wrong type is a tweak bug.
                let status: Int
                switch entry["status"] {
                case let number as NSNumber: status = number.intValue
                case nil: status = 0
                default: throw Decline(.failed, "input: response \(id) has a status that isn't a number")
                }
                var headers: [String: String] = [:]
                if let raw = entry["headers"] {
                    guard let dictionary = raw as? [String: String] else {
                        throw Decline(.failed, "input: response \(id) has headers that aren't strings")
                    }
                    for (key, value) in dictionary { headers[key.lowercased()] = value }
                }
                let body: Data
                switch entry["body"] {
                case let data as Data: body = data
                case nil: body = Data()
                default: throw Decline(.failed, "input: response \(id) has a body that isn't data")
                }
                byID[id] = Response(status: status, headers: headers, body: body)
            }
            responses = byID
        }

        return RoundInput(
            account: try string("account", required: true),
            username: try string("username", required: false),
            method: try string("method", required: true).uppercased(),
            path: try string("path", required: true),
            query: try strings("query"),
            form: try strings("form"),
            now: now,
            state: state,
            responses: responses)
    }
}

/// A legacy request as an endpoint sees it.
struct LegacyRequest {
    var account: String
    var username: String
    var method: String
    var path: String
    var query: [String: String]
    var form: [String: String]
    var now: TimeInterval
}

/// A GraphQL call an endpoint asks for. `key` names it within the request,
/// so the endpoint can find its result; the engine assigns the step `id`.
struct PlannedCall {
    var key: String
    var operation: GraphQLOperation
    var variables: JSONObject
    /// True for a call whose failure the endpoint's spec names a safe partial
    /// reply for (`spec/transport.md` "Replies and failures", "Exceptions"):
    /// when it fails, the request isn't declined, and `resume` gets `results`
    /// without this call's key. A 401 is still retried once first.
    var optional = false
}

/// What an endpoint does next.
enum EndpointResult {
    /// Make these calls, then resume with their results and this state.
    case calls([PlannedCall], state: JSONObject)
    /// Answer Apollo with this JSON document.
    case reply(status: Int, body: Any)
    case decline(Decline)
}

/// One legacy endpoint: its planner and renderer.
protocol Endpoint {
    /// A stable name, recorded in `state`.
    static var name: String { get }
    /// Whether this endpoint answers `method` and `path`. Fixed path segments
    /// match case-sensitively.
    static func handles(method: String, path: String) -> Bool
    /// Round 1.
    static func start(_ request: LegacyRequest, store: Store) throws -> EndpointResult
    /// A later round. `results` holds the root of every call of the last
    /// `.calls`, by `PlannedCall.key` (`NSNull` for a null root).
    static func resume(_ request: LegacyRequest, store: Store, state: JSONObject,
                       results: [String: Any]) throws -> EndpointResult
}

/// One round's output (`spec/README.md` "Interface", "Output").
enum RoundOutput {
    struct Step {
        var id: String
        var body: Data
        var retry: Bool
    }

    case steps([Step], state: Data)
    case reply(status: Int, body: Data)
    case decline(Decline)

    var dictionary: NSDictionary {
        switch self {
        case let .steps(steps, state):
            let list: [NSDictionary] = steps.map { step in
                var entry: [String: Any] = [
                    "id": step.id,
                    "host": Transport.host,
                    "path": Transport.path,
                    "method": Transport.method,
                    "headers": Transport.headers,
                    "body": step.body,
                ]
                if step.retry { entry["retry"] = "new-token" }
                return entry as NSDictionary
            }
            return ["kind": "steps", "steps": list, "state": state]
        case let .reply(status, body):
            return ["kind": "reply", "status": NSNumber(value: status), "body": body]
        case let .decline(decline):
            return ["kind": "decline", "code": decline.code.rawValue, "reason": decline.reason]
        }
    }
}
