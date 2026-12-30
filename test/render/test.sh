#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/../.."
release=demo

# Assert against rendered Kubernetes resources without logging their Secret data.
check() {
  local name="$1" query="$2"
  shift 2
  echo "Checking $name"
  helm template "$release" . --skip-tests "$@" |
    yq -o=json -I=0 '.' |
    jq -se '
      def resources($kind): map(select(.kind == $kind));
      def pod($role):
        resources("Deployment")[] | select(.metadata.labels["opal.ac/role"] == $role)
        | .spec.template.spec;
      def env($role): pod($role) | .containers[0].env;
      def variable($role; $key): env($role)[] | select(.name == $key);
      def password($role; $key): variable($role; $key) | .valueFrom.secretKeyRef;
      def unique_env:
        resources("Deployment") | all(.spec.template.spec.containers[0].env
        | length == (unique_by(.name) | length));
      map(select(. != null)) | unique_env and ('"$query"')' >/dev/null
}

reject() {
  local pattern="$1" message
  shift
  if message=$(helm template demo . --skip-tests "$@" 2>&1); then
    echo "Expected Helm to reject $pattern" >&2
    exit 1
  fi
  if [[ "$message" != *"$pattern"* ]]; then
    echo "Unexpected error, expected $pattern" >&2
    echo "$message" >&2
    exit 1
  fi
}

# A render must select one password for both pod templates, including offline upgrades.
check_rotation() {
  local rendered expected actual
  rendered=$(helm template demo . --skip-tests "$@" | yq -o=json -I=0 '.')
  expected=$(jq -erj 'select(.kind == "Secret").data.password' <<<"$rendered" |
    sha256sum | cut -d ' ' -f1)
  actual=$(jq -rs '
    map(select(.kind == "Deployment" and .metadata.labels["opal.ac/role"] != "client")
      | .spec.template.metadata.annotations["checksum/pgsql-secret"]) | join(" ")
  ' <<<"$rendered")
  if [[ $actual != "$expected $expected" ]]; then
    echo "Expected both pod templates to track the generated PostgreSQL Secret" >&2
    exit 1
  fi
}
check_rotation
check_rotation --is-upgrade

for role in client server; do
  for key in OPAL_AUTH_PRIVATE_KEY OPAL_AUTH_PRIVATE_KEY_PASSPHRASE OPAL_AUTH_MASTER_TOKEN \
    OPAL_CLIENT_TOKEN OPAL_POLICY_REPO_SSH_KEY OPAL_POLICY_REPO_WEBHOOK_SECRET \
    OPAL_POLICY_STORE_AUTH_TOKEN OPAL_POLICY_BUNDLE_SERVER_TOKEN OPAL_SCOPES_SECRETS_KEY \
    OPAL_SCOPES_SECRETS_OLD_KEYS OPAL_SCOPES_MISSING_SCOPE_WEBHOOK_TOKEN; do
    reject "$role.secrets" --set-string "$role.extraEnv.$key=ignored"
  done
done

reject "Do not pass OPAL credentials" --set-string postgresql.extraEnv.OPAL_CLIENT_TOKEN=ignored
reject "server.secrets" --set-string server.extraEnv.opal_auth_private_key=ignored

check "externally supplied auth and database credentials" '
  (resources("Secret") | length == 0) and
  (resources("Deployment") | all(.spec.template.metadata.annotations["checksum/pgsql-secret"]
    == null and .spec.template.spec.containers[0].envFrom == null))
' --set-json 'server.secrets=[]' --set-json 'client.secrets=[]' \
  --set postgresql.existingSecret=existing

# shellcheck disable=SC2016 # Kubernetes expands the password reference at pod startup.
check "default workload identities and PostgreSQL credentials" '
  (resources("Deployment") | length == 3 and
    all(.spec.template.spec.automountServiceAccountToken == false)) and
  (resources("Ingress") + resources("ServiceAccount") | length == 0) and
  (resources("Secret") | length == 1 and
    .[0].metadata.name == "demo-opal-pgsql" and
    (.[0].data.password | @base64d | test("^[A-Za-z0-9]{40}$"))) and
  (password("pgsql"; "POSTGRES_PASSWORD") == {name:"demo-opal-pgsql", key:"password"}) and
  (password("server"; "OPAL_PGSQL_PASSWORD") == password("pgsql"; "POSTGRES_PASSWORD")) and
  (env("server") | map(.name) | index("OPAL_PGSQL_PASSWORD") < index("OPAL_BROADCAST_URI")) and
  (variable("server"; "OPAL_BROADCAST_URI").value ==
    "postgres://postgres:$(OPAL_PGSQL_PASSWORD)@demo-opal-pgsql:5432/postgres") and
  (env("server") | all(.name != "OPAL_POLICY_REPO_MAIN_BRANCH")) and
  (variable("client"; "OPAL_SERVER_URL").value == "http://demo-opal-server:7002")
'

check "authenticated OPAL 0.10 defaults and probe separation" '
  (pod("server").containers[0] |
    .envFrom == [{secretRef:{name:"opal-server-auth"}}] and
    .startupProbe.httpGet.path == "/healthz/started" and
    .readinessProbe.httpGet.path == "/healthcheck" and
    .livenessProbe.httpGet.path == "/healthz/live") and
  (pod("client").containers[0].envFrom == [{secretRef:{name:"opal-client-auth"}}]) and
  ((env("server") + env("client")) | all(.name != "OPAL_AUTH_DISABLED")) and
  ((pod("server").containers + pod("client").containers) |
    all(.image | contains(":0.10.0@sha256:")))
'

check "custom service ports reach the correct listeners" '
  (variable("server"; "UVICORN_PORT").value == "7070") and
  (variable("client"; "UVICORN_PORT").value == "7071") and
  (variable("client"; "OPAL_INLINE_OPA_CONFIG").value | fromjson | .addr == "0.0.0.0:8282") and
  (variable("client"; "OPAL_POLICY_STORE_URL").value == "http://127.0.0.1:8282")
' --set server.port=7070,client.port=7071,client.opaPort=8282

release=$(printf "r%.0s" {1..53}) check "long release names" '
  (all(.metadata.name | length <= 63)) and
  (resources("Service") | map(.metadata.name) | unique | length == 3) and
  ((resources("ServiceAccount") | map(.metadata.name) | sort) ==
    ([pod("client").serviceAccountName, pod("server").serviceAccountName] | sort))
' --set client.serviceAccount.create=true --set server.serviceAccount.create=true

check "Ingress, TLS, service accounts, pod security, environment overrides and branch" '
  (resources("Ingress") | length == 1 and (.[0] |
    .apiVersion == "networking.k8s.io/v1" and
    .metadata.annotations["example.org/access"] == "private" and
    .spec.ingressClassName == "internal" and
    .spec.tls == [{hosts:["client.example.org"],secretName:"client-tls"}] and
    .spec.rules[0].host == "client.example.org" and
    (.spec.rules[0].http.paths |
      all(.backend.service.name == "demo-opal-client") and
      map(.backend.service.port.number) == [7777, 8181] and
      map(.pathType) == ["Prefix","Exact"]))) and
  (resources("ServiceAccount") | length == 2 and
    any(.metadata.name == "demo-opal-client" and .automountServiceAccountToken == false) and
    any(.metadata.name == "app" and .metadata.annotations.scope == "server" and
      .automountServiceAccountToken == true)) and
  (pod("server") | .serviceAccountName == "app" and .automountServiceAccountToken == true and
    .securityContext.runAsUser == 1000 and
    .containers[0].securityContext.readOnlyRootFilesystem == true) and
  (pod("client").serviceAccountName == "demo-opal-client") and
  (variable("server"; "OPAL_POLICY_REPO_MAIN_BRANCH").value == "main") and
  (variable("server"; "UVICORN_NUM_WORKERS").value == "2") and
  (variable("client"; "OPAL_SERVER_URL").value == "https://opal.example.org") and
  (variable("pgsql"; "POSTGRES_USER").value == "custom") and
  (variable("server"; "OPAL_BROADCAST_URI").value | startswith("postgres://custom:")) and
  (resources("Secret") | length == 0) and
  (password("server"; "OPAL_PGSQL_PASSWORD").name == "existing") and
  (password("pgsql"; "POSTGRES_PASSWORD").name == "existing")
' -f - <<'YAML'
client:
  port: 7777
  extraEnv:
    OPAL_SERVER_URL: https://opal.example.org
  serviceAccount:
    create: true
  ingress:
    enabled: true
    className: internal
    annotations: {example.org/access: private}
    hosts:
      - host: client.example.org
        paths:
          - path: /
          - path: /v1/data/example
            pathType: Exact
            port: 8181
    tls:
      - secretName: client-tls
        hosts: [client.example.org]
server:
  serviceAccount:
    name: app
    create: true
    annotations: {scope: server}
    automount: true
  securityContext: {runAsUser: 1000}
  containerSecurityContext: {readOnlyRootFilesystem: true}
  policyRepoMainBranch: main
  extraEnv: {UVICORN_NUM_WORKERS: 2}
postgresql:
  existingSecret: existing
  extraEnv: {POSTGRES_USER: custom}
YAML

check "extra objects, literal maps, external accounts and Secret imports" '
  (resources("ConfigMap") | length == 2 and
    any(.metadata.name == "demo-vars" and .metadata.labels["opal.ac/role"] == "server") and
    any(.metadata.name == "plain" and .data.literal == "{{ .Release.Name }}")) and
  (resources("ServiceAccount") | length == 0) and
  (pod("client").serviceAccountName == "external") and
  (pod("client").containers[0].envFrom == [{secretRef:{name:"client-env"}}]) and
  (pod("server").containers[0].envFrom == [{secretRef:{name:"server-env"}}])
' -f - <<'YAML'
client:
  serviceAccount: {name: external}
  secrets: [client-env]
server:
  secrets: [server-env]
extraObjects:
  - apiVersion: v1
    kind: ConfigMap
    metadata: {name: plain}
    data:
      literal: "{{ .Release.Name }}"
  - |
    apiVersion: v1
    kind: ConfigMap
    metadata:
      name: {{ .Release.Name }}-vars
      labels:
    {{- include "opal.serverLabels" . | nindent 4 }}
YAML

for off in server=null server.enabled=false; do
  check "client only with $off" '
    (length == 2 and all(.metadata.name == "demo-opal-client")) and
    (variable("client"; "OPAL_SERVER_URL").value == "https://external.example.org") and
    (env("client") | all(.name != "OPAL_DATA_UPDATER_ENABLED"))
  ' --set "$off" --set client.serverUrl=https://external.example.org
done
for off in client=null client.enabled=false; do
  check "server only with $off" '
    (length == 3 and resources("Deployment")[0].metadata.name == "demo-opal-server") and
    (env("server") | all(.name != "OPAL_BROADCAST_URI")) and
    (pod("server").containers[0].envFrom == [
      {secretRef:{name:"opal-server-auth"}}, {secretRef:{name:"demo-opal-env-secrets"}}
    ]) and
    (resources("Secret")[0].data.OPAL_BROADCAST_URI | @base64d == "redis://broker:6379")
  ' --set "$off" --set server.broadcastUri=redis://broker:6379
done

check "disabled components suppress dependent resources" '
  length == 0
' --set server.enabled=false --set client.enabled=false --set client.ingress.enabled=true \
  --set server.serviceAccount.create=true --set client.serviceAccount.create=true \
  --set server.policyRepoSshKey=fixture

check "external broadcast URI override and disabled database" '
  (resources("Deployment") | length == 2) and
  (env("server") | all(.name != "OPAL_BROADCAST_URI" and .name != "OPAL_PGSQL_PASSWORD")) and
  (resources("Secret")[0].data.OPAL_BROADCAST_URI | @base64d == "redis://other:6379")
' --set server.broadcastUri=redis://broker:6379 \
  --set server.extraEnv.OPAL_BROADCAST_URI=redis://other:6379

check "PostgreSQL keeps its non-root identity on partial overrides" '
  (pod("pgsql").securityContext |
    .runAsUser == 70 and .runAsGroup == 70 and .fsGroup == 1234) and
  (pod("pgsql").containers[0].securityContext |
    .runAsNonRoot and (.allowPrivilegeEscalation | not) and .capabilities.drop == ["ALL"]) and
  (variable("pgsql"; "PGDATA").value == "/var/lib/postgresql/data/pgdata")
' --set postgresql.securityContext.fsGroup=1234

check "PostgreSQL custom images never use an unrelated default digest" '
  (pod("pgsql").containers[0].image == "registry.example.org/db:custom")
' --set image.pgsql.registry=registry.example.org,image.pgsql.repository=db,image.pgsql.tag=custom
reject "image.pgsql.tag" --set image.pgsql.registry=registry.example.org

check "OpenShift defaults and explicit contexts" '
  (pod("server").securityContext.runAsUser == 1010180000) and
  (pod("client").containers[0].securityContext.runAsNonRoot == true) and
  (pod("pgsql").securityContext.fsGroup == 1234) and
  (variable("pgsql"; "PGDATA").value == "/var/lib/postgresql/data/pgdata")
' --set openshift.enabled=true --set postgresql.securityContext.fsGroup=1234

reject "client.ingress.hosts" --set client.ingress.enabled=true
reject "client.opaPort" --set client.ingress.enabled=true \
  --set 'client.ingress.hosts[0].host=client.example.org' \
  --set 'client.ingress.hosts[0].paths[0].port=7002'
reject "pathType" --set 'client.ingress.hosts[0].host=client.example.org' \
  --set 'client.ingress.hosts[0].paths[0].pathType=unknown'
reject "extraObjects" --set 'extraObjects[0].kind=ConfigMap'
reject "extraObjects" --set 'extraObjects[0]=invalid'
reject "postgresql.existingSecret" --set postgresql.extraEnv.POSTGRES_PASSWORD=ignored
reject "url" --set-json 'server.dataConfigSources.config.entries=[{"dst_path":"/users"}]'
reject "external_source_url" --set-string server.dataConfigSources.external_source_url=example.org
external=https://example.org/sources
check "external URLs omit the empty static config supplied by Helm" '
  (variable("server"; "OPAL_DATA_CONFIG_SOURCES").value | fromjson
    | . == {"external_source_url":"https://example.org/sources"}) and
  (env("client") | all(.name != "OPAL_DATA_UPDATER_ENABLED"))
' --set-string "server.dataConfigSources.external_source_url=$external"
check "a null config also selects external mode" '
  (variable("server"; "OPAL_DATA_CONFIG_SOURCES").value | fromjson
    | keys == ["external_source_url"])
' --set server.dataConfigSources.config=null \
  --set-string "server.dataConfigSources.external_source_url=$external"
check "static sources omit an empty external URL" '
  (variable("server"; "OPAL_DATA_CONFIG_SOURCES").value | fromjson
    | keys == ["config"] and (.config.entries | length == 2))
' -f test/linter/values-entries.yaml --set-string server.dataConfigSources.external_source_url=
reject "Choose either" -f test/linter/values-entries.yaml \
  --set-string "server.dataConfigSources.external_source_url=$external"

check "server data sources via environment keep client updates enabled" '
  (variable("server"; "OPAL_DATA_CONFIG_SOURCES").value | fromjson | has("external_source_url"))
  and (env("client") | all(.name != "OPAL_DATA_UPDATER_ENABLED"))
' --set server.dataConfigSources.config=null \
  --set-literal 'server.extraEnv.OPAL_DATA_CONFIG_SOURCES={"external_source_url":"https://example.org"}'

check "explicit client override for opaque Secret data sources" '
  variable("client"; "OPAL_DATA_UPDATER_ENABLED").value == "True"
' --set server.dataConfigSources.config=null --set 'server.secrets[0]=sources' \
  --set-string client.extraEnv.OPAL_DATA_UPDATER_ENABLED=True

check "custom image tags only receive an explicitly requested digest" '
  (pod("server").containers[0].image == "docker.io/permitio/opal-server:custom") and
  (pod("client").containers[0].image | endswith(":custom@sha256:" + ("a" * 64)))
' --set image.server.tag=custom,image.client.tag=custom \
  --set "image.client.digest=sha256:$(printf 'a%.0s' {1..64})"
reject "sha256" --set image.client.digest=sha256:short

for suite in authorization configmaps https ignore scheduling; do
  # shellcheck disable=SC1090 # Each named suite uses the shared render assertions in this file.
  source "test/render/$suite.sh"
done

echo "All chart render checks passed"
