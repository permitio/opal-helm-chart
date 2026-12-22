#!/usr/bin/env bash
set -euo pipefail

version=${1:?Expected release tag}
number='(0|[1-9][0-9]*)'
if [[ ! $version =~ ^$number\.$number\.$number$ ]]; then
  echo "Expected a numeric X.Y.Z tag, got $version" >&2
  exit 1
fi
if [[ $(git rev-parse "refs/tags/$version^{commit}") != "$(git rev-parse HEAD)" ]]; then
  echo "The checkout must match tag $version" >&2
  exit 1
fi
if ! git merge-base --is-ancestor HEAD origin/master; then
  echo "Tag $version must point to a commit on origin/master" >&2
  exit 1
fi
