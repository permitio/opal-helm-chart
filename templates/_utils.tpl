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
{{- $defaultRegistry := default "docker.io" .registry -}}
{{- $registry := default $defaultRegistry .settings.registry -}}
{{- $repo := default .repo .settings.repository -}}
{{- $tag := default .tag .settings.tag -}}
{{- $digest := default "" .settings.digest -}}
{{- if and (not $digest) (eq $registry $defaultRegistry) (eq $repo .repo) (eq $tag .pinTag) -}}
{{- $digest = .digest -}}
{{- end -}}
{{- if not (or $tag $digest) -}}
{{- fail "Set image.pgsql.tag or image.pgsql.digest for a custom PostgreSQL image" -}}
{{- end -}}
{{- printf "%s/%s" $registry $repo -}}
{{- with $tag }}:{{ . }}{{ end -}}
{{- with $digest }}@{{ . }}{{ end -}}
{{- end -}}

{{- define "opal.serverImage" -}}
{{- include "opal.image" (dict "settings" .Values.image.server
      "repo" "permitio/opal-server" "tag" .Chart.AppVersion "pinTag" "0.10.0"
      "digest" "sha256:277553622adf3c5667242d0bff4d0f2a5a3bbc4d7723dbae541538d78df1e7bb") -}}
{{- end -}}

{{- define "opal.clientImage" -}}
{{- include "opal.image" (dict "settings" .Values.image.client
      "repo" "permitio/opal-client" "tag" .Chart.AppVersion "pinTag" "0.10.0"
      "digest" "sha256:7d3f9db964c65d2f98ee4c4feb4a4ccf71db053a57345273500ca0254fbaa90e") -}}
{{- end -}}

{{- define "opal.pgsqlImage" -}}
{{- include "opal.image" (dict "settings" .Values.image.pgsql
      "registry" "cgr.dev" "repo" "chainguard/postgres" "tag" "" "pinTag" ""
      "digest" "sha256:13dc3a5799fa62fd6d173262285a15f01a7981a1a4813a31e1f19e1d5d589860") -}}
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
