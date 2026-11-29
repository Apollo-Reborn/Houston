import base64
import io
import json
import os
import re
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import check  # noqa: E402
import scrub  # noqa: E402

# A fake JWT-shaped token: header {"alg":"HS256","typ":"JWT"}, payload {"sub":"t2_realme99"}.
JWT = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJ0Ml9yZWFsbWU5OSJ9.c2lnbmF0dXJlc2lnbmF0dXJl"
REAL_USER = "realcapturer"
REAL_UID = "t2_realme99"
REAL_EMAIL = "real.capturer@example.com"
OTHER_USER = "SomeOtherUser"
OTHER_UID = "t2_otherusr1"
POST = "abc1234"
POST2 = "def5678"
OWN_POST = "own9999"
COMMENT = "cmt00001"
COMMENT2 = "cmt00002"
UNSEEN_POST = "zz9unseen"
COMMENT3 = "cmt00003"
UNRETURNED = "cmt00004"
SECRET_TITLE = "Someone else's very real title"
SECRET_BODY = "Something another person wrote about their day"
OWN_TEXT = "Test post in my own private subreddit"
MEDIA_ID = "abcdefghij123"
SIGNED_MEDIA = (f"https://preview.redd.it/funny-title-v0-{MEDIA_ID}.jpg"
                "?width=640&format=pjpg&auto=webp&s=0123456789abcdef0123456789abcdef")


def b64(s):
    return base64.b64encode(s.encode()).decode()


def header_list(d):
    return [{"name": k, "value": v} for k, v in d.items()]


REQ_HEADERS = {
    "Authorization": f"Bearer {JWT}",
    "Cookie": f"token_v2={JWT}; loid=000000000abc.2.1700000000.Z0FBQUFBQmxsbG9pZA; reddit_session={JWT}",
    "x-reddit-device-id": "11111111-2222-3333-4444-555555555555",
    "X-Reddit-P-Device-ID": "66666666-7777-8888-9999-000000000000",
    "Client-Vendor-ID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
    "x-reddit-loid": "000000000abc.2.1700000000",
    "Content-Type": "application/json",
    "Accept": "application/json",
    "User-Agent": "Reddit/Version 2026.47.0/Build 123/iOS Version 26.1",
}
RESP_HEADERS = {
    "Content-Type": "application/json; charset=utf-8",
    "Set-Cookie": f"session_tracker=abcdefghijk; token_v2={JWT}",
    "x-ratelimit-remaining": "742",
    "x-ratelimit-used": "8",
    "x-ratelimit-reset": "300",
    "x-reddit-session": "secret-session",
}


def entry(method, url, req_body, resp_body, req_headers=REQ_HEADERS, resp_headers=RESP_HEADERS, raw_body=None):
    e = {
        "request": {"method": method, "url": url, "headers": header_list(req_headers)},
        "response": {"status": 200, "headers": header_list(resp_headers),
                     "content": {"mimeType": "application/json", "text": json.dumps(resp_body)}},
    }
    if req_body is not None:
        e["request"]["postData"] = {"mimeType": "application/json", "text": json.dumps(req_body)}
    if raw_body is not None:
        e["request"]["postData"] = {"mimeType": "application/x-www-form-urlencoded", "text": raw_body}
    return e


def gql(op, variables):
    return {"operationName": op, "variables": variables,
            "extensions": {"persistedQuery": {"version": 1, "sha256Hash": "a" * 64}}}


def redditor(name, uid):
    return {"__typename": "Redditor", "id": uid, "name": name, "displayName": name,
            "prefixedName": f"u/{name}",
            "snoovatarIcon": {"url": f"https://i.redd.it/snoovatar/avatars/{uid}-avatar.png"}}


def build_har():
    comments_reply = {"data": {"postInfoById": {
        "__typename": "SubredditPost", "id": f"t3_{POST}", "title": SECRET_TITLE,
        "permalink": f"/r/pics/comments/{POST}/someone_elses_very_real_title/",
        "authorInfo": dict(redditor(OTHER_USER, OTHER_UID), attributes={"redditHandleInfo": {
            "__typename": "RedditHandleInfo", "username": OTHER_USER, "displayName": "Fancy Display Name",
            "prefixedUsername": f"u/{OTHER_USER}"}}),
        "authorFlair": {"__typename": "AuthorFlair", "text": "my custom flair",
                        "richtext": json.dumps([{"e": "text", "t": "my custom flair"}])},
        "subreddit": {"__typename": "Subreddit", "id": "t5_2qh0u", "name": "pics", "prefixedName": "r/pics"},
        "content": {"markdown": SECRET_BODY, "preview": SECRET_BODY,
                    "richtext": json.dumps({"document": [{"e": "par", "c": [{"e": "text", "t": SECRET_BODY}]}]})},
        "media": {"previewMediaId": MEDIA_ID,
                  "still": {"source": {"url": SIGNED_MEDIA, "dimensions": {"width": 640, "height": 480}}}},
        "elements": [{"__typename": "CommentForestPlaceholderFeedElement", "id": f"t3_{POST}_comment_forest"},
                     {"__typename": "Other", "id": "comment_forest_load_more"}],
        "liveCommentsWebsocket": f"wss://ws-0123.wss.redditmedia.com/link/{POST}?m=AQAAsecretwebsockettoken",
        "commentForest": {"trees": [
            {"depth": 0, "parentId": None, "more": None, "node": {
                "__typename": "Comment", "id": f"t1_{COMMENT}",
                "permalink": f"/r/pics/comments/{POST}/someone_elses_very_real_title/{COMMENT}/",
                "authorInfo": redditor(REAL_USER, REAL_UID),
                "content": {"markdown": f"Reply from me, email {REAL_EMAIL}", "preview": "x",
                            "richtext": "{\"document\":[]}"}}},
            {"depth": 0, "parentId": None, "node": None,
             "more": {"cursor": b64(f"t1_{COMMENT2}"), "count": 3}},
            {"depth": 1, "parentId": f"t1_{COMMENT}", "node": None,
             "more": {"cursor": f"commenttree:{UNSEEN_POST},::1:d1:t1_{COMMENT2}", "count": 1}},
        ]},
    }}, "extensions": {"traceID": "0123abcd"}}

    feed_reply = {"data": {"subredditInfoByName": {"elements": {
        "edges": [
            {"node": {"__typename": "SubredditPost", "id": f"t3_{POST}", "title": SECRET_TITLE,
                      "authorInfo": redditor(OTHER_USER, OTHER_UID),
                      "subreddit": {"name": "pics", "id": "t5_2qh0u"}}},
            {"node": {"__typename": "SubredditPost", "id": f"t3_{POST2}", "title": "Another stranger's title",
                      "authorInfo": redditor("ThirdPerson", "t2_thirdp42"),
                      "subreddit": {"name": "pics", "id": "t5_2qh0u"}}},
        ],
        "pageInfo": {"endCursor": b64(f"t3_{POST2}"), "hasNextPage": True},
    }}}}

    account_reply = {"data": {"identity": {
        "__typename": "Identity",
        "email": REAL_EMAIL, "isEmailVerified": True, "phoneNumber": "+15555550123",
        "redditor": redditor(REAL_USER, REAL_UID),
        "preferences": {"countryCode": "US", "geopopular": "US", "isNsfwEnabled": False,
                        "pushToken": "deadbeefcafebabe"},
        "profile": {"__typename": "Profile", "title": "Real Capturer", "publicDescriptionText": "My real bio"},
    }}}

    legacy_reply = [
        {"kind": "Listing", "data": {"modhash": "abcdef0123456789abcdef", "children": [{"kind": "t3", "data": {
            "id": POST, "name": f"t3_{POST}", "title": SECRET_TITLE, "selftext": SECRET_BODY,
            "selftext_html": "&lt;div class=\"md\"&gt;&lt;p&gt;" + SECRET_BODY + "&lt;/p&gt;&lt;/div&gt;",
            "author": OTHER_USER, "author_fullname": OTHER_UID, "subreddit": "pics", "subreddit_id": "t5_2qh0u",
            "author_flair_text": "my custom flair", "link_flair_text": "Mod Defined",
            "author_flair_richtext": [{"e": "text", "t": "my custom flair"}],
            "permalink": f"/r/pics/comments/{POST}/someone_elses_very_real_title/",
            "url": f"https://www.reddit.com/r/pics/comments/{POST}/someone_elses_very_real_title/",
            "preview": {"images": [{"id": MEDIA_ID, "source": {"url": SIGNED_MEDIA, "width": 640, "height": 480}}]},
        }}]}},
        {"kind": "Listing", "data": {"children": [
            {"kind": "t1", "data": {"id": COMMENT, "name": f"t1_{COMMENT}", "link_id": f"t3_{POST}",
                                    "parent_id": f"t3_{POST}", "author": REAL_USER, "author_fullname": REAL_UID,
                                    "body": f"Reply from me, email {REAL_EMAIL}", "subreddit": "pics",
                                    "body_html": "&lt;p&gt;x&lt;/p&gt;"}},
            {"kind": "more", "data": {"id": COMMENT2, "name": f"t1_{COMMENT2}", "parent_id": f"t3_{POST}",
                                      "children": [COMMENT2]}},
        ]}},
    ]

    own_reply = {"data": {"postsInfoByIds": [{
        "__typename": "SubredditPost", "id": f"t3_{OWN_POST}", "title": OWN_TEXT,
        "content": {"markdown": OWN_TEXT},
        "authorInfo": redditor(REAL_USER, REAL_UID),
        "subreddit": {"name": "HoustonPrivateTest", "id": "t5_privat1"},
    }]}}

    morechildren_reply = {"json": {"errors": [], "data": {"things": [{"kind": "t1", "data": {
        "id": COMMENT3, "name": f"t1_{COMMENT3}", "link_id": f"t3_{POST}", "parent_id": f"t1_{COMMENT}",
        "author": OTHER_USER, "body": SECRET_BODY, "subreddit": "pics"}}]}}}

    entries = [
        entry("GET", "https://events.reddit.com/v2?token=x", None, {"ok": True}),
        entry("POST", "https://gql-fed.reddit.com/",
              gql("PostInfoByIdComments", {"id": f"t3_{POST}",
                                           "pdpConsistencyToken": "1B2C3D4E-0000-1111-2222-333344445555"}),
              comments_reply),
        entry("POST", "https://cf.gql-fed.reddit.com/",
              gql("SubredditFeedSdui", {"subredditName": "pics", "after": b64(f"t3_{POST}")}), feed_reply),
        entry("POST", "https://gql-fed.reddit.com/", gql("GetAccount", {}), account_reply),
        entry("GET", f"https://oauth.reddit.com/comments/{POST}.json?raw_json=1&access_token=xyz&limit=50",
              None, legacy_reply),
        entry("POST", "https://www.reddit.com/svc/shreddit/graphql",
              {"operation": "PostsByIds", "variables": {"ids": [f"t3_{OWN_POST}"]}, "csrf_token": "csrfcsrfcsrf"},
              own_reply),
        entry("POST", "https://oauth.reddit.com/api/morechildren.json", None, morechildren_reply,
              raw_body=f"api_type=json&children={COMMENT3}%2C{UNRETURNED}&id=t1_{COMMENT}&limit_children=0"
                       f"&link_id=t3_{POST}&raw_json=1&sort=top&uh=abcdef0123456789abcdef"),
        entry("GET", "https://www.redditstatic.com/shreddit/en-US/app.js", None, {"x": 1}),
    ]
    return {"log": {"version": "1.2", "creator": {"name": "Proxyman"}, "entries": entries}}


CONFIG = {
    "accounts": [{"username": REAL_USER, "user_id": REAL_UID, "email": REAL_EMAIL,
                  "display_name": "Real Capturer"}],
    "keep_text_subreddits": ["HoustonPrivateTest"],
}

FORBIDDEN = [REAL_USER, "realme99", REAL_EMAIL, OTHER_USER, "otherusr1", "ThirdPerson", "thirdp42",
             POST, POST2, COMMENT, COMMENT2, SECRET_TITLE, SECRET_BODY, "Another stranger", "someone_elses",
             "eyJ", "token_v2", "reddit_session", "loid", "csrf", "x-reddit", "Client-Vendor", "Bearer",
             "0123456789abcdef0123", "funny-title", MEDIA_ID, "secretwebsocket", "My real bio", "Real Capturer",
             "+15555550123", "deadbeefcafebabe", "1B2C3D4E", "abcdef0123456789abcdef", "session_tracker",
             "User-Agent", "Reddit/Version",
             "my custom flair", "Fancy Display", UNSEEN_POST,
             COMMENT3, UNRETURNED]


class ScrubTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="houston-scrub-test-")
        cls.har_path = os.path.join(cls.tmp, "capture.har")
        with open(cls.har_path, "w") as f:
            json.dump(build_har(), f)
        cls.config_path = os.path.join(cls.tmp, "scrub.local.json")
        with open(cls.config_path, "w") as f:
            json.dump(CONFIG, f)
        cls.out_root = os.path.join(cls.tmp, "fixtures")
        cls.out = scrub.import_har(cls.har_path, "post-detail", "ios-2026.47", "2026-11-23",
                                   "api-key-free-ratelimited", cls.out_root, cls.config_path, log=io.StringIO())
        with open(os.path.join(cls.out_root, "post-detail", "ios-2026.47-2026-11-23.map.local.json")) as f:
            cls.map = json.load(f)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def load(self, name):
        with open(os.path.join(self.out, name)) as f:
            return json.load(f)

    def all_text(self):
        chunks = []
        for root, _, names in os.walk(self.out):
            for n in names:
                with open(os.path.join(root, n)) as f:
                    chunks.append(f.read())
        return "\n".join(chunks)

    def fake(self, fullname):
        return self.map["ids"][fullname]

    # --- layout
    def test_layout_and_meta(self):
        names = sorted(os.listdir(self.out))
        self.assertEqual(names, [
            "01-PostInfoByIdComments.request.json", "01-PostInfoByIdComments.response.json",
            "02-SubredditFeedSdui.request.json", "02-SubredditFeedSdui.response.json",
            "03-GetAccount.request.json", "03-GetAccount.response.json",
            "04-PostsByIds.request.json", "04-PostsByIds.response.json",
            "expected", "meta.json"])
        meta = self.load("meta.json")
        self.assertEqual(meta["source"], {"client": "ios", "version": "2026.47"})
        self.assertEqual(meta["date"], "2026-11-23")
        self.assertEqual(meta["account_type"], "api-key-free-ratelimited")
        self.assertIn("gql-fed.reddit.com", meta["hosts"])
        self.assertNotIn("events.reddit.com", meta["hosts"])
        self.assertEqual(meta["scrubber_version"], scrub.SCRUBBER_VERSION)
        self.assertEqual(sorted(os.listdir(os.path.join(self.out, "expected"))),
                         ["api-morechildren.json", f"comments-{self.fake('t3_' + POST)}.json"])

    # --- cleanliness
    def test_no_sensitive_strings(self):
        text = self.all_text()
        for s in FORBIDDEN:
            self.assertNotIn(s.lower(), text.lower(), f"{s!r} survived scrubbing")

    def test_check_passes_on_output(self):
        findings = check.check_paths([self.out], local_config=self.config_path, out=None)
        self.assertEqual([str(f) for f in findings], [])
        findings = check.check_paths([self.out_root], local_config=self.config_path, strict=False, out=None)
        self.assertEqual([str(f) for f in findings], [])

    def test_headers_allowlisted(self):
        req = self.load("01-PostInfoByIdComments.request.json")
        resp = self.load("01-PostInfoByIdComments.response.json")
        self.assertEqual(set(req["headers"]), {"content-type", "accept"})
        self.assertEqual(set(resp["headers"]),
                         {"content-type", "x-ratelimit-remaining", "x-ratelimit-used", "x-ratelimit-reset"})
        self.assertEqual(resp["headers"]["x-ratelimit-remaining"], "742")

    def test_request_fields(self):
        req = self.load("01-PostInfoByIdComments.request.json")
        self.assertEqual(req["operationName"], "PostInfoByIdComments")
        self.assertEqual(req["extensions"]["persistedQuery"]["sha256Hash"], "a" * 64)
        self.assertEqual(req["variables"]["pdpConsistencyToken"], scrub.FAKE_UUID)
        web = self.load("04-PostsByIds.request.json")
        self.assertEqual(web["operationName"], "PostsByIds")
        self.assertNotIn("csrf_token", web)

    # --- identity
    def test_identity_placeholders(self):
        acct = self.load("03-GetAccount.response.json")["body"]["data"]["identity"]
        self.assertEqual(acct["redditor"]["name"], "houston_test_user")
        self.assertEqual(acct["redditor"]["id"], "t2_000001")
        self.assertEqual(acct["redditor"]["prefixedName"], "u/houston_test_user")
        self.assertEqual(acct["email"], scrub.REDACTED)
        self.assertEqual(acct["phoneNumber"], scrub.REDACTED)
        self.assertTrue(acct["isEmailVerified"])
        self.assertNotIn("pushToken", acct["preferences"])
        self.assertFalse(acct["preferences"]["isNsfwEnabled"])
        self.assertEqual(acct["preferences"]["geopopular"], scrub.REDACTED)
        self.assertEqual(acct["preferences"]["countryCode"], scrub.REDACTED)

    def test_other_users(self):
        post = self.load("01-PostInfoByIdComments.response.json")["body"]["data"]["postInfoById"]
        self.assertRegex(post["authorInfo"]["name"], r"^user_\d+$")
        legacy = self.load(self.expected_name())
        self.assertEqual(legacy[0]["data"]["children"][0]["data"]["author"], post["authorInfo"]["name"])
        self.assertEqual(legacy[1]["data"]["children"][0]["data"]["author"], "houston_test_user")

    def test_text_placeholders_and_allowlist(self):
        post = self.load("01-PostInfoByIdComments.response.json")["body"]["data"]["postInfoById"]
        self.assertEqual(post["title"], scrub.PH_TITLE)
        self.assertEqual(post["content"]["markdown"], scrub.PH_TEXT)
        self.assertEqual(json.loads(post["content"]["richtext"])["document"][0]["e"], "par")
        self.assertIn("/placeholder_title/", post["permalink"])
        own = self.load("04-PostsByIds.response.json")["body"]["data"]["postsInfoByIds"][0]
        self.assertEqual(own["title"], OWN_TEXT)
        self.assertEqual(own["content"]["markdown"], OWN_TEXT)
        legacy = self.load(self.expected_name())[0]["data"]["children"][0]["data"]
        self.assertEqual(legacy["selftext"], scrub.PH_TEXT)
        self.assertTrue(legacy["selftext_html"].startswith("&lt;div"))
        self.assertEqual(self.load(self.expected_name())[0]["data"]["modhash"], "")

    # --- IDs line up
    def expected_name(self):
        (name,) = [n for n in os.listdir(os.path.join(self.out, "expected")) if n.startswith("comments-")]
        return os.path.join("expected", name)

    def test_ids_consistent(self):
        fake_post = self.fake(f"t3_{POST}")
        self.assertRegex(fake_post, r"^[0-9a-z]{7}$")
        req = self.load("01-PostInfoByIdComments.request.json")
        resp = self.load("01-PostInfoByIdComments.response.json")["body"]["data"]["postInfoById"]
        legacy = self.load(self.expected_name())
        lpost = legacy[0]["data"]["children"][0]["data"]
        self.assertEqual(req["variables"]["id"], f"t3_{fake_post}")
        self.assertEqual(resp["id"], f"t3_{fake_post}")
        self.assertEqual(lpost["name"], f"t3_{fake_post}")
        self.assertEqual(lpost["id"], fake_post)
        self.assertIn(f"/comments/{fake_post}/", lpost["permalink"])
        self.assertIn(f"/comments/{fake_post}/", lpost["url"])
        self.assertEqual(self.expected_name(), f"expected/comments-{fake_post}.json")
        fake_c = self.fake(f"t1_{COMMENT}")
        self.assertEqual(resp["commentForest"]["trees"][0]["node"]["id"], f"t1_{fake_c}")
        lc = legacy[1]["data"]["children"][0]["data"]
        self.assertEqual(lc["name"], f"t1_{fake_c}")
        self.assertEqual(lc["link_id"], f"t3_{fake_post}")
        self.assertEqual(lpost["author_fullname"], resp["authorInfo"]["id"])
        self.assertEqual(lpost["subreddit_id"], resp["subreddit"]["id"])
        self.assertEqual(legacy[1]["data"]["children"][1]["data"]["children"], [self.fake(f"t1_{COMMENT2}")])

    def test_cursors(self):
        req = self.load("02-SubredditFeedSdui.request.json")
        self.assertEqual(base64.b64decode(req["variables"]["after"]).decode(), f"t3_{self.fake(f't3_{POST}')}")
        resp = self.load("02-SubredditFeedSdui.response.json")["body"]["data"]["subredditInfoByName"]["elements"]
        self.assertEqual(base64.b64decode(resp["pageInfo"]["endCursor"]).decode(),
                         resp["edges"][1]["node"]["id"])
        more = self.load("01-PostInfoByIdComments.response.json")["body"]["data"]["postInfoById"][
            "commentForest"]["trees"][1]["more"]["cursor"]
        self.assertEqual(base64.b64decode(more).decode(), f"t1_{self.fake(f't1_{COMMENT2}')}")

    def test_flair_and_display_names(self):
        post = self.load("01-PostInfoByIdComments.response.json")["body"]["data"]["postInfoById"]
        self.assertEqual(post["authorFlair"]["text"], scrub.PH_FLAIR)
        handle = post["authorInfo"]["attributes"]["redditHandleInfo"]
        self.assertEqual(handle["displayName"], scrub.PH_NAME)
        self.assertEqual(handle["username"], post["authorInfo"]["name"])
        legacy = self.load(self.expected_name())[0]["data"]["children"][0]["data"]
        self.assertEqual(legacy["author_flair_text"], scrub.PH_FLAIR)
        self.assertEqual(legacy["author_flair_richtext"][0], {"e": "text", "t": scrub.PH_FLAIR})
        self.assertEqual(legacy["link_flair_text"], "Mod Defined")

    def test_composite_ids(self):
        els = self.load("01-PostInfoByIdComments.response.json")["body"]["data"]["postInfoById"]["elements"]
        self.assertEqual(els[0]["id"], f"t3_{self.fake('t3_' + POST)}_comment_forest")
        self.assertEqual(els[1]["id"], "comment_forest_load_more")

    def test_morechildren(self):
        meta = self.load("meta.json")
        (call,) = [c for c in meta["calls"] if c.get("expected") == "expected/api-morechildren.json"]
        req = call["request"]
        self.assertEqual((req["method"], req["host"], req["path"]), ("POST", "oauth.reddit.com",
                                                                     "/api/morechildren.json"))
        form = req["form"]
        self.assertNotIn("uh", form)
        self.assertEqual(form["children"],
                         f"{self.fake('t1_' + COMMENT3)},{self.fake('t1_' + UNRETURNED)}")
        self.assertEqual(form["id"], f"t1_{self.fake('t1_' + COMMENT)}")
        self.assertEqual(form["link_id"], f"t3_{self.fake('t3_' + POST)}")
        self.assertEqual((form["sort"], form["limit_children"]), ("top", "0"))
        thing = self.load("expected/api-morechildren.json")["json"]["data"]["things"][0]["data"]
        self.assertEqual(thing["id"], self.fake("t1_" + COMMENT3))
        self.assertEqual(thing["link_id"], form["link_id"])
        self.assertEqual(thing["body"], scrub.PH_TEXT)
        self.assertRegex(thing["author"], r"^user_\d+$")

    def test_comment_tree_cursor(self):
        trees = self.load("01-PostInfoByIdComments.response.json")["body"]["data"]["postInfoById"][
            "commentForest"]["trees"]
        cursor = trees[2]["more"]["cursor"]
        self.assertEqual(cursor, f"commenttree:{self.fake('t3_' + UNSEEN_POST)},::1:d1:"
                                 f"t1_{self.fake('t1_' + COMMENT2)}")

    def test_media_urls(self):
        post = self.load("01-PostInfoByIdComments.response.json")["body"]["data"]["postInfoById"]
        url = post["media"]["still"]["source"]["url"]
        self.assertTrue(url.startswith("https://preview.redd.it/"), url)
        self.assertIn("width=640", url)
        self.assertIn("format=pjpg", url)
        self.assertNotIn("s=", url.split("?", 1)[1].replace("width", "").replace("format", ""))
        path = url.split("?")[0]
        self.assertTrue(path.endswith(".jpg"))
        self.assertEqual(post["media"]["still"]["source"]["dimensions"], {"width": 640, "height": 480})
        stem = path.rsplit("/", 1)[1][:-4]
        self.assertEqual(post["media"]["previewMediaId"], stem)
        legacy = self.load(self.expected_name())[0]["data"]["children"][0]["data"]
        self.assertEqual(legacy["preview"]["images"][0]["source"]["url"], url)
        self.assertEqual(legacy["preview"]["images"][0]["id"], stem)
        self.assertNotIn("?", post["liveCommentsWebsocket"])
        comment_author = post["commentForest"]["trees"][0]["node"]["authorInfo"]
        self.assertNotEqual(post["authorInfo"]["snoovatarIcon"]["url"], comment_author["snoovatarIcon"]["url"])

    def test_map_written_beside_output(self):
        self.assertEqual(self.map["users"][REAL_USER], "houston_test_user")
        self.assertIn(f"t3_{POST}", self.map["ids"])

    # --- the check on its own
    def test_check_fails_on_unscrubbed_copy(self):
        raw = os.path.join(self.tmp, "raw")
        os.makedirs(raw, exist_ok=True)
        for i, e in enumerate(build_har()["log"]["entries"]):
            with open(os.path.join(raw, f"{i:02d}.json"), "w") as f:
                json.dump({"headers": {h["name"]: h["value"] for h in e["request"]["headers"]},
                           "body": json.loads(e["response"]["content"]["text"])}, f)
        with_cfg = check.check_paths([raw], local_config=self.config_path, out=None)
        labels = {f.label for f in with_cfg}
        for expected in ("JWT", "Bearer token", "token_v2", "loid", "header not on allowlist", "email address",
                         "real username", "real account ID"):
            self.assertIn(expected, labels)
        # CI has no local config: pattern checks alone must still fail.
        without = check.check_paths([raw], local_config=os.path.join(self.tmp, "missing.json"), out=None)
        self.assertTrue(without)
        buf = io.StringIO()
        self.assertEqual(check.report(without, out=buf), 1)
        self.assertIn("00.json", buf.getvalue())

    def test_check_finds_base64_hidden_identity(self):
        d = os.path.join(self.tmp, "hidden")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "x.json"), "w") as f:
            json.dump({"after": b64(f"{REAL_UID}")}, f)
        findings = check.check_paths([d], local_config=self.config_path, out=None)
        self.assertTrue(any("base64" in f.path for f in findings))

    def test_strict_flags_local_maps(self):
        findings = check.check_paths([self.out_root], local_config=self.config_path, strict=True, out=None)
        self.assertTrue(any(f.label == "local-only file present" for f in findings))

    def test_import_fails_closed(self):
        # A secret the scrubber's rules don't know about, only the check's config does.
        cfg = dict(CONFIG, extra_secrets=[])
        cfg_path = os.path.join(self.tmp, "cfg2.json")
        with open(cfg_path, "w") as f:
            json.dump(cfg, f)
        har = build_har()
        leak = {"data": {"note": "contact real.capturer at mail dot com"}}
        har["log"]["entries"].append(entry("POST", "https://gql-fed.reddit.com/", gql("Leak", {}), leak))
        har_path = os.path.join(self.tmp, "leak.har")
        with open(har_path, "w") as f:
            json.dump(har, f)
        # Make the check's identity list include a string the scrubber won't touch.
        cfg_check = dict(cfg, extra_secrets=["mail dot com"])
        orig = check.load_local_identities

        def patched(path):
            return orig(cfg_check_path)
        cfg_check_path = os.path.join(self.tmp, "cfg3.json")
        with open(cfg_check_path, "w") as f:
            json.dump(cfg_check, f)
        check.load_local_identities = patched
        try:
            out_root = os.path.join(self.tmp, "fixtures-leak")
            with self.assertRaises(SystemExit):
                scrub.import_har(har_path, "leak", "ios-2026.47", "2026-11-23", "x", out_root, cfg_path,
                                 log=io.StringIO())
        finally:
            check.load_local_identities = orig
        scen = os.path.join(out_root, "leak")
        leftovers = [n for n in os.listdir(scen) if not n.endswith(".map.local.json")]
        self.assertEqual(leftovers, [])


class SubredditNamedLikeAccountTest(unittest.TestCase):
    """A private test subreddit whose name equals a capturing account's username."""

    SHARED = "SharedName42"
    MAIN = "mainaccount7"

    def run_scrub(self, renames=None):
        cfg = {"accounts": [{"username": self.MAIN, "user_id": "t2_mainacct1"},
                            {"username": self.SHARED, "user_id": "t2_sharedac1"}],
               "keep_text_subreddits": [self.SHARED.lower()],  # different case on purpose
               "subreddit_renames": renames or {}, "extra_secrets": []}
        sc = scrub.Scrubber(cfg)
        legacy = {"kind": "Listing", "data": {"children": [{"kind": "t3", "data": {
            "name": "t3_sub0001", "id": "sub0001", "subreddit": self.SHARED,
            "subreddit_name_prefixed": "r/" + self.SHARED, "author": self.MAIN,
            "title": "Kept title by " + self.MAIN,
            "selftext": "Kept **markdown**, see r/" + self.SHARED + " and u/" + self.MAIN,
            "permalink": f"/r/{self.SHARED}/comments/sub0001/kept_title/",
            "url": f"https://www.reddit.com/r/{self.SHARED}/comments/sub0001/kept_title/"}}]}}
        graphql = {"data": {"postInfoById": {"__typename": "SubredditPost", "id": "t3_sub0002",
                   "title": "Kept GraphQL title",
                   "subreddit": {"__typename": "Subreddit", "id": "t5_subid01", "name": self.SHARED,
                                 "prefixedName": "r/" + self.SHARED},
                   "content": {"markdown": "Body mentioning " + self.SHARED}}}}
        about = {"kind": "t5", "data": {"display_name": self.SHARED,
                                        "display_name_prefixed": "r/" + self.SHARED}}
        for node in (legacy, graphql, about):
            sc.collect(node)
        return [sc.scrub(n) for n in (legacy, graphql, about)]

    def test_subreddit_gets_subreddit_placeholder_and_text_is_kept(self):
        legacy, graphql, about = self.run_scrub()
        post = legacy["data"]["children"][0]["data"]
        self.assertEqual(post["subreddit"], "houston_test_sub")
        self.assertEqual(post["subreddit_name_prefixed"], "r/houston_test_sub")
        self.assertEqual(post["permalink"], "/r/houston_test_sub/comments/" + post["id"] + "/kept_title/")
        self.assertIn("/r/houston_test_sub/", post["url"])
        self.assertEqual(post["title"], "Kept title by houston_test_user")
        self.assertEqual(post["selftext"], "Kept **markdown**, see r/houston_test_sub and u/houston_test_user")
        gpost = graphql["data"]["postInfoById"]
        self.assertEqual(gpost["title"], "Kept GraphQL title")
        self.assertEqual(gpost["subreddit"]["name"], "houston_test_sub")
        self.assertEqual(gpost["subreddit"]["prefixedName"], "r/houston_test_sub")
        # A bare mention of the name is the account's, so it stays the user placeholder.
        self.assertEqual(gpost["content"]["markdown"], "Body mentioning houston_test_alt")
        self.assertEqual(about["data"]["display_name"], "houston_test_sub")
        self.assertEqual(about["data"]["display_name_prefixed"], "r/houston_test_sub")
        self.assertNotIn(self.SHARED.lower(), json.dumps([legacy, graphql, about]).lower())

    def test_graphql_name_variable(self):
        sc = scrub.Scrubber({"accounts": [{"username": self.SHARED}], "keep_text_subreddits": []})
        for op, want in (("FetchStructuredStyleAndWidgets", "houston_test_sub"),
                         ("RedditorInfoByName", "houston_test_user")):
            req = {"operationName": op, "variables": {"name": self.SHARED}}
            sreq = sc.scrub(req)
            sc.fix_sub_variables(req, sreq)
            self.assertEqual(sreq["variables"]["name"], want, op)

    def test_names_glued_into_slugs_and_text(self):
        for renames, slug_fake in (({}, "houston_test_sub"), ({self.SHARED: "HoustonPrivateTest"}, "houstonprivatetest")):
            sc = scrub.Scrubber({"accounts": [{"username": self.MAIN}, {"username": self.SHARED}],
                                 "keep_text_subreddits": [self.SHARED], "subreddit_renames": renames})
            post = {"kind": "t3", "data": {"name": "t3_sub0003", "subreddit": self.SHARED,
                    "title": "The r" + self.SHARED + " lounge",
                    "permalink": f"/r/{self.SHARED}/comments/sub0003/r{self.SHARED.lower()}_lounge/",
                    "selftext": "Hi from " + self.MAIN.upper() + "Fan"}}
            sc.collect(post)
            out = sc.scrub(post)["data"]
            self.assertTrue(out["permalink"].endswith(f"/r{slug_fake}_lounge/"), out["permalink"])
            self.assertEqual(out["selftext"], "Hi from houston_test_userFan")
            self.assertNotIn(self.SHARED.lower(), json.dumps(out).lower())
            self.assertNotIn(self.MAIN.lower(), json.dumps(out).lower())

    def test_check_matches_names_as_substrings(self):
        tmp = tempfile.mkdtemp()
        try:
            cfg = os.path.join(tmp, "scrub.local.json")
            with open(cfg, "w") as f:
                json.dump({"accounts": [{"username": self.SHARED}, {"username": "abc"}],
                           "subreddit_renames": {self.SHARED: "TestSubreddit"}}, f)
            fx = os.path.join(tmp, "fx")
            os.mkdir(fx)
            with open(os.path.join(fx, "a.json"), "w") as f:
                json.dump({"permalink": f"/r/TestSubreddit/comments/000001/r{self.SHARED.lower()}_lounge/",
                           "other": "fabcd and abcde"}, f)  # 'abc' is under 4 characters: words only
            labels = sorted({x.label for x in check.check_paths([fx], local_config=cfg, out=None)})
            self.assertEqual(labels, ["real username", "renamed subreddit"])
            findings = check.check_paths([fx], local_config=cfg, out=None)
            self.assertTrue(all(x.path == "$.permalink" for x in findings))
        finally:
            shutil.rmtree(tmp)

    def test_graphql_names_list_variable(self):
        sc = scrub.Scrubber({"accounts": [{"username": self.MAIN}, {"username": self.SHARED}],
                             "subreddit_renames": {self.SHARED: "TestSubreddit"}})
        req = {"operationName": "SubredditsForNames", "variables": {"names": [self.SHARED, "pics"]}}
        sreq = sc.scrub(req)
        sc.fix_sub_variables(req, sreq)
        self.assertEqual(sreq["variables"]["names"], ["TestSubreddit", "pics"])

    def test_configured_rename_wins(self):
        legacy, graphql, _ = self.run_scrub(renames={self.SHARED: "HoustonPrivateTest"})
        post = legacy["data"]["children"][0]["data"]
        self.assertEqual(post["subreddit"], "HoustonPrivateTest")
        self.assertEqual(post["title"], "Kept title by houston_test_user")
        self.assertEqual(graphql["data"]["postInfoById"]["subreddit"]["prefixedName"], "r/HoustonPrivateTest")


class MoreStubIdsTest(unittest.TestCase):
    """Comment IDs listed only in a legacy `more` stub or a morechildren request."""

    ONLY_HERE = ["19abcdefghijk", "19abcdefghijl", "q1w2e3r"]

    def test_more_stub_children_remapped(self):
        sc = scrub.Scrubber({"accounts": []})
        listing = [{"kind": "Listing", "data": {"children": [
            {"kind": "t1", "data": {"name": "t1_seen0001", "id": "seen0001", "link_id": "t3_post0001",
                                    "body": "x", "replies": {"kind": "Listing", "data": {"children": [
                                        {"kind": "more", "data": {"count": 4, "name": "t1_" + self.ONLY_HERE[0],
                                                                   "id": self.ONLY_HERE[0],
                                                                   "parent_id": "t1_seen0001",
                                                                   "children": ["seen0001"] + self.ONLY_HERE}}]}}}},
            {"kind": "more", "data": {"name": "t1__", "id": "_", "parent_id": "t1_unseen99", "children": []}}]}}]
        sc.collect(listing)
        out = sc.scrub(listing)
        text = json.dumps(out)
        for real in self.ONLY_HERE + ["seen0001", "unseen99"]:
            self.assertNotIn(real, text)
        stub = out[0]["data"]["children"][0]["data"]["replies"]["data"]["children"][0]["data"]
        self.assertTrue(all(c.startswith("0") for c in stub["children"]), stub["children"])
        self.assertEqual(stub["id"], stub["children"][1])
        self.assertEqual(stub["name"], "t1_" + stub["id"])
        self.assertEqual(out[0]["data"]["children"][1]["data"]["id"], "_")
        tmp = tempfile.mkdtemp()
        try:
            for name, data in (("ok.json", out), ("bad.json", listing)):
                with open(os.path.join(tmp, name), "w") as f:
                    json.dump(data, f)
            labels = [(os.path.basename(x.file), x.label) for x in check.check_paths([tmp], out=None)
                      if x.label == "unscrubbed comment ID"]
            self.assertEqual({f for f, _ in labels}, {"bad.json"})
            self.assertEqual(len(labels), 4)  # seen0001 + the three listed only in the stub
        finally:
            shutil.rmtree(tmp)

    def test_morechildren_form_children_only_listed_there(self):
        sc = scrub.Scrubber({"accounts": []})
        req = {"method": "POST", "path": "/api/morechildren.json",
               "form": {"children": ",".join(self.ONLY_HERE), "link_id": "t3_post0002", "id": "stub0001"}}
        for child in req["form"]["children"].split(","):
            sc.register_bare_or_full("t1", child)
        out = sc.scrub(req)
        self.assertTrue(all(c.startswith("0") for c in out["form"]["children"].split(",")), out)
        findings = []
        check._check_child_ids(req["form"]["children"].split(","), "f", "$", findings)
        self.assertEqual(len(findings), 3)


class MetadataCellLinkTests(unittest.TestCase):
    """Feed cells carry the author's name again in `detailsLink`, in its original capitalization."""

    def cells(self):
        return {"edges": [
            {"node": {"cells": [{"__typename": "MetadataCell", "authorName": "u/Mixed-Case-Name",
                                 "detailsString": "u/Mixed-Case-Name", "detailsLink": "Mixed-Case-Name"}]}},
            {"node": {"cells": [{"__typename": "MetadataCell", "detailsString": "r/SomeSubreddit",
                                 "detailsLink": "SomeSubreddit"}]}}]}

    def test_user_link_replaced_and_sub_link_kept(self):
        sc = scrub.Scrubber({"accounts": []})
        node = self.cells()
        sc.collect(node)
        out = sc.scrub(node)
        user_cell = out["edges"][0]["node"]["cells"][0]
        self.assertEqual(user_cell["detailsLink"], user_cell["authorName"][2:])
        self.assertTrue(user_cell["detailsLink"].startswith("user_"))
        self.assertEqual(out["edges"][1]["node"]["cells"][0]["detailsLink"], "SomeSubreddit")
        self.assertNotIn("mixed-case-name", json.dumps(out).lower())

    def test_check_flags_real_user_link(self):
        sc = scrub.Scrubber({"accounts": []})
        node = self.cells()
        sc.collect(node)
        tmp = tempfile.mkdtemp()
        try:
            for name, data in (("ok.json", sc.scrub(node)), ("bad.json", node)):
                with open(os.path.join(tmp, name), "w") as f:
                    json.dump(data, f)
            hits = [os.path.basename(x.file) for x in check.check_paths([tmp], out=None)
                    if x.label == "unscrubbed username in detailsLink"]
            self.assertEqual(hits, ["bad.json"])
        finally:
            shutil.rmtree(tmp)


class CellGroupTextTest(unittest.TestCase):
    """Server-driven post cells (feeds, related posts): text follows each group's own subreddit."""

    KEEP = "MyTestSub"
    REAL = ["Someone's related post title", "Someone's preview text", "Mod flair text", "No spam, please"]

    @staticmethod
    def group(sub, title, preview, gid):
        return {"__typename": "CellGroup", "groupId": gid, "cells": [
            {"__typename": "MetadataCell", "detailsString": "r/" + sub, "detailsLink": sub},
            {"__typename": "TitleCell", "title": title},
            {"__typename": "PreviewTextCell", "text": preview}]}

    def reply(self, outer_sub):
        own = self.group(outer_sub, "Own kept title", "Own kept preview", "t3_own0001")
        related = {"__typename": "RelatedPostsFeedUnit", "title": "Related Posts", "components": {"edges": [
            {"node": self.group("SomeoneElsesSub", self.REAL[0], self.REAL[1], "t3_rel0001")},
            {"node": {"__typename": "CellGroup", "groupId": "t3_rel0002", "cells": [  # no metadata at all
                {"__typename": "TitleCell", "title": self.REAL[0]}]}},
            {"node": {"__typename": "CellGroup", "groupId": "t3_rel0003", "cells": [
                {"__typename": "MetadataCell", "detailsString": "r/SomeoneElsesSub"},
                {"__typename": "CrossPostCell", "innerPost": self.group(outer_sub, "Inner kept", "Inner kept text",
                                                                       "t3_own0001")}]}}]}}
        return {"data": {"postInfoById": {"id": "t3_own0001", "subreddit": {"name": outer_sub},
                                          "detailComponents": [own, related]}}}

    def test_related_posts_do_not_inherit_keep_text(self):
        sc = scrub.Scrubber({"accounts": [], "keep_text_subreddits": [self.KEEP]})
        data = self.reply(self.KEEP)
        sc.collect(data)
        out = sc.scrub(data)
        text = json.dumps(out)
        for real in self.REAL[:2]:
            self.assertNotIn(real, text)
        for kept in ("Own kept title", "Own kept preview", "Inner kept", "Inner kept text"):
            self.assertIn(kept, text)

    def test_preview_text_replaced_outside_keep_subs(self):
        sc = scrub.Scrubber({"accounts": [], "keep_text_subreddits": [self.KEEP]})
        data = self.reply("SomeoneElsesSub")
        sc.collect(data)
        text = json.dumps(sc.scrub(data))
        for gone in self.REAL[:2] + ["Own kept preview", "Inner kept text"]:
            self.assertNotIn(gone, text)

    def test_widgets_moderator_flair_and_rules(self):
        reply = {"data": {"subredditInfoByName": {"__typename": "Subreddit", "rules": [
            {"__typename": "SubredditRule", "name": self.REAL[3], "violationReason": self.REAL[3]}],
            "widgets": {"orderedSidebarWidgets": [{"moderators": [
                {"redditor": {"__typename": "Redditor", "name": "SomeMod"},
                 "flair": {"__typename": "AuthorFlair", "text": self.REAL[2],
                           "template": {"__typename": "FlairTemplate", "text": self.REAL[2]}}}]}]}}}}
        for sub, kept in (("SomeoneElsesSub", False), (self.KEEP, True)):
            sc = scrub.Scrubber({"accounts": [], "keep_text_subreddits": [self.KEEP]})
            req = {"operationName": "FetchStructuredStyleAndWidgets", "variables": {"name": sub}}
            sc.collect(reply)
            text = json.dumps(sc.scrub(reply, sub=sc.request_sub(req)))
            for real in self.REAL[2:]:
                (self.assertIn if kept else self.assertNotIn)(real, text)

    def test_check_flags_kept_text_from_other_subreddits(self):
        tmp = tempfile.mkdtemp()
        try:
            fx = os.path.join(tmp, "fx")
            os.mkdir(fx)
            with open(os.path.join(fx, "a.response.json"), "w") as f:
                json.dump({"edges": [self.group("SomeoneElsesSub", self.REAL[0], "Placeholder text.", "t3_x"),
                                     self.group("TestSubreddit", "Kept on purpose", "Kept too", "t3_y"),
                                     self.group(self.KEEP, "Kept via config", "Kept too", "t3_z")]}, f)
            cfg = os.path.join(tmp, "scrub.local.json")
            with open(cfg, "w") as f:
                json.dump({"accounts": [], "keep_text_subreddits": [self.KEEP]}, f)
            found = [x for x in check.check_paths([fx], local_config=cfg, out=None)]
            self.assertEqual([x.label for x in found], ["kept text in a post from r/SomeoneElsesSub"])
            no_cfg = [x.label for x in check.check_paths([fx], out=None)]
            self.assertEqual(len(no_cfg), 3)  # without the config only the default placeholder names pass
        finally:
            shutil.rmtree(tmp)


class LaunchAndFeedGapsTest(unittest.TestCase):
    ME = "realcaptureacct"

    def scrubber(self):
        return scrub.Scrubber({"accounts": [{"username": self.ME, "user_id": "t2_realme01"}]})

    def test_fullname_glued_to_word(self):
        sc = self.scrubber()
        data = {"posts": [{"id": "t3_abc12345"}],
                "carousel": [{"id": "CarouselVideoPostComponentt3_abc12345"},
                             {"id": "CarouselVideoPostComponentt3_onlyhere9"}]}
        sc.collect(data)
        out = sc.scrub(data)
        fake = out["posts"][0]["id"]
        self.assertEqual(out["carousel"][0]["id"], "CarouselVideoPostComponent" + fake)
        self.assertNotIn("onlyhere9", json.dumps(out))
        findings = []
        check._scan_string("CarouselVideoPostComponentt3_abc12345", "f", "$", findings, None)
        self.assertEqual([x.label for x in findings], ["unscrubbed ID glued to a word"])
        findings = []
        check._scan_string(out["carousel"][0]["id"], "f", "$", findings, None)
        check._scan_string("Eid_jYlfZZDRt6_abcde", "f", "$", findings, None)  # random token, not a word
        self.assertEqual(findings, [])

    def test_emoji_name_is_not_a_media_id(self):
        sc = self.scrubber()
        data = {"subreddit": {"name": "popculturechat", "prefixedName": "r/popculturechat",
                              "communityStatus": {"emoji": {"name": "popculturechat",
                                                            "url": "https://emoji.redditmedia.com/i7wzsqk6cjuf1_t5_5rj68d/popculturechat"}}},
                "media": "https://i.redd.it/VWRkRiegQQq.gif", "previewMediaId": "VWRkRiegQQq"}
        sc.collect(data)
        out = sc.scrub(data)
        self.assertEqual(out["subreddit"]["name"], "popculturechat")
        self.assertEqual(out["subreddit"]["communityStatus"]["emoji"]["name"], "popculturechat")
        self.assertIn("houstonmedia", out["subreddit"]["communityStatus"]["emoji"]["url"])
        self.assertEqual(out["previewMediaId"] + ".gif", out["media"].rsplit("/", 1)[1])  # mixed-case IDs still map

    def test_identity_profile_name_and_creation_time(self):
        sc = self.scrubber()
        ident = {"data": {"identity": {"__typename": "Identity", "createdAt": "2021-01-15T18:52:18.016000+0000",
                 "redditor": {"__typename": "Redditor", "name": self.ME, "profile": {
                     "__typename": "Profile", "name": "u_" + self.ME, "prefixedName": "u/" + self.ME}}}}}
        about = {"kind": "t2", "data": {"name": self.ME, "created": 1610736738.0, "created_utc": 1610736738.0}}
        other = {"kind": "t2", "data": {"name": "SomeoneElse", "created": 1610736738.0}}
        for d in (ident, about, other):
            sc.collect(d)
        oi, oa, oo = (sc.scrub(d) for d in (ident, about, other))
        i = oi["data"]["identity"]
        self.assertEqual(i["createdAt"], "2020-01-01T00:00:00.000000+0000")
        self.assertEqual(i["redditor"]["profile"]["name"], "u_houston_test_user")
        self.assertEqual(oa["data"]["created"], scrub.FIXED_CREATED_EPOCH)
        self.assertEqual(oa["data"]["created_utc"], scrub.FIXED_CREATED_EPOCH)
        self.assertEqual(oo["data"]["created"], 1610736738.0)  # other people's dates are left alone


class ProfileFixturesGapsTest(unittest.TestCase):
    ME, SHARED = "mainaccount7", "SharedName42"

    def test_user_operation_name_variable(self):
        sc = scrub.Scrubber({"accounts": []})
        reply = {"data": {"redditorInfoByName": {"__typename": "Redditor", "name": "SomeOtherUser"}}}
        reqs = [{"operationName": op, "variables": {"name": "SomeOtherUser"}}
                for op in ("GetRedditorByNameApollo", "UserComments", "UserTrophies")]
        sub_req = {"operationName": "SubredditUserFlairs", "variables": {"name": "SomeSubreddit"}}
        for r in reqs + [sub_req]:
            sc.collect_user_variables(r)
        sc.collect(reply)
        fake = sc.scrub(reply)["data"]["redditorInfoByName"]["name"]
        self.assertTrue(fake.startswith("user_"))
        for r in reqs:
            sr = sc.scrub(r)
            sc.fix_sub_variables(r, sr)
            self.assertEqual(sr["variables"]["name"], fake, r["operationName"])
        sr = sc.scrub(sub_req)
        sc.fix_sub_variables(sub_req, sr)
        self.assertEqual(sr["variables"]["name"], "SomeSubreddit")  # not a user operation
        findings = []
        check._walk(reqs[0], "f", "$", findings, None)
        self.assertEqual([x.label for x in findings], ["real username in a user operation"])
        findings = []
        check._walk(sr, "f", "$", findings, None)
        check._walk({"operationName": "UserComments", "variables": {"name": fake}}, "f", "$", findings, None)
        self.assertEqual(findings, [])

    def test_subreddit_named_like_account_in_profile_feed(self):
        sc = scrub.Scrubber({"accounts": [{"username": self.ME}, {"username": self.SHARED}],
                             "subreddit_renames": {self.SHARED: "TestSubreddit"}})
        feed = {"cells": [{"__typename": "MetadataCell", "detailsString": "r/" + self.SHARED,
                           "detailsLink": self.SHARED}],
                "postRecoverySubredditName": self.SHARED}
        post = {"id": "t3_abc12345", "domain": "self." + self.SHARED,
                "subreddit": {"__typename": "Subreddit", "name": self.SHARED, "title": self.SHARED}}
        for d in (feed, post):
            sc.collect(d)
        of, op = sc.scrub(feed), sc.scrub(post)
        self.assertEqual(of["cells"][0]["detailsString"], "r/TestSubreddit")
        self.assertEqual(of["cells"][0]["detailsLink"], "TestSubreddit")
        self.assertEqual(of["postRecoverySubredditName"], "TestSubreddit")
        self.assertEqual(op["domain"], "self.TestSubreddit")
        self.assertEqual(op["subreddit"]["title"], "TestSubreddit")
        self.assertEqual(op["subreddit"]["name"], "TestSubreddit")


class SearchAuthorTest(unittest.TestCase):
    def test_search_author_presentation_name(self):
        sc = scrub.Scrubber({"accounts": []})
        node = {"__typename": "SearchAuthor", "id": "t2_someone1",
                "author": {"__typename": "Redditor", "name": "applefan_Real"},
                "presentation": {"__typename": "SearchAuthorDefaultPresentation", "name": "AppleFan_Real"},
                "telemetry": {"__typename": "SearchTelemetryTrackingContextSearch", "query": "Apple"}}
        community = {"__typename": "SearchCommunityDefaultPresentation", "name": "apple"}
        sc.collect([node, community])
        out, oc = sc.scrub([node, community])
        self.assertEqual(out["presentation"]["name"], out["author"]["name"])
        self.assertTrue(out["author"]["name"].startswith("user_"))
        self.assertEqual(out["telemetry"]["query"], "Apple")
        self.assertEqual(oc["name"], "apple")
        findings = []
        check._walk(node, "f", "$", findings, None)
        self.assertEqual([x.label for x in findings], ["real username in a search result"])
        findings = []
        check._walk(out, "f", "$", findings, None)
        self.assertEqual(findings, [])


class PermalinkOnlyIdsTest(unittest.TestCase):
    def test_ids_only_in_urls(self):
        sc = scrub.Scrubber({"accounts": []})
        data = {"__typename": "InboxNotificationV2", "comment": None,
                "deeplinkUrl": "https://www.reddit.com/r/SomeSub/comments/1abcdef/test/oxyz123/",
                "context": "/r/SomeSub/comments/1abcdef/test/oxyz123/?context=1",
                "short": "https://redd.it/1qwerty", "media": "https://i.redd.it/abcdefghij123.jpg"}
        sc.collect(data)
        out = sc.scrub(data)
        text = json.dumps(out)
        for real in ("1abcdef", "oxyz123", "1qwerty"):
            self.assertNotIn(real, text)
        post, slug, comment = re.search(r"/comments/(\w+)/([^/]+)/(\w+)/", out["deeplinkUrl"]).groups()
        self.assertTrue(post.startswith("0") and comment.startswith("0"))
        self.assertIn(f"/comments/{post}/{slug}/{comment}/", out["context"])  # same fakes everywhere
        self.assertNotIn("abcdefghij123", sc.ids)  # i.redd.it media isn't a post ID
        findings = []
        check._walk(data, "f", "$", findings, None)
        self.assertEqual(sorted({x.label for x in findings}),
                         ["unscrubbed ID in a permalink", "unscrubbed ID in a redd.it link"])
        findings = []
        check._walk(out, "f", "$", findings, None)
        self.assertEqual(findings, [])


class LegacyWritesTest(unittest.TestCase):
    """Apollo's legacy write POSTs (form body, X-Modhash header) and the old-reddit HTML they return."""

    ME, SUB, POST, CMT = "writeracct1", "MyTestSub", "1wpost9", "1wcmt0000099z"

    def comment_reply(self):
        content = (f'&lt;div class="thing id-t1_{self.CMT} comment" id="thing_t1_{self.CMT}" '
                   f'data-fullname="t1_{self.CMT}" data-author="{self.ME}"&gt;'
                   f'&lt;a href="https://www.reddit.com/user/{self.ME}" class="author may-blank id-t2_writer01"&gt;'
                   f'{self.ME}&lt;/a&gt;&lt;a href="/r/{self.SUB}/comments/{self.POST}/my_test/{self.CMT}/" '
                   f'class="bylink"&gt;permalink&lt;/a&gt;&lt;form id="form-t1_{self.CMT}"&gt;&lt;/form&gt;&lt;/div&gt;')
        return {"json": {"errors": [], "data": {"things": [{"kind": "t1", "data": {
            "parent": f"t3_{self.POST}", "link": f"t3_{self.POST}", "id": f"t1_{self.CMT}",
            "content": content, "contentText": "My own reply", "replies": "",
            "contentHTML": '<div class="md"><p>My own reply</p>\n</div>'}}]}}}

    def har(self):
        modhash = {"X-Modhash": "abcdef0123456789abcdef", "Content-Type": "application/x-www-form-urlencoded"}
        create = {"data": {"createComment": {"ok": True, "comment": {
            "id": f"t1_{self.CMT}", "postInfo": {"id": f"t3_{self.POST}",
                                                 "subreddit": {"name": self.SUB}}}}}}
        captcha = {"json": {"errors": [["BAD_CAPTCHA", "That was a tricky one.", "captcha"]]}}
        return {"log": {"entries": [
            entry("POST", "https://gql-fed.reddit.com/", gql("CreateComment", {"input": {"postId": f"t3_{self.POST}"}}), create),
            entry("POST", "https://www.reddit.com/api/comment", None, self.comment_reply(), req_headers=modhash,
                  raw_body=f"api_type=json&raw_json=1&text=My+own+reply&thing_id=t3_{self.POST}&uh=abcdef0123456789abcdef"),
            entry("POST", "https://www.reddit.com/api/vote", None, {}, req_headers=modhash,
                  raw_body=f"api_type=json&dir=1&id=t3_{self.POST}&raw_json=1"),
            entry("POST", "https://www.reddit.com/api/submit", None, captcha, req_headers=modhash,
                  raw_body=f"api_type=json&kind=self&sr={self.SUB}&text=Body&title=Kept+title&sendreplies=true"),
        ]}}

    def test_import_writes(self):
        tmp = tempfile.mkdtemp()
        try:
            har_path = os.path.join(tmp, "w.har")
            with open(har_path, "w") as f:
                json.dump(self.har(), f)
            cfg = os.path.join(tmp, "scrub.local.json")
            with open(cfg, "w") as f:
                json.dump({"accounts": [{"username": self.ME, "user_id": "t2_writer01"}],
                           "keep_text_subreddits": [self.SUB]}, f)
            out = scrub.import_har(har_path, "write-x", "ios-2026.47", "2026-11-24", "x", tmp, cfg, log=io.StringIO())
            with open(os.path.join(out, "meta.json")) as f:
                meta = json.load(f)
            legacy = [c for c in meta["calls"] if c.get("kind") != "graphql"]
            self.assertEqual([c["expected"] for c in legacy],
                             ["expected/api-comment.json", "expected/api-vote.json", "expected/api-submit.json"])
            forms = [c["request"]["form"] for c in legacy]
            self.assertNotIn("uh", forms[0])
            self.assertEqual(forms[0]["text"], "My own reply")
            post_fake = forms[0]["thing_id"]
            self.assertTrue(post_fake.startswith("t3_0"))
            self.assertEqual(forms[1], {"api_type": "json", "dir": "1", "id": post_fake, "raw_json": "1"})
            self.assertEqual(forms[2]["sr"], self.SUB)
            self.assertEqual(forms[2]["title"], "Kept title")
            everything = ""
            for root, _, names in os.walk(out):
                for n in names:
                    with open(os.path.join(root, n)) as f:
                        everything += f.read()
            for real in (self.ME, self.POST, self.CMT, "writer01", "abcdef0123456789"):
                self.assertNotIn(real, everything)
            self.assertNotIn("modhash", everything.lower())
            with open(os.path.join(out, "expected", "api-comment.json")) as f:
                thing = json.load(f)["json"]["data"]["things"][0]["data"]
            cmt_fake = thing["id"]
            self.assertIn(f"thing_{cmt_fake}", thing["content"])
            self.assertIn(f"data-fullname=\"{cmt_fake}\"", thing["content"])
            self.assertIn("/user/houston_test_user", thing["content"])
            self.assertIn(f"/r/{self.SUB}/comments/{post_fake[3:]}/my_test/{cmt_fake[3:]}/", thing["content"])
            with open(os.path.join(out, "expected", "api-submit.json")) as f:
                self.assertEqual(json.load(f)["json"]["errors"][0][0], "BAD_CAPTCHA")
            with open(os.path.join(out, "expected", "api-vote.json")) as f:
                self.assertEqual(json.load(f), {})
            self.assertEqual(check.check_paths([out], local_config=cfg, out=None), [])
        finally:
            shutil.rmtree(tmp)

    def test_check_flags_real_ids_in_html(self):
        findings = []
        check._walk(self.comment_reply(), "f", "$", findings, None)
        self.assertIn("unscrubbed ID in HTML", {x.label for x in findings})


class PollOptionIdsTest(unittest.TestCase):
    def test_poll_option_without_id(self):
        sc = scrub.Scrubber({"accounts": []})
        reply = {"data": {"search": {"poll": {"__typename": "PostPoll", "options": [
            {"__typename": "PostPollOption", "text": "Option 1", "voteCount": 2},
            {"__typename": "PostPollOption", "id": "48213977", "text": "Option 2", "voteCount": 0}]}}}}
        sc.collect(reply)
        out = sc.scrub(reply)
        opts = out["data"]["search"]["poll"]["options"]
        self.assertNotIn("id", opts[0])
        self.assertTrue(opts[1]["id"].startswith("0") and opts[1]["id"] != "48213977")
        found = []
        check._walk(reply, "f", "$", found, None)
        self.assertEqual([x.label for x in found], ["unscrubbed poll option ID"])
        found = []
        check._walk(out, "f", "$", found, None)
        self.assertEqual(found, [])

    def test_poll_option_ids(self):
        sc = scrub.Scrubber({"accounts": []})
        req = {"operationName": "PollVote", "variables": {"input": {"postId": "t3_poll001", "optionId": "48213977"}}}
        reply = {"data": {"updatePostPollVoteState": {"poll": {
            "__typename": "PostPoll", "selectedOptionId": "48213977", "totalVoteCount": 1,
            "options": [{"__typename": "PostPollOption", "id": "48213977", "text": "Option 1", "voteCount": 1},
                        {"__typename": "PostPollOption", "id": "48213978", "text": "Option 2", "voteCount": 0}]}}}}
        legacy = {"poll_data": {"user_selection": None, "resolved_option_id": None, "total_vote_count": 1,
                                "voting_end_timestamp": 1764000000000,
                                "options": [{"text": "Option 1", "id": "48213977"},
                                            {"text": "Option 2", "id": "48213978", "vote_count": 0}]}}
        for d in (req, reply, legacy):
            sc.collect(d)
        oreq, orep, oleg = (sc.scrub(d) for d in (req, reply, legacy))
        poll = orep["data"]["updatePostPollVoteState"]["poll"]
        first = oreq["variables"]["input"]["optionId"]
        self.assertTrue(first.startswith("0") and len(first) == 8 and first.isdigit())
        self.assertEqual(poll["selectedOptionId"], first)
        self.assertEqual([o["id"] for o in poll["options"]], [o["id"] for o in oleg["poll_data"]["options"]])
        self.assertEqual(poll["options"][0]["id"], first)
        self.assertEqual(oleg["poll_data"]["voting_end_timestamp"], 1764000000000)  # not an option ID
        for raw, clean in ((req, oreq), (reply, orep), (legacy, oleg)):
            found = []
            check._walk(raw, "f", "$", found, None)
            self.assertTrue(found and all(x.label == "unscrubbed poll option ID" for x in found))
            found = []
            check._walk(clean, "f", "$", found, None)
            self.assertEqual(found, [])


class RichTextMentionTest(unittest.TestCase):
    def test_mentions_in_richtext(self):
        sc = scrub.Scrubber({"accounts": [{"username": "mainaccount7"}, {"username": "SharedName42"}],
                             "keep_text_subreddits": ["SharedName42"],
                             "subreddit_renames": {"SharedName42": "TestSubreddit"}})
        doc = json.dumps({"document": [{"e": "par", "c": [
            {"e": "text", "t": "Hi &amp; | a | b |\n`code` \\*not italic\\* "},
            {"e": "u/", "l": False, "t": "SomeOtherUser"}, {"e": "text", "t": " and "},
            {"e": "r/", "l": False, "t": "SharedName42"}, {"e": "text", "t": " and "},
            {"e": "r/", "l": False, "t": "pics"}]}]}, separators=(",", ":"))
        post = {"id": "t3_md00001", "subreddit": {"name": "SharedName42"},
                "content": {"richtext": doc, "markdown": "Hi u/SomeOtherUser"},
                "parsed": {"document": [{"e": "u/", "l": False, "t": "SomeOtherUser"}]}}
        sc.collect(post)
        out = sc.scrub(post)
        fake = sc.user_fake("SomeOtherUser")
        self.assertTrue(fake.startswith("user_"))
        expected = doc.replace('"t":"SomeOtherUser"', f'"t":"{fake}"').replace('"t":"SharedName42"', '"t":"TestSubreddit"')
        self.assertEqual(out["content"]["richtext"], expected)  # everything else byte-for-byte
        self.assertEqual(out["content"]["markdown"], f"Hi u/{fake}")
        self.assertEqual(out["parsed"]["document"][0]["t"], fake)
        escaped = json.dumps(doc)  # the same document one level deeper (escaped quotes)
        self.assertNotIn("SomeOtherUser", sc.scrub_string(escaped))
        for raw, n in ((post, 2), (out, 0)):
            found = []
            check._walk(raw, "f", "$", found, None)
            self.assertEqual([x.label for x in found], ["real username in a rich-text mention"] * n)


class SpecReviewGapsTest(unittest.TestCase):
    """F1, F2, F4, F5 from the spec review: both sides of a GraphQL/legacy pair must agree."""

    EMOJI = "https://emoji.redditmedia.com/abcdefghij123_t5_2qh1i/karma"

    def test_f1_flair_richtext_matches_legacy(self):
        sc = scrub.Scrubber({"accounts": []})
        gql_flair = json.dumps([{"e": "emoji", "a": ":karma:", "u": self.EMOJI}, {"e": "text", "t": "My flair"}],
                               separators=(",", ":"))
        gql = {"__typename": "Comment", "id": "t1_flair0001", "authorFlair": {
            "__typename": "AuthorFlair", "richtext": gql_flair, "text": ":karma: My flair", "type": "richtext"}}
        legacy = {"kind": "t1", "data": {"name": "t1_flair0001", "author_flair_text": ":karma: My flair",
                  "author_flair_richtext": [{"e": "emoji", "a": ":karma:", "u": self.EMOJI},
                                            {"e": "text", "t": "My flair"}]}}
        for d in (gql, legacy):
            sc.collect(d)
        og, ol = sc.scrub(gql), sc.scrub(legacy)
        g_elems = json.loads(og["authorFlair"]["richtext"])
        self.assertEqual(g_elems, ol["data"]["author_flair_richtext"])
        self.assertEqual(g_elems[0]["a"], ":karma:")
        self.assertIn("houstonmedia", g_elems[0]["u"])
        self.assertEqual(g_elems[1]["t"], "Placeholder flair")
        self.assertEqual(og["authorFlair"]["richtext"], json.dumps(g_elems, separators=(",", ":")))
        self.assertNotIn("My flair", json.dumps([og, ol]))
        found = []
        check._walk({"__typename": "AuthorFlair", "richtext": scrub.PH_RICHTEXT}, "f", "$", found, None)
        self.assertEqual([x.label for x in found], ["flair richtext replaced with a body document"])
        found = []
        check._walk(og, "f", "$", found, None)
        self.assertEqual(found, [])

    def test_f2_comment_on_deleted_post_and_profile_post(self):
        sc = scrub.Scrubber({"accounts": [], "keep_text_subreddits": ["MyTestSub"]})
        gql = {"__typename": "Comment", "id": "t1_cmt00009", "content": {"markdown": "Cool!"},
               "postInfo": {"__typename": "DeletedSubredditPost", "id": "t3_gone0009"}}
        legacy = {"kind": "t1", "data": {"name": "t1_cmt00009", "link_id": "t3_gone0009",
                                         "subreddit": "MyTestSub", "body": "Cool!"}}
        gpost = {"__typename": "ProfilePost", "id": "t3_prof0001", "title": "On my profile"}
        lpost = {"kind": "t3", "data": {"name": "t3_prof0001", "subreddit": "u_someone", "title": "On my profile"}}
        for d in (gql, legacy, gpost, lpost):
            sc.collect(d)
        self.assertEqual(sc.scrub(gql)["content"]["markdown"], "Cool!")
        self.assertEqual(sc.scrub(legacy)["data"]["body"], "Cool!")
        self.assertEqual(sc.scrub(gpost)["title"], sc.scrub(lpost)["data"]["title"])
        self.assertEqual(sc.scrub(gpost)["title"], scrub.PH_TITLE)

    def test_f4_ad_group_id_keeps_its_shape(self):
        sc = scrub.Scrubber({"accounts": []})
        uuid = "b9f66d6e-f05f-40ee-88b2-3e62c5b0543f"
        node = {"__typename": "CellGroup", "groupId": "t3_adpost01",
                "id": base64.b64encode(f"t3_adpost01-{uuid}".encode()).decode()}
        sc.collect(node)
        out = sc.scrub(node)
        fake = out["groupId"]
        self.assertRegex(fake, r"^t3_0[0-9a-z]+$")  # plain stays plain: nothing is collapsed
        self.assertEqual(base64.b64decode(out["id"]).decode(), f"{fake}-{uuid}")

    def test_f5_tombstones_kept(self):
        sc = scrub.Scrubber({"accounts": []})
        for body, html in (("[removed]", "&lt;div class=\"md\"&gt;&lt;p&gt;[removed]&lt;/p&gt;\n&lt;/div&gt;"),
                           ("[deleted]", '<div class="md"><p>[deleted]</p>\n</div>')):
            d = {"kind": "t1", "data": {"name": "t1_tomb0001", "subreddit": "SomeSub", "author": "[deleted]",
                                        "body": body, "body_html": html}}
            out = sc.scrub(d)["data"]
            self.assertEqual(out["body"], body)
            self.assertEqual(out["body_html"], html)
        out = sc.scrub({"kind": "t1", "data": {"subreddit": "SomeSub", "body": "[removed] but more text"}})
        self.assertEqual(out["data"]["body"], scrub.PH_TEXT)


class DataSubredditAttributeTest(unittest.TestCase):
    def test_data_subreddit_follows_subreddit_rule(self):
        sc = scrub.Scrubber({"accounts": [{"username": "mainaccount7"}, {"username": "SharedName42"}],
                             "subreddit_renames": {"SharedName42": "TestSubreddit"}})
        html = ('&lt;div class="thing" data-subreddit="SharedName42" data-subreddit-prefixed="r/SharedName42" '
                'data-author="SharedName42"&gt;&lt;/div&gt;')
        node = {"kind": "t1", "data": {"subreddit": "SharedName42", "content": html}}
        sc.collect(node)
        out = sc.scrub(node)["data"]["content"]
        self.assertIn('data-subreddit="TestSubreddit"', out)
        self.assertIn('data-subreddit-prefixed="r/TestSubreddit"', out)
        self.assertIn('data-author="houston_test_alt"', out)  # the account's name stays the user placeholder
        found = []
        check._scan_string(html.replace('="SharedName42"', '="houston_test_alt"', 1), "f", "$", found, None)
        self.assertIn("data-subreddit differs from data-subreddit-prefixed", [x.label for x in found])
        found = []
        check._scan_string(out, "f", "$", found, None)
        self.assertEqual(found, [])


class SelfDomainTest(unittest.TestCase):
    def test_self_domain_naming_a_user(self):
        sc = scrub.Scrubber({"accounts": []})
        posts = {"data": {"children": [
            # a self post whose domain names its author rather than its subreddit
            {"kind": "t3", "data": {"subreddit": "somesub", "author": "posterperson", "domain": "self.posterperson"}},
            {"kind": "t3", "data": {"subreddit": "u_posterperson", "author": "posterperson",
                                    "domain": "self.u_posterperson"}},
            # a public subreddit that shares its name with a user: the domain is the subreddit's
            {"kind": "t3", "data": {"subreddit": "sharedname", "author": "sharedname", "domain": "self.sharedname"}},
            {"kind": "t3", "data": {"subreddit": "somesub", "author": "x", "domain": "self.somesub"}}]}}
        sc.collect(posts)
        out = [c["data"] for c in sc.scrub(posts)["data"]["children"]]
        self.assertEqual(out[0]["domain"], "self." + out[0]["author"])
        self.assertTrue(out[0]["author"].startswith("user_"))
        self.assertEqual(out[1]["domain"], "self.u_" + out[0]["author"])
        self.assertEqual(out[2]["domain"], "self.sharedname")
        self.assertEqual(out[3]["domain"], "self.somesub")
        found = []
        check._walk(posts, "f", "$", found, None)
        self.assertEqual(len(found), 1)  # only the first: the others name their own subreddit
        self.assertEqual(found[0].label, "self. domain names neither its subreddit nor a placeholder")
        found = []
        check._walk({"kind": "t3", "data": out[0]}, "f", "$", found, None)
        self.assertEqual(found, [])

    def test_graphql_post_subreddit_object(self):
        sc = scrub.Scrubber({"accounts": []})
        node = {"__typename": "SubredditPost", "domain": "self.posterperson",
                "subreddit": {"__typename": "Subreddit", "name": "somesub"},
                "authorInfo": {"__typename": "Redditor", "name": "posterperson"}}
        sc.collect(node)
        out = sc.scrub(node)
        self.assertEqual(out["domain"], "self." + out["authorInfo"]["name"])


class AndroidPostTitleTest(unittest.TestCase):
    def test_post_title_follows_keep_text_rule(self):
        sc = scrub.Scrubber({"accounts": [], "keep_text_subreddits": ["keptsub"]})
        posts = [{"__typename": "SubredditPost", "postTitle": "Somebody's real title",
                  "subreddit": {"__typename": "Subreddit", "name": "othersub"}},
                 {"__typename": "SubredditPost", "postTitle": "Our own test title",
                  "subreddit": {"__typename": "Subreddit", "name": "keptsub"}}]
        reply = {"data": {"search": {"general": {"posts": {"edges": [{"node": p} for p in posts]}}}}}
        sc.collect(reply)
        out = [e["node"] for e in sc.scrub(reply)["data"]["search"]["general"]["posts"]["edges"]]
        self.assertEqual(out[0]["postTitle"], scrub.PH_TITLE)
        self.assertEqual(out[1]["postTitle"], "Our own test title")
        check._kept_subs.add("keptsub")  # check_paths loads these from scrub.local.json
        self.addCleanup(check._kept_subs.discard, "keptsub")
        found = []
        check._walk(reply, "f", "$", found, None)
        self.assertEqual([x.label for x in found], ["kept text in a post from r/othersub"])
        found = []
        check._walk({"data": out}, "f", "$", found, None)
        self.assertEqual(found, [])


class ApiV1MeTest(unittest.TestCase):
    @staticmethod
    def entry(method, url, headers=()):
        return {"request": {"method": method, "url": url, "headers": [{"name": n, "value": v} for n, v in headers]}}

    def test_api_v1_me_is_a_legacy_read(self):
        self.assertEqual(scrub.classify(self.entry("GET", "https://www.reddit.com/api/v1/me?api_type=json&raw_json=1")),
                         "legacy")
        self.assertEqual(scrub.classify(self.entry("GET", "https://oauth.reddit.com/api/v1/me")), "legacy")
        self.assertEqual(scrub.classify(self.entry("GET", "https://www.reddit.com/api/me.json")), "legacy")
        # other suffix-less paths stay out
        self.assertIsNone(scrub.classify(self.entry("GET", "https://www.reddit.com/api/v1/me/prefs")))
        self.assertIsNone(scrub.classify(self.entry("POST", "https://www.reddit.com/api/v1/me")))
        self.assertEqual(scrub.slugify("/api/v1/me"), "api-v1-me")

    def test_modhash_header_dropped(self):
        headers = [{"name": "X-Modhash", "value": "abc123realvalue"}, {"name": "Cookie", "value": "reddit_session=x"},
                   {"name": "Accept", "value": "application/json"}]
        self.assertEqual(scrub.safe_headers(headers), {"accept": "application/json"})
        found = []
        check._walk({"headers": {"x-modhash": "abc123realvalue"}}, "f", "$", found, None)
        self.assertEqual([x.label for x in found], ["header not on allowlist"])


class NotificationIdTest(unittest.TestCase):
    REAL = ["3f1c9a2e-8b47-4d21-9e6f-0a5b7c8d9e10", "7a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d"]

    def test_notification_ids_mapped_consistently(self):
        sc = scrub.Scrubber({"accounts": []})
        feed = {"data": {"notificationInboxV2": {"elements": {"edges": [
            {"__typename": "InboxElementEdge", "node": {"__typename": "InboxNotificationV2", "id": u}}
            for u in self.REAL]}}}}
        mark = {"operationName": "MarkNotificationAsRead",
                "variables": {"input": {"notificationId": self.REAL[1].upper()}}}
        bulk = {"variables": {"input": {"notificationIds": self.REAL}}}
        flair = {"authorFlair": {"template": {"id": "9b8a7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d"}}}
        for d in (feed, mark, bulk, flair):
            sc.collect(d)
        ofeed, omark, obulk, oflair = (sc.scrub(d) for d in (feed, mark, bulk, flair))
        ids = [e["node"]["id"] for e in ofeed["data"]["notificationInboxV2"]["elements"]["edges"]]
        self.assertEqual(ids, ["00000000-0000-4000-8000-000000000001", "00000000-0000-4000-8000-000000000002"])
        self.assertEqual(omark["variables"]["input"]["notificationId"], ids[1])  # still names the feed item
        self.assertEqual(obulk["variables"]["input"]["notificationIds"], ids)
        self.assertEqual(oflair, flair)  # a flair template ID is subreddit configuration, kept
        self.assertEqual(sorted(sc.notifications), sorted(self.REAL))
        for raw, clean, n in ((feed, ofeed, 2), (mark, omark, 1), (bulk, obulk, 2)):
            found = []
            check._walk(raw, "f", "$", found, None)
            self.assertEqual([x.label for x in found], ["unscrubbed notification ID"] * n)
            found = []
            check._walk(clean, "f", "$", found, None)
            self.assertEqual(found, [])


class VideoHlsUrlTest(unittest.TestCase):
    """cf.v.redd.it serves v.redd.it's HLS playlists; its first path segment is the video ID."""
    VIDEO = "q8z3k2m1x7abc"

    def test_video_id_in_hls_paths(self):
        sc = scrub.Scrubber({"accounts": []})
        data = {"video": {"__typename": "VideoAsset", "url": f"https://v.redd.it/{self.VIDEO}/DASH_720.mp4"},
                "streams": [{"path": f"https://cf.v.redd.it/{self.VIDEO}/hlsplaylist.m3u8?f=hd,subsall&v=1&a=1767000000%2CZmFrZQ"},
                            {"path": f"https://cf.v.redd.it/{self.VIDEO}/exp-sfps/hlsplaylist.m3u8?f=sd"}],
                "only_here": {"path": "https://cf.v.redd.it/onlyhere12345/hlsplaylist.m3u8"}}
        sc.collect(data)
        out = sc.scrub(data)
        text = json.dumps(out)
        for real in (self.VIDEO, "onlyhere12345", "1767000000"):
            self.assertNotIn(real, text)
        fake = re.search(r"v\.redd\.it/(houstonmedia\d+)/DASH_720\.mp4", out["video"]["url"]).group(1)
        self.assertEqual(out["streams"][0]["path"], f"https://cf.v.redd.it/{fake}/hlsplaylist.m3u8")
        self.assertEqual(out["streams"][1]["path"], f"https://cf.v.redd.it/{fake}/exp-sfps/hlsplaylist.m3u8")
        self.assertRegex(out["only_here"]["path"], r"^https://cf\.v\.redd\.it/houstonmedia\d+/hlsplaylist\.m3u8$")
        found = []
        check._walk(data, "f", "$", found, None)
        self.assertEqual([x.label for x in found], ["unscrubbed video ID in a v.redd.it URL"] * 4)
        found = []
        check._walk(out, "f", "$", found, None)
        self.assertEqual(found, [])


class BareThingIdTest(unittest.TestCase):
    """Legacy user search lists each user's ID bare in `data.id`, and nowhere else."""

    def test_bare_t2_ids_scrubbed(self):
        sc = scrub.Scrubber({"accounts": []})
        data = {"kind": "Listing", "data": {"children": [
            {"kind": "t2", "data": {"id": "1eyh658wq", "name": "SomeSearchHit", "is_employee": False}},
            {"kind": "t2", "data": {"id": "17gd4z", "name": "OtherSearchHit"}}]}}
        sc.collect(data)
        out = sc.scrub(data)
        text = json.dumps(out)
        for real in ("1eyh658wq", "17gd4z", "SomeSearchHit", "OtherSearchHit"):
            self.assertNotIn(real, text)
        for child in out["data"]["children"]:
            self.assertTrue(child["data"]["id"].startswith("0"))
        found = []
        check._walk(data, "f", "$", found, None)
        self.assertEqual([x.label for x in found], ["unscrubbed t2 ID"] * 2)
        found = []
        check._walk(out, "f", "$", found, None)
        self.assertEqual(found, [])


class PreviewImageIdTest(unittest.TestCase):
    """A legacy preview image's `id` is its media ID; for external-preview it's the whole file name."""
    EXT = "aB3-dE_fGh9KlMnOpQrStUvWxYz012_xy"

    def test_preview_image_ids(self):
        sc = scrub.Scrubber({"accounts": []})
        data = {"kind": "t3", "data": {"id": "1postid", "preview": {"images": [
            {"source": {"url": f"https://external-preview.redd.it/{self.EXT}.jpeg?width=1080&amp;s=abc"},
             "resolutions": [{"url": f"https://external-preview.redd.it/{self.EXT}.jpeg?width=108&amp;s=def"}],
             "id": self.EXT},
            {"source": {"url": "https://i.redd.it/houstonless77.jpeg"}, "resolutions": [],
             "id": "Zx9Yw8Vu7Ts6Rq5Po4Nm3Lk2Ji1"}]}}}
        sc.collect(data)
        out = sc.scrub(data)
        text = json.dumps(out)
        for real in (self.EXT, "Zx9Yw8Vu7Ts6Rq5Po4Nm3Lk2Ji1"):
            self.assertNotIn(real, text)
        img = out["data"]["preview"]["images"][0]
        self.assertRegex(img["id"], r"^houstonmedia\d+$")
        self.assertIn(f"/{img['id']}.jpeg", img["source"]["url"])  # same placeholder as its URL
        self.assertRegex(out["data"]["preview"]["images"][1]["id"], r"^houstonmedia\d+$")
        found = []
        check._walk(data, "f", "$", found, None)
        self.assertEqual(sorted({x.label for x in found}), ["unscrubbed preview image ID", "unscrubbed t3 ID"])
        found = []
        check._walk(out, "f", "$", found, None)
        self.assertEqual(found, [])


    def test_graphql_preview_media_id(self):
        sc = scrub.Scrubber({"accounts": []})
        data = {"media": {"__typename": "Media", "previewMediaId": self.EXT, "still": {"source": {
            "url": f"https://external-preview.redd.it/{self.EXT}.jpeg?width=640&s=abc"}}}}
        sc.collect(data)
        out = sc.scrub(data)
        self.assertNotIn(self.EXT, json.dumps(out))
        self.assertNotIn("dE_fGh9KlMnOpQrStUvWxYz012", json.dumps(out))  # no part of it either
        fake = out["media"]["previewMediaId"]
        self.assertRegex(fake, r"^houstonmedia\d+$")
        self.assertEqual(out["media"]["still"]["source"]["url"], f"https://external-preview.redd.it/{fake}.jpeg?width=640")
        found = []
        check._walk(data, "f", "$", found, None)
        self.assertEqual([x.label for x in found], ["unscrubbed preview media ID"])
        found = []
        check._walk(out, "f", "$", found, None)
        self.assertEqual(found, [])


if __name__ == "__main__":
    unittest.main()
