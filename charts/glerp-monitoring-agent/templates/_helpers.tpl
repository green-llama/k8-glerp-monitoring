{{/* Helpers for glerp-monitoring-agent. Copied from glerp-monitoring and renamed. */}}

{{/*
Standard labels applied to all resources in this chart.
*/}}
{{- define "glerp-monitoring-agent.labels" -}}
app.kubernetes.io/name: glerp-monitoring-agent
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}

{{/*
Labels required by Rancher Monitoring's Prometheus to discover PrometheusRule objects.
*/}}
{{- define "glerp-monitoring-agent.prometheusRuleLabels" -}}
{{- toYaml .Values.prometheusRuleLabels | nindent 0 }}
{{- end }}

{{/*
Expand one day field of a cron schedule (star, lists, ranges, steps) to a JSON list.
Takes: field, min, max, schedule (for the error message).
*/}}
{{- define "glerp-monitoring-agent.cronDays" -}}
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
{{- define "glerp-monitoring-agent.emailDigestTimes" -}}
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
{{- $days = include "glerp-monitoring-agent.cronDays" (dict "field" (index $f 2) "min" 1 "max" 31 "schedule" $s) | fromJsonArray -}}
{{- else -}}
{{- /* cron allows 7 as well as 0 for Sunday */ -}}
{{- $max := ternary 6 7 (contains "*" $dow) -}}
{{- $raw := include "glerp-monitoring-agent.cronDays" (dict "field" $dow "min" 0 "max" $max "schedule" $s) | fromJsonArray -}}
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
  {{- include "glerp-monitoring-agent.withIssueLinks" (list $ (include "<that define>" .)) }}
Without baseUrl the rules are output unchanged.
*/}}
{{- define "glerp-monitoring-agent.withIssueLinks" -}}
{{- $root := index . 0 -}}
{{- $doc := index . 1 -}}
{{- if and $root.Values.glerpIssue.baseUrl (trim $doc) -}}
{{- $d := fromYaml $doc -}}
{{- if hasKey $d "Error" }}{{ fail (printf "glerpIssue: rule file does not parse: %s" $d.Error) }}{{ end -}}
{{- range $g := $d.spec.groups -}}
{{- range $r := $g.rules -}}
{{- if $r.alert -}}
{{- if not $r.annotations }}{{ $_ := set $r "annotations" dict }}{{ end -}}
{{- $_ := set $r.annotations "glerp_issue" (include "glerp-monitoring-agent.issueUrl" (list $root $r)) -}}
{{- end -}}
{{- end -}}
{{- end }}
{{ toYaml $d }}
{{- else }}
{{ $doc }}
{{- end -}}
{{- end }}

{{- define "glerp-monitoring-agent.issueUrl" -}}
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
{{- include "glerp-monitoring-agent.act" "with or $labels.site $labels.schedule $labels.node $labels.host $labels.instance" }}+{{ include "glerp-monitoring-agent.act" ". | urlquery" }}{{ include "glerp-monitoring-agent.act" "end" -}}
&description=
{{- urlquery "<p><b>Alert:</b> " }}{{ $r.alert | html | urlquery }}
{{- urlquery "<br><b>Cluster:</b> " }}{{ $l.cluster | default "" | html | urlquery }}
{{- urlquery "<br><b>Severity:</b> " }}{{ $sev | default "none" | html | urlquery }}
{{- with $l.alert_type }}{{ urlquery "<br><b>Type:</b> " }}{{ . | html | urlquery }}{{ end }}
{{- urlquery "</p>" }}
{{- with $a.summary }}{{ urlquery "<p><b>Summary:</b> " }}{{ include "glerp-monitoring-agent.encodeTemplateText" . }}{{ urlquery "</p>" }}{{ end }}
{{- with $a.description }}{{ urlquery "<p><b>Details:</b> " }}{{ include "glerp-monitoring-agent.encodeTemplateText" . }}{{ urlquery "</p>" }}{{ end }}
{{- urlquery "<p><b>Condition</b> (PromQL" }}{{ with $r.for }}{{ printf ", true for %s" . | urlquery }}{{ end }}{{ urlquery "):</p><pre>" }}{{ trim (toString $r.expr) | html | urlquery }}{{ urlquery "</pre>" }}
{{- urlquery "<p><b>Labels:</b>" }}{{ include "glerp-monitoring-agent.act" "range $k, $v := $labels" }}{{ include "glerp-monitoring-agent.act" `if and (ne $k "__name__") (not (match "^[0-9]{1,3}([.][0-9]{1,3}){3}(:[0-9]+)?$" $v))` }}{{ urlquery "<br>" }}{{ include "glerp-monitoring-agent.act" "$k | html | urlquery" }}{{ urlquery ": " }}{{ include "glerp-monitoring-agent.act" "$v | html | urlquery" }}{{ include "glerp-monitoring-agent.act" "end" }}{{ include "glerp-monitoring-agent.act" "end" }}{{ urlquery "</p>" }}
{{- urlquery "<p><b>Value at last evaluation:</b> " }}{{ include "glerp-monitoring-agent.act" `$value | printf "%.6g" | urlquery` }}{{ urlquery "</p>" }}
{{- end }}

{{/* A Prometheus template action: {{ <text> }}. */}}
{{- define "glerp-monitoring-agent.act" -}}{{ printf "{{ %s }}" . }}{{- end }}

{{/*
Prometheus template text (an annotation) as a link value: the fixed text is HTML-escaped and
URL-encoded here; each action that outputs a value is HTML-escaped and URL-encoded by Prometheus.
Control actions (if, else, end, range, with, ...) and variable assignments stay as they are.
*/}}
{{- define "glerp-monitoring-agent.encodeTemplateText" -}}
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
Vector config. Field names written here are the ones the log alert rules
(vmalert-logs.yaml) and docs/logging.md search on: log_source, cluster, host,
namespace, pod, container; audit events keep their own fields (verb, user.username,
objectRef.resource, objectRef.namespace, objectRef.name, responseStatus.code, sourceIPs).
*/}}
{{- define "glerp-monitoring-agent.vectorConfig" -}}
{{- $v := .Values.vector -}}
{{- /* generalUrl may be empty: a sender that ships only its audit and sign-in logs. */ -}}
{{- $general := $v.sink.generalUrl -}}
{{- $audit := required "vector.sink.auditUrl is required: the vlogs-audit store (on dev and production, glerp-monitoring's in-cluster http://glerp-monitoring-vlogs-audit.glerp-monitoring.svc:9428)" $v.sink.auditUrl -}}
data_dir: /vector-data
{{- if $v.sink.basicAuthSecret }}
# Ingest credentials: the Secret's keys mounted as files (Vector 0.64 does not expand ${VAR}).
secret:
  vlogs:
    type: directory
    path: /etc/vector-secret
{{- end }}
{{- /* Namespaces whose pods are watched: those it keeps, plus cattle-system for Rancher's audit
sidecar. A sender with no general store watches cattle-system alone. */ -}}
{{- $watched := list "cattle-system" -}}
{{- if $general }}{{ $watched = uniq (concat $v.namespaces (list "cattle-system")) }}{{ end }}
sources:
  src_k8s:
    type: kubernetes_logs   # node name: VECTOR_SELF_NODE_NAME (the source's default)
    # Only pods in these namespaces: other namespaces' log files (client applications) are
    # never opened, rather than read and dropped. It also keeps the first start, which reads
    # every existing log of the watched pods, within the memory limit.
    extra_namespace_label_selector: {{ printf "kubernetes.io/metadata.name in (%s)" (join "," $watched) | quote }}
    # Copy onto each line only the pod fields k8s_shape stores (namespace, pod, container, node).
    # By default Vector also copies the node's labels and the namespace's and pod's labels and
    # annotations, and holds those copies in its buffers until k8s_shape deletes them: on dev's
    # GPU node (110 labels) that filled 1Gi within seconds of the first start (2026-12-25).
    pod_annotation_fields:
      pod_uid: ""
      pod_ip: ""
      pod_ips: ""
      pod_labels: ""
      pod_annotations: ""
      pod_owner: ""
      container_id: ""
      container_image: ""
      container_image_id: ""
    namespace_annotation_fields: {namespace_labels: "", namespace_annotations: ""}
    node_annotation_fields: {node_labels: ""}
    # The runtime splits lines over 16 KiB into partial chunks, and Vector joins them in memory,
    # by default with no limit. Longer lines are cut at the cap with a "..TRUNCATED" suffix.
    max_merged_line_bytes: {{ int .Values.vector.maxLineBytes }}
    max_merged_line_action: truncate
  {{- if $v.auditLog.enabled }}
  src_audit:
    type: file
    include: [{{ $v.auditLog.path | quote }}]
    read_from: beginning
  {{- end }}
  {{- if $v.heartbeatSeconds }}
  # One event per host every heartbeatSeconds, so the receiving cluster can tell a quiet
  # sender from one whose logs stopped arriving (glerp-monitoring's LogSenderSilent).
  src_heartbeat:
    type: demo_logs
    format: shuffle
    lines: ["vector heartbeat"]
    interval: {{ $v.heartbeatSeconds }}
  {{- end }}
  {{- if $v.journald.enabled }}
  src_auth:
    type: journald
    include_matches:
      SYSLOG_FACILITY: {{ toJson (toStrings $v.journald.facilities) }}
  {{- end }}
transforms:
  {{- if $general }}
  # System namespaces only, minus containers that log nothing worth keeping
  # (vector.excludeContainers, e.g. Rancher's pushprox-client: a line per scrape), and minus
  # the info and debug lines of vector.warningsOnlyContainers.
  k8s_system:
    type: filter
    inputs: [src_k8s]
    condition:
      type: vrl
      source: |
        ns = .kubernetes.pod_namespace
        c = .kubernetes.container_name
        keep = includes({{ toJson $v.namespaces }}, ns) && !includes({{ toJson ($v.excludeContainers | default list) }}, c) && !(ns == "cattle-system" && c == "rancher-audit-log") && !(c == "maintenance-admin" && starts_with(string(.message) ?? "", "{\"event\":\"maintenance-window\""))
        if keep && includes({{ toJson ($v.warningsOnlyContainers | default list) }}, c) {
          # logrus, slog and logfmt (level=info), JSON ("level":"info"), klog (I1225 ...)
          keep = !match(string(.message) ?? "", r'(?i)^I\d{4} |\blevel="?(info|debug|trace)\b|"level"\s*:\s*"(info|debug|trace)"')
        }
        keep
  {{- end }}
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
  # Maintenance Admin (glerp-monitoring) prints one JSON line per maintenance window created or
  # deleted. Those lines go to the audit store, a record of who scheduled or removed which
  # window outside Grafana's database; its other lines stay with the pod logs.
  maint_src:
    type: filter
    inputs: [src_k8s]
    condition: '.kubernetes.container_name == "maintenance-admin" && starts_with(string(.message) ?? "", "{\"event\":\"maintenance-window\"")'
  maint_shape:
    type: remap
    inputs: [maint_src]
    source: |
      node = .kubernetes.pod_node_name
      ts = .timestamp
      ev, err = parse_json(.message)
      if err != null || !is_object(ev) { abort }
      . = {}
      for_each(["action", "user", "site", "start", "end", "reason", "window_reason", "silence_id", "annotation_id", "result", "errors"]) -> |_i, k| {
        val = get(ev, [k]) ?? null
        if val != null { . = set!(., [k], val) }
      }
      .log_source = "maintenance-window"
      .cluster = {{ .Values.cluster.name | quote }}
      .host = node
      .timestamp = ts
      .message = join([string(.action) ?? "?", "maintenance window", string(.site) ?? "?", join([string(.start) ?? "?", string(.end) ?? "?"], ".."), "by", string(.user) ?? "?", "-", string(.reason) ?? ""], " ")
  {{- if $general }}
  k8s_shape:
    type: remap
    inputs: [k8s_system]
    source: |
      .log_source = "k8s"
      .cluster = {{ .Values.cluster.name | quote }}
      # Terminal colour codes (Traefik writes them) would split words such as ERR in searches.
      .message = strip_ansi_escape_codes(string(.message) ?? "")
      .namespace = .kubernetes.pod_namespace
      .pod = .kubernetes.pod_name
      .container = .kubernetes.container_name
      .host = .kubernetes.pod_node_name
      del(.kubernetes)
      del(.file)
      del(.source_type)
  {{- end }}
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
      # Who is a person. Every event gets .person (true or false), and a person's events get
      # .actor, the person's name; the log alert SecretsOrPermissionsChangedByPerson reads
      # both. A person is:
      # - an account not named system:*, or any request made for a person (impersonation,
      #   as Rancher does);
      # - the node admin (system:admin, group system:masters: `sudo kubectl` on a server
      #   node), except the API server's and RKE2's own identities in that group;
      # - a service-account token not bound to a pod (a token in someone's kubeconfig), and
      #   Rancher's per-user accounts (cattle-impersonation-system:cattle-impersonation-<user>:
      #   how Rancher acts for a person on a downstream cluster);
      # - an account in vector.auditLog.keepAccounts (on Harvester, its own API's account,
      #   which makes the changes asked for in Harvester's UI);
      # but never, when acting for itself, a service account in kube-system (the
      # controller-manager's per-controller accounts and the network plugin's host token aren't
      # bound to a pod either; nobody uses a kube-system account as a personal token) or an
      # account in vector.auditLog.notPeople (Rancher's own cattle account).
      user = string(.user.username) ?? ""
      masters = includes(array(.user.groups) ?? [], "system:masters") && !includes(["system:apiserver", "system:rke2-supervisor", "system:k3s-supervisor"], user)
      podToken = exists(.user.extra."authentication.kubernetes.io/pod-name")
      rancherUser = starts_with(user, "system:serviceaccount:cattle-impersonation-system:cattle-impersonation-")
      keep = includes({{ toJson (toStrings ($v.auditLog.keepAccounts | default list)) }}, user)
      notPerson = (starts_with(user, "system:serviceaccount:kube-system:") || includes({{ toJson (toStrings ($v.auditLog.notPeople | default list)) }}, user)) && !exists(.impersonatedUser)
      person = !notPerson && (!starts_with(user, "system:") || exists(.impersonatedUser) || user == "system:admin" || masters || rancherUser || keep || (starts_with(user, "system:serviceaccount:") && !podToken))
      .person = person
      if person {
        actor = user
        if exists(.impersonatedUser) {
          actor = string(.impersonatedUser.username) ?? "?"
        } else if rancherUser {
          actor = replace(user, "system:serviceaccount:cattle-impersonation-system:cattle-impersonation-", "")
        }
        .actor = actor
      }
      {{- if not $v.auditLog.keepSystemAccounts }}
      # People only (vector.auditLog.keepSystemAccounts false): drop what controllers and
      # nodes do on their own behalf; keep people and any refused request (401, 403).
      code = int(.responseStatus.code) ?? 0
      if !person && code != 401 && code != 403 { abort }
      {{- end }}
      .log_source = "k8s-audit"
      .cluster = {{ .Values.cluster.name | quote }}
      .host = get_env_var("VECTOR_SELF_NODE_NAME") ?? "unknown"
      .timestamp = .requestReceivedTimestamp
      ns = string(.objectRef.namespace) ?? ""
      name = string(.objectRef.name) ?? ""
      who = string(.user.username) ?? "?"
      if exists(.impersonatedUser) { who = (string(.impersonatedUser.username) ?? "?") + " via " + who }
      if starts_with(who, "system:serviceaccount:cattle-impersonation-system:cattle-impersonation-") {
        who = replace(who, "system:serviceaccount:cattle-impersonation-system:cattle-impersonation-", "") + " via Rancher"
      }
      .message = join([string(.verb) ?? "?", string(.objectRef.resource) ?? "?", ns + "/" + name, "by", who], " ")
  {{- end }}
  {{- if $v.heartbeatSeconds }}
  heartbeat_shape:
    type: remap
    inputs: [src_heartbeat]
    source: |
      . = {
        "message": "vector heartbeat",
        "timestamp": now(),
        "host": get_env_var("VECTOR_SELF_NODE_NAME") ?? "unknown",
        "log_source": "heartbeat",
        "cluster": {{ .Values.cluster.name | quote }}
      }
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
  {{- if $general }}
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
    {{- include "glerp-monitoring-agent.vectorSinkCommon" . | nindent 4 }}
  {{- end }}
  to_audit:
    type: elasticsearch
    inputs: [rancher_audit_shape, maint_shape{{ if $v.auditLog.enabled }}, audit_shape{{ end }}{{ if $v.journald.enabled }}, auth_shape{{ end }}{{ if $v.heartbeatSeconds }}, heartbeat_shape{{ end }}]
    endpoints: [{{ printf "%s/insert/elasticsearch/" (trimSuffix "/" $audit) | quote }}]
    api_version: v8
    compression: gzip
    healthcheck: {enabled: false}
    query:
      _msg_field: message
      _time_field: timestamp
      _stream_fields: log_source,cluster,host
    {{- include "glerp-monitoring-agent.vectorSinkCommon" . | nindent 4 }}
{{- end }}

{{- define "glerp-monitoring-agent.vectorSinkCommon" -}}
{{- if .Values.vector.sink.basicAuthSecret }}
auth:
  strategy: basic
  user: SECRET[vlogs.username]
  password: SECRET[vlogs.password]
{{- end }}
# One request per batch period: fewer requests, and fewer password checks on an intake route.
batch:
  timeout_secs: {{ .Values.vector.batchSeconds }}
# Keep logs on the node's disk while the store is unreachable (cluster restart, network).
buffer:
  type: disk
  max_size: {{ int64 .Values.vector.bufferBytes }}
  when_full: block
# After 5 failed requests Vector stops sending and retries after waits that double, by default
# up to an hour each, logging nothing meanwhile. On production (2026-12-26) one node sent nothing
# for 68 minutes after the store was back. Capped at 10 s, sending resumes within 10 s.
distribution:
  retry_max_duration_secs: 10
{{- end }}

{{/* ExternalSecret key for a path under eso.path: <mount>/data/<path>/<name> */}}
{{- define "glerp-monitoring-agent.vaultKey" -}}
{{- printf "%s/data/%s/%s" .ctx.Values.eso.mount .ctx.Values.eso.path .name -}}
{{- end }}

{{/* Email receiver fields shared by the digest and alert receivers. */}}
{{- define "glerp-monitoring-agent.emailCommon" -}}
to: {{ .e.to | quote }}
from: {{ .e.from | quote }}
smarthost: {{ .e.smarthost | quote }}
authUsername: {{ .e.authUsername | quote }}
authPassword: {name: glerp-alerting-smtp, key: password}
requireTLS: {{ .e.requireTLS }}
{{- end }}
