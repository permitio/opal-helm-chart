#!/usr/bin/env bash
set -euo pipefail

scan=$PWD/.github/scripts/scan-history.sh
tmp=$(mktemp -d)
trap 'find "$tmp" -depth -delete' EXIT
export RUNNER_TEMP="$tmp" GITHUB_OUTPUT="$tmp/output" GITLEAKS_CONFIG="$tmp/rules.toml"
export GIT_CONFIG_GLOBAL=/dev/null COPYFILE_DISABLE=1
cat >"$GITLEAKS_CONFIG" <<'EOF'
[[rules]]
id = 'offline-test'
regex = 'synthetic_[a-z]+'
EOF

git init -q -b master "$tmp/repo"
cd "$tmp/repo"
git config user.name synthetic_author
git config user.email synthetic_email@example.org
git commit --allow-empty -qm initial

expect_failure() {
  : >"$GITHUB_OUTPUT"
  if "$scan" >"$tmp/log" 2>&1 || [[ -s $GITHUB_OUTPUT ]]; then
    echo "Expected the history scan to reject $1" >&2
    exit 1
  fi
}

expect_failure "missing Pages ref"
git update-ref refs/remotes/origin/gh-pages HEAD
expect_failure "no chart archives"
git switch --detach -q
echo clean >"$tmp/values.yaml"
tar -czf opal.tgz -C "$tmp" values.yaml
git add opal.tgz
git commit -qm clean
git update-ref refs/remotes/origin/gh-pages HEAD
"$scan" >"$tmp/log" 2>&1
sarif="$tmp/gitleaks.sarif"
grep -qx 'count=0' "$GITHUB_OUTPUT"
grep -Fxq "sarif=$sarif" "$GITHUB_OUTPUT"
jq -e '.version == "2.1.0" and .runs[0].results == []' "$sarif" >/dev/null

# The archived finding is only in a replaced package, the other only on an unrelated ref.
echo synthetic_chart >"$tmp/synthetic_member"
tar -czf opal.tgz -C "$tmp" synthetic_member
git commit -qam synthetic_message
blob=$(git rev-parse HEAD:opal.tgz)
git restore --source=HEAD^ opal.tgz
git commit -qam replaced
git update-ref refs/remotes/origin/gh-pages HEAD
git switch --detach -q master
echo synthetic_value >synthetic_path
git add synthetic_path
git commit -qm synthetic_message
commit=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/other "$commit"
git switch -q master
: >"$GITHUB_OUTPUT"
"$scan" >"$tmp/log" 2>&1
grep -qx 'count=2' "$GITHUB_OUTPUT"
grep -q 'origin/gh-pages' "$tmp/log"
jq -e --arg commit "$commit" --arg blob "$blob" '
  .runs[0] | .tool.driver.name == "gitleaks" and
  (.results | length == 2 and
   any(.[]; .partialFingerprints == {commitSha: $commit}) and
   any(.[]; .locations[0].physicalLocation.artifactLocation.uri == "gh-pages/\($blob).tgz"))
' "$sarif" >/dev/null
if grep -Eq 'synthetic_|snippet' "$sarif" "$tmp/log" "$GITHUB_OUTPUT"; then
  echo "Sensitive content escaped the history scan" >&2
  exit 1
fi

git switch --detach -q origin/gh-pages
head -c 67108864 /dev/zero >"$tmp/values.yaml"
tar -czf opal.tgz -C "$tmp" values.yaml
git commit -qam oversized
git update-ref refs/remotes/origin/gh-pages HEAD
expect_failure "oversized chart archive"
git switch --detach -q HEAD^
echo invalid >opal.tgz
git commit -qam malformed
git update-ref refs/remotes/origin/gh-pages HEAD
expect_failure "invalid chart archive"
echo "Offline Git history and Pages archive scans passed"
