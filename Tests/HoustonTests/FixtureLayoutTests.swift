// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest

/// Checks that every fixture folder is complete: each call that `meta.json`
/// lists exists and parses as JSON. Renderer tests rely on this.
final class FixtureLayoutTests: XCTestCase {
    private var fixturesURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // HoustonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repository root
            .appendingPathComponent("fixtures")
    }

    func testEveryFixtureListsReadableCalls() throws {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: fixturesURL, includingPropertiesForKeys: nil) else {
            return XCTFail("No fixtures folder at \(fixturesURL.path)")
        }
        var folders = 0
        for case let url as URL in walker where url.lastPathComponent == "meta.json" {
            folders += 1
            let folder = url.deletingLastPathComponent()
            let meta = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                "\(url.path) isn't a JSON object")
            let calls = try XCTUnwrap(meta["calls"] as? [[String: Any]], "\(url.path) has no calls")
            XCTAssertFalse(calls.isEmpty, "\(url.path) lists no calls")
            for call in calls {
                for key in ["request", "response", "expected"] {
                    guard let name = call[key] as? String else { continue }
                    let file = folder.appendingPathComponent(name)
                    XCTAssertNoThrow(
                        try JSONSerialization.jsonObject(with: Data(contentsOf: file), options: [.fragmentsAllowed]),
                        "\(file.path) is missing or isn't JSON")
                }
            }
        }
        if folders == 0 { throw XCTSkip("No fixture folders yet") }
    }
}
