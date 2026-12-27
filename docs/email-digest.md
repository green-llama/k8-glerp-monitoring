# Email digest

One scheduled email per cluster, listing that cluster's open problems that can wait until morning.
The subject names the cluster: `[GLerp <cluster>] Email digest: <n> open`. By default it's sent every day
at about 8 AM Central (9 AM in summer). **Nothing open means no email.** It never goes to Telegram or
Slack; those keep only the urgent alerts.

On Mondays each cluster sends a second short email, `[GLerp <cluster>] Weekly check: alerting works`. If a
cluster's email doesn't arrive, that cluster's alerts aren't reaching you.

Since glerp-monitoring 3.0 the checks and the email both come from glerp-monitoring-agent on each
cluster (`emailDigest`), through that cluster's own Alertmanager.

| Listed | When |
|---|---|
| Off-site etcd snapshot | No good one for 8 hours |
| Tenant backup (Velero) | Last run failed, or no good one for 26 hours |
| Rancher backup | No good one for 26 hours |
| Job | Running over 6 hours, failed since the last email was due, or over 2 hours late to start |
| Pod | Can't start for 2 hours |
| Volume | Over 90% full |
| Backups can't be checked | Monitoring has lost sight of a backup type |

A problem that fixes itself before the email is sent isn't listed, except a failed job. The schedule,
`heartbeatDay`, the thresholds and which backups each cluster has are under `emailDigest:` in
glerp-monitoring-agent.

## Schedule

`emailDigest.schedule` uses cron format: minute, hour, day of month, month, weekday. The time is **UTC**.
The agent's rules use it to decide what counts as failed since the last email, and its
AlertmanagerConfig to decide when to send.

| Schedule | Sent |
|---|---|
| `"0 14 * * *"` | Every day (default) |
| `"0 14 * * 1-5"` | Monday to Friday |
| `"0 14 * * 1,4"` | Monday and Thursday |
| `"0 14 * * 1"` | Mondays |
| `"0 14 */3 * *"` | Every 3 days, starting again on the 1st of each month |

- Set the day of the month or the weekday, not both. The month must be `*`, and the time must be one
  exact time, 23:30 or earlier. Anything else stops the install with a message.
- Alertmanager sends the email within 30 minutes of that time.
- **With fewer emails, a missed backup can go unnoticed for longer**, and a backup that failed but worked
  the next day isn't listed. Failed jobs stay listed until the next email is due.
- The Monday "alerting works" email doesn't follow this schedule, only its time. Change the day with
  `heartbeatDay`.

## Turn it on (each cluster)

1. In Rancher: Apps > `rancher-monitoring` > Edit YAML. Merge the block at the end of this page.
   **Keep any DirectPV entry already in the `resources:` list**, or the drive capacity metrics stop.
2. glerp-monitoring-agent: `emailDigest.enabled: true` (the default), with `velero` and
   `rancherBackup` set to what the cluster has.
3. `kubectl -n cattle-monitoring-system rollout restart deployment rancher-monitoring-kube-state-metrics`
4. To test the same day, set `schedule` in the agent to a time about 30 minutes ahead, then set it
   back.

## Rancher management cluster

Decided (owner, 2026-12-27): the management cluster gets glerp-monitoring-agent through Rancher Apps and
routes its own alerts like the other clusters, with `eso.enabled: false` and its receiver Secrets made by
hand (no Vault there; agent README, "Without Vault"). Steps, under its own change task:

Done 2026-12-27 (change task 6qk9bgpv4v): agent 1.0.0-rc.12 as cluster `rancher`; the 2.6.1 objects
applied by hand are removed. Kept for a rebuild:

1. Check that monitoring is actually running first:
   `kubectl -n cattle-monitoring-system get deploy,sts`. From October to December 2026 every
   `rancher-monitoring` workload on this cluster was scaled to 0, so nothing alerted. Scale them
   back up (or upgrade the app) before going on. That includes the four `pushprox-*-proxy`
   Deployments: they were still at 0 after the rest came back on 2026-12-21, so etcd, the
   scheduler, the controller-manager and kube-proxy couldn't be scraped (TargetDown and false
   etcdMembersDown / etcdInsufficientMembers) until 2026-12-27. An app upgrade doesn't scale
   them back up. Also set node-exporter to `spc_t` (README, "Node disk metrics").
2. Do step 1 above. This cluster has no `longhorn-crypto-*` storage class; Prometheus and Grafana use
   plain `longhorn` here (they hold metrics, not client data).
3. Install the agent with `namespace: cattle-monitoring-system`, `eso.enabled: false`,
   `emailDigest.rancherBackup: true`, and `emailDigest.velero` only if the cluster runs Velero.
4. Remove the 2.x objects applied by hand for the digest (`app.kubernetes.io/managed-by=manual`), and
   the cluster's old hand-made AlertmanagerConfig once the agent's routes deliver.

## Settings for `rancher-monitoring`

```yaml
kube-state-metrics:
  customResourceState:
    enabled: true
    config:
      spec:
        resources:
          - groupVersionKind: {group: k3s.cattle.io, version: v1, kind: ETCDSnapshotFile}
            labelsFromPath:
              snapshot: [metadata, name]
              node: [spec, nodeName]
            metrics:
              - name: etcd_snapshot_created_timestamp
                help: When the etcd snapshot was taken
                each: {type: Gauge, gauge: {path: [status, creationTime]}}
              - name: etcd_snapshot_ready
                help: 1 if the etcd snapshot completed
                each: {type: Gauge, gauge: {path: [status, readyToUse], nilIsZero: true}}
          - groupVersionKind: {group: velero.io, version: v1, kind: Schedule}
            labelsFromPath:
              schedule: [metadata, name]
            metrics:
              - name: velero_schedule_created_timestamp
                help: When the Velero schedule was created
                each: {type: Gauge, gauge: {path: [metadata, creationTimestamp]}}
          - groupVersionKind: {group: resources.cattle.io, version: v1, kind: Backup}
            labelsFromPath:
              backup: [metadata, name]
              type: [status, backupType]
            metrics:
              - name: rancher_backup_last_snapshot_timestamp
                help: When the Rancher backup last completed
                each: {type: Gauge, gauge: {path: [status, lastSnapshotTs]}}
```
