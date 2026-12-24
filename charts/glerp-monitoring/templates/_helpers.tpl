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
Expand one day field of a cron schedule (star, lists, ranges, steps) to a JSON list.
Takes: field, min, max, schedule (for the error message).
*/}}
{{- define "glerp-monitoring.cronDays" -}}
{{- $ctx := . -}}
{{- $days := dict -}}
{{- range $item := splitList "," .field -}}
{{- if not (regexMatch "^(\\*|[0-9]+(-[0-9]+)?)(/[1-9][0-9]*)?$" $item) -}}
{{- fail (printf "emailDigest.schedule %q: can't read %q. Use numbers, lists (1,4), ranges (1-5) or steps (*/3)" $ctx.schedule $item) -}}
{{- end -}}
{{- $parts := splitList "/" $item -}}
{{- $range := splitList "-" (first $parts) -}}
{{- $from := $ctx.min -}}
{{- $to := $ctx.max -}}
{{- if ne (first $parts) "*" -}}
{{- $from = atoi (first $range) -}}
{{- $to = ternary $ctx.max (atoi (last $range)) (and (eq (len $range) 1) (eq (len $parts) 2)) -}}
{{- end -}}
{{- if or (lt (int $from) (int $ctx.min)) (gt (int $to) (int $ctx.max)) (gt (int $from) (int $to)) -}}
{{- fail (printf "emailDigest.schedule %q: %q is out of range" $ctx.schedule $item) -}}
{{- end -}}
{{- $step := ternary (atoi (last $parts)) 1 (eq (len $parts) 2) -}}
{{- range $d := untilStep (int $from) (int (add $to 1)) (int $step) -}}
{{- $_ := set $days (printf "%02d" $d) $d -}}
{{- end -}}
{{- end -}}
{{- $out := list -}}
{{- range $k := keys $days | sortAlpha -}}{{- $out = append $out (get $days $k) -}}{{- end -}}
{{- toJson $out -}}
{{- end }}

{{/*
Turn emailDigest.schedule (cron, UTC) into what Alertmanager understands. Returns YAML:
start, end (30 minutes later), weekdays, monthDays, and maxGapDays (longest wait between emails).
*/}}
{{- define "glerp-monitoring.emailDigestTimes" -}}
{{- $s := .Values.emailDigest.schedule -}}
{{- $f := regexSplit "\\s+" (trim $s) -1 -}}
{{- if ne (len $f) 5 -}}
{{- fail (printf "emailDigest.schedule %q must have 5 fields: minute hour day month weekday" $s) -}}
{{- end -}}
{{- if not (and (regexMatch "^[0-5]?[0-9]$" (index $f 0)) (regexMatch "^([01]?[0-9]|2[0-3])$" (index $f 1))) -}}
{{- fail (printf "emailDigest.schedule %q: minute and hour must each be one number, e.g. \"0 14 * * *\"" $s) -}}
{{- end -}}
{{- $start := add (mul (atoi (index $f 1)) 60) (atoi (index $f 0)) -}}
{{- if gt $start 1410 -}}
{{- fail (printf "emailDigest.schedule %q: the time must be 23:30 UTC or earlier" $s) -}}
{{- end -}}
{{- if ne (index $f 3) "*" -}}
{{- fail (printf "emailDigest.schedule %q: the month field must be *" $s) -}}
{{- end -}}
{{- if and (ne (index $f 2) "*") (ne (index $f 4) "*") -}}
{{- fail (printf "emailDigest.schedule %q: set the day of the month or the weekday, not both" $s) -}}
{{- end -}}
{{- $end := add $start 30 -}}
{{- $names := list "sunday" "monday" "tuesday" "wednesday" "thursday" "friday" "saturday" -}}
{{- $dow := lower (index $f 4) -}}
{{- range $i, $n := $names -}}{{- $dow = replace (trunc 3 $n) (toString $i) $dow -}}{{- end -}}
{{- $byMonth := ne (index $f 2) "*" -}}
{{- $days := list -}}
{{- $cycle := 7 -}}
{{- if $byMonth -}}
{{- $cycle = 31 -}}
{{- $days = include "glerp-monitoring.cronDays" (dict "field" (index $f 2) "min" 1 "max" 31 "schedule" $s) | fromJsonArray -}}
{{- else -}}
{{- /* cron allows 7 as well as 0 for Sunday */ -}}
{{- $max := ternary 6 7 (contains "*" $dow) -}}
{{- $raw := include "glerp-monitoring.cronDays" (dict "field" $dow "min" 0 "max" $max "schedule" $s) | fromJsonArray -}}
{{- range $d := until 7 -}}
{{- range $r := $raw -}}{{- if eq (mod (int $r) 7) (int64 $d) -}}{{- $days = append $days $d -}}{{- end -}}{{- end -}}
{{- end -}}
{{- $days = uniq $days -}}
{{- end -}}
{{- $gap := sub (add (int (first $days)) $cycle) (int (last $days)) -}}
{{- $prev := int (first $days) -}}
{{- range $d := $days -}}{{- $gap = max $gap (sub (int $d) $prev) -}}{{- $prev = int $d -}}{{- end -}}
start: {{ printf "%02d:%02d" (div $start 60) (mod $start 60) | quote }}
end: {{ printf "%02d:%02d" (div $end 60) (mod $end 60) | quote }}
maxGapDays: {{ $gap }}
{{- if lt (len $days) $cycle }}
{{- if $byMonth }}
monthDays: [{{ range $i, $d := $days }}{{ if $i }}, {{ end }}{{ int $d }}{{ end }}]
{{- else }}
weekdays: [{{ range $i, $d := $days }}{{ if $i }}, {{ end }}{{ index $names (int $d) }}{{ end }}]
{{- end }}
{{- end }}
{{- end }}

{{/*
Karma config (karma.yaml), rendered from karma.* values. Used when no existingConfigSecret.
proxy: true sends silence requests through Karma, so browsers never need to reach an
Alertmanager directly. The glerp_issue annotation shows as an action link on each alert.
*/}}
{{- define "glerp-monitoring.karmaConfig" -}}
alertmanager:
  interval: 30s
  servers:
    {{- range .Values.karma.alertmanagers }}
    - name: {{ .name | quote }}
      uri: {{ .uri | quote }}
      timeout: 20s
      {{- if .readonly }}
      readonly: true          # Karma refuses proxy + readonly together; readonly needs no proxy
      {{- else }}
      proxy: true
      {{- end }}
    {{- end }}
annotations:
  actions: [glerp_issue]
filters:
  default:
    {{- toYaml .Values.karma.defaultFilters | nindent 4 }}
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
glerp_issue: '{{ trimSuffix "/" . }}/app/issue/new?issue_type={{ urlquery $.Values.glerpIssue.issueType }}&subject={{ "{{" }} printf "[{{ $.Values.cluster.name }}] %s %s" $labels.alertname (or $labels.site $labels.schedule $labels.node $labels.instance "") | urlquery {{ "}}" }}'
{{- end -}}
{{- end }}

{{/*
Vector config. Field names written here are the ones the log alert rules
(vmalert-logs.yaml) and docs/logging.md search on: log_source, cluster, host,
namespace, pod, container; audit events keep their own fields (verb, user.username,
objectRef.resource, objectRef.namespace, objectRef.name, responseStatus.code, sourceIPs).
*/}}
{{- define "glerp-monitoring.vectorConfig" -}}
{{- $v := .Values.vector -}}
{{- $general := $v.sink.generalUrl | default (printf "http://%s-vlogs.%s.svc:9428" .Release.Name .Values.namespace) -}}
{{- $audit := $v.sink.auditUrl | default (printf "http://%s-vlogs-audit.%s.svc:9428" .Release.Name .Values.namespace) -}}
data_dir: /vector-data
{{- if $v.sink.basicAuthSecret }}
# Ingest credentials: the Secret's keys mounted as files (Vector 0.64 does not expand ${VAR}).
secret:
  vlogs:
    type: directory
    path: /etc/vector-secret
{{- end }}
sources:
  src_k8s:
    type: kubernetes_logs   # node name: VECTOR_SELF_NODE_NAME (the source's default)
  {{- if $v.auditLog.enabled }}
  src_audit:
    type: file
    include: [{{ $v.auditLog.path | quote }}]
    read_from: beginning
  {{- end }}
  {{- if $v.journald.enabled }}
  src_auth:
    type: journald
    include_matches:
      SYSLOG_IDENTIFIER: {{ toJson $v.journald.identifiers }}
  {{- end }}
transforms:
  k8s_system:
    type: filter
    inputs: [src_k8s]
    condition: 'includes({{ toJson $v.namespaces }}, .kubernetes.pod_namespace) && !(.kubernetes.pod_namespace == "cattle-system" && .kubernetes.container_name == "rancher-audit-log")'
  # Rancher's own API audit log: the rancher-audit-log sidecar prints it to stdout. It goes
  # to the audit store, not with the other pod logs.
  rancher_audit_src:
    type: filter
    inputs: [src_k8s]
    condition: '.kubernetes.pod_namespace == "cattle-system" && .kubernetes.container_name == "rancher-audit-log"'
  rancher_audit_shape:
    type: remap
    inputs: [rancher_audit_src]
    source: |
      node = .kubernetes.pod_node_name
      ts = .timestamp
      ev, err = parse_json(.message)
      if err != null || !is_object(ev) { abort }
      # Allow-list: keep named metadata fields only. Bodies and headers (whatever the
      # Rancher version calls them) never reach the store.
      . = {}
      for_each(["auditID", "requestURI", "sourceIPs", "remoteAddr", "user", "verb", "method", "stage", "responseCode", "requestTimestamp", "responseTimestamp", "stageTimestamp"]) -> |_i, k| {
        val = get(ev, [k]) ?? null
        if val != null { . = set!(., [k], val) }
      }
      .log_source = "rancher-audit"
      .cluster = {{ .Values.cluster.name | quote }}
      .host = node
      .timestamp = .requestTimestamp || .stageTimestamp || ts
      who = string(.user.name) ?? string(.user.username) ?? "?"
      what = string(.verb) ?? string(.method) ?? "?"
      .message = join([what, string(.requestURI) ?? "?", "by", who], " ")
  k8s_shape:
    type: remap
    inputs: [k8s_system]
    source: |
      .log_source = "k8s"
      .cluster = {{ .Values.cluster.name | quote }}
      .namespace = .kubernetes.pod_namespace
      .pod = .kubernetes.pod_name
      .container = .kubernetes.container_name
      .host = .kubernetes.pod_node_name
      del(.kubernetes)
      del(.file)
      del(.source_type)
  {{- if $v.auditLog.enabled }}
  audit_shape:
    type: remap
    inputs: [src_audit]
    source: |
      ev, err = parse_json(.message)
      if err != null || !is_object(ev) { abort }
      # Metadata only, always: never store request or response bodies (they can hold
      # Secret values or client data). SOC 2 G-10 Part 1.
      ev = remove!(ev, ["requestObject"])
      ev = remove!(ev, ["responseObject"])
      . = ev
      .log_source = "k8s-audit"
      .cluster = {{ .Values.cluster.name | quote }}
      .host = get_env_var("VECTOR_SELF_NODE_NAME") ?? "unknown"
      .timestamp = .requestReceivedTimestamp
      ns = string(.objectRef.namespace) ?? ""
      name = string(.objectRef.name) ?? ""
      .message = join([string(.verb) ?? "?", string(.objectRef.resource) ?? "?", ns + "/" + name, "by", string(.user.username) ?? "?"], " ")
  {{- end }}
  {{- if $v.journald.enabled }}
  auth_shape:
    type: remap
    inputs: [src_auth]
    source: |
      . = {
        "message": .message,
        "timestamp": .timestamp,
        "host": .host,
        "program": .SYSLOG_IDENTIFIER,
        "log_source": "auth",
        "cluster": {{ .Values.cluster.name | quote }}
      }
  {{- end }}
sinks:
  to_general:
    type: elasticsearch
    inputs: [k8s_shape]
    endpoints: [{{ printf "%s/insert/elasticsearch/" (trimSuffix "/" $general) | quote }}]
    api_version: v8
    compression: gzip
    healthcheck: {enabled: false}
    query:
      _msg_field: message
      _time_field: timestamp
      _stream_fields: log_source,cluster,namespace,container
    {{- include "glerp-monitoring.vectorSinkCommon" . | nindent 4 }}
  to_audit:
    type: elasticsearch
    inputs: [rancher_audit_shape{{ if $v.auditLog.enabled }}, audit_shape{{ end }}{{ if $v.journald.enabled }}, auth_shape{{ end }}]
    endpoints: [{{ printf "%s/insert/elasticsearch/" (trimSuffix "/" $audit) | quote }}]
    api_version: v8
    compression: gzip
    healthcheck: {enabled: false}
    query:
      _msg_field: message
      _time_field: timestamp
      _stream_fields: log_source,cluster,host
    {{- include "glerp-monitoring.vectorSinkCommon" . | nindent 4 }}
{{- end }}

{{- define "glerp-monitoring.vectorSinkCommon" -}}
{{- if .Values.vector.sink.basicAuthSecret }}
auth:
  strategy: basic
  user: SECRET[vlogs.username]
  password: SECRET[vlogs.password]
{{- end }}
# Keep logs on the node's disk while the store is unreachable (cluster restart, network).
buffer:
  type: disk
  max_size: {{ .Values.vector.bufferBytes }}
  when_full: block
{{- end }}
