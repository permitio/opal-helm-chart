#!/usr/bin/env bash
set -euo pipefail

# Keep the policy repository inside the cluster, including under Git Bash.
export MSYS_NO_PATHCONV=1
helm upgrade --install --wait --timeout 6m --create-namespace -n opal myopal . \
  --set e2e=true --set server.pollingInterval=5 \
  --set server.policyRepoUrl=/opt/e2e/policy-repo.git \
  --set server.policyRepoMainBranch=master

kubectl logs -n opal service/myopal-opal-server git-init
