{{- define "opal.externalBroadcastUri" -}}
{{- with .Values.server -}}
{{- default .broadcastUri (default dict .extraEnv).OPAL_BROADCAST_URI | default "" -}}
{{- end -}}
{{- end -}}

{{/* Keep the database, Service, Secret and server connection settings in sync. */}}
{{- define "opal.usesPostgres" -}}
{{- with .Values.server -}}
{{- if and (ne .enabled false) .broadcastPgsql (not (include "opal.externalBroadcastUri" $)) -}}
true
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "opal.postgresSecret" -}}
{{- default (include "opal.pgsqlName" .) (default dict .Values.postgresql).existingSecret -}}
{{- end -}}

{{/* Apply explicit overrides exactly once, after the generated environment. */}}
{{- define "opal.env" -}}
{{- $extra := default dict .extra -}}
{{- range $name, $value := .defaults }}
{{- if and (not (hasKey $extra $name)) (ne $value nil) (ne (toString $value) "") }}
- name: {{ $name | quote }}
  value: {{ $value | quote }}
{{- end }}
{{- end }}
{{- range $name, $value := $extra }}
- name: {{ $name | quote }}
  value: {{ $value | quote }}
{{- end }}
{{- end -}}
