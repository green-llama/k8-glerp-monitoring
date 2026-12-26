# Harvester: alerts, metrics and logs

Harvester runs our RKE2 clusters as virtual machines, so a problem in Harvester (a host down, a full disk, a broken VM disk) can take a cluster down with it. Harvester has its own monitoring add-on (`rancher-monitoring`: Prometheus, Alertmanager and Grafana).

> **Not decided yet (2026-12-24).** glerp-monitoring 3.0 dropped the earlier plan, which sent Harvester's alerts and metrics to production through an intake route. In 3.0 every cluster routes its own alerts and keeps its own data. How Harvester fits is the owner's decision. This page describes the **recommended** shape, so it is ready when that decision is made. Nothing here is set up yet.

| What | Recommended | How |
|---|---|---|
| Alert rules: host down, Longhorn disks and VM disks, host filesystems | Harvester's own Prometheus | glerp-monitoring-agent, rendered and applied with kubectl ([1](#1-alerts)) |
| Who gets alerts: email, Telegram for outages, the dead-man switch (Google Cloud Monitoring) | Harvester's own Alertmanager | the agent's AlertmanagerConfig, with receiver Secrets made by hand (no Vault on Harvester) ([1](#1-alerts)) |
| Review, acknowledge, defer | Harvester's Alertmanager (silences) | through the Harvester UI's monitoring pages |
| Metric history and dashboards | Harvester's own Prometheus and Grafana | the storage dashboards imported there; nothing sent to production ([2](#2-metrics)) |
| Logs | audit and sign-in logs only, to production's log intake | Harvester's logging add-on ([3](#3-logs)) |

Harvester's alerts then don't depend on production, and nothing but a few audit lines crosses to it. If Harvester's alerting stops, its pings to Google stop, and Google Cloud Monitoring tells the team on its own ([dead-man-switch.md](dead-man-switch.md)).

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

A Change Management task of its own, once decided. glerp-monitoring-agent is not installed on Harvester with Helm, because Harvester is an appliance. Its templates are rendered and applied with kubectl.

**What it adds**

| Alert | When |
|---|---|
| HarvesterHostDown | a host not Ready for `harvester.hostDownMinutes` (5); also sent to Telegram (outage) |
| LonghornVolumeFaulted | a VM disk (Longhorn volume) has no healthy copy, 5 min |
| LonghornVolumeDegraded | a VM disk missing a copy for `alerts.longhornVolumeDegradedFor` (2h here) |
| LonghornNodeStorageHigh / Critical | a host's Longhorn disks over 90 / 95 % **actually used** |
| LonghornDiskStorageHigh / Critical | one Longhorn disk over 90 / 95 % actually used, on hosts with more than one disk |
| NodeFilesystemSpaceWarning / Critical, NodeFilesystemMetricsMissing | host filesystems over 80 / 90 %, or no disk metrics |
| DeadManSwitch | always firing; Harvester's Alertmanager pings Google Cloud Monitoring as `harvester` |

Every alert carries `cluster="harvester"`, and every email is marked `[GLerp harvester]`.

The Longhorn storage alerts measure the space **actually used** on each disk (`longhorn_disk_usage_bytes`), not the space allocated to VM disks:
- Allocating more than a disk holds (for example 1.5×, because VM disks rarely fill up) doesn't alert. Only real use does: 90 % is a warning, 95 % critical (owner decision 2026-12-24). That is the point where a disk can run out under VMs that still think their disks have room.
- Harvester's own Longhorn warnings (disk at 70 %, VM disk actual size) carry no `alert_type`. They are never emailed.

The daily email checks are left out (`emailDigest.enabled=false`): they are about RKE2 backups and workloads. So is the Longhorn monitor (`longhorn.enabled=false`), because Harvester's add-on already scrapes Longhorn.

**Steps.** Run them on a workstation with a Harvester kubeconfig (Harvester UI: Support, Download KubeConfig).

1. **The receiver Secrets**, made by hand in `cattle-monitoring-system`, because Harvester has no Vault. The SMTP password and bot token are the ones in production's Vault. `vault kv get -field` prints a value with no newline, so it can be piped straight in, and it is never printed:
   ```bash
   K="kubectl --kubeconfig <harvester kubeconfig> -n cattle-monitoring-system"
   vault kv get -field=password secret/glerp-monitoring/smtp | $K create secret generic glerp-alerting-smtp --from-file=password=/dev/stdin
   vault kv get -field=bot_token secret/glerp-monitoring/telegram | $K create secret generic glerp-alerting-telegram --from-file=bot_token=/dev/stdin
   ```
   The dead-man ping URL and token: first `python3 gcp/tokens.py add harvester` in Cloud Shell ([dead-man-switch.md](dead-man-switch.md), "Add a cluster"), then:
   ```bash
   read -r -p 'URL: ' U; read -rs -p 'Token: ' T; echo
   $K create secret generic glerp-deadman-ping --from-literal=url="$U" --from-file=token=<(printf %s "$T"); unset U T
   ```
2. **Render and review:**
   ```bash
   helm repo update green-llama
   helm template glerp-monitoring-agent green-llama/glerp-monitoring-agent --version <1.0.x> \
     --set cluster.name=harvester --set namespace=cattle-monitoring-system --set eso.enabled=false \
     --set harvester.enabled=true --set deadManSwitch.enabled=true \
     --set emailDigest.enabled=false --set longhorn.enabled=false \
     --set alerts.longhornVolumeDegradedFor=2h \
     --set alerts.longhornNodeWarningPct=90 --set alerts.longhornNodeCriticalPct=95 \
     --set alertmanager.email.smarthost=<as production> --set alertmanager.email.from=<as production> \
     --set alertmanager.email.to=<as production> --set alertmanager.email.authUsername=<as production> \
     --set alertmanager.telegram.enabled=true --set alertmanager.telegram.chatId=<as production> \
     --set glerpIssue.baseUrl=https://greenllama.tech > harvester-agent.yaml
   sed -i 's#app.kubernetes.io/managed-by: Helm#app.kubernetes.io/managed-by: manual#' harvester-agent.yaml
   ```
   Six objects: two AlertmanagerConfigs (the routes, and the dead-man ping) and four PrometheusRules. `managed-by: manual`, because Helm doesn't own them. Then `kubectl diff -f harvester-agent.yaml`, and `kubectl apply -f harvester-agent.yaml`.
3. **Add-on values** (Harvester UI: Advanced, Add-ons, rancher-monitoring, Edit YAML). Add these to what is there, keeping the rest:
   ```yaml
   alertmanager:
     alertmanagerSpec:
       alertmanagerConfigMatcherStrategy:
         type: None
   prometheus:
     prometheusSpec:
       retentionSize: 40GiB
   ```
   - The matcher strategy is needed if check 0.3 shows anything else. Otherwise the operator routes only alerts labelled `namespace=cattle-monitoring-system`, and nothing GLerp is delivered.
   - `retentionSize` was `50GiB` on the 50Gi volume (2026-12-24). The volume fills before size-based cleanup starts, because the write-ahead log and compaction need room. Longhorn already warns that it is nearly full.
   - Prometheus restarts once.
4. **Check:**
   - Harvester's Alertmanager status lists the agent's routes (`glerp-monitoring-agent`), and the operator logs no error for them.
   - On Harvester's Prometheus (port-forward 9090), the glerp rules load with no errors.
   - Within 10 minutes, Logs Explorer in the dead-man project shows pings from `harvester`. Then make its alert policy ([dead-man-switch.md](dead-man-switch.md), "Add a cluster").
   - A test alert in Harvester's Alertmanager arrives by email, marked `[GLerp harvester]`. Post it to Alertmanager's API through a short port-forward; Rancher's newer Alertmanager images have no `amtool`:
     ```bash
     kubectl --kubeconfig <harvester kubeconfig> -n cattle-monitoring-system port-forward svc/rancher-monitoring-alertmanager 19093:9093 --request-timeout=20s >/dev/null 2>&1 & PF=$!; sleep 3
     curl -sS -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' http://127.0.0.1:19093/api/v2/alerts \
       -d '[{"labels":{"alertname":"HarvesterTestAlert","alert_type":"harvester","severity":"warning","cluster":"harvester"},"annotations":{"summary":"Test alert from the Harvester rollout"}}]'
     kill $PF
     ```
     It resolves on its own after 5 minutes. This, and the dead-man test ([dead-man-switch.md](dead-man-switch.md), "Testing it"), is the evidence for poc75rfvtn.

**Planned host maintenance and upgrades:** first silence `HarvesterHostDown` for that host, with a comment ([alert-response.md](alert-response.md)). A Harvester upgrade reboots every host in turn.

## 2. Metrics

Recommended: keep Harvester's metrics in Harvester's own Prometheus, and import the storage dashboards (PROJ-0033 4vf7t65hce, eqkqd22mh1) into Harvester's own Grafana. Nothing is sent to production, so no metric traffic crosses between them. History is then as long as Harvester's Prometheus keeps it (`retentionSize`).

The earlier plan, a remote write of a named list to production's VictoriaMetrics through an intake route, was dropped with 3.0.

## 3. Logs

PROJ-0033 card f15eg3qhjs. **Check 0.6 (2026-12-24): the `rancher-logging` add-on is disabled.** So this starts with enabling it (Harvester UI: Advanced, Add-ons). That runs a log collector on each host, and is its own Change Management task.

Recommended: only audit and sign-in logs (host SSH and sudo, Harvester's API audit log), to production's log intake:
- On production, glerp-monitoring's `ingest` turned on with the sender `harvester`. Its password is generated into production's Vault (`ingest-harvester`).
- Harvester's logging add-on (the Logging Operator, `cattle-logging-system`) sends with its HTTP output, as JSON lines, to `https://<intake host>/vlogs-audit/insert/jsonline`.
- The query string carries VictoriaLogs' field settings (`_msg_field`, `_time_field`, `_stream_fields`).
- It signs in as `harvester`, and adds a `cluster` field set to `harvester`, so log alerts name it.

General host logs stay on Harvester. Which streams the add-on can collect depends on check 0.6. The ClusterFlow and ClusterOutput get written and tested after the decision.

## 4. After each Harvester upgrade

A Harvester upgrade can reset an add-on's values. Afterwards check:
- The `rancher-monitoring` add-on values still have the matcher strategy and `retentionSize`.
- `kubectl -n cattle-monitoring-system get alertmanagerconfig,prometheusrule -l app.kubernetes.io/name=glerp-monitoring-agent` still lists the six objects, and the three receiver Secrets (SMTP, Telegram, dead-man) are still there.
- Logs Explorer in the dead-man project shows recent pings from `harvester`.

## Not yet done

- Only the read-only checks (section 0) have run on Harvester (2026-12-24). The rules have promtool unit tests (`charts/glerp-monitoring-agent/tests/harvester_test.yaml`, `longhorn_volume_test.yaml`, `longhorn_disk_test.yaml`).
- **VM disks with only one copy** (check 0.5, 2026-12-24): 32 of 39 volumes, all of them RKE2 VM disks (dev and production control plane and workers, Rancher management nodes). **Intended, owner confirmed 2026-12-24.** The RKE2 clusters keep their own copies inside, and a lost host disk means rebuilding the VMs on it. No alert on the copy count; a lost copy shows as LonghornVolumeFaulted.
- **Physical disks and RAID** are watched through iDRAC ([idrac-snmp.md](idrac-snmp.md)), not through Harvester.
