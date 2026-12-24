# Central logs: VictoriaLogs + Vector

Since glerp-monitoring 3.0, the clusters' system logs, the Kubernetes API audit log, and SSH and sudo logins can be kept in one place and alerted on:
- **VictoriaLogs** stores the logs. It runs on production only, on encrypted volumes (glerp-alerting-hub, `victoriaLogs`).
- **Vector** collects the logs. It runs on every node of every cluster that sends them (glerp-monitoring-agent, `vector`).
- **vmalert** runs saved log queries and sends alerts to production's Alertmanager (glerp-alerting-hub, `victoriaLogs.alerts`). Log alerts show up in Karma and the email like any other alert.

All three are off by default.

Vector adds a `cluster` field to every event, from the agent's `cluster.name`. The log alerts group by it, so each alert names the cluster where the event happened. vmalert deliberately has no `-external.label` for `cluster`. A test on 2026-12-24 showed that vmalert then overwrites the log's own `cluster` with its own, and moves the real one to `exported_cluster`.

## What is kept, and for how long

| Store | Holds | Kept |
|---|---|---|
| `vlogs` | pod logs from the system namespaces (`vector.namespaces`: kube-system, Rancher, Longhorn, Velero, Traefik, Vault, ESO, cert-manager, Istio, glerp-monitoring) | 90 days |
| `vlogs-audit` | Kubernetes API audit log (control-plane nodes); Rancher's API audit log (management cluster, `rancher-audit-log` sidecar); sshd, sudo and su from each node's journal | 1 year |

VictoriaLogs has one retention period per instance, which is why there are two stores. Each store also deletes its oldest data before its volume is 85 % full (`victoriaLogs.maxDiskUsagePercent`), whatever the retention.

**Not collected:**
- Customer site logs. Pods in customer namespaces are dropped at the collector, and Vector's unit tests check this.
- Request and response bodies from the audit log. Vector keeps the metadata only: who, what verb, which object, result code. It deletes `requestObject` and `responseObject` before sending, so Secret and ConfigMap contents never reach the store. This holds whatever level the cluster's audit policy logs at, and a unit test checks it.
- Request and response bodies and headers from Rancher's audit log. Vector keeps an allow-list of metadata fields (audit ID, URI, user, verb/method, response code, timestamps, source address) and drops everything else, whatever `AUDIT_LEVEL` Rancher runs at. A unit test checks this too.

Both stores use the encrypted StorageClass (`victoriaLogs.storageClass`, default `longhorn-crypto-mariadb-rwo`).

## Log alerts

| Alert | Query (store `vlogs-audit`) | Every | Severity |
|---|---|---|---|
| SSHLoginFailuresHigh | ≥ `sshFailuresPer5m` (10) failed SSH logins on one host | 5 min | warning: email + Karma |
| SSHRootLogin | an accepted SSH login as root | 5 min | warning: email + Karma |
| SecretsOrPermissionsChangedByPerson | a person (not a `system:` account) created, changed or deleted a Secret, Role, RoleBinding, ClusterRole or ClusterRoleBinding | 15 min | info: one email (repeats weekly at most) + Karma |

The labels are plain (`host`, `user`, `verb`, `resource`, `namespace`, `cluster`), so Karma filters and silences work on them. Add your own rules under `victoriaLogs.alerts.rules`; they are vmalert groups with `type: vlogs` and LogsQL queries ending in `| stats …`.

vmalert aligns each run to its interval. The 5-minute group that runs at 10:07 looks at 10:00–10:05. So a log alert can come up to two intervals after the log line: about 10 minutes for SSH, 30 minutes for the audit rule. No window is skipped.

## Install

### 1. Production: the stores, the alerts, the collector

glerp-alerting-hub:

```yaml
victoriaLogs:
  enabled: true
  stores:                       # start small; measured dev volume decides the final size
    - {name: vlogs, retention: 90d, size: 20Gi}
    - {name: vlogs-audit, retention: 365d, size: 20Gi}
  alerts:
    enabled: true
```

glerp-monitoring-agent on production, sending to the stores inside the cluster:

```yaml
vector:
  enabled: true
  sink:
    generalUrl: http://glerp-alerting-hub-vlogs.glerp-monitoring.svc:9428
    auditUrl: http://glerp-alerting-hub-vlogs-audit.glerp-monitoring.svc:9428
```

Vector needs host paths (`/var/log`, the RKE2 audit log, the journal), runs as root with only `DAC_READ_SEARCH`, and needs a ClusterRole to read pod and namespace metadata. The namespace must allow privileged pods: Pod Security level `privileged`, or no PSA enforce label.

The API audit log exists only if the cluster writes one. That is G-10 part 1 (PROJ-0032 card psev6ftvi0): the RKE2 audit policy, rolled out dev → mgmt → prod. Until then the audit file source simply finds nothing. The same card turns on Rancher's own API audit log (Rancher chart: `auditLog.level: 1`, `auditLog.destination: sidecar`, plus `auditLog.enabled: true` on chart versions that have it). Vector picks up its sidecar output on the management cluster with no extra setting.

### 2. Other clusters (dev, Rancher management)

They send through production's intake route (glerp-alerting-hub, `ingest`), which also carries their alerts. For logs it accepts **inserts only**: nobody can query logs through it. Each cluster signs in with its own generated password, from the Secret `glerp-ingest-client` that its glerp-monitoring-agent already uses for alerts. How each cluster gets that Secret is in the hub's README, under "Senders". On each sending cluster:

```yaml
vector:
  enabled: true
  sink:
    generalUrl: https://ingest.greenllama.tech/vlogs
    auditUrl: https://ingest.greenllama.tech/vlogs-audit
    basicAuthSecret: glerp-ingest-client    # keys: username, password
```

Vector reads that Secret as mounted files. Vector 0.64 no longer expands `${VAR}` in its config, so environment variables will not work here. If production can't be reached, each node buffers up to `vector.bufferBytes` (512 MiB) on disk and sends it later.

### 3. Harvester (planned)

Harvester has its own logging (the Logging Operator in `cattle-logging-system`). It will send to the same intake route through its HTTP output, as JSON lines (`/vlogs-audit/insert/jsonline`), with the `harvester` password and a `cluster` field. Nothing extra gets installed on the appliance. The plan and the checks to run first are in [harvester.md](harvester.md).

## Searching logs

For now, port-forward and use the built-in web UI:

```bash
kubectl -n glerp-monitoring port-forward svc/glerp-alerting-hub-vlogs-audit 9428:9428
# open http://localhost:9428/select/vmui
```

Examples (LogsQL):
- `{log_source="k8s-audit"} objectRef.resource:secrets -user.username:~"^system:"`: Secret access by people
- `{log_source="auth", host="dev-pec-cn01"} "Accepted"`: SSH logins on one node
- `{log_source="k8s", namespace="velero"} error`: Velero errors

A Grafana data source behind Google sign-in comes next, so staff can search without kubectl.

## Checks after install

- Both StatefulSets are Running, and each PVC uses the encrypted class: `kubectl get pvc -n glerp-monitoring`.
- The stores have the right retention: `kubectl logs glerp-alerting-hub-vlogs-audit-0 | grep retentionPeriod`.
- Logs arrive: in vmui, `* | stats by (log_source, cluster) count()` over the last 15 minutes lists every cluster.
- Each Vector pod logs no `error` lines: `kubectl logs ds/glerp-monitoring-agent-vector` on each cluster.
- vmalert loaded the rules: port-forward `svc/glerp-alerting-hub-vmalert-logs` 8880, then open `/api/v1/rules`.

## How it was tested (2026-12-24, dev, namespace glerp-alerting-dev)

- `vector validate` on the rendered config for each combination: default, without the journal, without the audit log, and with remote sinks plus basic auth. `vector test` passes `tests/vector/vector_test.yaml` (7 tests; see `charts/glerp-monitoring-agent/tests/README.md`).
- Both stores ran on 2 Gi encrypted volumes, alongside vmalert pointed at a test Alertmanager. A test Vector ran the chart's transforms over sample audit and SSH lines from a ConfigMap.
- In the store, the audit events had metadata only. A search for the sample password found nothing.
- The built-in rules `SSHLoginFailuresHigh` and `SecretsOrPermissionsChangedByPerson` fired from the samples, each at its first aligned run. The second fired once for each change made by a person and ignored the system account's read. Both reached the test Alertmanager on the email route. Two test rules (1-minute interval, same queries) also sent their email to the test inbox (Mailpit). `SSHRootLogin` was loaded but not triggered (no root login in the samples).
- 3.0, 2026-12-24: one audit event from another cluster went into the test store. The test vmalert, which still had `-external.label=cluster=…`, fired `SecretsOrPermissionsChangedByPerson` at its next aligned run. But the alert carried vmalert's own cluster, with the event's in `exported_cluster`. That is why the hub's vmalert sets no external label.
- **Not yet run on real nodes:** the Vector DaemonSet with host paths and the ClusterRole. It needs cluster-wide rights, so it is tested on the dev cluster during the rollout (huns8akihk step 10). The intake route's paths and passwords were tested with copies of the route on Traefik 2.11 and 3.6.
