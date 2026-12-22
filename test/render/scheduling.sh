#!/usr/bin/env bash
set -euo pipefail

check "independent server and client scheduling on tainted nodes" '
  (pod("server") |
    .nodeSelector == {pool:"policy"} and
    .tolerations == [{key:"dc", operator:"Equal", value:"toto", effect:"NoSchedule"}] and
    (.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0] |
      .topologyKey == "kubernetes.io/hostname" and
      .labelSelector.matchLabels["opal.ac/role"] == "server")) and
  (pod("client") |
    .nodeSelector == {pool:"apps"} and
    .tolerations == [
      {key:"maintenance", operator:"Exists", effect:"NoExecute", tolerationSeconds:60}
    ] and
    (.affinity.podAffinity.preferredDuringSchedulingIgnoredDuringExecution[0] |
      .weight == 80 and .podAffinityTerm.topologyKey == "topology.kubernetes.io/zone")) and
  (pod("pgsql") | (has("nodeSelector") or has("tolerations") or has("affinity")) | not)
' -f - <<'YAML'
server:
  nodeSelector: {pool: policy}
  tolerations:
    - {key: dc, operator: Equal, value: toto, effect: NoSchedule}
  affinity:
    podAntiAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        - topologyKey: kubernetes.io/hostname
          labelSelector:
            matchLabels: {opal.ac/role: server}
client:
  nodeSelector: {pool: apps}
  tolerations:
    - {key: maintenance, operator: Exists, effect: NoExecute, tolerationSeconds: 60}
  affinity:
    podAffinity:
      preferredDuringSchedulingIgnoredDuringExecution:
        - weight: 80
          podAffinityTerm:
            topologyKey: topology.kubernetes.io/zone
            labelSelector:
              matchLabels: {opal.ac/role: server}
YAML

reject "tolerations" --set 'server.tolerations[0]=invalid'
reject "tolerations" --set 'client.tolerations[0]=invalid'
