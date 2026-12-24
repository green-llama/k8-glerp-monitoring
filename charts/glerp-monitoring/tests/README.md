# Rule unit tests

`promtool test rules` checks alert rules against made-up series: which alerts fire, when,
and with which labels and text. Render the rules first, then run the tests:

```bash
mkdir -p /tmp/rt && cp tests/*_test.yaml /tmp/rt/
helm template t . --set directpv.podSelectorValue=x --set snmpExporter.enabled=true --set emailDigest.enabled=true \
  | python3 -c 'import sys,yaml
for d in yaml.safe_load_all(sys.stdin):
    if d and d.get("kind")=="PrometheusRule":
        yaml.safe_dump({"groups":d["spec"]["groups"]}, open("/tmp/rt/"+d["metadata"]["name"]+".yaml","w"))'
docker run --rm -v /tmp/rt:/rt:z -w /rt --entrypoint sh prom/prometheus:v3.5.0 \
  -c 'promtool check rules t-*.yaml && promtool test rules *_test.yaml'
```

Render with release name `t` and no glerpIssue.baseUrl, so the expected annotations stay simple.
