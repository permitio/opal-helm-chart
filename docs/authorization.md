# Authorize requests to the embedded OPA

[OPAL authentication](../README.md#prepare-authentication-secrets) secures the OPAL
APIs. OPA has its own HTTP API on port `8181`. This example lets OPAL Client read and write
policies and data. Everyone else can only call `GET /health`, which the client calls without
a token at startup.

## Configure OPAL Client

1. Start with the Secrets in the installation guide. Use your secret manager to add a separate
   `OPAL_POLICY_STORE_AUTH_TOKEN` to `opal-client-auth`. Use 32 random bytes encoded as hex,
   without a trailing newline. Keep `OPAL_CLIENT_TOKEN` for the connection to OPAL Server.
2. Compute the SHA-256 digest of the exact token text. For example, if `OPA_TOKEN_FILE` points
   to a protected file containing just the token, run `openssl dgst -sha256 < "$OPA_TOKEN_FILE"`.
3. Merge the following into `values.local.yaml`. Replace `<TOKEN_SHA256>` with the 64 lowercase
   hex digits from step 2. Keep the token itself out of values, Helm history and ConfigMaps.

```yaml
client:
  extraEnv:
    OPAL_POLICY_STORE_AUTH_TYPE: token
    OPAL_INLINE_OPA_CONFIG: >-
      {"addr": "0.0.0.0:8181", "authentication": "token", "authorization": "basic",
       "files": ["/opt/opa/startup-data/authz.rego"]}
  opaStartupData:
    authz.rego: |
      package system.authz

      import rego.v1

      default allow := false

      allow if {
        input.method == "GET"
        input.path == ["health"]
      }

      allow if crypto.sha256(input.identity) == "<TOKEN_SHA256>"
```

The chart mounts each `client.opaStartupData` entry as a read-only ConfigMap file under
`/opt/opa/startup-data`. List the files to load in `OPAL_INLINE_OPA_CONFIG`. This JSON string
replaces the chart's entire OPA configuration, so keep `addr` aligned with `client.opaPort`.
Keep `system.authz` out of the policy repository. OPA 1.23.3 rejects updates to that package
through the policy API by default.

OPA's `token` mode puts the bearer token in `input.identity`. Its `basic` mode evaluates
`data.system.authz.allow` on each request. The token above grants administrative access.
Give applications separate identities and allow only the decision paths and methods they need.
Restrict network access to the Service and use [TLS](https://www.openpolicyagent.org/docs/security)
for traffic between pods. This example uses HTTP.

## Check the policy

For the [published chart](../README.md#install-a-published-version), use the same Helm
repository alias, release and namespace as in the installation guide. Keep all your
existing settings in `values.local.yaml` alongside the OPA configuration.

```sh
helm upgrade opal permitio/opal --version 0.1.0 -n opal -f values.local.yaml --wait
kubectl -n opal port-forward service/opal-client 8181:8181
```

In another terminal with `OPA_TOKEN_FILE` set, expect HTTP `200`, `401` and `200`, in order.
The default `helm test` checks only the first case.

```sh
opa_url=http://127.0.0.1:8181
curl -sS -o /dev/null -w '%{http_code}\n' "$opa_url/health"
curl -sS -o /dev/null -w '%{http_code}\n' "$opa_url/v1/policies"
printf 'Authorization: Bearer %s\n' "$(cat "$OPA_TOKEN_FILE")" |
  curl -sS -o /dev/null -w '%{http_code}\n' -H @- "$opa_url/v1/policies"
```

OPA loads the files at startup. Changing `client.opaStartupData` through Helm rolls out
the new policy. If you rotate the Secret in place, update the matching digest and run
`helm upgrade` with the new values. Use `kubectl -n opal rollout status deployment/opal-client`
to confirm the new pods are ready.
