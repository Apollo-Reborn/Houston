// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// The feed operations and the root each answers under.
enum FeedRoots {
    static let byOperation = [
        "SubredditFeedSdui": "subredditV3", "PopularFeedSdui": "popularV3", "FollowingFeed": "homeV3",
    ]
}

/// A feed call's navigation session (`spec/endpoints/subreddit-listing.md`
/// "The navigation session").
enum FeedSession {
    /// What every feed fixture holds in its place: the scrubber's
    /// placeholder, which Houston never sends.
    static let placeholder = "00000000-0000-4000-8000-000000000000"

    /// Whether `text` is a UUID written in capitals.
    static func isCapitalUUID(_ text: String) -> Bool {
        let groups = text.split(separator: "-", omittingEmptySubsequences: false)
        return UUID(uuidString: text) != nil && groups.map(\.count) == [8, 4, 4, 4, 12]
            && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || $0 == 45 }
    }

    /// Fails unless `step` carries a session of Houston's own making: a UUID
    /// in capitals that isn't the placeholder. Returns it, `""` without one.
    @discardableResult
    static func check(_ step: EmittedStep, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let session = step.navigationSession else {
            XCTFail("\(step.operation) carries no navigationSessionId", file: file, line: line)
            return ""
        }
        XCTAssertTrue(isCapitalUUID(session), "\(session) isn't a UUID in capitals", file: file, line: line)
        XCTAssertNotEqual(session, placeholder, "the placeholder is never sent", file: file, line: line)
        return session
    }
}

extension EmittedStep {
    /// A feed call's `feedContextInput.navigationSessionId`.
    var navigationSession: String? {
        (variables["feedContextInput"] as? [String: Any])?["navigationSessionId"] as? String
    }

    /// The variables with `session` in place of the call's own, which no two
    /// walks share, so whole requests can be compared with a fixture's or
    /// with each other. A call that carries no session gets none.
    func variables(navigationSession session: String) -> [String: Any] {
        var variables = self.variables
        guard var context = variables["feedContextInput"] as? [String: Any],
              context["navigationSessionId"] != nil else { return variables }
        context["navigationSessionId"] = session
        variables["feedContextInput"] = context
        return variables
    }
}

/// Answers Houston's steps from a feed fixture's recorded replies:
///
/// - a feed call gets the reply of the captured call of the same operation,
///   subreddit, `sort`, `time` and `after`;
/// - a feed call the fixture never captured (Houston asking for more than the
///   capture holds) gets an empty last page, and is listed in `uncaptured`;
/// - a `FeedPostDetailsByIds` gets the captured batches' post nodes for the
///   IDs it asks for, in that order, leaving out IDs no batch returned;
/// - a `SubredditsForNames` gets the captured reply for the same names.
final class FeedReplay {
    let fixture: Fixture
    /// Captured post nodes, by fullname.
    let nodes: [String: [String: Any]]
    /// Every step Houston emitted, in order.
    private(set) var steps: [EmittedStep] = []
    /// Feed calls answered with an empty last page.
    private(set) var uncaptured: [EmittedStep] = []

    init(_ name: String) throws {
        fixture = try Fixture(name)
        nodes = fixture.postNodes("FeedPostDetailsByIds")
    }

    /// The captured feed call matching `step`'s variables.
    func captured(for step: EmittedStep) -> Fixture.Call? {
        fixture.calls.first { call in
            call.operation == step.operation
                && (call.variables["subredditName"] as? String)?.lowercased()
                    == (step.variables["subredditName"] as? String)?.lowercased()
                && call.variables["sort"] as? String == step.variables["sort"] as? String
                && call.variables["time"] as? String == step.variables["time"] as? String
                && call.variables["after"] as? String == step.variables["after"] as? String
        }
    }

    func respond(_ step: EmittedStep) throws -> StepReply {
        steps.append(step)
        if let root = FeedRoots.byOperation[step.operation] {
            if let call = captured(for: step) {
                return StepReply(status: call.status, headers: call.headers, body: call.bodyData)
            }
            uncaptured.append(step)
            return FeedFake.reply(root: root, units: [], endCursor: "", hasNextPage: false)
        }
        switch step.operation {
        case "FeedPostDetailsByIds":
            let ids = try XCTUnwrap(step.variables["ids"] as? [String])
            return .json(["data": ["postsInfoByIds": ids.compactMap { nodes[$0] }]])
        case "SubredditsForNames":
            let names = try XCTUnwrap(step.variables["names"] as? [String])
            let call = try XCTUnwrap(fixture.calls.first {
                $0.operation == "SubredditsForNames" && ($0.variables["names"] as? [String]) == names
            }, "no SubredditsForNames reply for \(names) in \(fixture.name)")
            return StepReply(status: call.status, headers: call.headers, body: call.bodyData)
        case "FetchStructuredStyleAndWidgets":
            let name = try XCTUnwrap(step.variables["name"] as? String)
            let call = try XCTUnwrap(fixture.calls.first {
                $0.operation == "FetchStructuredStyleAndWidgets"
                    && ($0.variables["name"] as? String)?.lowercased() == name.lowercased()
            }, "no FetchStructuredStyleAndWidgets reply for \(name) in \(fixture.name)")
            return StepReply(status: call.status, headers: call.headers, body: call.bodyData)
        default:
            throw XCTSkip("unexpected operation \(step.operation)")
        }
    }

    /// A captured feed reply's units and `pageInfo`, read independently of
    /// the library: ads by their `adPayload` (which the library doesn't test)
    /// or `AdMetadataCell`, posts by a `t3_` `groupId`, the rest by type.
    static func units(of call: Fixture.Call) -> (posts: [String], ads: [String], others: [String], endCursor: String,
                                                 hasNextPage: Bool) {
        let data = (call.body as? [String: Any])?["data"] as? [String: Any]
        let root = data?.values.first as? [String: Any]
        let elements = root?["elements"] as? [String: Any]
        var posts: [String] = [], ads: [String] = [], others: [String] = []
        for edge in (elements?["edges"] as? [[String: Any]]) ?? [] {
            let node = edge["node"] as? [String: Any] ?? [:]
            let groupID = node["groupId"] as? String
            let firstCell = (node["cells"] as? [[String: Any]])?.first?["__typename"] as? String
            let hasAdPayload = node["adPayload"] != nil && !(node["adPayload"] is NSNull)
            if hasAdPayload || firstCell == "AdMetadataCell" {
                ads.append(groupID ?? "?")
            } else if let groupID = groupID, groupID.hasPrefix("t3_") {
                posts.append(groupID)
            } else {
                others.append(node["__typename"] as? String ?? "?")
            }
        }
        let pageInfo = elements?["pageInfo"] as? [String: Any]
        return (posts, ads, others, pageInfo?["endCursor"] as? String ?? "", pageInfo?["hasNextPage"] as? Bool ?? false)
    }

    /// The captured calls of `operation`, in capture order.
    func calls(_ operation: String) -> [Fixture.Call] {
        fixture.calls.filter { $0.operation == operation }
    }
}

/// Hand-made feed replies for planner tests.
enum FeedFake {
    static func base64(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
    }

    /// A post unit, as every captured one is: a `CellGroup` whose `groupId`
    /// is the fullname and whose `id` is its base64.
    static func post(_ id: String) -> [String: Any] {
        ["__typename": "CellGroup", "groupId": id, "id": base64(id), "adPayload": NSNull(),
         "cells": [["__typename": "MetadataCell"], ["__typename": "TitleCell"]]]
    }

    /// An ad unit: a post's `groupId`, an `id` that decodes to
    /// `t3_<id>-<uuid>`, an `AdMetadataCell` first.
    static func ad(_ id: String) -> [String: Any] {
        ["__typename": "CellGroup", "groupId": id,
         "id": base64(id + "-92770222-ab10-4061-aa34-977435df5cb1"), "adPayload": ["__typename": "AdPayload"],
         "cells": [["__typename": "AdMetadataCell"], ["__typename": "TitleCell"]]]
    }

    static let sortHeader: [String: Any] = [
        "__typename": "CellGroup", "groupId": "sortcell", "id": base64("sortcell"), "adPayload": NSNull(),
        "cells": [["__typename": "SortCell"]],
    ]

    static let recommendations: [String: Any] = [
        "__typename": "CarouselCommunityRecommendationsFeedUnit", "id": "community_recommendation_v3:_r",
        "communityRecommendations": [Any](),
    ]

    /// A `PostPreviewComponent`: its `id` is a plain fullname, and it has no `groupId`.
    static func preview(_ id: String) -> [String: Any] {
        ["__typename": "PostPreviewComponent", "id": id, "post": ["id": id]]
    }

    static func reply(root: String, units: [[String: Any]], endCursor: String?, hasNextPage: Bool) -> StepReply {
        .json(["data": [root: [
            "__typename": "SDFeed",
            "elements": [
                "__typename": "FeedElementConnection",
                "edges": units.map { ["node": $0] },
                "pageInfo": ["__typename": "PageInfo", "endCursor": endCursor as Any? ?? NSNull(),
                             "hasNextPage": hasNextPage],
            ] as [String: Any],
        ] as [String: Any]]])
    }
}

/// A scripted feed for planner tests: pages by the `after` cursor that asks
/// for them, and post details cloned from a real post node.
final class FakeFeed {
    struct Page {
        var units: [[String: Any]]
        var endCursor: String?
        var hasNextPage: Bool
    }

    var root: String
    /// Pages by the `after` variable that asks for them; `""` is the first page.
    var pages: [String: Page] = [:]
    /// Posts `FeedPostDetailsByIds` leaves out, and posts it answers with `null`.
    var leftOut: Set<String> = []
    var nulls: Set<String> = []
    private let template: [String: Any]

    private(set) var feedCalls: [EmittedStep] = []
    private(set) var detailCalls: [[String]] = []

    init(root: String = "subredditV3") throws {
        self.root = root
        let fixture = try Fixture("api-info/replay-desktop-web")
        template = try XCTUnwrap(fixture.postNodes("FeedPostDetailsByIds").values.first {
            $0["__typename"] as? String == "SubredditPost"
        })
    }

    /// Pages of plain posts, each ending at its last post's cursor, the last
    /// with `hasNextPage: false`.
    convenience init(pages: [[String]], root: String = "subredditV3") throws {
        try self.init(root: root)
        var after = ""
        for (index, posts) in pages.enumerated() {
            let last = index == pages.count - 1
            let cursor = posts.last.map(FeedFake.base64) ?? FeedFake.base64("t3_end\(index)")
            self.pages[after] = Page(units: posts.map(FeedFake.post), endCursor: last ? "" : cursor,
                                     hasNextPage: !last)
            after = cursor
        }
    }

    /// Scripts the page asked for with the cursor of `after` (a post
    /// fullname; nil for the first page): plain posts, ending at the cursor
    /// of `next`, or at the feed's end without one. Replaces the page
    /// scripted for that cursor before, as a feed that has moved does.
    func script(after: String? = nil, _ posts: [String], next: String? = nil) {
        pages[after.map(FeedFake.base64) ?? ""] = Page(units: posts.map(FeedFake.post),
                                                       endCursor: next.map(FeedFake.base64) ?? "",
                                                       hasNextPage: next != nil)
    }

    /// The navigation session of each feed call made with the cursor of
    /// `after` (nil for first-page calls), in call order; nil for a call
    /// that carried none.
    func sessions(after: String?) -> [String?] {
        feedCalls.filter { $0.variables["after"] as? String == after.map(FeedFake.base64) }.map(\.navigationSession)
    }

    /// A post node for `id`.
    func node(_ id: String) -> [String: Any] {
        var node = template
        node["id"] = id
        return node
    }

    func respond(_ step: EmittedStep) -> StepReply {
        if step.operation == "FeedPostDetailsByIds" {
            let ids = step.variables["ids"] as? [String] ?? []
            detailCalls.append(ids)
            let nodes: [Any] = ids.filter { !leftOut.contains($0) }.map { nulls.contains($0) ? NSNull() : node($0) as Any }
            return .json(["data": ["postsInfoByIds": nodes]])
        }
        feedCalls.append(step)
        guard let page = pages[step.variables["after"] as? String ?? ""] else {
            XCTFail("no page for after=\(step.variables["after"] ?? "nil")")
            return .json(["errors": [["message": "no such page"]]])
        }
        return FeedFake.reply(root: root, units: page.units, endCursor: page.endCursor, hasNextPage: page.hasNextPage)
    }

    /// The `after` variable of each feed call, `nil` for a call without one.
    var cursors: [String?] { feedCalls.map { $0.variables["after"] as? String } }
}

extension NSDictionary {
    /// A listing reply's `data`.
    var feedData: [String: Any]? {
        (replyBody as? [String: Any])?["data"] as? [String: Any]
    }

    /// A listing reply's children's `data` objects.
    var feedPosts: [[String: Any]] {
        ((feedData?["children"] as? [[String: Any]]) ?? []).compactMap { $0["data"] as? [String: Any] }
    }

    /// The fullnames of a listing reply's children.
    var feedIDs: [String] {
        feedPosts.compactMap { $0["name"] as? String }
    }

    /// A listing reply's `after`, nil when it's null.
    var feedAfter: String? {
        feedData?["after"] as? String
    }
}

/// Compares rendered feed posts with legacy's, as the feed specs' "Test
/// notes" say: by overlap, since ranked feeds differ between the two calls.
enum FeedComparison {
    /// Legacy's posts in `files` of a fixture, by fullname.
    static func legacyPosts(_ fixture: Fixture, files: [String]) -> [String: [String: Any]] {
        var posts: [String: [String: Any]] = [:]
        for legacy in fixture.legacy where files.contains(legacy.expectedFile) {
            let children = ((legacy.expected as? [String: Any])?["data"] as? [String: Any])?["children"]
                as? [[String: Any]] ?? []
            for child in children {
                guard let data = child["data"] as? [String: Any], let name = data["name"] as? String else { continue }
                posts[name] = data
            }
        }
        return posts
    }

    /// Compares every rendered post that legacy also holds, field by field
    /// (`PostComparison`). Returns how many were shared, and fails the test
    /// for each mismatch.
    @discardableResult
    static func compareShared(_ rendered: [[String: Any]], with legacy: [String: [String: Any]], at name: String,
                              viewer: String, file: StaticString = #filePath, line: UInt = #line) -> Int {
        var comparison = PostComparison(compareText: true, viewer: viewer)
        var shared = 0
        for post in rendered {
            guard let fullname = post["name"] as? String, let expected = legacy[fullname] else { continue }
            comparison.compare(post, uncroppedGalleryHeights(inlineMediaAsURLs(expected), rendered: post), at: name)
            shared += 1
        }
        for mismatch in comparison.mismatches { XCTFail(mismatch, file: file, line: line) }
        return shared
    }

    /// Legacy crops a gallery rendition taller than twice its width to
    /// exactly twice its width, as it does a preview's; Houston keeps
    /// GraphQL's size, whose image isn't cropped either (the decision in
    /// `spec/things.md` "Media", "Tall images differ", which names previews
    /// only; `popular-feed/replay-desktop-web` has two tall galleries). The
    /// preview test rule, applied to `media_metadata[…].p`: where legacy's
    /// `y` is exactly 2 × `x` and the rendered rendition of that width is
    /// taller, the rendered height is accepted.
    static func uncroppedGalleryHeights(_ legacy: [String: Any], rendered: [String: Any]) -> [String: Any] {
        guard var metadata = legacy["media_metadata"] as? [String: [String: Any]],
              let ours = rendered["media_metadata"] as? [String: [String: Any]] else { return legacy }
        for (id, item) in metadata {
            guard var sizes = item["p"] as? [[String: Any]], let ourSizes = ours[id]?["p"] as? [[String: Any]],
                  sizes.count == ourSizes.count else { continue }
            for index in sizes.indices {
                guard let x = sizes[index]["x"] as? Int, let y = sizes[index]["y"] as? Int, y == 2 * x,
                      ourSizes[index]["x"] as? Int == x, let ourY = ourSizes[index]["y"] as? Int, ourY > y
                else { continue }
                sizes[index]["y"] = ourY
            }
            metadata[id]?["p"] = sizes
        }
        var post = legacy
        post["media_metadata"] = metadata
        return post
    }

    /// Legacy showed the one uploaded GIF in self text that the fixtures hold
    /// (`subreddit-feed/*`) as `*Processing img <id>...*`; the spec has
    /// Houston write the GIF's `i.redd.it` URL there instead
    /// (`spec/things.md` "Inline media in self text"). This rewrites legacy's
    /// placeholder into the spec's form, the `s.gif` of legacy's own
    /// `AnimatedImage` entry for that ID (the same `i.redd.it` URL GraphQL
    /// gives), so the rest of the text is still compared. A placeholder with
    /// no such entry is left as it is, and fails the comparison.
    static func inlineMediaAsURLs(_ legacy: [String: Any]) -> [String: Any] {
        guard let text = legacy["selftext"] as? String, text.contains("*Processing img ") else { return legacy }
        let metadata = legacy["media_metadata"] as? [String: [String: Any]] ?? [:]
        let pattern = try! NSRegularExpression(pattern: #"\*Processing img ([A-Za-z0-9_-]+)\.\.\.\*"#)
        var result = ""
        var last = text.startIndex
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let id = Range(match.range(at: 1), in: text) else { continue }
            let entry = metadata[String(text[id])]
            guard entry?["e"] as? String == "AnimatedImage",
                  let url = (entry?["s"] as? [String: Any])?["gif"] as? String else { continue }
            result += text[last..<whole.lowerBound] + url
            last = whole.upperBound
        }
        var post = legacy
        post["selftext"] = result + text[last...]
        return post
    }
}
