#!/usr/bin/env bash
set -euo pipefail

# Exercise the real template, report parsing and gate without a registry or database.
tmp=$(mktemp -d)
trap 'find "$tmp" -delete' EXIT
export PATH="$tmp:$PATH"
cat >"$tmp/date" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
echo "${TEST_DAY:-2027-02-05}"
STUB
cat >"$tmp/trivy" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
# Without its packages, a target without findings looks like one that was not read.
[[ " $* " == *' --list-all-pkgs '* ]] || exit 1
while [[ "$1" != --output ]]; do shift; done
image=${!#}
case "$TEST_RESULT" in
  error) exit 1 ;;
  malformed) echo '{'; exit 0 ;;
  incomplete) echo '{"Results":[{}]}'; exit 0 ;;
  wrong-image) image='other:1.0.0' ;;
  pip*)
    if [[ $image == docker.io/permitio/opal-* ]]; then
      jq -n --arg image "$image" --arg result "$TEST_RESULT" '
        "pkg:pypi/setuptools@70.3.0" as $ref |
        {BOMRef:$ref, PURL:$ref} as $identifier |
        {Digest:("sha256:" + ("a" * 64))} as $layer |
        def dist($name; $version):
          {Name:$name, Version:$version, Layer:$layer,
           FilePath:("opt/venv/lib/python3.14/site-packages/" +
                     $name + "-" + $version + ".dist-info/METADATA")};
        {ArtifactType:"container_image", ArtifactName:$image, Results:[{
          Target:"Python", Type:"python-pkg", Class:"lang-pkgs",
          Packages:[dist("pip";"26.3.1"), dist("setuptools";"84.2.1"),
            {Name:"setuptools", Version:"70.3.0", Identifier:$identifier, Layer:$layer}],
          Vulnerabilities:[{
            PkgName:"setuptools", PkgID:"setuptools@70.3.0", PkgIdentifier:$identifier,
            InstalledVersion:"70.3.0", FixedVersion:"78.1.1", Layer:$layer, DataSource:{ID:"ghsa"},
            VulnerabilityID:"CVE-2025-47273", Severity:"HIGH"
          }]
        }]}
        | .Results[0] |= (
          if $result=="pip-installed" then .Packages[2].FilePath="real/METADATA"
          elif $result=="pip-missing" then del(.Packages)
          elif $result=="pip-layer" then del(.Packages[0].Layer)
          elif $result=="pip-other" then .Vulnerabilities[0].VulnerabilityID="other"
          elif $result=="pip-version" then .Vulnerabilities[0].InstalledVersion="70.3.1"
          elif $result=="pip-critical" then .Vulnerabilities[0].Severity="CRITICAL"
          elif $result=="pip-duplicate" then .Vulnerabilities += .Vulnerabilities
          elif $result=="pip-extra" then
            .Vulnerabilities += [(.Vulnerabilities[0] | .VulnerabilityID="extra")]
          else . end)
      '
      exit 0
    fi
    TEST_RESULT=clean
    ;;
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
chmod +x "$tmp/trivy" "$tmp/date"
expect() {
  local result=0
  TEST_RESULT=$1 .github/scripts/ci-scan.sh "${3:-.}" >"$tmp/log" 2>&1 || result=$?
  if [[ "$result" != "$2" ]]; then
    cat "$tmp/log"
    echo "$1 returned $result, expected $2" >&2
    exit 1
  fi
}
unset SCAN_BASE_SHA SCAN_REPORT_DIR TEST_DAY GITHUB_OUTPUT
export GITHUB_STEP_SUMMARY="$tmp/summary"
expect clean 0
expect high 1
expect malformed 2
expect incomplete 2
expect wrong-image 2
expect missing-id 2
expect error 2
SCAN_BASE_SHA=$(git rev-parse HEAD) expect high 1
SCAN_REPORT_DIR="$tmp/reports" expect high 0
test -s "$tmp/reports/image-4.json"
helm package . --destination "$tmp" >/dev/null
# A packaged chart must never inherit PR or weekly reporting behavior.
SCAN_BASE_SHA=$(git rev-parse HEAD) expect high 1 "$tmp/opal-0.0.0.tgz"
SCAN_REPORT_DIR="$tmp/reports" expect high 1 "$tmp/opal-0.0.0.tgz"
expect pip 0 "$tmp/opal-0.0.0.tgz"
test "$(grep -c 'CVE-2025-47273.*accepted' "$tmp/log")" -eq 2
TEST_DAY=2027-02-06 expect pip 1 "$tmp/opal-0.0.0.tgz"
test "$(grep -c 'CVE-2025-47273.*expired' "$tmp/log")" -eq 2
TEST_DAY=2027-02-07 expect pip 1
for change in installed missing layer other version critical duplicate extra; do
  expect "pip-$change" 1
done
# The weekly message says how many of the two reviewed images no longer match, whatever the day.
expect_unmatched() {
  : >"$tmp/output"
  SCAN_REPORT_DIR="$tmp/reports" GITHUB_OUTPUT="$tmp/output" expect "$1" 0 "${3:-.}"
  diff <(echo "pip_unmatched=$2") "$tmp/output"
}
expect_unmatched clean 2
expect_unmatched pip-critical 2
expect_unmatched pip-installed 2
TEST_DAY=2027-02-06 expect_unmatched pip 0
expect_unmatched pip 0

# The weekly message names the container of each report, and its review is of the gate's findings
# until the gate's last day.
yq -o=json '.' .github/workflows/security.yml |
  jq -er '.jobs.notify.steps[] | select(.id == "post") | .with.config' >"$tmp/config.json"
jq -r '.parts[] | select(.format == "trivy") | .files[] | [.file, .name] | @tsv' \
  "$tmp/config.json" >"$tmp/shown"
awk -F '\t' '{print "${{ runner.temp }}/trivy/image-" NR ".json\t" $1}' \
  "$tmp/reports/containers.tsv" | diff - "$tmp/shown"
jq -r '.accept[] | [.report, .package, .id, .version, .until] | @tsv' \
  "$tmp/config.json" | sort >"$tmp/review"
awk -F '\t' -v OFS='\t' '$6 == "accepted" {print $1, $2, $3, $5, "2027-02-05"}' \
  "$tmp/reports/findings.tsv" | sort | diff - "$tmp/review"
tar -xzf "$tmp/opal-0.0.0.tgz" -C "$tmp"
sed -i.bak 's/sha256:7d3f9db9/sha256:12345678/' "$tmp/opal/templates/_utils.tpl"
expect_unmatched pip 1 "$tmp/opal"
expect pip 1 "$tmp/opal"
grep -q 'opal-client.*blocking' "$tmp/log"
grep -q 'opal-server.*accepted' "$tmp/log"
cp Chart.yaml "$tmp/"
expect clean 2 "$tmp"
