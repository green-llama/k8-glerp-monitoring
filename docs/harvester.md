# Harvester: alerts, metrics and logs

Harvester runs our RKE2 clusters as virtual machines, so a problem in Harvester (a host down, a full disk, a broken VM disk) can take a cluster down with it. Harvester has its own monitoring add-on (`rancher-monitoring`: Prometheus and Alertmanager). This page connects it to the same alerting as the other clusters (glerp-monitoring 3.0).

| What | Where it runs | How |
|---|---|---|
| Alert rules: host down, Longhorn disks and VM disks, host filesystems | Harvester's own Prometheus | glerp-monitoring-agent, rendered and applied with kubectl ([1](#1-alerts)) |
| Who gets alerts: email, Telegram for outages, healthchecks.io dead-man switch | production's Alertmanager (glerp-alerting-hub) | Harvester's Prometheus sends its alerts over the intake route ([1](#1-alerts)) |
| Review, acknowledge, defer | Karma on production | Harvester's alerts are in production's Alertmanager ([karma.md](karma.md)) |
| 90-day metric history for Grafana | VictoriaMetrics on production | Harvester remote-writes a short list over the intake route ([2](#2-metrics-to-production)) |
| Host and audit logs | VictoriaLogs on production | Harvester's logging add-on, same intake route (planned, [3](#3-logs-planned)) |

Alerts are **evaluated on Harvester and delivered by production's Alertmanager**, like every other cluster's (glerp-monitoring 3.0 plan, approved 2026-12-24). It replaces 2.7.0's plan for Harvester to send its own alerts. That needed a second set of receivers and secrets on a cluster without Vault.

The trade-off: while production's Alertmanager is down, Harvester's alerts wait. Its Prometheus keeps sending them until production answers. Meanwhile healthchecks.io's checks for Harvester and production go red, and healthchecks.io tells the team by email and Telegram on its own. That path doesn't depend on production.

## 0. Before you start: read-only checks

Run these against Harvester (for example on a Harvester node as root, with `export KUBECONFIG=/etc/rancher/rke2/rke2.yaml`). They change nothing. Their output decides details below, marked **(check 0.N)**, and shows what the add-on's values hold before step 1.3 changes them. Lines that could hold credentials are filtered out. The output is also saved to `/tmp/harvester-checks.txt`.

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

## 1. Alerts

Change Management task: huns8akihk (step 9 of [rollout-production.md](rollout-production.md)). glerp-monitoring-agent is not installed on Harvester with Helm, because Harvester is an appliance. Its templates are rendered and applied with kubectl.

**What it adds**

| Alert | When |
|---|---|
| HarvesterHostDown | a host not Ready for `harvester.hostDownMinutes` (5); also sent to Telegram (outage) |
| LonghornVolumeFaulted | a VM disk (Longhorn volume) has no healthy copy, 5 min |
| LonghornVolumeDegraded | a VM disk missing a copy for `alerts.longhornVolumeDegradedFor` (2h here) |
| LonghornNodeStorageHigh / Critical | a host's Longhorn disks over 90 / 95 % **actually used** |
| LonghornDiskStorageHigh / Critical | one Longhorn disk over 90 / 95 % actually used, on hosts with more than one disk |
| NodeFilesystemSpaceWarning / Critical, NodeFilesystemMetricsMissing | host filesystems over 80 / 90 %, or no disk metrics |
| HealthchecksPing | always firing; production's Alertmanager pings the "harvester" check at healthchecks.io |

Every alert carries `cluster="harvester"`.

The Longhorn storage alerts measure the space **actually used** on each disk (`longhorn_disk_usage_bytes`), not the space allocated to VM disks:
- Allocating more than a disk holds (for example 1.5×, because VM disks rarely fill up) doesn't alert. Only real use does: 90 % is a warning, 95 % critical (owner decision 2026-12-24). That is the point where a disk can run out under VMs that still think their disks have room.
- Harvester's own Longhorn warnings (disk at 70 %, VM disk actual size) carry no `alert_type`. They show in Karma but are never emailed.

The daily email checks are left out (`emailDigest.enabled=false`): they are about RKE2 backups and workloads. So is the Longhorn monitor (`longhorn.enabled=false`), because Harvester's add-on already scrapes Longhorn.

**Steps**

1. **The intake password as a Secret**, from production's Vault. Run it on a workstation with a Harvester kubeconfig (Harvester UI: Support, Download KubeConfig). The password is held in a shell variable for a moment, never printed, and never on a command line:
   ```bash
   P=$(vault kv get -field=password secret/glerp-monitoring/ingest-harvester)
   printf %s "$P" | kubectl --kubeconfig <harvester kubeconfig> -n cattle-monitoring-system create secret generic glerp-ingest-client \
     --from-literal=username=harvester --from-file=password=/dev/stdin
   unset P
   ```
2. **Render and review:**
   ```bash
   helm repo update green-llama
   helm template glerp-monitoring-agent green-llama/glerp-monitoring-agent --version <1.0.x> \
     --set cluster.name=harvester --set namespace=cattle-monitoring-system \
     --set harvester.enabled=true --set healthchecks.enabled=true \
     --set emailDigest.enabled=false --set longhorn.enabled=false \
     --set alerts.longhornVolumeDegradedFor=2h \
     --set alerts.longhornNodeWarningPct=90 --set alerts.longhornNodeCriticalPct=95 \
     --set forwarding.enabled=true --set ingestClient.username=harvester \
     --set glerpIssue.baseUrl=https://greenllama.tech > harvester-agent.yaml
   sed -i 's#app.kubernetes.io/managed-by: Helm#app.kubernetes.io/managed-by: manual#' harvester-agent.yaml
   ```
   Five objects: the Secret `glerp-alert-forwarding` (where to send alerts; no password in it, Prometheus reads that from a file) and four PrometheusRules. `managed-by: manual`, because Helm doesn't own them. Then `kubectl diff -f harvester-agent.yaml`, and `kubectl apply -f harvester-agent.yaml`.
3. **Add-on values** (Harvester UI: Advanced, Add-ons, rancher-monitoring, Edit YAML). Add these to what is there, keeping the rest. If `secrets` already has entries, add to the list:
   ```yaml
   prometheus:
     prometheusSpec:
       retentionSize: 40GiB
       secrets: [glerp-ingest-client]
       additionalAlertManagerConfigsSecret: {name: glerp-alert-forwarding, key: alertmanagers.yaml}
   ```
   `retentionSize` was `50GiB` on the 50Gi volume (2026-12-24). The volume fills before size-based cleanup starts, because the write-ahead log and compaction need room. Longhorn already warns that it is nearly full. Prometheus restarts once.
4. **healthchecks:** put Harvester's ping URL in production's Vault and add `harvester` to the hub's `healthchecks.clusters` ([rollout-production.md](rollout-production.md) step 3).
5. **Check:**
   - Harvester's Prometheus (port-forward 9090), Status, Runtime & Build Information: two Alertmanagers, the second `https://ingest.greenllama.tech/alertmanager/api/v2/alerts`. On its Alerts page, the glerp rules load with no errors.
   - Production's Karma shows `HealthchecksPing` with `cluster="harvester"` (shown with the default filter removed), and healthchecks.io's "harvester" check turns green within 10 minutes.
   - On Harvester's Prometheus, `rate(prometheus_notifications_errors_total[10m])` stays 0.
   - The end-to-end test, in an agreed window, is the evidence for poc75rfvtn.
     1. In Karma, silence `HealthchecksPing` with `cluster="harvester"` for 20 minutes. healthchecks.io reports "harvester" down by email and Telegram, then recovers after the silence ends.
     2. Send one test alert as Harvester, from the office network. It arrives by email within a few minutes, marked `[GLerp harvester]`:
        ```bash
        P=$(vault kv get -field=password secret/glerp-monitoring/ingest-harvester)
        printf 'user = "harvester:%s"\n' "$P" | curl -s -o /dev/null -w '%{http_code}\n' -K - \
          -H 'Content-Type: application/json' -X POST https://ingest.greenllama.tech/alertmanager/api/v2/alerts \
          -d '[{"labels":{"alertname":"HarvesterTestAlert","alert_type":"harvester","severity":"warning","cluster":"harvester"},"annotations":{"summary":"Test alert from the Harvester rollout"}}]'
        unset P
        ```
        Expect `200`. The alert resolves on its own after 5 minutes.

**Planned host maintenance and upgrades:** first silence `HarvesterHostDown` for that host in Karma, with a comment ([alert-response.md](alert-response.md)). A Harvester upgrade reboots every host in turn.

## 2. Metrics to production

Harvester's Prometheus sends a short, named list of metrics to VictoriaMetrics on production. That gives Grafana 90 days of Harvester history next to the RKE2 clusters. It uses the same intake route and the same `harvester` password as the alerts: HTTPS, and only the write path (`/vm/api/v1/write`), so nothing can be read back through it. On production the route is ready once the hub's intake is on (rollout step 5).

1. Add to the `rancher-monitoring` add-on values, beside step 1.3's lines:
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
               regex: "ALERTS|glerp:longhorn_(cluster|node|disk)_.*|longhorn_node_storage_(capacity|usage|reservation)_bytes|longhorn_disk_(capacity|usage)_bytes|longhorn_volume_(actual_size|capacity)_bytes|longhorn_volume_robustness|node_filesystem_(avail|size)_bytes|node_uname_info|kube_node_status_condition"
               action: keep
             - targetLabel: cluster_name
               replacement: harvester
   ```
   The list is a starting point for the Harvester storage dashboard (PROJ-0033 4vf7t65hce, eqkqd22mh1): host and Longhorn disk capacity and use, VM disk size and health, host availability, and alert history. Name single metrics, as in the README's remote-write list, and change the list when the dashboard changes. `cluster_name: harvester` keeps Harvester's series apart from production's own.
2. Check in production's VictoriaMetrics (vmui or Grafana): `count by (__name__) ({cluster_name="harvester"})` lists the names above within a few minutes. On Harvester's Prometheus, `rate(prometheus_remote_storage_samples_failed_total[10m])` stays 0.

If production can't be reached, Harvester's Prometheus keeps retrying from its write-ahead log for about two hours, then drops the oldest data.

## 3. Logs (planned)

PROJ-0033 card f15eg3qhjs. **Check 0.6 (2026-12-24): the `rancher-logging` add-on is disabled.** So this starts with enabling it (Harvester UI: Advanced, Add-ons). That runs a log collector on each host, and is its own Change Management task.

How it will work:
- Harvester's logging add-on (the Logging Operator, `cattle-logging-system`) sends to the production intake route with its HTTP output, as JSON lines: `https://ingest.greenllama.tech/vlogs-audit/insert/jsonline`.
- The query string carries VictoriaLogs' field settings (`_msg_field`, `_time_field`, `_stream_fields`).
- It signs in with the same `harvester` password, and adds a `cluster` field set to `harvester`, so log alerts name it.

Which streams it sends (host SSH and journal, Harvester's API audit log) depends on what the add-on collects **(check 0.6)**. The ClusterFlow and ClusterOutput get written and tested after that check.

## 4. After each Harvester upgrade

A Harvester upgrade can reset an add-on's values. Afterwards check:
- The `rancher-monitoring` add-on values still have `retentionSize`, `secrets`, `additionalAlertManagerConfigsSecret` and the `remoteWrite` entry.
- `kubectl -n cattle-monitoring-system get prometheusrule,secret -l app.kubernetes.io/name=glerp-monitoring-agent` still lists the five objects, and `glerp-ingest-client` is still there.
- healthchecks.io's "harvester" check is green.

## Not yet done

- Only the read-only checks (section 0) have run on Harvester (2026-12-24). The rules have promtool unit tests (`charts/glerp-monitoring-agent/tests/harvester_test.yaml`, `longhorn_volume_test.yaml`, `longhorn_disk_test.yaml`). The rendered set was checked against the dev cluster's API, and alert forwarding through a copy of the intake route was tested with Prometheus 3.5 and Traefik 2.11 and 3.6.
- **VM disks with only one copy** (check 0.5, 2026-12-24): 32 of 39 volumes, all of them RKE2 VM disks (dev and production control plane and workers, Rancher management nodes). **Intended, owner confirmed 2026-12-24.** The RKE2 clusters keep their own copies inside, and a lost host disk means rebuilding the VMs on it. No alert on the copy count; a lost copy shows as LonghornVolumeFaulted.
- **Physical disks and RAID** are watched through iDRAC ([idrac-snmp.md](idrac-snmp.md)), not through Harvester.
