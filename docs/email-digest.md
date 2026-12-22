# Email digest

One scheduled email per cluster listing open problems that can wait until morning. By default it's sent
every day at about 8 AM Central (9 AM in summer). **Nothing open means no email.** It never goes to Telegram or Slack; those keep
only the urgent alerts they have now.

On Mondays a second short email says alerting works. If it stops arriving, that cluster's alerts
aren't reaching you.

| Listed | When |
|---|---|
| Off-site etcd snapshot | No good one for 8 hours |
| Tenant backup (Velero) | Last run failed, or no good one for 26 hours |
| Rancher backup | No good one for 26 hours |
| Job | Running over 6 hours, failed since the last email was due, or over 2 hours late to start |
| Pod | Can't start for 2 hours |
| Volume | Over 90% full |
| Backups can't be checked | Monitoring has lost sight of a backup type |

A problem that fixes itself before the email is sent isn't listed, except a failed job. Settings are
under `emailDigest:` in `values.yaml`.

## Schedule

`emailDigest.schedule` uses cron format: minute, hour, day of month, month, weekday. The time is **UTC**.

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

## Turn it on (dev or production)

1. In Rancher: Apps > `rancher-monitoring` > Edit YAML. Merge the block at the end of this page.
   **Keep any DirectPV entry already in the `resources:` list**, or the drive capacity metrics stop.
   Also check that `alertmanagerConfigMatcherStrategy.type` is `None` (see the README).
2. Upgrade `glerp-monitoring` with `emailDigest.enabled: true`.
3. `kubectl -n cattle-monitoring-system rollout restart deployment rancher-monitoring-kube-state-metrics`
4. To test the same day, set `schedule` to a time about 30 minutes ahead, then set it back.

## Rancher management cluster

This chart isn't installed there. Install only the email digest parts:

1. Check that monitoring is actually running first:
   `kubectl -n cattle-monitoring-system get deploy,sts`. From October to December 2026 every
   `rancher-monitoring` workload on this cluster was scaled to 0, so nothing alerted. Scale them
   back up (or upgrade the app) before going on.
2. Do step 1 above, including the matcher strategy. This cluster has no `longhorn-crypto-*`
   storage class; Prometheus and Grafana use plain `longhorn` here (they hold metrics, not client data).
3. Create the `alertmanager-smtp-secret` secret (see the README).
4. Render and review the templates, then apply them. Use production's email settings
   (`helm -n cattle-monitoring-system get values glerp-monitoring` on production).
   `authUsername` must be the account that owns the app password, and `from` the same account.
   Using the recipient mailbox as the login fails with Gmail `535 Username and Password not accepted`.
5. Change `app.kubernetes.io/managed-by: Helm` to `manual` in the rendered file, since Helm doesn't own these objects.

```bash
for t in alertmanager-config prometheusrule-alerts-email-digest email-digest-rbac; do
  helm template glerp-monitoring charts/glerp-monitoring -s templates/$t.yaml \
    --set cluster.name=rancher --set namespace=cattle-monitoring-system \
    --set directpv.podSelectorValue=unused \
    --set emailDigest.enabled=true --set emailDigest.velero=false --set emailDigest.rancherBackup=true \
    --set alertmanager.email.smarthost=SERVER:587 --set alertmanager.email.to=RECIPIENT \
    --set alertmanager.email.from=SENDER --set alertmanager.email.authUsername=SENDER   # SENDER = the app password's account
done > digest-rancher.yaml
```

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
