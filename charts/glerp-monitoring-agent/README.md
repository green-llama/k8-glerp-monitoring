# glerp-monitoring-agent

What every GLerp cluster runs for alerting:
- the alert rules its own Prometheus evaluates, and the recording rules the dashboards read
- Vector for central logs
- the settings that send its alerts to the central Alertmanager on production

It is one of three charts (glerp-monitoring 3.0):

| Chart | Installed on |
|---|---|
| **glerp-monitoring-agent** (this chart) | every cluster: dev, production and the Rancher management cluster through Rancher Apps; Harvester rendered and applied with kubectl |
| glerp-monitoring | dev and production: site probes, dashboards, Maintenance Admin, security scans |
| [glerp-alerting-hub](../glerp-alerting-hub/README.md) | production: where every cluster's alerts are routed and delivered |

Upgrading from glerp-monitoring 2.x: [docs/upgrade-3.0.0.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/upgrade-3.0.0.md).

## What it holds

| Rules | Alerts |
|---|---|
| storage | `NodeFilesystemSpaceWarning`, `NodeFilesystemSpaceCritical`, `NodeFilesystemMetricsMissing`; Longhorn `LonghornNodeStorageHigh`, `LonghornNodeStorageCritical`, `LonghornDiskStorageHigh`, `LonghornDiskStorageCritical`, `LonghornVolumeFaulted`, `LonghornVolumeDegraded`; `DirectPVDriveSpaceWarning` |
| daily email | `EtcdSnapshotMissed`, `VeleroBackupFailed`, `VeleroBackupMissed`, `VeleroNeverSucceeded`, `RancherBackupMissed`, `BackupsNotMeasured`, `JobStuck`, `JobFailed`, `ScheduledJobOverdue`, `PodStuckStarting`, `VolumeNearlyFull`, and the weekly `AlertingWorks` |
| dead-man switch | `HealthchecksPing`, always firing |
| Harvester | `HarvesterHostDown` (Harvester render only) |

It also holds:
- Recording rules for the Disks, storage and capacity dashboards.
- Monitors for Longhorn, DirectPV and Velero.
- Vector (off until enabled).

Every rule sets `alert_type` and `cluster` (from `cluster.name`), so the central Alertmanager can route the alert and every message names the cluster. The thresholds are in `alerts`.

## Install shapes

`cluster.name` is required. Use the same value in every chart on the cluster.

| Cluster | How | Values beyond the defaults |
|---|---|---|
| production | Rancher Apps, namespace `glerp-monitoring` | `cluster.name`, `directpv.enabled: true`. No forwarding: production's Prometheus already sends to the central Alertmanager. |
| dev | Rancher Apps, namespace `glerp-monitoring` | `cluster.name: devl-pec-cluster`, `directpv.enabled: true`, `forwarding.enabled: true`, `ingestClient: {username: dev, eso: {enabled: true}}` |
| Rancher management | Rancher Apps on the `local` cluster, namespace `cattle-monitoring-system` | `namespace: cattle-monitoring-system`, `emailDigest.rancherBackup: true`, `forwarding.enabled: true`, `ingestClient.username: management` (Secret made by hand) |
| Harvester | rendered with `helm template` and applied with kubectl (no Helm releases on the appliance) | [docs/harvester.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/harvester.md) |

The daily email's schedule (`emailDigest.schedule`) must match the hub's.

## Alert forwarding (every cluster but production)

With `forwarding.enabled`, the chart makes a Secret `glerp-alert-forwarding` in Rancher Monitoring's namespace. It holds a Prometheus Alertmanager entry: production's intake route, with basic auth read from a mounted file. Alerts that arrive without a `cluster` label get `cluster.name`.

Prometheus uses the Secret once Rancher Monitoring's values say so. Prometheus restarts once.

```yaml
prometheus:
  prometheusSpec:
    secrets: [glerp-ingest-client]
    additionalAlertManagerConfigsSecret: {name: glerp-alert-forwarding, key: alertmanagers.yaml}
```

The cluster's own Alertmanager stays as Rancher installs it and routes nothing for GLerp.

If production can't be reached, Prometheus keeps sending the alerts again until it can. This cluster's healthchecks.io check goes red meanwhile, and production's does too if its Alertmanager is down.

## The intake password

Forwarding, Vector and Harvester's remote write sign in with this cluster's sender name and password. They read them from a Secret `glerp-ingest-client` (keys `username` and `password`). The password is generated once in production's Vault by glerp-alerting-hub, and each cluster gets a copy:

- **With ESO and its own Vault** (dev): copy the password once into this cluster's Vault, at `secret/glerp-monitoring/ingest-<username>`. Then set `ingestClient.eso.enabled: true`. The chart's ExternalSecret makes the Secret in both namespaces.
- **Without Vault** (management, Harvester): create the Secret once, from production's Vault, in Rancher Monitoring's namespace.

The commands are in the hub's README, under "Senders".

## Central logs (Vector)

```yaml
vector:
  enabled: true
  sink:
    # production: the hub's stores in the cluster, no password
    generalUrl: http://glerp-alerting-hub-vlogs.glerp-monitoring.svc:9428
    auditUrl: http://glerp-alerting-hub-vlogs-audit.glerp-monitoring.svc:9428
    # other clusters, through the intake route:
    # generalUrl: https://ingest.greenllama.tech/vlogs
    # auditUrl: https://ingest.greenllama.tech/vlogs-audit
    # basicAuthSecret: glerp-ingest-client
```

Vector runs on every node and collects:
- logs of the platform namespaces in `vector.namespaces`
- the Kubernetes audit log, on control-plane nodes
- SSH and sudo from the journal

Every event gets a `cluster` field. Client application logs are not collected. Vector needs host paths, so its namespace must allow privileged pods. More in [docs/logging.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/logging.md).

## Tests

[tests/README.md](tests/README.md) runs the alert rule tests with promtool, and Vector's tests.
