# glerp-monitoring-agent

What every GLerp cluster runs for alerting:
- the alert rules its own Prometheus evaluates, and the recording rules the dashboards read
- the GLerp storage dashboards (Cluster Overview, Namespace Breakdown, Customer Report, Capacity Planning, Disks), the same on every cluster (`grafana.dashboards.enabled`, on by default)
- its own alert delivery: email by severity, Telegram for outages, the daily email, the dead-man ping to Google Cloud Monitoring
- Vector, for the cluster's logs

Each cluster routes its own alerts with its own Alertmanager (Rancher Monitoring). Nothing is sent to another cluster.

| Chart | Installed on |
|---|---|
| **glerp-monitoring-agent** (this chart) | every cluster, through Rancher Apps: dev, production, the Rancher management cluster and Harvester |
| [glerp-monitoring](https://github.com/green-llama/k8-glerp-monitoring/blob/main/README.md) | dev and production: site probes, dashboards, Maintenance Admin, security scans, Karma, the log stores and log search, iDRAC alerts |

Upgrading from glerp-monitoring 2.x: [docs/upgrade-3.0.0.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/upgrade-3.0.0.md). The rollout: [docs/rollout.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/rollout.md).

## What it holds

| Rules | Alerts |
|---|---|
| storage | `NodeFilesystemSpaceWarning`, `NodeFilesystemSpaceCritical`, `NodeFilesystemMetricsMissing`; Longhorn `LonghornNodeStorageHigh`, `LonghornNodeStorageCritical`, `LonghornDiskStorageHigh`, `LonghornDiskStorageCritical`, `LonghornVolumeFaulted`, `LonghornVolumeDegraded`; `DirectPVDriveSpaceWarning` |
| daily email | `EtcdSnapshotMissed`, `VeleroBackupFailed`, `VeleroBackupMissed`, `VeleroNeverSucceeded`, `RancherBackupMissed`, `BackupsNotMeasured`, `JobStuck`, `JobFailed`, `ScheduledJobOverdue`, `PodStuckStarting`, `VolumeNearlyFull`, and the weekly `AlertingWorks` |
| dead-man switch | `DeadManSwitch`, always firing (when `deadManSwitch.enabled`), except while every email fails |
| Harvester | `HarvesterHostDown` (`harvester.enabled`) |

It also holds:
- an AlertmanagerConfig with this cluster's routes and receivers;
- recording rules for the Disks, storage and capacity dashboards, and those dashboards, in Rancher Monitoring's Grafana, next to its own dashboards. (The ConfigMap carries `grafana_folder: GLerp Monitoring`; Rancher Monitoring's sidecar uses it only if its `folderAnnotation` and `foldersFromFilesStructure` are set, which they aren't by default.) Long-term panels read VictoriaMetrics where glerp-monitoring runs it (dev, production) and the cluster's Prometheus elsewhere (the management cluster, Harvester), whose history is as long as its retention. Panels for MinIO or DirectPV say "Not on this cluster" where those don't run. A "Health now" row on the Disks dashboard lists disks not ready or not schedulable and degraded or faulted volumes (on Harvester, VM disks);
- monitors for Longhorn, DirectPV and Velero;
- Vector (off until enabled).

Every rule sets `alert_type` and `cluster` (from `cluster.name`), so the routes can pick it up and every message names the cluster. The thresholds are in `alerts`.

## Install shapes

`cluster.name` is required. Use the same value in every chart on the cluster.

| Cluster | How | Values beyond the defaults |
|---|---|---|
| dev, production | Rancher Apps, namespace `glerp-monitoring` | `cluster.name`, `alertmanager.*`, `directpv.enabled: true`, Vector to the cluster's own stores ([rollout](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/rollout.md)) |
| Rancher management (installed 2026-12-27) | Rancher Apps on the `local` cluster, namespace `cattle-monitoring-system` | `cluster.name: rancher`, `namespace: cattle-monitoring-system`, `eso.enabled: false`, `emailDigest: {rancherBackup: true, velero: false}`, Secrets by hand |
| Harvester (installed 2026-12-27) | Rancher Apps on the `harvester` cluster, namespace `cattle-monitoring-system` | `cluster.name: harvester`, `namespace: cattle-monitoring-system`, `eso.enabled: false`, `harvester.enabled: true`, `emailDigest.enabled: false`, `longhorn.enabled: false`, `alerts.nodeFilesystemExcludeMountpoints`, Secrets by hand ([docs/harvester.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/harvester.md)) |

## Before installing

- Rancher Monitoring, with Alertmanager's `alertmanagerConfigMatcherStrategy` set to `None` (the install notes show how). Otherwise the operator limits the routes to alerts labelled with its own namespace, and nothing GLerp is delivered.
- With `eso.enabled` (the default): External Secrets Operator, with two ClusterSecretStores on this cluster's Vault:
  - a read store (`eso.readStore`, default `vault-backend`), whose role may read `secret/data/glerp-monitoring/*`;
  - a write store (`eso.pushStore`, default `vault-pushwriter`), used only by `importExisting`. Its role may `create`, `read` and `update` `secret/data/glerp-monitoring/*` and `secret/metadata/glerp-monitoring/*`.

## Alert delivery

| What | Goes to |
|---|---|
| every GLerp alert (`alert_type` set) | email; critical repeats every 2 h, warning every 4 h, info every 5 days |
| outages (rules labelled `page: telegram`) | also Telegram, and Slack if enabled: a short message with the alert, site or server, cluster, start time, and the Karma link (`alertmanager.consoleUrl`) |
| the daily email (`alert_type: emaildigest`) | one email at `emailDigest.schedule`, listing everything open |
| the weekly check (`alert_type: heartbeat`) | one email on `emailDigest.heartbeatDay`: alerting works |
| `DeadManSwitch` | a ping to Google Cloud Monitoring, every `deadManSwitch.pingEvery` |

Alerts without `alert_type` (Watchdog, Rancher's built-in alerts) aren't emailed; Karma shows them.

**Email.** Set `alertmanager.email` (`smarthost`, `from`, `to`, `authUsername`). The password is in Vault at `smtp`. With Gmail and 2-Step Verification it must be an App Password, and `from` must be the account that owns it (or a verified "Send mail as" alias). Using the recipient mailbox as the login fails with `535 Username and Password not accepted`.

**Telegram.** For a new bot:
1. Message `@BotFather` on Telegram, send `/newbot`, and keep the bot token.
2. Add the bot to the group, and get the group's chat ID (add `@userinfobot` to the group). Group IDs are negative numbers.
3. Put the token in Vault (see "Putting a value by hand"): property `bot_token` at `secret/glerp-monitoring/telegram`.
4. Set `alertmanager.telegram: {enabled: true, chatId: <chat id>}`.

**Slack**, if wanted:
1. Make an incoming webhook (Slack, Manage apps, Incoming Webhooks) for the channel.
2. Put its URL in Vault (see "Putting a value by hand"): property `webhook_url` at `secret/glerp-monitoring/slack`.
3. Set `alertmanager.slack: {enabled: true, channel: "#alerts"}`.

The operator accepts the AlertmanagerConfig only once every Secret it names exists. While the SMTP Secret is missing, it skips the whole config and logs why.

## Secrets

No password, token or URL goes in values. With `eso.enabled`, they live in this cluster's Vault under `secret/glerp-monitoring/` (`eso.mount`, `eso.path`), and ESO makes the Kubernetes Secrets in Rancher Monitoring's namespace:

| Vault path | Property | Gets there by | Kubernetes Secret (key) |
|---|---|---|---|
| `smtp` | `password` | imported once, or put by hand | `glerp-alerting-smtp` (`password`) |
| `telegram` | `bot_token` | imported once, or put by hand | `glerp-alerting-telegram` (`bot_token`) |
| `slack` | `webhook_url` | imported once, or put by hand | `glerp-alerting-slack` (`webhook_url`) |
| `deadman` | `url`, `token` | put by hand | `glerp-deadman-ping` (`url`, `token`) |

**Imported values.** `alertmanager.importExisting` copies the cluster's existing hand-made Secrets (from glerp-monitoring 2.x) into Vault, with a PushSecret:
- The copy is made once (`updatePolicy: IfNotExists`), and a value already in Vault wins.
- The PushSecret never deletes from Vault (`deletionPolicy: None`).
- The defaults are 2.x's Secret names: `alertmanager-smtp-secret`/`smtp_auth_password`, `telegram-alertmanager-secret`/`bot_token`, `slack-alertmanager-secret`/`webhook_url`.

Turn the import off after the first install, then delete the old Secrets.

**Putting a value by hand.** Never put it on the command line, where it would stay in the shell history. Read it at a hidden prompt, and hand it to Vault on standard input without a newline. Vault keeps whatever it reads, so a pasted value followed by Enter would be stored with a newline and fail to sign in.

```bash
read -rs -p 'Value: ' V; echo; printf %s "$V" | vault kv put secret/glerp-monitoring/smtp password=-; unset V
```

The same with `telegram bot_token=-` or `slack webhook_url=-`. `vault kv put` replaces every property at that path; these paths hold one each. The dead-man path holds two: [dead-man-switch.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/dead-man-switch.md), step 7.

ESO reads Vault again every `eso.refreshInterval` (1 hour). To pick up a change now:

```bash
kubectl -n cattle-monitoring-system annotate externalsecret glerp-alerting-smtp force-sync="$(date +%s)" --overwrite
```

## Without Vault

On a cluster without Vault (the Rancher management cluster, Harvester), set `eso.enabled: false` and make the Secrets yourself, in Rancher Monitoring's namespace, before installing. Each value is read at a hidden prompt and passed on standard input without a newline, so it never appears on a command line:

```bash
s() { read -rs -p "$1: " V; echo; printf %s "$V" | kubectl -n cattle-monitoring-system create secret generic "$1" --from-file="$2"=/dev/stdin; unset V; }
s glerp-alerting-smtp password
s glerp-alerting-telegram bot_token      # if Telegram is on
```

The dead-man Secret has two keys: [dead-man-switch.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/dead-man-switch.md), step 7.

## Dead-man switch

When `deadManSwitch.enabled`, this cluster's Alertmanager pings the glerp-deadman service on Google Cloud Run every `deadManSwitch.pingEvery` (5 minutes), with this cluster's own token. When the pings stop for 15 minutes, Google Cloud Monitoring alerts the team by itself. That covers this cluster, its Prometheus, its Alertmanager or the site's internet being down. `DeadManSwitch` also stops while every email tried in the last 30 minutes failed, so broken email is reported too.

The ping URL and token: Vault `secret/glerp-monitoring/deadman`, properties `url` and `token`, or, without Vault, the Secret `glerp-deadman-ping`, keys `url` and `token`. The ping has its own small AlertmanagerConfig, so a missing Secret stops only the ping: Google alerts, and email and Telegram carry on.

Setup on the Google side, what the alert means, and how to snooze it: [docs/dead-man-switch.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/dead-man-switch.md).

## Logs (Vector)

```yaml
vector:
  enabled: true
  sink:
    # dev and production: the cluster's own stores (glerp-monitoring), no password
    generalUrl: http://glerp-monitoring-vlogs.glerp-monitoring.svc:9428
    auditUrl: http://glerp-monitoring-vlogs-audit.glerp-monitoring.svc:9428
```

Vector runs on every node and collects:
- logs of the platform namespaces in `vector.namespaces`, except the containers in `vector.excludeContainers` (default `pushprox-client` and `pushprox-proxy`, which write a line per scrape), and except the info and debug lines of `vector.warningsOnlyContainers` (default `longhorn-manager`, `longhorn-csi-plugin`, `prometheus-adapter`, `karma`: their warnings and errors are kept);
- the Kubernetes audit log, on control-plane nodes;
- Sign-in and privilege lines from the journal: the syslog facilities auth and authpriv (SSH, sudo, su, PAM, logind).

Every event gets a `cluster` field. Client application logs are not collected: Vector watches only the pods in `vector.namespaces` (plus `cattle-system`, for Rancher's audit log), so it never opens other namespaces' log files. Terminal colour codes are removed from pod log lines, so searches such as `ERR` match Traefik's lines. Pod log lines over `vector.maxLineBytes` (256 KiB) are cut, with a `..TRUNCATED` suffix. Vector runs `vector.threads` (2) worker threads and copies only the namespace, pod, container and node names onto each line, so its memory doesn't grow with the node's size or labels. Vector sends one request per sink every `vector.batchSeconds` (10 s), and buffers up to `vector.bufferBytes` per node on disk while a store is unreachable. It needs host paths, so its namespace must allow privileged pods. It runs with the SELinux type `spc_t`: with a container's own type, SELinux stops it writing its checkpoint directory on the node and reading the node's logs.

A cluster without stores of its own can send only its audit and sign-in logs to another cluster's log intake: `auditUrl: https://<intake host>/<cluster.name>`, `basicAuthSecret` (a Secret with `username` and `password`), no `generalUrl`, and `heartbeatSeconds: 300`, a heartbeat per host that the intake's `LogSenderSilent` alert watches. The management cluster and Harvester will do this (owner decision 2026-12-27), each under its own Change Management task. More in [docs/logging.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/logging.md).

## Tests

[tests/README.md](tests/README.md) runs the alert rule tests with promtool, and Vector's tests.
