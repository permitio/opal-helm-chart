#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d)
trap 'find "$work" -depth -delete' EXIT

expect_failure() {
  if "$@" >"$work/error.log" 2>&1; then
    echo "Unexpected success: $*" >&2
    exit 1
  fi
}

# Test tag and ancestry checks with no remote, credentials or write to this checkout.
scripts=$PWD/.github/scripts
(
  cd "$work"
  git init -q -b master
  git config user.name "Release test"
  git config user.email "release-test@example.org"
  git commit --allow-empty -qm initial
  git update-ref refs/remotes/origin/master HEAD
  git tag 1.0.0
  "$scripts/release-check.sh" 1.0.0
  for invalid in 1.0.0-beta 01.0.0 1.0 v1.0.0; do
    git tag "$invalid"
    expect_failure "$scripts/release-check.sh" "$invalid"
  done
  git commit --allow-empty -qm unrelated
  git tag 2.0.0
  expect_failure "$scripts/release-check.sh" 2.0.0
  expect_failure "$scripts/release-check.sh" 1.0.0
)

pages=$work/pages
build=$work/build
"$scripts/release-package.sh" 1.0.0 "$pages"
helm repo index "$pages"
"$scripts/release-package.sh" 2.0.0 "$build"
archive=$build/opal-2.0.0.tgz
(cd "$build" && sha256sum -c SHA256SUMS)
jq -e '.metadata.component.version == "2.0.0" and (.components | length > 0)' \
  "$build/sbom.cdx.json" >/dev/null
"$scripts/release-index.sh" "$archive" "$pages"
"$scripts/release-index.sh" "$archive" "$pages"
cmp "$archive" "$pages/opal-2.0.0.tgz"
(cd "$pages" && sha256sum -c SHA256SUMS)
yq -e '.entries.opal[].version' "$pages/index.yaml" | diff - <(printf '2.0.0\n1.0.0\n')

yq -i '.entries.opal[0].digest = "conflict"' "$pages/index.yaml"
expect_failure "$scripts/release-index.sh" "$archive" "$pages"
cmp "$archive" "$pages/opal-2.0.0.tgz"

tar -xzf "$archive" -C "$work"
touch "$work/opal/unexpected.txt"
tar -czf "$work/bad.tgz" -C "$work" opal
expect_failure "$scripts/check-chart-contents.sh" "$work/bad.tgz"
grep -q 'Unexpected chart file: opal/unexpected.txt' "$work/error.log"
echo "Chart, SBOM, index and release guard checks passed"
