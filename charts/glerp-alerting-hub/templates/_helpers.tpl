{{/* Helpers for glerp-alerting-hub. Copied from glerp-monitoring and renamed. */}}

{{/*
Standard labels applied to all resources in this chart.
*/}}
{{- define "glerp-alerting-hub.labels" -}}
app.kubernetes.io/name: glerp-alerting-hub
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}

{{/*
Labels required by Rancher Monitoring's Prometheus to discover PrometheusRule objects.
*/}}
{{- define "glerp-alerting-hub.prometheusRuleLabels" -}}
{{- toYaml .Values.prometheusRuleLabels | nindent 0 }}
{{- end }}

{{/*
Expand one day field of a cron schedule (star, lists, ranges, steps) to a JSON list.
Takes: field, min, max, schedule (for the error message).
*/}}
{{- define "glerp-alerting-hub.cronDays" -}}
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
{{- define "glerp-alerting-hub.emailDigestTimes" -}}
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
{{- $days = include "glerp-alerting-hub.cronDays" (dict "field" (index $f 2) "min" 1 "max" 31 "schedule" $s) | fromJsonArray -}}
{{- else -}}
{{- /* cron allows 7 as well as 0 for Sunday */ -}}
{{- $max := ternary 6 7 (contains "*" $dow) -}}
{{- $raw := include "glerp-alerting-hub.cronDays" (dict "field" $dow "min" 0 "max" $max "schedule" $s) | fromJsonArray -}}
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
"glerp_issue" annotation for a rule: a link that opens a new GLerp Issue with the subject
filled in ("[cluster] AlertName site"). Rendered only when glerpIssue.baseUrl is set.
Usage, as the last line of a rule's annotations block:  {{- include "glerp-alerting-hub.issueLink" $ }}
It adds its own newline and indentation, so when it is off it leaves no blank line behind.
*/}}
{{- define "glerp-alerting-hub.issueLink" -}}
{{- with include "glerp-alerting-hub.issueLinkText" . }}{{ . | nindent 12 }}{{ end }}
{{- end }}

{{- define "glerp-alerting-hub.issueLinkText" -}}
{{- with .Values.glerpIssue.baseUrl -}}
glerp_issue: '{{ trimSuffix "/" . }}/app/issue/new?issue_type={{ urlquery $.Values.glerpIssue.issueType }}&subject={{ "{{" }} printf "[%s] %s %s" $labels.cluster $labels.alertname (or $labels.site $labels.schedule $labels.node $labels.host $labels.instance "") | urlquery {{ "}}" }}'
{{- end -}}
{{- end }}

{{/*
Karma config: the local Alertmanager, which holds every cluster's alerts. proxy: true sends
silence requests through Karma, so browsers never reach the Alertmanager. The glerp_issue
annotation shows as an action link on each alert.
*/}}
{{- define "glerp-alerting-hub.karmaConfig" -}}
alertmanager:
  interval: 30s
  servers:
    - name: glerp
      uri: {{ .Values.karma.alertmanagerUrl | quote }}
      timeout: 20s
      proxy: true
annotations:
  actions: [glerp_issue]
filters:
  default:
    {{- toYaml .Values.karma.defaultFilters | nindent 4 }}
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
{{- define "glerp-alerting-hub.vaultKey" -}}
{{- printf "%s/data/%s/%s" .ctx.Values.eso.mount .ctx.Values.eso.path .name -}}
{{- end }}

{{/* Email receiver fields shared by the digest and alert receivers. */}}
{{- define "glerp-alerting-hub.emailCommon" -}}
to: {{ .e.to | quote }}
from: {{ .e.from | quote }}
smarthost: {{ .e.smarthost | quote }}
authUsername: {{ .e.authUsername | quote }}
authPassword: {name: glerp-alerting-smtp, key: password}
requireTLS: {{ .e.requireTLS }}
{{- end }}

{{/*
A Password generator and a PushSecret that writes its value into Vault once (IfNotExists: an
existing value is never overwritten, so upgrades and reinstalls keep it). One Vault path per
value. Args: ctx, name (object and Vault path name), property, and the generator's length,
digits and noUpper.
*/}}
{{- define "glerp-alerting-hub.generatedSecret" -}}
{{- $v := .ctx.Values }}
apiVersion: generators.external-secrets.io/v1alpha1
kind: Password
metadata:
  name: {{ .ctx.Release.Name }}-gen-{{ .name }}
  namespace: {{ $v.namespace }}
  labels:
    {{- include "glerp-alerting-hub.labels" .ctx | nindent 4 }}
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
    {{- include "glerp-alerting-hub.labels" .ctx | nindent 4 }}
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
