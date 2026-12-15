#!/usr/bin/env python3
"""cache_paths — the tool cache variables a check hook exports, each a folder inside CI_CACHE_DIR.

  cache_paths.py TABLE CACHE_DIR

TABLE holds one `VARIABLE<TAB>subfolder` per line. CACHE_ENV_JSON, when set, is the
module's `cache_env` (a JSON object VARIABLE -> subfolder, or null to turn the variable
off) and adds to or replaces the table. Prints `VARIABLE<TAB><absolute path>` for every
variable not yet defined in the environment (an empty value counts as defined), table
order first and then the added ones sorted. An invalid entry is skipped with a warning
on stderr.
"""

import json
import os
import re
import sys

NAME = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def valid_subfolder(value):
    if not isinstance(value, str) or not value or value.startswith("/"):
        return False
    if any(ord(char) < 32 for char in value):
        return False
    return ".." not in value.split("/")


def warn(message):
    print(f"::warning::cache_env: {message}", file=sys.stderr)


def read_table(path):
    entries = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.rstrip("\n")
            if not line.strip():
                continue
            name, _, subfolder = line.partition("\t")
            if NAME.match(name) and valid_subfolder(subfolder):
                entries[name] = subfolder
            else:
                warn(f"ignoring invalid table line {line!r}")
    return entries


def read_overrides(raw):
    if not raw.strip():
        return {}
    try:
        overrides = json.loads(raw)
    except ValueError as error:
        warn(f"ignoring CACHE_ENV_JSON, not JSON ({error})")
        return {}
    if not isinstance(overrides, dict):
        warn("ignoring CACHE_ENV_JSON, not an object")
        return {}
    accepted = {}
    for name, subfolder in overrides.items():
        if not NAME.match(name):
            warn(f"ignoring invalid variable name {name!r}")
        elif subfolder is not None and not valid_subfolder(subfolder):
            warn(f"ignoring {name}: subfolder must be a relative path without '..'")
        else:
            accepted[name] = subfolder
    return accepted


def resolve(table, overrides, cache_dir, environ):
    root = os.path.abspath(cache_dir)
    merged = dict(table)
    for name in sorted(overrides):
        merged[name] = overrides[name]
    return [
        (name, os.path.normpath(os.path.join(root, subfolder)))
        for name, subfolder in merged.items()
        if subfolder is not None and name not in environ
    ]


def main(argv):
    if len(argv) != 3 or not argv[2]:
        print("usage: cache_paths.py TABLE CACHE_DIR", file=sys.stderr)
        return 2
    environ = os.environ
    pairs = resolve(read_table(argv[1]), read_overrides(environ.get("CACHE_ENV_JSON", "")), argv[2], environ)
    for name, path in pairs:
        print(f"{name}\t{path}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
