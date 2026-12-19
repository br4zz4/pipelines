#!/usr/bin/env python3
"""pick — choose the runner label of each size, self-hosted or hosted fallback.

Reads PICK (one line per size: `<size> <self> <fallback> <max>`), counts the
runners of the org that carry each self-hosted label and writes `<size>=<label>`
to GITHUB_OUTPUT.
"""

import sys


def main():
    print("pick: not implemented", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
