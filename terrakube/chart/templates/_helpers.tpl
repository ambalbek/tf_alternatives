{{/*
Base DN of the bundled OpenLDAP directory, taken from the upstream chart value so the
LDIF, the Dex connector and the OpenLDAP container always agree.
*/}}
{{- define "platform.ldapRoot" -}}
{{- .Values.terrakube.openldap.baseRoot -}}
{{- end -}}

{{/*
First "dc=" component of the base DN. OpenLDAP requires the root entry's dc attribute
to equal it (dc=terrakube,dc=local -> terrakube).
*/}}
{{- define "platform.ldapDc" -}}
{{- $first := index (splitList "," (include "platform.ldapRoot" .)) 0 -}}
{{- $first | trimPrefix "dc=" | trim -}}
{{- end -}}

{{/*
Labels for objects this umbrella chart adds.
*/}}
{{- define "platform.labels" -}}
app.kubernetes.io/name: terrakube-platform
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}
