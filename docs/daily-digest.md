# Daily digest

One email a day per cluster, at about 8 AM Central (9 AM in summer), listing open problems that can
wait until morning. **Nothing open means no email.** It never goes to Telegram or Slack; those keep
only the urgent alerts they have now.

On Mondays a second short email says alerting works. If it stops arriving, that cluster's alerts
aren't reaching you.

| Listed | When |
|---|---|
| Off-site etcd snapshot | No good one for 8 hours |
| Tenant backup (Velero) | Last run failed, or no good one for 26 hours |
| Rancher backup | No good one for 26 hours |
| Job | Running over 6 hours, failed since the last email, or over 2 hours late to start |
| Pod | Can't start for 2 hours |
| Volume | Over 90% full |
| Backups can't be checked | Monitoring has lost sight of a backup type |

A problem that fixes itself before the email is sent isn't listed, except a failed job. Settings are
under `digest:` in `values.yaml`.

## Turn it on (dev or production)

1. In Rancher: Apps > `rancher-monitoring` > Edit YAML. Merge the block at the end of this page.
   **Keep any DirectPV entry already in the `resources:` list**, or the drive capacity metrics stop.
   Also check that `alertmanagerConfigMatcherStrategy.type` is `None` (see the README).
2. Upgrade `glerp-monitoring` with `digest.enabled: true`.
3. `kubectl -n cattle-monitoring-system rollout restart deployment rancher-monitoring-kube-state-metrics`
4. To test the same day, set `startTime` and `endTime` to a window starting soon, then set them back.

## Rancher management cluster

This chart isn't installed there. Install only the digest parts:

1. Do step 1 above, including the matcher strategy.
2. Create the `alertmanager-smtp-secret` secret (see the README).
3. Render and review the two templates, then apply them. Use production's email settings.

```bash
for t in alertmanager-config prometheusrule-alerts-digest digest-rbac; do
  helm template glerp-monitoring charts/glerp-monitoring -s templates/$t.yaml \
    --set cluster.name=rancher --set namespace=cattle-monitoring-system \
    --set directpv.podSelectorValue=unused \
    --set digest.enabled=true --set digest.velero=false --set digest.rancherBackup=true \
    --set alertmanager.email.smarthost=SERVER:587 --set alertmanager.email.to=RECIPIENT \
    --set alertmanager.email.from=SENDER --set alertmanager.email.authUsername=SENDER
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
