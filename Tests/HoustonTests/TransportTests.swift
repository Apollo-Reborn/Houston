// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

final class TransportTests: XCTestCase {
    /// Built requests match the fixture requests they're copied from, except
    /// the variables Houston sets.
    func testOperationsMatchTheirFixtureRequests() throws {
        let cases: [(GraphQLOperation, String, String)] = [
            (Operations.feedPostDetailsByIds, "api-info/ios-2026.46.0-2026-11-24", "ids"),
            (Operations.feedPostDetailsByIds, "api-info/replay-desktop-web", "ids"),
            (Operations.postInfoById, "api-info/replay-desktop-web", "id"),
            (Operations.postInfoById, "api-info/ios-2026.46.0-2026-11-24", "id"),
            (Operations.subredditsInfoByIds, "subreddit-lookup/replay-android-web", "ids"),
        ]
        for (operation, folder, variable) in cases {
            let fixture = try Fixture(folder)
            let captured = try XCTUnwrap(fixture.calls.first { $0.operation == operation.name })
            let body = operation.body(setting: [variable: captured.variables[variable]!])
            XCTAssertTrue(PostComparison.same(body["variables"], captured.variables), "\(operation.name) in \(folder)")
            XCTAssertEqual(body["operationName"] as? String, operation.name)
            let hash = (body["extensions"] as? [String: Any]).flatMap { $0["persistedQuery"] as? [String: Any] }
            XCTAssertEqual(hash?["sha256Hash"] as? String, operation.hash)
            XCTAssertEqual(hash?["version"] as? Int, 1)
        }
    }

    /// An operation taken from a request template has the template's hash.
    func testOperationsMatchTheirTemplates() throws {
        let catalog = Fixture.root.deletingLastPathComponent().appendingPathComponent("catalog/android-2026.46.0")
        for operation in [Operations.subredditsInfoByIds] {
            let url = catalog.appendingPathComponent("\(operation.name).request.json")
            let template = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            XCTAssertEqual(template["operationName"] as? String, operation.name)
            let hash = ((template["extensions"] as? [String: Any])?["persistedQuery"] as? [String: Any])?["sha256Hash"]
            XCTAssertEqual(hash as? String, operation.hash)
            XCTAssertEqual(Set((template["variables"] as? [String: Any] ?? [:]).keys), ["ids"])
        }
    }

    /// Every captured hash for these operations is the one Houston sends.
    func testHashesMatchEveryFixture() throws {
        let fm = FileManager.default
        let walker = try XCTUnwrap(fm.enumerator(at: Fixture.root, includingPropertiesForKeys: nil))
        var seen = 0
        for case let url as URL in walker where url.lastPathComponent.hasSuffix(".request.json") {
            guard let request = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                  let name = request["operationName"] as? String, let operation = Engine.operations[name]
            else { continue }
            let hash = ((request["extensions"] as? [String: Any])?["persistedQuery"] as? [String: Any])?["sha256Hash"]
            XCTAssertEqual(hash as? String, operation.hash, url.path)
            seen += 1
        }
        XCTAssertGreaterThan(seen, 20)
    }

    func testClassify() {
        let op = Operations.postInfoById
        func outcome(_ status: Int, _ body: String, _ headers: [String: String] = [:]) -> Transport.Outcome {
            Transport.classify(status: status, headers: headers, body: Data(body.utf8), operation: op)
        }
        if case let .success(root) = outcome(200, #"{"data":{"postInfoById":null}}"#) {
            XCTAssertTrue(root is NSNull)
        } else { XCTFail("a null root is a success") }
        if case .unauthorized = outcome(401, "") {} else { XCTFail("401") }
        if case let .decline(d) = outcome(200, #"{"data":{"postInfoById":{}},"errors":[]}"#) {
            XCTFail("an empty errors list isn't an error: \(d)")
        }
        if case let .decline(d) = outcome(200, #"{"data":{}}"#, ["content-type": "application/json; charset=utf-8"]) {
            XCTAssertEqual(d.code, .failed)
        } else { XCTFail("a missing root fails") }
    }
}

final class StoreTests: XCTestCase {
    func testCapDropsLeastRecentlyUsed() {
        let store = Store(caps: [.posts: 10])
        for index in 0..<10 { store.put(.posts, account: "a", key: "k\(index)", value: index, now: 0) }
        // Use k0 so it's the most recent.
        XCTAssertNotNil(store.fresh(.posts, account: "a", key: "k0", now: 1))
        store.put(.posts, account: "b", key: "k10", value: 10, now: 1)
        // Over the cap: evicts down to 90% (9), oldest-used first.
        XCTAssertEqual(store.count(.posts), 9)
        XCTAssertNotNil(store.fresh(.posts, account: "a", key: "k0", now: 1))
        XCTAssertNotNil(store.fresh(.posts, account: "b", key: "k10", now: 1))
        XCTAssertNil(store.fresh(.posts, account: "a", key: "k1", now: 1))
        XCTAssertNil(store.fresh(.posts, account: "a", key: "k2", now: 1))
    }

    func testLifetimeAndAccounts() {
        let store = Store()
        store.put(.posts, account: "a", key: "t3_x", value: 1, now: 100)
        XCTAssertNotNil(store.fresh(.posts, account: "a", key: "t3_x", now: 129.9))
        XCTAssertNil(store.fresh(.posts, account: "b", key: "t3_x", now: 101))
        XCTAssertNil(store.fresh(.posts, account: "a", key: "t3_x", now: 130))
        XCTAssertEqual(store.count(.posts), 0, "a stale entry is removed when read")
    }

    func testClearAccount() {
        let store = Store()
        store.put(.posts, account: "a", key: "t3_x", value: 1, now: 0)
        store.put(.posts, account: "b", key: "t3_x", value: 1, now: 0)
        store.clear(account: "a")
        XCTAssertNil(store.fresh(.posts, account: "a", key: "t3_x", now: 1))
        XCTAssertNotNil(store.fresh(.posts, account: "b", key: "t3_x", now: 1))
    }
}
