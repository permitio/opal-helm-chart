#!/usr/bin/env bash
set -euo pipefail

check "monorepo bundle exclusions and client subscription" '
  (variable("server"; "OPAL_BUNDLE_IGNORE").value == "policies/tests/**,policies/drafts/**") and
  (variable("client"; "OPAL_POLICY_SUBSCRIPTION_DIRS").value == "policies") and
  (env("client") | all(.name != "OPAL_BUNDLE_IGNORE")) and
  (env("server") | all(.name != "OPAL_POLICY_SUBSCRIPTION_DIRS"))
' -f - <<'YAML'
server:
  extraEnv:
    OPAL_BUNDLE_IGNORE: "policies/tests/**,policies/drafts/**"
client:
  extraEnv:
    OPAL_POLICY_SUBSCRIPTION_DIRS: "policies"
YAML
