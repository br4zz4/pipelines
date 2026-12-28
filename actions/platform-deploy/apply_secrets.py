#!/usr/bin/env python3
"""apply_secrets — turn modules/<module>/platform/secrets.yaml into Secrets in a namespace.

Usage: apply_secrets.py <secrets.yaml> <environment> <namespace> <default-vault>

The values come from `ward get <vault>:<path>` and reach the cluster through the stdin of
`kubectl apply`, never through argv or the log. In a path, `{env}` becomes the
environment; the vault is `<ns>`, `<ns>::restricted` or `shared`.
"""

import json
import re
import subprocess
import sys

REFERENCE = re.compile(r"^([A-Za-z0-9_-]+(?:::[A-Za-z0-9_-]+)?):([^:].*)$")
NAME = re.compile(r"^\s*-\s*name:\s*(\S+)\s*$")
KEYS = re.compile(r"^\s*keys:\s*$")
ENTRY = re.compile(r"^\s*([A-Za-z_][A-Za-z0-9_]*):\s*(\S.*?)\s*$")


def unquote(text):
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        return text[1:-1]
    return text


def parse(path):
    secrets = []
    in_keys = False
    with open(path, encoding="utf-8") as handle:
        for number, raw in enumerate(handle, 1):
            line = raw.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#") or line.strip() == "secrets:":
                continue
            match = NAME.match(line)
            if match:
                secrets.append({"name": unquote(match.group(1)), "keys": {}})
                in_keys = False
                continue
            if KEYS.match(line):
                in_keys = True
                continue
            match = ENTRY.match(line)
            if match and in_keys and secrets:
                secrets[-1]["keys"][match.group(1)] = unquote(match.group(2))
                continue
            sys.exit(f"{path}:{number}: unexpected line in secrets.yaml")
    return secrets


def read(reference, environment, default_vault):
    reference = reference.replace("{env}", environment)
    match = REFERENCE.match(reference)
    if match:
        scope = f"{match.group(1)}:{match.group(2)}"
    else:
        scope = f"{default_vault}:{reference}"
    result = subprocess.run(["ward", "get", scope], capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"ward get failed for {scope}")
    return result.stdout.rstrip("\n")


def main():
    path, environment, namespace, default_vault = sys.argv[1:5]
    for secret in parse(path):
        if not secret["keys"]:
            sys.exit(f"secret {secret['name']}: no keys")
        data = {key: read(ref, environment, default_vault) for key, ref in secret["keys"].items()}
        manifest = {
            "apiVersion": "v1",
            "kind": "Secret",
            "metadata": {"name": secret["name"], "namespace": namespace},
            "type": "Opaque",
            "stringData": data,
        }
        result = subprocess.run(
            ["kubectl", "apply", "-f", "-"], input=json.dumps(manifest), capture_output=True, text=True
        )
        if result.returncode != 0:
            sys.exit(f"kubectl apply failed for secret {secret['name']}")
        print(f"applied secret {secret['name']} ({len(data)} keys) in {namespace}")


if __name__ == "__main__":
    main()
