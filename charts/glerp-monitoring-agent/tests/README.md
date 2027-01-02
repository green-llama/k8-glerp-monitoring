# Rule unit tests

`promtool test rules` checks alert rules against made-up series: which alerts fire, when,
and with which labels and text. Render the rules first, then run the tests:

```bash
mkdir -p /tmp/rt && cp tests/*_test.yaml /tmp/rt/
helm template t . --set cluster.name=gl-dev2 --set harvester.enabled=true --set directpv.enabled=true \
  --set deadManSwitch.enabled=true --set-string 'alerts.nodeFilesystemExcludeMountpoints=/var/lib/harvester/extra-disks/.*' \
  | python3 -c 'import sys,yaml
for d in yaml.safe_load_all(sys.stdin):
    if d and d.get("kind")=="PrometheusRule":
        yaml.safe_dump({"groups":d["spec"]["groups"]}, open("/tmp/rt/"+d["metadata"]["name"]+".yaml","w"))'
docker run --rm -v /tmp/rt:/rt:z -w /rt --entrypoint sh prom/prometheus:v3.5.0 \
  -c 'promtool check rules t-*.yaml && promtool test rules *_test.yaml'
```

Render with release name `t`, `cluster.name=gl-dev2` and no glerpIssue.baseUrl, so the expected labels and
annotations stay simple. The mount exclusion is set so node_filesystem_test.yaml can check it. The hardware (iDRAC) and log alert rule tests are in glerp-monitoring.

## Vector (log collector) tests

`vector test` runs the chart's log transforms on sample events. It checks that audit bodies
are removed, non-JSON audit lines are dropped, SSH journal entries are trimmed, and customer
namespaces and excluded containers are dropped. It also checks that the warnings-only
containers lose their info lines (logrus, slog and klog formats) but keep warnings and errors,
that other containers keep their info lines, that terminal colour codes are removed, and that a heartbeat carries only its host and cluster, and that Maintenance Admin's maintenance-window lines go to the audit store with allow-listed fields only (and no other container can forge one). Render the config, then run the tests:

```bash
mkdir -p /tmp/vt && cp tests/vector/vector_test.yaml /tmp/vt/
helm template t . --set vector.enabled=true --set vector.heartbeatSeconds=300 --set 'vector.auditLog.keepAccounts={system:serviceaccount:harvester-system:harvester}' --set cluster.name=dev -s templates/vector.yaml \
  --set vector.sink.generalUrl=http://t-vlogs.glerp-monitoring.svc:9428 \
  --set vector.sink.auditUrl=http://t-vlogs-audit.glerp-monitoring.svc:9428 \
  | python3 -c 'import sys,yaml
for d in yaml.safe_load_all(sys.stdin):
    if d and d.get("kind")=="ConfigMap": open("/tmp/vt/vector.yaml","w").write(d["data"]["vector.yaml"])'
docker run --rm -e VECTOR_SELF_NODE_NAME=testnode -v /tmp/vt:/v:ro,z timberio/vector:0.64.0-debian test /v/vector.yaml /v/vector_test.yaml
docker run --rm -e VECTOR_SELF_NODE_NAME=testnode -v /tmp/vt:/v:ro,z timberio/vector:0.64.0-debian validate --no-environment /v/vector.yaml
```

`vector_keepall_test.yaml` covers the RKE2 setting `vector.auditLog.keepSystemAccounts=true` (every event sent, `person` and `actor` still set). Render again with `--set vector.auditLog.keepSystemAccounts=true` into another folder and run it the same way.

Render with `cluster.name=dev` and no `vector.sink.basicAuthSecret`; the tests expect both.

An audit-only sender (no `generalUrl`, with `basicAuthSecret`) has no pod-log transforms, so
only `validate` applies to it. Render it with
`--set vector.sink.auditUrl=https://ingest.example.com/vlogs-audit --set vector.sink.basicAuthSecret=glerp-ingest-client`
instead of the two URLs, and run the `validate` line.

## GLerp Issue link

With `glerpIssue.baseUrl` set, every alert rule gets a `glerp_issue` link (docs/alert-to-issue.md).
`issue_link_check.py` puts each rule's annotations on a test alert with sample labels, lets
promtool fill them in, and checks every link: Subject `[cluster] AlertName node-1`, a Priority,
a Description, and nothing left unfilled. For this chart:

```bash
mkdir -p /tmp/il
helm template t . --set cluster.name=gl-dev2 --set glerpIssue.baseUrl=https://greenllama.tech --set harvester.enabled=true --set directpv.enabled=true \
  --set emailDigest.velero=true --set emailDigest.rancherBackup=true \
  | python3 tests/issue_link_check.py prepare /tmp/il
docker run --rm -v /tmp/il:/il:z -w /il --entrypoint promtool prom/prometheus:v3.5.0 test rules test.yaml > /tmp/il/out.txt 2>&1
python3 tests/issue_link_check.py check /tmp/il
```

promtool reports every test alert as unexpected and exits 1; that output is what the check reads.
