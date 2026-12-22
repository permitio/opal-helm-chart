#!/usr/bin/env bash
set -euo pipefail

authorization=$(awk '/^```yaml$/ {show=1; next} /^```$/ {show=0} show' docs/authorization.md)
# shellcheck disable=SC2016 # jq binds the variables in the filter.
check "documented OPA authorization policy is mounted and loaded at startup" '
  (variable("client"; "OPAL_INLINE_OPA_CONFIG").value | fromjson) as $opa |
  (pod("client").containers[0].volumeMounts[] | select(.name == "opa-startup-data")) as $mount |
  (pod("client").volumes[] | select(.name == $mount.name).configMap.name) as $name |
  (resources("ConfigMap")[] | select(.metadata.name == $name).data["authz.rego"]) as $policy |
  (resources("Deployment")[] | select(.metadata.labels["opal.ac/role"] == "client") |
    .spec.template.metadata.annotations["checksum/opa-startup"] | test("^[0-9a-f]{64}$")) and
  $name == "demo-opal-client-startup" and $mount.readOnly and
  $opa.files == [$mount.mountPath + "/authz.rego"] and
  $opa.addr == "0.0.0.0:8181" and $opa.authentication == "token" and
  $opa.authorization == "basic" and
  variable("client"; "OPAL_POLICY_STORE_AUTH_TYPE").value == "token" and
  ($policy | contains("package system.authz") and contains("default allow := false"))
' -f - <<<"$authorization"

check "disabled client omits OPA startup files" '
  resources("ConfigMap") | all(.data["authz.rego"] == null)
' --set client.enabled=false -f - <<<"$authorization"
