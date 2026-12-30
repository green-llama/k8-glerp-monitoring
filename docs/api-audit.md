# Kubernetes API audit log (RKE2)

Every RKE2 cluster we run (dev, production, the Rancher management cluster) writes a Kubernetes API audit log on each control-plane node. The agent's Vector reads it, removes any bodies, and sends it to the cluster's own `vlogs-audit` store (or, for the management cluster, to production's through the log intake). See [logging.md](logging.md). SOC 2 G-10.

RKE2's default is no audit log: without `profile: cis` it writes no policy and passes no audit flags. Harvester writes its own audit log with its own policy and isn't changed here.

## What is recorded

The policy is [rke2-audit-policy.yaml](rke2-audit-policy.yaml). It is minimal on purpose: it records what an auditor asks about and nothing else. Metadata only: who, the verb, the object, where the request came from, the result code and the times. Request and response bodies are never written, so Secret contents never reach the node's disk.

| Recorded | By whom |
|---|---|
| Changes to Secrets | Anyone |
| Reads of Secrets, watches included (a watch streams their values) | People |
| Exec, attach, port-forward and proxy into pods, services and nodes | Anyone |
| Service-account token creation | Anyone except the kubelet (its routine tokens for its own pods) |
| Permission (RBAC) changes | Anyone |
| Any change (create, update, patch, delete) | People |

Everything else is not recorded: reads other than Secrets, watches, health and discovery calls, and everything controllers, nodes and the control plane's own components do outside the rows above.

"People" means:
- anyone signed in with their own credentials (a node's admin kubeconfig via `sudo kubectl`, client certificates, user tokens);
- People working through Rancher. A policy rule matches the account that signed in, before impersonation, and a person working through Rancher reaches a downstream cluster either as Rancher's per-user account in `cattle-impersonation-system` or as Rancher's cluster agent (`cattle-system:cattle`) acting for them. Dev's three-path test on 2026-12-29 found the Rancher UI using the cluster agent, so both are covered. The event's `impersonatedUser` names the person. The policy can't tell the cluster agent's own changes from a person's, so those are recorded too (not its lease renewals or events) and Vector marks them `person: false`;
- service accounts used as a personal kubeconfig token, named in the policy (today the Claude Code sessions' accounts on dev). A policy can't tell these from pod accounts, so a new one has to be added there.

Accepted limits (SOC 2 G-10 part 1, 2026-12-29): service accounts reading Secrets are not recorded (ESO, Helm and Rancher read them constantly), and refused sign-ins (401) can't be selected on their own. Sign-ins and actions through Rancher are also in Rancher's own audit log on the management cluster.

Tested 2026-12-29 against kube-apiserver v1.33.5 with etcd, in batch mode: 39 requests (8 added for the cluster agent acting for a person), each row above and each exclusion (gets, lists and watches by a person, the admin, Rancher acting for a person, a named kubeconfig account, a pod's service account, a node, the controller-manager, Longhorn and Calico). Only the intended ones were recorded, and the test Secret's value did not appear in the file. Long-running requests (exec, attach, port-forward, proxy) are recorded twice, when they start and when they end. In a policy rule, `users` and `userGroups` must both match, so groups and named accounts are separate rules.

### The agent's Vector on RKE2 clusters

The agent's Vector filters the audit log to people's requests by default (`vector.auditLog.keepSystemAccounts: false`), which suits Harvester's own, noisy policy. On RKE2 clusters with this policy the policy already selects, and the "by anyone" rows include service accounts, so dev and production set `vector.auditLog.keepSystemAccounts: true`. The management cluster keeps the default `false` (owner decision 2026-12-30): its service-account rows stay only in its servers' own audit files, and only people's and refused requests go to production's store. Bodies are removed in Vector either way.

## On each control-plane node

Two files, then a restart of `rke2-server`:

- `/etc/rancher/rke2/glerp-audit-policy.yaml`: the policy, mode 600.
- `/etc/rancher/rke2/config.yaml.d/50-glerp-audit.yaml`:

  ```yaml
  # GLerp API audit log (SOC 2 G-10). RKE2 adds the audit flags, the size limits
  # (30 days, 10 rotated files of 100 MB) and the path /var/lib/rancher/rke2/server/logs/audit.log.
  # batch: requests don't wait for their audit line to be written.
  audit-policy-file: /etc/rancher/rke2/glerp-audit-policy.yaml
  kube-apiserver-arg+:
    - audit-log-mode=batch
    - audit-log-compress=true
  ```

With `audit-policy-file` set, RKE2 (v1.33 source, `pkg/executor/staticpod`) adds `--audit-policy-file`, `--audit-log-maxage=30`, `--audit-log-maxbackup=10`, `--audit-log-maxsize=100` and `--audit-log-path=/var/lib/rancher/rke2/server/logs/audit.log`, and mounts the policy file and the log directory into the API server. `audit-log-mode=batch` writes events from a buffer instead of making each request wait for its line; the default (blocking) mode let dev's API server grow to 3.5 GB and run its node out of memory (2026-12-29). In batch mode, if the buffer (10,000 events) ever fills, events are dropped rather than requests delayed; `apiserver_audit_error_total` counts them. `audit-log-compress` gzips the rotated files. On disk that is at most about 250 MB a node: the current file up to 100 MB and ten compressed ones. Vector reads only `audit.log`.

If the policy file is missing when RKE2 starts, RKE2 writes a policy that logs nothing at that path. A rebuilt node needs both files before `rke2-server` starts.

The API server reads the policy only when it starts, so changing the policy on a node means restarting `rke2-server` there again.

Restarting `rke2-server` on a control-plane node is not routine. On dev (2026-12-29) one restart set off about 95 minutes of disruption: the restarted API server re-read its cache from etcd, etcd slowed on all three members (dev's control-plane disks share Harvester's disks and have little headroom), Longhorn's instance managers restarted and volumes rebuilt, the blocking audit log ran the node out of memory, and etcd on two nodes wedged. The etcd and API server containers outlive an `rke2-server` stop, so later restarts kept reconnecting to the wedged etcd. What fixed it, and what the rollout now uses: a clean restart (stop `rke2-server`, run `rke2-killall.sh`, back up `/var/lib/rancher/rke2/server/db`, start). Production's AI features run on dev, so a dev control-plane change is planned as production-affecting.

## Rollout

Dev, then the management cluster, then production, in a quiet-hours window, one node at a time, the node holding the API's keepalived address last. Each cluster's agent gets `vector.auditLog.keepSystemAccounts: true` first; the management cluster went back to `false` after its rollout (2026-12-30).

Before each node, read the checks and go on only if they pass: etcd WAL fsync and commit p99 on every member under about 20 ms, every member reporting one leader, no Longhorn write-conflict (409) storm, volumes healthy, `/readyz` ok.

On the node: write both files, then the clean restart (stop, `rke2-killall.sh`, back up the db directory, start). Then check: the API server runs with the audit flags, `/readyz` and `/readyz/etcd` ok, nodes Ready, `audit.log` growing, no `requestObject` or `responseObject` in it, `apiserver_audit_error_total` not rising. Wait for etcd and Longhorn to settle before the next node.

After the last node of a cluster, make one change each way and find each on that cluster's audit search page (`{log_source="k8s-audit"}`): through the Rancher UI, with a kubeconfig downloaded from Rancher, and with `sudo kubectl` on a server node. The Rancher ones show the person "via Rancher". If a Rancher change is missing, Rancher reached the cluster another way and the policy needs that account.

## Back-out

On each node: delete `50-glerp-audit.yaml` (and the policy file), then the clean restart. RKE2 then passes no audit flags. The files already written stay until deleted.
