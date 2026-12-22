#!/usr/bin/env bash
set -euo pipefail

# Only the protected default branch can submit the weekly report.
if [[ $GITHUB_REPOSITORY != permitio/opal-helm-chart || $GITHUB_REF != refs/heads/master ]]; then
  echo "Refusing to submit a report outside the chart's default branch" >&2
  exit 1
fi
api="repos/$GITHUB_REPOSITORY/code-scanning/sarifs"
id=$(
  gzip -c "${SARIF:?Missing the sanitized Gitleaks report}" | base64 | tr -d '\n' |
    gh api --method POST "$api" -f commit_sha="$GITHUB_SHA" -f ref="$GITHUB_REF" \
      -f tool_name=gitleaks -F sarif=@- | jq -er '.id | strings | select(length > 0)'
)
# An accepted upload can still fail during GitHub's asynchronous validation.
for _ in {1..24}; do
  state=$(gh api "$api/$id" --jq '.processing_status')
  case "$state" in
    complete) exit 0 ;;
    pending) sleep 5 ;;
    *)
      echo "GitHub failed processing Gitleaks report $id ($state)" >&2
      exit 1
      ;;
  esac
done
echo "GitHub did not finish processing Gitleaks report $id within two minutes" >&2
exit 1
