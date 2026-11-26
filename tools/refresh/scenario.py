"""Scenario definitions: loading, template filling, reply extraction and call planning.

A scenario is a JSON file in scenarios/ with a list of steps. Strings in a step may hold
placeholders, filled at run time:

    {name}          a target binding, a built-in ({uuid}, {now_iso}) or a value extracted
                    from an earlier step's reply
    {name|bare}     the same with a leading t1_..t9_ prefix removed
    {name|join}     a list joined with commas

A string that is exactly one placeholder is replaced by the value itself, so lists stay lists.
"""

import base64
import binascii
import copy
import datetime
import json
import os
import re
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
SCENARIO_DIR = os.path.join(HERE, "scenarios")
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
DEFAULT_SOURCE = "replay-desktop-web"
SOURCE_NAME = re.compile(r"replay-[a-z0-9]+(?:-[a-z0-9]+)*")
# A template's base values like "t3_<post id>" are placeholders for the scenario to fill.
TEMPLATE_PLACEHOLDER = re.compile(r"<[^<>]+>")

PLACEHOLDER = re.compile(r"\{([A-Za-z_][A-Za-z0-9_]*)(?:\|([a-z_]+))?\}")
FULLNAME_PREFIX = re.compile(r"^t[1-9]_")


class ScenarioError(Exception):
    pass


class Missing(Exception):
    """A placeholder whose value isn't available (not extracted, or extracted as nothing)."""

    def __init__(self, name):
        super().__init__(name)
        self.name = name


# ---------------------------------------------------------------- loading

def list_scenarios(scenario_dir=SCENARIO_DIR):
    """Every runnable scenario name: plain names, and family names expanded per item."""
    names = []
    for fn in sorted(os.listdir(scenario_dir)):
        if not fn.endswith(".json"):
            continue
        d = _read(os.path.join(scenario_dir, fn))
        if "items" in d:
            names.extend(d["name"].replace("{item}", item) for item in d["items"])
        else:
            names.append(d["name"])
    return names


def load_scenario(name, scenario_dir=SCENARIO_DIR, root=ROOT):
    """Return the resolved scenario dict for `name`, with `targets` holding its bindings, `source`
    set, and template steps resolved (see resolve_template; `root` is where template paths start).

    Several families may share a name pattern (e.g. `edge-{item}`); the one that has the item wins."""
    return _finish(_find_scenario(name, scenario_dir), root)


def _finish(scen, root):
    source = scen.setdefault("source", DEFAULT_SOURCE)
    if not isinstance(source, str) or not SOURCE_NAME.fullmatch(source):
        raise ScenarioError(f"{scen['name']}: source '{source}' must look like replay-<client>-<token>")
    scen["steps"] = [resolve_template(step, root) if step.get("template") else step for step in scen["steps"]]
    return scen


def _find_scenario(name, scenario_dir):
    missing = None
    for fn in sorted(os.listdir(scenario_dir)):
        if not fn.endswith(".json"):
            continue
        d = _read(os.path.join(scenario_dir, fn))
        if "items" in d:
            pattern = re.escape(d["name"]).replace(re.escape("{item}"), "(.+)")
            m = re.fullmatch(pattern, name)
            if not m:
                continue
            item = m.group(1)
            if item not in d["items"]:
                missing = missing or f"{name}: no item '{item}' (have: {', '.join(d['items'])})"
                continue
            out = copy.deepcopy(d)
            out["name"] = name
            out["targets"] = dict(d.get("targets", {}), **d["items"][item])
            del out["items"]
            return out
        if d["name"] == name:
            out = copy.deepcopy(d)
            out.setdefault("targets", {})
            return out
    if missing:
        raise ScenarioError(missing)
    raise ScenarioError(f"unknown scenario '{name}' (have: {', '.join(list_scenarios(scenario_dir))})")


def _read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def resolve_template(step, root=ROOT):
    """Fill a GraphQL step's operation from a catalog request template.

    `template` is a path under catalog/ (from the repository root). The template supplies
    operationName and sha256Hash; the step's `variables` are merged over the template's, the step
    winning, and a step value of null removes the variable (to send it unset). The template's
    `provenance` isn't sent. Every template value still holding a `<...>` placeholder must be
    replaced by the step."""
    path = step["template"]
    label = step.get("name") or path
    if step.get("kind") != "graphql":
        raise ScenarioError(f"{label}: only graphql steps can use a template")
    if "operationName" in step or "sha256Hash" in step:
        raise ScenarioError(f"{label}: a template step takes operationName and sha256Hash from the template")
    norm = os.path.normpath(path)
    if os.path.isabs(path) or norm.split(os.sep)[0] != "catalog" or ".." in norm.split(os.sep):
        raise ScenarioError(f"{label}: template '{path}' must be a path under catalog/")
    try:
        tpl = _read(os.path.join(root, norm))
        op = tpl["operationName"]
        pq = tpl["extensions"]["persistedQuery"]
        sha = pq["sha256Hash"]
    except OSError as e:
        raise ScenarioError(f"{label}: can't read template '{path}': {e.strerror}") from None
    except (ValueError, KeyError, TypeError):
        raise ScenarioError(f"{label}: template '{path}' needs operationName and "
                            "extensions.persistedQuery.sha256Hash") from None
    if pq.get("version", 1) != 1:
        raise ScenarioError(f"{label}: template '{path}' has persistedQuery version {pq.get('version')}")
    variables = dict(tpl.get("variables") or {})
    for k, v in (step.get("variables") or {}).items():
        if v is None:
            variables.pop(k, None)
        else:
            variables[k] = v
    left = sorted(k for k, v in variables.items() if _has_template_placeholder(v))
    if left:
        raise ScenarioError(f"{label}: set {', '.join(left)} in the step (the template's value is a placeholder)")
    out = {k: v for k, v in step.items()}
    out.update(operationName=op, sha256Hash=sha, variables=variables)
    return out


def _has_template_placeholder(v):
    if isinstance(v, str):
        return bool(TEMPLATE_PLACEHOLDER.search(v))
    if isinstance(v, dict):
        return any(_has_template_placeholder(x) for x in v.values())
    if isinstance(v, list):
        return any(_has_template_placeholder(x) for x in v)
    return False


# ---------------------------------------------------------------- targets

def resolve_targets(bindings, targets):
    """Look up each binding's dotted path (or list of paths) in targets.local.json's data."""
    out = {}
    for name, spec in bindings.items():
        if isinstance(spec, list):
            out[name] = [_lookup_target(name, p, targets) for p in spec]
        else:
            out[name] = _lookup_target(name, spec, targets)
    return out


def _lookup_target(name, path, targets):
    cur = targets
    for part in path.split("."):
        if not isinstance(cur, dict) or part not in cur:
            raise ScenarioError(f"targets.local.json has no '{path}' (for {{{name}}})")
        cur = cur[part]
    if cur in (None, "") or (isinstance(cur, str) and FULLNAME_PREFIX.fullmatch(cur)):
        raise ScenarioError(f"targets.local.json: '{path}' is empty (for {{{name}}})")
    return cur


def builtins(now=None):
    now = now or datetime.datetime.now(datetime.timezone.utc)
    return {
        "uuid": str(uuid.uuid4()).upper(),
        "now_iso": now.strftime("%Y-%m-%dT%H:%M:%S.%f") + "+0000",
    }


# ---------------------------------------------------------------- templates

def _apply_filter(value, flt, name):
    if flt is None:
        return value
    if flt == "bare":
        if not isinstance(value, str):
            raise ScenarioError(f"{{{name}|bare}} needs a string")
        return FULLNAME_PREFIX.sub("", value)
    if flt == "join":
        if isinstance(value, list):
            return ",".join(str(v) for v in value)
        return str(value)
    raise ScenarioError(f"unknown filter '|{flt}' on {{{name}}}")


def _value(ctx, name, flt):
    if name not in ctx:
        raise Missing(name)
    v = ctx[name]
    if v is None or v == [] or v == "":
        raise Missing(name)
    return _apply_filter(v, flt, name)


def fill(template, ctx):
    """Fill placeholders in a JSON-like template. Raises Missing for an unavailable value."""
    if isinstance(template, dict):
        return {k: fill(v, ctx) for k, v in template.items()}
    if isinstance(template, list):
        return [fill(v, ctx) for v in template]
    if isinstance(template, str):
        m = PLACEHOLDER.fullmatch(template)
        if m:
            return _value(ctx, m.group(1), m.group(2))

        def sub(mm):
            v = _value(ctx, mm.group(1), mm.group(2))
            if isinstance(v, (dict, list)):
                raise ScenarioError(f"{{{mm.group(1)}}} is a {type(v).__name__}; use |join inside text")
            return str(v)
        return PLACEHOLDER.sub(sub, template)
    return template


def placeholders(template):
    """Every placeholder name used in a template."""
    found = set()
    if isinstance(template, dict):
        for v in template.values():
            found |= placeholders(v)
    elif isinstance(template, list):
        for v in template:
            found |= placeholders(v)
    elif isinstance(template, str):
        found |= {m.group(1) for m in PLACEHOLDER.finditer(template)}
    return found


# ---------------------------------------------------------------- extraction

def get_path(obj, path):
    """Values at a dotted path. Numeric parts index lists; '*' fans out over a list or dict.
    Returns a list of matches (empty if the path isn't there)."""
    cur = [obj]
    for part in path.split(".") if path else []:
        nxt = []
        for o in cur:
            if part == "*":
                if isinstance(o, list):
                    nxt.extend(o)
                elif isinstance(o, dict):
                    nxt.extend(o.values())
            elif isinstance(o, list):
                if re.fullmatch(r"-?\d+", part):
                    i = int(part)
                    if -len(o) <= i < len(o):
                        nxt.append(o[i])
            elif isinstance(o, dict) and part in o:
                nxt.append(o[part])
        cur = nxt
    return cur


def _b64decode(s):
    if not isinstance(s, str):
        return None
    try:
        return base64.b64decode(s + "=" * (-len(s) % 4), validate=True).decode("utf-8")
    except (binascii.Error, UnicodeDecodeError, ValueError):
        return None


def extract(spec, reply):
    """Apply one extract spec to a parsed reply.

    spec keys: path (required), map ("b64decode"), filter_prefix, filter_regex (keep only values
    it fully matches), ignore (values that count as missing), limit. A path with '*' yields a list; otherwise the single value (or None).
    """
    vals = get_path(reply, spec["path"])
    if spec.get("map") == "b64decode":
        vals = [_b64decode(v) for v in vals]
    elif spec.get("map"):
        raise ScenarioError(f"unknown map '{spec['map']}'")
    ignore = spec.get("ignore", [])
    vals = [v for v in vals if v is not None and v not in ignore]
    if spec.get("filter_prefix"):
        vals = [v for v in vals if isinstance(v, str) and v.startswith(spec["filter_prefix"])]
    if spec.get("filter_regex"):
        rx = re.compile(spec["filter_regex"])
        vals = [v for v in vals if isinstance(v, str) and rx.fullmatch(v)]
    if "*" in spec["path"].split("."):
        # keep order, drop repeats
        seen, out = set(), []
        for v in vals:
            key = json.dumps(v, sort_keys=True)
            if key not in seen:
                seen.add(key)
                out.append(v)
        if spec.get("limit"):
            out = out[: spec["limit"]]
        return out
    return vals[0] if vals else None


# ---------------------------------------------------------------- planning

def expand(step, ctx):
    """One step -> list of (step, ctx) pairs: several for a for_each step."""
    fe = step.get("for_each")
    if not fe:
        return [(step, ctx)]
    (var, source), = fe.items()
    values = ctx.get(source)
    if not isinstance(values, list):
        raise ScenarioError(f"for_each source '{source}' is not a list")
    return [(step, dict(ctx, **{var: v})) for v in values]


def build_call(step, ctx):
    """Return the concrete call for a step: {kind, method, host, path, query, body, ...}.
    Raises Missing if a placeholder isn't available."""
    if step["kind"] == "graphql":
        body = {
            "operationName": step["operationName"],
            "variables": fill(step["variables"], ctx),
            "extensions": {"persistedQuery": {"version": 1, "sha256Hash": step["sha256Hash"]}},
        }
        return {"kind": "graphql", "method": "POST", "host": step.get("host", "gql-fed.reddit.com"),
                "path": step.get("path", "/"), "query": {}, "body": body, "name": step.get("name")}
    if step["kind"] == "legacy":
        return {"kind": "legacy", "method": step.get("method", "GET"), "host": step.get("host", "www.reddit.com"),
                "path": fill(step["path"], ctx), "query": fill(step.get("query", {}), ctx),
                "body": fill(step["form"], ctx) if "form" in step else None, "name": step.get("name")}
    raise ScenarioError(f"unknown step kind '{step['kind']}'")


def lane_for_host(host):
    return "graphql" if "gql" in host else "json"


def describe_step(step):
    """One line for --dry-run, with placeholders left as they are (no real IDs)."""
    if step["kind"] == "graphql":
        vars_with_ph = sorted(_paths_with_placeholders(step["variables"]))
        detail = ", ".join(vars_with_ph) if vars_with_ph else "(no placeholders)"
        tpl = f"  (template {step['template']})" if step.get("template") else ""
        return f"POST {step.get('host', 'gql-fed.reddit.com')}/  {step['operationName']}  [{detail}]{tpl}"
    q = step.get("query", {})
    qs = "&".join(f"{k}={v}" for k, v in sorted(q.items()))
    return f"{step.get('method', 'GET')} {step.get('host', 'www.reddit.com')}{step['path']}" + (f"?{qs}" if qs else "")


def _paths_with_placeholders(o, prefix=""):
    out = []
    if isinstance(o, dict):
        for k, v in o.items():
            out += _paths_with_placeholders(v, f"{prefix}.{k}" if prefix else k)
    elif isinstance(o, list):
        for v in o:
            out += _paths_with_placeholders(v, prefix + "[]")
    elif isinstance(o, str) and PLACEHOLDER.search(o):
        out.append(f"{prefix}={o}")
    return out


def plan_counts(scenario):
    """Upper bound on calls per lane, without targets: for_each counts the bound list's length.
    A legacy call may be retried once on oauth.reddit.com, counted separately as 'fallback'."""
    counts = {"graphql": 0, "json": 0, "fallback": 0}
    for step in scenario["steps"]:
        n = 1
        fe = step.get("for_each")
        if fe:
            (_, source), = fe.items()
            bound = scenario.get("targets", {}).get(source)
            if not isinstance(bound, list):
                raise ScenarioError(f"for_each source '{source}' must be a list of target paths")
            n = len(bound)
        lane = "graphql" if step["kind"] == "graphql" else lane_for_host(step.get("host", "www.reddit.com"))
        counts[lane] += n
        if step["kind"] == "legacy":
            counts["fallback"] += n
    return counts
