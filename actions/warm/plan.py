#!/usr/bin/env python3
"""plan — which modules need their caches warmed on main.

Reads the `detect` output and the registry and writes the `matrix` of the modules whose
code side changed, with what code.yml needs to run lint (module, dir, services, timeout).

Environment: CHANGES (detect output), REGISTRY (default .github/modules.json), GITHUB_OUTPUT.
"""

import json
import os
import sys

DEFAULT_TIMEOUT_MINUTES = 5


def build(changes, modules):
    include = []
    for name in sorted(changes):
        if not (changes[name] or {}).get("code") or name not in modules:
            continue
        spec = modules[name] or {}
        code = spec.get("code") or {}
        include.append(
            {
                "module": name,
                "code_dir": code.get("dir") or f"modules/{name}/code",
                "services": ",".join(spec.get("services") or code.get("services") or []),
                "timeout_minutes": code.get("timeout_minutes") or DEFAULT_TIMEOUT_MINUTES,
            }
        )
    return include


def main():
    registry = os.environ.get("REGISTRY", ".github/modules.json")
    with open(registry, encoding="utf-8") as handle:
        modules = json.load(handle).get("modules") or {}
    include = build(json.loads(os.environ.get("CHANGES") or "{}"), modules)
    lines = [f"matrix={json.dumps({'include': include}, separators=(',', ':'))}", f"any={'true' if include else 'false'}"]
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
