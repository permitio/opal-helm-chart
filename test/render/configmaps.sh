#!/usr/bin/env bash
set -euo pipefail

check "ConfigMaps load in order before Secrets, with explicit env preserved" '
  (pod("server").containers[0].envFrom == [
    {configMapRef:{name:"shared.settings"}}, {configMapRef:{name:"server-settings"}},
    {secretRef:{name:"opal-server-auth"}}, {secretRef:{name:"demo-opal-env-secrets"}}
  ]) and
  (pod("client").containers[0].envFrom == [
    {configMapRef:{name:"shared.settings"}}, {secretRef:{name:"opal-client-auth"}}
  ]) and
  (variable("client"; "LOG_LEVEL").value == "debug") and
  (resources("ConfigMap") | map(.metadata.name) == ["shared.settings"])
' -f - <<'YAML'
server:
  configMaps: [shared.settings, server-settings]
  broadcastUri: redis://broker:6379
client:
  configMaps: [shared.settings]
  extraEnv: {LOG_LEVEL: debug}
extraObjects:
  - apiVersion: v1
    kind: ConfigMap
    metadata: {name: shared.settings}
    data: {LOG_LEVEL: info}
YAML

check "ConfigMap imports without Secrets stay scoped to each component" '
  (pod("server").containers[0].envFrom == [{configMapRef:{name:"server-env"}}]) and
  (pod("client").containers[0].envFrom == [{configMapRef:{name:"client-env"}}]) and
  (pod("pgsql").containers[0].envFrom == null)
' --set-json 'server.secrets=[]' --set-json 'client.secrets=[]' \
  --set 'server.configMaps[0]=server-env,client.configMaps[0]=client-env'

reject "configMaps" --set client.configMaps=single
reject "configMaps" --set-json 'server.configMaps=[""]'
reject "configMaps" --set-json 'client.configMaps=["bad..name"]'
reject "configMaps" --set-json 'server.configMaps=[1]'
