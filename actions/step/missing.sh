#!/bin/sh
set -u
out="${GITHUB_OUTPUT:?GITHUB_OUTPUT is not set}"

any=true
if command -v mise >/dev/null 2>&1; then
  if listed="$(mise ls --missing --json 2>/dev/null)"; then
    compact="$(printf '%s' "${listed}" | tr -d '[:space:]')"
    case "${compact}" in
      ''|'{}'|'[]') any=false ;;
    esac
  fi
fi

echo "any=${any}" >> "${out}"
