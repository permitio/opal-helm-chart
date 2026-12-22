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
image=${!#}
case "$TEST_RESULT" in
  error) exit 1 ;;
  malformed) echo '{'; exit 0 ;;
  incomplete) echo '{"Results":[{}]}'; exit 0 ;;
  wrong-image) image='other:1.0.0' ;;
  high | clean | missing-id) ;;
  *) exit 2 ;;
esac >"$2"
jq -n --arg image "$image" --arg result "$TEST_RESULT" '
  {ArtifactType:"container_image", ArtifactName:$image, Results:[{
    Target:"alpine", Vulnerabilities: (if $result=="clean" or $result=="wrong-image"
      then [] else [{PkgName:"pkg", VulnerabilityID:"example", InstalledVersion:"1",
                      Severity:"HIGH", FixedVersion:"2"}] end)
  }]}
  | if $result=="missing-id" then del(.Results[0].Vulnerabilities[0].VulnerabilityID) else . end
' >"$2"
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
expect incomplete 2
expect wrong-image 2
expect missing-id 2
expect error 2
SCAN_BASE_SHA=$(git rev-parse HEAD) expect high 0
SCAN_REPORT_DIR="$tmp/reports" expect high 0
test -s "$tmp/reports/image-4.json"
helm package . --destination "$tmp" >/dev/null
# A packaged chart must never inherit PR or weekly reporting behavior.
SCAN_BASE_SHA=$(git rev-parse HEAD) expect high 1 "$tmp/opal-0.0.0.tgz"
SCAN_REPORT_DIR="$tmp/reports" expect high 1 "$tmp/opal-0.0.0.tgz"
cp Chart.yaml "$tmp/"
expect clean 2 "$tmp"
