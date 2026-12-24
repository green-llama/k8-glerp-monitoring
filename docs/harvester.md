# Harvester: alerts, metrics and logs

Harvester runs our RKE2 clusters as virtual machines, so a problem in Harvester (a host down, a full disk, a broken VM disk) can take a cluster down with it. Harvester has its own monitoring add-on (`rancher-monitoring`: Prometheus and Alertmanager), and this page connects it to the same alerting as the other clusters.

| What | Where it runs | How |
|---|---|---|
| Alert rules: host down, Longhorn disks and VM disks, host filesystems | Harvester's own Prometheus | manifests rendered from this chart, applied with kubectl ([1](#1-alerts-on-harvester)) |
| Who gets alerts: email, Telegram for outages, healthchecks.io dead-man switch | Harvester's own Alertmanager | the same render ([1](#1-alerts-on-harvester)) |
| Review, acknowledge, defer | Karma on production | reads Harvester's Alertmanager through Rancher ([karma.md](karma.md)) |
| 90-day metric history for Grafana | VictoriaMetrics on production | Harvester remote-writes a short list over the intake route ([2](#2-metrics-to-production)) |
| Host and audit logs | VictoriaLogs on production | Harvester's logging add-on, same intake route (planned, [3](#3-logs-planned)) |

Alerts are evaluated and sent **on Harvester itself**, not on production. When Harvester has trouble, production may have it too, and its alerts must not depend on production being up.

## 0. Before you start: read-only checks

Run these against Harvester (for example on a Harvester node as root, with `export KUBECONFIG=/etc/rancher/rke2/rke2.yaml`). They change nothing. Their output decides details below, marked **(check 0.N)**. Lines that could hold credentials are filtered out. The output is also saved to `/tmp/harvester-checks.txt`.

```bash
{
P=/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-prometheus:9090/proxy/api/v1/query
q() { kubectl get --raw "$P?query=$1" --request-timeout=30s; echo; }
echo "== 0.1 Versions, hosts, add-ons"
kubectl get nodes -o wide --request-timeout=10s
kubectl get settings.harvesterhci.io server-version -o jsonpath='{.value}{"\n"}'
kubectl get addons.harvesterhci.io -A --request-timeout=10s
echo "== 0.2 Monitoring add-on settings (credential lines removed) and what is running"
kubectl -n cattle-monitoring-system get addons.harvesterhci.io rancher-monitoring -o jsonpath='{.spec.valuesContent}' | grep -v -i -E 'key|secret|token|password'
kubectl -n cattle-monitoring-system get deploy,sts,ds --request-timeout=10s
echo "== 0.3 Which AlertmanagerConfigs and rules the operator picks up"
kubectl -n cattle-monitoring-system get alertmanager -o jsonpath='{range .items[*]}{.metadata.name} selector={.spec.alertmanagerConfigSelector} ns={.spec.alertmanagerConfigNamespaceSelector} matcher={.spec.alertmanagerConfigMatcherStrategy}{"\n"}{end}'
kubectl -n cattle-monitoring-system get prometheus -o jsonpath='{range .items[*]}{.metadata.name} ruleSelector={.spec.ruleSelector} ruleNs={.spec.ruleNamespaceSelector} retention={.spec.retention} remoteWrite={.spec.remoteWrite}{"\n"}{end}' | grep -v -i -E 'password'
kubectl get alertmanagerconfigs,prometheusrules -A --no-headers --request-timeout=10s | awk '{print $1, $2}'
echo "== 0.4 Metrics this page relies on (a count per name; missing names are simply absent)"
q 'count%20by%20(__name__)(%7B__name__%3D~%22longhorn_(node_storage_.*%7Cdisk_.*%7Cvolume_robustness%7Cvolume_actual_size_bytes%7Cvolume_capacity_bytes)%7Cnode_filesystem_(avail%7Csize)_bytes%7Cnode_uname_info%7Ckube_node_status_condition%22%7D)'
q 'count%20by%20(state)(longhorn_volume_robustness%20%3D%3D%201)'
q 'sum(node_scrape_collector_success%7Bcollector%3D%22filesystem%22%7D)'
q 'count%20by%20(cluster_name%2C%20cluster_id)(node_uname_info)'
echo "== 0.5 VM disks by number of copies (Longhorn has no metric for this)"
kubectl -n longhorn-system get volumes.longhorn.io --no-headers -o custom-columns=R:.spec.numberOfReplicas | sort | uniq -c
echo "== 0.6 Logging add-on"
kubectl -n cattle-logging-system get pods --request-timeout=10s
kubectl get clusterflows.logging.banzaicloud.io,clusteroutputs.logging.banzaicloud.io -A --request-timeout=10s
echo "== 0.7 Where Harvester's Alertmanager sends alerts today (routes and receiver names; addresses and credentials removed)"
kubectl get --raw /api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-alertmanager:9093/proxy/api/v2/status --request-timeout=30s | sed 's/\\n/\n/g' | grep -v -i -E 'key|secret|token|password|username|url|chat_id|to:|from:|smarthost|hello'
echo
echo "== 0.8 Alerts firing now, by name and severity"
q 'count%20by%20(alertname%2Cseverity)(ALERTS%7Balertstate%3D%22firing%22%7D)'
} 2>&1 | tee /tmp/harvester-checks.txt
```

## 1. Alerts on Harvester

Change Management task: 45cfh7k1cl. **Found 2026-12-24 (check 0.7): Harvester's Alertmanager has only the null receiver, so none of its alerts reach anyone today.** Same pattern as the Rancher management cluster ([email-digest.md](email-digest.md)): this chart is not installed on Harvester. Its rule and receiver templates are rendered and applied with kubectl.

**What it adds**

| Alert | When | Goes to |
|---|---|---|
| HarvesterHostDown | a host not Ready for `harvester.hostDownMinutes` (5) | email + Telegram (outage) |
| LonghornVolumeFaulted | a VM disk (Longhorn volume) has no healthy copy, 5 min | email (critical) |
| LonghornVolumeDegraded | a VM disk missing a copy for `alerts.longhornVolumeDegradedFor` (2h here) | email |
| LonghornNodeStorageHigh / Critical | a host's Longhorn disks over 90 / 95 % **actually used** | email |
| LonghornDiskStorageHigh / Critical | one Longhorn disk over 90 / 95 % actually used, on hosts with more than one disk | email |
| NodeFilesystemSpaceWarning / Critical, NodeFilesystemMetricsMissing | host filesystems over 80 / 90 %, or no disk metrics | email |
| HealthchecksPing | always firing; Alertmanager pings healthchecks.io | healthchecks.io (it alerts if pings stop) |

The Longhorn storage alerts measure the space **actually used** on each disk (`longhorn_disk_usage_bytes`), not the space allocated to VM disks. Allocating more than a disk holds (for example 1.5×, because VM disks rarely fill up) does not alert. Only real use does, at 90 % (warning) and 95 % (critical), owner decision 2026-12-24: that is the point where a disk can run out under VMs that still think their disks have room. Harvester's own Longhorn warnings (disk at 70 %, VM disk actual size) carry no `alert_type`, so they show in Karma but are never emailed.

The customer storage rules are left out (`alerts.customerStorage=false`): Harvester's namespaces hold VMs, not customers. The daily digest is left out too; its rules are about RKE2 backups and workloads.

**Steps**

1. Alertmanager must read AlertmanagerConfigs from `cattle-monitoring-system` without limiting them to that namespace's alerts **(check 0.3)**. On 2026-12-24 the matcher was empty (the default, which limits them), so set it in the add-on values as on the other clusters ([email-digest.md](email-digest.md), step 1):
   ```yaml
   alertmanager:
     alertmanagerSpec:
       alertmanagerConfigMatcherStrategy:
         type: None
   ```
   In the same add-on values, lower `prometheus.prometheusSpec.retentionSize` from `50GiB` to `40GiB`. It equals the 50Gi volume today, so the volume fills (write-ahead log and compaction need room) before size-based cleanup starts; Longhorn already warns that the volume is nearly full (2026-12-24).
2. In `cattle-monitoring-system` on Harvester, create the Secrets the receivers read: `alertmanager-smtp-secret` (key `smtp_auth_password`), `telegram-alertmanager-secret` (the bot token, same as production), and `healthchecks-ping` (key `url`, **a check of its own** in healthchecks.io named "Harvester", period 5 min, grace 10 min).
3. Render and review, using production's email and Telegram settings:
   ```bash
   for t in alertmanager-config prometheusrule-healthchecks prometheusrule-recording-storage \
            prometheusrule-alerts-storage prometheusrule-alerts-harvester; do
     helm template glerp-monitoring charts/glerp-monitoring -s templates/$t.yaml \
       --set cluster.name=harvester --set namespace=cattle-monitoring-system \
       --set harvester.enabled=true --set healthchecks.enabled=true \
       --set alerts.customerStorage=false --set alerts.longhornVolumeDegradedFor=2h \
       --set alerts.longhornNodeWarningPct=90 --set alerts.longhornNodeCriticalPct=95 \
       --set alertmanager.telegram.enabled=true --set alertmanager.telegram.chatId=CHAT_ID \
       --set alertmanager.email.smarthost=SERVER:587 --set alertmanager.email.to=RECIPIENT \
       --set alertmanager.email.from=SENDER --set alertmanager.email.authUsername=SENDER \
       --set glerpIssue.baseUrl=https://greenllama.tech --set karma.publicUrl=KARMA_URL
   done > harvester-alerting.yaml
   ```
   Change `app.kubernetes.io/managed-by: Helm` to `manual` in the file, since Helm doesn't own these objects. Then `kubectl diff -f harvester-alerting.yaml`, and `kubectl apply -f harvester-alerting.yaml`.
4. Check:
   - Alertmanager status (port-forward 9093, `/api/v2/status`) shows the `glerp-monitoring` route.
   - healthchecks.io's "Harvester" check turns green within 10 minutes.
   - A test alert (amtool or the Alertmanager UI, label `alert_type=harvester`, `severity=warning`) arrives by email. A test with `page=telegram` reaches the Telegram group in an agreed window. That is the evidence for poc75rfvtn.
   - Karma shows Harvester's alerts once `karma-reader` is added to Harvester ([karma.md](karma.md)).

**Planned host maintenance and upgrades:** silence `HarvesterHostDown` for that host in Karma first, with a comment ([alert-response.md](alert-response.md)). A Harvester upgrade reboots every host in turn.

## 2. Metrics to production

Harvester's Prometheus sends a short, named list of metrics to VictoriaMetrics on production. That gives Grafana 90 days of Harvester history next to the RKE2 clusters. It goes over the same intake route as the logs: HTTPS, basic auth, and only the write path (`/vm/api/v1/write`), so nothing can be read back through it.

**On production** (glerp-monitoring values; a Change Management task):

```yaml
ingest:
  enabled: true
  host: ingest.greenllama.tech       # must resolve to production's ingress from Harvester, not via Cloudflare
  basicAuthSecret: ingest-htpasswd   # htpasswd format, key "users"
  tlsSecretName: ""                  # the cluster's wildcard certificate
  metrics: true
```

Add a user `harvester` to the htpasswd Secret (`htpasswd -nbB harvester <password>`). Keep the password in Vault and deliver it with ESO, like the other secrets.

**On Harvester:**

1. Check from a Harvester host that the route answers and asks for a password (expect `401`):
   `curl -s -o /dev/null -w '%{http_code}\n' -X POST https://ingest.greenllama.tech/vm/api/v1/write`
2. Create a Secret `glerp-ingest-client` in `cattle-monitoring-system` with keys `username` (`harvester`) and `password`.
3. Add to the `rancher-monitoring` add-on values (Harvester UI: Advanced, Add-ons, rancher-monitoring, Edit YAML):
   ```yaml
   prometheus:
     prometheusSpec:
       remoteWrite:
         - url: https://ingest.greenllama.tech/vm/api/v1/write
           basicAuth:
             username: {name: glerp-ingest-client, key: username}
             password: {name: glerp-ingest-client, key: password}
           writeRelabelConfigs:
             - sourceLabels: [__name__]
               regex: "ALERTS|glerp:longhorn_(cluster|node)_.*|longhorn_node_storage_(capacity|usage|reservation|scheduled)_bytes|longhorn_disk_(capacity|usage)_bytes|longhorn_volume_(actual_size|capacity)_bytes|longhorn_volume_robustness|node_filesystem_(avail|size)_bytes|node_uname_info|kube_node_status_condition"
               action: keep
             - targetLabel: cluster_name
               replacement: harvester
   ```
   The list is a starting point for the Harvester storage dashboard (PROJ-0033 4vf7t65hce, eqkqd22mh1): host and Longhorn disk capacity and use, VM disk size and health, host availability, and alert history. Name single metrics, as in the README's remote-write list, and change it when the dashboard changes. `cluster_name: harvester` keeps Harvester's series apart from production's own.
4. Check in production's VictoriaMetrics (vmui or Grafana): `count by (__name__) ({cluster_name="harvester"})` lists the names above within a few minutes. On Harvester's Prometheus, `rate(prometheus_remote_storage_samples_failed_total[10m])` stays 0.

If production can't be reached, Harvester's Prometheus keeps retrying from its write-ahead log for about two hours, then drops the oldest data. Alerts are not affected; they run on Harvester.

## 3. Logs (planned)

PROJ-0033 card f15eg3qhjs. **Check 0.6 (2026-12-24): the `rancher-logging` add-on is disabled**, so this starts with enabling it (Harvester UI: Advanced, Add-ons), which runs a log collector on each host; that is its own Change Management task. Harvester's logging add-on (the Logging Operator, `cattle-logging-system`) sends to the production intake route with its HTTP output, as JSON lines: `https://ingest.greenllama.tech/vlogs-audit/insert/jsonline`, with VictoriaLogs' field settings in the query (`_msg_field`, `_time_field`, `_stream_fields`), and the same `harvester` login. Which streams it sends (host SSH and journal, Harvester's API audit log) depends on what the add-on collects **(check 0.6)**. The ClusterFlow and ClusterOutput get written and tested after that check.

## 4. After each Harvester upgrade

A Harvester upgrade can reset an add-on's values. Afterwards check:
- The `rancher-monitoring` add-on values still have the `remoteWrite` entry and the matcher strategy.
- `kubectl -n cattle-monitoring-system get alertmanagerconfig,prometheusrule | grep glerp-monitoring` still lists the five objects.
- healthchecks.io's "Harvester" check is green.

## Not yet done

- Only the read-only checks (section 0) have run on Harvester (2026-12-24). The rules have promtool unit tests (`charts/glerp-monitoring/tests/harvester_test.yaml`, `longhorn_volume_test.yaml`), and the rendered set and the intake route were checked against the dev cluster's API.
- **VM disks with only one copy** (check 0.5, 2026-12-24): 32 of 39 volumes, all of them RKE2 VM disks (dev and production control plane and workers, Rancher management nodes). **Intended, owner confirmed 2026-12-24**: the RKE2 clusters keep their own copies inside, and a lost host disk means rebuilding the VMs on it. No alert on the copy count; a lost copy shows as LonghornVolumeFaulted.
- **Physical disks and RAID** are watched through iDRAC ([idrac-snmp.md](idrac-snmp.md)), not through Harvester.
