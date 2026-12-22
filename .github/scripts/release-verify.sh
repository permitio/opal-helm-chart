#!/usr/bin/env bash
set -euo pipefail

version=${GITHUB_REF_NAME:?}
archive="opal-$version.tgz"
cd "$RUNNER_TEMP"
helm pull opal --repo https://permitio.github.io/opal-helm-chart --version "$version"
echo "${EXPECTED_SHA256:?}  $archive" | sha256sum -c -
gh release download "$version" --dir release
cmp "$archive" "release/$archive"
(
  cd release
  echo "${EXPECTED_SUMS:?}  SHA256SUMS" | sha256sum -c -
  sha256sum -c SHA256SUMS
)
for predicate in https://slsa.dev/provenance/v1 https://cyclonedx.org/bom; do
  gh attestation verify "$archive" --repo "$GITHUB_REPOSITORY" \
    --source-ref "$GITHUB_REF" --predicate-type "$predicate" \
    --signer-workflow "$GITHUB_REPOSITORY/.github/workflows/release.yaml"
done
