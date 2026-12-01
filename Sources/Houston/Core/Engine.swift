// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Runs one round of a legacy request: routes it to its endpoint, reads the
/// last round's replies, retries 401s, and enforces the round cap
/// (`spec/README.md` "Interface").
///
/// Everything a request needs between rounds travels in `state` (JSON, opaque
/// to the tweak):
///
/// - `endpoint`: the endpoint's name;
/// - `round`: how many rounds of steps have gone out;
/// - `calls`: the last round's calls, each with its step `id`, the endpoint's
///   `key`, the operation name, the body, whether it has been retried, and
///   whether the endpoint tolerates its failure (`optional`);
/// - `results`: roots already received for calls whose siblings are being
///   retried after a 401;
/// - `endpointState`: the endpoint's own state.
struct Engine {
    /// The most rounds of steps a request may take (`spec/README.md` "Rounds").
    static let maxRounds = 8

    static let endpoints: [Endpoint.Type] = [APIInfo.self, Comments.self, MoreChildren.self] + feedEndpoints

    static let operations: [String: GraphQLOperation] = Dictionary(
        uniqueKeysWithValues: ([Operations.feedPostDetailsByIds, Operations.postInfoById, Operations.subredditsInfoByIds,
                                Operations.postComments] + feedOperations).map { ($0.name, $0) })

    let store: Store

    func run(_ input: NSDictionary) -> RoundOutput {
        do {
            return try run(RoundInput.read(input))
        } catch let decline as Decline {
            return .decline(decline)
        } catch {
            return .decline(Decline(.failed, "\(error)"))
        }
    }

    func run(_ input: RoundInput) throws -> RoundOutput {
        let request = input.request
        guard let endpoint = Engine.endpoints.first(where: { $0.handles(method: request.method, path: request.path) })
        else {
            return .decline(Decline(.unsupported, "\(request.method) \(request.path) isn't handled"))
        }

        guard let stateData = input.state else {
            return try finish(endpoint.start(request, store: store), endpoint: endpoint, round: 0)
        }

        let state = try RequestState(stateData)
        guard state.endpoint == endpoint.name else {
            throw Decline(.failed, "state belongs to \(state.endpoint), not \(endpoint.name)")
        }
        guard let responses = input.responses else { throw Decline(.failed, "a later round has no responses") }

        var results = state.results
        var retries: [RequestState.Call] = []
        var declines: [Decline] = []
        for call in state.calls {
            guard let operation = Engine.operations[call.operation] else {
                throw Decline(.failed, "state names an unknown operation \(call.operation)")
            }
            guard let response = responses[call.id] else {
                // A step without a response counts as failed.
                if call.optional { continue }
                throw Decline(.failed, "no response for step \(call.id)")
            }
            switch Transport.classify(status: response.status, headers: response.headers, body: response.body,
                                      operation: operation) {
            case let .success(root):
                results[call.key] = root
            case .unauthorized where call.retried && call.optional, .decline where call.optional:
                // A failure the endpoint tolerates (`PlannedCall.optional`):
                // its key stays out of `results`.
                break
            case .unauthorized where call.retried:
                declines.append(Decline(.failed, "\(operation.name): HTTP 401 after a new token"))
            case .unauthorized:
                var again = call
                again.retried = true
                retries.append(again)
            case let .decline(decline):
                declines.append(decline)
            }
        }

        if let decline = Engine.mostSerious(declines) { return .decline(decline) }

        if !retries.isEmpty {
            let round = state.round + 1
            guard round <= Engine.maxRounds else { return .decline(Engine.roundCapDecline) }
            var next = state
            next.round = round
            next.calls = retries
            next.results = results
            return .steps(retries.map { RoundOutput.Step(id: $0.id, body: JSON.encode($0.body), retry: true) },
                          state: next.encoded())
        }

        let result = try endpoint.resume(request, store: store, state: state.endpointState, results: results)
        return try finish(result, endpoint: endpoint, round: state.round)
    }

    /// Turns an endpoint's result into output, numbering new steps
    /// `"<round>-<n>"` from 1.
    private func finish(_ result: EndpointResult, endpoint: Endpoint.Type, round: Int) throws -> RoundOutput {
        switch result {
        case let .reply(status, body):
            return .reply(status: status, body: JSON.encode(body))
        case let .decline(decline):
            return .decline(decline)
        case let .calls(planned, endpointState):
            precondition(!planned.isEmpty, "an endpoint asked for no calls")
            let next = round + 1
            guard next <= Engine.maxRounds else { return .decline(Engine.roundCapDecline) }
            let calls = planned.enumerated().map { index, call in
                RequestState.Call(id: "\(next)-\(index + 1)", key: call.key, operation: call.operation.name,
                                  body: call.operation.body(setting: call.variables), retried: false,
                                  optional: call.optional)
            }
            let state = RequestState(endpoint: endpoint.name, round: next, calls: calls, results: [:],
                                     endpointState: endpointState)
            return .steps(calls.map { RoundOutput.Step(id: $0.id, body: JSON.encode($0.body), retry: false) },
                          state: state.encoded())
        }
    }

    static let roundCapDecline = Decline(.failed, "the request would need more than \(maxRounds) rounds")

    /// When several steps fail in one round, the decline the tweak must act on
    /// most: a 429 (it pauses GraphQL for the account), then a stale hash (it
    /// pauses the operation), then the rest.
    static func mostSerious(_ declines: [Decline]) -> Decline? {
        let order: [DeclineCode] = [.rateLimited, .staleHash, .notFound, .failed, .unsupported]
        return declines.min { order.firstIndex(of: $0.code)! < order.firstIndex(of: $1.code)! }
    }
}

/// The engine's `state`, as JSON.
struct RequestState {
    struct Call {
        var id: String
        var key: String
        var operation: String
        var body: JSONObject
        var retried: Bool
        /// `PlannedCall.optional`: a failure of this call doesn't decline the request.
        var optional = false
    }

    static let version = 1

    var endpoint: String
    var round: Int
    var calls: [Call]
    var results: [String: Any]
    var endpointState: JSONObject

    init(endpoint: String, round: Int, calls: [Call], results: [String: Any], endpointState: JSONObject) {
        self.endpoint = endpoint
        self.round = round
        self.calls = calls
        self.results = results
        self.endpointState = endpointState
    }

    init(_ data: Data) throws {
        guard let object = JSON.object(JSON.parse(data)),
              JSON.int(object["v"]) == RequestState.version,
              let endpoint = JSON.string(object["endpoint"]),
              let round = JSON.int(object["round"]),
              let rawCalls = JSON.array(object["calls"]),
              let endpointState = JSON.object(object["endpointState"])
        else { throw Decline(.failed, "state isn't Houston's") }
        var calls: [Call] = []
        for raw in rawCalls {
            guard let id = JSON.string(JSON.path(raw, "id")),
                  let key = JSON.string(JSON.path(raw, "key")),
                  let operation = JSON.string(JSON.path(raw, "operation")),
                  let body = JSON.object(JSON.path(raw, "body")),
                  let retried = JSON.bool(JSON.path(raw, "retried"))
            else { throw Decline(.failed, "state has a malformed call") }
            calls.append(Call(id: id, key: key, operation: operation, body: body, retried: retried,
                              optional: JSON.bool(JSON.path(raw, "optional")) ?? false))
        }
        self.init(endpoint: endpoint, round: round, calls: calls,
                  results: JSON.object(object["results"]) ?? [:], endpointState: endpointState)
    }

    func encoded() -> Data {
        JSON.encode([
            "v": RequestState.version,
            "endpoint": endpoint,
            "round": round,
            "calls": calls.map { ["id": $0.id, "key": $0.key, "operation": $0.operation, "body": $0.body,
                                  "retried": $0.retried, "optional": $0.optional] as JSONObject },
            "results": results,
            "endpointState": endpointState,
        ] as JSONObject)
    }
}
