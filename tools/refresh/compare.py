"""Compare the JSON shape (keys and types, not values) of replayed GraphQL replies with the
hand-captured iOS fixture of the same scenario, or with another replay of it."""

import json
import os
import re

# Dict keys that are data, not schema (media IDs, fullnames, counters): folded into one key.
DATA_KEY = re.compile(r"^(houstonmedia\w*|t[1-9]_\w+|\d+|[0-9a-f]{8}-[0-9a-f-]{27})$")


def type_name(v):
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "bool"
    if isinstance(v, (int, float)):
        return "number"
    if isinstance(v, str):
        return "string"
    if isinstance(v, list):
        return "array"
    return "object"


def shape(obj):
    """Return ({path: set(types)}, {path: set(__typename values)}). Lists use '[]' and merge
    every element; data-like dict keys become '<key>'."""
    types, typenames = {}, {}

    def walk(o, path):
        types.setdefault(path, set()).add(type_name(o))
        if isinstance(o, dict):
            for k, v in o.items():
                key = "<key>" if DATA_KEY.match(k) else k
                p = f"{path}.{key}" if path else key
                if k == "__typename" and isinstance(v, str):
                    typenames.setdefault(p, set()).add(v)
                walk(v, p)
        elif isinstance(o, list):
            for v in o:
                walk(v, path + "[]")

    walk(obj, "")
    return types, typenames


def _under(path, roots):
    return any(path.startswith(r + ".") or path.startswith(r + "[]") for r in roots)


def diff_shapes(base, other, labels=("ios", "replay")):
    """Differences between two reply bodies, as lines. base = iOS capture (or the other replay),
    other = replay; labels name them in the output."""
    a, b = labels
    w = len("only in ") + max(len(a), len(b)) + 2

    def tag(t):
        return f"{t:<{w}}"
    bt, btn = shape(base)
    ot, otn = shape(other)
    lines = []
    only_base = sorted(set(bt) - set(ot))
    only_other = sorted(set(ot) - set(bt))
    roots_b, roots_o = [], []
    for p in only_base:
        if not _under(p, roots_b):
            roots_b.append(p)
            lines.append(f"  - {tag(f'only in {a}:')}{p}  ({'/'.join(sorted(bt[p]))})")
    for p in only_other:
        if not _under(p, roots_o):
            roots_o.append(p)
            lines.append(f"  + {tag(f'only in {b}:')}{p}  ({'/'.join(sorted(ot[p]))})")
    for p in sorted(set(bt) & set(ot)):
        if bt[p] != ot[p]:
            lines.append(f"  ~ {tag('type:')}{p}  {a}={'/'.join(sorted(bt[p]))} {b}={'/'.join(sorted(ot[p]))}")
    for p in sorted(set(btn) & set(otn)):
        if btn[p] != otn[p]:
            lines.append(f"  ~ {tag('__typename:')}{p}  {a}={','.join(sorted(btn[p]))} "
                         f"{b}={','.join(sorted(otn[p]))}")
    return lines


# ---------------------------------------------------------------- fixtures

REPLAY_NAME = "replay-desktop-web"
ID_VARIABLES = ("id", "postId", "commentId", "subredditId", "subredditName", "name")


def _meta_date(folder):
    try:
        with open(os.path.join(folder, "meta.json"), encoding="utf-8") as f:
            return json.load(f).get("date") or ""
    except (OSError, ValueError):
        return ""


def latest_folder(fixtures_root, scenario, prefix):
    """The newest folder of the scenario whose name starts with prefix: by meta.json date, then name."""
    d = os.path.join(fixtures_root, scenario)
    if not os.path.isdir(d):
        return None
    found = [os.path.join(d, n) for n in os.listdir(d)
             if n.startswith(prefix) and not n.startswith(".") and os.path.isdir(os.path.join(d, n))]
    if not found:
        return None
    return max(found, key=lambda p: (_meta_date(p), os.path.basename(p)))


def replay_folder(fixtures_root, scenario, name=REPLAY_NAME):
    d = os.path.join(fixtures_root, scenario, name)
    return d if os.path.isdir(d) else None


def folder_labels(baseline, replay):
    """Short names for the two sides: ios/replay against a capture, else the replay names without
    their replay- prefix (desktop-web, android-web)."""
    bn, rn = os.path.basename(os.path.normpath(baseline)), os.path.basename(os.path.normpath(replay))
    if bn.startswith("ios-"):
        return "ios", "replay"

    def short(n):
        return n[len("replay-"):] if n.startswith("replay-") else n
    a, b = short(bn), short(rn)
    return (a, b) if a != b else ("baseline", "replay")


def load_real_ids(folder):
    """fake fullname -> real fullname, from the folder's local debug map (None if there's no map).
    Each import numbers IDs on its own, so fake IDs only line up across folders through the maps."""
    path = folder.rstrip(os.sep) + ".map.local.json"
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as f:
        ids = json.load(f).get("ids", {})
    out = {}
    for real, fake in ids.items():
        prefix = real[:3] if re.match(r"^t[1-9]_", real) else ""
        out[prefix + fake] = real
        out[fake] = real
    return out


def graphql_calls(folder):
    """[(operationName, variables, body)] in capture order."""
    with open(os.path.join(folder, "meta.json"), encoding="utf-8") as f:
        meta = json.load(f)
    out = []
    for c in meta.get("calls", []):
        if c.get("kind") != "graphql":
            continue
        with open(os.path.join(folder, c["request"]), encoding="utf-8") as f:
            req = json.load(f)
        with open(os.path.join(folder, c["response"]), encoding="utf-8") as f:
            body = json.load(f).get("body")
        out.append((req.get("operationName"), req.get("variables") or {}, body))
    return out


def graphql_replies(folder):
    return [(op, body) for op, _, body in graphql_calls(folder)]


def id_key(variables, real_ids):
    """The call's identifying variables, translated to real IDs when a map is available."""
    key = []
    for name in ID_VARIABLES:
        v = variables.get(name)
        if isinstance(v, str) and v:
            if real_ids is not None:
                v = real_ids.get(v, v)
            key.append((name, v))
    return tuple(key) or None


def pair_calls(base, rep, base_ids, rep_ids, base_label="ios"):
    """Pair one operation's calls. When both sides have maps and ID variables, calls pair by real
    ID, and a replay call whose ID the capture doesn't have stays unpaired (comparing two different
    posts would mislead). Otherwise calls pair by position. Returns [(base_index or None,
    replay_index, how)] in replay order."""
    by_id = base_ids is not None and rep_ids is not None
    base_keys = [id_key(v, base_ids) if by_id else None for v, _ in base]
    rep_keys = [id_key(v, rep_ids) if by_id else None for v, _ in rep]
    pairs, used = [], set()
    for j, k in enumerate(rep_keys):
        if k is not None and any(bk is not None for bk in base_keys):
            i = next((i for i, bk in enumerate(base_keys) if bk == k and i not in used), None)
            if i is None:
                pairs.append((None, j, f"no {base_label} call with the same id"))
            else:
                used.add(i)
                pairs.append((i, j, "id"))
        else:
            pairs.append((None, j, None))
    out = []
    for i, j, how in pairs:
        if how is None:
            free = [n for n in range(len(base)) if n not in used]
            i = free[0] if free else min(j, len(base) - 1)
            used.add(i)
            how = "position"
        out.append((i, j, how))
    return out


def compare_folders(baseline, replay):
    """Pair calls per operation (by ID through the local maps, else by position); return report lines."""
    base_ids, rep_ids = load_real_ids(baseline), load_real_ids(replay)
    by_op_base, by_op_rep = {}, {}
    for op, vars_, body in graphql_calls(baseline):
        by_op_base.setdefault(op, []).append((vars_, body))
    for op, vars_, body in graphql_calls(replay):
        by_op_rep.setdefault(op, []).append((vars_, body))
    labels = folder_labels(baseline, replay)
    bl, rl = labels
    lines = [f"baseline: {os.path.relpath(baseline)}", f"replay:   {os.path.relpath(replay)}"]
    if base_ids is None or rep_ids is None:
        lines.append("pairing: by position (no .map.local.json for one side, so IDs can't be matched)")
    else:
        lines.append("pairing: by ID variables through the local maps, else by position")
    for op in sorted(set(by_op_base) | set(by_op_rep), key=str):
        b, r = by_op_base.get(op, []), by_op_rep.get(op, [])
        if not b:
            lines.append(f"{op}: only in {rl} ({len(r)} calls)")
            continue
        if not r:
            lines.append(f"{op}: only in {bl} ({len(b)} calls)")
            continue
        for i, j, how in pair_calls(b, r, base_ids, rep_ids, bl):
            label = f"{op} #{j + 1}" if len(r) > 1 else op
            if len(r) > 1 or len(b) > 1:
                rid = (r[j][0].get("id") or "") if isinstance(r[j][0].get("id"), str) else ""
                label += f" [{rl} {rid}" if rid else " ["
                if i is not None:
                    bid = b[i][0].get("id") if isinstance(b[i][0].get("id"), str) else ""
                    label += (" " if rid else "") + f"<-> {bl} #{i + 1}" + (f" {bid}" if bid else "")
                label += f", by {how}]" if i is not None else f", {how}]"
            if i is None:
                lines.append(f"{label}: not compared")
                continue
            diffs = diff_shapes(b[i][1], r[j][1], labels)
            lines.append(f"{label}: " + (f"{len(diffs)} differences" if diffs else "same shape"))
            lines.extend(diffs)
    return lines
