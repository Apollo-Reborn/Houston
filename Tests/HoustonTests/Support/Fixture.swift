// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// One fixture folder (`fixtures/<scenario>/<source>/`).
struct Fixture {
    /// A GraphQL call: its request file and its reply.
    struct Call {
        var operation: String
        var variables: [String: Any]
        var status: Int
        var headers: [String: String]
        var body: Any
        var bodyData: Data { try! JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed]) }
    }

    /// A legacy call: the request Apollo made and the reply it got.
    struct Legacy {
        var path: String
        var query: [String: String]
        var expected: Any
        /// False when the reply was fetched without `raw_json=1`, so its text
        /// is HTML-escaped and text fields can't be compared.
        var rawJSON: Bool
        var expectedFile: String
    }

    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Support
        .deletingLastPathComponent()  // HoustonTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // repository root
        .appendingPathComponent("fixtures")

    let name: String
    let calls: [Call]
    let legacy: [Legacy]

    init(_ name: String) throws {
        self.name = name
        let folder = Fixture.root.appendingPathComponent(name)
        func load(_ file: String) throws -> Any {
            try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(file)),
                                             options: [.fragmentsAllowed])
        }
        let meta = try XCTUnwrap(try load("meta.json") as? [String: Any])
        var calls: [Call] = []
        var legacy: [Legacy] = []
        for call in try XCTUnwrap(meta["calls"] as? [[String: Any]]) {
            if call["kind"] as? String == "graphql" {
                let request = try XCTUnwrap(try load(call["request"] as! String) as? [String: Any])
                let response = try XCTUnwrap(try load(call["response"] as! String) as? [String: Any])
                calls.append(Call(
                    operation: request["operationName"] as! String,
                    variables: request["variables"] as! [String: Any],
                    status: (response["status"] as? NSNumber)?.intValue ?? 0,
                    headers: (response["headers"] as? [String: String]) ?? [:],
                    body: response["body"] as Any))
            } else if call["kind"] as? String == "legacy" {
                let request = try XCTUnwrap(call["request"] as? [String: Any])
                var query: [String: String] = [:]
                for pair in ((request["query"] as? String) ?? "").split(separator: "&") {
                    let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                    let key = parts[0].removingPercentEncoding ?? parts[0]
                    let value = parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : ""
                    query[key] = value
                }
                let file = call["expected"] as! String
                legacy.append(Legacy(
                    path: request["path"] as! String, query: query, expected: try load(file),
                    rawJSON: (call["raw_json"] as? Bool) ?? true, expectedFile: file))
            }
        }
        self.calls = calls
        self.legacy = legacy
    }

    /// Every scenario/source folder whose name starts with `prefix`.
    static func folders(prefix: String) -> [String] {
        let fm = FileManager.default
        let scenarios = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        var names: [String] = []
        for scenario in scenarios.sorted() where scenario.hasPrefix(prefix) {
            let sources = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(scenario).path)) ?? []
            for source in sources.sorted()
            where fm.fileExists(atPath: root.appendingPathComponent("\(scenario)/\(source)/meta.json").path) {
                names.append("\(scenario)/\(source)")
            }
        }
        return names
    }

    /// The post nodes in this fixture's replies to `operation`, by fullname.
    func postNodes(_ operation: String) -> [String: [String: Any]] {
        var nodes: [String: [String: Any]] = [:]
        for call in calls where call.operation == operation {
            let data = (call.body as? [String: Any])?["data"] as? [String: Any]
            var found: [Any] = []
            if let list = data?["postsInfoByIds"] as? [Any] { found = list }
            if let one = data?["postInfoById"] { found.append(one) }
            for case let node as [String: Any] in found {
                if let id = node["id"] as? String, nodes[id] == nil { nodes[id] = node }
            }
        }
        return nodes
    }
}

/// A reply to one step, as the tweak would pass it back.
struct StepReply {
    var status: Int
    var headers: [String: String] = ["content-type": "application/json"]
    var body: Data

    static func json(_ object: Any, status: Int = 200) -> StepReply {
        StepReply(status: status, body: try! JSONSerialization.data(withJSONObject: object))
    }
}

/// A step as Houston emitted it, with its body parsed.
struct EmittedStep {
    var id: String
    var operation: String
    var variables: [String: Any]
    var retry: Bool
    var raw: NSDictionary
}

/// Drives the entry point round by round, as the tweak would.
struct Driver {
    var engine: Engine
    var account = "t2_account"
    var username = "houston_test_user"
    var now: TimeInterval = 1_800_000_000

    /// Every round's steps, in order.
    private(set) var rounds: [[EmittedStep]] = []

    init(store: Store = Store()) {
        engine = Engine(store: store)
    }

    func input(path: String, query: [String: String], method: String = "GET") -> [String: Any] {
        ["account": account, "username": username, "method": method, "path": path, "query": query,
         "now": NSNumber(value: now)]
    }

    /// Runs the request to its reply or decline, answering each step with
    /// `respond`. Fails the test past `maxRounds` rounds.
    mutating func run(path: String = "/api/info.json", query: [String: String], method: String = "GET",
                      maxRounds: Int = 20,
                      respond: (EmittedStep) throws -> StepReply) rethrows -> NSDictionary {
        rounds = []
        var request = input(path: path, query: query, method: method)
        for _ in 0..<maxRounds {
            let output = engine.run(request as NSDictionary).dictionary
            guard output["kind"] as? String == "steps" else { return output }
            let steps = (output["steps"] as! [NSDictionary]).map(Driver.parse)
            rounds.append(steps)
            var responses: [NSDictionary] = []
            for step in steps {
                let reply = try respond(step)
                responses.append(["id": step.id, "status": NSNumber(value: reply.status),
                                  "headers": reply.headers, "body": reply.body])
            }
            request["state"] = output["state"]
            request["responses"] = responses
        }
        XCTFail("no reply after \(maxRounds) rounds")
        return [:]
    }

    static func parse(_ step: NSDictionary) -> EmittedStep {
        let body = try! JSONSerialization.jsonObject(with: step["body"] as! Data) as! [String: Any]
        return EmittedStep(id: step["id"] as! String, operation: body["operationName"] as! String,
                           variables: body["variables"] as! [String: Any],
                           retry: step["retry"] as? String == "new-token", raw: step)
    }
}

extension NSDictionary {
    /// The JSON document of a `reply` output.
    var replyBody: Any? {
        (self["body"] as? Data).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    var kind: String? { self["kind"] as? String }
    var code: String? { self["code"] as? String }
}
