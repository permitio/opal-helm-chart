#!/usr/bin/env bash
set -euo pipefail

# This fixture issues real, short-lived credentials in a disposable cluster.
export MSYS_NO_PATHCONV=1
context=$(kubectl config current-context)
if [[ $context != k3d-opal && ! $context =~ ^k3d-opal-per[0-9]+$ ]]; then
  echo "Select the disposable k3d-opal test context before deploying" >&2
  exit 1
fi
kube=(kubectl --context "$context" --namespace opal)
scenario=${1:-install}
if [[ $scenario != install && $scenario != upgrade ]]; then
  echo "Usage: test/e2e/deploy.sh [install|upgrade]" >&2
  exit 1
fi

umask 077
work=$(mktemp -d)
trap 'find "$work" -delete' EXIT
mkdir "$work/server" "$work/client"

release=(--kube-context "$context" --namespace opal --wait --timeout 6m myopal)
policy=(
  --set e2e=true --set server.pollingInterval=5
  --set server.policyRepoUrl=/opt/e2e/policy-repo.git
  --set server.policyRepoMainBranch=master
)
resource_ids() {
  "${kube[@]}" get deployment,service -l app.kubernetes.io/instance=myopal -o json |
    jq -er '[.items[] | [.kind, .metadata.name, .metadata.uid]] | select(length == 6) | sort'
}

chart=.
if [[ $scenario == upgrade ]]; then
  version=0.1.0
  if [[ ${GITHUB_REF_TYPE:-} == tag ]]; then
    version=${GITHUB_REF_NAME:?Missing release tag}
  fi
  helm package . --version "$version" --destination "$work"
  chart="$work/opal-$version.tgz"
  .github/scripts/check-chart-contents.sh "$chart"

  # The published chart predates service account controls. Isolate it in a new namespace.
  kubectl --context "$context" create namespace opal
  "${kube[@]}" wait --for=create serviceaccount/default --timeout=30s
  "${kube[@]}" patch serviceaccount default --type merge -p '{"automountServiceAccountToken":false}'
  previous="$work/opal-0.0.30.tgz"
  curl --fail --silent --show-error --retry 2 --max-time 30 \
    https://permitio.github.io/opal-helm-chart/opal-0.0.30.tgz -o "$previous"
  digest=8586726f29b62c8a1981caa055233b1d21439bdbaba5e36016fa994d5e608218
  printf '%s  %s\n' "$digest" "$previous" | sha256sum --check
  # Pin the legacy chart's default images for the duration of this test only.
  server=7a66480423e1d86de0e4c42c39f6fcfa3b8240dd1c68a3446a63335d5a9a97b8
  client=686981dc025da7ad7db9775e9572c843246edfa01269c1644432583f44545560
  pgsql=6b82e2d3451fb17269ec8993e3aaad8e02f8d729c8c207a0a3cb83a3e938b6b8
  helm install "${release[@]}" "$previous" "${policy[@]}" \
    --set-string "image.server.tag=0.7.12@sha256:$server" \
    --set-string "image.client.tag=0.7.12@sha256:$client" \
    --set-string "image.pgsql.tag=alpine@sha256:$pgsql"
  baseline=$(resource_ids)
  users=/api/v1/namespaces/opal/services/http:myopal-opal-client:opa/proxy/v1/data/users
  for attempt in {1..30}; do
    if "${kube[@]}" get --raw "$users" --request-timeout=5s |
      jq -e '.result | keys == ["alice","bob","eve"]' >/dev/null; then
      echo "Verified policy data on chart 0.0.30 before migration"
      break
    fi
    if [[ $attempt == 30 ]]; then
      echo "Chart 0.0.30 did not load the expected users" >&2
      exit 1
    fi
    sleep 2
  done
else
  kubectl --context "$context" create namespace opal --dry-run=client -o yaml |
    kubectl --context "$context" apply -f -
fi

# The private key, passphrase, webhook secret and master token stay server-side.
for key in OPAL_AUTH_PRIVATE_KEY_PASSPHRASE OPAL_AUTH_MASTER_TOKEN \
  OPAL_POLICY_REPO_WEBHOOK_SECRET; do
  openssl rand -hex 32 | tr -d '\n' >"$work/server/$key"
done
passfile="$work/server/OPAL_AUTH_PRIVATE_KEY_PASSPHRASE"
# Keep only the encrypted private key and the corresponding public key.
openssl req -new -newkey rsa:4096 -subj /CN=opal-e2e -passout "file:$passfile" \
  -keyout "$work/key.pem" -pubkey -noout |
  tr '\n' '_' >"$work/client/OPAL_AUTH_PUBLIC_KEY"
tr '\n' '_' <"$work/key.pem" >"$work/server/OPAL_AUTH_PRIVATE_KEY"
printf %s pem >"$work/client/OPAL_AUTH_PUBLIC_KEY_FORMAT"
printf %s https://api.opal.ac/v1/ >"$work/client/OPAL_AUTH_JWT_AUDIENCE"
printf %s https://opal.ac/ >"$work/client/OPAL_AUTH_JWT_ISSUER"
cp "$work"/client/* "$work/server/"

# The name changes on each install so both pods pick up fresh keys on a rerun.
server_secret=$("${kube[@]}" create secret generic myopal-server-auth \
  --from-file="$work/server" --append-hash -o jsonpath='{.metadata.name}')
upgrade=(
  helm upgrade --reset-values "${release[@]}" "$chart" "${policy[@]}"
  --set-string "server.secrets[0]=$server_secret"
)
if [[ $scenario == upgrade ]]; then
  # Keep the existing client Deployment and Service while obtaining the first signed token.
  "${upgrade[@]}" --set client.replicas=0
  "${kube[@]}" rollout status deployment/myopal-opal-server --timeout=2m
else
  "${upgrade[@]}" --install --set client.enabled=false
fi
database_checksum() {
  "${kube[@]}" get deployment myopal-opal-pgsql \
    -o 'go-template={{index .spec.template.metadata.annotations "checksum/pgsql-secret"}}'
}
original=$(database_checksum)
[[ $original =~ ^[a-f0-9]{64}$ ]] || {
  echo "PostgreSQL is missing its password checksum" >&2
  exit 1
}

# Ask OPAL to sign a client token over loopback. Neither credential appears in argv or logs.
"${kube[@]}" exec -i deployment/myopal-opal-server -c opal-server -- python -I -B - \
  >"$work/client/OPAL_CLIENT_TOKEN" <<'PY'
import json
import os
import sys
from http.client import HTTPConnection

connection = HTTPConnection("127.0.0.1", 7002, timeout=30)
connection.request(
    "POST",
    "/token",
    body=json.dumps({"type": "client", "ttl": 1800}),
    headers={
        "Authorization": "Bearer " + os.environ["OPAL_AUTH_MASTER_TOKEN"],
        "Content-Type": "application/json",
    },
)
response = connection.getresponse()
if response.status != 200:
    raise SystemExit(f"OPAL token issuance failed with HTTP {response.status}")
token = json.load(response)["token"]
if not isinstance(token, str) or not token:
    raise SystemExit("OPAL returned an empty client token")
sys.stdout.write(token)
PY
client_secret=$("${kube[@]}" create secret generic myopal-client-auth \
  --from-file="$work/client" --append-hash -o jsonpath='{.metadata.name}')
"${upgrade[@]}" --set client.enabled=true --set-string "client.secrets[0]=$client_secret"
current=$(database_checksum)
if [[ $current != "$original" ]]; then
  echo "Upgrading the client unexpectedly rotated the PostgreSQL password" >&2
  exit 1
fi
if [[ $scenario == upgrade ]]; then
  current_ids=$(resource_ids)
  if [[ $current_ids != "$baseline" ]]; then
    echo "Upgrade replaced a Deployment or Service" >&2
    exit 1
  fi
  if ! "${kube[@]}" get deployment myopal-opal-pgsql myopal-opal-server -o json |
    jq -e --arg checksum "$original" '
      (.items | length == 2) and
      all(.items[]; .spec.template.metadata.annotations["checksum/pgsql-secret"] == $checksum)
    ' >/dev/null; then
    echo "The upgraded server and PostgreSQL password checksums differ" >&2
    exit 1
  fi
  echo "Upgraded 0.0.30 in place and verified PostgreSQL password reuse"
fi
