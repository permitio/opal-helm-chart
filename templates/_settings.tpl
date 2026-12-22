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

{{/* Share one encoded password across this render, outside release metadata and user values. */}}
{{- define "opal.postgresPassword" -}}
{{- if not (hasKey . "_opalPgPassword") -}}
{{- $name := include "opal.postgresSecret" . -}}
{{- $existing := and .Release.IsUpgrade (lookup "v1" "Secret" .Release.Namespace $name) -}}
{{- if $existing -}}
{{- $owner := index (default dict $existing.metadata.annotations) "meta.helm.sh/release-name" -}}
{{- if ne $owner .Release.Name -}}
{{- fail "Unowned PostgreSQL Secret. Set postgresql.existingSecret to reuse it." -}}
{{- end -}}
{{- $password := required "PostgreSQL Secret lacks password" $existing.data.password -}}
{{- $_ := set . "_opalPgPassword" $password -}}
{{- else -}}
{{- $_ := set . "_opalPgPassword" (randAlphaNum 40 | b64enc) -}}
{{- end -}}
{{- end -}}
{{- get . "_opalPgPassword" -}}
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
{{- $sensitive := list "OPAL_AUTH_PRIVATE_KEY" "OPAL_AUTH_PRIVATE_KEY_PASSPHRASE"
    "OPAL_AUTH_MASTER_TOKEN" "OPAL_CLIENT_TOKEN" "OPAL_POLICY_REPO_SSH_KEY"
    "OPAL_POLICY_REPO_WEBHOOK_SECRET" "OPAL_POLICY_STORE_AUTH_TOKEN"
    "OPAL_POLICY_BUNDLE_SERVER_TOKEN" "OPAL_SCOPES_MISSING_SCOPE_WEBHOOK_TOKEN"
    "OPAL_SCOPES_SECRETS_KEY" "OPAL_SCOPES_SECRETS_OLD_KEYS" }}
{{- range $name, $value := $extra }}
{{- if has (upper $name) $sensitive }}
{{- if not $.role }}
{{- fail "Do not pass OPAL credentials to PostgreSQL" }}
{{- end }}
{{- fail (printf "Supply %s through %s.secrets instead of extraEnv" $name $.role) }}
{{- end }}
- name: {{ $name | quote }}
  value: {{ $value | quote }}
{{- end }}
{{- end -}}
