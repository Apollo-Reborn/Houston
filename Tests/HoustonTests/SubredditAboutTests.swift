// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// Replays the fixtures' `SubredditsForNames` and
/// `FetchStructuredStyleAndWidgets` calls through `/r/<sub>/about.json` and
/// compares the reply with legacy's `about.json`, as
/// `spec/endpoints/subreddit-about.md` "Test notes" and the test rules in
/// `spec/things.md` "Subreddit" say.
final class SubredditAboutFixtureTests: XCTestCase {
    /// Compared exactly.
    static let exactFields = [
        "id", "name", "created_utc", "display_name", "url", "title", "public_description", "description",
        "submit_text", "over18", "subreddit_type", "user_is_subscriber", "user_is_contributor", "user_is_banned",
        "user_is_moderator", "user_sr_flair_enabled", "can_assign_user_flair", "user_flair_template_id",
        "submission_type", "allow_images", "allow_videos", "allow_videogifs", "icon_img", "key_color",
        "primary_color", "public_traffic", "is_enrolled_in_new_modmail", "banner_img", "banner_background_color",
    ]
    /// Every key Apollo's subreddit model reads (`spec/apollo-notes.md` "Key
    /// paths per model"), minus the five legacy leaves out, plus `name`.
    static let renderedFields: Set<String> = Set(exactFields + [
        "subscribers", "accounts_active", "is_crosspostable_subreddit", "community_icon", "header_img",
        "header_title", "submit_link_label", "submit_text_label", "description_html", "submit_text_html",
        "banner_background_image", "mobile_banner_image",
    ])
    static let absentFields = ["whitelist_status", "community_rules", "spam_comments", "spam_links", "spam_selfposts"]

    /// Runs the fixture's legacy `about.json` request. Returns the rendered
    /// `data`, legacy's `data` (when the fixture has the reply), the
    /// `SubredditsForNames` node and the style call's `styles.icon`.
    private func replay(_ name: String, path fallbackPath: String? = nil,
                        file: StaticString = #filePath, line: UInt = #line) throws
        -> (actual: [String: Any], expected: [String: Any]?, node: [String: Any], styleIcon: String?) {
        let captured = try FeedReplay(name)
        let legacy = captured.fixture.legacy.first { $0.path.hasSuffix("/about.json") }
        let path = try XCTUnwrap(legacy?.path ?? fallbackPath, file: file, line: line)
        var driver = Driver()
        let output = try driver.run(path: path, query: legacy?.query ?? ["raw_json": "1"], respond: captured.respond)
        XCTAssertEqual(output.kind, "reply", "\(name): \(output)", file: file, line: line)
        XCTAssertEqual(output["status"] as? NSNumber, 200, file: file, line: line)
        // One round of both calls.
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) },
                       [["SubredditsForNames", "FetchStructuredStyleAndWidgets"]], file: file, line: line)
        let sent = try XCTUnwrap(driver.rounds.first?.last, file: file, line: line)
        let capturedStyle = try XCTUnwrap(captured.calls("FetchStructuredStyleAndWidgets").first, file: file, line: line)
        XCTAssertTrue(PostComparison.same(sent.variables.merging(["name": capturedStyle.variables["name"]!]) { $1 },
                                          capturedStyle.variables),
                      "the style call's variables are the fixture's: \(sent.variables)", file: file, line: line)

        let body = try XCTUnwrap(output.replyBody as? [String: Any], file: file, line: line)
        XCTAssertEqual(body["kind"] as? String, "t5", file: file, line: line)
        XCTAssertEqual(Set(body.keys), ["kind", "data"], file: file, line: line)
        let actual = try XCTUnwrap(body["data"] as? [String: Any], file: file, line: line)
        XCTAssertEqual(Set(actual.keys), SubredditAboutFixtureTests.renderedFields, file: file, line: line)

        let call = try XCTUnwrap(captured.calls("SubredditsForNames").first, file: file, line: line)
        let nodes = ((call.body as? [String: Any])?["data"] as? [String: Any])?["subredditsInfoByNames"] as? [[String: Any]]
        let node = try XCTUnwrap(nodes?.first, file: file, line: line)
        // What legacy leaves out or the node has no source for.
        XCTAssertTrue(actual["description_html"] is NSNull, file: file, line: line)
        XCTAssertTrue(actual["submit_text_html"] is NSNull, file: file, line: line)
        for field in ["header_title", "submit_link_label", "submit_text_label"] {
            XCTAssertEqual(actual[field] as? String, "", field, file: file, line: line)
        }
        XCTAssertTrue(PostComparison.same(actual["accounts_active"], node["activeCount"]), file: file, line: line)
        // The icon is GraphQL's URL, query and all: the style call's 256 px
        // one, else the node's 64 px one.
        let style = ((capturedStyle.body as? [String: Any])?["data"] as? [String: Any])?["subredditInfoByName"]
        let styleIcon = ((style as? [String: Any])?["styles"] as? [String: Any])?["icon"] as? String
        let icon = styleIcon ?? (node["styles"] as? [String: Any])?["icon"] as? String ?? ""
        XCTAssertEqual(actual["community_icon"] as? String, icon, file: file, line: line)
        XCTAssertTrue(actual["header_img"] is NSNull, "header_img has no GraphQL source", file: file, line: line)
        return (actual, (legacy?.expected as? [String: Any])?["data"] as? [String: Any], node, styleIcon)
    }

    /// Field by field against legacy, with the spec's allowances.
    private func compare(_ actual: [String: Any], _ expected: [String: Any], at name: String,
                         file: StaticString = #filePath, line: UInt = #line) {
        for field in SubredditAboutFixtureTests.exactFields {
            XCTAssertTrue(PostComparison.same(actual[field], expected[field]),
                          "\(name) \(field): \(actual[field] ?? "<absent>") vs legacy \(expected[field] ?? "<absent>")",
                          file: file, line: line)
        }
        for field in SubredditAboutFixtureTests.absentFields {
            XCTAssertNil(expected[field], "\(name): legacy has \(field)", file: file, line: line)
            XCTAssertNil(actual[field], "\(name): \(field) rendered", file: file, line: line)
        }
        XCTAssertNil(expected["accounts_active"], "\(name): legacy leaves accounts_active out", file: file, line: line)

        // `subscribers` drifts between the two calls.
        let ours = (actual["subscribers"] as? NSNumber)?.doubleValue ?? -1
        let theirs = (expected["subscribers"] as? NSNumber)?.doubleValue ?? -2
        XCTAssertLessThanOrEqual(abs(ours - theirs), max(5, theirs * 0.01), "\(name) subscribers", file: file, line: line)
        XCTAssertTrue(actual["subscribers"] is Int, "\(name): subscribers is an integer", file: file, line: line)

        // Legacy's null counts as false.
        let crosspostable = expected["is_crosspostable_subreddit"] is NSNull ? false : expected["is_crosspostable_subreddit"]
        XCTAssertTrue(PostComparison.same(actual["is_crosspostable_subreddit"], crosspostable),
                      "\(name) is_crosspostable_subreddit", file: file, line: line)

        // The same image (at another size, or with another query): host and path.
        for field in ["community_icon", "banner_background_image", "mobile_banner_image"] {
            url(actual[field], expected[field], path: true, "\(name) \(field)", file, line)
        }
    }

    private func url(_ actual: Any?, _ expected: Any?, path: Bool, _ what: String, _ file: StaticString, _ line: UInt) {
        guard let e = expected as? String, let ec = URLComponents(string: e), ec.host != nil else {
            // Empty or null on legacy's side: the same on ours.
            XCTAssertTrue(PostComparison.same(actual, expected), "\(what): \(actual ?? "<absent>") vs legacy \(expected ?? "<absent>")",
                          file: file, line: line)
            return
        }
        let ac = (actual as? String).flatMap(URLComponents.init(string:))
        XCTAssertEqual(ac?.host, ec.host, what, file: file, line: line)
        if path { XCTAssertEqual(ac?.path, ec.path, what, file: file, line: line) }
    }

    /// The private test subreddit: a contributor with a flair template, no styles.
    func testSmallSubredditReplay() throws {
        let name = "subreddit-feed/replay-desktop-web"
        let (actual, expected, _, styleIcon) = try replay(name)
        compare(actual, try XCTUnwrap(expected), at: name)
        // The style call sends no icon, and the node has none either.
        XCTAssertNil(styleIcon)
        XCTAssertEqual(actual["community_icon"] as? String, "")
        XCTAssertEqual(actual["subreddit_type"] as? String, "private")
        XCTAssertEqual(actual["user_is_contributor"] as? Bool, true)
        XCTAssertNotNil(actual["user_flair_template_id"] as? String)
        for field in ["banner_img", "banner_background_image", "mobile_banner_image", "banner_background_color"] {
            XCTAssertEqual(actual[field] as? String, "", "no banner: \(field) is \"\", as legacy")
        }
        XCTAssertEqual(actual["allow_videos"] as? Bool, false)
        XCTAssertEqual(actual["allow_videogifs"] as? Bool, true, "GIFs follow images")
    }

    func testSmallSubredditIOS() throws {
        let name = "subreddit-feed/ios-2026.46.0-2026-11-24"
        let (actual, expected, _, _) = try replay(name)
        compare(actual, try XCTUnwrap(expected), at: name)
    }

    /// A large public subreddit with styles: icon, banner and colours.
    func testBusySubredditReplay() throws {
        let name = "subreddit-feed-sorts/replay-desktop-web"
        let (actual, expected, node, styleIcon) = try replay(name)
        compare(actual, try XCTUnwrap(expected), at: name)
        XCTAssertEqual(actual["submission_type"] as? String, "link")
        XCTAssertEqual(actual["banner_background_color"] as? String, "#0aa18f", "lowercased")
        XCTAssertEqual(actual["key_color"] as? String, "#ff66ac")
        XCTAssertEqual(actual["primary_color"] as? String, "#00a6a5")
        // GraphQL's subscriber count is a float; legacy's an integer.
        XCTAssertNotNil(node["subscribersCount"] as? Double)
        // The style call's 256 px icon, the same image as the node's 64 px one.
        let icon = try XCTUnwrap(actual["community_icon"] as? String)
        XCTAssertEqual(icon, styleIcon)
        XCTAssertTrue(icon.contains("?width=256&frame=1&auto=webp"), icon)
        let small = try XCTUnwrap(URLComponents(string: (node["styles"] as? [String: Any])?["icon"] as? String ?? ""))
        XCTAssertTrue(small.query?.contains("width=64") ?? false)
        XCTAssertEqual(URLComponents(string: icon)?.host, small.host)
        XCTAssertEqual(URLComponents(string: icon)?.path, small.path)
    }

    /// The iOS capture of the busy subreddit has no legacy reply; it renders
    /// from its own node.
    func testBusySubredditIOS() throws {
        let (actual, expected, node, styleIcon) = try replay("subreddit-feed-sorts/ios-2026.46.0-2026-11-24",
                                                             path: "/r/oddlysatisfying/about.json")
        XCTAssertNil(expected)
        XCTAssertNotNil(styleIcon)
        XCTAssertEqual(actual["display_name"] as? String, node["name"] as? String)
        XCTAssertEqual(actual["name"] as? String, node["id"] as? String)
        XCTAssertEqual(actual["subscribers"] as? Int, (node["subscribersCount"] as? NSNumber)?.intValue)
        XCTAssertEqual(actual["subreddit_type"] as? String, "public")
    }

    /// `SubredditsForNames` answers a profile's `u_<name>` with null
    /// (`subreddit-lookup-profile/replay-android-web`, call 03), where legacy
    /// has a `t5`: decline, so legacy answers.
    func testProfileSubredditDeclines() throws {
        let fixture = try Fixture("subreddit-lookup-profile/replay-android-web")
        let call = try XCTUnwrap(fixture.calls.first { $0.operation == "SubredditsForNames" })
        let names = try XCTUnwrap(call.variables["names"] as? [String])
        XCTAssertTrue(names.contains("u_houston_test_user"))
        var driver = Driver()
        let output = driver.run(path: "/r/u_houston_test_user/about.json", query: ["raw_json": "1"]) { step in
            guard step.operation == "SubredditsForNames" else { return .json(["data": ["subredditInfoByName": NSNull()]]) }
            XCTAssertEqual(step.variables["names"] as? [String], ["u_houston_test_user"])
            return StepReply(status: call.status, headers: call.headers, body: call.bodyData)
        }
        XCTAssertEqual(output.code, "failed", "\(output)")
        XCTAssertEqual(driver.rounds.count, 1)
    }

    /// A reply holding other subreddits too (`subreddit-lookup/replay-android-web`,
    /// call 03, three names): only the one asked for is rendered and stored.
    func testOtherSubredditsInTheReplyAreIgnored() throws {
        let fixture = try Fixture("subreddit-lookup/replay-android-web")
        let call = try XCTUnwrap(fixture.calls.first { $0.operation == "SubredditsForNames" })
        XCTAssertEqual((call.variables["names"] as? [String])?.count, 3)
        let store = Store()
        var driver = Driver(store: store)
        let output = driver.run(path: "/r/testsubreddit/about.json", query: [:]) { step in
            step.operation == "SubredditsForNames"
                ? StepReply(status: call.status, headers: call.headers, body: call.bodyData)
                : StepReply(status: 500, body: Data())
        }
        let data = (output.replyBody as? [String: Any])?["data"] as? [String: Any]
        XCTAssertEqual(data?["display_name"] as? String, "TestSubreddit", "Reddit's spelling, not the path's")
        XCTAssertEqual(store.count(.other), 1, "the node only: the style call failed")
    }

    /// The banner fields against legacy's `t5`s for the same subreddits
    /// (`subreddit-lookup/replay-android-web`: legacy's `/api/info.json`
    /// with `sr_name`, and call 03's `SubredditsForNames` nodes). One of them
    /// (ApolloReborn) has both new-style banners, one (oddlysatisfying) the
    /// old-style banner and a colour, one none.
    func testBannersMatchLegacy() throws {
        let fixture = try Fixture("subreddit-lookup/replay-android-web")
        let call = try XCTUnwrap(fixture.calls.first { $0.operation == "SubredditsForNames" })
        let nodes = try XCTUnwrap(((call.body as? [String: Any])?["data"] as? [String: Any])?["subredditsInfoByNames"]
            as? [[String: Any]])
        let legacy = try XCTUnwrap(fixture.legacy.first { $0.query["sr_name"] != nil })
        let children = (((legacy.expected as? [String: Any])?["data"] as? [String: Any])?["children"] as? [[String: Any]])
            ?? []
        var byName: [String: [String: Any]] = [:]
        for child in children {
            if let data = child["data"] as? [String: Any], let name = data["display_name"] as? String { byName[name] = data }
        }
        var compared = 0, withImages = 0
        for node in nodes {
            let name = try XCTUnwrap(node["name"] as? String)
            guard let expected = byName[name] else { continue }
            let actual = try XCTUnwrap(try SubredditRenderer.thing(node)["data"] as? [String: Any])
            for field in ["banner_img", "banner_background_color"] {
                XCTAssertTrue(PostComparison.same(actual[field], expected[field]),
                              "\(name) \(field): \(actual[field] ?? "<absent>") vs legacy \(expected[field] ?? "<absent>")")
            }
            for field in ["banner_background_image", "mobile_banner_image"] {
                url(actual[field], expected[field], path: true, "\(name) \(field)", #filePath, #line)
                if let value = actual[field] as? String, !value.isEmpty {
                    withImages += 1
                    XCTAssertEqual(value, (node["styles"] as? [String: Any])?[field == "mobile_banner_image"
                        ? "mobileBannerImage" : "bannerBackgroundImage"] as? String, "\(name) \(field) passed through")
                }
            }
            // Legacy's old-style header image has no GraphQL source.
            XCTAssertTrue(actual["header_img"] is NSNull, name)
            compared += 1
        }
        XCTAssertEqual(compared, 3)
        XCTAssertEqual(withImages, 2)
    }
}

/// The `/r/<sub>/about.json` planner: both calls, the icon's fallback, the
/// store, request forms, and the cases only legacy answers.
final class SubredditAboutPlannerTests: XCTestCase {
    private var node: [String: Any] = [:]
    /// The 256 px icon the style call sends in these tests.
    private let bigIcon = "https://styles.redditmedia.com/t5_x/styles/communityIcon_y.png?width=256&frame=1&auto=webp&s=z"

    override func setUpWithError() throws {
        let fixture = try Fixture("subreddit-feed-sorts/replay-desktop-web")
        let call = try XCTUnwrap(fixture.calls.first { $0.operation == "SubredditsForNames" })
        let nodes = ((call.body as? [String: Any])?["data"] as? [String: Any])?["subredditsInfoByNames"] as? [[String: Any]]
        node = try XCTUnwrap(nodes?.first)
        XCTAssertEqual(node["name"] as? String, "oddlysatisfying")
    }

    private func reply(_ nodes: [Any]) -> StepReply {
        .json(["data": ["subredditsInfoByNames": nodes]])
    }

    private func styleReply(icon: Any) -> StepReply {
        .json(["data": ["subredditInfoByName": ["__typename": "Subreddit", "styles": ["icon": icon]]]])
    }

    /// Answers `SubredditsForNames` with `nodes` and the style call with `style`.
    private func respond(_ nodes: [Any], style: StepReply? = nil) -> (EmittedStep) -> StepReply {
        { step in
            step.operation == "SubredditsForNames" ? self.reply(nodes) : (style ?? self.styleReply(icon: self.bigIcon))
        }
    }

    private var smallIcon: String { (node["styles"] as? [String: Any])?["icon"] as! String }

    private func communityIcon(_ output: NSDictionary) -> String? {
        ((output.replyBody as? [String: Any])?["data"] as? [String: Any])?["community_icon"] as? String
    }

    private func changed(_ changes: [String: Any]) -> [String: Any] {
        node.merging(changes) { $1 }
    }

    private let path = "/r/oddlysatisfying/about.json"

    /// One round of two calls; `community_icon` is the style call's, as sent.
    func testTwoCallsInOneRound() {
        var driver = Driver()
        let output = driver.run(path: "/r/OddlySatisfying/about.json", query: ["raw_json": "1", "api_type": "json"],
                                respond: respond([node]))
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(driver.rounds.count, 1)
        let steps = driver.rounds.first ?? []
        XCTAssertEqual(steps.map(\.operation), ["SubredditsForNames", "FetchStructuredStyleAndWidgets"])
        XCTAssertEqual(steps.map(\.id), ["1-1", "1-2"])
        XCTAssertEqual(steps.first?.variables["names"] as? [String], ["OddlySatisfying"], "as Apollo sent it")
        XCTAssertTrue(PostComparison.same(steps.last?.variables, [
            "name": "OddlySatisfying", "subredditIconSize": ["width": 256], "includeHeaderIcon": false,
            "headerIconSize": NSNull(),
        ] as [String: Any]), "\(steps.last?.variables ?? [:])")
        let body = output.replyBody as? [String: Any]
        XCTAssertEqual(body?["kind"] as? String, "t5")
        XCTAssertEqual((body?["data"] as? [String: Any])?["display_name"] as? String, "oddlysatisfying")
        XCTAssertEqual(communityIcon(output), bigIcon)
    }

    /// When the style call fails or sends no icon, `community_icon` is the
    /// node's 64 px one, nothing is stored for the icon, and the next
    /// request sends only the style call.
    func testIconFallsBackToTheNodes() {
        let failures: [(String, StepReply)] = [
            ("HTTP 500", StepReply(status: 500, body: Data())),
            ("HTTP 429", StepReply(status: 429, body: Data())),
            ("no reply", StepReply(status: 0, body: Data())),
            ("errors", .json(["data": ["subredditInfoByName": NSNull()], "errors": [["message": "boom"]]])),
            ("stale hash", .json(["errors": [["message": "PersistedQueryNotFound"]]])),
            ("null root", .json(["data": ["subredditInfoByName": NSNull()]])),
            ("no root", .json(["data": [:]])),
            ("null styles", .json(["data": ["subredditInfoByName": ["__typename": "Subreddit", "styles": NSNull()]]])),
            ("null icon", styleReply(icon: NSNull())),
            ("HTML", StepReply(status: 200, headers: ["content-type": "text/html"], body: Data("<html>".utf8))),
        ]
        for (what, style) in failures {
            let store = Store()
            var driver = Driver(store: store)
            let output = driver.run(path: path, query: [:], respond: respond([node], style: style))
            XCTAssertEqual(output.kind, "reply", "\(what): \(output)")
            XCTAssertEqual(output["status"] as? NSNumber, 200, what)
            XCTAssertEqual(communityIcon(output), smallIcon, what)
            XCTAssertEqual(store.count(.other), 1, "\(what): the node only")

            let again = driver.run(path: path, query: [:], respond: respond([node]))
            XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["FetchStructuredStyleAndWidgets"]], what)
            XCTAssertEqual(communityIcon(again), bigIcon, what)
        }

        // A 401 is retried once; a second 401 falls back too.
        var driver = Driver()
        let output = driver.run(path: path, query: [:], respond: respond([node], style: StepReply(status: 401, body: Data())))
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) },
                       [["SubredditsForNames", "FetchStructuredStyleAndWidgets"], ["FetchStructuredStyleAndWidgets"]])
        XCTAssertEqual(communityIcon(output), smallIcon)
    }

    /// A failed `SubredditsForNames` declines even when the style call worked.
    func testNamesCallFailureDeclines() {
        let cases: [(StepReply, String)] = [
            (StepReply(status: 500, body: Data()), "failed"),
            (StepReply(status: 429, body: Data()), "rate-limited"),
            (.json(["errors": [["message": "PersistedQueryNotFound"]]]), "stale-hash"),
        ]
        for (names, code) in cases {
            let store = Store()
            var driver = Driver(store: store)
            let output = driver.run(path: path, query: [:]) { step in
                step.operation == "SubredditsForNames" ? names : self.styleReply(icon: self.bigIcon)
            }
            XCTAssertEqual(output.code, code)
            XCTAssertEqual(store.count(.other), 0, "nothing is stored for a decline")
        }
    }

    /// The node and the icon are each fresh for 10 minutes, per account,
    /// under the lowercased name; each one fresh saves its call.
    func testStore() {
        let store = Store()
        var driver = Driver(store: store)
        var calls: [String] = []
        let answer = respond([node])
        let respond: (EmittedStep) -> StepReply = { step in calls.append(step.operation); return answer(step) }
        func operations(_ driver: inout Driver, _ path: String = "/r/oddlysatisfying/about.json") -> [String] {
            calls = []
            let output = driver.run(path: path, query: ["raw_json": "1"], respond: respond)
            XCTAssertEqual(output.kind, "reply", "\(output)")
            XCTAssertEqual(communityIcon(output), bigIcon)
            return calls
        }
        let both = ["SubredditsForNames", "FetchStructuredStyleAndWidgets"]
        XCTAssertEqual(operations(&driver), both)
        XCTAssertEqual(store.count(.other), 2, "the node and the icon")

        driver.now += 599
        XCTAssertEqual(operations(&driver, "/r/ODDLYSATISFYING/about.json"), [], "both fresh: no call")
        XCTAssertEqual(driver.rounds.count, 0, "answered on round 1, with no steps")

        // Another account never reads this one's entries.
        var other = Driver(store: store)
        other.account = "t2_other"
        other.now = driver.now
        XCTAssertEqual(operations(&other), both)

        driver.now += 2
        XCTAssertEqual(operations(&driver), both, "both stale past 10 minutes")

        // The node only: send only the style call.
        store.remove(.subredditIcons, account: driver.account, key: "oddlysatisfying")
        XCTAssertEqual(operations(&driver), ["FetchStructuredStyleAndWidgets"])
        // The icon only: send only `SubredditsForNames`.
        store.remove(.subreddits, account: driver.account, key: "oddlysatisfying")
        XCTAssertEqual(operations(&driver), ["SubredditsForNames"])
        XCTAssertEqual(operations(&driver), [])

        // The icon is stored with the node's ID, so forgetting the subreddit
        // by fullname drops both.
        store.forget([node["id"] as! String], account: driver.account)
        XCTAssertEqual(store.count(.other), 2, "the other account's two")
        XCTAssertEqual(operations(&driver), both)
        store.clear(account: driver.account)
        XCTAssertEqual(operations(&driver), both)
    }

    /// A stored node whose icon has expired keeps the node's lifetime: the
    /// node fetched at 0 and the icon at 300 both run their own 10 minutes.
    func testLifetimesAreSeparate() {
        let store = Store()
        var driver = Driver(store: store)
        _ = driver.run(path: path, query: [:], respond: respond([node], style: StepReply(status: 500, body: Data())))
        driver.now += 300
        _ = driver.run(path: path, query: [:], respond: respond([node]))
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["FetchStructuredStyleAndWidgets"]])
        driver.now += 301
        _ = driver.run(path: path, query: [:], respond: respond([node]))
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["SubredditsForNames"]], "node stale, icon fresh")
    }

    /// The stored node is the one the post renderer reads for a deleted
    /// post's `subreddit_type`: after `about.json` for the private test
    /// subreddit, the deleted post of `api-info-deleted-removed-video` gets
    /// legacy's `"private"` instead of the `"public"` default.
    func testAboutFillsTheStoreForDeletedPosts() throws {
        let about = try FeedReplay("subreddit-feed/replay-desktop-web")
        let posts = try Fixture("api-info-deleted-removed-video/replay-desktop-web")
        let deleted = try XCTUnwrap(posts.postNodes("PostInfoById").values.first {
            $0["__typename"] as? String == "DeletedSubredditPost"
        })
        let id = try XCTUnwrap(deleted["id"] as? String)
        let legacy = try XCTUnwrap(posts.legacy.first)
        let expected = FeedComparison.legacyPosts(posts, files: [legacy.expectedFile])
        XCTAssertEqual(expected[id]?["subreddit_type"] as? String, "private")

        func subredditType(_ driver: inout Driver) -> String? {
            let output = driver.run(path: "/api/info.json", query: ["id": id]) { step in
                step.operation == "FeedPostDetailsByIds"
                    ? .json(["data": ["postsInfoByIds": []]]) : .json(["data": ["postInfoById": deleted]])
            }
            return output.feedPosts.first?["subreddit_type"] as? String
        }
        var before = Driver()
        XCTAssertEqual(subredditType(&before), "public")

        var driver = Driver()
        _ = try driver.run(path: "/r/TestSubreddit/about.json", query: [:], respond: about.respond)
        XCTAssertEqual(subredditType(&driver), "private")
    }

    func testRepliesThatDecline() {
        let cases: [([Any], String)] = [
            // An unknown name.
            ([], "failed"),
            // What a profile's `u_<name>` gets, and maybe a banned subreddit.
            ([NSNull()], "failed"),
            // Only some other subreddit.
            ([changed(["name": "pics", "id": "t5_zzz"])], "failed"),
            ([changed(["isQuarantined": true])], "failed"),
            // Private, and the viewer isn't in it.
            ([changed(["type": "PRIVATE", "isContributor": false])], "failed"),
            ([changed(["type": "PRIVATE", "isContributor": NSNull()])], "failed"),
            // The API changed.
            ([changed(["__typename": "UnavailableSubreddit"])], "failed"),
            ([changed(["id": NSNull()])], "failed"),
            ([changed(["id": "t3_abc"])], "failed"),
        ]
        for (nodes, code) in cases {
            let store = Store()
            var driver = Driver(store: store)
            let output = driver.run(path: path, query: [:], respond: respond(nodes))
            XCTAssertEqual(output.kind, "decline", "\(nodes)")
            XCTAssertEqual(output.code, code, "\(nodes)")
            XCTAssertEqual(store.count(.other), 0, "nothing is stored for a decline")
        }

        let bodies: [(StepReply, String)] = [
            (.json(["data": ["subredditsInfoByNames": NSNull()]]), "failed"),
            (.json(["data": ["subredditsInfoByNames": ["name": "oddlysatisfying"]]]), "failed"),
            (.json(["data": [:]]), "failed"),
            (.json(["data": ["subredditsInfoByNames": [node]], "errors": [["message": "boom"]]]), "failed"),
            (.json(["errors": [["message": "PersistedQueryNotFound"]]]), "stale-hash"),
            (StepReply(status: 429, body: Data()), "rate-limited"),
            (StepReply(status: 500, body: Data()), "failed"),
        ]
        for (reply, code) in bodies {
            var driver = Driver()
            XCTAssertEqual(driver.run(path: path, query: [:]) { step in
                step.operation == "SubredditsForNames" ? reply : self.styleReply(icon: self.bigIcon)
            }.code, code)
        }
    }

    /// A private subreddit the viewer belongs to, as a contributor or a
    /// moderator, renders (the test subreddit is the captured case).
    func testPrivateSubredditTheViewerCanSee() {
        for change in [["type": "PRIVATE", "isContributor": true],
                       ["type": "PRIVATE", "isContributor": false, "modPermissions": ["isAllAllowed": true]]] as [[String: Any]] {
            var driver = Driver()
            let output = driver.run(path: path, query: [:], respond: respond([changed(change)]))
            let data = (output.replyBody as? [String: Any])?["data"] as? [String: Any]
            XCTAssertEqual(data?["subreddit_type"] as? String, "private", "\(change)")
            XCTAssertEqual(data?["user_is_moderator"] as? Bool, change["modPermissions"] != nil)
        }
    }

    /// A stored node gets the same checks as a fetched one, with or without
    /// a stored icon.
    func testStoredNodeIsCheckedToo() {
        let store = Store()
        var driver = Driver(store: store)
        store.put(.subreddits, account: driver.account, key: "oddlysatisfying", value: changed(["isQuarantined": true]),
                  now: driver.now)
        let styleOnly = driver.run(path: path, query: [:], respond: respond([]))
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["FetchStructuredStyleAndWidgets"]])
        XCTAssertEqual(styleOnly.code, "failed")
        XCTAssertEqual(store.count(.other), 1, "no icon stored for a decline")

        store.put(.subredditIcons, account: driver.account, key: "oddlysatisfying",
                  value: ["id": node["id"]!, "icon": bigIcon], now: driver.now)
        let output = driver.run(path: path, query: [:]) { _ in XCTFail("no call expected"); return .json([:]) }
        XCTAssertEqual(output.code, "failed")
    }

    func testNamesThatDecline() {
        for path in ["/r/all/about.json", "/r/ALL/about.json", "/r/popular/about.json", "/r/Popular/about.json",
                     "/r/pics+funny/about.json", "/r/u_some-user/about.json", "/r/pi cs/about.json"] {
            var driver = Driver()
            let output = driver.run(path: path, query: ["raw_json": "1"]) { _ in XCTFail("no call expected"); return .json([:]) }
            XCTAssertEqual(output.code, "unsupported", path)
        }
    }

    func testOtherPathsAndMethods() {
        for path in ["/r/pics/about", "/r/pics/about.json/", "/r/pics/about/rules.json", "/r/pics/about/moderators.json",
                     "/r//about.json", "/R/pics/about.json", "/r/pics/About.json", "/pics/about.json",
                     "/user/pics/about.json"] {
            XCTAssertFalse(SubredditAbout.handles(method: "GET", path: path), path)
            XCTAssertNil(SubredditAbout.subreddit(path), path)
        }
        XCTAssertEqual(SubredditAbout.subreddit("/r/pics/about.json"), "pics")
        XCTAssertFalse(SubredditAbout.handles(method: "POST", path: "/r/pics/about.json"))
        var driver = Driver()
        let output = driver.run(path: "/r/pics/about.json", query: [:], method: "POST") { _ in
            XCTFail("no call expected"); return .json([:])
        }
        XCTAssertEqual(output.code, "unsupported")
        XCTAssertEqual(driver.run(path: "/r/pics/about/rules.json", query: [:]) { _ in .json([:]) }.code, "unsupported")
    }

    func testRetriesOnceAfter401() {
        var driver = Driver()
        var calls = 0
        let output = driver.run(path: path, query: [:]) { step in
            guard step.operation == "SubredditsForNames" else { return self.styleReply(icon: self.bigIcon) }
            calls += 1
            return calls == 1 ? StepReply(status: 401, body: Data()) : self.reply([self.node])
        }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(driver.rounds.map { $0.map(\.retry) }, [[false, false], [true]])
        XCTAssertEqual(driver.rounds.last?.map(\.operation), ["SubredditsForNames"], "only the failed call again")
        XCTAssertEqual(communityIcon(output), bigIcon, "the style call's reply is kept across the retry")
    }
}

/// `SubredditRenderer`: the whole `t5` of `spec/things.md` "Subreddit".
final class SubredditRendererTests: XCTestCase {
    private func data(_ node: [String: Any]) throws -> [String: Any] {
        let thing = try SubredditRenderer.thing(node)
        XCTAssertEqual(thing["kind"] as? String, "t5")
        return try XCTUnwrap(thing["data"] as? [String: Any])
    }

    private let bare: [String: Any] = ["__typename": "Subreddit", "id": "t5_abc", "name": "Pics"]

    func testFullNode() throws {
        let rendered = try data([
            "__typename": "Subreddit", "id": "t5_abc", "name": "Pics", "path": "/r/Pics/",
            "createdAt": "2013-05-15T05:25:28.584000+0000", "title": "Pictures", "publicDescriptionText": "short",
            "description": ["markdown": "# sidebar"], "submitText": "be nice", "subscribersCount": 12787227.0,
            "activeCount": 42, "isNsfw": true, "type": "RESTRICTED", "isSubscribed": true, "isContributor": true,
            "isUserBanned": true, "modPermissions": ["isAllAllowed": true],
            "authorFlairSettings": ["isEnabled": true, "isSelfAssignable": true],
            "authorFlair": ["template": ["id": "d704a90e"]], "isCrosspostDestination": true,
            "allowedPostTypes": ["LINK", "IMAGE", "TEXT", "VIDEO"],
            "styles": ["icon": "https://styles.redditmedia.com/i.png?width=64&frame=1&auto=webp&s=abc",
                       "legacyIcon": ["url": "https://b.thumbs.redditmedia.com/l.png"],
                       "legacyBannerBackgroundImage": "https://b.thumbs.redditmedia.com/b.png",
                       "bannerBackgroundImage": "https://styles.redditmedia.com/bg.png?frame=1&auto=webp&s=def",
                       "mobileBannerImage": "https://styles.redditmedia.com/m.png?frame=1&auto=webp&s=ghi",
                       "bannerBackgroundColor": "#0AA18F",
                       "primaryColor": "#00A6A5", "legacyPrimaryColor": "#FF66AC"],
        ])
        let expected: [String: Any] = [
            "id": "abc", "name": "t5_abc", "display_name": "Pics", "url": "/r/Pics/", "created_utc": 1_368_595_528.0,
            "title": "Pictures", "public_description": "short", "description": "# sidebar", "submit_text": "be nice",
            "description_html": NSNull(), "submit_text_html": NSNull(), "subscribers": 12_787_227,
            "accounts_active": 42, "over18": true, "subreddit_type": "restricted", "user_is_subscriber": true,
            "user_is_contributor": true, "user_is_banned": true, "user_is_moderator": true,
            "user_sr_flair_enabled": true, "can_assign_user_flair": true, "user_flair_template_id": "d704a90e",
            "is_crosspostable_subreddit": true, "submission_type": "any", "allow_images": true, "allow_videos": true,
            "allow_videogifs": true, "icon_img": "https://b.thumbs.redditmedia.com/l.png",
            "community_icon": "https://styles.redditmedia.com/i.png?width=64&frame=1&auto=webp&s=abc",
            "header_img": NSNull(), "banner_img": "https://b.thumbs.redditmedia.com/b.png",
            "banner_background_image": "https://styles.redditmedia.com/bg.png?frame=1&auto=webp&s=def",
            "mobile_banner_image": "https://styles.redditmedia.com/m.png?frame=1&auto=webp&s=ghi",
            "banner_background_color": "#0aa18f", "key_color": "#ff66ac", "primary_color": "#00a6a5",
            "header_title": "", "submit_link_label": "", "submit_text_label": "", "public_traffic": false,
            "is_enrolled_in_new_modmail": NSNull(),
        ]
        XCTAssertEqual(Set(rendered.keys), Set(expected.keys))
        for (key, value) in expected {
            XCTAssertTrue(PostComparison.same(rendered[key], value), "\(key): \(rendered[key] ?? "nil")")
        }
        XCTAssertTrue(rendered["subscribers"] is Int)
    }

    /// A node with none of the sources takes the partial-node defaults.
    func testDefaultsWhenTheNodeIsPartial() throws {
        let rendered = try data(bare)
        let expected: [String: Any] = [
            "id": "abc", "name": "t5_abc", "display_name": "Pics", "url": "/r/Pics/", "created_utc": 0,
            "title": "", "public_description": "", "description": "", "submit_text": "",
            "description_html": NSNull(), "submit_text_html": NSNull(), "subscribers": 0,
            "accounts_active": NSNull(), "over18": false, "subreddit_type": "public", "user_is_subscriber": false,
            "user_is_contributor": false, "user_is_banned": false, "user_is_moderator": false,
            "user_sr_flair_enabled": false, "can_assign_user_flair": false, "user_flair_template_id": NSNull(),
            "is_crosspostable_subreddit": NSNull(), "submission_type": "any", "allow_images": true,
            "allow_videos": true, "allow_videogifs": true, "icon_img": "", "community_icon": "", "header_img": NSNull(),
            "banner_img": "", "banner_background_image": "", "mobile_banner_image": "", "banner_background_color": "",
            "key_color": "", "primary_color": "", "header_title": "", "submit_link_label": "",
            "submit_text_label": "", "public_traffic": false, "is_enrolled_in_new_modmail": NSNull(),
        ]
        XCTAssertEqual(Set(rendered.keys), Set(expected.keys))
        for (key, value) in expected {
            XCTAssertTrue(PostComparison.same(rendered[key], value), "\(key): \(rendered[key] ?? "nil")")
        }
    }

    func testSubmissionAndMediaTypes() throws {
        let cases: [([String], String, Bool, Bool)] = [
            (["LINK", "TEXT"], "any", false, false),
            (["LINK", "IMAGE", "VIDEO"], "link", true, true),
            (["TEXT", "IMAGE"], "self", true, false),
            (["IMAGE"], "any", true, false),
            ([], "any", false, false),
        ]
        for (types, submission, images, videos) in cases {
            let rendered = try data(bare.merging(["allowedPostTypes": types]) { $1 })
            XCTAssertEqual(rendered["submission_type"] as? String, submission, "\(types)")
            XCTAssertEqual(rendered["allow_images"] as? Bool, images, "\(types)")
            XCTAssertEqual(rendered["allow_videogifs"] as? Bool, images, "\(types)")
            XCTAssertEqual(rendered["allow_videos"] as? Bool, videos, "\(types)")
        }
    }

    /// Null styles give `""` for the icons, banners and colours, as legacy
    /// does for a subreddit that has none; `header_img` is always null.
    func testNullStyles() throws {
        let styles: [String: Any] = ["icon": NSNull(), "legacyIcon": NSNull(), "legacyBannerBackgroundImage": NSNull(),
                                     "bannerBackgroundImage": NSNull(), "mobileBannerImage": NSNull(),
                                     "bannerBackgroundColor": NSNull(), "primaryColor": NSNull(),
                                     "legacyPrimaryColor": NSNull()]
        for node in [bare.merging(["styles": styles]) { $1 }, bare.merging(["styles": NSNull()]) { $1 }] {
            let rendered = try data(node)
            for key in ["icon_img", "community_icon", "key_color", "primary_color", "banner_img",
                        "banner_background_image", "mobile_banner_image", "banner_background_color"] {
                XCTAssertEqual(rendered[key] as? String, "", key)
            }
            XCTAssertTrue(rendered["header_img"] is NSNull)
        }
    }

    func testNodesThatFail() {
        for node in [bare.merging(["__typename": "Redditor"]) { $1 }, bare.merging(["id": "t2_abc"]) { $1 },
                     bare.merging(["id": NSNull()]) { $1 }, bare.merging(["name": NSNull()]) { $1 },
                     ["id": "t5_abc", "name": "Pics"]] as [[String: Any]] {
            XCTAssertThrowsError(try SubredditRenderer.thing(node), "\(node)") { XCTAssertTrue($0 is SubredditRenderer.Failure) }
        }
    }
}
