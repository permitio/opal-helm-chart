#!/usr/bin/env bash
set -euo pipefail
export MSYS_NO_PATHCONV=1

context=$(kubectl config current-context)
if [[ $context != k3d-opal && ! $context =~ ^k3d-opal-per[0-9]+$ ]]; then
  echo "Select the disposable k3d-opal test context before testing" >&2
  exit 1
fi
kube=(kubectl --context "$context" --namespace opal)
helm test --kube-context "$context" -n opal --logs --timeout 3m myopal

# Exercise the configured server from the client without extracting its token.
check_policy() {
  "${kube[@]}" exec -i deployment/myopal-opal-client -c opal-client -- python -I -B - "$1" <<'PY'
import json
import os
import sys
import time
from http.client import HTTPConnection
from urllib.parse import urlsplit


def expect_status(host, path, expected, token=None):
    headers = {"Authorization": "Bearer " + token} if token else {}
    connection = HTTPConnection(host, timeout=5)
    connection.request("GET", path, headers=headers)
    status = connection.getresponse().status
    connection.close()
    if status != expected:
        raise SystemExit(f"GET {path} returned HTTP {status}, expected {expected}")


server = urlsplit(os.environ["OPAL_SERVER_URL"]).netloc
expect_status("127.0.0.1:7000", "/policy-store/config", 401)
expect_status(server, "/policy", 401)
expect_status(server, "/policy", 401, "invalid")
expect_status(server, "/policy", 200, os.environ["OPAL_CLIENT_TOKEN"])

# The policy grants Alice admin access only while her role is present in data.users.
before = sys.argv[1] == "before"
present, absent = ("users", "losers") if before else ("losers", "users")
deadline = time.monotonic() + 120
while time.monotonic() < deadline:
    opa = HTTPConnection("127.0.0.1", 8181, timeout=5)
    opa.request("GET", "/v1/data")
    data = json.load(opa.getresponse())["result"]
    opa.request(
        "POST",
        "/v1/data/app/rbac/allow",
        body=json.dumps({"input": {"user": "alice"}}),
        headers={"Content-Type": "application/json"},
    )
    decision = json.load(opa.getresponse()).get("result")
    opa.close()
    if (
        set(data.get(present, {})) == {"alice", "bob", "eve"}
        and absent not in data
        and decision is before
    ):
        print(f"Verified authentication, {present} data and allow={before}")
        break
    time.sleep(2)
else:
    raise SystemExit(f"OPA did not load {present} and return allow={before} within 120 seconds")
PY
}

check_policy before
"${kube[@]}" exec deployment/myopal-opal-server -c opal-server -- /opt/e2e/policy-repo-data/upd.sh
check_policy after
