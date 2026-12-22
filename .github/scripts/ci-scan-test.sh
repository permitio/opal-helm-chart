#!/usr/bin/env bash
set -euo pipefail

# Exercise the real template, report parsing and gate without a registry or database.
tmp=$(mktemp -d)
trap 'find "$tmp" -delete' EXIT
export PATH="$tmp:$PATH"
cat >"$tmp/trivy" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
while [[ "$1" != --output ]]; do shift; done
case "$TEST_RESULT" in
  error) exit 1 ;;
  malformed) echo '{' ;;
  high)
    echo '{"Results":[{"Vulnerabilities":[{"PkgName":"pkg","VulnerabilityID":"example",
      "Severity":"HIGH","FixedVersion":"2"}]}]}'
    ;;
  clean) echo '{"Results":[{}]}' ;;
esac >"$2"
STUB
chmod +x "$tmp/trivy"
expect() {
  local result=0
  TEST_RESULT=$1 .github/scripts/ci-scan.sh "${3:-.}" >"$tmp/log" 2>&1 || result=$?
  if [[ "$result" != "$2" ]]; then
    cat "$tmp/log"
    echo "$1 returned $result, expected $2" >&2
    exit 1
  fi
}
unset SCAN_BASE_SHA SCAN_REPORT_DIR
export GITHUB_STEP_SUMMARY="$tmp/summary"
expect clean 0
expect high 1
expect malformed 2
expect error 2
SCAN_BASE_SHA=$(git rev-parse HEAD) expect high 0
SCAN_REPORT_DIR="$tmp/reports" expect high 0
test -s "$tmp/reports/image-4.json"
cp Chart.yaml "$tmp/"
expect clean 2 "$tmp"
