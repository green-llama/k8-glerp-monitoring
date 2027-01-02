# Logs: VictoriaLogs + Vector, per cluster

Since glerp-monitoring 3.0, each of dev and production keeps its own system logs, Kubernetes API audit log, and SSH and sudo logins, and alerts on them:
- **VictoriaLogs** stores the logs, on encrypted volumes (glerp-monitoring, `victoriaLogs`).
- **Vector** collects them on every node (glerp-monitoring-agent, `vector`) and sends them to the stores in its own cluster.
- **vmalert** runs saved log queries and sends alerts to the cluster's own Alertmanager (glerp-monitoring, `victoriaLogs.alerts`). Log alerts show up in Karma and the email like any other alert.
- **The log search page** is VictoriaLogs' own search UI, behind the Google sign-in (glerp-monitoring, `victoriaLogs.ui`).

All of them are off by default. Nothing crosses between clusters: a full log volume or a stopped store on dev can't touch production's, and logs don't travel over the network between them.

Vector adds a `cluster` field to every event, from the agent's `cluster.name`. The log alerts group by it. vmalert deliberately has no `-external.label` for `cluster`. A test on 2026-12-24 showed that vmalert then overwrites the log's own `cluster` with its own, and moves the real one to `exported_cluster`.

## What is kept, and for how long

| Store | Holds | Kept | Volume |
|---|---|---|---|
| `vlogs` | pod logs from the system namespaces (`vector.namespaces`: kube-system, Rancher, Longhorn, Velero, Traefik, Vault, ESO, cert-manager, Istio, glerp-monitoring), less `vector.excludeContainers` and the info lines of `vector.warningsOnlyContainers` | 90 days | 50Gi |
| `vlogs-audit` | Kubernetes API audit log (control-plane nodes, once RKE2 writes one); sign-in and privilege lines from each node's journal (syslog facilities auth and authpriv: SSH, sudo, su, PAM, logind); Maintenance Admin's record of each maintenance window created or deleted (`log_source="maintenance-window"`) | 1 year | 20Gi |

VictoriaLogs has one retention period per instance, which is why there are two stores. Each store also deletes its oldest data before its volume is 85 % full (`victoriaLogs.maxDiskUsagePercent`), whatever the retention.

**Not collected:**
- Customer site logs. Vector watches only the pods in `vector.namespaces` (plus `cattle-system`, for Rancher's audit log), so it never opens the log files of customer namespaces. A filter after it drops them too, and Vector's unit tests check that filter. Customer sites' requests still reach the general store, in Traefik's access log (below).
- Request and response bodies from the audit log. Vector keeps the metadata only: who, what verb, which object, result code. It deletes `requestObject` and `responseObject` before sending, so Secret and ConfigMap contents never reach the store. This holds whatever level the cluster's audit policy logs at, and a unit test checks it.
- Request and response bodies and headers from Rancher's audit log (management cluster only, if it ever sends). Vector keeps an allow-list of metadata fields and drops everything else. A unit test checks this too.
- Rancher's `pushprox-client` and `pushprox-proxy` lines (`vector.excludeContainers`): a line per scrape, nothing worth keeping.
- Info and debug lines from `vector.warningsOnlyContainers` (default `longhorn-manager`, `longhorn-csi-plugin`, `prometheus-adapter`, `karma`). Each repeats status lines thousands of times an hour. Their warnings and errors are kept, and so is any line whose level Vector can't tell. Other containers keep their info lines, because some matter in an outage, such as etcd's leader changes and Vault's unseal messages.
- The rest of a pod log line over 256 KiB (`vector.maxLineBytes`). The line is cut there, with a `..TRUNCATED` suffix. The runtime splits long lines into 16 KiB pieces, and without a cap Vector joins a line of any length in memory.

Vector also removes terminal colour codes from pod log lines (Traefik writes them), so a search for `ERR` finds Traefik's errors.

Both stores use the encrypted StorageClass (`victoriaLogs.storageClass`, default `longhorn-crypto-mariadb-rwo`), because logs can contain client content. In particular, when Traefik's access log is on (it is on dev and production), Traefik writes a line for every request to every site, customer sites included: the time, the source address, the method, the path with its query, the status, the size and the route.

## Sizing

First sizing for development and testing: room for about 1.5 to 2 times the use expected at full retention. The agent's 90% volume alert (`emailDigest.volumeFullPct`) catches cleanup that has stopped or a disk that is filling for another reason. A Longhorn volume can grow but not shrink.

First estimate, before any store existed: measured on dev on 2026-12-24, from kubelet's `kubelet_container_log_filesystem_used_bytes`: 5-minute growth, averaged over 6 hours. Log rotation hides some growth, so these are lower bounds.

| | Rate | Per day |
|---|---|---|
| all pods | 76.9 KiB/s | 6.3 GiB |
| the namespaces Vector collects | 53.5 KiB/s | 4.4 GiB |
| the same, without `pushprox-client` (24.2 KiB/s) | 29.3 KiB/s | 2.4 GiB |
| highest 5-minute rate in 24 hours (all pods) | 226.3 KiB/s | |

The largest after `pushprox-client`:

| Namespace | Rate |
|---|---|
| istio-system | 8.3 KiB/s |
| longhorn-system | 7.0 KiB/s (longhorn-manager 6.7) |
| traefik-system | 4.8 KiB/s |

### Measured in the store (dev, 2026-12-25)

From 21:30 to 22:00 UTC the general store took 52,927 lines (13.7 MB of text): about 2.5 million lines and 660 MB a day, which VictoriaLogs stored in about 25 MB a day. Four containers made 95 % of it:

| Container | Share of lines | What it was |
|---|---|---|
| traefik | 43 % | seven configuration errors, about 3,200 times each: five routes name a TLS Secret that doesn't exist on dev, and two point at Services that don't exist |
| longhorn-manager | 32 % | one info line, about the control-plane nodes lacking Longhorn's engine image |
| prometheus-adapter | 11 % | the same timeout error on the custom metrics API |
| pushprox-proxy | 9 % | one info line per scrape |

Agent rc.9's filters bring that to about 1.5 million lines a day. Fixing the routes and prometheus-adapter where they start, rather than filtering their errors, would bring it to about 150,000. Traefik's access lines (one per request, with the visitor's address) are kept: about 260 in that half hour. The audit store held 327 lines in all, 16 KB on disk.

What that means for the volumes:
- **`vlogs`:** at the measured 25 MB a day, 90 days is 2 to 3 GB, less after rc.9's filters. 50Gi leaves room for bursts, growth and production's own mix.
- **`vlogs-audit`:** sign-in lines are usually few; a host exposed to password guessing can log thousands a day, still small for this store. The API audit log, once on, is metadata only. 20Gi for a year is generous.

Measured on dev, 2026-12-26 to 27, with agent rc.9's filters: `vlogs` grows about 23 MiB a day, so 90 days is about 2 GiB; `vlogs-audit` held 1.1 MiB. Both stores are far larger than that, which is harmless on Longhorn's thin volumes; shrinking would mean a new volume and losing the logs in it. Size the audit store again once the API audit log (G-10 part 1) is on.

After a week, check how full each volume is (Grafana, Disks dashboard, or `kubelet_volume_stats_used_bytes{persistentvolumeclaim=~"data-glerp-monitoring-vlogs.*"}` in Prometheus; the VictoriaLogs image has no `df`). If a volume needs more room, expand its PVC; Longhorn supports that. `victoriaLogs.stores[].size` only applies to new volumes.

## Log alerts

| Alert | Query (store `vlogs-audit`) | Every | Severity |
|---|---|---|---|
| SSHLoginFailuresHigh | ≥ `sshFailuresPer5m` (10) failed SSH logins on one host | 5 min | warning: email + Karma |
| SSHRootLogin | an accepted SSH login as root | 5 min | warning: email + Karma |
| SecretsOrPermissionsChangedByPerson | a person (signed in directly, through Rancher, as the node admin, or with a personal kubeconfig token) created, changed or deleted a Secret, Role, RoleBinding, ClusterRole or ClusterRoleBinding | 15 min | info: one email (repeats every 5 days at most) + Karma |

SecretsOrPermissionsChangedByPerson reads only the Kubernetes API audit log (`log_source="k8s-audit"`), and only events the agent's Vector marked `person:true`; it groups by `actor`, the person's name (see below). Until RKE2 writes that log (SOC 2 G-10 part 1), the rule runs on an empty source and can't fire, so it isn't coverage yet. The two SSH alerts read the journal's sign-in lines, which arrive today.

Each built-in log alert stays open for `victoriaLogs.alerts.keepFiringFor` (1h) after its last match. Each rule looks at one window at a time, so without it an alert closed at the next quiet window: on dev the SSH alert was in Karma for only 5 minutes, and each burst sent a firing and a resolved email (2026-12-25).

The labels are plain (`host`, `user`, `actor`, `verb`, `resource`, `namespace`, `cluster`), so Karma filters and silences work on them. Add your own rules under `victoriaLogs.alerts.rules`. They are vmalert groups with `type: vlogs` and LogsQL queries ending in `| stats …`, grouped by `cluster`.

vmalert aligns each run to its interval: the 5-minute group that runs at 10:07 looks at 10:00–10:05. So a log alert can come up to two intervals after the log line, about 10 minutes for SSH and 30 minutes for the audit rule. No window is skipped.

## Install (dev and production)

glerp-monitoring:

```yaml
victoriaLogs:
  enabled: true
  ui:
    hosts:
      vlogs: logs.greenllama.tech              # dev: logs.dev.greenllama.tech
      vlogs-audit: logs-audit.greenllama.tech  # dev: logs-audit.dev.greenllama.tech
  alerts:
    enabled: true
```

glerp-monitoring-agent on the same cluster, sending to the stores inside the cluster:

```yaml
vector:
  enabled: true
  sink:
    generalUrl: http://glerp-monitoring-vlogs.glerp-monitoring.svc:9428
    auditUrl: http://glerp-monitoring-vlogs-audit.glerp-monitoring.svc:9428
```

Vector's requirements:
- It needs host paths (`/var/log`, the RKE2 audit log, the journal), and runs as root with only `DAC_READ_SEARCH`.
- It needs a ClusterRole to read pod, namespace and node metadata.
- Its namespace must allow privileged pods: Pod Security level `privileged`, or no PSA enforce label.
- It runs with the SELinux type `spc_t`, as node-exporter and kube-bench do here. With a container's own type (`container_t`), SELinux stops it writing its checkpoint directory on the node (`/var/lib/vector`) and reading the node's logs. The chart sets the type, so a node rebuild can't undo it.
- It runs 2 worker threads (`vector.threads`) and copies only the namespace, pod, container and node names onto each line. With Vector's defaults (a thread per CPU core, and every node, namespace and pod label and annotation copied onto each line), its memory grows with the node: dev's GPU node was OOM-killed at 1Gi within seconds of the first start (2026-12-25).

It sends one request per store every `vector.batchSeconds` (10 s). While a store is unreachable, each node buffers up to `vector.bufferBytes` (512 MiB) on disk and sends it later. It retries at least every 10 s, so it is sending again within 10 s of the store's return. Vector's default lets a node wait up to an hour, logging nothing (agent rc.10).

Each store has a 512Mi memory request and a 2Gi limit. A store back from an outage gets every node's backlog at once; at 1Gi, production's general store was OOM-killed that way (2026-12-26, before rc.5).

The API audit log exists only if the cluster writes one: RKE2's default is none. The policy and how it is turned on, node by node, are in [api-audit.md](api-audit.md) (SOC 2 G-10 part 1). Until a cluster writes it, the audit file source finds nothing there, and `{log_source="k8s-audit"}` stays empty.

On dev and production, GLerp's minimal audit policy already chooses what is written ([api-audit.md](api-audit.md)), so their agents set `vector.auditLog.keepSystemAccounts: true` and send all of it to their own audit store. The management cluster (since 2026-12-30, owner decision) and Harvester keep the default `false`: they send only people's requests and refused ones to production's store through the intake, which keeps that traffic and those writes small. Every event the policy writes stays in each server's own audit files until they rotate. On the management cluster, `false` cut the API audit lines it sends; Rancher's own audit log (`rancher-audit`) doesn't depend on this setting. Either way, every audit event gets `person` (true or false) and, for a person, `actor`: the impersonated user, the Rancher user id for Rancher's per-user accounts, or else the account. Who counts as a person is listed next. `vector.auditLog.notPeople` (default Rancher's own `cattle` account, whose token isn't bound to a pod) lists accounts never counted as people when acting for themselves; they still are when they impersonate someone. Service accounts in `kube-system` never are either (the controller-manager's per-controller accounts and the network plugin's host token use tokens not bound to a pod, which would otherwise look like a personal kubeconfig token; seen on Harvester 2026-12-29). Elsewhere (Harvester, with its own policy), only people's part of it is sent (`vector.auditLog.keepSystemAccounts: false`, the default): requests by accounts not named `system:*`; requests made for a person through impersonation (as Rancher does; the message reads `by <person> via <account>`); the node admin, `system:admin` and any other `system:masters` member except the API server's and RKE2's own identities (`sudo kubectl` on a server node, the break-glass path); service-account tokens not bound to a pod (a token in someone's kubeconfig); Rancher's per-user accounts (`cattle-impersonation-system:cattle-impersonation-<user>`, how Rancher 2.14 acts for a person on Harvester; the message reads `by <user> via Rancher`); accounts listed in `vector.auditLog.keepAccounts`; and refused requests (401, 403) from any account. What controllers and nodes do on their own behalf is dropped; it stays in the cluster's own audit files. Harvester's own audit policy logs about 340,000 changes a day, every one by a system account (measured 2026-12-28), which would otherwise fill the audit store with controller noise. Harvester's own API makes the changes asked for in its UI (VMs, volumes, images, SSH keys) under its own account, `system:serviceaccount:harvester-system:harvester`, so Harvester lists that account in `keepAccounts` (about 5,000 events a day). That event doesn't name the person: when Harvester is opened through Rancher, which is how it is managed (direct sign-in to Harvester's UI is for break-glass only), Rancher's audit log (`{cluster="rancher", log_source="rancher-audit"}`) records the user and the request. Besides that, the filter keeps a few hundred events a day there: Rancher's own `cattle` account and Fleet registration (tokens not bound to a pod), the Canal network plugin, and people through Rancher.

## The log search page

One hostname per store (`victoriaLogs.ui.hosts`), behind the Google sign-in (`victoriaLogs.ui.middlewares`, default `google-mfa`):

| Cluster | Pod and system logs | Audit, SSH and sudo |
|---|---|---|
| dev | `https://logs.dev.greenllama.tech:10443` | `https://logs-audit.dev.greenllama.tech:10443` |
| production | `https://logs.greenllama.tech` | `https://logs-audit.greenllama.tech` |

The route passes on only three things:
- `/`, which redirects to the page;
- `/select/`, the page and the query API;
- the sign-in's callback path (`victoriaLogs.ui.signInCallbackPath`, `/_oauth`), which the sign-in answers itself.

Each host's `https://<host>/_oauth` must be registered with the Google OAuth client, as for Karma ([rollout.md](rollout.md#google-sign-in-callbacks-one-time-both-clusters)). Writes (`/insert/`), `/metrics` and `/internal/` are not reachable this way. Anyone who can pass the Google sign-in can search, the same people as for Karma and Maintenance Admin.

VictoriaLogs has no sign-in of its own, so inside the cluster a NetworkPolicy per store (`victoriaLogs.networkPolicy`, since 3.0.0-rc.7) admits only pods in this namespace (the agent's Vector, the log alerts) and Traefik (the search pages, the intake), on port 9428. Every other pod is refused, client sites included. `victoriaLogs.networkPolicy.extraNamespaces` adds namespaces by name. Queries through the Kubernetes API's service proxy are refused too, so for a query outside the search page use port-forward:

```bash
kubectl -n glerp-monitoring port-forward svc/glerp-monitoring-vlogs 9428:9428 >/dev/null &
curl -s http://127.0.0.1:9428/select/logsql/query --data-urlencode 'query=_time:10m * | stats by (host) count()'
kill %1
```

Tested on dev on 2026-12-26, with a copy of a store and the same policy in a test namespace: a pod outside `from` timed out, and the same pod got through once it matched. The store's readiness probe and port-forward kept working, and the API's service proxy timed out.

Examples (LogsQL; pick the time range at the top of the page):
- `* | stats by (log_source, namespace) count()`: what is arriving
- `{log_source="auth"} "Failed password"`: failed SSH logins
- `{log_source="maintenance-window"}`: maintenance windows created and deleted, with who, site, times and reason (audit store)
- `{log_source="auth", host="<node>"} "Accepted"`: SSH logins on one node
- `{log_source="k8s", namespace="velero"} error`: Velero errors
- `{log_source="k8s-audit"} objectRef.resource:secrets -user.username:~"^system:"`: Secret access by people (once the audit log is on)

## Log intake

The Rancher management cluster and Harvester have no log store, and none is planned there. Decided (owner, 2026-12-27): they send audit and sign-in logs only, into production's `vlogs-audit`, through glerp-monitoring's log intake (`ingest.*`, off by default). General logs stay on each system. Set up under its own change task.

**On production** (glerp-monitoring values):

```yaml
ingest:
  enabled: true
  host: ingest.greenllama.tech
  senders: [rancher, harvester]     # each sender's cluster.name
```

Each sender gets its own route, `https://<host>/<sender>/insert/elasticsearch/`, the path the agent's Vector uses:

| Control | How |
|---|---|
| Writes only, to one store | Only that path answers, and it goes to `ingest.store` (`vlogs-audit`). Reading, other write paths and the general store give 404. |
| A password per sender | Generated into production's Vault (`ingest-<sender>`, 32 characters); the route accepts only that sender's password. |
| A sender can't pose as another cluster | Traefik sets `cluster=<sender>` on every event (VictoriaLogs' `VL-Extra-Fields` header), in the event and its stream label. It overrides the event's own `cluster` field and any such header the sender sends. VictoriaLogs lets the `extra_fields` query argument override that header, so requests with it are refused (404). |
| A sender can't hide its events | Traefik forces the tenant (`AccountID: 0`, `ProjectID: 0`), the one production searches and alerts on; without that a sender could write into another tenant, unseen. VictoriaLogs' other options (`ignore_fields`, `_stream_fields`, `VL-Ignore-Fields`, `VL-Stream-Fields`) can't remove the forced `cluster` or change the tenant. `debug=1` makes VictoriaLogs drop the sender's own events, which only hides that sender, and the alert below catches it. |
| A sender's logs stopping is noticed | Each sender's agent sends a heartbeat from every host every 5 minutes (`vector.heartbeatSeconds: 300`). `LogSenderSilent` (warning, email) fires when a sender has sent none for about 2 hours (`ingest.silentFor` after a 15-minute window without any): a long flood using up its rate budget, a broken Vector or an expired password. Needs `victoriaLogs.alerts.enabled`. |
| Request rate | `ingest.rateLimit` (2 a second, bursts of 20) per sender, checked before the password, so a flood can't make Traefik check passwords. Over it: 429, and Vector retries. A flood without the password can delay that one sender by a second or two; the others aren't affected. |
| Request size | `ingest.maxRequestBodyBytes` (10 MiB); over it: 413. |
| Inside production | The store's NetworkPolicy already admits Traefik; nothing else changes. |

The name is public (external-dns, Cloudflare DNS only, not proxied). An address filter wouldn't work, because Traefik sees node addresses, not callers'. Owner-accepted risk (2026-12-27): the remote logs share `vlogs-audit` with production's own, so a leaked password could write enough to make the store drop its oldest data. The rate and size limits bound how fast. The store's disk alerts say when it fills.

Tested 2026-12-27 with Traefik v3.6.2 and VictoriaLogs v1.56.0: good writes stored with the forced `cluster`, plain and gzip; a body claiming `cluster=production` stored as its sender; `extra_fields`, plain or escaped, refused; `AccountID` / `ProjectID` headers and argument, `ignore_fields` and `VL-Ignore-Fields`, and `_stream_fields` / `VL-Stream-Fields` without `cluster` all stored in tenant 0 with the forced `cluster`; wrong, missing or another sender's password 401; reading, `jsonline`, the old `/vlogs/insert` path and `..` paths 404; an oversized body 413; 20 of 40 simultaneous requests 429; ESO's htpasswd template checked against its password; vmalert (v1.159.0) accepts the `LogSenderSilent` rules, whose query returns a row only for a sender without heartbeats.

**On each sender** (the agent, already installed there):

1. Its password, from production's Vault into a Secret made by hand, in the agent's namespace. Run it on a workstation that has both:
   ```bash
   S=harvester   # or rancher
   vault kv get -field=password secret/glerp-monitoring/ingest-$S | kubectl --kubeconfig <sender kubeconfig> -n cattle-monitoring-system create secret generic glerp-ingest --from-literal=username=$S --from-file=password=/dev/stdin
   ```
2. Agent values:
   ```yaml
   vector:
     enabled: true
     heartbeatSeconds: 300
     sink:
       auditUrl: https://ingest.greenllama.tech/<sender>
       basicAuthSecret: glerp-ingest
       generalUrl: ''
   ```
   In Rancher's Apps values editor, change these keys inside the `vector:` section that is already there; don't add a second `vector:` block. Rancher sends every key the second block leaves out as null, so the upgrade fails with `spec.template.spec.containers[0].image: Required value` (Harvester, 2026-12-28), and the journal and audit-log settings would be lost too. Rancher keeps those nulls for the next Edit/Upgrade; to recover, replace the whole `vector:` section with every key written out (the chart's `vector:` defaults with the changes above).

**Rotating a sender's password** (yearly with the other credentials, and at once if it may have leaked). Do it in one sitting, in this order. A sender whose password is refused (401) drops what it sends instead of keeping it (management cluster, 2026-12-28), so the sender is paused while the password changes:

1. Pause the sender's Vector. Its pods stop, and each host keeps its read position (journal cursor, file offsets) in `/var/lib/vector`:
   ```bash
   kubectl -n cattle-monitoring-system patch ds glerp-monitoring-agent-vector --type merge -p '{"spec":{"template":{"spec":{"nodeSelector":{"glerp-monitoring/paused":"true"}}}}}' --request-timeout=10s
   ```
2. On production: delete `secret/glerp-monitoring/ingest-<sender>` in Vault. Then make ESO act at once rather than at its next refresh (up to two `eso.refreshInterval`s, 2 hours by default): add the annotation `force-sync=$(date +%s)` (with `--overwrite`) to PushSecret `glerp-monitoring-push-ingest-<sender>`, check that the Vault entry is back, then do the same to ExternalSecret `glerp-monitoring-ingest-<sender>-htpasswd`.
3. On the sender: delete the `glerp-ingest` Secret and make it again with the new password (step 1 above).
4. Resume. Vector starts with the new password and sends what was logged during the pause, from where it stopped:
   ```bash
   kubectl -n cattle-monitoring-system patch ds glerp-monitoring-agent-vector --type json -p '[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]' --request-timeout=10s
   ```

What a pause can still lose: the heartbeats it skips (harmless; LogSenderSilent waits 1 h 45 min), the logs of a Rancher pod deleted during the pause, and on the management nodes, whose journal is kept in memory, the journal of a node restarted during the pause. Don't leave a sender paused longer than the rotation takes. Skipping the pause loses the sender's events from step 2 until step 3.

## Checks after install

- Both StatefulSets are Running, and each PVC uses the encrypted class: `kubectl -n glerp-monitoring get pvc --request-timeout=10s`.
- The stores have the right retention: `kubectl -n glerp-monitoring logs glerp-monitoring-vlogs-audit-0 --request-timeout=10s | grep retentionPeriod`.
- Logs arrive: on the search page, `* | stats by (log_source, namespace) count()` over the last 15 minutes lists the system namespaces.
- Vector logs no `error` lines: `kubectl -n glerp-monitoring logs ds/glerp-monitoring-agent-vector --request-timeout=10s | grep -i error`.
- vmalert loaded the rules: `kubectl -n glerp-monitoring logs deploy/glerp-monitoring-vmalert-logs --request-timeout=10s | grep -i -E 'error|rules'`.

## How it was tested

2026-12-24, dev, namespace glerp-alerting-dev:
- **Vector config.** `vector validate` passed on the rendered config for each combination: default, without the journal, without the audit log, remote sinks with basic auth, and (rc.2) audit-only.
- **Vector tests.** `vector test` passes `tests/vector/vector_test.yaml`: 16 tests since rc.9, including the excluded containers, the warnings-only containers' info lines (logrus, slog and klog), another container's info line kept, and the colour codes (see `charts/glerp-monitoring-agent/tests/README.md`). With the warnings-only list emptied, exactly the three info-line tests fail.
- **Stores.** Both ran on 2 Gi encrypted volumes, alongside vmalert pointed at a test Alertmanager. A test Vector ran the chart's transforms over sample audit and SSH lines from a ConfigMap.
- **No bodies.** In the store, the audit events had metadata only. A search for the sample password found nothing.
- **Log alerts.**
  - `SSHLoginFailuresHigh` and `SecretsOrPermissionsChangedByPerson` fired from the samples, each at its first aligned run.
  - The second fired once for each change made by a person, and ignored the system account's read.
  - Both reached the test Alertmanager on the email route. Two test rules (1-minute interval, same queries) also sent their email to the test inbox (Mailpit).
  - `SSHRootLogin` was loaded but not triggered (no root login in the samples).
  - The rc.2 rules pass `vmalert -dryRun`.
- **`cluster` label.** An audit event from another cluster went into the test store. The test vmalert, which still had `-external.label=cluster=…`, fired `SecretsOrPermissionsChangedByPerson` at its next aligned run, but with vmalert's own cluster, and the event's in `exported_cluster`. That is why the chart's vmalert sets no external label.
- **Search page route.** A copy of the route ran on Traefik 3.6.2, in front of VictoriaLogs 1.56.0:
  - `/` redirected to `/select/vmui/`, keeping dev's port 10443;
  - the page and the query API answered;
  - `/insert/...`, `/metrics` and `/internal/...` returned 404;
  - the search page itself calls only `/select/...` (checked in its JavaScript).
- **Not yet run on real nodes:** the Vector DaemonSet with host paths and the ClusterRole. It needs cluster-wide rights, so it is first tested on dev during the rollout ([rollout.md](rollout.md), step 1.2).

2026-12-26, on the dev workstation (Docker), Vector 0.64.0 and VictoriaLogs 1.56.0:
- **Retry wait.** With the store down for 3 minutes, Vector resumed 101 s after it came back with default settings, and after 10 s with `retry_max_duration_secs: 10`. The disk buffer kept every line in both runs.
- **Backlog burst.** 7 Vector instances, configured like the agent, built a backlog of 600,000 lines each (2.5 GiB of disk buffer, 2 % of lines 4 KB long). Then the store started with the chart's flags and a memory limit:

  | Store memory limit | Result |
  |---|---|
  | 1Gi (rc.4 and earlier) | OOM-killed after storing 3.25 million lines, as on production |
  | 2Gi (rc.5) | all 4.2 million lines stored in 27 s, peak 1.3 GiB |
  | 1Gi with `-maxConcurrentInserts=4` | all stored in 30 s, but memory reached the limit: too close to rely on |

  So memory grows with the data taken in, not with parallel requests, and rc.5 raises the limit instead of adding the flag.

