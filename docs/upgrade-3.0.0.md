# Upgrading to glerp-monitoring 3.0.0 (two charts, every cluster on its own)

3.0.0 splits glerp-monitoring into two charts, and moves every alerting secret into Vault through ESO. Each cluster routes its own alerts and keeps its own logs: nothing is sent between dev and production.

| Chart | Installed on | Holds |
|---|---|---|
| **glerp-monitoring-agent** 1.0.0 | every cluster: dev and production; later the Rancher management cluster (Rancher Apps) and Harvester (rendered, applied with kubectl) | the alert rules the cluster's Prometheus evaluates (storage, node disks, Longhorn, DirectPV, backups and jobs for the daily email, the dead-man ping, Harvester hosts), the recording rules the dashboards read, **the cluster's own alert delivery** (email by severity, Telegram for outages, the daily email, the dead-man ping), and Vector |
| **glerp-monitoring** 3.0.0 | dev and production | site probes and SLA, VictoriaMetrics, dashboards, customer storage alerts, security scans, Maintenance Admin, report server, **Karma, the log stores with log alerts and the log search page, iDRAC hardware alerts** |

Release candidates: `glerp-monitoring 3.0.0-rc.4` and `glerp-monitoring-agent 1.0.0-rc.9`. Rancher lists them only with pre-release versions shown (user avatar, Preferences, Helm Charts: Include Prerelease Versions). The step-by-step rollout, with checks and back-outs, is [rollout.md](rollout.md) (Change Management task huns8akihk).

rc.1 sent every cluster's alerts and logs to production through a third chart, glerp-alerting-hub. That design was dropped before anyone installed it:
- an intake reachable only from the office can't be enforced with this Traefik;
- one cluster's monitoring trouble (a full disk, say) must not reach another;
- logs shouldn't cross the network between clusters.

**glerp-alerting-hub is withdrawn**: don't install it. Its pieces are now in the two charts above.

## How alerts flow in 3.0

- Every cluster's Prometheus evaluates its own rules (from the agent). Every GLerp rule sets `alert_type` and `cluster`.
- Every cluster's own Alertmanager (Rancher Monitoring) delivers them. The agent adds one AlertmanagerConfig:
  - email by severity;
  - Telegram for outages (rules labelled `page: telegram`);
  - the daily email and the weekly "alerting works" email.

  With the dead-man switch turned on, a second, small AlertmanagerConfig pings Google Cloud Monitoring for this cluster ([dead-man-switch.md](dead-man-switch.md)).
- Karma on each cluster reads that cluster's Alertmanager. Dev: `alerts.dev.greenllama.tech:10443`; production: `alerts.greenllama.tech`.
- If production's alerting stops, or the site goes down, its pings to Google stop and Google Cloud Monitoring tells the team. Other clusters can be added; production is the only one with SLAs ([dead-man-switch.md](dead-man-switch.md)).
- Alerts without `alert_type` (Watchdog, Rancher's built-in alerts) aren't emailed, as in 2.x. Karma shows them.

## Logs in 3.0

- Dev and production each keep their own logs, in two VictoriaLogs stores on encrypted volumes:

  | Store | What | Kept | Volume |
  |---|---|---|---|
  | `vlogs` | pod and system logs | 90 days | 50Gi |
  | `vlogs-audit` | Kubernetes and Rancher API audit, SSH and sudo | 365 days | 20Gi |

  Volumes are sized from dev's measured log volume ([logging.md](logging.md), "Sizing").
- The cluster's own Vector (agent) fills them, in-cluster. Customer application logs are not collected.
- A NetworkPolicy per store admits only this namespace (Vector, the log alerts) and Traefik (`victoriaLogs.networkPolicy`, since rc.7). VictoriaLogs has no sign-in of its own.
- Since rc.8, three more services with no sign-in of their own have a NetworkPolicy. Client sites' NetworkPolicies limit only incoming traffic, so without these any pod could reach them.
  - Karma: Traefik only (`karma.networkPolicy`).
  - This cluster's Alertmanager (Rancher Monitoring's): only Rancher Monitoring's namespace and this one (`alertmanagerNetworkPolicy`). Rancher's own Alertmanager pages reach it through the Kubernetes API's proxy, which the policy refuses, so they no longer open. Use Karma. For Alertmanager's API from a shell, use kubectl port-forward.
  - The Pushgateway: this namespace (the scan jobs) and Rancher Monitoring's (Prometheus) (`prometheus-pushgateway.networkPolicy`).
- Log alerts (failed SSH logins, root SSH login, Secret and RBAC changes by people) go to the cluster's own Alertmanager.
- **Log search page:** VictoriaLogs' own search UI, one hostname per store, behind the Google sign-in (`victoriaLogs.ui.hosts`).
- **Log intake** (`ingest.*`, off by default) is for systems with no log store of their own: the Rancher management cluster and Harvester (decided 2026-12-27). It accepts log writes only, into `vlogs-audit`, with a route and password per sender (`ingest.senders`, each a sender's `cluster.name`; default `[rancher, harvester]`), a forced `cluster` field, and rate and size limits (rc.13).

## Secrets: generated or imported by ESO, kept in each cluster's own Vault

No password, token or URL is set in values. Each cluster uses its own Vault (dev's and production's), under `secret/glerp-monitoring/` (`eso.mount`, `eso.path`):

| Vault path | Property | How it gets there | Used by |
|---|---|---|---|
| `smtp` | `password` | copied once from the cluster's 2.x Secret (agent `alertmanager.importExisting.smtp`), or `vault kv put` | agent: `glerp-alerting-smtp` |
| `telegram` | `bot_token` | copied once (`importExisting.telegram`), or `vault kv put` | agent: `glerp-alerting-telegram` |
| `slack` | `webhook_url` | copied once (`importExisting.slack`), or `vault kv put`; only if Slack is used | agent: `glerp-alerting-slack` |
| `deadman` | `url`, `token` | `vault kv put`, from `deadman/gcp/tokens.py` ([dead-man-switch.md](dead-man-switch.md)) | agent: `glerp-deadman-ping` |
| `maintenance-admin` | `password` | generated; basic sign-in mode only | glerp-monitoring |
| `ingest-<sender>` | `password` | generated, when the intake is on | glerp-monitoring |
| `idrac-snmp-username`, `idrac-snmp-password` | `username`, `password` | generated, when iDRAC alerts are on (production) | glerp-monitoring |

- **Copied or generated once.** Every value is written with `IfNotExists`, so a value already in Vault is never overwritten, and reinstalls and upgrades keep it. Uninstalling deletes the Kubernetes Secrets and leaves Vault as it is.
- **No secret is copied between clusters**, and no third Vault is needed.
- **Vault access.** ESO's write role (store `vault-pushwriter`) needs `create`, `read` and `update` on `secret/data/glerp-monitoring/*` and `secret/metadata/glerp-monitoring/*`. ESO reads the path first to see whether it exists, and records itself in the path's metadata. The read role (store `vault-backend`) needs `read` on `secret/data/glerp-monitoring/*`.
- **Without Vault** (the management cluster, Harvester), the agent runs with `eso.enabled: false`, and the receiver Secrets are made by hand ([agent README](https://github.com/green-llama/k8-glerp-monitoring/blob/main/charts/glerp-monitoring-agent/README.md#without-vault)).

Maintenance Admin needs nothing by hand either: sign-in is the Google sign-in, and its Grafana token is made by ESO's Grafana generator (details below).

## Values: where each 2.x setting went

glerp-monitoring 3.0.0 **stops the upgrade** if any moved or renamed setting is still in its values, and names it. Remove them in the same edit, and set them in the chart shown.

| 2.x value (glerp-monitoring) | 3.0.0 |
|---|---|
| `alerts.longhornNode*`, `alerts.longhornVolumeDegradedFor`, `alerts.directpvDriveWarningPct`, `alerts.nodeFilesystem*` | agent, same names |
| `longhorn.*`, `directpv.*` | agent, same names. `directpv.podSelectorKey` and `podSelectorValue` (2.6) are no longer used. `directpv.enabled` is false by default in the agent (true in 2.x): set it to true on clusters with DirectPV (dev, production), or DirectPV stops being scraped. |
| `emailDigest.*` | agent, same names (`schedule`, `heartbeatDay`, ages, `velero`, `rancherBackup`) |
| `healthchecks.*` | agent `deadManSwitch.enabled` and `deadManSwitch.pingEvery`. It pings Google Cloud Monitoring, not healthchecks.io; the URL and token are in Vault (`deadman`) ([dead-man-switch.md](dead-man-switch.md)). |
| `harvester.*` | agent |
| `vector.*` | agent. `vector.sink.auditUrl` is required. `generalUrl` may be left empty, to send only audit and sign-in logs. New: `excludeContainers`, `batchSeconds`. |
| `alertmanager.email.*`, `.telegram.*`, `.slack.*` | agent, without `passwordSecret`, `botTokenSecret` and `webhookSecret` (Vault). New: `alertmanager.consoleUrl` (the Karma link in Telegram messages) and `importExisting`. |
| `karma.publicUrl` | agent `alertmanager.consoleUrl` |
| `karma.alertmanagers`, `karma.existingConfigSecret` | gone: Karma reads this cluster's Alertmanager (`karma.alertmanagerUrl`) |
| `karma.ingress.*` | `karma.host`, `karma.middlewares`, and the top-level `tlsSecretName` |
| `ingest.basicAuthSecret`, `ingest.tlsSecretName`, `ingest.metrics` | gone: generated passwords per sender (`ingest.senders`), the top-level `tlsSecretName`, logs only |
| `victoriaLogs.*` | stays. New: `ui.*` (log search page). Store sizes 50Gi and 20Gi. |
| `snmpExporter.*` | stays. Its credentials come from Vault. |
| `maintenanceAdmin.grafanaToken`, `maintenanceAdmin.auth.password` | removed. Delete them; 3.0.0 refuses to install while they are set. |
| `glerpIssue.*` | both charts (each adds the link to its own rules) |
| `alerts.customerStorage`, `alerts.customerLonghorn*`, `alerts.minioUsage*`, `customers` | stay in glerp-monitoring |

`cluster.name` is **required** in both charts, with the same value in each chart on a cluster. glerp-monitoring's old default (`gl-dev2`) is gone. It becomes the `cluster` label of the cluster's alerts, the subject of its emails, and the cluster of its maintenance-window silences.

## What changes for Maintenance Admin

- **Sign-in:** the user google-mfa signed in, from its `X-Forwarded-User` header. No second password, and each window's silence and Grafana annotation record who made it.
  - A NetworkPolicy lets only pods in `traefik-system` reach the form, so nothing else in the cluster can send that header. If Traefik ran with host networking, the policy would need the node addresses instead (`maintenanceAdmin.networkPolicy.from`).
  - `maintenanceAdmin.auth.mode: basic` is a fallback, with a password ESO generates into Vault (`<eso.path>/maintenance-admin`).
- **Grafana token:** ESO's Grafana generator makes the service account `glerp-maintenance-admin` (Editor) and its token once.
  - It signs in with Grafana's admin login from Rancher Monitoring's Secret `grafana-admin` (`maintenanceAdmin.grafanaAdmin`), in `cattle-monitoring-system`.
  - Rancher's Grafana refuses that login on its API until basic sign-in is turned on: Rancher Monitoring values `grafana.grafana.ini.auth.basic.enabled: true`. The rollout does this first.
  - Only the token is copied to the chart's namespace, through a Role that can read that one Secret.
  - To make a new token, delete the Secret `<release>-maintenance-admin-grafana` in `cattle-monitoring-system`.
  - After the upgrade, delete the old hand-made service account token in Grafana (Administration, Service accounts).
- **Silences** go to the cluster's own Alertmanager, limited to that cluster (a `cluster` matcher).
- **Fixed:** deleting a window now expires its silence. 2.x called `DELETE /api/v2/silences/<id>`, which Alertmanager 0.30 answers with 404, so the silence ran to its end time.

## Other changes

- Every GLerp alert rule sets `cluster` itself (30 rules gained it). Rancher Monitoring's external labels stay as they are, so no series in VictoriaMetrics changes identity.
- Log alerts take `cluster` from the log (Vector sets it on every event).
- The email subject names the cluster: `[GLerp <cluster>]`.
- The ISP outage inhibition matches on `cluster`.
- iDRAC alerts use a ScrapeConfig object with the exporter's module (`files/snmp-idrac.yml`), instead of glerp-monitoring's additional-scrape-configs Secret. Rancher Monitoring's `scrapeConfigSelector` must match `release: rancher-monitoring`. The Telegram message and the GLerp Issue link name the server (`host`), not the iDRAC address.
- Vector drops Rancher's `pushprox-client` logs, a line per scrape and about half of dev's system logs (`vector.excludeContainers`). It sends one request per batch period (`vector.batchSeconds`, 10 s).
- From 2.7.0, for a cluster that skips it (production, 2.6.1 to 3.0.0):
  - Telegram gets outages only.
  - The DirectPV drive alert may fire on its first evaluation.

## Install order on a cluster

1. Agent first.
2. Then the glerp-monitoring upgrade, straight after.

Until glerp-monitoring is upgraded, its 2.x AlertmanagerConfig and the agent's both deliver, so expect a few minutes of duplicate emails rather than a gap. The two charts share no object names, so the agent installs cleanly beside 2.x.

## After the upgrade, clean up

On each cluster, once the agent's `glerp-alerting-smtp` and `glerp-alerting-telegram` are synced and its emails arrive:
- Turn `alertmanager.importExisting` off in the agent.
- Delete the hand-made `alertmanager-smtp-secret` and `telegram-alertmanager-secret` (and `slack-alertmanager-secret`, if any) in `cattle-monitoring-system`.
- Delete the old Grafana service account token that Maintenance Admin used.

Helm keeps old release revisions, and 2.x revisions hold the old Maintenance Admin password and Grafana token in their values. Once the old token is deleted in Grafana they are useless; Helm's revision limit prunes them over time.
