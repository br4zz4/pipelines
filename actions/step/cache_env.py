#!/usr/bin/env python3
"""Print a module's cache_env as one line of JSON, for actions/hook (CACHE_ENV_JSON).

Reads modules.<module>.cache_env from the registry; absent prints nothing. A missing
or unreadable registry, or a cache_env that is not an object, warns and prints nothing.
Each entry is checked again by the hook; conform rejects invalid ones before any run.
"""
import argparse
import json
import sys


def read_registry(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError) as error:
        print(f"::warning::cache_env: cannot read {path} ({error}); using the default table", file=sys.stderr)
        return {}


def cache_env(registry, module):
    spec = (registry.get("modules") or {}).get(module) or {}
    value = spec.get("cache_env")
    if value is None:
        return ""
    if not isinstance(value, dict):
        print(f"::warning::cache_env: modules.{module}.cache_env is not an object; using the default table", file=sys.stderr)
        return ""
    return json.dumps(value, sort_keys=True, separators=(",", ":"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--registry", required=True)
    parser.add_argument("--module", required=True)
    args = parser.parse_args()
    print(cache_env(read_registry(args.registry), args.module))


if __name__ == "__main__":
    main()
