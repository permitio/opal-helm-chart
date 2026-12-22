#!/usr/bin/env bash
set -euo pipefail

# Read the base schema from Git without checking out or executing base-branch code.
git show "${BASE_SHA:?}:values.schema.json" | jq -ers '
  def fields:
    [paths(objects) as $path |
      select($path[-2] == "properties") |
      getpath($path) as $field |
      { key: ($path | join(".")),
        value: { types: ([$field.type] | flatten | map(select(. != null))),
                 required: ($field.required // []) } }
    ] | from_entries;
  if length != 2 then error("Expected base and head schemas") else . end |
  (.[0] | fields) as $base | (.[1] | fields) as $head |
  [($base | keys[]) as $key |
    if $head[$key] == null then "Removed " + $key
    elif (($base[$key].types - $head[$key].types) != [] and $head[$key].types != [])
      or ($base[$key].types == [] and $head[$key].types != []) then "Check type of " + $key
    elif ($head[$key].required - $base[$key].required) != [] then "New requirements on " + $key
    else empty end
  ] + [if (.[1].required // []) - (.[0].required // []) != []
       then "New required top-level values" else empty end] |
  if length == 0 then "No removed properties or narrowed types detected."
  else "### Potential breaking changes in values.schema.json\n\n" + (map("- " + .) | join("\n"))
  end
' - values.schema.json | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
