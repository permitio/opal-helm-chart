#!/usr/bin/env bash
set -euo pipefail

archive=${1:?Expected packaged chart}
pages=${2:?Expected Pages checkout}
name=$(basename "$archive")
version=$(helm show chart "$archive" | yq -er '.version')
[[ $name == "opal-$version.tgz" ]]
digest=$(sha256sum "$archive" | cut -d' ' -f1)

stage=$(mktemp -d)
trap 'find "$stage" -depth -delete' EXIT
yq -o=json "$pages/index.yaml" >"$stage/before.json"
entry=$(jq -r --arg v "$version" '.entries.opal[] | select(.version == $v).digest' \
  "$stage/before.json")
if [[ -n $entry || -e $pages/$name ]]; then
  if [[ $entry != "$digest" ]] || ! cmp -s "$archive" "$pages/$name"; then
    echo "Refusing to overwrite $name in the Helm repository" >&2
    exit 1
  fi
  exit 0
fi

# Keep old archives in place. Re-indexing them would rewrite historical digests.
cp "$archive" "$stage/$name"
helm repo index "$stage" --merge "$pages/index.yaml"
yq -o=json "$stage/index.yaml" |
  jq -e --slurpfile old "$stage/before.json" --arg version "$version" \
    --arg digest "$digest" --arg name "$name" '
      def inventory:
        [.entries[][] | {name, version, digest, urls}] | sort_by(.name, .version);
      inventory == (($old[0] | inventory) + [
        {name:"opal", version:$version, digest:$digest, urls:[$name]}
      ] | sort_by(.name, .version))
    ' >/dev/null
cp "$stage/$name" "$stage/index.yaml" "$pages/"
