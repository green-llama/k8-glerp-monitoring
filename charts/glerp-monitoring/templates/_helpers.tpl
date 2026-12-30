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
"glerp_issue" links. With glerpIssue.baseUrl set, every alert rule of a PrometheusRule gets a
glerp_issue annotation: a link that opens a new GLerp Issue with Issue Type, Priority (from the
rule's severity, glerpIssue.priority), Subject ("[cluster] AlertName site, node or host") and a
Description filled in. The Description holds what the alert knows, for the person or LLM working
the Issue: the summary, the details, the condition (PromQL) and the alert's labels and value.
Label values that are bare IPv4 addresses (an instance address) are left out: IP addresses
stay out of GLerp records, and the node or host label names the machine.

The chart writes the rule's cluster, alert name, severity and condition into the link when it
renders the rule: in an annotation, Prometheus's $labels holds only the query result's labels,
not the rule's own labels or its alertname. Values that Prometheus fills in when the alert fires
($labels.node, $value, ...) are HTML-escaped and URL-encoded by Prometheus.

Usage: a rule file is a define, and renders
  {{- include "glerp-monitoring.withIssueLinks" (list $ (include "<that define>" .)) }}
Without baseUrl the rules are output unchanged.
*/}}
{{- define "glerp-monitoring.withIssueLinks" -}}
{{- $root := index . 0 -}}
{{- $doc := index . 1 -}}
{{- if and $root.Values.glerpIssue.baseUrl (trim $doc) -}}
{{- $d := fromYaml $doc -}}
{{- if hasKey $d "Error" }}{{ fail (printf "glerpIssue: rule file does not parse: %s" $d.Error) }}{{ end -}}
{{- range $g := $d.spec.groups -}}
{{- range $r := $g.rules -}}
{{- if $r.alert -}}
{{- if not $r.annotations }}{{ $_ := set $r "annotations" dict }}{{ end -}}
{{- $_ := set $r.annotations "glerp_issue" (include "glerp-monitoring.issueUrl" (list $root $r)) -}}
{{- end -}}
{{- end -}}
{{- end }}
{{ toYaml $d }}
{{- else }}
{{ $doc }}
{{- end -}}
{{- end }}

{{- define "glerp-monitoring.issueUrl" -}}
{{- $root := index . 0 -}}
{{- $r := index . 1 -}}
{{- $v := $root.Values.glerpIssue -}}
{{- $l := $r.labels | default dict -}}
{{- $a := $r.annotations | default dict -}}
{{- $sev := $l.severity | default "" -}}
{{- $prio := get ($v.priority | default dict) ($sev | default "none") -}}
{{- trimSuffix "/" $v.baseUrl }}/app/issue/new?issue_type={{ urlquery $v.issueType }}
{{- with $prio }}&priority={{ urlquery . }}{{ end -}}
&subject={{ urlquery (printf "[%s] %s" ($l.cluster | default "") $r.alert) }}
{{- include "glerp-monitoring.act" "with or $labels.site $labels.schedule $labels.node $labels.host $labels.instance" }}+{{ include "glerp-monitoring.act" ". | urlquery" }}{{ include "glerp-monitoring.act" "end" -}}
&description=
{{- urlquery "<p><b>Alert:</b> " }}{{ $r.alert | html | urlquery }}
{{- urlquery "<br><b>Cluster:</b> " }}{{ $l.cluster | default "" | html | urlquery }}
{{- urlquery "<br><b>Severity:</b> " }}{{ $sev | default "none" | html | urlquery }}
{{- with $l.alert_type }}{{ urlquery "<br><b>Type:</b> " }}{{ . | html | urlquery }}{{ end }}
{{- urlquery "</p>" }}
{{- with $a.summary }}{{ urlquery "<p><b>Summary:</b> " }}{{ include "glerp-monitoring.encodeTemplateText" . }}{{ urlquery "</p>" }}{{ end }}
{{- with $a.description }}{{ urlquery "<p><b>Details:</b> " }}{{ include "glerp-monitoring.encodeTemplateText" . }}{{ urlquery "</p>" }}{{ end }}
{{- urlquery "<p><b>Condition</b> (PromQL" }}{{ with $r.for }}{{ printf ", true for %s" . | urlquery }}{{ end }}{{ urlquery "):</p><pre>" }}{{ trim (toString $r.expr) | html | urlquery }}{{ urlquery "</pre>" }}
{{- urlquery "<p><b>Labels:</b>" }}{{ include "glerp-monitoring.act" "range $k, $v := $labels" }}{{ include "glerp-monitoring.act" `if and (ne $k "__name__") (not (match "^[0-9]{1,3}([.][0-9]{1,3}){3}(:[0-9]+)?$" $v))` }}{{ urlquery "<br>" }}{{ include "glerp-monitoring.act" "$k | html | urlquery" }}{{ urlquery ": " }}{{ include "glerp-monitoring.act" "$v | html | urlquery" }}{{ include "glerp-monitoring.act" "end" }}{{ include "glerp-monitoring.act" "end" }}{{ urlquery "</p>" }}
{{- urlquery "<p><b>Value at last evaluation:</b> " }}{{ include "glerp-monitoring.act" `$value | printf "%.6g" | urlquery` }}{{ urlquery "</p>" }}
{{- end }}

{{/* A Prometheus template action: {{ <text> }}. */}}
{{- define "glerp-monitoring.act" -}}{{ printf "{{ %s }}" . }}{{- end }}

{{/*
Prometheus template text (an annotation) as a link value: the fixed text is HTML-escaped and
URL-encoded here; each action that outputs a value is HTML-escaped and URL-encoded by Prometheus.
Control actions (if, else, end, range, with, ...) and variable assignments stay as they are.
*/}}
{{- define "glerp-monitoring.encodeTemplateText" -}}
{{- $s := toString . -}}
{{- $acts := regexFindAll `(?s)\{\{.*?\}\}` $s -1 -}}
{{- $lits := regexSplit `(?s)\{\{.*?\}\}` $s -1 -}}
{{- range $i, $lit := $lits -}}
{{- $lit | html | urlquery -}}
{{- if lt $i (len $acts) -}}
{{- $in := index $acts $i | trimPrefix "{{" | trimSuffix "}}" -}}
{{- $lt := "" -}}{{- $rt := "" -}}
{{- if hasPrefix "-" $in }}{{ $lt = "-" }}{{ $in = trimPrefix "-" $in }}{{ end -}}
{{- if hasSuffix "-" $in }}{{ $rt = "-" }}{{ $in = trimSuffix "-" $in }}{{ end -}}
{{- $in = trim $in -}}
{{- if or (regexMatch `^(if|else|end|range|with|define|template|block|break|continue)\b` $in) (regexMatch `^\$[A-Za-z0-9_]*\s*:?=` $in) -}}
{{- printf "{{%s %s %s}}" $lt $in $rt -}}
{{- else -}}
{{- printf "{{%s (%s) | html | urlquery %s}}" $lt $in $rt -}}
{{- end -}}
{{- end -}}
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
