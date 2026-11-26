import base64
import io
import json
import os
import sys
import shutil
import tempfile
import unittest
from contextlib import redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
import compare  # noqa: E402
import refresh  # noqa: E402
import runner  # noqa: E402
import scenario as sc  # noqa: E402

COOKIE = "reddit_session=SECRETSESSION123; token_v2=SECRETTOKENV2xyz; loid=SECRETLOID"
BEARER = "SECRETBEARERabc.def.ghi"


def b64(s):
    return base64.b64encode(s.encode()).decode()


class FakeTransport:
    """Answers by URL fragment. Records every request (headers included) for assertions."""

    def __init__(self, routes):
        self.routes = routes
        self.sent = []

    def send(self, method, url, headers, body):
        self.sent.append((method, url, headers, body))
        if "access_token" in url:
            return 200, [("Content-Type", "application/json"), ("Set-Cookie", "token_v2=NEWSECRET")], \
                json.dumps({"access_token": BEARER}).encode()
        for frag, answer in self.routes:
            if frag in url or (body and frag.encode() in body):
                if callable(answer):
                    answer = answer(url, body)
                status, hdrs, payload = answer
                data = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
                return status, hdrs, data
        return 404, [("Content-Type", "text/plain")], b"not found"


class FakeClock:
    def __init__(self):
        self.t = 0.0
        self.sleeps = []

    def __call__(self):
        return self.t

    def sleep(self, d):
        self.sleeps.append(d)
        self.t += d


def make_runner(routes, margin=20, interval=1.5):
    clock = FakeClock()
    out = []
    r = runner.Runner(COOKIE, transport=FakeTransport(routes),
                      pacer=runner.Pacer(interval, clock=clock, sleep=clock.sleep),
                      budget=runner.Budget(margin), out=out.append, wall_clock=lambda: 1_700_000_000.0,
                      monotonic=clock)
    return r, clock, out


JSON_OK = [("Content-Type", "application/json")]


def rl(remaining, used=1, reset=300):
    return JSON_OK + [("x-ratelimit-remaining", str(remaining)), ("x-ratelimit-used", str(used)),
                      ("x-ratelimit-reset", str(reset))]


class TemplateTests(unittest.TestCase):
    def test_fill_whole_value_keeps_type(self):
        ctx = {"ids": ["t3_a", "t3_b"], "post_id": "t3_abc"}
        out = sc.fill({"ids": "{ids}", "id": "{post_id}", "n": 3, "flag": True}, ctx)
        self.assertEqual(out, {"ids": ["t3_a", "t3_b"], "id": "t3_abc", "n": 3, "flag": True})

    def test_fill_inside_string_and_filters(self):
        ctx = {"post_id": "t3_abc", "ids": ["t3_a", "t3_b"]}
        self.assertEqual(sc.fill("/comments/{post_id|bare}.json", ctx), "/comments/abc.json")
        self.assertEqual(sc.fill({"id": "{ids|join}"}, ctx), {"id": "t3_a,t3_b"})

    def test_missing_and_empty_values_raise_missing(self):
        for ctx in ({}, {"x": None}, {"x": []}, {"x": ""}):
            with self.assertRaises(sc.Missing) as cm:
                sc.fill("{x}", ctx)
            self.assertEqual(cm.exception.name, "x")

    def test_list_inside_text_is_an_error(self):
        with self.assertRaises(sc.ScenarioError):
            sc.fill("a-{ids}", {"ids": ["t3_a"]})

    def test_resolve_targets(self):
        targets = {"edge_content": {"image_post": "t3_real1", "deleted_comment": "t1_"}, "sub": {"name": "Foo"}}
        self.assertEqual(sc.resolve_targets({"post_id": "edge_content.image_post", "s": "sub.name",
                                             "l": ["edge_content.image_post"]}, targets),
                         {"post_id": "t3_real1", "s": "Foo", "l": ["t3_real1"]})
        with self.assertRaises(sc.ScenarioError):
            sc.resolve_targets({"x": "edge_content.deleted_comment"}, targets)
        with self.assertRaises(sc.ScenarioError):
            sc.resolve_targets({"x": "nope.nothing"}, targets)

    def test_builtins_uuid_is_uppercase(self):
        b = sc.builtins()
        self.assertEqual(b["uuid"], b["uuid"].upper())
        self.assertEqual(len(b["uuid"]), 36)


class FamilyTests(unittest.TestCase):
    def test_families_can_share_a_name_pattern(self):
        tmp = tempfile.mkdtemp()
        try:
            for fn, items in (("a.json", {"one": {"x": "t.one"}}), ("b.json", {"two": {"x": "t.two"}})):
                with open(os.path.join(tmp, fn), "w") as f:
                    json.dump({"name": "fam-{item}", "items": items, "steps": []}, f)
            self.assertEqual(sc.load_scenario("fam-two", tmp)["targets"], {"x": "t.two"})
            self.assertEqual(sc.load_scenario("fam-one", tmp)["targets"], {"x": "t.one"})
            with self.assertRaises(sc.ScenarioError):
                sc.load_scenario("fam-three", tmp)
        finally:
            shutil.rmtree(tmp)


class ExtractTests(unittest.TestCase):
    FEED = {"data": {"subredditV3": {"elements": {
        "edges": [{"node": {"id": b64("sortcell")}}, {"node": {"id": b64("t3_aaa")}},
                  {"node": {"id": b64("t3_bbb")}}, {"node": {"id": b64("t3_aaa")}}],
        "pageInfo": {"endCursor": b64("t3_bbb"), "hasNextPage": True}}}}}

    def test_feed_cursor_and_ids(self):
        ids = sc.extract({"path": "data.subredditV3.elements.edges.*.node.id", "map": "b64decode",
                          "filter_prefix": "t3_"}, self.FEED)
        self.assertEqual(ids, ["t3_aaa", "t3_bbb"])
        after = sc.extract({"path": "data.subredditV3.elements.pageInfo.endCursor"}, self.FEED)
        self.assertEqual(after, b64("t3_bbb"))

    def test_filter_regex_drops_ad_ids(self):
        feed = {"edges": [{"node": {"id": b64("t3_aaa")}},
                          {"node": {"id": b64("t3_bbb-3ce5f19c-f3f2-4d12-bbe4-4728a88e3a03")}}]}
        ids = sc.extract({"path": "edges.*.node.id", "map": "b64decode", "filter_regex": "t3_[a-z0-9]+"}, feed)
        self.assertEqual(ids, ["t3_aaa"])

    def test_list_index_and_ignore(self):
        listing = [{"data": {"children": [{"data": {"author": "[deleted]"}}]}}]
        spec = {"path": "0.data.children.0.data.author", "ignore": ["[deleted]"]}
        self.assertIsNone(sc.extract(spec, listing))
        listing[0]["data"]["children"][0]["data"]["author"] = "someone"
        self.assertEqual(sc.extract(spec, listing), "someone")

    def test_missing_path_is_none(self):
        self.assertIsNone(sc.extract({"path": "data.after"}, {"data": {}}))


class ScenarioFileTests(unittest.TestCase):
    def test_all_scenarios_load_and_plan(self):
        names = sc.list_scenarios()
        for expected in ("api-info", "edge-image", "subreddit-feed"):
            self.assertIn(expected, names)
        for name in names:
            scen = sc.load_scenario(name)
            counts = sc.plan_counts(scen)
            self.assertGreater(counts["graphql"] + counts["json"], 0, name)
            runner.check_plan_fits(counts, 20)
            # every placeholder is a binding, a built-in or something an earlier step extracts
            known = set(scen["targets"]) | {"uuid", "now_iso"}
            for step in scen["steps"]:
                known |= set((step.get("for_each") or {}).keys())
                used = sc.placeholders(step.get("variables", {})) | sc.placeholders(step.get("path", "")) \
                    | sc.placeholders(step.get("query", {}))
                self.assertLessEqual(used, known, f"{name}/{step.get('name')}")
                known |= set(step.get("extract", {}))

    def test_scenarios_hold_no_fixture_ids(self):
        import re
        for fn in os.listdir(sc.SCENARIO_DIR):
            with open(os.path.join(sc.SCENARIO_DIR, fn)) as f:
                text = f.read()
            self.assertIsNone(re.search(r"t[1-9]_0{3,}", text), fn)

    def test_unknown_item(self):
        with self.assertRaises(sc.ScenarioError):
            sc.load_scenario("edge-nosuchthing")

    def test_dry_run_prints_placeholders_and_counts(self):
        scen = sc.load_scenario("edge-image")
        lines = []

        class A:
            min_interval = 1.5
            safety_margin = 20
        refresh.dry_run(scen, A, out=lines.append)
        text = "\n".join(lines)
        self.assertIn("{post_id}", text)
        self.assertIn("calls: up to 4 GraphQL, 2 cookie .json", text)


TEMPLATE = {
    "operationName": "PostThing",
    "variables": {"id": "t3_<post id>", "sortType": "CONFIDENCE", "count": 10, "flag": False},
    "extensions": {"persistedQuery": {"version": 1, "sha256Hash": "ab" * 32}},
    "provenance": {"client": "android", "notes": ["not sent"]},
}


def write_scenario_tree(root, scen, template=TEMPLATE):
    """A repository-like root with catalog/test-1/PostThing.request.json and one scenario file."""
    os.makedirs(os.path.join(root, "catalog", "test-1"))
    with open(os.path.join(root, "catalog", "test-1", "PostThing.request.json"), "w") as f:
        json.dump(template, f)
    sdir = os.path.join(root, "scenarios")
    os.makedirs(sdir)
    with open(os.path.join(sdir, scen["name"] + ".json"), "w") as f:
        json.dump(scen, f)
    return sdir


def template_scenario(**step):
    base = {"name": "tpl", "kind": "graphql", "template": "catalog/test-1/PostThing.request.json",
            "variables": {"id": "{post_id}", "count": None, "extra": True}}
    base.update(step)
    return {"name": "tpl", "targets": {"post_id": "posts.one"}, "steps": [base]}


class TemplateStepTests(unittest.TestCase):
    def load(self, scen, template=TEMPLATE):
        with tempfile.TemporaryDirectory() as root:
            sdir = write_scenario_tree(root, scen, template)
            return sc.load_scenario(scen["name"], sdir, root=root)

    def test_template_supplies_operation_and_merges_variables(self):
        step = self.load(template_scenario())["steps"][0]
        self.assertEqual(step["operationName"], "PostThing")
        self.assertEqual(step["sha256Hash"], "ab" * 32)
        # step wins, null removes, template values the step doesn't mention stay
        self.assertEqual(step["variables"], {"id": "{post_id}", "sortType": "CONFIDENCE", "flag": False,
                                             "extra": True})
        call = sc.build_call(step, {"post_id": "t3_abc"})
        self.assertEqual(call["body"], {
            "operationName": "PostThing",
            "variables": {"id": "t3_abc", "sortType": "CONFIDENCE", "flag": False, "extra": True},
            "extensions": {"persistedQuery": {"version": 1, "sha256Hash": "ab" * 32}}})
        self.assertNotIn("provenance", json.dumps(call))

    def test_template_placeholder_must_be_replaced(self):
        scen = template_scenario(variables={"count": 5})
        with self.assertRaisesRegex(sc.ScenarioError, "set id in the step"):
            self.load(scen)

    def test_template_must_be_under_catalog(self):
        for path in ("fixtures/x/01-Op.request.json", "catalog/../fixtures/x.json", "/etc/passwd"):
            with self.assertRaisesRegex(sc.ScenarioError, "under catalog/"):
                self.load(template_scenario(template=path))

    def test_template_step_cannot_also_name_the_operation(self):
        with self.assertRaisesRegex(sc.ScenarioError, "from the template"):
            self.load(template_scenario(operationName="Other"))

    def test_missing_or_broken_template(self):
        with self.assertRaisesRegex(sc.ScenarioError, "can't read template"):
            self.load(template_scenario(template="catalog/test-1/Nope.request.json"))
        with self.assertRaisesRegex(sc.ScenarioError, "needs operationName"):
            self.load(template_scenario(), template={"variables": {}})

    def test_dry_run_shows_template_path(self):
        scen = self.load(template_scenario())
        lines = []

        class A:
            min_interval = 1.5
            safety_margin = 20
        refresh.dry_run(scen, A, out=lines.append)
        text = "\n".join(lines)
        self.assertIn("PostThing", text)
        self.assertIn("(template catalog/test-1/PostThing.request.json)", text)
        self.assertIn("writes fixtures/tpl/replay-desktop-web/", text)
        self.assertEqual(sc.plan_counts(scen)["graphql"], 1)

    def test_real_catalog_templates_resolve(self):
        cat = os.path.join(sc.ROOT, "catalog")
        if not os.path.isdir(cat):
            self.skipTest("no catalog/")
        found = 0
        for client in sorted(os.listdir(cat)):
            d = os.path.join(cat, client)
            if not os.path.isdir(d):
                continue
            for fn in sorted(os.listdir(d)):
                if not fn.endswith(".request.json"):
                    continue
                with open(os.path.join(d, fn)) as f:
                    tpl = json.load(f)
                # replace every <...> value so the template resolves
                variables = {k: ("{x}" if sc._has_template_placeholder(v) else v)
                             for k, v in tpl.get("variables", {}).items()}
                step = sc.resolve_template({"kind": "graphql", "template": f"catalog/{client}/{fn}",
                                            "variables": variables})
                self.assertEqual(step["operationName"], tpl["operationName"], fn)
                self.assertRegex(step["sha256Hash"], r"^[0-9a-f]{64}$", fn)
                found += 1
        self.assertGreater(found, 0)

    def test_template_step_runs(self):
        scen = self.load(template_scenario())
        r, _, _ = make_runner([("PostThing", (200, JSON_OK, {"data": {"ok": True}}))])
        r.mint()
        self.assertEqual(r.run(scen, {"post_id": "t3_abc"}), 1)
        _, url, _, body = r.transport.sent[-1]
        self.assertIn("gql-fed.reddit.com", url)
        sent = json.loads(body)
        self.assertEqual(sent["operationName"], "PostThing")
        self.assertEqual(sent["variables"]["id"], "t3_abc")
        self.assertNotIn("count", sent["variables"])
        self.assertNotIn("provenance", sent)

class SourceTests(unittest.TestCase):
    def load(self, **extra):
        scen = dict({"name": "src", "steps": [{"kind": "legacy", "path": "/api/me.json"}]}, **extra)
        with tempfile.TemporaryDirectory() as root:
            return sc.load_scenario("src", write_scenario_tree(root, scen), root=root)

    def test_default_source(self):
        self.assertEqual(self.load()["source"], "replay-desktop-web")

    def test_custom_source(self):
        self.assertEqual(self.load(source="replay-android-web")["source"], "replay-android-web")

    def test_bad_source(self):
        for bad in ("ios-2026.1", "replay-", "../replay-x", "replay-Desktop", 3):
            with self.assertRaises(sc.ScenarioError, msg=bad):
                self.load(source=bad)

    def test_every_scenario_has_a_source(self):
        for name in sc.list_scenarios():
            self.assertRegex(sc.load_scenario(name)["source"], r"^replay-", name)


class PacingTests(unittest.TestCase):
    def test_pacer_waits_min_interval(self):
        clock = FakeClock()
        p = runner.Pacer(1.5, clock=clock, sleep=clock.sleep)
        p.wait()
        clock.t += 0.5
        p.wait()
        clock.t += 2.0
        p.wait()
        self.assertEqual(clock.sleeps, [1.0])

    def test_budget_stops_at_margin(self):
        b = runner.Budget(20)
        b.before("json")  # unknown -> fine
        b.after("json", 200, rl(21))
        b.before("json")  # 21 - 1 = 20, not below
        b.after("json", 200, rl(20))
        with self.assertRaises(runner.StopRun):
            b.before("json")
        b.before("graphql")  # other lane unaffected

    def test_429_stops(self):
        b = runner.Budget(20)
        with self.assertRaises(runner.StopRun) as cm:
            b.after("graphql", 429, JSON_OK + [("retry-after", "60")])
        self.assertIn("429", str(cm.exception))

    def test_plan_too_big(self):
        with self.assertRaises(runner.StopRun):
            runner.check_plan_fits({"graphql": 1, "json": 60, "fallback": 30}, 20)
        runner.check_plan_fits({"graphql": 700, "json": 1, "fallback": 1}, 20)


def gql_reply(data):
    return 200, JSON_OK, {"data": data}


EDGE_ROUTES = [
    ("PostInfoByIdComments", gql_reply({"postInfoById": {"commentForest": {"trees": []}}})),
    ("PostDetailComponents", gql_reply({"postInfoById": {"id": "t3_real1"}})),
    ("PostInfoById", gql_reply({"postInfoById": {"id": "t3_real1", "title": "x"}})),
    ("/comments/real1.json", (200, rl(50), [{"data": {"children": [{"data": {"author": "realauthor"}}]}},
                                            {"data": {"children": []}}])),
    ("/user/realauthor/about.json", (200, rl(49), {"kind": "t2", "data": {"name": "realauthor"}})),
]


class RunTests(unittest.TestCase):
    def run_edge(self, routes=EDGE_ROUTES, margin=20):
        r, clock, out = make_runner(routes, margin=margin)
        scen = sc.load_scenario("edge-image")
        ctx = dict(sc.builtins(), post_id="t3_real1")
        r.mint()
        made = r.run(scen, ctx)
        return r, clock, out, made

    def test_edge_run_chains_author_and_paces(self):
        r, clock, out, made = self.run_edge()
        self.assertEqual(made, 6)
        urls = [u for _, u, _, _ in r.transport.sent]
        self.assertIn("https://www.reddit.com/user/realauthor/about.json?api_type=json&raw_json=1", urls)
        self.assertIn("https://www.reddit.com/comments/real1.json?api_type=json&limit=100&raw_json=1&sort=best", urls)
        self.assertEqual(len(clock.sleeps), 6)  # one per call after the mint
        self.assertTrue(all(abs(s - 1.5) < 1e-9 for s in clock.sleeps))
        # GraphQL goes with the bearer, legacy with the cookie + Referer
        for method, url, headers, body in r.transport.sent:
            if "gql-fed" in url:
                self.assertEqual(headers["Authorization"], f"Bearer {BEARER}")
                self.assertNotIn("Cookie", headers)
                req = json.loads(body)
                self.assertEqual(req["variables"]["id"], "t3_real1")
                self.assertEqual(req["extensions"]["persistedQuery"]["version"], 1)
            elif "www.reddit.com" in url:
                self.assertEqual(headers["Cookie"], COOKIE)
                self.assertEqual(headers["Referer"], "https://www.reddit.com/")
                self.assertNotIn("Authorization", headers)

    def test_deleted_author_skips_about(self):
        routes = list(EDGE_ROUTES)
        routes[3] = ("/comments/real1.json", (200, rl(50), [{"data": {"children": [{"data": {"author": "[deleted]"}}]}}]))
        r, _, out, made = self.run_edge(routes)
        self.assertEqual(made, 5)
        self.assertTrue(any("skip legacy-author" in o for o in out))

    def test_www_403_falls_back_to_oauth(self):
        routes = [("www.reddit.com/comments", (403, [("Content-Type", "text/html")], b"<html>blocked</html>")),
                  ("oauth.reddit.com/comments/real1.json",
                   (200, rl(50), [{"data": {"children": [{"data": {"author": "realauthor"}}]}}]))] + EDGE_ROUTES
        r, _, _, made = self.run_edge(routes)
        hosts = [u.split("/")[2] for _, u, _, _ in r.transport.sent]
        self.assertIn("oauth.reddit.com", hosts)
        self.assertEqual(len(r.har.entries), 6)  # the blocked www reply is left out of the HAR
        self.assertNotIn("www.reddit.com/comments", json.dumps(r.har.to_json()))

    def test_stops_before_margin(self):
        routes = list(EDGE_ROUTES)
        routes[3] = ("/comments/real1.json", (200, rl(20), [{"data": {"children": [{"data": {"author": "a"}}]}}]))
        with self.assertRaises(runner.StopRun) as cm:
            self.run_edge(routes)
        self.assertIn("safety margin", str(cm.exception))

    def test_429_stops_run(self):
        routes = [("PostInfoById\"", (429, JSON_OK, {"error": 429}))] + EDGE_ROUTES
        r, _, _ = make_runner(routes)
        r.mint()
        with self.assertRaises(runner.StopRun):
            r.run(sc.load_scenario("edge-image"), dict(sc.builtins(), post_id="t3_real1"))
        self.assertEqual(len([s for s in r.transport.sent if "gql" in s[1]]), 1)

    def test_graphql_without_data_stops(self):
        routes = [("PostInfoById\"", (200, JSON_OK, {"errors": [{"message": "PersistedQueryNotFound"}]}))]
        r, _, _ = make_runner(routes)
        r.mint()
        with self.assertRaises(runner.StopRun):
            r.run(sc.load_scenario("edge-image"), dict(sc.builtins(), post_id="t3_real1"))

    def test_feed_cursor_chaining(self):
        page1 = {"subredditV3": {"elements": {
            "edges": [{"node": {"id": b64("t3_p1")}}, {"node": {"id": b64("t3_p2")}}],
            "pageInfo": {"endCursor": b64("t3_p2"), "hasNextPage": True}}}}
        page2 = {"subredditV3": {"elements": {"edges": [{"node": {"id": b64("t3_p3")}}],
                                              "pageInfo": {"endCursor": None, "hasNextPage": False}}}}

        def feed(url, body):
            return gql_reply(page2 if json.loads(body)["variables"].get("after") else page1)
        routes = [("SubredditsForNames", gql_reply({"subredditsInfoByNames": []})),
                  ("FetchStructuredStyleAndWidgets", gql_reply({"subredditInfoByName": {}})),
                  ("SubredditFeedSdui", feed),
                  ("FeedPostDetailsByIds", gql_reply({"postsInfoByIds": []})),
                  ("best.json?after=", (200, rl(60), {"data": {"after": None, "children": []}})),
                  ("best.json", (200, rl(61), {"data": {"after": "t3_p2", "children": []}})),
                  ("about.json", (200, rl(59), {"data": {}}))]
        r, _, _ = make_runner(routes)
        r.mint()
        made = r.run(sc.load_scenario("subreddit-feed"), dict(sc.builtins(), subreddit="SomeSub"))
        self.assertEqual(made, 9)
        bodies = [json.loads(b) for _, u, _, b in r.transport.sent if "gql" in u]
        self.assertEqual(bodies[0]["variables"]["names"], ["SomeSub"])
        self.assertEqual(bodies[1]["variables"]["name"], "SomeSub")
        feed_bodies = bodies[2:]
        self.assertEqual(feed_bodies[1]["variables"]["ids"], ["t3_p1", "t3_p2"])
        self.assertEqual(feed_bodies[2]["variables"]["after"], b64("t3_p2"))
        self.assertEqual(feed_bodies[2]["variables"]["feedContextInput"]["filterPosts"], ["t3_p1", "t3_p2"])
        self.assertEqual(feed_bodies[3]["variables"]["ids"], ["t3_p3"])
        self.assertEqual(feed_bodies[0]["variables"]["subredditName"], "SomeSub")
        urls = [u for _, u, _, _ in r.transport.sent]
        self.assertIn("https://www.reddit.com/r/SomeSub/best.json?after=t3_p2&api_type=json&limit=25&raw_json=1", urls)

    def test_for_each_and_join(self):
        routes = [("FeedPostDetailsByIds", gql_reply({"postsInfoByIds": []})),
                  ("PostInfoById", gql_reply({"postInfoById": {}})),
                  ("api/info.json", (200, rl(80), {"data": {"children": []}}))]
        r, _, _ = make_runner(routes)
        r.mint()
        made = r.run(sc.load_scenario("api-info"), dict(sc.builtins(), post_ids=["t3_a", "t3_b", "t3_c"]))
        self.assertEqual(made, 5)
        ids = [json.loads(b)["variables"].get("id") for _, u, _, b in r.transport.sent if b and "PostInfoById\"" in b.decode()]
        self.assertEqual(ids, ["t3_a", "t3_b", "t3_c"])
        self.assertTrue(any(u.endswith("/api/info.json?id=t3_a,t3_b,t3_c&raw_json=1") for _, u, _, _ in r.transport.sent))


class HarAndSecretTests(unittest.TestCase):
    def test_har_structure(self):
        r, _, _, _ = RunTests().run_edge()
        har = r.har.to_json()
        entries = har["log"]["entries"]
        self.assertEqual(len(entries), 6)
        e = entries[0]
        self.assertEqual(e["request"]["method"], "POST")
        self.assertTrue(e["request"]["url"].startswith("https://gql-fed.reddit.com/"))
        self.assertEqual(json.loads(e["request"]["postData"]["text"])["operationName"], "PostInfoById")
        self.assertEqual(e["response"]["status"], 200)
        self.assertIn("data", json.loads(e["response"]["content"]["text"]))
        legacy = entries[4]
        self.assertEqual(legacy["request"]["method"], "GET")
        self.assertNotIn("postData", legacy["request"])
        self.assertIn({"name": "x-ratelimit-remaining", "value": "50"}, legacy["response"]["headers"])

    def test_har_imports_with_scrubber(self):
        """The written HAR goes through scrub.py's own classifier and request builder."""
        sys.path.insert(0, os.path.join(HERE, "..", "..", "scrub"))
        import scrub
        r, _, _, _ = RunTests().run_edge()
        kinds = [scrub.classify(e) for e in r.har.to_json()["log"]["entries"]]
        self.assertEqual(kinds, ["gql"] * 4 + ["legacy"] * 2)
        req = scrub.build_request(r.har.entries[0], "gql")
        self.assertEqual(req["operationName"], "PostInfoById")

    def test_cookie_and_tokens_never_in_output_or_har(self):
        r, _, out, _ = RunTests().run_edge()
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "x.har")
            r.har.write(path)
            with open(path) as f:
                text = f.read()
        everything = text + "\n".join(out) + repr(r) + r.budget.summary()
        for secret in ("SECRETSESSION123", "SECRETTOKENV2xyz", "SECRETLOID", BEARER, "NEWSECRET"):
            self.assertNotIn(secret, everything)

    def test_failed_mint_message_has_no_secret(self):
        class Bad(FakeTransport):
            def send(self, method, url, headers, body):
                return 401, JSON_OK, json.dumps({"error": COOKIE}).encode()
        r = runner.Runner(COOKIE, transport=Bad([]), pacer=runner.Pacer(0), out=lambda *_: None)
        with self.assertRaises(runner.StopRun) as cm:
            r.mint()
        self.assertNotIn("SECRET", str(cm.exception))


class CompareTests(unittest.TestCase):
    def test_diff_shapes(self):
        ios = {"data": {"post": {"__typename": "SubredditPost", "id": "t3_1", "score": 3, "media": {"w": 1},
                                 "awards": [{"name": "a"}], "keyed": {"t3_x": {"v": 1}}}}}
        rep = {"data": {"post": {"__typename": "ProfilePost", "id": "t3_2", "score": None, "extra": "x",
                                 "awards": [], "keyed": {"t3_y": {"v": 2}}}}}
        lines = "\n".join(compare.diff_shapes(ios, rep))
        self.assertIn("only in ios:    data.post.media  (object)", lines)
        self.assertNotIn("data.post.media.w", lines)  # children of a missing parent aren't repeated
        self.assertIn("only in replay: data.post.extra", lines)
        self.assertIn("type:           data.post.score  ios=number replay=null", lines)
        self.assertIn("__typename:     data.post.__typename  ios=SubredditPost replay=ProfilePost", lines)
        self.assertIn("only in ios:    data.post.awards[]", lines)
        self.assertNotIn("keyed", lines)  # data keys fold together

    def test_same_shape(self):
        self.assertEqual(compare.diff_shapes({"a": [1, 2]}, {"a": [3]}), [])

    def test_compare_folders(self):
        with tempfile.TemporaryDirectory() as root:
            write_folder(root, "scen", "ios-1-2026-01-01", [("Op", {}, {"data": {"a": 1}})])
            write_folder(root, "scen", "replay-desktop-web", [("Op", {}, {"data": {"a": 1, "b": 2}})])
            base = compare.latest_folder(root, "scen", "ios-")
            rep = compare.replay_folder(root, "scen")
            lines = compare.compare_folders(base, rep)
            self.assertIn("Op: 1 differences", lines)
            self.assertTrue(any("only in replay: data.b" in l for l in lines))

    def test_newest_ios_baseline_by_meta_date(self):
        with tempfile.TemporaryDirectory() as root:
            write_folder(root, "scen", "ios-2026.50.0-2026-12-01", [], date="2026-12-01")
            write_folder(root, "scen", "ios-2026.46.0-2026-12-09", [], date="2026-12-09")
            write_folder(root, "scen", "ios-2026.9.0-2026-11-01", [], date="2026-11-01")
            self.assertTrue(compare.latest_folder(root, "scen", "ios-").endswith("ios-2026.46.0-2026-12-09"))
            self.assertIsNone(compare.replay_folder(root, "scen"))

    def _id_folders(self, root, with_maps=True):
        # The same three real posts, numbered differently by each import, in a different order.
        write_folder(root, "scen", "ios-1-2026-01-01", [
            ("Post", {"id": "t3_0000004"}, {"data": {"real": "A"}}),
            ("Post", {"id": "t3_0000005"}, {"data": {"real": "B", "onlyB": 1}}),
            ("Post", {"id": "t3_0000006"}, {"data": {"real": "C"}})],
            ids={"t3_realA": "0000004", "t3_realB": "0000005", "t3_realC": "0000006"} if with_maps else None)
        write_folder(root, "scen", "replay-desktop-web", [
            ("Post", {"id": "t3_0000004"}, {"data": {"real": "B", "onlyB": 1}}),
            ("Post", {"id": "t3_0000005"}, {"data": {"real": "D", "onlyD": 1}}),
            ("Post", {"id": "t3_0000006"}, {"data": {"real": "A"}})],
            ids={"t3_realB": "0000004", "t3_realD": "0000005", "t3_realA": "0000006"} if with_maps else None)
        return os.path.join(root, "scen", "ios-1-2026-01-01"), os.path.join(root, "scen", "replay-desktop-web")

    def test_pairs_repeated_operations_by_real_id(self):
        with tempfile.TemporaryDirectory() as root:
            base, rep = self._id_folders(root)
            lines = compare.compare_folders(base, rep)
            text = "\n".join(lines)
            self.assertIn("Post #1 [replay t3_0000004 <-> ios #2 t3_0000005, by id]: same shape", lines)
            self.assertIn("Post #2 [replay t3_0000005, no ios call with the same id]: not compared", lines)
            self.assertIn("Post #3 [replay t3_0000006 <-> ios #1 t3_0000004, by id]: same shape", lines)
            self.assertNotIn("realA", text)  # real IDs are never printed

    def test_pairs_by_position_without_maps(self):
        with tempfile.TemporaryDirectory() as root:
            base, rep = self._id_folders(root, with_maps=False)
            lines = compare.compare_folders(base, rep)
            self.assertTrue(any(l.startswith("pairing: by position") for l in lines))
            self.assertIn("Post #1 [replay t3_0000004 <-> ios #1 t3_0000004, by position]: 1 differences", lines)

    def test_pair_calls_falls_back_to_position_without_id_variables(self):
        base = [({"ids": ["t3_1"]}, {}), ({"ids": ["t3_2"]}, {})]
        rep = [({"ids": ["t3_9"]}, {})]
        self.assertEqual(compare.pair_calls(base, rep, {}, {}), [(0, 0, "position")])


    def test_compare_two_replays(self):
        with tempfile.TemporaryDirectory() as root:
            write_folder(root, "scen", "replay-desktop-web", [("Op", {}, {"data": {"a": 1, "web": 1}})])
            write_folder(root, "scen", "replay-android-web", [("Op", {}, {"data": {"a": 1, "droid": 1}}),
                                                              ("Only", {}, {"data": {}})])

            class A:
                scenario = "scen"
                replay = "replay-android-web"
                against = "replay-desktop-web"
                baseline = None
            lines = []
            self.assertEqual(refresh.cmd_compare(A, fixtures_root=root, out=lines.append), 0)
            text = "\n".join(lines)
            self.assertIn("Op: 2 differences", lines)
            self.assertIn("only in desktop-web: data.web", text)
            self.assertIn("only in android-web: data.droid", text)
            self.assertIn("Only: only in android-web (1 calls)", lines)
            self.assertTrue(lines[0].endswith(os.path.join("scen", "replay-desktop-web")))

    def test_compare_unknown_folder_and_no_ios(self):
        with tempfile.TemporaryDirectory() as root:
            write_folder(root, "scen", "replay-desktop-web", [])

            class A:
                scenario = "scen"
                replay = "replay-android-web"
                against = None
                baseline = None
            err = io.StringIO()
            from contextlib import redirect_stderr
            with redirect_stderr(err):
                self.assertEqual(refresh.cmd_compare(A, fixtures_root=root, out=lambda *_: None), 2)
                A.replay = None
                self.assertEqual(refresh.cmd_compare(A, fixtures_root=root, out=lambda *_: None), 2)
            self.assertIn("no fixture folder 'replay-android-web'", err.getvalue())
            self.assertIn("compare two replays with --against", err.getvalue())


def write_folder(root, scen, name, calls, date="2026-01-01", ids=None):
    d = os.path.join(root, scen, name)
    os.makedirs(d)
    meta = {"date": date, "calls": []}
    for n, (op, variables, body) in enumerate(calls, 1):
        req, resp = f"{n:02}-{op}.request.json", f"{n:02}-{op}.response.json"
        with open(os.path.join(d, req), "w") as f:
            json.dump({"operationName": op, "variables": variables}, f)
        with open(os.path.join(d, resp), "w") as f:
            json.dump({"status": 200, "body": body}, f)
        meta["calls"].append({"kind": "graphql", "request": req, "response": resp})
    with open(os.path.join(d, "meta.json"), "w") as f:
        json.dump(meta, f)
    if ids is not None:
        with open(d + ".map.local.json", "w") as f:
            json.dump({"ids": ids}, f)
    return d


class Result:
    def __init__(self, code):
        self.returncode = code


class InstallTests(unittest.TestCase):
    """The replay layout: one folder per scenario, replaced only after a clean import and check."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        r, _, _, _ = RunTests().run_edge()
        self.har = os.path.join(self.root, "x.har")
        r.har.write(self.har)
        self.fixtures = os.path.join(self.root, "fixtures")
        self.scen_dir = os.path.join(self.fixtures, "edge-image")
        self.log = []

    def tearDown(self):
        self.tmp.cleanup()

    def install(self, date, run=None):
        import subprocess
        def real(cmd, **kw):
            # scrub.py with no local identity config, so the test doesn't depend on this machine
            if cmd[2] in ("import", "check"):
                cmd = cmd + ["--config", os.path.join(self.root, "none.json")]
            return subprocess.run(cmd, capture_output=True, **kw)
        return refresh.import_and_install(self.har, "edge-image", date, "test", self.fixtures,
                                          run=run or real, log=self.log.append)

    def listing(self):
        return sorted(os.listdir(self.scen_dir))

    def test_writes_undated_folder_and_map(self):
        self.assertEqual(self.install("2026-01-01"), 0)
        self.assertEqual(self.listing(), ["replay-desktop-web", "replay-desktop-web.map.local.json"])
        with open(os.path.join(self.scen_dir, "replay-desktop-web", "meta.json")) as f:
            self.assertEqual(json.load(f)["date"], "2026-01-01")

    def test_second_run_replaces_without_force(self):
        self.assertEqual(self.install("2026-01-01"), 0)
        stale = os.path.join(self.scen_dir, "replay-desktop-web", "stale.json")
        open(stale, "w").close()
        self.assertEqual(self.install("2026-01-02"), 0)
        self.assertEqual(self.listing(), ["replay-desktop-web", "replay-desktop-web.map.local.json"])
        self.assertFalse(os.path.exists(stale))
        with open(os.path.join(self.scen_dir, "replay-desktop-web", "meta.json")) as f:
            self.assertEqual(json.load(f)["date"], "2026-01-02")

    def test_failed_check_keeps_previous_replay(self):
        self.assertEqual(self.install("2026-01-01"), 0)
        import subprocess

        def failing_check(cmd, **kw):
            if cmd[2] == "check":
                return Result(1)
            return subprocess.run(cmd + ["--config", os.path.join(self.root, "none.json")],
                                  capture_output=True, **kw)
        self.assertEqual(self.install("2026-01-02", run=failing_check), 1)
        self.assertEqual(self.listing(), ["replay-desktop-web", "replay-desktop-web.map.local.json"])
        with open(os.path.join(self.scen_dir, "replay-desktop-web", "meta.json")) as f:
            self.assertEqual(json.load(f)["date"], "2026-01-01")
        self.assertTrue(any("previous replay left as it was" in l for l in self.log))

    def test_failed_import_keeps_previous_replay(self):
        self.assertEqual(self.install("2026-01-01"), 0)
        self.assertEqual(self.install("2026-01-02", run=lambda cmd, **kw: Result(3)), 3)
        self.assertEqual(self.listing(), ["replay-desktop-web", "replay-desktop-web.map.local.json"])

    def test_install_replay_swaps_folder_and_map(self):
        os.makedirs(os.path.join(self.scen_dir, "replay-desktop-web"))
        open(os.path.join(self.scen_dir, "replay-desktop-web", "old.json"), "w").close()
        new = os.path.join(self.root, "new")
        os.makedirs(new)
        open(os.path.join(new, "fresh.json"), "w").close()
        with open(new + ".map.local.json", "w") as f:
            f.write("{}")
        refresh.install_replay(new, new + ".map.local.json", self.scen_dir)
        self.assertEqual(os.listdir(os.path.join(self.scen_dir, "replay-desktop-web")), ["fresh.json"])
        self.assertEqual(self.listing(), ["replay-desktop-web", "replay-desktop-web.map.local.json"])


    def test_other_source_writes_its_own_folder(self):
        self.assertEqual(self.install("2026-01-01"), 0)
        import subprocess

        def real(cmd, **kw):
            return subprocess.run(cmd + ["--config", os.path.join(self.root, "none.json")], capture_output=True, **kw)
        self.assertEqual(refresh.import_and_install(self.har, "edge-image", "2026-01-02", "test", self.fixtures,
                                                    run=real, log=self.log.append, source="replay-android-web"), 0)
        self.assertEqual(self.listing(), ["replay-android-web", "replay-android-web.map.local.json",
                                          "replay-desktop-web", "replay-desktop-web.map.local.json"])
        with open(os.path.join(self.scen_dir, "replay-android-web", "meta.json")) as f:
            meta = json.load(f)
        self.assertEqual(meta["date"], "2026-01-02")
        self.assertEqual(meta.get("source"), {"client": "replay", "version": "android-web"})
        with open(os.path.join(self.scen_dir, "replay-desktop-web", "meta.json")) as f:
            self.assertEqual(json.load(f)["date"], "2026-01-01")  # the other replay is untouched


if __name__ == "__main__":
    unittest.main()
