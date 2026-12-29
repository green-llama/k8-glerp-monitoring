# Kubernetes API audit log (RKE2)

Every RKE2 cluster we run (dev, production, the Rancher management cluster) writes a Kubernetes API audit log on each control-plane node. The agent's Vector reads it, keeps people's requests and refused ones, removes any bodies, and sends them to the cluster's own `vlogs-audit` store (or, for the management cluster, to production's through the log intake). See [logging.md](logging.md). SOC 2 G-10.

RKE2's default is no audit log: without `profile: cis` it writes no policy and passes no audit flags. Harvester writes its own audit log with its own policy and isn't changed here.

## What is recorded

The policy is [rke2-audit-policy.yaml](rke2-audit-policy.yaml). Metadata only: who, the verb, the object, the result code and the times. Request and response bodies are never written, so Secret contents never reach the node's disk.

| Recorded | Not recorded |
|---|---|
| Every change (create, update, patch, delete) by anyone | Watches |
| Every access to Secrets and service-account tokens, reads included, by anyone | Reads by controllers, nodes and the control plane's own components |
| Every exec, attach, port-forward and proxy into pods, services and nodes | Events, leader-election leases, token and permission checks |
| Reads by people, including refused ones | Health, version, metrics and discovery calls |
| Requests refused because they carried no valid credentials (401) | Controllers recording state: Longhorn's accounts on Longhorn's objects, Calico's accounts on its datastore, status updates by any service account or node |

Tested 2026-12-29 against kube-apiserver v1.33.5 with etcd: each row above checked with real requests (a person, a service account, a node, the admin, a bad token), and the test Secret's value did not appear in the file. In a policy rule, `users` and `userGroups` must both match, so the "reads by system accounts" rule is two rules. The controller rules were added after dev's first node (2026-12-29): before the change, dev's API servers made about 2.5 writes a second (about 220,000 a day), about 60% of them Longhorn's status updates, Calico's operator re-creating its tiers, and other controllers' status updates; a person changing the same objects is still recorded, tested the same way.

## On each control-plane node

Two files, then a restart of `rke2-server`:

- `/etc/rancher/rke2/glerp-audit-policy.yaml`: the policy, mode 600.
- `/etc/rancher/rke2/config.yaml.d/50-glerp-audit.yaml`:

  ```yaml
  # GLerp API audit log (SOC 2 G-10). RKE2 adds the audit flags, the size limits
  # (30 days, 10 rotated files of 100 MB) and the path /var/lib/rancher/rke2/server/logs/audit.log.
  audit-policy-file: /etc/rancher/rke2/glerp-audit-policy.yaml
  kube-apiserver-arg+:
    - audit-log-compress=true
  ```

With `audit-policy-file` set, RKE2 (v1.33 source, `pkg/executor/staticpod`) adds `--audit-policy-file`, `--audit-log-maxage=30`, `--audit-log-maxbackup=10`, `--audit-log-maxsize=100` and `--audit-log-path=/var/lib/rancher/rke2/server/logs/audit.log`, and mounts the policy file and the log directory into the API server. `audit-log-compress` gzips the rotated files. On disk that is at most about 250 MB a node: the current file up to 100 MB and ten compressed ones. Vector reads only `audit.log`.

If the policy file is missing when RKE2 starts, RKE2 writes a policy that logs nothing at that path. A rebuilt node needs both files before `rke2-server` starts.

Restarting `rke2-server` replaces the API server pod on that node, about a minute. Workloads keep running, and the API stays available through the other control-plane nodes. Do one node at a time, and the node holding the API's keepalived address last.

The API server reads the policy only when it starts, so changing the policy on a node means restarting `rke2-server` there again.

On dev (2026-12-29) the first restart set off a cascade that lasted about 20 minutes: the restarted API server re-reads its cache from etcd, etcd on all three members slowed (dev's control-plane disks share Harvester's disks and had little headroom), Longhorn's instance managers restarted, volumes went degraded and rebuilt, and the rebuilds slowed etcd further. It settled on its own. Any API server restart can do this there, with or without the audit log; plan restarts for a quiet time and watch etcd's commit latency and Longhorn's volumes before the next node.

## Rollout

Dev, then the management cluster, then production, one node at a time, each node checked before the next. The script `a2-node` (kept with the change task) writes both files, restarts `rke2-server`, waits until the API server runs with the audit flags, and checks: `/readyz` and `/readyz/etcd` ok, nodes Ready, `audit.log` growing, no `requestObject` or `responseObject` in it.

After the last node of a cluster: create and delete a ConfigMap as yourself; on that cluster's audit search page, `{log_source="k8s-audit"}` shows `create configmaps <ns>/<name> by <you>` and the delete.

## Back-out

On each node: delete `50-glerp-audit.yaml` (and the policy file), restart `rke2-server`. RKE2 then passes no audit flags. The files already written stay until deleted.
