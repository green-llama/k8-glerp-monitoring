# Harvester: alerts, metrics and logs

Harvester runs our RKE2 clusters as virtual machines, so a problem in Harvester (a host down, a full disk, a broken VM disk) can take a cluster down with it. Harvester has its own monitoring add-on (`rancher-monitoring`: Prometheus, Alertmanager and Grafana).

> **Decided (owner, 2026-12-27).** glerp-monitoring 3.0 dropped the earlier plan, which sent Harvester's alerts and metrics to production through an intake route. Harvester follows the per-cluster shape below: it routes its own alerts, keeps its own metrics and dashboards, and sends only audit and sign-in logs to production. The Rancher management cluster does the same, with the agent installed through Rancher Apps. Each part is set up under its own Change Management task.

| What | Where | How |
|---|---|---|
| Alert rules: host down, Longhorn disks and VM disks, host filesystems | Harvester's own Prometheus | glerp-monitoring-agent, installed through Harvester's Apps ([1](#1-alerts)) |
| Who gets alerts: email, Telegram for outages | Harvester's own Alertmanager | the agent's AlertmanagerConfig, with receiver Secrets made by hand (no Vault on Harvester) ([1](#1-alerts)) |
| Review, acknowledge, defer | Harvester's Alertmanager (silences) | through the Harvester UI's monitoring pages |
| Metric history and dashboards | Harvester's own Prometheus and Grafana | the GLerp storage dashboards, the same as on every cluster, installed by the agent; nothing sent to production ([2](#2-metrics)) |
| Logs | audit and sign-in logs only, to production's log intake | the agent's Vector, audit only ([3](#3-logs)) |

Harvester's alerts then don't depend on production, and nothing but a few audit lines crosses to it. Harvester has no dead-man switch of its own: production's ([dead-man-switch.md](dead-man-switch.md)) covers a site-wide failure, and Harvester runs at the same site.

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

Change Management task 6qk9bgpv4v; done 2026-12-27 (agent 1.0.0-rc.12). glerp-monitoring-agent is installed through Harvester's Apps from the green-llama chart repository (added 2026-12-27), like on the other clusters, so upgrades go through the UI and nothing is re-rendered by hand.

**What it adds**

| Alert | When |
|---|---|
| HarvesterHostDown | a host not Ready for `harvester.hostDownMinutes` (5); also sent to Telegram (outage) |
| LonghornVolumeFaulted | a VM disk (Longhorn volume) has no healthy copy, 5 min |
| LonghornVolumeDegraded | a VM disk missing a copy for `alerts.longhornVolumeDegradedFor` (2h here) |
| LonghornNodeStorageHigh / Critical | a host's Longhorn disks over 90 / 95 % **actually used** |
| LonghornDiskStorageHigh / Critical | one Longhorn disk over 90 / 95 % actually used, on hosts with more than one disk |
| NodeFilesystemSpaceWarning / Critical, NodeFilesystemMetricsMissing | host filesystems over 80 / 90 %, except the Longhorn disks (`nodeFilesystemExcludeMountpoints`); or no disk metrics |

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
2. **Install** through Apps: chart `glerp-monitoring-agent` (newest 1.0.0 release candidate until the final), namespace `cattle-monitoring-system`, name `glerp-monitoring-agent`. Values, with the email settings and chat ID the same as production's agent:
   ```yaml
   cluster: {name: harvester}
   namespace: cattle-monitoring-system
   eso: {enabled: false}
   harvester: {enabled: true}
   emailDigest: {enabled: false}
   longhorn: {enabled: false}
   alerts: {longhornVolumeDegradedFor: 2h, longhornNodeWarningPct: 90, longhornNodeCriticalPct: 95, nodeFilesystemExcludeMountpoints: '/var/lib/harvester/(extra-disks|defaultdisk).*'}
   alertmanager:
     email: {smarthost: <as production>, from: <as production>, to: <as production>, authUsername: <as production>}
     telegram: {enabled: true, chatId: <as production>}
   glerpIssue: {baseUrl: https://greenllama.tech}
   ```
   It adds one AlertmanagerConfig (the routes) and the PrometheusRules.
   - `chatId` is the plain number, for example `-1001234567890`: no brackets, spaces or @ name. From agent rc.12 anything else fails with a clear message; rc.11 failed the install with `chatID: expected numeric (int or float), got string`, and a failed first install has to be deleted before installing again.
   - `nodeFilesystemExcludeMountpoints` (agent rc.12) leaves Harvester's Longhorn disks to the Longhorn disk alerts (90 / 95 %). Without it the node disk alert also covers them, and is critical at 90 % (seen 2026-12-27, a disk at 90.5 %).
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
   - A test alert in Harvester's Alertmanager arrives by email, marked `[GLerp harvester]`. Post it to Alertmanager's API through a short port-forward; Rancher's newer Alertmanager images have no `amtool`:
     ```bash
     kubectl --kubeconfig <harvester kubeconfig> -n cattle-monitoring-system port-forward svc/rancher-monitoring-alertmanager 19093:9093 --request-timeout=20s >/dev/null 2>&1 & PF=$!; sleep 3
     curl -sS -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' http://127.0.0.1:19093/api/v2/alerts \
       -d '[{"labels":{"alertname":"HarvesterTestAlert","alert_type":"harvester","severity":"warning","cluster":"harvester"},"annotations":{"summary":"Test alert from the Harvester rollout"}}]'
     kill $PF
     ```
     It resolves on its own after 5 minutes. This is the evidence for poc75rfvtn.

**Planned host maintenance and upgrades:** first silence `HarvesterHostDown` for that host, with a comment ([alert-response.md](alert-response.md)). A Harvester upgrade reboots every host in turn.

## 2. Metrics

Harvester's metrics stay in Harvester's own Prometheus. The GLerp storage dashboards come with the agent (1.0.0-rc.15, `grafana.dashboards.enabled`, on by default) into Harvester's own Grafana, the same dashboards as on dev and production (PROJ-0033 4vf7t65hce). On Harvester their long-term panels read its Prometheus, and the Disks dashboard's "Health now" row lists VM disks that are degraded or faulted. Nothing is sent to production, so no metric traffic crosses between them. History is then as long as Harvester's Prometheus keeps it (`retentionSize`).

The earlier plan, a remote write of a named list to production's VictoriaMetrics through an intake route, was dropped with 3.0.

## 3. Logs

PROJ-0033 card f15eg3qhjs, under its own change task. Only audit and sign-in logs, into production's `vlogs-audit` through the log intake ([logging.md](logging.md#log-intake)): sign-ins from the hosts' journal (SSH, sudo), and the people's part of Kubernetes' API audit log, which Harvester writes on its three control-plane hosts with its own policy (changes only, metadata level). Changes by Harvester's controllers and nodes, about 340,000 a day, stay in Harvester's own audit files ([logging.md](logging.md), `vector.auditLog.keepSystemAccounts`). Changes made in Harvester's UI are kept through `vector.auditLog.keepAccounts: [system:serviceaccount:harvester-system:harvester]` (agent rc.14); who made them is in Rancher's audit log, since Harvester is managed through Rancher and its own UI is used for break-glass only. The agent already installed here sends them with its Vector (audit only), so Harvester's logging add-on (`rancher-logging`, disabled, check 0.6) stays off and one collector is used everywhere. Every event is stored with `cluster=harvester`, set by the intake. General host logs stay on Harvester.

## 4. After each Harvester upgrade

A Harvester upgrade can reset an add-on's values. Afterwards check:
- The `rancher-monitoring` add-on values still have the matcher strategy and `retentionSize`.
- The `glerp-monitoring-agent` app is still installed (`kubectl -n cattle-monitoring-system get alertmanagerconfig,prometheusrule -l app.kubernetes.io/name=glerp-monitoring-agent`), and the two receiver Secrets (SMTP, Telegram) are still there.

## Not yet done

- Live on Harvester since 2026-12-27 (change task 6qk9bgpv4v): real alert emails delivered from cluster harvester through Harvester's own Alertmanager. The rules have promtool unit tests (`charts/glerp-monitoring-agent/tests/harvester_test.yaml`, `longhorn_volume_test.yaml`, `longhorn_disk_test.yaml`).
- **VM disks with only one copy** (check 0.5, 2026-12-24): 32 of 39 volumes, all of them RKE2 VM disks (dev and production control plane and workers, Rancher management nodes). **Intended, owner confirmed 2026-12-24.** The RKE2 clusters keep their own copies inside, and a lost host disk means rebuilding the VMs on it. No alert on the copy count; a lost copy shows as LonghornVolumeFaulted.
- **Physical disks and RAID** are watched through iDRAC ([idrac-snmp.md](idrac-snmp.md)), not through Harvester.
