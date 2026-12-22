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
kubectl --context "$context" create namespace opal --dry-run=client -o yaml |
  kubectl --context "$context" apply -f -

umask 077
work=$(mktemp -d)
trap 'find "$work" -delete' EXIT
mkdir "$work/server" "$work/client"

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
install=(
  helm upgrade --install --wait --timeout 6m --kube-context "$context" -n opal myopal .
  --set e2e=true --set server.pollingInterval=5
  --set server.policyRepoUrl=/opt/e2e/policy-repo.git
  --set server.policyRepoMainBranch=master
  --set-string "server.secrets[0]=$server_secret"
)
"${install[@]}" --set client.enabled=false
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
"${install[@]}" --set client.enabled=true --set-string "client.secrets[0]=$client_secret"
current=$(database_checksum)
if [[ $current != "$original" ]]; then
  echo "Upgrading the client unexpectedly rotated the PostgreSQL password" >&2
  exit 1
fi
