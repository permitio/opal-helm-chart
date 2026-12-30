#!/usr/bin/env bash
set -euo pipefail

# Print the numbered YAML example of the HTTPS guide.
https_example() {
  awk -v want="$1" '/^```yaml$/ {show=1; n++; next} /^```$/ {show=0} show && n == want' docs/https.md
}

# shellcheck disable=SC2016 # jq binds the variables in the filter.
release=opal check "documented HTTPS route reaches the server Service" '
  (resources("Ingress") | length == 1 and (.[0].spec |
    .tls[0].hosts == [.rules[0].host] and
    .rules[0].http.paths[0].backend.service == {name:"opal-server", port:{number:7002}})) and
  (resources("Service") | any(.metadata.name == "opal-server" and .spec.ports[0].port == 7002)) and
  (resources("Ingress")[0].spec.rules[0].host as $host |
    variable("client"; "OPAL_SERVER_URL").value == "https://" + $host) and
  (env("client") | all(.name != "OPAL_DATA_UPDATER_ENABLED"))
' -f <(https_example 1)

check "documented HTTPS client without data sources disables its data updater" '
  variable("client"; "OPAL_DATA_UPDATER_ENABLED").value == "False"
' -f <(https_example 1) -f <(https_example 2)

# shellcheck disable=SC2016 # jq binds the variables in the filter.
check "documented private CA is mounted where the client reads it" '
  (pod("client").containers[0].volumeMounts[] | select(.name == "opa-startup-data")) as $mount |
  (pod("client").volumes[] | select(.name == $mount.name).configMap.name) as $name |
  variable("client"; "OPAL_CLIENT_SSL_CONTEXT_TRUSTED_CA_FILE").value ==
    $mount.mountPath + "/ca.crt" and
  variable("client"; "OPAL_CLIENT_SELF_SIGNED_CERTIFICATES_ALLOWED").value == "True" and
  (resources("ConfigMap")[] | select(.metadata.name == $name).data["ca.crt"] |
    startswith("-----BEGIN CERTIFICATE-----\n")) and
  (variable("client"; "OPAL_INLINE_OPA_CONFIG").value | fromjson | has("files") | not)
' -f <(https_example 1) -f <(https_example 3)
