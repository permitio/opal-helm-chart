#!/usr/bin/env bash
set -euo pipefail

version=${GITHUB_REF_NAME:?}
archive="opal-$version.tgz"
build=$RUNNER_TEMP/build
draft=$RUNNER_TEMP/draft
pages=$GITHUB_WORKSPACE/pages

cd "$build"
echo "${EXPECTED_SHA256:?}  $archive" | sha256sum -c -
echo "${EXPECTED_SUMS:?}  SHA256SUMS" | sha256sum -c -
sha256sum -c SHA256SUMS
"$GITHUB_WORKSPACE/.github/scripts/release-index.sh" "$archive" "$pages"

# A rerun can use a previous draft only if every asset is byte-identical.
if is_draft=$(gh release view "$version" --json isDraft --jq .isDraft); then
  if [[ $is_draft != true ]]; then
    echo "Release $version is already public. Refusing to overwrite it." >&2
    exit 1
  fi
else
  gh release create "$version" --verify-tag --draft --generate-notes \
    "$archive" SHA256SUMS sbom.cdx.json
fi
gh release download "$version" --dir "$draft"
diff -qr "$build" "$draft"

cd "$pages"
git add -- "$archive" index.yaml
if ! git diff --cached --quiet; then
  git -c 'user.name=github-actions[bot]' \
    -c 'user.email=41898282+github-actions[bot]@users.noreply.github.com' \
    commit -m "Publish OPAL chart $version"
  git -c credential.helper= -c 'credential.https://github.com.helper=!gh auth git-credential' \
    push origin HEAD:gh-pages
fi

# A GITHUB_TOKEN push does not itself trigger a branch-based Pages deployment.
gh api --method POST "repos/$GITHUB_REPOSITORY/pages/builds" --silent
for attempt in {1..20}; do
  if helm pull opal --repo https://permitio.github.io/opal-helm-chart \
    --version "$version" --destination "$RUNNER_TEMP"; then
    cmp "$archive" "$RUNNER_TEMP/$archive"
    gh release edit "$version" --draft=false
    exit 0
  fi
  echo "Waiting for Pages to serve chart $version ($attempt/20)"
  sleep 15
done
echo "Pages did not serve chart $version. The GitHub release is still a draft." >&2
exit 1
