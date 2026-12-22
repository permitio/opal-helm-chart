#!/usr/bin/env bash
set -euo pipefail

# Only install checksum-verified upstream binaries on GitHub's x64 Linux runners.
: "${1:?Specify the tools to install}"
bin="${RUNNER_TEMP:?}/chart-bin"
mkdir -p "$bin"
work=$(mktemp -d)
trap 'find "$work" -delete' EXIT
for tool in "$@"; do
  # A record contains the upstream path and its checked-in SHA-256.
  read -r url digest < <(awk -v name="$tool" '
    $0 == name { getline; url=$0; getline; print url, $0 }
  ' .github/scripts/ci-tools.lock) || {
    echo "Unknown tool: $tool" >&2
    exit 1
  }
  if [[ $url != https://* ]]; then
    url="https://github.com/$url"
  fi
  file="$work/${url##*/}"
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 "$url" -o "$file"
  echo "$digest  $file" | shasum -a 256 -c -

  name=$tool
  case "$tool" in
    helm3 | helm4) name=helm ;;
  esac
  if [[ $tool == pnpm ]]; then
    # The standalone pnpm executable needs the adjacent dist directory.
    tar -xf "$file" -C "$bin" pnpm dist
  elif [[ "$url" == *.tar.* ]]; then
    path=$(tar -tf "$file" | grep -E "(^|/)$name$")
    tar -xOf "$file" "$path" >"$bin/$name"
  else
    cp "$file" "$bin/$name"
  fi
  test -s "$bin/$name"
  chmod 755 "$bin/$name"
done
echo "$bin" >>"${GITHUB_PATH:?}"
