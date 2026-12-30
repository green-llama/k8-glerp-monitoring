{{/*
Return the Blackbox Exporter service address (used in Probe CRDs and scrape configs).
The service name is derived from the Helm release name + subchart alias.
*/}}
{{- define "glerp-monitoring.blackboxAddress" -}}
{{- printf "%s-blackbox-exporter.%s.svc.cluster.local:9115" .Release.Name .Values.namespace -}}
{{- end }}

{{/*
Standard labels applied to all resources in this chart.
*/}}
{{- define "glerp-monitoring.labels" -}}
app.kubernetes.io/name: glerp-monitoring
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}

{{/*
Labels required by Rancher Monitoring's Prometheus to discover PrometheusRule objects.
*/}}
{{- define "glerp-monitoring.prometheusRuleLabels" -}}
{{- toYaml .Values.prometheusRuleLabels | nindent 0 }}
{{- end }}

{{/*
Fully qualified app name (release-name or release-name-chart-name).
*/}}
{{- define "glerp-monitoring.fullname" -}}
{{- if contains .Chart.Name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{/*
Selector labels (subset of standard labels used in Deployments/Services).
*/}}
{{- define "glerp-monitoring.selectorLabels" -}}
app.kubernetes.io/name: glerp-monitoring
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
ServiceAccount name used by security scan jobs (kube-bench, ZAP).
*/}}
{{- define "glerp-monitoring.serviceAccountName" -}}
{{- printf "%s-scanner" (include "glerp-monitoring.fullname" .) }}
{{- end }}

{{/*
Prometheus Pushgateway URL for scan job metrics push.
*/}}
{{- define "glerp-monitoring.pushgatewayUrl" -}}
{{- printf "http://%s-prometheus-pushgateway.%s.svc.cluster.local:9091" .Release.Name .Release.Namespace }}
{{- end }}

{{/*
VictoriaMetrics internal URL (used by maintenance-admin and reporting).
*/}}
{{- define "glerp-monitoring.vmUrl" -}}
{{- printf "http://%s-victoriametrics.%s.svc:8428" .Release.Name .Values.namespace }}
{{- end }}

{{/*
Report server external URL (used in security dashboard links).
*/}}
{{- define "glerp-monitoring.reportUrl" -}}
{{- if .Values.reportPort }}
{{- printf "https://%s:%s" .Values.reportHostname .Values.reportPort }}
{{- else }}
{{- printf "https://%s" .Values.reportHostname }}
{{- end }}
{{- end }}

{{/*
"glerp_issue" annotation for a rule: a link that opens a new GLerp Issue with the subject
filled in ("[cluster] AlertName site"). Rendered only when glerpIssue.baseUrl is set.
Usage, as the last line of a rule's annotations block:  {{- include "glerp-monitoring.issueLink" $ }}
It adds its own newline and indentation, so when it is off it leaves no blank line behind.
*/}}
{{- define "glerp-monitoring.issueLink" -}}
{{- with include "glerp-monitoring.issueLinkText" . }}{{ . | nindent 12 }}{{ end }}
{{- end }}

{{- define "glerp-monitoring.issueLinkText" -}}
{{- with .Values.glerpIssue.baseUrl -}}
glerp_issue: '{{ trimSuffix "/" . }}/app/issue/new?issue_type={{ urlquery $.Values.glerpIssue.issueType }}&subject={{ "{{" }} printf "[%s] %s %s" $labels.cluster $labels.alertname (or $labels.site $labels.schedule $labels.node $labels.host $labels.instance "") | urlquery {{ "}}" }}'
{{- end -}}
{{- end }}

{{/*
Karma config: this cluster's Alertmanager. proxy: true sends silence requests through Karma,
so browsers never reach the Alertmanager. The glerp_issue annotation, a URL, shows as a link
on the alert itself. It is deliberately not one of Karma's annotations.actions: those go in
the alert's time menu, where nobody found it (owner, 2026-12-30).
*/}}
{{- define "glerp-monitoring.karmaConfig" -}}
alertmanager:
  interval: 30s
  servers:
    - name: glerp
      uri: {{ .Values.karma.alertmanagerUrl | quote }}
      timeout: 20s
      proxy: true
filters:
  default:
    {{- toYaml .Values.karma.defaultFilters | nindent 4 }}
{{- with .Values.karma.hiddenReceivers }}
receivers:
  strip_re:
    {{- toYaml . | nindent 4 }}
{{- end }}
labels:
  color:
    unique: [cluster]
listen:
  address: "0.0.0.0"
  port: 8080
log:
  level: info
  format: text
{{- with .Values.karma.authHeader }}
authentication:
  header:
    name: {{ . | quote }}
    value_re: "^(.+)$"
{{- end }}
{{- end }}

{{/* ExternalSecret key for a path under eso.path: <mount>/data/<path>/<name> */}}
{{- define "glerp-monitoring.vaultKey" -}}
{{- printf "%s/data/%s/%s" .ctx.Values.eso.mount .ctx.Values.eso.path .name -}}
{{- end }}

{{/*
A Password generator and a PushSecret that writes its value into Vault once (IfNotExists: an
existing value is never overwritten, so upgrades and reinstalls keep it). One Vault path per
value. Args: ctx, name (object and Vault path name), property, and the generator's length,
digits and noUpper.
*/}}
{{- define "glerp-monitoring.generatedSecret" -}}
{{- $v := .ctx.Values }}
apiVersion: generators.external-secrets.io/v1alpha1
kind: Password
metadata:
  name: {{ .ctx.Release.Name }}-gen-{{ .name }}
  namespace: {{ $v.namespace }}
  labels:
    {{- include "glerp-monitoring.labels" .ctx | nindent 4 }}
spec:
  length: {{ .length }}
  digits: {{ .digits }}
  symbols: 0
  noUpper: {{ .noUpper | default false }}
  allowRepeat: true
---
apiVersion: external-secrets.io/v1alpha1
kind: PushSecret
metadata:
  name: {{ .ctx.Release.Name }}-push-{{ .name }}
  namespace: {{ $v.namespace }}
  labels:
    {{- include "glerp-monitoring.labels" .ctx | nindent 4 }}
spec:
  refreshInterval: {{ $v.eso.refreshInterval }}
  updatePolicy: IfNotExists
  deletionPolicy: None
  secretStoreRefs:
    - {kind: ClusterSecretStore, name: {{ $v.eso.pushStore }}}
  selector:
    generatorRef:
      apiVersion: generators.external-secrets.io/v1alpha1
      kind: Password
      name: {{ .ctx.Release.Name }}-gen-{{ .name }}
  data:
    - match:
        secretKey: password
        remoteRef:
          # Path within the mount: ESO adds the mount from the store. No mount prefix here.
          remoteKey: {{ $v.eso.path }}/{{ .name }}
          property: {{ .property }}
{{- end }}
