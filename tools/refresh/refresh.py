#!/usr/bin/env python3
"""Refresh Houston fixtures by replaying Reddit requests directly.

    refresh.py list
    refresh.py run SCENARIO [--dry-run] [--min-interval 1.5] [--safety-margin 20]
    refresh.py compare SCENARIO [--replay DIR] [--baseline DIR | --against DIR]

`run` replays the scenario's steps with the alt account from refresh.local.json, writes the calls
to a temporary HAR, imports it with tools/scrub/scrub.py as the scenario's source (default
`replay-desktop-web`), runs `check`, swaps the result into fixtures/<scenario>/<source>/
(replacing the previous replay), and deletes the HAR. Standard library only. See README.md.
"""

import argparse
import datetime
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import compare  # noqa: E402
import runner  # noqa: E402
import scenario as sc  # noqa: E402

ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
FIXTURES = os.path.join(ROOT, "fixtures")
TARGETS = os.path.join(FIXTURES, "targets.local.json")
LOCAL_CONFIG = os.path.join(HERE, "refresh.local.json")
SCRUB = os.path.join(ROOT, "tools", "scrub", "scrub.py")
SOURCE = sc.DEFAULT_SOURCE


def load_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def cmd_list(_args):
    for name in sc.list_scenarios():
        print(name)
    return 0


def dry_run(scen, args, out=print):
    counts = sc.plan_counts(scen)
    out(f"scenario {scen['name']} (dry run; nothing is sent)")
    out(f"  writes fixtures/{scen['name']}/{scen.get('source', SOURCE)}/")
    for name, spec in sorted(scen.get("targets", {}).items()):
        out(f"  target {{{name}}} <- {', '.join(spec) if isinstance(spec, list) else spec}")
    out("  auth: POST accounts.reddit.com/api/access_token (desktop-web token, 1 call)")
    n = 0
    for step in scen["steps"]:
        times = ""
        if step.get("for_each"):
            (var, source), = step["for_each"].items()
            times = f"  x{len(scen['targets'][source])} ({{{var}}} over {{{source}}})"
        n += 1
        out(f"  {n:2}. {step.get('name')}: {sc.describe_step(step)}{times}")
        if step.get("extract"):
            out(f"      extract {', '.join('{' + k + '}' + ' <- ' + v['path'] for k, v in step['extract'].items())}")
        if step.get("skip_if_missing"):
            out(f"      skipped if no {', '.join('{' + k + '}' for k in step['skip_if_missing'])}")
    out(f"calls: up to {counts['graphql']} GraphQL, {counts['json']} cookie .json "
        f"(+ up to {counts['fallback']} oauth.reddit.com retries on a www 403), + 1 token mint")
    out(f"pacing: >= {args.min_interval} s apart, so >= {(counts['graphql'] + counts['json']) * args.min_interval:.0f} s")
    if os.path.exists(TARGETS):
        try:
            sc.resolve_targets(scen.get("targets", {}), load_json(TARGETS))
            out("targets.local.json: every binding resolves")
        except sc.ScenarioError as e:
            out(f"targets.local.json: {e}")
    else:
        out("targets.local.json: missing (needed for a real run)")
    try:
        runner.check_plan_fits(counts, args.safety_margin)
    except runner.StopRun as e:
        out(f"warning: {e}")
    return 0


def install_replay(new_folder, new_map, scen_dir, name=SOURCE):
    """Move a checked import into <scen_dir>/<name>/ (and <name>.map.local.json), replacing the old
    one. The old folder is only removed once the new one is in place."""
    final = os.path.join(scen_dir, name)
    final_map = final + ".map.local.json"
    old = None
    if os.path.exists(final):
        old = tempfile.mkdtemp(prefix=f".{name}.tmp-old-", dir=scen_dir)
        os.rename(final, os.path.join(old, name))
    try:
        os.rename(new_folder, final)
    except OSError:
        if old:
            os.rename(os.path.join(old, name), final)
            shutil.rmtree(old, ignore_errors=True)
        raise
    if old:
        shutil.rmtree(old, ignore_errors=True)
    if new_map and os.path.exists(new_map):
        os.replace(new_map, final_map)
    elif os.path.exists(final_map):
        os.remove(final_map)
    return final


def import_and_install(har_path, scenario, date, account_type, fixtures_root, run=subprocess.run, log=print,
                       source=SOURCE):
    """Import the HAR as `source` into a temporary sibling of the replay folder, check it, then swap
    it in as <scenario>/<source>/. A failed import or check leaves the previous replay as it was.
    Returns an exit status."""
    scen_dir = os.path.join(fixtures_root, scenario)
    os.makedirs(scen_dir, exist_ok=True)
    # The scrubber writes <out>/<scenario>/<source>-<date>/; the prefix matches the .gitignore rule
    # for half-written imports, so a crash leaves nothing git would pick up.
    staging = tempfile.mkdtemp(prefix=f".{source}.tmp-new-", dir=scen_dir)
    try:
        log("import:")
        res = run([sys.executable, SCRUB, "import", har_path, "--scenario", scenario, "--source", source,
                   "--date", date, "--account-type", account_type, "--out", staging], cwd=ROOT)
        if res.returncode != 0:
            log(f"error: scrub.py import exited {res.returncode}; previous replay left as it was")
            return res.returncode
        dated = os.path.join(staging, scenario, f"{source}-{date}")
        log("check:")
        res = run([sys.executable, SCRUB, "check", dated], cwd=ROOT)
        if res.returncode != 0:
            log(f"error: scrub.py check exited {res.returncode}; previous replay left as it was")
            return res.returncode
        install_replay(dated, dated + ".map.local.json", scen_dir, name=source)
        return 0
    finally:
        shutil.rmtree(staging, ignore_errors=True)


def cmd_run(args):
    scen = sc.load_scenario(args.scenario)
    if args.dry_run:
        return dry_run(scen, args)

    if not os.path.exists(LOCAL_CONFIG):
        print(f"error: {os.path.relpath(LOCAL_CONFIG)} is missing; copy refresh.local.example.json and fill it in",
              file=sys.stderr)
        return 2
    if not os.path.exists(TARGETS):
        print(f"error: {os.path.relpath(TARGETS)} is missing (see fixtures/SCENARIOS.md)", file=sys.stderr)
        return 2
    cfg = load_json(LOCAL_CONFIG)
    cookie = cfg.get("cookie", "")
    account_type = cfg.get("account_type")
    if not cookie or "PASTE" in cookie or not account_type:
        print("error: refresh.local.json needs 'cookie' and 'account_type'", file=sys.stderr)
        return 2

    ctx = sc.builtins()
    ctx.update(sc.resolve_targets(scen.get("targets", {}), load_json(TARGETS)))
    counts = sc.plan_counts(scen)
    date = args.date or datetime.date.today().isoformat()
    scen_dir = os.path.join(FIXTURES, args.scenario)

    r = runner.Runner(cookie, pacer=runner.Pacer(args.min_interval), budget=runner.Budget(args.safety_margin),
                      user_agent=cfg.get("user_agent") or runner.DEFAULT_USER_AGENT)
    del cookie, cfg
    tmp = tempfile.mkdtemp(prefix="houston-refresh-")
    har_path = os.path.join(tmp, "replay.har")
    status = 0
    try:
        runner.check_plan_fits(counts, args.safety_margin)
        print(f"run {args.scenario}: up to {counts['graphql']} GraphQL + {counts['json']} .json calls")
        try:
            r.mint()
            made = r.run(scen, ctx)
        except runner.StopRun as e:
            print(f"stopped: {e}")
            print(f"budgets: {r.budget.summary()}")
            print("nothing imported (a partial run would make a misleading fixture)")
            return 1
        print(f"made {made} calls; budgets: {r.budget.summary()}")
        for w in r.warnings:
            print(f"warning: {w}")
        r.har.write(har_path)
        status = import_and_install(har_path, args.scenario, date, account_type, FIXTURES, source=scen["source"])
        if status == 0:
            print(f"wrote {os.path.relpath(os.path.join(scen_dir, scen['source']), ROOT)}; "
                  f"see what changed with `git diff`, compare with: tools/refresh/refresh.py compare {args.scenario}")
        return status
    except runner.StopRun as e:
        print(f"stopped: {e}")
        return 1
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def fixture_folder(fixtures_root, scenario, arg):
    """A --replay/--baseline/--against value: a folder name inside fixtures/<scenario>/ (e.g.
    replay-desktop-web), or a path. None if neither exists."""
    named = os.path.join(fixtures_root, scenario, arg)
    if os.sep not in arg and os.path.isdir(named):
        return named
    return arg if os.path.isdir(arg) else None


def scenario_source(name):
    """The scenario's replay source, or the default for a fixture folder with no scenario file."""
    try:
        return sc.load_scenario(name)["source"]
    except sc.ScenarioError:
        return SOURCE


def cmd_compare(args, fixtures_root=None, out=print):
    fixtures_root = fixtures_root or FIXTURES
    if args.baseline and args.against:
        print("error: pass --baseline or --against, not both", file=sys.stderr)
        return 2
    base_arg = args.against or args.baseline
    rep_arg = args.replay or scenario_source(args.scenario)
    for arg in (base_arg, rep_arg):
        if arg and not fixture_folder(fixtures_root, args.scenario, arg):
            print(f"error: no fixture folder '{arg}' for {args.scenario}", file=sys.stderr)
            return 2
    baseline = (fixture_folder(fixtures_root, args.scenario, base_arg) if base_arg
                else compare.latest_folder(fixtures_root, args.scenario, "ios-"))
    replay = fixture_folder(fixtures_root, args.scenario, rep_arg)
    if not baseline:
        print(f"error: no ios-* capture for {args.scenario} (compare two replays with --against)", file=sys.stderr)
        return 2
    if not replay:
        print(f"error: no {rep_arg}/ fixture for {args.scenario}; run it first", file=sys.stderr)
        return 2
    for line in compare.compare_folders(baseline, replay):
        out(line)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="Refresh Houston fixtures by replaying Reddit requests")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list", help="list scenarios")
    run = sub.add_parser("run", help="replay a scenario and import it as a fixture")
    run.add_argument("scenario")
    run.add_argument("--dry-run", action="store_true", help="print the planned calls; send nothing")
    run.add_argument("--min-interval", type=float, default=1.5, help="seconds between calls (default 1.5)")
    run.add_argument("--safety-margin", type=int, default=20,
                     help="stop before x-ratelimit-remaining drops below this (default 20)")
    run.add_argument("--date", help="fixture date (default today)")
    run.add_argument("--force", action="store_true", help=argparse.SUPPRESS)  # no-op: runs always replace
    cmp_ = sub.add_parser("compare", help="diff replayed GraphQL reply shapes against the iOS capture")
    cmp_.add_argument("scenario")
    cmp_.add_argument("--replay", help="replay folder, by name inside fixtures/<scenario>/ or as a path "
                                       "(default: the scenario's source, usually replay-desktop-web)")
    cmp_.add_argument("--baseline", help="baseline folder, by name or path (default: newest ios-*)")
    cmp_.add_argument("--against", help="another replay to compare with, e.g. replay-desktop-web "
                                        "(the same as --baseline)")
    args = ap.parse_args(argv)
    try:
        return {"list": cmd_list, "run": cmd_run, "compare": cmd_compare}[args.cmd](args)
    except sc.ScenarioError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
