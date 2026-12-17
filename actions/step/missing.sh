#!/bin/sh
set -eu
echo "any=true" >> "${GITHUB_OUTPUT:?GITHUB_OUTPUT is not set}"
