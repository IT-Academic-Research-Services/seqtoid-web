#!/usr/bin/env python3
"""Which rollout gates protect the environment the RC is vetted on? (rc-battery rollout leg)

Merges the values Argo renders the environment with -- the chart's values.yaml at the RC commit,
then cypherid-web-infra's values for that environment (e.g. staging.yaml); later files win, maps
merge deeply, like Helm -- and prints, for $GITHUB_OUTPUT:

  smoke_gate=on|off        smoke.gate.enabled: the PreSync smoke job; a failing gate fails the sync,
                           so a failing image never serves
  cutover_check=on|off     rolloutStrategy pingpong AND pingpong.postCutoverCheck.enabled: after the
                           cutover the live site is probed and a failure moves traffic straight back
  cutover_window_s=<n>     how long that post-cutover probe runs (count x interval)
  migrate=on|off           migrate.enabled: the PreSync migrate job (db:migrate:with_data [+ seed:migrate]);
                           a failing migration fails the sync, so the image never serves
  migrate_command=<cmd>    the command that job runs, for the record
  image_tag=<tag>  image_digest=<sha256:...>   the build the values deploy

Usage: env-gates.py CHART_VALUES ENV_VALUES [MORE_VALUES ...]
"""
import re
import sys

import yaml


def merge(base, over):
    if isinstance(base, dict) and isinstance(over, dict):
        out = dict(base)
        for k, v in over.items():
            out[k] = merge(base.get(k), v) if k in base else v
        return out
    return over


def seconds(value):
    m = re.fullmatch(r"\s*(\d+)\s*([smh]?)\s*", str(value))
    if not m:
        raise ValueError(f"cannot read duration {value!r}")
    return int(m.group(1)) * {"": 1, "s": 1, "m": 60, "h": 3600}[m.group(2)]


def gates(values):
    smoke = bool(((values.get("smoke") or {}).get("gate") or {}).get("enabled"))
    check = ((values.get("pingpong") or {}).get("postCutoverCheck")) or {}
    cutover = values.get("rolloutStrategy") == "pingpong" and bool(check.get("enabled"))
    window = seconds(check.get("interval", 0)) * int(check.get("count", 0)) if cutover else 0
    migrate = values.get("migrate") or {}
    command = migrate.get("command") or []
    image = values.get("image") or {}
    return {
        "smoke_gate": "on" if smoke else "off",
        "cutover_check": "on" if cutover else "off",
        "cutover_window_s": window,
        "migrate": "on" if migrate.get("enabled") else "off",
        "migrate_command": " ".join(str(c) for c in command) if isinstance(command, list) else str(command),
        "image_tag": image.get("tag") or "",
        "image_digest": image.get("digest") or "",
    }


def main(paths):
    values = {}
    for path in paths:
        with open(path) as f:
            values = merge(values, yaml.safe_load(f) or {})
    for key, value in gates(values).items():
        print(f"{key}={value}")


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    main(sys.argv[1:])
