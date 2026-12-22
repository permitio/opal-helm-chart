#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d)
trap 'find "$work" -depth -delete' EXIT
export PATH="$work:$PATH"
export SARIF="$work/input.sarif"
export GITHUB_REPOSITORY=permitio/opal-helm-chart GITHUB_REF=refs/heads/master
export GITHUB_SHA=0123456789012345678901234567890123456789
printf '%s\n' '{"version":"2.1.0","runs":[]}' >"$SARIF"

cat >"$work/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
api="repos/$GITHUB_REPOSITORY/code-scanning/sarifs"
case "$*" in
  "api --method POST $api "*)
    base64 -d | gzip -dc | cmp "$SARIF" -
    echo '{"id":"test"}'
    ;;
  "api $api/test --jq .processing_status")
    echo "$RESPONSE"
    ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$work/gh"

script=.github/scripts/upload-history.sh
RESPONSE=complete "$script"
if RESPONSE=failed "$script" 2>"$work/error"; then
  echo "An invalid report must fail after GitHub processes the upload" >&2
  exit 1
fi
grep -q 'failed processing' "$work/error"
if GITHUB_REF=refs/heads/topic RESPONSE=complete "$script" 2>"$work/error"; then
  echo "A feature branch must never publish security results" >&2
  exit 1
fi
grep -q 'Refusing' "$work/error"
