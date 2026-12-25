# Tests

## Hardware alert rules (promtool)

`promtool test rules` checks the iDRAC hardware rules against made-up series. Render the
rules first, then run the tests (`promtool check rules` also checks every other rule the
chart renders):

```bash
mkdir -p /tmp/rt && cp tests/*_test.yaml /tmp/rt/
helm template t . --set cluster.name=gl-dev2 --set snmpExporter.enabled=true \
  | python3 -c 'import sys,yaml
for d in yaml.safe_load_all(sys.stdin):
    if d and d.get("kind")=="PrometheusRule":
        yaml.safe_dump({"groups":d["spec"]["groups"]}, open("/tmp/rt/"+d["metadata"]["name"]+".yaml","w"))'
docker run --rm -v /tmp/rt:/rt:z -w /rt --entrypoint sh prom/prometheus:v3.5.0 \
  -c 'promtool check rules t-*.yaml && promtool test rules *_test.yaml'
```

Render with release name `t`, `cluster.name=gl-dev2` and no glerpIssue.baseUrl, so the
expected labels and annotations stay simple. The storage, node, backup and Harvester rule
tests are in glerp-monitoring-agent.

## Log alert rules (vmalert)

The log alerts are LogsQL rules for vmalert. `-dryRun` parses them and exits:

```bash
mkdir -p /tmp/vr
helm template t . --set cluster.name=gl-dev2 --set victoriaLogs.enabled=true \
  --set victoriaLogs.alerts.enabled=true -s templates/vmalert-logs.yaml \
  | python3 -c 'import sys,yaml
for d in yaml.safe_load_all(sys.stdin):
    if d and d.get("kind")=="ConfigMap": open("/tmp/vr/rules.yaml","w").write(d["data"]["rules.yaml"])'
docker run --rm -v /tmp/vr:/rules:ro,z victoriametrics/vmalert:v1.159.0 \
  -rule=/rules/rules.yaml -rule.defaultRuleType=vlogs -dryRun
```
