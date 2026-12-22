#!/usr/bin/env bash
set -euo pipefail

tar -tzf "${1:?Expected packaged chart}" | awk '
  BEGIN {
    split("Chart.yaml values.yaml values.schema.json README.md LICENSE", files)
    for (i in files) required["opal/" files[i]] = 1
    split("data.json rbac.rego upd.sh", fixtures)
    for (i in fixtures) required["opal/test/e2e/" fixtures[i]] = 1
  }
  /^opal\/templates\/([[:alnum:]_.-]+\/)*[[:alnum:]_.-]+$/ && !/\/\.\.?\// {
    templates++
    next
  }
  $0 in required { delete required[$0]; next }
  { print "Unexpected chart file: " $0; failed = 1 }
  END {
    for (f in required) { print "Missing chart file: " f; failed = 1 }
    if (!templates) { print "No chart templates"; failed = 1 }
    exit failed
  }
' >&2
