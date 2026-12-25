# Upgrading to glerp-monitoring 2.7.0

> **3.0 replaces parts of this.** A cluster going to 3.0 doesn't need 2.7.0 first. In 3.0 each cluster routes its own alerts and keeps its own logs: the central logs, intake route and Harvester remote write planned below were dropped. See [upgrade-3.0.0.md](upgrade-3.0.0.md).

**Release candidate:** `2.7.0-rc.1` is a pre-release for the dev cluster only. Rancher lists it only with pre-release versions shown (user avatar, Preferences, Helm Charts: Include Prerelease Versions). The final `2.7.0` follows after the dev checks below pass; production and the other clusters wait for it.

Each cluster's upgrade is a Change Management task (PROJ-0034), approved before the work. Order: **dev → production → Rancher management (rendered manifests, see docs/email-digest.md) → Harvester**.

## What changes on `helm upgrade` with your current values

| Change | Effect |
|---|---|
| **Telegram/Slack: outages only** | Before, every `severity: critical` alert went to Telegram. Now only rules labelled `page: telegram` do: GLerpSiteDown and ISPConnectivityLost (plus ServerHardwareCritical once SNMP is on). Other critical alerts (storage, Velero) go to email and Karma only. Messages are shorter: alert, site, cluster, start time, Karma link (if `karma.publicUrl` is set). |
| **VeleroBackupFailed is wider** | It now also counts PartiallyFailed backups and manual backups, over the digest's look-back window (max gap days × 24 h + 1 h). It's still in the daily digest. Expect it to show existing partial failures still within that window. |
| **DirectPV is scraped again** | The PodMonitor no longer uses `directpv.podSelectorValue` (its per-install suffix was stale on dev, so DirectPV volume usage had never been collected there). DirectPV usage panels fill in, and DirectPVDriveSpaceWarning can fire for the first time. On dev no volume is above 1 %; check production before upgrading (below). Remove `directpv.podSelectorKey`/`podSelectorValue` from your values; they are ignored. |
| **DirectPVDriveSpaceWarning text** | Names the volume (`volumeID`) instead of an empty "drive". |
| **Node filesystem rules** | Also ignore `ramfs` (systemd credential mounts, size 0). New `NodeFilesystemMetricsMissing` (warning, email) fires when node-exporter's filesystem collector has failed for 30 minutes, because the disk-space alerts go quiet then. On SELinux-enforcing nodes it fires until node-exporter runs as `spc_t`: set that in rancher-monitoring before this upgrade (README, "Node disk metrics"). |
| **ZAP runs fail when they scan nothing** | Before, a ZAP run that produced no report (for example, the site timed out) or could not push its results logged a warning and counted as a success, so scans could stop with no sign. Now the run fails, is retried once, and a failure is listed by JobFailed in the next email digest. On dev the backuptest scan has produced no report since 2026-12-13, so expect it to show there. |
| **Longhorn volume health alerts** | New: `LonghornVolumeFaulted` (critical, 5 min: no healthy copy, the data can't be used) and `LonghornVolumeDegraded` (warning, after `alerts.longhornVolumeDegradedFor`, default 1h: a copy missing longer than a normal rebuild). On dev no volume was degraded or faulted in the 2 days checked (2026-12-24). Detached volumes ("unknown") don't alert. |
| **Disks dashboard** | New dashboard `GLerp Storage — Disks` (linked from Cluster Overview): actual use per Longhorn disk now and over time, allocated versus used per host. New recording rules `glerp:longhorn_disk_usage_bytes`, `glerp:longhorn_disk_capacity_bytes`, `glerp:longhorn_node_scheduled_bytes` go to VictoriaMetrics through the existing `glerp:.*` filter; no remote-write change. Its history starts at the upgrade. |
| **Longhorn disk alerts** | New: `LonghornDiskStorageHigh` / `Critical`, per disk, same thresholds as the node alerts (`alerts.longhornNodeWarningPct` / `CriticalPct`, 80 / 90 %). Only on nodes with more than one Longhorn disk, where the node average can hide one full disk; single-disk nodes stay with the node alerts, so nothing alerts twice. Every dev node has one disk, so it never fires on dev. **Before upgrading production**, check `count by (node) (longhorn_disk_capacity_bytes)` and the fullest disks. On Harvester two disks were 83–85 % full (2026-12-24). |
| **Maintenance windows: deleting one ends its silence** | Before, deleting a window removed its dashboard band and SLA samples but left its Alertmanager silence running to its end time: the server called a path Alertmanager 0.30 answers with 404, and the page said the silence "may have already expired". Now the silence is expired. Not in 2.7.0-rc.1; tested against Alertmanager 0.30 on 2026-12-24. After upgrading, check any window you deleted earlier: its silence may still be active (Alertmanager UI, Silences). |
| **VictoriaMetrics resources** | Defaults raised: CPU limit 200m → 1, memory limit 256Mi → 1Gi, memory request 64Mi → 256Mi. At 256Mi its page cache was squeezed and queries took 2-9 s. The pod restarts once on upgrade. Values you set in `victoriaMetrics.resources` still win. |
| **Longhorn client metrics dropped** | The Longhorn ServiceMonitor now drops `longhorn_rest_client_*` and `longhorn_workqueue_*` at scrape (`longhorn.serviceMonitor.dropMetrics`). On dev that is about 113k series: a quarter of Prometheus and 94 % of VictoriaMetrics. Nothing in this chart uses them. Old series age out of VictoriaMetrics with its retention. |

Everything else in 2.7.0 is **off by default**: Karma, healthchecks.io, iDRAC SNMP, VictoriaLogs, vmalert log alerts, Vector, and the GLerp Issue link (`glerpIssue.baseUrl`). Turning them on, step by step (3.0): [rollout.md](rollout.md).

## Before upgrading production

1. Check DirectPV volume usage, since its alert starts evaluating after the upgrade. A volume over 80 % fires within 15 minutes:
   ```bash
   kubectl get pods -n directpv -o wide --request-timeout=10s | grep node-server   # pod IPs
   # then, from any pod that can reach them:  curl -s http://<podIP>:10443/metrics | grep ^directpv_stats_bytes
   # used / total per volumeID above 0.8 = will alert
   ```
2. Check that the Telegram bot Secret and chat ID are unchanged. Nothing new is needed for Telegram.
3. Keep the current values file and add only what you turn on (see each feature's doc). Avoid `-f values.yaml` together with `--reuse-values`.

## Turning on the new parts (each its own task)

| Part | Needs first | Guide |
|---|---|---|
| Karma | Rancher user + token (Rancher admin), ExternalSecret, Rancher's internal address | docs/karma.md |
| healthchecks.io | one check per Alertmanager; ping URL in Vault → Secret `healthchecks-ping` | values `healthchecks.*` |
| iDRAC hardware | SNMPv3 user + IP filter on each iDRAC; Secret `idrac-snmp-credentials` | docs/idrac-snmp.md |
| Central logs | production: stores + vmalert; other clusters: the intake route (`ingest.*`, top level), then Vector | docs/logging.md |
| Harvester | read-only checks first; then rendered rules and receivers on Harvester, remote write over the same intake route | docs/harvester.md |
| GLerp Issue link | Issue Type "Infrastructure Alert" on greenllama.tech; `glerpIssue.baseUrl` | README, Karma section |
| Alert history and a narrower filter | replace each cluster's remoteWrite keep list (Rancher Monitoring values) with the README's. It forwards exactly what the dashboards read from VictoriaMetrics, plus `ALERTS`: about 1.8k series on dev instead of 122k | README, Installation |

## After upgrading

- `kubectl get prometheusrules -n <namespace>`: all rule objects present; Prometheus `/rules` shows no errors.
- Prometheus `/targets`: the `podMonitor/<namespace>/<release>-directpv` pool has one target per node, all UP.
- Alertmanager `/#/status`: the route tree has `page="telegram"` → messaging-critical before the severity routes.
- Fire a test outage only in an agreed window. Otherwise the next real GLerpSiteDown is the check.
