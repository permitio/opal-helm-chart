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

{{- define "opal.serverImage" -}}
{{- printf "%s/%s:%s" (default "docker.io" .Values.image.server.registry) (default "permitio/opal-server" .Values.image.server.repository) (default .Chart.AppVersion .Values.image.server.tag) }}
{{- end -}}

{{- define "opal.clientImage" -}}
{{- printf "%s/%s:%s" (default "docker.io" .Values.image.client.registry) (default "permitio/opal-client" .Values.image.client.repository) (default .Chart.AppVersion .Values.image.client.tag) }}
{{- end -}}

{{- define "opal.pgsqlImage" -}}
{{- printf "%s/%s:%s" (default "docker.io" .Values.image.pgsql.registry) (default "postgres" .Values.image.pgsql.repository) (default "alpine" .Values.image.pgsql.tag) }}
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
