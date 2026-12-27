# Runbook: alerting and logs per cluster (glerp-monitoring 3.0.0, two charts)

The steps of Change Management task **huns8akihk** (approved 2026-12-24), in order: dev first, then production the same day. Comment on the task as each step is done. What changes and why: [upgrade-3.0.0.md](upgrade-3.0.0.md).

Alerting may miss alerts or send duplicates during these steps. The owner accepted that for this rollout: no clients use the clusters yet, and someone watches throughout.

**Conventions**
- **Vault paths.** One path has three spellings:
  - the Vault CLI writes `secret/glerp-monitoring/smtp`;
  - an ExternalSecret key is `secret/data/glerp-monitoring/smtp`;
  - a PushSecret `remoteKey` is `glerp-monitoring/smtp` (ESO adds the mount).

  The charts already use the right one; this matters only for commands you type.
- **Placeholders.** `<...>` is a value to fill in. Never put a password, token or ping URL in values, cards or evidence files.
- **Rancher.**
  - Chart values are changed in Apps, Installed Apps, the release, Upgrade, Edit YAML.
  - A new chart is installed from Apps, Charts, the `green-llama` repository.
  - The release candidates appear only with pre-release versions shown (user avatar, Preferences, Helm Charts: Include Prerelease Versions).
  - Rancher saves only the values that differ from the chart's defaults. A key left blank or deleted in the editor is saved as `null`, and Helm then drops the chart's default for it. On dev, `maintenanceAdmin.auth.header` was lost this way. Two top-level switches, `vector.enabled` and `victoriaLogs.enabled`, were not saved either, although the keys under them were. So change each value where it is, delete only what a step names, and check what Rancher saved after every install or upgrade (below).
- **Releases.** `glerp-monitoring` (as today) and `glerp-monitoring-agent` (new), both in the `glerp-monitoring` namespace.
- **Where commands run.** Kubernetes commands run on a server node of the cluster, as for the earlier checks.

### Check what Rancher saved

Paste this once in the node's shell. It defines `saved`: `saved <release>` prints the values Rancher stored for the release's deployed revision, read from Helm's release Secret. It hides values whose names look secret (and email addresses), and flags each `null`.

```bash
saved() {
kubectl -n glerp-monitoring get secret -l owner=helm,name=$1,status=deployed --request-timeout=10s -o jsonpath='{.items[0].data.release}' \
  | base64 -d | base64 -d | gunzip | python3 -c '
import json, re, sys
r = json.load(sys.stdin)
print("==", r["name"], "revision", r["version"], "chart", r["chart"]["metadata"]["version"])
def walk(d, p=""):
    for k in sorted(d):
        v, path = d[k], p + k
        if isinstance(v, dict) and v:
            walk(v, path + ".")
        elif v is None:
            print("  ", path, "= null   <-- drops the chart default")
        elif re.search("key|secret|token|password|user|email|^to$|^from$", k, re.I) and v != "":
            print("  ", path, "= <hidden>")
        else:
            print("  ", path, "=", json.dumps(v))
walk(r.get("config") or {})'
}
```

The revision line shows whether the change you just made is the deployed one. A failed upgrade leaves the previous revision deployed.

## 0. Checks before any change

### What section 0 found (2026-12-24, on huns8akihk)

On both clusters:
- ESO 2.5.0, with the stores `vault-backend` (read) and `vault-pushwriter` (write), usable from any namespace.
- Alertmanager's matcher strategy is None. Without it only alerts labelled with Rancher Monitoring's namespace would be routed.
- Prometheus's ScrapeConfig selector is `release: rancher-monitoring`.
- Traefik 3.6.2, with a Service on `externalTrafficPolicy: Cluster` and no host networking.
- Pods with host paths, as Vector needs, are admitted in `glerp-monitoring`.
- The encrypted StorageClasses use one cluster-wide key, so new log volumes need nothing extra.
- Rancher's Grafana keeps its admin login in the Secret `grafana-admin`. It refuses that login on its API (`[auth.basic] enabled = false`).
- Google sign-in (`google-mfa`) sends each host back to its own `https://<host>/_oauth`, on both clusters, through one Google OAuth client. Dev's forward-auth has an auth host, but its `COOKIE_DOMAIN` includes `:10443`, so it never matches a host and the auth host is never used. Every new host behind `google-mfa` therefore needs its callback registered (below).

Production only:
- external-dns publishes every route name under greenllama.tech. There is no wildcard record.
- The receiver Secrets are `alertmanager-smtp-secret` (`smtp_auth_password`) and `telegram-alertmanager-secret` (`bot_token`).

### Production gating results (2026-12-26)

- **G1:** admin user `admin`; the password isn't the chart default.
- **G2:** basic sign-in off.
- **G4:** glerp-monitoring 2.6.1, revision 28, `cluster.name` `prod-pec-cluster`.
  - Values that move to the agent: `alertmanager.email.smarthost` and `authUsername`, `alertmanager.telegram.enabled` and `chatId`, `emailDigest.enabled`, `alerts.nodeFilesystemWarningPct` and `nodeFilesystemCriticalPct`.
  - Removed: `directpv.podSelectorValue`, `maintenanceAdmin.grafanaToken`, `maintenanceAdmin.auth.password`.
  - Maintenance Admin's host settings stay: `maintenance.greenllama.tech`, port 443.
- **G6:** room on wn02, wn03 and wn04: about 425 GiB free on each, at most 112 GiB of 491 GiB scheduled. wn01's Longhorn disk reports no capacity (seen on 2026-12-24 too), so the log volumes' replicas go to the other three.
- **G8:** the ESO stores sign in with the same roles as dev's: `eso-universal-reader` and `eso-pushwriter`, auth mount `kubernetes`, KV v2 at `secret`. The owner confirmed that production's Vault has the same policies as dev's, so the Vault reads weren't run. Step 2.2's ESO checks prove them.

### Google sign-in callbacks (one time, both clusters)

Before opening Karma or the log search page: in Google Cloud Console, APIs & Services, Credentials, open the OAuth client that already lists `https://maintenance.dev.greenllama.tech:10443/_oauth`, and add these Authorized redirect URIs:

```
https://alerts.dev.greenllama.tech:10443/_oauth
https://logs.dev.greenllama.tech:10443/_oauth
https://logs-audit.dev.greenllama.tech:10443/_oauth
https://alerts.greenllama.tech/_oauth
https://logs.greenllama.tech/_oauth
https://logs-audit.greenllama.tech/_oauth
```

Without them Google stops the sign-in with `redirect_uri_mismatch`. To see which callback a host uses, open it without signing in and read `redirect_uri` in the redirect: `curl -s -o /dev/null -D - https://<host>/ | grep -i location`.

### Gating checks (read-only)

Run on each cluster, paste the output back, and wait for the review before step 1. Nothing here changes anything. The value listing prints names only, except `cluster.*` and Maintenance Admin's host settings. The Grafana check prints only whether the password is the chart default.

**Dev** (output also in `/tmp/dev-gate-3.0.txt`):

```bash
{
cat > /tmp/valnames.py <<'PY'
import json, sys
cfg = json.load(sys.stdin).get("config") or {}
show = ("cluster.", "maintenanceAdmin.hostname", "maintenanceAdmin.externalDnsTarget", "maintenanceAdmin.port", "maintenanceAdmin.tlsSecretName")
def walk(d, p=""):
    for k in sorted(d):
        v, path = d[k], p + k
        if isinstance(v, dict) and v:
            walk(v, path + ".")
        else:
            print(path + ("=" + json.dumps(v) if path.startswith(show) else ""))
walk(cfg)
PY
echo "== G1 Grafana admin: Secret and keys, user name, password still the chart default?"
kubectl -n cattle-monitoring-system get deploy rancher-monitoring-grafana --request-timeout=10s -o jsonpath='{range .spec.template.spec.containers[?(@.name=="grafana")].env[*]}{.name} {.valueFrom.secretKeyRef.name}/{.valueFrom.secretKeyRef.key}{"\n"}{end}' | grep ADMIN
kubectl -n cattle-monitoring-system get secret grafana-admin --request-timeout=10s -o go-template='keys: {{range $k, $v := .data}}{{$k}} {{end}}{{"\n"}}user: {{index .data "admin-user" | base64decode}}{{"\n"}}password: {{if eq (index .data "admin-password" | base64decode) "prom-operator"}}the chart default (prom-operator){{else}}changed from the default{{end}}{{"\n"}}'
echo "== G2 Grafana basic sign-in today"
kubectl -n cattle-monitoring-system get cm rancher-monitoring-grafana --request-timeout=10s -o jsonpath='{.data.grafana\.ini}' | grep -A1 'auth.basic'
echo "== G3 Receiver Secrets: key names only"
for s in alertmanager-smtp-secret telegram-alertmanager-secret; do printf '%s: ' $s; kubectl -n cattle-monitoring-system get secret $s --request-timeout=10s -o go-template='{{range $k, $v := .data}}{{$k}} {{end}}{{"\n"}}' 2>&1; done
echo "== G4 glerp-monitoring values today: names only"
kubectl -n glerp-monitoring get secret -l owner=helm,name=glerp-monitoring,status=deployed --request-timeout=10s -o jsonpath='{.items[0].data.release}' | base64 -d | base64 -d | gunzip | python3 /tmp/valnames.py
echo "== G5 TLS Secrets in traefik-system; dev names in DNS"
kubectl -n traefik-system get secret --request-timeout=10s --field-selector type=kubernetes.io/tls -o custom-columns=NAME:.metadata.name
for h in alerts.dev.greenllama.tech logs.dev.greenllama.tech made-up-name-g5.dev.greenllama.tech; do n=$(getent ahostsv4 $h | awk 'NR==1{print $1}'); printf '%-40s node: %s\n' $h "${n:--}"; done
echo "== G6 Longhorn space per node, and its scheduling settings"
kubectl -n longhorn-system get nodes.longhorn.io --request-timeout=10s -o go-template='{{range .items}}{{.metadata.name}}:{{range $d, $s := .status.diskStatus}} max={{$s.storageMaximum}} available={{$s.storageAvailable}} scheduled={{$s.storageScheduled}}{{end}}{{"\n"}}{{end}}'
kubectl -n longhorn-system get settings.longhorn.io storage-over-provisioning-percentage storage-minimal-available-percentage --request-timeout=10s -o custom-columns=NAME:.metadata.name,VALUE:.value
echo "== G7 external-dns on dev (secrets filtered)"
for d in $(kubectl get deploy -A --no-headers --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name | awk '/external-dns|ddns/ {print $1 "/" $2}'); do
  echo "$d"; kubectl -n ${d%/*} get deploy ${d#*/} --request-timeout=10s -o jsonpath='{range .spec.template.spec.containers[0].args[*]}  {@}{"\n"}{end}{range .spec.template.spec.containers[0].env[*]}  {.name}={.value}{"\n"}{end}' | grep -v -i -E 'key|secret|token|password|auth'
done
} 2>&1 | tee /tmp/dev-gate-3.0.txt
```

**Production** (output also in `/tmp/prod-gate-3.0.txt`): the dev block without G3, G5 and G7, which section 0 answered. G4 also prints the chart version and revision, and G8 names the Vault role and mounts of the two ESO stores, for the Vault checks.

```bash
{
cat > /tmp/valnames.py <<'PY'
import json, sys
r = json.load(sys.stdin)
print("chart", r["chart"]["metadata"]["version"], "revision", r["version"])
cfg = r.get("config") or {}
show = ("cluster.", "maintenanceAdmin.hostname", "maintenanceAdmin.externalDnsTarget", "maintenanceAdmin.port", "maintenanceAdmin.tlsSecretName")
def walk(d, p=""):
    for k in sorted(d):
        v, path = d[k], p + k
        if isinstance(v, dict) and v:
            walk(v, path + ".")
        else:
            print(path + ("=" + json.dumps(v) if path.startswith(show) else ""))
walk(cfg)
PY
echo "== G1 Grafana admin: Secret and keys, user name, password still the chart default?"
kubectl -n cattle-monitoring-system get deploy rancher-monitoring-grafana --request-timeout=10s -o jsonpath='{range .spec.template.spec.containers[?(@.name=="grafana")].env[*]}{.name} {.valueFrom.secretKeyRef.name}/{.valueFrom.secretKeyRef.key}{"\n"}{end}' | grep ADMIN
kubectl -n cattle-monitoring-system get secret grafana-admin --request-timeout=10s -o go-template='keys: {{range $k, $v := .data}}{{$k}} {{end}}{{"\n"}}user: {{index .data "admin-user" | base64decode}}{{"\n"}}password: {{if eq (index .data "admin-password" | base64decode) "prom-operator"}}the chart default (prom-operator){{else}}changed from the default{{end}}{{"\n"}}'
echo "== G2 Grafana basic sign-in today"
kubectl -n cattle-monitoring-system get cm rancher-monitoring-grafana --request-timeout=10s -o jsonpath='{.data.grafana\.ini}' | grep -A1 'auth.basic'
echo "== G4 glerp-monitoring chart and values today: names only"
kubectl -n glerp-monitoring get secret -l owner=helm,name=glerp-monitoring,status=deployed --request-timeout=10s -o jsonpath='{.items[0].data.release}' | base64 -d | base64 -d | gunzip | python3 /tmp/valnames.py
echo "== G6 Longhorn space per node, and its scheduling settings"
kubectl -n longhorn-system get nodes.longhorn.io --request-timeout=10s -o go-template='{{range .items}}{{.metadata.name}}:{{range $d, $s := .status.diskStatus}} max={{$s.storageMaximum}} available={{$s.storageAvailable}} scheduled={{$s.storageScheduled}}{{end}}{{"\n"}}{{end}}'
kubectl -n longhorn-system get settings.longhorn.io storage-over-provisioning-percentage storage-minimal-available-percentage --request-timeout=10s -o custom-columns=NAME:.metadata.name,VALUE:.value
echo "== G8 ESO stores: Vault role and mounts"
for s in vault-backend vault-pushwriter; do kubectl get clustersecretstore $s --request-timeout=10s -o jsonpath='{.metadata.name}: role={.spec.provider.vault.auth.kubernetes.role} authMount={.spec.provider.vault.auth.kubernetes.mountPath} kv={.spec.provider.vault.path} version={.spec.provider.vault.version}{"\n"}'; done
} 2>&1 | tee /tmp/prod-gate-3.0.txt
```

**Vault, on each cluster's own Vault** (wherever you normally use the vault CLI; policies hold no secrets). The role names and the `kubernetes` auth mount are the usual ones; on production, use the ones G8 prints if they differ:

```bash
vault read -field=token_policies auth/kubernetes/role/eso-pushwriter
vault read -field=token_policies auth/kubernetes/role/eso-universal-reader
vault policy read <each policy those two name>
```

What the answers decide:
- **G1:** the user name for `maintenanceAdmin.grafanaAdmin.user` (default `admin`). If the password is still the chart default, it is changed before step 1.1: with basic sign-in, anyone who can reach Grafana inside the cluster could use its API as admin with it.
- **G2:** `enabled = false` today; step 1.1 turns it on.
- **G3:** which receiver Secrets dev has, so `importExisting` imports only those.
- **G4:**
  - `cluster.name`: if set today, keep it; it labels the cluster's alerts.
  - Which value blocks move to the agent.
  - Maintenance Admin's host settings.
  - Whether `tlsSecretName` is set.
- **G5:** dev's wildcard TLS Secret (`tlsSecretName`), and whether `*.dev.greenllama.tech` has a wildcard record (the made-up name resolves). Without one, `alerts.dev`, `logs.dev` and `logs-audit.dev` each need a record.
- **G6:** room for the two log volumes. They are 50Gi and 20Gi with two replicas each on the encrypted class, so 140Gi scheduled.
- **G7:** whether external-dns runs on dev, and for which names.
- **G8 (production):** the Vault role each ESO store signs in with, so the Vault checks read the right role.
- **Vault:**
  - The write role needs `create`, `read` and `update` on `secret/data/glerp-monitoring/*` and `secret/metadata/glerp-monitoring/*`.
  - The read role needs `read` on `secret/data/glerp-monitoring/*`.
  - A policy that falls short is extended first, as a Vault change under this task.

## 1. Dev

On dev, 1.2 and 1.3 ran on rc.2 (2026-12-25). In rc.2 the routes of Karma and the log search page had no `kubernetes.io/ingress.class: traefik`, so Traefik ignored them (404). rc.3 adds it, as every GLerp route has it. Dev then upgraded both releases to rc.3, with their values unchanged, and Vector turned on.

On rc.3, Vector crashed on every node: SELinux (enforcing) refused `container_t` any `create` in its checkpoint directory on the node (`/var/lib/vector`, labelled `container_var_lib_t`). From agent rc.4, Vector runs with the SELinux type `spc_t`, as node-exporter does (owner-approved 2026-12-25, for dev and production).

On rc.4, Vector ran, but its first start on the four worker nodes was OOM-killed once at 512Mi. With no checkpoints yet, it read every existing pod log on the node, client pods included, before dropping what it doesn't keep. From agent rc.5, Vector watches only the pods in `vector.namespaces` (it never opens other namespaces' log files), and its memory limit is 1Gi.

On rc.5, wn04's Vector was still OOM-killed at 1Gi, seconds after opening the pod log files, on every restart. rc.6 cut joined lines at 256 KiB (`vector.maxLineBytes`), which didn't help: wn04 has no line that long. The kernel's OOM report showed the memory was Vector's own, and a local test with wn04's backlog (155 MiB) reproduced it. Vector ran a worker thread per CPU core, its buffers hold 1000 events per thread, and every buffered line carried a copy of the node's labels (110 on wn04, the GPU node) and the namespace's and pod's labels and annotations. From agent rc.7, Vector runs 2 threads (`vector.threads`) and copies only the pod fields it stores: 189 MiB instead of 940 MiB in the test.

On rc.7, a failed-SSH test on wn01 reached neither the audit store nor the alert. CentOS Stream 9 now ships OpenSSH 9.9, which logs sign-ins as `sshd-session`, and Vector read only `sshd`, `sudo` and `su` from the journal. From agent rc.8, Vector reads the journal's auth and authpriv facilities (`vector.journald.facilities`), the lines `/var/log/secure` holds.

On rc.8 every check passed. Two refinements followed (owner-approved 2026-12-25), and dev takes them in step 1.5:
- Agent rc.9: Vector drops `pushprox-proxy` and the info lines of four chatty containers (`vector.warningsOnlyContainers`), and removes terminal colour codes. Measured on dev, four containers made 95 % of the general store, mostly repeated lines ([logging.md](logging.md#measured-in-the-store-dev-2026-12-25)).
- glerp-monitoring rc.4: the log alerts stay open an hour after their last match (`victoriaLogs.alerts.keepFiringFor`). The SSH test alert had been in Karma for only 5 minutes.

Steps 1.2 to 1.5 left `directpv.enabled` unset in the agent. It is false by default there; in 2.x it was true. So dev didn't scrape DirectPV from the move to 3.0 (2026-12-25, about 17:15 UTC) until step 1.6 (2026-12-26, about 00:26 UTC), and DirectPVDriveSpaceWarning couldn't fire. This was found while checking production's values. Steps 1.2 and 2.2 now set it.

### 1.1 Grafana basic sign-in (Rancher Monitoring)

1. In Rancher, on the dev cluster: Apps, Installed Apps, `rancher-monitoring`, Upgrade (same version), Edit YAML.
2. Under `grafana:` and `grafana.ini:`, find `auth.basic`, and set:

   ```yaml
   grafana:
     grafana.ini:
       auth.basic:
         enabled: true
   ```

3. Keep everything else. Grafana restarts.

Check, which shows `enabled = true`:

```bash
kubectl -n cattle-monitoring-system get cm rancher-monitoring-grafana --request-timeout=10s -o jsonpath='{.data.grafana\.ini}' | grep -A1 'auth.basic'
```

Back-out: set it back to `false`.

### 1.2 Install glerp-monitoring-agent 1.0.0-rc.9

In Rancher, on the dev cluster: Apps, Charts, `glerp-monitoring-agent`, version `1.0.0-rc.9`, namespace `glerp-monitoring`, name `glerp-monitoring-agent`. Values:

```yaml
cluster:
  name: <G4's cluster.name>
alertmanager:
  # As in glerp-monitoring's values today (Edit YAML there), without passwordSecret and botTokenSecret
  email: {smarthost: <as today>, from: <as today>, to: <as today>, authUsername: <as today>, requireTLS: true}
  telegram: {enabled: <as today>, chatId: <as today>}
  consoleUrl: https://alerts.dev.greenllama.tech:10443
  importExisting:
    smtp: {enabled: true}
    telegram: {enabled: <true if G3 lists telegram-alertmanager-secret>}
directpv:
  enabled: true      # dev and production have DirectPV. 2.x scraped it by default; the agent doesn't.
vector:
  enabled: true
  sink:
    generalUrl: http://glerp-monitoring-vlogs.glerp-monitoring.svc:9428
    auditUrl: http://glerp-monitoring-vlogs-audit.glerp-monitoring.svc:9428
```

Also copy, unchanged from glerp-monitoring's values, each of these that G4 lists:
- `emailDigest`
- `longhorn`
- the rest of `directpv`, except `podSelectorKey` and `podSelectorValue` (no longer used)
- `alerts.longhornNode*`, `alerts.longhornVolumeDegradedFor`, `alerts.directpvDriveWarningPct`, `alerts.nodeFilesystem*`
- `glerpIssue`

Vector starts before its stores exist (step 1.3). It holds the logs in its buffer and sends them once the stores are up.

Check what Rancher saved first: `saved glerp-monitoring-agent`. It shows:
- `cluster.name`;
- `directpv.enabled = true`;
- `vector.enabled = true` and both `vector.sink` URLs;
- the `alertmanager` values above, and the blocks you copied;
- no `null`.

If something is missing, upgrade the agent (same version) and set it, before the other checks:

```bash
kubectl -n cattle-monitoring-system get externalsecret,pushsecret,alertmanagerconfig --request-timeout=10s
kubectl -n glerp-monitoring get ds,pods -l app.kubernetes.io/instance=glerp-monitoring-agent --request-timeout=10s
kubectl -n cattle-monitoring-system port-forward svc/rancher-monitoring-alertmanager 19093:9093 --request-timeout=20s >/dev/null 2>&1 & PF=$!; sleep 3
curl -s http://127.0.0.1:19093/api/v2/status | sed 's/\\n/\n/g' | awk '/^receivers:/{r=1;next} /^[a-z_]+:/{r=0} r && /^- name: cattle-monitoring-system\/glerp-monitoring/'
kill $PF
```

- The ExternalSecrets show `SecretSynced` and the PushSecrets `Synced`, within a minute. This also proves the Vault policies: the PushSecrets need the write role, the ExternalSecrets the read role.
- Two AlertmanagerConfigs are listed: 2.x's `glerp-monitoring` and the agent's `glerp-monitoring-agent`.
- The last three lines list the receivers in the configuration Alertmanager has loaded, read through a short port-forward. Since glerp-monitoring rc.8 the Kubernetes API's proxy can't reach Alertmanager. Rancher's Alertmanager image (`rancher/appco-alertmanager`) has no `amtool`. The API shows secret values as `<secret>`. The list includes the agent's `cattle-monitoring-system/glerp-monitoring-agent/email-alerts`, `email-digest` and `messaging-critical` (with Telegram on), next to 2.x's. The operator leaves out an AlertmanagerConfig whose Secrets are missing, so this is the proof that the agent's delivery works.
- If the agent's receivers are missing: `kubectl -n cattle-monitoring-system get events --field-selector involvedObject.name=glerp-monitoring-agent --request-timeout=10s`. One rejection right at install, `secret "glerp-alerting-smtp" not found`, is normal. The operator reads the AlertmanagerConfig before ESO has made the Secret, and accepts it once the Secret exists (on dev, 30 seconds later).
- The Vector DaemonSet has a pod Running on every node. If no DaemonSet is listed, `vector.enabled` is still false in the agent's values. Upgrade the agent and set it to true, with the two `sink` URLs, in the existing `vector:` block.
- Each alert may be emailed twice until step 1.3.

Back-out: uninstall the agent (Apps, Installed Apps, `glerp-monitoring-agent`, Delete). Vault keeps the imported values.

### 1.3 Upgrade glerp-monitoring to 3.0.0-rc.4

Do this once 1.2's checks pass; if the agent's receivers are missing, 2.x's delivery is still in place to fall back on. Until then each alert may be emailed twice. The two releases' Longhorn and Velero scrapes carry the same labels, so their series merge rather than double, and no storage alert can fire from the overlap. In Rancher, on the dev cluster: Apps, Installed Apps, `glerp-monitoring`, Upgrade, version `3.0.0-rc.4`, Edit YAML.

1. Remove the blocks that moved to the agent in step 1.2: `alertmanager`, `emailDigest`, `healthchecks`, `harvester`, `vector`, `longhorn`, `directpv`, and the `alerts.*` thresholds listed there. The chart stops and names any that are left.
2. Remove `maintenanceAdmin.grafanaToken` and `maintenanceAdmin.auth.password`, and any old `karma.*` keys (the chart names those too).
3. Keep `cluster.name`, and add:

   ```yaml
   tlsSecretName: <G5's dev wildcard Secret>
   karma:
     enabled: true
     host: alerts.dev.greenllama.tech
   victoriaLogs:
     enabled: true
     ui:
       hosts:
         vlogs: logs.dev.greenllama.tech
         vlogs-audit: logs-audit.dev.greenllama.tech
     alerts:
       enabled: true
   ```

4. If G1 showed an admin user other than `admin`, also set `maintenanceAdmin.grafanaAdmin.user: <user>`.

Check what Rancher saved first: `saved glerp-monitoring`. It shows:
- `cluster.name`;
- `karma.enabled = true` and `karma.host`;
- `victoriaLogs.enabled = true`, both `victoriaLogs.ui.hosts`, and `victoriaLogs.alerts.enabled = true`;
- none of the blocks that moved, and no `null`.

If something is missing, upgrade again (same version) and set it, before the other checks:

```bash
kubectl -n cattle-monitoring-system get alertmanagerconfig,externalsecret --request-timeout=10s
kubectl -n glerp-monitoring get externalsecret,pods,pvc --request-timeout=10s
kubectl -n cattle-monitoring-system port-forward svc/rancher-monitoring-alertmanager 19093:9093 --request-timeout=20s >/dev/null 2>&1 & PF=$!; sleep 3
curl -s http://127.0.0.1:19093/api/v2/status | sed 's/\\n/\n/g' | awk '/^receivers:/{r=1;next} /^[a-z_]+:/{r=0} r && /^- name: cattle-monitoring-system\/glerp-monitoring/'
kill $PF
kubectl -n traefik-system get ingressroute --request-timeout=10s -o custom-columns='NAME:.metadata.name,CLASS:.metadata.annotations.kubernetes\.io/ingress\.class,MATCH:.spec.routes[*].match' | grep -E '^NAME|glerp-monitoring'
```

- Only the agent's AlertmanagerConfig is left, and only its receivers (`cattle-monitoring-system/glerp-monitoring-agent/...`) are loaded.
- Five routes, each with CLASS `traefik`: `glerp-monitoring-karma`, `-maintenance-admin`, `-report-server`, `-vlogs-ui` and `-vlogs-audit-ui`. Traefik ignores a route without its class: the host answers 404, and the route is missing from Traefik's dashboard.
- `glerp-monitoring-maintenance-admin-grafana` shows `SecretSynced` in both namespaces. That is Maintenance Admin's Grafana token, made by ESO.
- `glerp-monitoring-vlogs-0`, `glerp-monitoring-vlogs-audit-0`, `glerp-monitoring-karma-*` and `glerp-monitoring-vmalert-logs-*` are Running.
- `data-glerp-monitoring-vlogs-0` and `data-glerp-monitoring-vlogs-audit-0` are Bound on `longhorn-crypto-mariadb-rwo`.

Back-out:
1. Rancher, `glerp-monitoring`, Rollback to the 2.7.0-rc.1 revision.
2. Uninstall the agent (step 1.2).

The two log volumes stay until their PVCs are deleted.

### 1.4 Check it works (dev)

1. **Email.** Send a test alert into dev's Alertmanager. The image has no `amtool`, so post it to Alertmanager's API through a short port-forward:

   ```bash
   kubectl -n cattle-monitoring-system port-forward svc/rancher-monitoring-alertmanager 19093:9093 --request-timeout=20s >/dev/null 2>&1 & PF=$!; sleep 3
   curl -sS -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' http://127.0.0.1:19093/api/v2/alerts \
     -d '[{"labels":{"alertname":"RolloutTest","alert_type":"test","severity":"warning","cluster":"<cluster.name>"},"annotations":{"summary":"3.0 rollout test","description":"Ignore: checking email after the 3.0 upgrade"}}]'
   kill $PF
   ```

   - It prints `200`. (`kubectl create --raw` can't do this: it sends no JSON content type, and Alertmanager answers 415.)
   - The alert reaches the address in the agent's values within a minute, with the subject `[GLerp <cluster.name>] RolloutTest`.
   - It resolves by itself after 5 minutes.
   - To test Telegram, run the same with `"severity":"critical","page":"telegram"` in the labels. That sends to the group, so only on purpose.
2. **Karma.** Open `https://alerts.dev.greenllama.tech:10443`.
   - After the Google sign-in you see RolloutTest and dev's open alerts.
   - Silence RolloutTest for 5 minutes: the silence names you as its author. Then expire it.
3. **Maintenance Admin.** It opens without a second password.
   - Schedule a 10-minute window for one site. Its silence shows in Karma, limited to `cluster=<cluster.name>`.
   - Delete the window: the silence is expired.
4. **Log search.** Open `https://logs.dev.greenllama.tech:10443`, which opens the search page.
   - `* | stats by (log_source, namespace) count()` over the last 15 minutes lists the system namespaces.
   - At `https://logs-audit.dev.greenllama.tech:10443`, a failed SSH login on a node shows within a minute under `{log_source="auth"} "Failed password"`.
   - Kubernetes API audit (`{log_source="k8s-audit"}`) stays empty until RKE2 audit logging is turned on (later).
5. **Daily email.** It arrives at the next `emailDigest.schedule` time (14:00 UTC by default), with the subject `[GLerp <cluster.name>] Email digest: <n> open`.

Comment on huns8akihk with what was done and the checks' results. No addresses or secrets.

### 1.5 Upgrade dev to agent rc.9 and glerp-monitoring rc.4

Dev installed agent rc.8 and glerp-monitoring rc.3 before these refinements. Neither needs a values change.

1. Rancher, on the dev cluster: Apps, Installed Apps, `glerp-monitoring-agent`, Upgrade, version `1.0.0-rc.9`, values unchanged. Vector restarts on each node and carries on from its checkpoints.
2. Then `glerp-monitoring`, Upgrade, version `3.0.0-rc.4`, values unchanged. vmalert-logs restarts.
3. `saved glerp-monitoring-agent` and `saved glerp-monitoring`: the new chart versions, the same values as before, no `null`.

Checks:
- All Vector pods Ready with no restarts: `kubectl -n glerp-monitoring get pods -l app.kubernetes.io/name=vector -o wide --request-timeout=10s`.
- The log alerts carry the keep-firing time (prints 3): `kubectl -n glerp-monitoring get cm glerp-monitoring-vmalert-logs --request-timeout=10s -o jsonpath='{.data.rules\.yaml}' | grep -c keep_firing_for`.
- On the log search page, over the 15 minutes after the upgrade: `{log_source="k8s"} | stats by (container) count()` has no `pushprox-proxy`, and `{log_source="k8s", container="longhorn-manager"}` shows only warnings and errors.

Back-out: upgrade each back to its previous version (agent rc.8, glerp-monitoring rc.3), values unchanged.

### 1.6 Turn DirectPV scraping back on (dev)

1. Rancher, on the dev cluster: Apps, Installed Apps, `glerp-monitoring-agent`, Upgrade, same version (`1.0.0-rc.9`), Edit YAML. Add at the top level:

   ```yaml
   directpv:
     enabled: true
   ```

2. `saved glerp-monitoring-agent`: `directpv.enabled = true`, the other values as before, no `null`.

Checks:
- The PodMonitor exists: `kubectl -n glerp-monitoring get podmonitor glerp-monitoring-agent-directpv --request-timeout=10s`.
- Within two minutes Prometheus has DirectPV's volume series again, 12 as before the gap:

  ```bash
  kubectl get --raw '/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-prometheus:9090/proxy/api/v1/query?query=count(directpv_stats_bytes_used)' --request-timeout=20s
  ```

Back-out: set `directpv.enabled` back to `false` (upgrade, same version).

Done 2026-12-26, about 00:26 UTC: 12 series again, 4 of 4 targets up (wn01 to wn04), the fullest volume 0.45 % used, no alert. Vector didn't restart.

### 1.7 Upgrade dev to agent rc.10 and glerp-monitoring rc.5

These fix what production showed in step 2.4: after a long outage the general log store was OOM-killed by the backlog, and Vector then stayed silent on one node for up to an hour. Neither needs a values change.
- Agent rc.10: Vector retries a store at least every 10 s (`distribution.retry_max_duration_secs`). The default allows waits of up to an hour, with nothing logged meanwhile.
- glerp-monitoring rc.5: both stores get a 512Mi memory request and a 2Gi limit (were 128Mi and 1Gi). In a test with a 4.2 million line backlog from 7 nodes, 1Gi was OOM-killed and 2Gi peaked at 1.3 GiB ([logging.md](logging.md#how-it-was-tested)).

Agent first: Vector restarts on each node and continues from its checkpoints, while the stores are up. The stores then restart once, and every node is sending again within 10 s.

1. Rancher, on the dev cluster: Apps, Installed Apps, `glerp-monitoring-agent`, Upgrade, version `1.0.0-rc.10`, values unchanged.
2. Then `glerp-monitoring`, Upgrade, version `3.0.0-rc.5`, values unchanged. Both log stores restart.
3. `saved glerp-monitoring-agent` and `saved glerp-monitoring`: the new chart versions, the same values as before, no `null`.

Checks:
- All Vector pods Ready with no restarts: `kubectl -n glerp-monitoring get pods -l app.kubernetes.io/name=vector -o wide --request-timeout=10s`.
- Vector has the 10 s cap (prints 2, one per store): `kubectl -n glerp-monitoring get cm glerp-monitoring-agent-vector --request-timeout=10s -o jsonpath='{.data.vector\.yaml}' | grep -c retry_max_duration_secs`.
- The stores have the new memory (prints 2Gi twice): `kubectl -n glerp-monitoring get sts glerp-monitoring-vlogs glerp-monitoring-vlogs-audit --request-timeout=10s -o jsonpath='{range .items[*]}{.spec.template.spec.containers[0].resources.limits.memory}{"\n"}{end}'`.
- Every node is current in the general store, a few minutes after step 2 (7 rows, each `newest` within the last minute or two):

  ```bash
  q='_time:10m * | stats by (host) max(_time) newest, count() lines | sort by (host)'
  kubectl get --raw "/api/v1/namespaces/glerp-monitoring/services/http:glerp-monitoring-vlogs:9428/proxy/select/logsql/query?query=$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$q")" --request-timeout=60s
  ```

Back-out: upgrade each back to its previous version (agent rc.9, glerp-monitoring rc.4), values unchanged.

Done 2026-12-26 (glerp-monitoring at 03:07 UTC, then the agent at 03:08; the reverse order did no harm):
- 7 Vector pods new, Ready, no restarts; their config has the cap.
- Both stores restarted with 512Mi and 2Gi, and no restarts since. They moved nodes: the general store is now on wn02, the audit store on wn01.
- At 03:10:34 every node's newest line was under 25 s old, and no Vector pod had logged an unhealthy or probation message.

## 2. Production

The same as dev, with production's names. Production goes from 2.6.1 straight to 3.0.0, so it also takes 2.7.0's changes ([upgrade-2.7.0.md](upgrade-2.7.0.md)):
- Telegram gets outages only.
- The DirectPV drive alert may fire on its first evaluation.

### 2.1 Grafana basic sign-in

As in step 1.1, on production.

### 2.2 Install the agent

As in step 1.2, with these values. They are the moved values production's G4 listed (2026-12-26); copy each `<as today>` from glerp-monitoring's current values (Installed Apps, `glerp-monitoring`, Values YAML):

```yaml
cluster:
  name: prod-pec-cluster
alertmanager:
  email: {smarthost: <as today>, authUsername: <as today>}
  telegram: {enabled: <as today>, chatId: <as today>}
  consoleUrl: https://alerts.greenllama.tech
  importExisting:
    smtp: {enabled: true}
    telegram: {enabled: true}      # section 0: telegram-alertmanager-secret exists
emailDigest:
  enabled: <as today>
alerts:
  nodeFilesystemWarningPct: <as today>
  nodeFilesystemCriticalPct: <as today>
directpv:
  enabled: true
vector:
  enabled: true
  sink:
    generalUrl: http://glerp-monitoring-vlogs.glerp-monitoring.svc:9428
    auditUrl: http://glerp-monitoring-vlogs-audit.glerp-monitoring.svc:9428
```

- `from`, `to` and `requireTLS` aren't set on production: their defaults are the same in both charts.
- `directpv.podSelectorValue` isn't copied: it is no longer used.

`saved glerp-monitoring-agent` shows each value above, with `authUsername` hidden, and no `null`. `emailDigest.enabled` and the two thresholds show only where they differ from the agent's defaults (true, 80 and 90), because Rancher saves only what differs.

Then the checks of step 1.2, and the DirectPV PodMonitor exists: `kubectl -n glerp-monitoring get podmonitor glerp-monitoring-agent-directpv --request-timeout=10s`.

Production has Telegram on, so the receivers include the agent's `messaging-critical`, and the ExternalSecrets include `glerp-alerting-telegram` next to `glerp-alerting-smtp`. If they're missing, `alertmanager.telegram.enabled` isn't true in the agent's values: upgrade the agent (same version) and set it, with `chatId`. Do 2.3 only after this, because 2.3 removes 2.6.1's configuration, which is what pages Telegram until then.

Before step 2.3, check that the certificate of production's `tlsSecretName` covers the three new names. Karma's and the log search page's routes use it, as the report server's does today:

```bash
t=$(kubectl -n glerp-monitoring get secret -l owner=helm,name=glerp-monitoring,status=deployed --request-timeout=10s -o jsonpath='{.items[0].data.release}' | base64 -d | base64 -d | gunzip | python3 -c 'import json,sys; print((json.load(sys.stdin).get("config") or {}).get("tlsSecretName",""))')
echo "tlsSecretName=$t"
kubectl -n traefik-system get secret "$t" --request-timeout=10s -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -ext subjectAltName -enddate
```

It lists `*.greenllama.tech` (or the three names) and an end date weeks away.

Done 2026-12-26, with Telegram turned on in a second upgrade (same version): both receiver ExternalSecrets `SecretSynced`, the agent's three receivers loaded, Vector on all 7 nodes with no restarts, and the certificate covers `*.greenllama.tech` until 2027-02-22. `alerts.nodeFilesystemWarningPct` wasn't saved in the agent, so 80 applies there (see 2.3).

### 2.3 Upgrade glerp-monitoring to 3.0.0-rc.4

As in step 1.3, from 2.6.1. In Edit YAML:
1. Remove what moved to the agent in 2.2: `alertmanager`, `emailDigest`, `directpv` (with its `podSelectorValue`), `alerts.nodeFilesystemWarningPct` and `alerts.nodeFilesystemCriticalPct`. Before deleting `alerts.nodeFilesystemWarningPct`, note its value: if it isn't 80, set it in the agent afterwards (upgrade, same version).
2. Remove `maintenanceAdmin.grafanaToken` and `maintenanceAdmin.auth.password`. Delete only those two lines: `maintenanceAdmin.auth` keeps `mode`, `header` and `username`, or Rancher saves them as `null`.
3. Keep the rest as it is:
   - `cluster.name`, `tlsSecretName`, `externalDnsTarget`;
   - `reportHostname`, `reportPort`, `scanTargets`, `zapScan`, `kubeBench`, `trivy-operator`, `prometheus-pushgateway`, `ghcrRegistryAuth`;
   - `victoriaMetrics.resources`;
   - `maintenanceAdmin.enabled`, `hostname`, `port` and `externalDnsTarget`.
4. Add:

```yaml
karma:
  enabled: true
  host: alerts.greenllama.tech
victoriaLogs:
  enabled: true
  ui:
    hosts:
      vlogs: logs.greenllama.tech
      vlogs-audit: logs-audit.greenllama.tech
  alerts:
    enabled: true
```

- `tlsSecretName` keeps production's value, whose certificate the check after 2.2 showed. Maintenance Admin keeps the chart's default TLS Secret, as today.
- Maintenance Admin already signs in through `google-mfa` on production. From 3.0 it takes the user from that sign-in, with no second password.
- `victoriaMetrics.resources` keeps production's limits (1 CPU, 1Gi). Its memory request rises from 64Mi to 3.0's default 256Mi, and VictoriaMetrics restarts once.
- external-dns publishes the three new names within a few minutes, as for every route under greenllama.tech.

Back-out: Rollback to the 2.6.1 revision, then uninstall the agent.

Done 2026-12-26, about 01:10 UTC (revision 29):
- Only the agent's routing is loaded.
- Maintenance Admin's Grafana token is synced in both namespaces.
- Both log volumes are Bound on `longhorn-crypto-mariadb-rwo`.
- All five routes have class `traefik`.
- 28 DirectPV series come from the agent.

`tlsSecretName` and `victoriaMetrics.resources` dropped out of the saved values. Their values equal 3.0's defaults (`letsencrypt-greenllama-tech-tls`; 1 CPU and 1Gi), so Rancher no longer stores them, and nothing changed.

### 2.4 Check it works

As in step 1.4, at `https://alerts.greenllama.tech`, `https://logs.greenllama.tech` and `https://logs-audit.greenllama.tech`. Also:
- Only the agent scrapes DirectPV now. Prometheus still has its volume series (prints a count above 0):

  ```bash
  kubectl get --raw '/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-prometheus:9090/proxy/api/v1/query?query=count(directpv_stats_bytes_used)' --request-timeout=20s
  ```

- In Karma, Silences: 2.6.1 left the silence of a deleted maintenance window running to its end time. Expire any silence whose window is gone.

Done 2026-12-26, about 02:00 UTC:
- Karma showed production's alerts after Google sign-in. A test alert reached the alert mailbox once, at 01:13 UTC.
- Maintenance Admin opened with no second password. A test window made a Karma silence under the owner's Google identity, matching only GLerp alerts on prod-pec-cluster.
- Logs showed in both search pages. A `logger -p authpriv.notice` line from cn01 reached the audit store. cn01 and cn02 simply had no older sign-in lines.
- Disk thresholds: the owner set warning 90 % and critical 98 % in the agent, on production and dev. 2.6.1 had 90 and 95.

One problem was found: the general store was OOM-killed 4 times at its 1Gi limit, the last at 01:23 UTC.
- The agent went in at 00:48 (step 2.2) and the stores about 25 minutes later (step 2.3), so every node had a backlog when the stores started.
- After 5 failures, Vector stops sending and retries after waits that double, with nothing logged meanwhile.
- cn02's first wait began at 00:48:29. Its retry at about 01:22 met the OOM, so its next wait ran 34 minutes. It resumed at 01:56:45, and its backlog arrived, since the disk buffer had kept it. By 02:36 every node was current.
- Step 2.5 fixes both causes.

### 2.5 Upgrade production to agent rc.10 and glerp-monitoring rc.5

As step 1.7, on the production cluster, once dev has passed 1.7's checks. Agent first, then glerp-monitoring; values unchanged. The same checks apply.

Done 2026-12-26, a minute after dev, at 03:07 to 03:09 UTC:
- 7 Vector pods new, Ready, no restarts, with the cap.
- Both stores restarted with 2Gi, no restarts since; both now run on wn01.
- At 03:38:52 all 7 nodes had lines from the last 5 minutes: the workers within about 10 s, the quiet control-plane nodes within 2 minutes.
- No Vector pod had logged an unhealthy or probation message.
- `saved`: agent revision 4 (1.0.0-rc.10) and glerp-monitoring revision 30 (3.0.0-rc.5), the same values as before, no `null`.

### 2.6 Upgrade dev, then production, to glerp-monitoring rc.6

Two follow-ups the owner approved on 2026-12-26. Neither needs a values change.
- Karma hides AlertingWorks when it opens (`karma.defaultFilters`). It fires all the time on purpose, as the agent's weekly heartbeat email. Removing the filter in Karma's search bar shows it.
- blackbox-exporter's CPU limit rises from 100m to 500m. At 100m, production's exporter was throttled in 28.8 % of CPU periods, which stretched probe times and raised Rancher's CPUThrottlingHigh.

On each cluster, dev first:
1. Rancher: Apps, Installed Apps, `glerp-monitoring`, Upgrade, version `3.0.0-rc.6`, values unchanged. Karma and blackbox-exporter restart.
2. `saved glerp-monitoring`: chart 3.0.0-rc.6, the same values as before, no `null`.

Checks:
- Karma opens without AlertingWorks, and its filter bar shows `alertname!=AlertingWorks`.
- The new limit (prints 500m): `kubectl -n glerp-monitoring get deploy glerp-monitoring-blackbox-exporter --request-timeout=10s -o jsonpath='{.spec.template.spec.containers[0].resources.limits.cpu}'`.
- The probes still answer (prints a count above 0): `kubectl get --raw '/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-prometheus:9090/proxy/api/v1/query?query=count(probe_success)' --request-timeout=20s`.

Back-out: upgrade back to 3.0.0-rc.5, values unchanged.

Also on dev, owner-approved the same day: delete the IngressRoute `glerp-sec-audit-report-server` in traefik-system. It was left behind by the decommissioned glerp-sec-audit chart. Its Service no longer exists, so Traefik ignored the route but logged an error about it 6,400 times an hour.

Done 2026-12-26: dev at 03:53 UTC (revision 53), production by 03:59 (revision 32).
- On both: chart 3.0.0-rc.6 with the same values as rc.5 and no `null`; the limit prints 500m; the probes answer (dev 3, production 9).
- Dev's new blackbox-exporter was throttled in 1.04 % of CPU periods over its first 3 minutes, against 7.8 % at 100m.
- Dev's Karma, fetched inside the cluster (Service port 80), serves the four default filters with `alertname!=AlertingWorks`. Production doesn't override `karma.defaultFilters`.
- The orphaned route's errors stopped: about 100 a minute until 03:53, none from 03:54, while the other routes' errors went on.
- Production has no orphaned routes: the owner searched its Traefik logs for `kubernetes service not found` over an hour and found none. The same search on dev found both of dev's.
- Also on dev, a `logger` test line from dev-pec-cn01 reached the audit store at 03:44:50: sign-in logs still arrive after agent rc.10.

### 2.7 Upgrade dev, then production, to glerp-monitoring rc.7 (the log stores' NetworkPolicy)

Approved by the owner on 2026-12-26. VictoriaLogs has no sign-in of its own, and until rc.7 any pod in any namespace could search or write to the stores, client sites included: their NetworkPolicies limit only incoming traffic. rc.7 adds a NetworkPolicy per store that admits only this namespace (the agent's Vector, the log alerts) and Traefik (the search pages, the intake). Rendered with production's values, rc.7 differs from rc.6 by those two NetworkPolicies only, so nothing restarts.

On each cluster, dev first:
1. Rancher: Apps, Installed Apps, `glerp-monitoring`, Upgrade, version `3.0.0-rc.7`.
   - Dev: also add `victoriaLogs.networkPolicy.extraNamespaces: [glerp-alerting-dev]`, the Alert Management test namespace, so that its read-only queries keep working. Take it out when that namespace is torn down.
   - Production: values unchanged.
2. `saved glerp-monitoring`: chart 3.0.0-rc.7, the same values as before (plus the dev line above), no `null`.

Checks:
- Both policies exist (also listed: `glerp-monitoring-maintenance-admin`): `kubectl -n glerp-monitoring get networkpolicy --request-timeout=10s`.
- Vector still delivers: in the log search page, `_time:5m * | stats by (host) count() lines, max(_time) last` lists all 7 nodes, each with a time in the last minute.
- The audit store too, through its own search page: run `sudo true` on any node, then search for `_time:5m program:sudo`. The line appears within about 20 seconds. On a quiet night the audit store gets nothing at all: it only receives sign-ins, sudo and su.
- The log alerts still query their store. vmalert logs nothing when its queries succeed, so ask it for each rule's last result instead, at least 15 minutes after the upgrade (`logs.k8s-audit` runs every 15 minutes, `logs.ssh` every 5). It prints `3 "health":"ok"` and `3 "lastError":""`:

  ```bash
  kubectl get --raw /api/v1/namespaces/glerp-monitoring/services/glerp-monitoring-vmalert-logs:8880/proxy/api/v1/rules --request-timeout=10s | grep -o -E '"(health|lastError)":"[^"]*"' | sort | uniq -c
  ```

- A site's pod is refused, which is the point of the change. Use Green Llama's own site, not a client's: `glfam` on dev, `greenllama` on production. It prints a timeout error; before rc.7 it printed nothing:

  ```bash
  NS=glfam   # production: NS=greenllama
  D=$(kubectl -n $NS get deploy -o name --request-timeout=10s | grep -- '-gunicorn$')
  kubectl -n $NS exec "$D" --request-timeout=30s -- python3 -c "import urllib.request; urllib.request.urlopen('http://glerp-monitoring-vlogs.glerp-monitoring.svc:9428/health', timeout=5)"
  ```

After rc.7, the Kubernetes API proxy query in steps 1.7 and 2.5 no longer reaches the stores. Use port-forward instead ([logging.md](logging.md#the-log-search-page)).

Back-out: upgrade back to 3.0.0-rc.6, values unchanged, or set `victoriaLogs.networkPolicy.enabled: false`.

Production took this step inside 2.8, going straight from rc.6 to rc.8 on 2026-12-26; its results are under 2.8.

Dev done 2026-12-26, about 12:32 UTC (revision 54):
- Chart 3.0.0-rc.7. The only change in the saved values is the `extraNamespaces` line, and the two policies are listed with Maintenance Admin's.
- glfam's pod timed out, as intended.
- At 12:38 every node's newest line was seconds old. No Vector pod logged a delivery error in the hour, and nothing restarted.
- The three log-alert rules last ran at 12:36 and 12:37, healthy, with no error.
- The audit store got no new lines after 03:44 because nobody signed in or used sudo. Its policy matches the general store's, and a query from the test namespace reached it.
- Nobody has opened the search pages since. Traefik reaches Maintenance Admin through the same kind of policy and has served its pages since 2026-12-25.

### 2.8 Upgrade dev, then production, to glerp-monitoring rc.8 (NetworkPolicies for Karma, Alertmanager and the Pushgateway)

Approved by the owner on 2026-12-26. The owner decided that client sites' outgoing connections stay open (the SOC2 session documents that decision). Services with no sign-in of their own are protected at their end instead. Three were still open to any pod, client sites included (checked from a plain namespace on dev):
- Rancher Monitoring's Alertmanager. It accepts new silences, so a silence could hide alerts.
- Karma. It passes silences on to Alertmanager and takes their author from a header any pod could set.
- The Pushgateway, where the weekly scans push the results the security dashboard shows.

rc.8 adds a NetworkPolicy for each:
- Karma: Traefik only, port 8080.
- Alertmanager, in `cattle-monitoring-system`: that namespace (Prometheus) and `glerp-monitoring` (Karma, Maintenance Admin, the log alerts), every port.
- The Pushgateway: `glerp-monitoring` (the scan jobs) and `cattle-monitoring-system` (Prometheus), port 9091.

Rendered with dev's and production's values, rc.8 differs from rc.7 by those three objects only, so nothing restarts. Rancher Monitoring's Prometheus stays open: it's read-only, and a policy would cut Rancher's links to its pages.

Side effect: Rancher's own Alertmanager pages go through the Kubernetes API's proxy, which the policy refuses, so they no longer open. Karma replaces them. For Alertmanager's API from a shell, use the port-forward in 1.2.

Production goes after rc.7 is live there, because rc.7's stores prove first that probes and Traefik work under a NetworkPolicy on production's network. Before upgrading production, run the read-only checks under "Before production" below and send the output to the Alert Management session. Upgrade once it has read them.

On each cluster, dev first:
1. Rancher: Apps, Installed Apps, `glerp-monitoring`, Upgrade, version `3.0.0-rc.8`, values unchanged.
2. `saved glerp-monitoring`: chart 3.0.0-rc.8, the same values as before, no `null`.

Checks:
- The policies. `glerp-monitoring` lists five: `glerp-monitoring-karma`, `ingress-allow-customselector-prometheus-pushgateway` and rc.7's three. `cattle-monitoring-system` lists `glerp-monitoring-alertmanager`:

  ```bash
  kubectl -n glerp-monitoring get networkpolicy --request-timeout=10s
  kubectl -n cattle-monitoring-system get networkpolicy --request-timeout=10s
  ```

- Karma opens after the Google sign-in and lists the alerts: one Alertmanager, connected, no red banner. That proves both Traefik to Karma and Karma to Alertmanager.
- Prometheus still delivers to Alertmanager. At least 10 minutes after the upgrade, the first command prints 0 (errors) and the second a number above 0 (alerts received):

  ```bash
  P=/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-prometheus:9090/proxy/api/v1/query
  kubectl get --raw "$P?query=sum(increase(prometheus_notifications_errors_total%5B10m%5D))" --request-timeout=10s | grep -o '"value":\[[^]]*\]'
  kubectl get --raw "$P?query=sum(increase(alertmanager_alerts_received_total%5B10m%5D))" --request-timeout=10s | grep -o '"value":\[[^]]*\]'
  ```

- A site's pod is refused by all four: rc.7's log store and rc.8's three. Use Green Llama's own site: `glfam` on dev, `greenllama` on production. Each line names the address, then `urllib.error.URLError: <urlopen error timed out>`; an address that answers prints `reachable 200` instead. (Filter out kubectl's `command terminated` line: with only `tail -1` that line is all you see, whatever the error.)

  ```bash
  NS=glfam   # production: NS=greenllama
  D=$(kubectl -n $NS get deploy -o name --request-timeout=10s | grep -- '-gunicorn$')
  for u in http://glerp-monitoring-vlogs.glerp-monitoring.svc:9428/health http://rancher-monitoring-alertmanager.cattle-monitoring-system.svc:9093/-/ready http://glerp-monitoring-karma.glerp-monitoring.svc/health http://glerp-monitoring-prometheus-pushgateway.glerp-monitoring.svc:9091/-/ready; do
    printf '%s  ' "${u#http://}"
    kubectl -n $NS exec "$D" --request-timeout=30s -- python3 -c "import sys,urllib.request; print('reachable', urllib.request.urlopen(sys.argv[1], timeout=5).status)" "$u" 2>&1 | grep -v '^command terminated' | tail -1
  done
  ```

- After the next weekly scans (Sundays: ZAP at 02:00 UTC until rc.10, 05:00 from rc.11; kube-bench at 03:00), the Pushgateway holds that day's results. In Prometheus, `push_time_seconds{job=~"kube-bench|zap"}` shows the new push times.

Back-out:
- If alerts stop reaching Alertmanager, delete its policy at once: `kubectl -n cattle-monitoring-system delete networkpolicy glerp-monitoring-alertmanager --request-timeout=10s`. Then upgrade back to 3.0.0-rc.7, values unchanged; otherwise the next upgrade recreates the policy.
- Or turn one policy off: `karma.networkPolicy.enabled: false`, `alertmanagerNetworkPolicy.enabled: false`, or `prometheus-pushgateway.networkPolicy: null`.

Dev done 2026-12-26, 16:43 UTC (revision 55):
- Chart 3.0.0-rc.8 with the same 31 values as revision 54. The five policies are listed, and Alertmanager's.
- From the Alert Management test namespace, Alertmanager, Karma and the Pushgateway time out. Prometheus and the log store, which these policies don't cover, answer.
- In the 50 minutes after the upgrade, Prometheus sent 167 alerts to Alertmanager and Alertmanager received 167, with no errors and nothing dropped. Prometheus still scrapes Alertmanager and the Pushgateway.
- Karma logged only INFO lines and kept collecting from Alertmanager. The log-alert rules are healthy, with no send errors. Nothing restarted.
- Karma opened through the Google sign-in at 17:53 UTC (owner), and Traefik served it.

Before production (read-only). Run these before the upgrade: the Alertmanager query in 3 goes through the API proxy, which rc.8 closes. Each was tested on dev.

```bash
# 1. The Alertmanager policy selects one pod: alertmanager-rancher-monitoring-alertmanager-0
kubectl -n cattle-monitoring-system get pods -l alertmanager=rancher-monitoring-alertmanager --request-timeout=10s
# 2. Prometheus is on the pod network, so Alertmanager sees it as cattle-monitoring-system. Prints an empty line or false.
kubectl -n cattle-monitoring-system get pod prometheus-rancher-monitoring-prometheus-0 -o jsonpath='{.spec.hostNetwork}{"\n"}' --request-timeout=10s
# 3. No other sender: over 24 h Prometheus sent about as many alerts as Alertmanager received
#    (dev: 5283 and 5291), and every open alert links to this cluster's Prometheus (one cluster id).
P=/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-prometheus:9090/proxy/api/v1/query
kubectl get --raw "$P?query=sum(increase(prometheus_notifications_sent_total%5B24h%5D))" --request-timeout=10s | grep -o '"value":\[[^]]*\]'
kubectl get --raw "$P?query=sum(increase(alertmanager_alerts_received_total%5B24h%5D))" --request-timeout=10s | grep -o '"value":\[[^]]*\]'
kubectl get --raw /api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-alertmanager:9093/proxy/api/v2/alerts --request-timeout=10s | grep -o -E '"generatorURL":"[a-z]+://[^/"]+(/k8s/clusters/[^/"]+)?' | sort | uniq -c
# 4. Only kube-bench and ZAP push to the Pushgateway
kubectl get --raw "$P?query=count%20by%20(job)%20(push_time_seconds)" --request-timeout=10s | grep -o '"job":"[^"]*"'
# 5. No route sends Traefik traffic to Alertmanager or the Pushgateway. Prints nothing.
kubectl get ingressroute,ingress -A -o json --request-timeout=10s | grep -o -E '"name": "[^"]*(alertmanager|pushgateway)[^"]*"' | sort | uniq -c
# 6. Policies already in cattle-monitoring-system (dev had none). Policies add up, so one already there doesn't conflict.
kubectl -n cattle-monitoring-system get networkpolicy --request-timeout=10s
```

Production results, 2026-12-26 about 17:58 UTC, all as expected: one Alertmanager pod, Prometheus on the pod network, 3752 alerts sent and 3754 received in 24 h, the three open alerts all from production's own Prometheus, only kube-bench and ZAP pushing, no route to Alertmanager or the Pushgateway, and no policies in `cattle-monitoring-system`.

Production may go straight from rc.6 to rc.8, which includes rc.7's store policies. What rc.7 was to prove first is already shown there: Maintenance Admin has run behind the same kind of Traefik-only policy since rc.4, and opened through Traefik on 2026-12-26. After a direct upgrade, run 2.7's checks too.

Production done 2026-12-26, about 18:03 UTC (revision 33, straight from rc.6, so 2.7 too):
- Chart 3.0.0-rc.8 with the same 30 values. The five policies are listed, and Alertmanager's.
- greenllama's pod times out on all four: the log store, Alertmanager, Karma and the Pushgateway.
- In the 10 minutes before the check, Prometheus delivered 21 alerts to Alertmanager with no errors. The three log-alert rules are healthy.
- All 7 nodes current in the log search page, and a `sudo` on prd-pec-cn01 reached the audit store at 18:38:58 UTC. Karma opens with no error banner.
- ZAP results are current: greenllama and beltonparks were scanned on 2026-12-20, at about 02:03 and 02:19 UTC.
- Karma showed `PrometheusMissingRuleEvaluations`. It isn't from rc.8: Rancher's own `kube-apiserver-burnrate.rules` missed 3,408 runs in three days on production (dev: 1,272). See "Later".

## 3. After a day of normal email on each cluster

A day of normal email means the agent has been in for at least a day, its routes have delivered email (the install's test alert counts), and no send has failed. The daily digest isn't the test: with nothing open it sends nothing, as on dev on 2026-12-26. Prometheus counts the last 24 hours. The first command prints 0 (failed sends), the second the emails sent:

```bash
P=/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-prometheus:9090/proxy/api/v1/query
kubectl get --raw "$P?query=sum(increase(alertmanager_notifications_failed_total%5B24h%5D))" --request-timeout=10s | grep -o '"value":\[[^]]*\]'
kubectl get --raw "$P?query=sum(increase(alertmanager_notifications_total%7Bintegration%3D%22email%22%7D%5B24h%5D))" --request-timeout=10s | grep -o '"value":\[[^]]*\]'
```

Before deleting anything, check that only the import reads the hand-made Secrets. The first two commands print 0. The import's PushSecrets show `None` for deletion, so removing them leaves Vault's copy:

```bash
kubectl -n cattle-monitoring-system get alertmanager,alertmanagerconfig -o yaml --request-timeout=10s | grep -c -E 'alertmanager-smtp-secret|telegram-alertmanager-secret'
kubectl get pods,cronjobs -A -o yaml --request-timeout=30s | grep -c -E 'alertmanager-smtp-secret|telegram-alertmanager-secret'
kubectl -n cattle-monitoring-system get externalsecret,pushsecret --request-timeout=10s
kubectl -n cattle-monitoring-system get pushsecret -o custom-columns=NAME:.metadata.name,DELETION:.spec.deletionPolicy,UPDATE:.spec.updatePolicy --request-timeout=10s
```

Dev, 2026-12-26: 9 emails and 2 Telegram messages in three days, none failed; no daily digest that day, because nothing was open. Alertmanager mounts only the operator's Secrets, the agent's AlertmanagerConfig is the only one, and no pod or CronJob in either monitoring namespace refers to the hand-made Secrets. The two receiver ExternalSecrets show `SecretSynced`, and both import PushSecrets are `Synced` with deletion `None` and update `IfNotExists`.

Dev done 2026-12-26, 18:22 UTC (agent revision 13): the saved values lost only the two import lines, the PushSecrets are gone, both hand-made Secrets and the 2.x Grafana service account are deleted. Afterwards the receiver ExternalSecrets still synced and Alertmanager listed only the agent's three receivers. Its configuration didn't change (last reload the day before, successful), the operator logged no errors, and in the next half hour 102 alerts arrived from Prometheus with no errors and no failed sends.

Production done 2026-12-26, about 19:05 UTC (agent revision 5), with the same results as dev. Its checks passed at 18:56 UTC: no failed sends, 2 emails in 24 hours, nothing referring to the hand-made Secrets, the receivers synced, and the PushSecrets set to deletion `None`. It ran after 18 hours rather than a full day: delivery through the new path had already worked, and nothing used the old Secrets.

On each cluster:
1. In the agent's values, set `alertmanager.importExisting.smtp.enabled: false` and `alertmanager.importExisting.telegram.enabled: false`. The receiver Secrets keep coming from Vault. False is the default, so `saved glerp-monitoring-agent` then shows no `importExisting` lines, and `kubectl -n cattle-monitoring-system get pushsecret --request-timeout=10s` prints `No resources found`.
2. Delete the hand-made Secrets:

   ```bash
   kubectl -n cattle-monitoring-system delete secret alertmanager-smtp-secret telegram-alertmanager-secret --request-timeout=10s
   ```

3. In Grafana (Administration, Service accounts), delete the old service account that Maintenance Admin used in 2.x (the 2.x guide named it `maintenance-admin`). The new one is `glerp-maintenance-admin`, and Maintenance Admin now reads its token from `glerp-monitoring-maintenance-admin-grafana`.
4. Check that delivery doesn't depend on what was removed. The receiver ExternalSecrets still show `SecretSynced` (`kubectl -n cattle-monitoring-system get externalsecret --request-timeout=10s`). The port-forward check in 1.2 still lists only the agent's receivers.
5. Comment on huns8akihk.

Then close the old production upgrade task to 2.7.0 (458isg7rb3): 3.0 replaces it.

## Later, each its own step and approval

- **Dead-man switch in Google Cloud Monitoring, production only: DONE 2026-12-27** (change task bphku5dpg9; healthchecks.io was dropped). Production's Alertmanager pings a small Cloud Run service every 5 minutes, and Google alerts in the outage Telegram chat when the pings stop for 15 minutes (no email: the team Group refuses outside mail). That covers what production can't report itself: the site's internet, power or Harvester, production, Prometheus or Alertmanager down, or every email failing. Only production has SLAs, and the other clusters share its site. Agent 1.0.0-rc.11 on production with the switch on; end-to-end test passed 2026-12-27. Setup, what the alert means, snoozing: [dead-man-switch.md](dead-man-switch.md).
- **iDRAC hardware alerts** on production: `snmpExporter`, see [idrac-snmp.md](idrac-snmp.md). The interim block of pod traffic to host and iDRAC addresses (SOC 2 G-28, card pp0cmitg8i) would stop this polling. Either give the exporter pod a narrow exception in that block (UDP 161, iDRAC addresses only), or poll from Harvester's own monitoring.
- **The Rancher management cluster and Harvester.** Decided 2026-12-27: each routes its own alerts with the agent, Harvester keeps its metrics and dashboards, and only audit and sign-in logs go to production's log intake ([harvester.md](harvester.md)). Alerts first, then logs, each with its own change task. Alerts done on both 2026-12-27 (6qk9bgpv4v, agent 1.0.0-rc.12).
- **RKE2 API audit logging** (SOC 2 G-10), which fills `{log_source="k8s-audit"}`.
- **Rancher Monitoring's slow API-server rules.** Rancher's built-in `kube-apiserver-burnrate.rules` (30-second interval) runs longer than its interval on both clusters: on production it missed 3,408 of about 8,640 runs in the three days to 2026-12-26, on dev 1,272. That sets off `PrometheusMissingRuleEvaluations`, and the other rule groups miss a few runs too. Its alerts (`KubeAPIErrorBudgetBurn`) are Rancher built-ins: Karma shows them, but nothing emails them. Options, in `rancher-monitoring` on each cluster: turn off `defaultRules.rules.kubeApiserverBurnrate` and `kubeApiserverSlos`, or give Prometheus more CPU. A Rancher Monitoring change, so its own change task.
