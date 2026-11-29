#!/usr/bin/env python3
"""Houston fixture scrubber.

    scrub.py import CAPTURE.har --scenario NAME --source CLIENT-VERSION \
        --date YYYY-MM-DD --account-type TYPE [--out fixtures/]
    scrub.py check PATH [PATH...]

`import` turns a Proxyman HAR export into a scrubbed fixture folder and
refuses to keep it unless `check` passes on the result. `check` lives in
check.py and shares none of the import's replacement logic.

Standard library only. See README.md.
"""

import argparse
import base64
import binascii
import copy
import json
import os
import re
import shutil
import sys
import tempfile
from urllib.parse import parse_qsl, quote, urlencode, urlsplit, urlunsplit

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check as checker  # noqa: E402

SCRUBBER_VERSION = "1"
HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_LOCAL_CONFIG = os.path.join(HERE, "scrub.local.json")

# ---------------------------------------------------------------- selection

GQL_HOSTS = {"gql-fed.reddit.com", "cf.gql-fed.reddit.com", "gql.reddit.com"}
WEB_GQL_PATH = "/svc/shreddit/graphql"
# POST endpoints that only read (Apollo's "load more comments").
LEGACY_POST_READS = {"/api/morechildren.json", "/api/morechildren"}
# Legacy GET reads Apollo makes without a `.json` suffix.
LEGACY_GET_PATHS = {"/api/v1/me"}
# Apollo's legacy writes (form-encoded POSTs with an X-Modhash header, which the header allowlist drops).
LEGACY_POST_WRITES = {"/api/vote", "/api/save", "/api/unsave", "/api/comment", "/api/editusertext",
                      "/api/del", "/api/submit"}
LEGACY_HOSTS = {"www.reddit.com", "oauth.reddit.com", "old.reddit.com", "reddit.com", "api.reddit.com"}


def classify(entry):
    """Return 'gql', 'legacy' or None for a HAR entry."""
    req = entry.get("request", {})
    u = urlsplit(req.get("url", ""))
    host = (u.hostname or "").lower()
    if host in GQL_HOSTS:
        return "gql"
    if host.endswith("reddit.com") and u.path.rstrip("/") == WEB_GQL_PATH:
        return "gql"
    method = req.get("method", "GET").upper()
    if host in LEGACY_HOSTS and method == "GET" and (u.path.endswith(".json") or u.path.rstrip("/") in LEGACY_GET_PATHS):
        return "legacy"
    if host in LEGACY_HOSTS and method == "POST" and (u.path.rstrip("/") in LEGACY_POST_READS
                                                      or u.path.rstrip("/").removesuffix(".json") in LEGACY_POST_WRITES):
        return "legacy"
    return None


# ---------------------------------------------------------------- constants

SAFE_HEADERS = ("content-type", "accept", "x-ratelimit-used", "x-ratelimit-remaining", "x-ratelimit-reset")

# Keys dropped outright wherever they appear (request bodies, replies, query strings).
DROP_KEY_RE = re.compile(r"^(token_v2|reddit_session|csrf_token|csrf|loid|loid_\w+|session_tracker|cookies?|set_cookie|"
                         r"authorization|uh|(apns_|push_|device_push_)token)$")
# Keys whose value is replaced (structure kept).
SECRET_KEY_RE = re.compile(
    r"(^|_)(token|tokens|secret|password|passwd|session|session_id|modhash|device_id|vendor_id|"
    r"api_key|signature|sig|nonce|otp)$")
# Personal account fields (GetAccount, prefs, inbox...).
PERSONAL_KEY_RE = re.compile(
    r"(^|_)(email|emails|phone|phone_number|birthday|birthdate|birth_date|dob|ip|ip_address|geo|geolocation|"
    r"location|country|country_code|region|zip|zipcode|postal_code|address|gender|timezone|time_zone|geopopular)$")
# Query-string keys dropped from any URL.
QUERY_DROP_RE = re.compile(r"(?i)^(s|sig|signature|token|access_token|auth|key|api_key|m|expires|x-amz-.*|"
                           r"token_v2|csrf_token|loid|session|modhash|uh)$")
MEDIA_QUERY_KEEP = {"width", "height", "format", "auto", "crop", "frame", "blur", "fit"}

MEDIA_HOSTS = {
    "i.redd.it", "preview.redd.it", "external-preview.redd.it", "v.redd.it", "cf.v.redd.it", "packaged-media.redd.it",
    "styles.redditmedia.com", "a.thumbs.redditmedia.com", "b.thumbs.redditmedia.com",
    "emoji.redditmedia.com", "i.reddituploads.com", "reddit-uploaded-media.s3-accelerate.amazonaws.com",
    "reddit-uploaded-video.s3-accelerate.amazonaws.com", "thumbs.redditmedia.com",
}
# Video hosts: the first path segment is the video ID; what follows names a rendition
# (DASH_720.mp4, HLSPlaylist.m3u8, cf.v.redd.it's exp-sfps/hlsplaylist.m3u8).
VIDEO_HOSTS = {"v.redd.it", "cf.v.redd.it"}
VIDEO_RENDITION_SEGMENT = re.compile(r"^[A-Za-z][A-Za-z_-]*(?:_\d+)*[A-Za-z_-]*(?:\.[A-Za-z0-9]{2,5})?$")
GENERIC_MEDIA_SEGMENT = re.compile(r"^(DASH|HLS|CMAF|audio|DASHPlaylist|HLSPlaylist)[\w.-]*$")

# Text authored by people: replaced unless the subreddit is allowlisted.
TEXT_KEYS = {
    "title", "selftext", "selftext_html", "body", "body_html", "markdown", "richtext", "html", "preview",
    "link_title", "subject", "publicdescriptiontext", "public_description", "public_description_html",
    "description", "description_html", "submittext", "submit_text", "submit_text_html", "caption",
    "plaintext", "translatedtitle", "translatedbody", "rtjson", "posttitle",
}
REDDITOR_CONTAINER_KEYS = {"authorinfo", "author", "redditor", "account", "createdbyinfo", "profileowner",
                           "sender", "recipient", "otheruser", "user", "identity", "redditorinfo", "profile",
                           "reddithandleinfo"}
REDDITOR_TYPENAMES = ("Redditor", "Profile", "Account", "RedditHandle", "SearchAuthor")  # SearchAuthor*Presentation.name
# Fields holding a username wherever they appear (request variables included).
ANY_USERNAME_FIELDS = {"username", "authorname", "redditorname", "targetusername"}
USERNAME_FIELDS_REDDITOR = {"name", "username", "displayname", "prefixedname", "prefixedusername"}
LEGACY_USER_FIELDS = {"author", "dest", "link_author", "approved_by", "banned_by", "mod_reason_by",
                      "removed_by", "distinguished_by"}
KEEP_USERNAMES = {"[deleted]", "[removed]", "automoderator", "reddit"}


def user_link_key(node):
    """The key holding a bare username in a feed `MetadataCell`-style node: `detailsLink` when its
    `detailsString` is `u/<name>` (it's a subreddit name when that's `r/<name>`)."""
    ds = node.get("detailsString")
    if isinstance(ds, str) and ds.lower().startswith("u/") and isinstance(node.get("detailsLink"), str):
        return "detailsLink"
    return None

USERNAME_RE = re.compile(r"^[A-Za-z0-9_-]{3,20}$")
# Subreddit names in text and paths: r/Name, /r/Name.
SUB_PATH_RE = re.compile(r"(?<![A-Za-z0-9_])(/?r/)([A-Za-z0-9_]{2,21})(?![A-Za-z0-9_])")
# GraphQL variables holding one subreddit name, or a list of them, in non-user operations.
SUB_NAME_VARIABLES = {"name", "subredditName", "subreddit"}
SUB_NAME_LIST_VARIABLES = {"names", "subredditNames", "subreddits"}
# Creation time given to the capturing account (Identity.createdAt, its t2 created/created_utc).
FIXED_CREATED_EPOCH = 1577836800  # 2020-01-01T00:00:00Z
FIXED_CREATED_ISO = "2020-01-01T00:00:00"
# Keys whose value is a poll option ID (GraphQL PollVote input, PostPoll, legacy poll_data).
POLL_OPTION_KEYS = ("optionId", "selectedOptionId", "user_selection", "resolved_option_id")
# Rich-text mention elements inside a serialised document (plain or JSON-escaped quotes):
# {"e":"u/","l":false,"t":"name"} and {"e":"r/","l":false,"t":"name"}.
RT_ELEMENT_RE = re.compile(r'\{[^{}]*?\\?"e\\?":\s*\\?"[ur]/\\?"[^{}]*\}')
RT_KIND_RE = re.compile(r'\\?"e\\?":\s*\\?"([ur]/)\\?"')
RT_TEXT_RE = re.compile(r'(\\?"t\\?":\s*\\?")([A-Za-z0-9_-]{2,21})(\\?")')


def richtext_mentions(s):
    """(kind, name) for every u/ / r/ element in a serialised rich-text document."""
    out = []
    if '"e"' not in s and '\\"e\\"' not in s:
        return out
    for m in RT_ELEMENT_RE.finditer(s):
        kind, t = RT_KIND_RE.search(m.group(0)), RT_TEXT_RE.search(m.group(0))
        if kind and t:
            out.append((kind.group(1), t.group(2)))
    return out


# Literal tombstone bodies; kept so deleted/removed rendering can be tested.
TOMBSTONES = {"[removed]", "[deleted]"}


def is_tombstone(v):
    """'[removed]' / '[deleted]', bare or wrapped in Reddit's md HTML (escaped or not)."""
    if not isinstance(v, str):
        return False
    text = re.sub(r"&lt;.*?&gt;|<[^>]*>", "", v).strip()
    return text in TOMBSTONES


# Server-driven cells whose text field isn't in TEXT_KEYS. SubredditRule names are mod-written.
CELL_TEXT_KEYS = {"PreviewTextCell": ("text",), "SubredditRule": ("name", "shortName", "violationReason")}
# Containers whose posts come from other subreddits than the page's: subreddit context starts over.
RESET_SUB_TYPENAMES = {"RelatedPostsFeedUnit", "CrossPostCell"}
# Keys whose whole value is a subreddit name ("Name" or "r/Name").
# Operations whose `name`/`username` variable is a username, not a subreddit name.
# (Anchored, so a subreddit operation such as SubredditUserFlairs isn't caught.)
USER_OPERATION_RE = re.compile(r"^(Get)?(User|Redditor|Profile|Account|Identity)|Trophies")
USER_NAME_VARIABLES = {"name", "username", "userName", "redditorName"}
# Old-reddit HTML attribute with a bare subreddit name (/api/comment replies): data-subreddit="Name".
DATA_SUBREDDIT_RE = re.compile(r'(data-subreddit=(?:\\?"|&quot;|\'))([A-Za-z0-9_]{2,21})(?=\\?"|&quot;|\')')
# "self.<subreddit>" domains of text posts.
SELF_DOMAIN_RE = re.compile(r"(?<![A-Za-z0-9_.])(self\.)([A-Za-z0-9_]{2,21})(?![A-Za-z0-9_])")


def is_sub_value_key(key):
    """Keys whose whole value is a subreddit name, incl. *SubredditName (postRecoverySubredditName)."""
    return isinstance(key, str) and (key in SUB_VALUE_KEYS or key.lower().endswith("subredditname"))


SUB_VALUE_KEYS = {"sr", "subreddit", "subreddit_name_prefixed", "subredditName", "subreddit_name",
                  "subredditPrefixedName"}
# Inside a Subreddit object (GraphQL __typename Subreddit, legacy t5 data).
SUB_OBJECT_NAME_KEYS = {"name", "prefixedName", "display_name", "display_name_prefixed", "displayName"}
# A fullname glued to the end of a CamelCase word, e.g. "CarouselVideoPostComponentt3_<id>".
GLUED_FULLNAME_RE = re.compile(r"[A-Z][a-z]+(t[1-9]_)([0-9a-z]{5,16})(?![A-Za-z0-9])")
# Pass 2: any fullname right after a letter; replaced only when the ID is known from pass 1.
GLUED_ID_RE = re.compile(r"(?<=[A-Za-z])(t[1-9]_)([0-9a-z]{2,16})(?![A-Za-z0-9])")
FULLNAME_RE = re.compile(r"(?<![A-Za-z0-9])(t[1-9])_([0-9a-z]{2,16})(?![A-Za-z0-9])")
# Reddit permalinks: /comments/<post>[/<slug>/<comment>]. Only lowercase base36 IDs.
PERMALINK_ID_RE = re.compile(r"/comments/([0-9a-z]{2,16})(?=[/?#\s\"]|$)(?:/[^/?#\s\"]*/([0-9a-z]{2,16})(?=[/?#\s\"]|$))?")
# redd.it/<post> short links (not i.redd.it / v.redd.it media hosts).
REDDIT_SHORTLINK_RE = re.compile(r"(?<![A-Za-z0-9.])redd\.it/([0-9a-z]{4,16})(?![A-Za-z0-9])")
# Comment "more" cursors: commenttree:<post id>,...
COMMENTTREE_RE = re.compile(r"commenttree:([0-9a-z]{4,16})(?![0-9a-z])")
# A fullname may be followed by "_" (composite IDs such as t3_<id>_comment_forest); a bare ID may not,
# so ordinary snake_case words are left alone.
# A fullname may follow "_" (old-reddit HTML: thing_t1_<id>); a bare ID may not (snake_case words).
ID_TOKEN_RE = re.compile(r"(?:(?<![A-Za-z0-9])(t[1-9]_)([0-9a-z]{2,16})(?![A-Za-z0-9])"
                         r"|(?<![A-Za-z0-9_])()([0-9a-z]{2,16})(?![A-Za-z0-9_]))")
JWT_RE = re.compile(r"eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]*)?")
BEARER_RE = re.compile(r"(?i)\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]+")
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9-]{1,63}(?:\.[A-Za-z0-9-]{1,63}){0,8}\.[A-Za-z]{2,24}")
IMAGE_TLDS = {"png", "jpg", "jpeg", "gif", "webp", "svg", "mp4", "heic"}
URL_RE = re.compile(r"(?:https?|wss?)://[^\s\"'<>\\)\]]+")
UUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
B64_RE = re.compile(r"^[A-Za-z0-9+/_-]{8,}={0,2}$")
USER_PATH_RE = re.compile(r"(?i)(?<![A-Za-z0-9])(/?u(?:ser)?/|u_)([A-Za-z0-9_-]{3,20})(?![A-Za-z0-9_-])")
PERMALINK_SLUG_RE = re.compile(r"(/r/([A-Za-z0-9_]+)/comments/[0-9a-z]+/)([^/?#\s\"]+)")

PH_TITLE = "Placeholder title"
PH_TEXT = "Placeholder text."
PH_HTML = '<div class="md"><p>Placeholder text.</p>\n</div>'
PH_RICHTEXT = json.dumps({"document": [{"e": "par", "c": [{"e": "text", "t": "Placeholder text."}]}]})
PH_SLUG = "placeholder_title"
PH_NAME = "Placeholder name"
PH_FLAIR = "Placeholder flair"
# Configured real names this long or longer are matched as substrings, not just whole words.
NAME_SUBSTRING_MIN = 4
PLACEHOLDER_WORDS = ("houston_test_user", "houston_test_alt", "houston_test_sub", "houstonmedia",
                     PH_TITLE, PH_TEXT, PH_SLUG, PH_NAME, PH_FLAIR, "placeholder", "redacted", "user_")
REDACTED = "[redacted]"
FAKE_UUID = "00000000-0000-4000-8000-000000000000"
# Inbox notification IDs keep their links (MarkNotificationAsRead names a feed item), so each gets its own.
FAKE_NOTIFICATION_UUID = "00000000-0000-4000-8000-{:012d}"
NOTIFICATION_ID_KEYS = ("notificationId", "notificationIds")


def norm_key(k):
    """camelCase / kebab-case -> snake_case lower."""
    k = re.sub(r"([a-z0-9])([A-Z])", r"\1_\2", str(k))
    return k.replace("-", "_").lower()


def b36(n):
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    out = ""
    while True:
        n, r = divmod(n, 36)
        out = digits[r] + out
        if n == 0:
            return out


def b64_decode_text(s):
    """Decode a base64 string to printable text; return (text, style) or None."""
    if not B64_RE.match(s):
        return None
    urlsafe = "-" in s or "_" in s
    padded = s.endswith("=")
    t = s.replace("-", "+").replace("_", "/")
    t += "=" * (-len(t) % 4)
    try:
        txt = base64.b64decode(t, validate=True).decode("utf-8")
    except (binascii.Error, UnicodeDecodeError, ValueError):
        return None
    if not txt or any(ord(c) < 32 and c not in "\t\n\r" for c in txt) or "�" in txt:
        return None
    return txt, (urlsafe, padded)


def b64_encode_text(txt, style):
    urlsafe, padded = style
    raw = txt.encode("utf-8")
    out = (base64.urlsafe_b64encode(raw) if urlsafe else base64.b64encode(raw)).decode("ascii")
    return out if padded else out.rstrip("=")


# ---------------------------------------------------------------- config

def load_config(path):
    cfg = {"accounts": [], "keep_text_subreddits": [], "subreddit_renames": {}, "extra_secrets": []}
    if path and os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            cfg.update(json.load(f))
    return cfg


# ---------------------------------------------------------------- scrubber

class Scrubber:
    """Holds the real -> placeholder tables for one scenario."""

    def __init__(self, cfg):
        self.cfg = cfg
        self.keep_subs = {s.lower() for s in cfg.get("keep_text_subreddits", [])}
        self.sub_renames = {k.lower(): v for k, v in cfg.get("subreddit_renames", {}).items()}
        # real subreddit (lower) -> placeholder name. Starts with the configured renames; a subreddit
        # named like one of the capturing accounts gets houston_test_sub[N] when first seen, so it
        # isn't turned into the account's user placeholder.
        self.sub_fakes = dict(self.sub_renames)
        self.account_names = {a["username"].lower() for a in cfg.get("accounts", []) if a.get("username")}
        self.ids = {}          # real bare id -> fake bare id
        self.id_kinds = {}     # real bare id -> kind ('t3')
        self.used_fakes = set()
        self.counter = 0
        self.users = {}        # lower real username -> placeholder
        self.user_counter = 0
        self.media = {}        # real media id -> fake
        self.media_paths = {}  # (host, path) -> fake path
        self.media_counter = 0
        self.post_sub = {}     # post bare id -> subreddit name (lower)
        self.poll_options = {}  # real poll option id -> zero-padded numeric placeholder
        self.notifications = {}  # real inbox notification UUID -> placeholder UUID
        self.comment_post = {}  # comment bare id -> post bare id
        self.counts = {"tokens": 0, "emails": 0, "text": 0, "headers_dropped": 0, "keys_dropped": 0}
        self.global_names = []  # (regex, replacement) for the capturing accounts
        self.secrets = [s for s in cfg.get("extra_secrets", []) if s]
        self._setup_accounts()

    # ---- accounts
    def _setup_accounts(self):
        fixed = [("houston_test_user", "000001"), ("houston_test_alt", "000002")]
        for i, acct in enumerate(self.cfg.get("accounts", [])):
            name, fake_id = fixed[i] if i < len(fixed) else (f"houston_test_alt{i}", b36(i + 1).rjust(6, "0"))
            if acct.get("username"):
                self.users[acct["username"].lower()] = name
                self.global_names.append((self._word_re(acct["username"]), name))
            if acct.get("display_name") and acct["display_name"].lower() != (acct.get("username") or "").lower():
                self.global_names.append((self._word_re(acct["display_name"]), name))
            uid = acct.get("user_id")
            if uid:
                bare = uid.split("_", 1)[1] if uid.startswith("t2_") else uid
                self.ids[bare] = fake_id
                self.id_kinds[bare] = "t2"
                self.used_fakes.add(fake_id)
            for extra in acct.get("extra_ids", []):
                kind, _, bare = extra.partition("_") if re.match(r"^t\d_", extra) else ("", "", extra)
                self.register_id(kind or "tx", bare)
            for url in acct.get("avatar_urls", []):
                self.secrets.append(url)

    @staticmethod
    def _word_re(value):
        """Matcher for a configured real name. Names of NAME_SUBSTRING_MIN+ characters match anywhere,
        in any case (so 'r<name>_lounge' in a title slug is caught); shorter ones, and names that
        occur inside our own placeholders, only as whole words."""
        esc = re.escape(value)
        low = value.lower()
        if len(value) < NAME_SUBSTRING_MIN or any(low in p.lower() for p in PLACEHOLDER_WORDS):
            esc = r"(?<![A-Za-z0-9_-])" + esc + r"(?![A-Za-z0-9_-])"
        return re.compile(esc, re.IGNORECASE)

    @staticmethod
    def _name_sub(rx, fake, s):
        """Replace with the placeholder; an all-lowercase match (a slug) gets the lowercase form."""
        return rx.sub(lambda m: fake.lower() if m.group(0).islower() else fake, s)

    # ---- registries
    def register_id(self, kind, bare):
        if bare in self.ids:
            return self.ids[bare]
        while True:
            self.counter += 1
            fake = b36(self.counter).rjust(max(len(bare), 6), "0")
            if fake not in self.used_fakes and fake not in self.ids:
                break
        self.ids[bare] = fake
        self.id_kinds[bare] = kind
        self.used_fakes.add(fake)
        return fake

    def register_bare_or_full(self, kind, value):
        """Register 't1_abc' or bare 'abc' as an ID even if it appears nowhere else."""
        if not isinstance(value, str):
            return
        m = re.fullmatch(r"(t[1-9])_([0-9a-z]{2,16})", value.strip())
        if m:
            self.register_id(m.group(1), m.group(2))
        elif re.fullmatch(r"[0-9a-z]{2,16}", value.strip()):
            self.register_id(kind, value.strip())

    def register_more_stub(self, data):
        """Legacy `kind: "more"` stub: its children are comment IDs that are often listed only here."""
        for child in data.get("children") or []:
            self.register_bare_or_full("t1", child)
        self.register_bare_or_full("t1", data.get("id"))
        for key in ("name", "parent_id"):
            self.register_bare_or_full("t1", data.get(key))

    @staticmethod
    def poll_option_keys(node, parent_key):
        """Keys of `node` holding a poll option ID: optionId / selectedOptionId / user_selection anywhere,
        and `id` of a GraphQL PostPollOption or a legacy poll_data option."""
        keys = [k for k in POLL_OPTION_KEYS if k in node]
        if "id" in node and ("PollOption" in str(node.get("__typename", "")) or (
                parent_key == "options" and ("vote_count" in node or "text" in node))):
            keys.append("id")  # Android's post fragment returns options without an id
        return keys

    @staticmethod
    def notification_keys(node):
        """Keys of `node` holding inbox notification UUIDs: `id` of an InboxNotification… node, and
        `notificationId` / `notificationIds` (MarkNotificationAsRead and friends) anywhere."""
        keys = [k for k in NOTIFICATION_ID_KEYS if k in node]
        if "Notification" in str(node.get("__typename", "")) and "id" in node:
            keys.append("id")
        return keys

    def notification_fake(self, real):
        if isinstance(real, list):
            return [self.notification_fake(v) for v in real]
        if not isinstance(real, str) or not UUID_RE.match(real):
            return real
        r = real.lower()
        if r not in self.notifications:
            self.notifications[r] = FAKE_NOTIFICATION_UUID.format(len(self.notifications) + 1)
        return self.notifications[r]

    def poll_option_fake(self, real):
        if isinstance(real, bool) or not isinstance(real, (str, int)) or not str(real).isdigit():
            return real
        r = str(real)
        if r not in self.poll_options:
            n = str(len(self.poll_options) + 1)
            self.poll_options[r] = n.rjust(max(len(r), len(n) + 1), "0")
        fake = self.poll_options[r]
        return int(fake) if isinstance(real, int) else fake

    def register_user(self, name):
        if not isinstance(name, str):
            return
        n = name.strip()
        if n.lower().startswith(("u/", "u_")):
            n = n[2:]  # u_<name> is the profile subreddit of user <name>
        if not USERNAME_RE.match(n) or n.lower() in KEEP_USERNAMES:
            return
        if n.lower() not in self.users:
            self.user_counter += 1
            self.users[n.lower()] = f"user_{self.user_counter}"

    def user_fake(self, name):
        return self.users.get(name.lower())

    def self_domain_fake(self, node, domain):
        """A post's `domain` is `self.<subreddit>`, but can name something other than the post's own
        subreddit (`self.u_<user>` on profile posts, or a name that is a user's). Those get the user's
        placeholder; a name equal to the post's subreddit is left to the subreddit rules."""
        name = domain[len("self."):]
        own = node.get("subreddit")
        own = own.get("name") if isinstance(own, dict) else own
        if isinstance(own, str) and own.lower() == name.lower():
            return None
        if name.lower().startswith("u_") and self.user_fake(name[2:]):
            return "self.u_" + self.user_fake(name[2:])
        if name.lower() in self.sub_fakes:
            return None
        fake = self.user_fake(name)
        return "self." + fake if fake else None

    def media_fake(self, real):
        if real not in self.media:
            self.media_counter += 1
            self.media[real] = f"houstonmedia{self.media_counter:04d}"
        return self.media[real]

    # ---- pass 1: collect
    @staticmethod
    def preview_image_id(node, parent_key):
        """`id` of a legacy preview image (`preview.images[]`): it's the image's media ID."""
        if parent_key == "images" and isinstance(node.get("source"), dict) and isinstance(node.get("id"), str):
            return node["id"]
        return None

    def collect_media_ids(self, node, parent_key=""):
        """Register media IDs named outside URLs (`previewMediaId`, legacy `preview.images[].id`). An
        external-preview ID is the whole file name, dashes and underscores included, so it has to be
        known before any URL that holds it is keyed (import runs this over every reply first)."""
        if isinstance(node, dict):
            preview_id = self.preview_image_id(node, parent_key)
            if preview_id:
                self.media_fake(preview_id)
            if isinstance(node.get("previewMediaId"), str) and node["previewMediaId"]:
                self.media_fake(node["previewMediaId"])
            for k, v in node.items():
                self.collect_media_ids(v, k)
        elif isinstance(node, list):
            for v in node:
                self.collect_media_ids(v, parent_key)

    def collect(self, node, parent_key=""):
        pk = norm_key(parent_key).replace("_", "")
        if isinstance(node, dict):
            if not parent_key:
                self.collect_media_ids(node)  # (a top-level call; import has already run it over every reply)
            kind = node.get("kind")
            if isinstance(kind, str) and re.fullmatch(r"t[1-6]", kind) and isinstance(node.get("data"), dict):
                # A thing's own ID, often bare (legacy user search lists t2 IDs nowhere else).
                self.register_bare_or_full(kind, node["data"].get("id"))
            is_redditor = self.is_redditor(node, parent_key)
            if node.get("kind") == "t2" and isinstance(node.get("data"), dict):
                self.register_user(node["data"].get("name"))
            if node.get("kind") == "more" and isinstance(node.get("data"), dict):
                self.register_more_stub(node["data"])
            for k in self.poll_option_keys(node, parent_key):
                self.poll_option_fake(node[k])
            for k in self.notification_keys(node):
                self.notification_fake(node[k])
            if node.get("e") in ("u/", "r/") and isinstance(node.get("t"), str):  # parsed rich text
                (self.register_user if node["e"] == "u/" else self.register_sub)(node["t"])
            if user_link_key(node):
                self.register_user(node["detailsLink"])
            for k, v in node.items():
                nk = norm_key(k).replace("_", "")
                if isinstance(v, str):
                    if is_redditor and nk in USERNAME_FIELDS_REDDITOR:
                        self.register_user(v)
                    if norm_key(k) in LEGACY_USER_FIELDS:
                        self.register_user(v)
                    if nk in ANY_USERNAME_FIELDS:
                        self.register_user(v)
                self.collect(v, "redditor" if (k == "data" and node.get("kind") == "t2") else k)
            self._collect_relations(node)
        elif isinstance(node, list):
            for v in node:
                self.collect(v, parent_key)
        elif isinstance(node, str):
            self.collect_string(node)

    @staticmethod
    def is_redditor(node, key):
        typename = str(node.get("__typename", ""))
        pk = norm_key(key).replace("_", "")
        # (ProfilePost is a post on a profile, not a redditor)
        return (any(t in typename for t in REDDITOR_TYPENAMES) and not typename.endswith(("Post", "Comment"))) \
            or pk in REDDITOR_CONTAINER_KEYS \
            or node.get("kind") == "t2"

    def collect_string(self, s, depth=0):
        for m in URL_RE.finditer(s):
            u = urlsplit(m.group(0).rstrip(".,;:!"))
            if (u.hostname or "").lower() in MEDIA_HOSTS:
                self.media_path(u.hostname.lower(), u.path)
        for m in FULLNAME_RE.finditer(s):
            self.register_id(m.group(1), m.group(2))
        for m in GLUED_FULLNAME_RE.finditer(s):
            self.register_id(m.group(1)[:-1], m.group(2))
        for m in PERMALINK_ID_RE.finditer(s):  # IDs that may appear only in a URL (inbox deeplinks)
            self.register_id("t3", m.group(1))
            if m.group(2):
                self.register_id("t1", m.group(2))
        for m in REDDIT_SHORTLINK_RE.finditer(s):
            self.register_id("t3", m.group(1))
        for m in COMMENTTREE_RE.finditer(s):
            self.register_id("t3", m.group(1))
        for m in USER_PATH_RE.finditer(s):
            self.register_user(m.group(2))
        for kind, name in richtext_mentions(s):
            if kind == "u/":
                self.register_user(name)
            else:
                self.register_sub(name)
        for m in SUB_PATH_RE.finditer(s):
            self.register_sub(m.group(2))
        if depth < 2:
            dec = b64_decode_text(s)
            if dec:
                self.collect_string(dec[0], depth + 1)

    def register_sub(self, name):
        if not isinstance(name, str):
            return
        n = name[2:] if name.lower().startswith("r/") else name
        low = n.lower()
        if low in self.account_names and low not in self.sub_fakes:
            taken = {v.lower() for v in self.sub_fakes.values()}
            i, fake = 1, "houston_test_sub"
            while fake in taken:
                i += 1
                fake = f"houston_test_sub{i}"
            self.sub_fakes[low] = fake

    def sub_fake_value(self, v):
        """Whole-value subreddit field ('Name' or 'r/Name') -> placeholder, or None."""
        pre = v[:2] if v.lower().startswith("r/") else ""
        fake = self.sub_fakes.get(v[len(pre):].lower())
        return pre + fake if fake else None

    def collect_user_variables(self, req):
        """Pass 1: usernames passed as `name` to user operations, so replies and requests agree."""
        ops = req.get("operations") if isinstance(req.get("operations"), list) else [req]
        for op in ops:
            if USER_OPERATION_RE.search(str(op.get("operationName") or "")):
                for key, v in (op.get("variables") or {}).items():
                    if key in USER_NAME_VARIABLES:
                        self.register_user(v)

    def fix_sub_variables(self, req, sreq):
        """A top-level GraphQL variable `name` (or list `names`) holds subreddit names in subreddit
        operations (e.g. FetchStructuredStyleAndWidgets, SubredditsForNames). It went through the account-name pass above; give it
        the subreddit placeholder instead, unless the operation is about a user."""
        ops = req.get("operations") if isinstance(req.get("operations"), list) else [req]
        sops = sreq.get("operations") if isinstance(sreq.get("operations"), list) else [sreq]
        for op, sop in zip(ops, sops):
            opname = str(op.get("operationName") or "")
            svars = sop.get("variables")
            if not isinstance(svars, dict):
                continue
            if USER_OPERATION_RE.search(opname):
                # GetRedditorByNameApollo(name:), UserComments(name:), UserTrophies(name:): a username
                for key, v in (op.get("variables") or {}).items():
                    if key in USER_NAME_VARIABLES and isinstance(v, str):
                        pre = v[:2] if v.lower().startswith("u/") else ""
                        self.register_user(v)
                        fake = self.user_fake(v[len(pre):])
                        if fake:
                            svars[key] = pre + fake
                continue
            for key, v in (op.get("variables") or {}).items():
                if key in SUB_NAME_VARIABLES and isinstance(v, str):
                    self.register_sub(v)
                    fake = self.sub_fake_value(v)
                    if fake:
                        svars[key] = fake
                elif key in SUB_NAME_LIST_VARIABLES and isinstance(v, list) and isinstance(svars.get(key), list):
                    # e.g. SubredditsForNames(names: [...]): fix each entry that is a subreddit placeholder
                    for i, item in enumerate(v):
                        if isinstance(item, str) and i < len(svars[key]):
                            self.register_sub(item)
                            fake = self.sub_fake_value(item)
                            if fake:
                                svars[key][i] = fake

    def _collect_relations(self, d):
        typename = str(d.get("__typename", ""))
        for key, v in d.items():
            if is_sub_value_key(key):
                self.register_sub(v)
        if isinstance(d.get("subreddit"), dict):
            self._collect_relations({**d["subreddit"], "__typename": "Subreddit"})
        if typename == "Subreddit" or d.get("kind") == "t5":
            inner = d.get("data", d) if isinstance(d.get("data"), dict) else d
            for key in ("name", "display_name", "displayName", "prefixedName", "display_name_prefixed"):
                v = inner.get(key)
                if isinstance(v, str) and not v.startswith("t5_"):
                    self.register_sub(v)
        # legacy listing children
        name, sub = d.get("name"), d.get("subreddit")
        if isinstance(name, str) and isinstance(sub, str):
            if name.startswith("t3_"):
                self.post_sub[name[3:]] = sub.lower()
        link_id = d.get("link_id")
        if isinstance(name, str) and name.startswith("t1_") and isinstance(link_id, str) and link_id.startswith("t3_"):
            self.comment_post[name[3:]] = link_id[3:]
            # a legacy comment names its post's subreddit even when the post itself is deleted
            if isinstance(sub, str) and sub:
                self.post_sub.setdefault(link_id[3:], sub.lower())
        # legacy /api/comment reply things (id + link) and GraphQL comments (id + postInfo.id)
        cid, link = d.get("id"), d.get("link")
        post_info = d.get("postInfo") if isinstance(d.get("postInfo"), dict) else {}
        link = link if isinstance(link, str) else post_info.get("id")
        if isinstance(cid, str) and cid.startswith("t1_") and isinstance(link, str) and link.startswith("t3_"):
            self.comment_post[cid[3:]] = link[3:]
        # GraphQL post objects
        gid = d.get("id")
        gsub = d.get("subreddit")
        if isinstance(gid, str) and gid.startswith("t3_") and isinstance(gsub, dict):
            sname = gsub.get("name") or (gsub.get("prefixedName") or "").removeprefix("r/")
            if sname:
                self.post_sub[gid[3:]] = sname.lower()

    # ---- helpers for pass 2
    def sub_from_dict(self, d, inherited):
        sub = d.get("subreddit")
        if isinstance(sub, str) and sub:
            return sub.lower()
        if isinstance(sub, dict):
            n = sub.get("name") or (sub.get("prefixedName") or "").removeprefix("r/")
            if n:
                return n.lower()
        if d.get("__typename") == "Subreddit" or d.get("kind") == "t5":
            inner = d.get("data", d)
            n = inner.get("display_name") or inner.get("name")
            if isinstance(n, str) and not n.startswith("t5_"):
                return n.lower()
        for key in ("id", "name", "link_id", "postId", "linkId"):
            v = d.get(key)
            if isinstance(v, str) and v.startswith("t3_") and v[3:] in self.post_sub:
                return self.post_sub[v[3:]]
            if isinstance(v, str) and v.startswith("t1_"):
                post = self.comment_post.get(v[3:])
                if post and post in self.post_sub:
                    return self.post_sub[post]
        return inherited

    def sub_from_text(self, s):
        """Best-effort subreddit for a request: path or the posts named in it."""
        m = re.search(r"/r/([A-Za-z0-9_]+)", s)
        if m:
            return m.group(1).lower()
        subs = {self.post_sub.get(b) for _, b in FULLNAME_RE.findall(s) if _ == "t3"}
        m2 = re.search(r"/comments/([0-9a-z]+)", s)
        if m2:
            subs.add(self.post_sub.get(m2.group(1)))
        subs.discard(None)
        return subs.pop() if len(subs) == 1 else None

    def cell_group_sub(self, group, inherited):
        """Subreddit of one server-driven post cell group (feeds, related posts, crosspost inner
        posts): its MetadataCell's `r/<name>`, else the post its groupId names, else inherited
        (None inside related posts and crossposts, so their text is replaced)."""
        def metadata(cells):
            for c in cells if isinstance(cells, list) else []:
                if not isinstance(c, dict):
                    continue
                ds = c.get("detailsString")
                if isinstance(ds, str) and ds.lower().startswith("r/"):
                    return ds[2:].lower()
                if isinstance(c.get("subredditName"), str) and c["subredditName"]:
                    return c["subredditName"].removeprefix("r/").lower()
                nested = metadata([v for v in c.values() if isinstance(v, dict) and "Metadata" in str(v.get("__typename", ""))])
                if nested:
                    return nested
            return None
        found = metadata(group.get("cells"))
        if found:
            return found
        gid = group.get("groupId")
        if isinstance(gid, str) and gid.startswith("t3_") and gid[3:] in self.post_sub:
            return self.post_sub[gid[3:]]
        return inherited

    def request_sub(self, req):
        """Subreddit a request is about: its path, the posts it names, or (GraphQL, non-user
        operations) a `subredditName`/`name` variable, as in FetchStructuredStyleAndWidgets."""
        found = self.sub_from_text(req.get("path", "") + " " + json.dumps(req.get("variables", {}))
                                   + " " + json.dumps(req.get("form", {})))
        if found:
            return found
        form = req.get("form") or {}
        if isinstance(form.get("sr"), str) and form["sr"]:  # /api/submit
            return form["sr"].removeprefix("r/").lower()
        for key in ("thing_id", "id", "parent"):  # /api/comment, editusertext, del, vote, save
            v = form.get(key)
            if isinstance(v, str) and v.startswith("t1_"):
                post = self.comment_post.get(v[3:])
                if post in self.post_sub:
                    return self.post_sub[post]
        ops = req.get("operations") if isinstance(req.get("operations"), list) else [req]
        names = set()
        for op in ops:
            if USER_OPERATION_RE.search(str(op.get("operationName") or "")):
                continue
            for key, v in (op.get("variables") or {}).items():
                if key in SUB_NAME_VARIABLES and isinstance(v, str) and v:
                    names.add(v.removeprefix("r/").lower())
        return names.pop() if len(names) == 1 else None

    def is_own_account(self, node):
        """The capturing account's own record: GetAccount's Identity, or a t2 for a configured account."""
        if node.get("__typename") == "Identity":
            return True
        data = node.get("data")
        if node.get("kind") == "t2" and isinstance(data, dict) and isinstance(data.get("name"), str):
            n = data["name"].lower()
            return n in self.account_names or n in {v for k, v in self.users.items() if k in self.account_names}
        return False

    def fix_created(self, node):
        """Replace the account's creation time (which narrows the account down) with a fixed one."""
        if isinstance(node, dict):
            out = {}
            for k, v in node.items():
                if k in ("created", "created_utc") and isinstance(v, (int, float)) and not isinstance(v, bool):
                    out[k] = type(v)(FIXED_CREATED_EPOCH)
                elif k == "createdAt" and isinstance(v, str) and re.match(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d", v):
                    out[k] = FIXED_CREATED_ISO + re.sub(r"(?<=^\.)\d+", lambda m: "0" * len(m.group(0)), v[19:])
                else:
                    out[k] = self.fix_created(v)
            return out
        if isinstance(node, list):
            return [self.fix_created(v) for v in node]
        return node

    def mention_fake(self, kind, name):
        if kind == "u/":
            fake = self.user_fake(name)
            return fake if fake else (name if name.lower() in KEEP_USERNAMES else PH_NAME)
        return self.sub_fakes.get(name.lower(), name)  # subreddit names stay unless renamed

    def scrub_richtext_mentions(self, s):
        """Replace the `t` of u/ and r/ elements in a rich-text document serialised into a string,
        editing only that value so the rest of the string stays byte-for-byte the same."""
        def element(m):
            obj = m.group(0)
            kind = RT_KIND_RE.search(obj)
            t = RT_TEXT_RE.search(obj)
            if not kind or not t:
                return obj
            fake = self.mention_fake(kind.group(1), t.group(2))
            return obj[:t.start(2)] + fake + obj[t.end(2):]
        return RT_ELEMENT_RE.sub(element, s)

    def keep_text(self, sub):
        """Decided on the real subreddit name (case-insensitive); a placeholder name is mapped back."""
        if not sub:
            return False
        sub = sub.lower()
        if sub in self.keep_subs:
            return True
        return any(fake.lower() == sub and real in self.keep_subs for real, fake in self.sub_fakes.items())

    # ---- pass 2: rewrite
    def scrub(self, node, key="", sub=None, force_ph=False, in_flair=False, depth=0):
        if isinstance(node, dict):
            typename = str(node.get("__typename", ""))
            if node.get("kind") == "t4" or "Message" in typename or "Chat" in typename:
                force_ph = True
            fk = norm_key(key)
            if fk.startswith(("author_flair", "user_flair")) or typename == "AuthorFlair":
                in_flair = "user"
            elif not in_flair and ("flair" in fk or "Flair" in typename):
                in_flair = "post"
            if typename in RESET_SUB_TYPENAMES:
                sub = None  # posts inside come from other subreddits; don't inherit keep-text
            sub = self.sub_from_dict(node, sub)
            if typename == "CellGroup" or isinstance(node.get("cells"), list):
                sub = self.cell_group_sub(node, sub)
            cell_text_keys = CELL_TEXT_KEYS.get(typename, ())
            is_redditor = self.is_redditor(node, key)
            is_sub = typename == "Subreddit" or node.get("kind") == "t5" or key == "subreddit"
            link_key = user_link_key(node)
            poll_keys = self.poll_option_keys(node, key)
            notification_keys = self.notification_keys(node)
            out = {}
            for k, v in node.items():
                nk = norm_key(k)
                if k == "t" and node.get("e") in ("u/", "r/") and isinstance(v, str):
                    out[k] = self.mention_fake(node["e"], v)
                    continue
                if k in notification_keys and isinstance(v, (str, list)):
                    out[k] = self.notification_fake(v)
                    continue
                if k in poll_keys and isinstance(v, (str, int)) and not isinstance(v, bool):
                    out[k] = self.poll_option_fake(v)
                    continue
                if k == link_key:
                    fake = self.user_fake(v)
                    out[k] = fake if fake else (v if v.lower() in KEEP_USERNAMES else PH_NAME)
                    continue
                if k == "domain" and isinstance(v, str) and v.startswith("self."):
                    fake = self.self_domain_fake(node, v)
                    if fake:
                        out[k] = fake
                        continue
                if k in cell_text_keys and isinstance(v, str) and v and (force_ph or not self.keep_text(sub)):
                    self.counts["text"] += 1
                    out[k] = self.placeholder_for(nk, v)
                    continue
                if DROP_KEY_RE.match(nk):
                    self.counts["keys_dropped"] += 1
                    continue
                newk = self.scrub_string(str(k)) if isinstance(k, str) else k
                child_key = "redditor" if (k == "data" and node.get("kind") == "t2") else k
                if isinstance(v, str) and (is_sub_value_key(k) or (is_sub and k in SUB_OBJECT_NAME_KEYS)
                                           or (is_sub and k == "title" and v.lower() in self.sub_fakes)
                                           or (k == "detailsLink" and str(node.get("detailsString", "")).lower().startswith("r/"))):
                    fake = self.sub_fake_value(v)
                    if fake:
                        out[newk] = fake
                        continue
                if k == "data" and node.get("kind") == "t5" and isinstance(v, dict):
                    v = {kk: (self.sub_fake_value(vv) or vv) if kk in SUB_OBJECT_NAME_KEYS and isinstance(vv, str) else vv
                         for kk, vv in v.items()}
                out[newk] = self.scrub_value(child_key, nk, v, sub, force_ph, in_flair, is_redditor, depth)
            if self.is_own_account(node):
                out = self.fix_created(out)
            return out
        if isinstance(node, list):
            return [self.scrub(v, key, sub, force_ph, in_flair, depth) for v in node]
        if isinstance(node, str):
            return self.scrub_string(node)
        return node

    def scrub_value(self, k, nk, v, sub, force_ph, in_flair, is_redditor, depth):
        if SECRET_KEY_RE.search(nk) and v is not None and not isinstance(v, (bool, dict, list)):
            self.counts["tokens"] += 1
            if isinstance(v, str) and UUID_RE.match(v):
                return FAKE_UUID
            return "" if nk == "modhash" else REDACTED
        if PERSONAL_KEY_RE.search(nk) and v is not None and not isinstance(v, (bool, dict, list)):
            return REDACTED if isinstance(v, str) else 0
        if PERSONAL_KEY_RE.search(nk) and isinstance(v, dict):
            return {kk: (REDACTED if isinstance(vv, str) else vv) for kk, vv in v.items()}
        flat = nk.replace("_", "")
        if isinstance(v, str):
            # usernames in known fields: whole-value replacement
            if (is_redditor and flat in USERNAME_FIELDS_REDDITOR) or nk in LEGACY_USER_FIELDS \
                    or flat in ANY_USERNAME_FIELDS:
                pre = v[:2] if v.lower().startswith(("u/", "u_")) else ""
                fake = self.user_fake(v[len(pre):])
                if fake:
                    return pre + fake
                if is_redditor and flat == "displayname" and v.lower() not in KEEP_USERNAMES:
                    self.counts["text"] += 1
                    return PH_NAME
            if v and self.is_user_flair_text(nk, in_flair) and (force_ph or not self.keep_text(sub)):
                self.counts["text"] += 1
                return self.flair_richtext_placeholder(v) if v.lstrip().startswith(("{", "[")) else PH_FLAIR
            if is_redditor and flat in ("title", "publicdescriptiontext", "description") and v:
                self.counts["text"] += 1
                return PH_TEXT
            if (flat in TEXT_KEYS or nk in TEXT_KEYS) and not in_flair and v and not is_tombstone(v) \
                    and (force_ph or not self.keep_text(sub)):
                self.counts["text"] += 1
                return self.placeholder_for(nk, v)
            if nk == "id" and v in self.ids:
                return self.ids[v]
            return self.scrub_string(v)
        if isinstance(v, dict) and (flat in TEXT_KEYS) and not in_flair and (force_ph or not self.keep_text(sub)):
            # e.g. content: { markdown, richtext, html } handled per key; a structured richtext doc:
            if "document" in v:
                self.counts["text"] += 1
                return json.loads(PH_RICHTEXT)
        if isinstance(v, (dict, list)):
            return self.scrub(v, k, sub, force_ph, in_flair, depth + 1)
        return v

    @staticmethod
    def is_user_flair_text(nk, in_flair):
        """Flair text a user picked for themselves (author/user flair, not post flair)."""
        if nk in ("author_flair_text", "user_flair_text"):
            return True
        return in_flair == "user" and nk in ("text", "t", "richtext")

    def flair_richtext_placeholder(self, v):
        """User flair richtext serialised as a JSON element list ('[{"e":"text","t":…},{"e":"emoji",
        "a":":x:","u":…}]'): replace only the text elements' `t`, as the legacy author_flair_richtext
        list is scrubbed, so both sides keep the same elements (emoji `a`/`u` included)."""
        try:
            elems = json.loads(v)
        except ValueError:
            return PH_RICHTEXT
        if not isinstance(elems, list) or not all(isinstance(e, dict) for e in elems):
            return PH_RICHTEXT
        out = []
        for e in elems:
            e = dict(e)
            if e.get("e") == "text" and isinstance(e.get("t"), str):
                e["t"] = PH_FLAIR
            for k in ("u", "a"):
                if isinstance(e.get(k), str):
                    e[k] = self.scrub_string(e[k])
            out.append(e)
        compact = '": "' not in v
        return json.dumps(out, ensure_ascii=False, separators=(",", ":") if compact else None)

    def placeholder_for(self, nk, v):
        if nk in ("title", "link_title", "subject") or nk.endswith("title"):
            return PH_TITLE
        if nk == "richtext" or nk == "rtjson" or v.lstrip().startswith(("{\"document\"", "[{\"e\"")):
            return PH_RICHTEXT
        if "&lt;" in v:
            return PH_HTML.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")
        if nk.endswith("html") or v.lstrip().startswith("<"):
            return PH_HTML
        return PH_TEXT

    def scrub_string(self, s, depth=0):
        if not s:
            return s
        # 1. tokens and emails
        s, n = JWT_RE.subn("[token removed]", s)
        s, n2 = BEARER_RE.subn("[token removed]", s)
        self.counts["tokens"] += n + n2

        def email_sub(m):
            tld = m.group(0).rsplit(".", 1)[-1].lower()
            if tld in IMAGE_TLDS:
                return m.group(0)
            self.counts["emails"] += 1
            return "[email removed]"
        s = EMAIL_RE.sub(email_sub, s)
        for secret in self.secrets:
            s = re.sub(re.escape(secret), REDACTED, s, flags=re.IGNORECASE)
        # 2. base64 wrappers (feed cursors etc.)
        if depth < 2:
            dec = b64_decode_text(s)
            if dec:
                inner = self.scrub_string(dec[0], depth + 1)
                if inner != dec[0]:
                    return b64_encode_text(inner, dec[1])
        # 3. URLs
        s = URL_RE.sub(lambda m: self.scrub_url(m.group(0)), s)
        if s.startswith(("/r/", "/user/", "/u/")):
            s = self.scrub_reddit_path(s)
        # 3b. rich-text mention elements {"e":"u/","t":"name"} / {"e":"r/",...} inside JSON strings
        if '"e":' in s or '\\"e\\":' in s:
            s = self.scrub_richtext_mentions(s)
        # 4a. subreddits that need a placeholder, in r/Name form (before 4b, which would turn a
        #     subreddit named like an account into the account's user placeholder)
        if self.sub_fakes:
            s = SUB_PATH_RE.sub(lambda m: m.group(1) + self.sub_fakes.get(m.group(2).lower(), m.group(2)), s)
            s = SELF_DOMAIN_RE.sub(lambda m: m.group(1) + self.sub_fakes.get(m.group(2).lower(), m.group(2)), s)
            s = DATA_SUBREDDIT_RE.sub(lambda m: m.group(1) + self.sub_fakes.get(m.group(2).lower(), m.group(2)), s)
        # 4b. capturing accounts' names anywhere
        for rx, fake in self.global_names:
            s = self._name_sub(rx, fake, s)
        # 5. other users in /u/x, /user/x, u_x forms
        def user_sub(m):
            fake = self.user_fake(m.group(2))
            return m.group(1) + fake if fake else m.group(0)
        s = USER_PATH_RE.sub(user_sub, s)
        # 6. IDs (fullnames, and bare IDs we have seen as fullnames)
        def id_sub(m):
            prefix, bare = (m.group(1), m.group(2)) if m.group(1) else ("", m.group(4))
            fake = self.ids.get(bare)
            if fake is None:
                return m.group(0)
            if not prefix and len(bare) < 5 and s != bare:
                return m.group(0)
            return prefix + fake
        s = ID_TOKEN_RE.sub(id_sub, s)
        # fullnames glued to a word ("CarouselVideoPostComponentt3_<id>"): known IDs only
        s = GLUED_ID_RE.sub(lambda m: m.group(1) + self.ids.get(m.group(2), m.group(2)), s)
        # 7. media IDs referenced outside URLs (previewMediaId, media_metadata keys)
        if self.media:
            # (preview image IDs can hold - and _; known IDs only, so other words are untouched)
            s = re.sub(r"[A-Za-z0-9_-]{10,}", lambda m: self.media.get(m.group(0), m.group(0)), s)
            s = re.sub(r"[A-Za-z0-9]{10,}", lambda m: self.media.get(m.group(0), m.group(0)), s)
        # 8. renamed subreddits
        for real, fake in self.sub_renames.items():
            if real in self.account_names:
                continue  # plain-text mentions of an account's name stay the user placeholder
            s = self._name_sub(self._word_re(real), fake, s)
        return s

    def scrub_reddit_path(self, path):
        def slug_sub(m):
            if not self.keep_text(m.group(2).lower()):
                return m.group(1) + PH_SLUG
            # A kept title's slug can still hold a configured name glued to other letters
            # ("r<name>_lounge"). Subreddit placeholders first: a slug names a subreddit more often
            # than an account when the two share a name.
            slug = m.group(3)
            for real, fake in sorted(self.sub_fakes.items(), key=lambda kv: -len(kv[0])):
                slug = self._name_sub(self._word_re(real), fake, slug)
            for rx, fake in self.global_names:
                slug = self._name_sub(rx, fake, slug)
            return m.group(1) + slug
        return PERMALINK_SLUG_RE.sub(slug_sub, path)

    def scrub_query(self, query, media=False):
        pairs = []
        for k, v in parse_qsl(query, keep_blank_values=True):
            if media and k.lower() not in MEDIA_QUERY_KEEP:
                continue
            if QUERY_DROP_RE.match(k) or DROP_KEY_RE.match(norm_key(k)) or SECRET_KEY_RE.search(norm_key(k)):
                continue
            pairs.append((k, self.scrub_string(v)))
        return urlencode(pairs, safe=",:/")

    def scrub_url(self, url):
        trail = ""
        while url and url[-1] in ".,;:!":
            trail, url = url[-1] + trail, url[:-1]
        try:
            u = urlsplit(url)
        except ValueError:
            return "[url removed]" + trail
        host = (u.hostname or "").lower()
        if u.scheme in ("ws", "wss"):
            return urlunsplit((u.scheme, u.netloc, self.scrub_reddit_path(u.path), "", "")) + trail
        if host in MEDIA_HOSTS:
            return urlunsplit((u.scheme, u.netloc, self.media_path(host, u.path),
                               self.scrub_query(u.query, media=True), "")) + trail
        path = u.path
        if host.endswith(("reddit.com", "redd.it")):
            path = self.scrub_reddit_path(path)
        return urlunsplit((u.scheme, u.netloc, path, self.scrub_query(u.query), u.fragment)) + trail

    def media_path(self, host, path):
        key = (host, path)
        if key in self.media_paths:
            return self.media_paths[key]
        segs = [s for s in path.split("/") if s]
        if not segs:
            return path
        if host in VIDEO_HOSTS and re.match(r"^[A-Za-z0-9]{10,}$", segs[0]):
            rest = segs[1:]
            fake = "/" + self.media_fake(segs[0])
            if rest and all(VIDEO_RENDITION_SEGMENT.match(r) for r in rest):
                fake += "/" + "/".join(rest)
            self.media_paths[key] = fake
            return fake
        last = segs[-1]
        stem, dot, ext = last.rpartition(".")
        if not dot:
            stem, ext = last, ""
        ext = ("." + ext) if dot and len(ext) <= 5 else ""
        if GENERIC_MEDIA_SEGMENT.match(last) and len(segs) > 1:
            core = segs[-2]
            fake = "/" + self.media_fake(core) + "/" + last
        else:
            # A preview image's ID can be its whole file name, dashes included (external-preview).
            core = stem if stem in self.media else (stem.rsplit("-", 1)[-1] if "-" in stem else stem)
            # An all-lowercase word is an emoji or subreddit name (emoji URLs end in it), not a media ID;
            # keying on it would turn that subreddit's name into a media placeholder everywhere.
            if stem not in self.media and (not re.match(r"^[A-Za-z0-9]{10,}$", core) or re.match(r"^[a-z]+$", core)):
                core = host + path  # no recognisable media ID: one placeholder per distinct path
            fake = "/" + self.media_fake(core) + ext
        self.media_paths[key] = fake
        return fake


# ---------------------------------------------------------------- HAR handling

def har_body(content):
    if not content:
        return None
    text = content.get("text")
    if text is None:
        return None
    if content.get("encoding") == "base64":
        try:
            text = base64.b64decode(text).decode("utf-8")
        except (binascii.Error, UnicodeDecodeError):
            return None
    return text


def parse_json(text):
    if text is None:
        return None
    try:
        return json.loads(text)
    except ValueError:
        return None


def safe_headers(headers):
    out = {}
    for h in headers or []:
        name = str(h.get("name", "")).lower()
        if name in SAFE_HEADERS:
            out[name] = h.get("value", "")
    return out


def slugify(path):
    p = path[:-5] if path.endswith(".json") else path
    s = re.sub(r"[^A-Za-z0-9_]+", "-", p).strip("-").lower()
    return s or "root"


def build_request(entry, kind):
    req = entry["request"]
    u = urlsplit(req["url"])
    body_text = req.get("postData", {}).get("text") if req.get("postData") else None
    body = parse_json(body_text)
    out = {"method": req.get("method", "GET"), "host": u.hostname, "path": u.path, "query": u.query,
           "headers": safe_headers(req.get("headers"))}
    if kind == "legacy" and body_text and body is None:
        # form-encoded read (morechildren): keep the parsed fields; secrets are dropped by the scrub pass
        out["form"] = dict(parse_qsl(body_text, keep_blank_values=True))
    if kind == "gql":
        ops = body if isinstance(body, list) else [body]
        cleaned = []
        for op in ops:
            if not isinstance(op, dict):
                continue
            c = {"operationName": op.get("operationName") or op.get("operation") or op.get("id")}
            c["variables"] = op.get("variables", {})
            pq = (op.get("extensions") or {}).get("persistedQuery")
            if isinstance(pq, dict):
                c["extensions"] = {"persistedQuery": {k: pq[k] for k in ("version", "sha256Hash") if k in pq}}
            if isinstance(op.get("query"), str):
                c["query"] = op["query"]
            cleaned.append(c)
        if isinstance(body, list):
            out["operations"] = cleaned
            out["operationName"] = "+".join(str(c["operationName"]) for c in cleaned)
        elif cleaned:
            out.update(cleaned[0])
        else:
            out["operationName"] = None
    return out


def build_response(entry):
    resp = entry.get("response", {})
    text = har_body(resp.get("content"))
    body = parse_json(text)
    return {"status": resp.get("status"), "headers": safe_headers(resp.get("headers")),
            "body": body if body is not None else text}


def safe_name(s):
    return re.sub(r"[^A-Za-z0-9_.+-]+", "_", str(s or "unknown"))[:80]


def import_har(har_path, scenario, source, date, account_type, out_root, config_path=DEFAULT_LOCAL_CONFIG,
               force=False, log=sys.stderr):
    with open(har_path, encoding="utf-8") as f:
        har = json.load(f)
    entries = har.get("log", {}).get("entries", [])
    cfg = load_config(config_path)
    if not os.path.exists(config_path or ""):
        print("warning: no scrub.local.json; the capturing account's identity is only caught by field rules",
              file=log)

    picked = []
    dropped = 0
    for e in entries:
        kind = classify(e)
        if kind is None:
            dropped += 1
            continue
        picked.append((kind, build_request(e, kind), build_response(e)))
    print(f"import: {len(picked)} Reddit calls kept, {len(entries) - len(picked)} other entries dropped", file=log)
    if not picked:
        raise SystemExit("import: nothing to import (no Reddit GraphQL or legacy .json calls in the HAR)")

    sc = Scrubber(cfg)
    for _, req, resp in picked:
        sc.collect_media_ids(resp["body"])
    # pass 1: learn every ID, username and post->subreddit relation in the scenario
    for _, req, resp in picked:
        sc.collect(req)
        sc.collect(resp["body"])
        sc.collect_string(req["path"] + "?" + req["query"])
        sc.collect_user_variables(req)
        children = (req.get("form") or {}).get("children")
        if isinstance(children, str):
            for child in filter(None, (c.strip() for c in children.split(","))):
                sc.register_bare_or_full("t1", child)
        for key in ("id", "link_id"):
            sc.register_bare_or_full("t1" if key == "id" else "t3", (req.get("form") or {}).get(key))

    files, gql_n, expected_names, hosts = [], 0, {}, set()
    for kind, req, resp in picked:
        hosts.add(req["host"])
        ctx = sc.request_sub(req)
        sreq = sc.scrub(req, sub=ctx)
        sreq["path"] = sc.scrub_reddit_path(sc.scrub_string(req["path"]))
        sreq["query"] = sc.scrub_query(req["query"])
        sresp = sc.scrub(resp, sub=ctx)
        if kind == "gql":
            sc.fix_sub_variables(req, sreq)
            gql_n += 1
            stem = f"{gql_n:02d}-{safe_name(sreq.get('operationName'))}"
            files.append({"kind": "graphql", "request": stem + ".request.json", "response": stem + ".response.json",
                          "_data": (sreq, sresp)})
        else:
            if not isinstance(sresp["body"], (dict, list)):
                print(f"import: skipping non-JSON legacy reply {req['path']}", file=log)
                continue
            slug = slugify(sreq["path"])
            n = expected_names.get(slug, 0) + 1
            expected_names[slug] = n
            name = slug if n == 1 else f"{slug}-{n}"
            files.append({"kind": "legacy", "expected": f"expected/{name}.json",
                          "request": {k: sreq[k] for k in ("method", "host", "path", "query", "form") if k in sreq},
                          "status": sresp["status"], "headers": sresp["headers"], "_data": sresp["body"]})

    client, _, version = source.partition("-")
    folder_name = f"{source}-{date}"
    scen_dir = os.path.join(out_root, scenario)
    final_dir = os.path.join(scen_dir, folder_name)
    if os.path.exists(final_dir) and not force:
        raise SystemExit(f"import: {final_dir} already exists (use --force to replace)")
    os.makedirs(scen_dir, exist_ok=True)
    tmp_dir = tempfile.mkdtemp(prefix=f".{folder_name}.tmp-", dir=scen_dir)
    meta = {
        "source": {"client": client, "version": version or None},
        "date": date,
        "account_type": account_type,
        "hosts": sorted(h for h in hosts if h),
        "scrubber_version": SCRUBBER_VERSION,
        "calls": [{k: v for k, v in f.items() if k != "_data"} for f in files],
    }
    try:
        os.makedirs(os.path.join(tmp_dir, "expected"), exist_ok=True)
        for f in files:
            if f["kind"] == "graphql":
                write_json(os.path.join(tmp_dir, f["request"]), f["_data"][0])
                write_json(os.path.join(tmp_dir, f["response"]), f["_data"][1])
            else:
                write_json(os.path.join(tmp_dir, f["expected"]), f["_data"])
        if not os.listdir(os.path.join(tmp_dir, "expected")):
            os.rmdir(os.path.join(tmp_dir, "expected"))
        write_json(os.path.join(tmp_dir, "meta.json"), meta)

        map_path = os.path.join(scen_dir, f"{folder_name}.map.local.json")
        write_json(map_path, {
            "note": "Real -> placeholder table for debugging. Local only; never commit.",
            "ids": {f"{sc.id_kinds.get(k, '')}_{k}": v for k, v in sc.ids.items()},
            "users": sc.users, "subreddits": sc.sub_fakes, "media": sc.media, "poll_options": sc.poll_options, "notifications": sc.notifications,
            "media_paths": {f"{h}{p}": v for (h, p), v in sc.media_paths.items()},
            "counts": sc.counts,
        })

        findings = checker.check_paths([tmp_dir], local_config=config_path, out=None)
        if findings:
            checker.report(findings, out=log)
            raise SystemExit("import: check failed on the scrubbed output; nothing written")
        if os.path.exists(final_dir):
            shutil.rmtree(final_dir)
        os.replace(tmp_dir, final_dir)
    finally:
        if os.path.exists(tmp_dir):
            shutil.rmtree(tmp_dir)
    print(f"import: wrote {final_dir} ({gql_n} GraphQL calls, {len(files) - gql_n} legacy replies); "
          f"map at {map_path}", file=log)
    print(f"import: replaced {len(sc.ids)} IDs, {len(sc.users)} usernames, {len(sc.media)} media IDs, "
          f"{sc.counts['text']} text fields, {sc.counts['tokens']} tokens, {sc.counts['emails']} emails",
          file=log)
    return final_dir


def write_json(path, data):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")


# ---------------------------------------------------------------- CLI

def main(argv=None):
    ap = argparse.ArgumentParser(description="Houston fixture scrubber")
    sub = ap.add_subparsers(dest="cmd", required=True)

    imp = sub.add_parser("import", help="scrub a Proxyman HAR export into a fixture folder")
    imp.add_argument("har")
    imp.add_argument("--scenario", required=True, help="e.g. post-detail")
    imp.add_argument("--source", required=True, help="client-version, e.g. ios-2026.47")
    imp.add_argument("--date", required=True, help="capture date, YYYY-MM-DD")
    imp.add_argument("--account-type", required=True, help="e.g. api-key-free-ratelimited")
    imp.add_argument("--out", default="fixtures", help="fixtures root (default: fixtures)")
    imp.add_argument("--config", default=DEFAULT_LOCAL_CONFIG, help="local identity config")
    imp.add_argument("--force", action="store_true", help="replace an existing output folder")

    chk = sub.add_parser("check", help="fail if anything sensitive remains")
    chk.add_argument("paths", nargs="+")
    chk.add_argument("--config", default=DEFAULT_LOCAL_CONFIG, help="local identity config (optional)")
    chk.add_argument("--strict", action="store_true", help="also fail on *.local.json files (use in CI)")

    a = ap.parse_args(argv)
    if a.cmd == "import":
        if not re.match(r"^\d{4}-\d{2}-\d{2}$", a.date):
            ap.error("--date must be YYYY-MM-DD")
        import_har(a.har, a.scenario, a.source, a.date, a.account_type, a.out, a.config, a.force)
        return 0
    findings = checker.check_paths(a.paths, local_config=a.config, strict=a.strict)
    return checker.report(findings)


if __name__ == "__main__":
    sys.exit(main())
