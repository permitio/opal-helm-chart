#!/usr/bin/env bash
set -euo pipefail

version=${1:?Expected chart version}
out=${2:?Expected output directory outside the chart}
archive="opal-$version.tgz"

mkdir -p "$out"
helm package . --version "$version" --destination "$out"
.github/scripts/check-chart-contents.sh "$out/$archive"
cd "$out"
[[ $(helm show chart "$archive" | yq -er '.version') == "$version" ]]

# Inventory the chart as rendered from the exact bytes users will download.
digest=$(sha256sum "$archive" | cut -d' ' -f1)
serial=$(python3 -c 'from uuid import uuid4; print(uuid4().urn)')
helm template opal "$archive" |
  yq -Nr '.. | select(tag == "!!map" and has("image")) | .image' |
  jq -Rse --arg version "$version" --arg digest "$digest" --arg serial "$serial" '
    split("\n") | map(select(length > 0)) | unique |
    if length == 0 then error("No container images in packaged chart") else . end |
    {
      bomFormat: "CycloneDX", specVersion: "1.6", serialNumber: $serial, version: 1,
      metadata: {
        component: {
          type: "application", name: "opal", version: $version,
          hashes: [{alg: "SHA-256", content: $digest}]
        }
      },
      components: map({
        type: "container", name: ., hashes:
          (if contains("@sha256:") then [{alg: "SHA-256", content: split("@sha256:")[1]}]
           else [] end)
      })
    }' >sbom.cdx.json
sha256sum "$archive" sbom.cdx.json >SHA256SUMS
