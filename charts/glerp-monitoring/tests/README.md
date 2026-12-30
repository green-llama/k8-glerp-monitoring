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

## GLerp Issue link

With `glerpIssue.baseUrl` set, every alert rule gets a `glerp_issue` link (docs/alert-to-issue.md).
`issue_link_check.py` puts each rule's annotations on a test alert with sample labels, lets
promtool fill them in, and checks every link: Subject `[cluster] AlertName node-1`, a Priority,
a Description, and nothing left unfilled. For this chart:

```bash
mkdir -p /tmp/il
helm template t . --set cluster.name=gl-dev2 --set glerpIssue.baseUrl=https://greenllama.tech --set snmpExporter.enabled=true --set alerts.customerStorage=true \
  | python3 ../glerp-monitoring-agent/tests/issue_link_check.py prepare /tmp/il
docker run --rm -v /tmp/il:/il:z -w /il --entrypoint promtool prom/prometheus:v3.5.0 test rules test.yaml > /tmp/il/out.txt 2>&1
python3 ../glerp-monitoring-agent/tests/issue_link_check.py check /tmp/il
```

promtool reports every test alert as unexpected and exits 1; that output is what the check reads.
