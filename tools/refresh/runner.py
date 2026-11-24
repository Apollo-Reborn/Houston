"""Replaying a scenario: auth, pacing, rate-limit budgets, HTTP and the HAR it writes.

Secrets (the cookie and the minted bearer) are only ever placed in outgoing request headers.
They are never printed, logged, raised in an exception message, or written to the HAR: the HAR
keeps every other header, and the scrubber drops the rest anyway.
"""

import base64
import datetime
import gzip
import json
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib

import scenario as sc

DESKTOP_WEB_CLIENT_ID = "0R-WAMhuoo-MyQ"
TOKEN_URL = "https://accounts.reddit.com/api/access_token"
DEFAULT_USER_AGENT = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                      "(KHTML, like Gecko) Version/26.1 Safari/605.1.15")
# Per 10 minutes on the rate-limited alt, shared with the account's own use.
LANE_LIMITS = {"graphql": 750, "json": 100}
SECRET_HEADERS = {"cookie", "authorization", "set-cookie"}


class StopRun(Exception):
    """Stop the run now; the message is safe to print."""


# ---------------------------------------------------------------- pacing and budgets

class Pacer:
    def __init__(self, min_interval, clock=time.monotonic, sleep=time.sleep):
        self.min_interval = min_interval
        self.clock = clock
        self.sleep = sleep
        self.last = None

    def wait(self):
        if self.last is not None:
            delay = self.min_interval - (self.clock() - self.last)
            if delay > 0:
                self.sleep(delay)
        self.last = self.clock()


def header(headers, name):
    name = name.lower()
    for k, v in headers:
        if k.lower() == name:
            return v
    return None


def _num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


class Budget:
    """Tracks the last x-ratelimit-* seen per lane and refuses calls that would cross the margin."""

    def __init__(self, safety_margin):
        self.safety_margin = safety_margin
        self.remaining = {}
        self.reset = {}
        self.used = {}
        self.calls = {}

    def before(self, lane):
        rem = self.remaining.get(lane)
        if rem is not None and rem - 1 < self.safety_margin:
            raise StopRun(f"{lane} budget: {rem:g} left, safety margin {self.safety_margin}; "
                          f"resets in {self.reset.get(lane, '?')} s")

    def after(self, lane, status, headers):
        self.calls[lane] = self.calls.get(lane, 0) + 1
        rem = _num(header(headers, "x-ratelimit-remaining"))
        if rem is not None:
            self.remaining[lane] = rem
            self.reset[lane] = header(headers, "x-ratelimit-reset")
            self.used[lane] = header(headers, "x-ratelimit-used")
        if status == 429:
            raise StopRun(f"HTTP 429 on the {lane} lane (retry-after {header(headers, 'retry-after') or '?'}, "
                          f"reset {header(headers, 'x-ratelimit-reset') or '?'} s); stopped")

    def summary(self):
        parts = []
        for lane in sorted(set(self.calls) | set(self.remaining)):
            s = f"{lane}: {self.calls.get(lane, 0)} calls"
            if lane in self.remaining:
                s += (f", remaining {self.remaining[lane]:g} (used {self.used.get(lane)}, "
                      f"reset {self.reset.get(lane)} s)")
            else:
                s += ", no rate-limit headers"
            parts.append(s)
        return "; ".join(parts)


def check_plan_fits(counts, safety_margin):
    for lane, limit in LANE_LIMITS.items():
        need = counts.get(lane, 0) + (counts.get("fallback", 0) if lane == "json" else 0)
        if need > limit - safety_margin:
            raise StopRun(f"scenario plans up to {need} {lane} calls; the window allows {limit} "
                          f"minus a margin of {safety_margin}")


# ---------------------------------------------------------------- HTTP

class UrllibTransport:
    def send(self, method, url, headers, body):
        req = urllib.request.Request(url, data=body, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                status, hdrs, data = resp.status, list(resp.headers.items()), resp.read()
        except urllib.error.HTTPError as e:
            status, hdrs, data = e.code, list(e.headers.items()), e.read()
        except urllib.error.URLError as e:
            raise StopRun(f"network error for {urllib.parse.urlsplit(url).hostname}: {e.reason}") from None
        enc = (header(hdrs, "content-encoding") or "").lower()
        if enc == "gzip":
            data = gzip.decompress(data)
        elif enc == "deflate":
            data = zlib.decompress(data)
        hdrs = [(k, v) for k, v in hdrs if k.lower() != "content-encoding"]
        return status, hdrs, data


# ---------------------------------------------------------------- HAR

def _iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).isoformat().replace("+00:00", "Z")


class HarWriter:
    def __init__(self):
        self.entries = []

    def add(self, method, url, req_headers, req_body, status, resp_headers, resp_body, started, elapsed):
        u = urllib.parse.urlsplit(url)
        request = {
            "method": method, "url": url, "httpVersion": "HTTP/1.1",
            "headers": [{"name": k, "value": v} for k, v in req_headers if k.lower() not in SECRET_HEADERS],
            "queryString": [{"name": k, "value": v} for k, v in urllib.parse.parse_qsl(u.query, keep_blank_values=True)],
            "cookies": [], "headersSize": -1, "bodySize": len(req_body or b""),
        }
        if req_body is not None:
            request["postData"] = {"mimeType": header(req_headers, "content-type") or "",
                                   "text": req_body.decode("utf-8")}
        content = {"size": len(resp_body), "mimeType": header(resp_headers, "content-type") or ""}
        try:
            content["text"] = resp_body.decode("utf-8")
        except UnicodeDecodeError:
            content["text"] = base64.b64encode(resp_body).decode("ascii")
            content["encoding"] = "base64"
        self.entries.append({
            "startedDateTime": _iso(started), "time": round(elapsed * 1000),
            "request": request,
            "response": {
                "status": status, "statusText": "", "httpVersion": "HTTP/1.1",
                "headers": [{"name": k, "value": v} for k, v in resp_headers if k.lower() not in SECRET_HEADERS],
                "cookies": [], "content": content, "redirectURL": "", "headersSize": -1,
                "bodySize": len(resp_body),
            },
            "cache": {}, "timings": {"send": 0, "wait": round(elapsed * 1000), "receive": 0},
        })

    def to_json(self):
        return {"log": {"version": "1.2", "creator": {"name": "houston-refresh", "version": "1"},
                        "entries": self.entries}}

    def write(self, path):
        with open(path, "w", encoding="utf-8") as f:
            json.dump(self.to_json(), f)


# ---------------------------------------------------------------- the run

class Runner:
    def __init__(self, cookie, transport=None, pacer=None, budget=None, user_agent=DEFAULT_USER_AGENT,
                 out=print, wall_clock=time.time, monotonic=time.monotonic):
        self._cookie = cookie
        self._bearer = None
        self.transport = transport or UrllibTransport()
        self.pacer = pacer or Pacer(1.5)
        self.budget = budget or Budget(20)
        self.user_agent = user_agent
        self.out = out
        self.har = HarWriter()
        self.wall_clock = wall_clock
        self.monotonic = monotonic
        self.warnings = []

    def __repr__(self):
        return "<Runner>"

    # -- auth

    def mint(self):
        basic = base64.b64encode(f"{DESKTOP_WEB_CLIENT_ID}:".encode()).decode()
        headers = [("Authorization", f"Basic {basic}"), ("Cookie", self._cookie),
                   ("Content-Type", "application/json"), ("Accept", "application/json"),
                   ("User-Agent", self.user_agent)]
        self.pacer.wait()
        status, _, data = self.transport.send("POST", TOKEN_URL, dict(headers), b'{"scopes":["*"]}')
        token = None
        if status == 200:
            try:
                token = json.loads(data).get("access_token")
            except (ValueError, AttributeError):
                token = None
        if not token:
            raise StopRun(f"minting the desktop-web token failed (HTTP {status}); is the cookie still signed in?")
        self._bearer = token
        self.out("auth: minted a desktop-web token")

    # -- one call

    def _send(self, call, host):
        lane = "graphql" if call["kind"] == "graphql" else "json"
        self.budget.before(lane)
        query = urllib.parse.urlencode(call["query"], safe=",") if call["query"] else ""
        url = urllib.parse.urlunsplit(("https", host, call["path"], query, ""))
        headers = [("User-Agent", self.user_agent)]
        body = None
        if call["kind"] == "graphql":
            if not self._bearer:
                raise StopRun("no token: mint() wasn't called")
            headers += [("Authorization", f"Bearer {self._bearer}"), ("Content-Type", "application/json"),
                        ("Accept", "application/json")]
            body = json.dumps(call["body"], separators=(",", ":")).encode()
        else:
            headers += [("Cookie", self._cookie), ("Accept", "application/json"),
                        ("Referer", "https://www.reddit.com/")]
            if call.get("body") is not None:
                headers.append(("Content-Type", "application/x-www-form-urlencoded"))
                body = urllib.parse.urlencode(call["body"]).encode()
        self.pacer.wait()
        started, t0 = self.wall_clock(), self.monotonic()
        status, resp_headers, data = self.transport.send(call["method"], url, dict(headers), body)
        elapsed = self.monotonic() - t0
        self.har.add(call["method"], url, headers, body, status, resp_headers, data, started, elapsed)
        self.budget.after(lane, status, resp_headers)
        return status, resp_headers, data

    def call(self, call):
        status, headers, data = self._send(call, call["host"])
        ctype = (header(headers, "content-type") or "").lower()
        if (call["kind"] == "legacy" and status == 403 and "html" in ctype
                and call["host"] == "www.reddit.com"):
            self.out("  403 block page on www; retrying on oauth.reddit.com")
            self.har.entries.pop()  # the block page isn't a reply worth keeping
            status, headers, data = self._send(call, "oauth.reddit.com")
        if status != 200:
            raise StopRun(f"{call['name']}: HTTP {status} from {call['host']}")
        try:
            reply = json.loads(data)
        except ValueError:
            raise StopRun(f"{call['name']}: reply isn't JSON ({ctype or 'no content-type'})") from None
        if call["kind"] == "graphql" and isinstance(reply, dict):
            if reply.get("errors"):
                msgs = "; ".join(str(e.get("message", e))[:120] for e in reply["errors"][:3]
                                 if isinstance(e, dict))
                self.warnings.append(f"{call['name']}: GraphQL errors: {msgs}")
            if not reply.get("data"):
                raise StopRun(f"{call['name']}: GraphQL reply has no data")
        return reply

    # -- whole scenario

    def run(self, scen, ctx):
        """Run every step in order. Returns the number of calls made (excluding the token mint)."""
        made = 0
        for step in scen["steps"]:
            for st, sctx in sc.expand(step, ctx):
                try:
                    call = sc.build_call(st, sctx)
                except sc.Missing as m:
                    if m.name in st.get("skip_if_missing", []):
                        self.out(f"  skip {st.get('name')}: no {{{m.name}}} from an earlier reply")
                        continue
                    raise StopRun(f"{st.get('name')}: no value for {{{m.name}}}") from None
                self.out(f"  {call['name']}: {call['method']} {call['host']}"
                         + (f" {call['body']['operationName']}" if call["kind"] == "graphql" else " (legacy)"))
                reply = self.call(call)
                made += 1
                for var, spec in st.get("extract", {}).items():
                    ctx[var] = sc.extract(spec, reply)
        return made
