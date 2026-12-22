{{/* Keep the role suffix and avoid collisions for long Helm release names. */}}
{{- define "opal.resourceName" -}}
{{- $base := .root.Release.Name -}}
{{- if ne $base .root.Chart.Name -}}
{{- $base = printf "%s-%s" $base .root.Chart.Name -}}
{{- end -}}
{{- $name := printf "%s-%s" $base .role -}}
{{- if gt (len $name) 63 -}}
{{- $length := sub 53 (len .role) | int -}}
{{- $prefix := trunc $length $base | trimSuffix "-" -}}
{{- $name = printf "%s-%s-%s" $prefix (sha256sum $base | trunc 8) .role -}}
{{- end -}}
{{- $name -}}
{{- end -}}

{{- define "opal.serverName" -}}
{{- include "opal.resourceName" (dict "root" . "role" "server") -}}
{{- end -}}

{{- define "opal.clientName" -}}
{{- include "opal.resourceName" (dict "root" . "role" "client") -}}
{{- end -}}

{{- define "opal.pgsqlName" -}}
{{- include "opal.resourceName" (dict "root" . "role" "pgsql") -}}
{{- end -}}

{{/* Pin only known defaults. Never silently run the default image for a custom tag. */}}
{{- define "opal.image" -}}
{{- $registry := default "docker.io" .settings.registry -}}
{{- $repo := default .repo .settings.repository -}}
{{- $tag := default .tag .settings.tag -}}
{{- $digest := default "" .settings.digest -}}
{{- if and (not $digest) (eq $registry "docker.io") (eq $repo .repo) (eq $tag .pinTag) -}}
{{- $digest = .digest -}}
{{- end -}}
{{- printf "%s/%s:%s" $registry $repo $tag -}}
{{- with $digest }}@{{ . }}{{ end -}}
{{- end -}}

{{- define "opal.serverImage" -}}
{{- include "opal.image" (dict "settings" .Values.image.server
      "repo" "permitio/opal-server" "tag" .Chart.AppVersion "pinTag" "0.9.9"
      "digest" "sha256:37b37f1d8862aab696105302293d0484aa14cd38038912893b483b2448ac0581") -}}
{{- end -}}

{{- define "opal.clientImage" -}}
{{- include "opal.image" (dict "settings" .Values.image.client
      "repo" "permitio/opal-client" "tag" .Chart.AppVersion "pinTag" "0.9.9"
      "digest" "sha256:7f24789d01134ee41a71e3289fe9d8dc3b901fed01977b3859321f80a4aa72e1") -}}
{{- end -}}

{{- define "opal.pgsqlImage" -}}
{{- include "opal.image" (dict "settings" .Values.image.pgsql
      "repo" "postgres" "tag" "18-alpine" "pinTag" "18-alpine"
      "digest" "sha256:8b91ad9fee480dd9c050dd82285299bd6922db2a7cf19afb00fdb936ec561ce5") -}}
{{- end -}}

{{- define "opal.envSecretsName" -}}
{{- include "opal.resourceName" (dict "root" . "role" "env-secrets") -}}
{{- end -}}

{{- define "opal.clientSelectorLabels" -}}
app.kubernetes.io/name: {{ include "opal.clientName" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
opal.ac/role: client
{{- end -}}

{{- define "opal.serverSelectorLabels" -}}
app.kubernetes.io/name: {{ include "opal.serverName" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
opal.ac/role: server
{{- end -}}

{{- define "opal.pgsqlSelectorLabels" -}}
app.kubernetes.io/name: {{ include "opal.pgsqlName" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
opal.ac/role: pgsql
{{- end -}}

{{- define "opal.clientLabels" -}}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | quote }}
{{ include "opal.clientSelectorLabels" . }}
{{- end -}}

{{- define "opal.serverLabels" -}}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | quote }}
{{ include "opal.serverSelectorLabels" . }}
{{- end -}}

{{- define "opal.pgsqlLabels" -}}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | quote }}
{{ include "opal.pgsqlSelectorLabels" . }}
{{- end -}}
