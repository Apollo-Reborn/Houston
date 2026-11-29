"""Leak check for Houston fixtures.

This module is the second line of defence behind the importer in scrub.py.
It deliberately shares no code with the importer's replacement logic: it
only looks for things that must never appear in a committed fixture.

Usable on its own (CI runs it without the local config):
    python3 tools/scrub/scrub.py check fixtures/
"""

import base64
import binascii
import json
import os
import re
import sys

# Header names a fixture may carry. Anything else under a "headers" object fails.
SAFE_HEADERS = {
    "content-type",
    "accept",
    "x-ratelimit-used",
    "x-ratelimit-remaining",
    "x-ratelimit-reset",
}

# (label, compiled pattern). Applied to every string value and every object key.
PATTERNS = [
    ("JWT", re.compile(r"eyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}")),
    ("JWT header", re.compile(r"eyJhbGciOi")),
    ("Bearer token", re.compile(r"(?i)\bbearer\s+\S")),
    ("Basic auth", re.compile(r"(?i)\bbasic\s+[A-Za-z0-9+/=]{8,}")),
    ("token_v2", re.compile(r"(?i)token_v2")),
    ("reddit_session", re.compile(r"(?i)reddit_session")),
    ("csrf_token", re.compile(r"(?i)csrf_?token")),
    ("loid", re.compile(r"(?i)(?<![a-z])loid(?![a-z])")),
    ("session_tracker", re.compile(r"(?i)session_tracker")),
    ("modhash", re.compile(r"(?i)modhash\W*[:=]\W*[a-z0-9]{10,}")),
    ("Cookie header", re.compile(r"(?i)(?<![a-z-])(set-)?cookie(?![a-z])\s*[:=]")),
    ("Authorization", re.compile(r"(?i)(?<![a-z])authorization(?![a-z])")),
    ("device-ID header", re.compile(r"(?i)x-reddit-(p-)?device-id|client-vendor-id|x-reddit-loid|x-reddit-session")),
    ("x-reddit header", re.compile(r"(?i)^x-reddit-")),
    ("email address", re.compile(
        r"[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9-]{1,63}(?:\.[A-Za-z0-9-]{1,63}){0,8}\.(?!(?:png|jpe?g|gif|webp|svg|mp4|heic)\b)[A-Za-z]{2,24}")),
    ("push token", re.compile(r"(?i)(apns|push)[_-]?token")),
]

KEY_ONLY_PATTERNS = [
    ("cookie key", re.compile(r"(?i)^(set-)?cookies?$")),
    ("secret-looking key", re.compile(
        r"(?i)^(access_?token|refresh_?token|id_?token|auth_?token|session_?id|password|secret|api_?key|device_?id|vendor_?id)$")),
]

# Configured names (usernames, display names, renamed subreddits) at least this long are matched as
# substrings in any case, so a name glued into a slug ("r<name>_lounge") is still caught. Shorter
# names are matched as whole words only, to keep false positives down.
NAME_SUBSTRING_MIN = 4

# A post/comment fullname glued to a CamelCase word ("CarouselVideoPostComponentt3_<id>"). Fixture
# IDs are zero-padded counters, so a real one shows up as not starting with "0".
GLUED_FULLNAME = re.compile(r"[A-Z][a-z]+t[1-9]_([0-9a-z]{5,16})(?![A-Za-z0-9])")

# GraphQL operations about one user: their name/username variable must be a placeholder.
_USER_OPERATION = re.compile(r"^(Get)?(User|Redditor|Profile|Account|Identity)|Trophies")
_USER_VARIABLES = ("name", "username", "userName", "redditorName")
_UUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
_PLACEHOLDER_USERNAME = re.compile(r"^(u/)?(user_\d+|houston_test_[a-z0-9_]*|\[deleted\]|\[removed\]|Placeholder name)$")

# Post/comment IDs in a Reddit permalink or redd.it short link; fixture IDs start with "0".
PERMALINK_IDS = re.compile(r"/comments/([0-9a-z]{2,16})(?=[/?#\s\"]|$)(?:/[^/?#\s\"]*/([0-9a-z]{2,16})(?=[/?#\s\"]|$))?")
SHORTLINK_ID = re.compile(r"(?<![A-Za-z0-9.])redd\.it/([0-9a-z]{4,16})(?![A-Za-z0-9])")

# Fullnames in old-reddit HTML (/api/comment replies): thing_t1_<id>, id-t2_<id>, report-/form-t1_<id>,
# data-fullname="t1_<id>" (possibly escaped). Fixture IDs start with "0".
HTML_FULLNAME = re.compile(r"(?:thing_|id-|report-|form-|fullname=(?:\\?\"|'|&quot;|&#39;)?)t[1-9]_([0-9a-z]{4,16})")

# Rich-text user mentions, serialised in a string ({"e":"u/","l":false,"t":"name"}, quotes possibly
# escaped) or parsed. Their `t` must be a placeholder username.
RT_USER_ELEMENT = re.compile(r'\{[^{}]*?\\?"e\\?":\s*\\?"u/\\?"[^{}]*\}')
RT_TEXT = re.compile(r'\\?"t\\?":\s*\\?"([^"\\]*)')

# Old-reddit HTML: data-subreddit="X" must name the same subreddit as data-subreddit-prefixed="r/X".
DATA_SUB = re.compile(r'data-subreddit=(?:\\?"|&quot;|\')([^"&\'\\]*)')
DATA_SUB_PREFIXED = re.compile(r'data-subreddit-prefixed=(?:\\?"|&quot;|\')r/([^"&\'\\]*)')

# A v.redd.it video URL (any subdomain, e.g. cf.v.redd.it's HLS playlists): the first path segment is
# the video ID, which the importer turns into houstonmediaNNNN.
VIDEO_URL_ID = re.compile(r"(?i)(?<![A-Za-z0-9-])(?:[a-z0-9-]+\.)*v\.redd\.it/([A-Za-z0-9_-]+)")
_PLACEHOLDER_MEDIA = re.compile(r"^houstonmedia\d+$")

B64_RE = re.compile(r"^[A-Za-z0-9+/_-]{12,}={0,2}$")


class Finding:
    def __init__(self, file, path, label, sample):
        self.file, self.path, self.label, self.sample = file, path, label, sample

    def __str__(self):
        return f"{self.file}: {self.path}: {self.label} ({self.sample})"


def _mask(s):
    s = s.replace("\n", " ")
    if len(s) <= 6:
        return s[:2] + "…"
    return s[:6] + "…"


def load_local_identities(config_path):
    """Return (label, compiled regex) pairs built from scrub.local.json."""
    if not config_path or not os.path.exists(config_path):
        return None
    with open(config_path, encoding="utf-8") as f:
        cfg = json.load(f)
    pats = []

    def add(label, value, word=True, name=False):
        if not isinstance(value, str) or len(value) < 3:
            return
        esc = re.escape(value)
        if name and len(value) >= NAME_SUBSTRING_MIN:
            word = False
        if word:
            esc = r"(?<![A-Za-z0-9_-])" + esc + r"(?![A-Za-z0-9_-])"
        pats.append((label, re.compile(esc, re.IGNORECASE)))

    for acct in cfg.get("accounts", []):
        add("real username", acct.get("username"), name=True)
        add("real display name", acct.get("display_name"), name=True)
        add("real email", acct.get("email"), word=False)
        uid = acct.get("user_id")
        if isinstance(uid, str):
            add("real account ID", uid)
            add("real account ID (bare)", uid.split("_", 1)[1] if uid.startswith("t2_") else uid)
        for extra in acct.get("extra_ids", []):
            add("real account-linked ID", extra)
        for url in acct.get("avatar_urls", []):
            add("real avatar URL", url, word=False)
    for s in cfg.get("extra_secrets", []):
        add("configured secret", s, word=False)
    for real in cfg.get("subreddit_renames", {}):
        add("renamed subreddit", real, name=True)
    return pats


def _decode_b64(s):
    if not B64_RE.match(s):
        return None
    t = s.replace("-", "+").replace("_", "/")
    t += "=" * (-len(t) % 4)
    try:
        raw = base64.b64decode(t, validate=True)
        txt = raw.decode("utf-8")
    except (binascii.Error, UnicodeDecodeError, ValueError):
        return None
    if not txt or any(ord(c) < 32 and c not in "\t\n\r" for c in txt):
        return None
    return txt


def _scan_string(s, file, path, findings, identities, is_key=False):
    for label, rx in PATTERNS:
        if label == "x-reddit header" and not is_key:
            continue
        m = rx.search(s)
        if m:
            findings.append(Finding(file, path, label, _mask(m.group(0))))
    if is_key:
        for label, rx in KEY_ONLY_PATTERNS:
            if rx.search(s):
                findings.append(Finding(file, path, label, s))
    if '"e' in s:
        for m in RT_USER_ELEMENT.finditer(s):
            t = RT_TEXT.search(m.group(0))
            if t and not _PLACEHOLDER_USERNAME.match(t.group(1)):
                findings.append(Finding(file, path, "real username in a rich-text mention", _mask(t.group(1))))
    if "data-subreddit" in s:
        subs = {m.group(1).lower() for m in DATA_SUB.finditer(s)}
        prefixed = {m.group(1).lower() for m in DATA_SUB_PREFIXED.finditer(s)}
        if subs and prefixed and subs != prefixed:
            findings.append(Finding(file, path, "data-subreddit differs from data-subreddit-prefixed",
                                    _mask(sorted(subs - prefixed)[0] if subs - prefixed else "")))
    for m in HTML_FULLNAME.finditer(s):
        if not m.group(1).startswith("0"):
            findings.append(Finding(file, path, "unscrubbed ID in HTML", _mask(m.group(0))))
    for m in PERMALINK_IDS.finditer(s):
        for g in (m.group(1), m.group(2)):
            if g and not g.startswith("0"):
                findings.append(Finding(file, path, "unscrubbed ID in a permalink", _mask(g)))
    for m in SHORTLINK_ID.finditer(s):
        if not m.group(1).startswith("0"):
            findings.append(Finding(file, path, "unscrubbed ID in a redd.it link", _mask(m.group(1))))
    for m in VIDEO_URL_ID.finditer(s):
        if not _PLACEHOLDER_MEDIA.match(m.group(1)):
            findings.append(Finding(file, path, "unscrubbed video ID in a v.redd.it URL", _mask(m.group(1))))
    for m in GLUED_FULLNAME.finditer(s):
        if not m.group(1).startswith("0"):
            findings.append(Finding(file, path, "unscrubbed ID glued to a word", _mask(m.group(0))))
    for label, rx in identities or []:
        m = rx.search(s)
        if m:
            findings.append(Finding(file, path, label, _mask(m.group(0))))
    decoded = _decode_b64(s)
    if decoded is not None:
        _scan_string(decoded, file, path + " (base64-decoded)", findings, identities)


# Fixture IDs are zero-padded base36 counters, so they start with "0". A real comment ID listed in a
# `more` stub or a morechildren request rarely does.
_FULLNAME_PREFIX = re.compile(r"^t[1-9]_")


# What a scrubbed username looks like: an identity placeholder, `user_N`, or a name Reddit itself uses.
_PLACEHOLDER_USER = re.compile(r"^(houston_[a-z_]+|user_\d+|\[deleted\]|\[removed\]|automoderator|reddit|redditor|placeholder name)$",
                               re.IGNORECASE)


# Subreddits whose post text may stay in fixtures: the placeholder names the importer gives a private
# test subreddit, plus (when scrub.local.json exists) its keep_text_subreddits and their renames.
DEFAULT_KEPT_SUBS = re.compile(r"(?i)^(houston_test_sub\d*|houstonprivatetest|testsubreddit)$")
_PLACEHOLDER_TEXT = re.compile(r"^(placeholder|<div class=\"md\"><p>placeholder|&lt;div|\{\"document\")", re.IGNORECASE)
# Text fields of the server-driven post cells: (typename, key).
_CELL_TEXT = {("TitleCell", "title"), ("PreviewTextCell", "text"), ("YoutubeCell", "title"),
              ("LegacyVideoCell", "title")}
_kept_subs = set()


def _cell_group_sub(cells):
    for c in cells:
        if isinstance(c, dict):
            ds = c.get("detailsString")
            if isinstance(ds, str) and ds.lower().startswith("r/"):
                return ds[2:]
            for v in c.values():
                if isinstance(v, dict) and isinstance(v.get("detailsString"), str) \
                        and v["detailsString"].lower().startswith("r/"):
                    return v["detailsString"][2:]
    return None


def _check_cell_group(group, file, path, findings):
    """A post cell group from another subreddit must not carry real title or preview text."""
    cells = group.get("cells")
    sub = _cell_group_sub(cells)
    if not sub or DEFAULT_KEPT_SUBS.match(sub) or sub.lower() in _kept_subs:
        return

    def walk(n, p):
        if isinstance(n, dict):
            if n is not group and isinstance(n.get("cells"), list):
                return  # a nested group (crosspost inner post) is checked on its own
            tn = n.get("__typename")
            for k, v in n.items():
                if (tn, k) in _CELL_TEXT and isinstance(v, str) and v and not _PLACEHOLDER_TEXT.match(v):
                    findings.append(Finding(file, f"{p}.{k}", f"kept text in a post from r/{sub}", _mask(v)))
                walk(v, f"{p}.{k}")
        elif isinstance(n, list):
            for i, v in enumerate(n):
                walk(v, f"{p}[{i}]")
    walk(group, path)


def _check_post_title(node, tn, file, path, findings):
    """A post's title (`title`, Android's `postTitle`) stays only for a subreddit that keeps text."""
    sub = node.get("subreddit")
    sub = sub.get("name") if isinstance(sub, dict) else sub
    is_post = tn.endswith("Post") or ("is_self" in node and "subreddit" in node)
    if not is_post or not isinstance(sub, str) or not sub or DEFAULT_KEPT_SUBS.match(sub) or sub.lower() in _kept_subs:
        return
    for k in ("title", "postTitle"):
        v = node.get(k)
        if isinstance(v, str) and v and not _PLACEHOLDER_TEXT.match(v) and v not in ("[deleted]", "[removed]"):
            findings.append(Finding(file, f"{path}.{k}", f"kept text in a post from r/{sub}", _mask(v)))


def _check_child_ids(ids, file, path, findings):
    for i, cid in enumerate(ids):
        if not isinstance(cid, str):
            continue
        bare = _FULLNAME_PREFIX.sub("", cid.strip())
        if bare and bare != "_" and not bare.startswith("0"):
            findings.append(Finding(file, f"{path}[{i}]", "unscrubbed comment ID", _mask(bare)))


def _walk(node, file, path, findings, identities):
    if isinstance(node, dict):
        if isinstance(node.get("operationName"), str) and _USER_OPERATION.search(node["operationName"]) \
                and isinstance(node.get("variables"), dict):
            for key in _USER_VARIABLES:
                v = node["variables"].get(key)
                if isinstance(v, str) and not _PLACEHOLDER_USERNAME.match(v):
                    findings.append(Finding(file, f"{path}.variables.{key}", "real username in a user operation", _mask(v)))
        tn = str(node.get("__typename", ""))
        # Flair richtext is an element list ('[{"e":"text",…},{"e":"emoji",…}]'); a body-style
        # {"document": …} there means the importer replaced it wholesale and dropped the emoji.
        if tn == "AuthorFlair" and isinstance(node.get("richtext"), str) and node["richtext"].lstrip().startswith('{"document"'):
            findings.append(Finding(file, f"{path}.richtext", "flair richtext replaced with a body document", "{…}"))
        if node.get("e") == "u/" and isinstance(node.get("t"), str) and not _PLACEHOLDER_USERNAME.match(node["t"]):
            findings.append(Finding(file, f"{path}.t", "real username in a rich-text mention", _mask(node["t"])))
        # Poll option IDs: fixture placeholders are zero-padded numbers.
        poll_keys = [k for k in ("optionId", "selectedOptionId", "user_selection", "resolved_option_id") if k in node]
        if "PollOption" in tn or (re.search(r"\.options\[\d+\]$", path) and ("vote_count" in node or "text" in node)):
            poll_keys.append("id")
        for k in poll_keys:
            v = node.get(k)
            if isinstance(v, (str, int)) and not isinstance(v, bool) and str(v).isdigit() and not str(v).startswith("0"):
                findings.append(Finding(file, f"{path}.{k}", "unscrubbed poll option ID", _mask(str(v))))
        # Inbox notification IDs: placeholders are 00000000-0000-4000-8000-<counter>.
        note_keys = [k for k in ("notificationId", "notificationIds") if k in node]
        if "Notification" in tn and "id" in node:
            note_keys.append("id")
        for k in note_keys:
            vals = node[k] if isinstance(node[k], list) else [node[k]]
            for v in vals:
                if isinstance(v, str) and _UUID.match(v) and not v.lower().startswith("00000000-0000-4000-8000-"):
                    findings.append(Finding(file, f"{path}.{k}", "unscrubbed notification ID", _mask(v)))
        if tn.startswith("SearchAuthor") and tn.endswith("Presentation"):
            for key in ("name", "displayName"):
                v = node.get(key)
                if isinstance(v, str) and not _PLACEHOLDER_USERNAME.match(v):
                    findings.append(Finding(file, f"{path}.{key}", "real username in a search result", _mask(v)))
        # A self post's domain is `self.<its subreddit>`; one naming anything else (a profile's
        # `self.u_<user>`, or a user's name) must be a placeholder.
        dom = node.get("domain")
        if isinstance(dom, str) and dom.startswith("self."):
            own = node.get("subreddit")
            own = own.get("name") if isinstance(own, dict) else own
            name = dom[len("self."):]
            bare = name[2:] if name.lower().startswith("u_") else name
            if isinstance(own, str) and own.lower() != name.lower() and not _PLACEHOLDER_USERNAME.match(bare):
                findings.append(Finding(file, f"{path}.domain", "self. domain names neither its subreddit nor a placeholder", _mask(dom)))
        _check_post_title(node, tn, file, path, findings)
        if isinstance(node.get("cells"), list):
            _check_cell_group(node, file, path, findings)
        data = node.get("data")
        # A legacy thing's own ID (`data.id`, bare or as a fullname) is a zero-padded placeholder.
        if isinstance(node.get("kind"), str) and re.fullmatch(r"t[1-6]", node["kind"]) and isinstance(data, dict) \
                and isinstance(data.get("id"), str):
            bare = _FULLNAME_PREFIX.sub("", data["id"].strip())
            if bare and not bare.startswith("0"):
                findings.append(Finding(file, f"{path}.data.id", f"unscrubbed {node['kind']} ID", _mask(bare)))
        # A legacy preview image's `id` names the image (it's the media ID in its URL).
        if re.search(r"\.images\[\d+\]$", path) and isinstance(node.get("source"), dict) \
                and isinstance(node.get("id"), str) and not _PLACEHOLDER_MEDIA.match(node["id"]):
            findings.append(Finding(file, f"{path}.id", "unscrubbed preview image ID", _mask(node["id"])))
        # GraphQL `previewMediaId` (the same ID as legacy preview.images[].id).
        pm = node.get("previewMediaId")
        if isinstance(pm, str) and pm and not _PLACEHOLDER_MEDIA.match(pm):
            findings.append(Finding(file, f"{path}.previewMediaId", "unscrubbed preview media ID", _mask(pm)))
        if node.get("kind") == "more" and isinstance(data, dict) and isinstance(data.get("children"), list):
            _check_child_ids(data["children"], file, f"{path}.data.children", findings)
        ds, dl = node.get("detailsString"), node.get("detailsLink")
        if isinstance(ds, str) and ds.lower().startswith("u/") and isinstance(dl, str) \
                and not _PLACEHOLDER_USER.match(dl):
            findings.append(Finding(file, f"{path}.detailsLink", "unscrubbed username in detailsLink", _mask(dl)))
        form = node.get("form")
        if isinstance(form, dict) and isinstance(form.get("children"), str):
            _check_child_ids(form["children"].split(","), file, f"{path}.form.children", findings)
        for k, v in node.items():
            kp = f"{path}.{k}"
            _scan_string(str(k), file, kp + " (key)", findings, identities, is_key=True)
            if str(k).lower() == "headers" and isinstance(v, dict):
                for hk in v:
                    if str(hk).lower() not in SAFE_HEADERS:
                        findings.append(Finding(file, f"{kp}.{hk}", "header not on allowlist", str(hk)))
            if str(k).lower() == "headers" and isinstance(v, list):
                for i, h in enumerate(v):
                    name = h.get("name") if isinstance(h, dict) else None
                    if name is None or str(name).lower() not in SAFE_HEADERS:
                        findings.append(Finding(file, f"{kp}[{i}]", "header not on allowlist", str(name)))
            _walk(v, file, kp, findings, identities)
    elif isinstance(node, list):
        for i, v in enumerate(node):
            _walk(v, file, f"{path}[{i}]", findings, identities)
    elif isinstance(node, str):
        _scan_string(node, file, path, findings, identities)


def check_paths(paths, local_config=None, strict=False, out=sys.stdout):
    """Scan files/directories. Returns the list of findings."""
    identities = load_local_identities(local_config)
    _kept_subs.clear()
    if local_config and os.path.exists(local_config):
        with open(local_config, encoding="utf-8") as f:
            cfg = json.load(f)
        keep = {k.lower() for k in cfg.get("keep_text_subreddits", [])}
        _kept_subs.update(keep)
        _kept_subs.update(v.lower() for k, v in cfg.get("subreddit_renames", {}).items() if k.lower() in keep)
    findings = []
    files = []
    for p in paths:
        if os.path.isdir(p):
            for root, dirs, names in os.walk(p):
                dirs[:] = sorted(d for d in dirs if d not in (".git", ".jj"))
                for n in sorted(names):
                    files.append(os.path.join(root, n))
        else:
            files.append(p)
    skipped = []
    for fp in files:
        base = os.path.basename(fp)
        if base.endswith(".local.json"):
            if strict:
                findings.append(Finding(fp, "$", "local-only file present", base))
            else:
                skipped.append(fp)
            continue
        if base in (".DS_Store",):
            continue
        try:
            with open(fp, encoding="utf-8") as f:
                text = f.read()
        except UnicodeDecodeError:
            findings.append(Finding(fp, "$", "binary file in fixtures", base))
            continue
        try:
            data = json.loads(text)
        except ValueError:
            for i, line in enumerate(text.splitlines(), 1):
                _scan_string(line, fp, f"line {i}", findings, identities)
            continue
        _walk(data, fp, "$", findings, identities)
    if out is not None:
        for s in skipped:
            print(f"note: skipped local-only file {s}", file=out)
        if identities is None:
            print("note: no scrub.local.json; real-identity checks skipped (pattern checks only)", file=out)
    return findings


def report(findings, out=sys.stdout):
    if not findings:
        print("check: clean", file=out)
        return 0
    print(f"check: {len(findings)} problem(s) found", file=out)
    for f in findings:
        print("  " + str(f), file=out)
    return 1
