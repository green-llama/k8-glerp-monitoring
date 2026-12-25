# Runbook: central alerting and logs (glerp-monitoring 3.0.0, three charts)

The steps of Change Management task **huns8akihk**, in order. Each step needs the task's approval comment first, and gets a comment on the task when done. Steps 1 to 9 (alerting) are due by **2027-01-29**; step 10 (central logs) follows in February. What changes and why: [upgrade-3.0.0.md](upgrade-3.0.0.md).

**Before step 1:** every cluster runs glerp-monitoring 2.7.0 final where it runs glerp-monitoring today (production: task 458isg7rb3), and the read-only checks in section 0 have been run and reviewed. Their answers fill in the parts marked **(Q*n*)**, **(D*n*)** and **(M*n*)**.

Conventions:
- One Vault path, three spellings. The Vault CLI writes `secret/glerp-monitoring/smtp`; an ExternalSecret key is `secret/data/glerp-monitoring/smtp`; a PushSecret `remoteKey` is `glerp-monitoring/smtp` (ESO adds the mount). The charts already use the right one; this matters only for commands you type.
- `<...>` is a value to fill in. Never put a password, token or ping URL in values, cards or evidence files. Commands that move a secret pipe it, so it is never printed or kept in shell history.
- Chart values are changed in Rancher (Apps, Installed Apps, the release, Upgrade, Edit YAML). Change only what the step shows. A new chart is installed from Apps, Charts, the `green-llama` repository.
- Release names used below: `glerp-monitoring` (as today, in the namespace Q9 shows), `glerp-monitoring-agent` and `glerp-alerting-hub`. Install the two new releases in the `glerp-monitoring` namespace, except on the management cluster and Harvester (steps 8 and 9). Their objects go where their `namespace` values say, whatever the release's namespace.

## 0. Read-only checks

Nothing is changed. The pod in Q10 is a server-side dry run: the API server admits or refuses it and stores nothing. Run each batch on a server node of its cluster, as for earlier checks (no helm needed), and paste the output back. The management cluster's batch comes before step 8, Harvester's before step 9.

**Production:**

```bash
{
T='{{range .items}}{{if eq .metadata.name "glerp-monitoring"}}{{.metadata.namespace}}: chart {{.spec.chart.metadata.version}}
  value names: {{with .spec.values}}{{range $k, $v := .}}{{$k}}{{if eq (printf "%T" $v) "map[string]interface {}"}}[{{range $k2, $v2 := $v}}{{$k2}} {{end}}]{{end}} {{end}}{{end}}
  cluster: {{with .spec.values}}{{with .cluster}}{{range $k, $v := .}}{{$k}}={{$v}} {{end}}{{end}}{{end}}
  maintenanceAdmin: {{with .spec.values}}{{with .maintenanceAdmin}}hostname={{.hostname}} externalDnsTarget={{.externalDnsTarget}}{{end}}{{end}}
  receiver Secrets: {{with .spec.values}}{{with .alertmanager}}{{with .email}}{{with .passwordSecret}}email={{.name}}/{{.key}} {{end}}{{end}}{{with .telegram}}telegram.enabled={{.enabled}} {{with .botTokenSecret}}telegram={{.name}}/{{.key}}{{end}}{{end}}{{end}}{{end}}
{{end}}{{end}}'
echo "== Q1 ESO stores: ready, and which namespaces may use them"
kubectl get clustersecretstore --request-timeout=10s -o custom-columns=NAME:.metadata.name,READY:.status.conditions[0].reason,CONDITIONS:.spec.conditions
echo "== Q2 Vault mount, auth mount and role behind each store"
kubectl get clustersecretstore --request-timeout=10s -o jsonpath='{range .items[*]}{.metadata.name}: path={.spec.provider.vault.path} version={.spec.provider.vault.version} authMount={.spec.provider.vault.auth.kubernetes.mountPath} role={.spec.provider.vault.auth.kubernetes.role}{"\n"}{end}'
echo "== Q3 Alertmanager: which AlertmanagerConfigs it reads, and how it matches them"
kubectl -n cattle-monitoring-system get alertmanager --request-timeout=10s -o jsonpath='{range .items[*]}{.metadata.name} selector={.spec.alertmanagerConfigSelector} ns={.spec.alertmanagerConfigNamespaceSelector} matcher={.spec.alertmanagerConfigMatcherStrategy}{"\n"}{end}'
echo "== Q4 Prometheus: ScrapeConfig selectors, extra Alertmanagers, mounted Secrets"
kubectl -n cattle-monitoring-system get prometheus --request-timeout=10s -o jsonpath='{range .items[*]}{.metadata.name} scrapeConfigSelector={.spec.scrapeConfigSelector} scrapeConfigNs={.spec.scrapeConfigNamespaceSelector} additionalAM={.spec.additionalAlertManagerConfigs} secrets={.spec.secrets}{"\n"}{end}'
echo "== Q5 Traefik: image, host networking, Service type and traffic policy"
kubectl get pods -A --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,IMAGE:.spec.containers[0].image,HOSTNET:.spec.hostNetwork | grep -i -E '^NS|traefik'
kubectl get svc -A --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.type,POLICY:.spec.externalTrafficPolicy | grep -i -E '^NS|traefik'
echo "== Q6 external-dns and DDNS: arguments and settings, secrets filtered out"
kubectl get deploy,ds,cronjob -A --request-timeout=10s 2>&1 | grep -i -E '^NAMESPACE|external-dns|ddns'
for d in $(kubectl get deploy -A --no-headers --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name | awk '/external-dns|ddns/ {print $1 "/" $2}'); do
  echo "$d"; kubectl -n ${d%/*} get deploy ${d#*/} --request-timeout=10s -o jsonpath='{range .spec.template.spec.containers[0].args[*]}  {@}{"\n"}{end}{range .spec.template.spec.containers[0].env[*]}  {.name}={.value}{"\n"}{end}' | grep -v -i -E 'key|secret|token|password|auth'
done
echo "== Q7 Grafana admin Secret: key names only"
kubectl -n cattle-monitoring-system get secret rancher-monitoring-grafana --request-timeout=10s -o go-template='{{range $k, $v := .data}}{{$k}} {{end}}{{"\n"}}'
echo "== Q8 Today's receiver Secrets: key names only"
for s in alertmanager-smtp-secret telegram-alertmanager-secret; do printf '%s: ' $s; kubectl -n cattle-monitoring-system get secret $s --request-timeout=10s -o go-template='{{range $k, $v := .data}}{{$k}} {{end}}{{"\n"}}' 2>&1; done
echo "== Q9 glerp releases in Rancher, and glerp-monitoring's value names (no values)"
kubectl get apps.catalog.cattle.io -A --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,VERSION:.spec.chart.metadata.version | grep -E '^NS|glerp'
kubectl get apps.catalog.cattle.io -A --request-timeout=10s -o go-template="$T"
echo "== Q10 Namespace labels, and would a pod like Vector's be admitted (dry run, nothing is created)"
kubectl get ns glerp-monitoring cattle-monitoring-system --request-timeout=10s --show-labels
kubectl create --dry-run=server --request-timeout=10s -o name -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: psa-check, namespace: glerp-monitoring}
spec:
  containers: [{name: c, image: busybox, volumeMounts: [{name: h, mountPath: /h, readOnly: true}]}]
  volumes: [{name: h, hostPath: {path: /var/log}}]
EOF
echo "== Q11 DNS: from this node, and from public DNS"
MA=$(kubectl get apps.catalog.cattle.io -A --request-timeout=10s -o go-template='{{range .items}}{{if eq .metadata.name "glerp-monitoring"}}{{with .spec.values}}{{with .maintenanceAdmin}}{{with .hostname}}{{.}}{{end}}{{end}}{{end}}{{end}}{{end}}')
for h in $MA alerts.greenllama.tech logs.greenllama.tech ingest.greenllama.tech made-up-name-q11.greenllama.tech; do
  n=$(getent ahostsv4 $h | awk 'NR==1{print $1}')
  p=$(curl -s -m 10 -H 'accept: application/dns-json' "https://cloudflare-dns.com/dns-query?name=$h&type=A" | grep -o '"data":"[^"]*"' | cut -d'"' -f4 | tr '\n' ' ')
  printf '%-36s node: %-16s public: %s\n' $h "${n:--}" "${p:--}"
done
echo "== Q12 APIs the charts use: versions served; ESO and operator images"
for c in externalsecrets.external-secrets.io secretstores.external-secrets.io pushsecrets.external-secrets.io passwords.generators.external-secrets.io grafanas.generators.external-secrets.io alertmanagerconfigs.monitoring.coreos.com scrapeconfigs.monitoring.coreos.com middlewares.traefik.io; do
  printf '%-46s ' $c; kubectl get crd $c --request-timeout=10s -o jsonpath='{range .spec.versions[?(@.served==true)]}{.name} {end}{"\n"}' 2>&1 | tail -1
done
kubectl get deploy -A --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image | grep -E '^NS|external-secrets|monitoring-operator'
echo "== Q13 Encrypted StorageClasses: where the key comes from (names only)"
kubectl get sc --request-timeout=10s -o jsonpath='{range .items[*]}{.metadata.name} encrypted={.parameters.encrypted} key-secret={.parameters.csi\.storage\.k8s\.io/provisioner-secret-name} in {.parameters.csi\.storage\.k8s\.io/provisioner-secret-namespace}{"\n"}{end}' | grep crypto
} 2>&1 | tee /tmp/prod-checks-3.0.txt
```

**Vault (production):** for each store Q2 lists, `vault read -field=token_policies auth/<authMount>/role/<role>`, then `vault policy read <policy>` for each policy it names. Paste the policies; they hold no secrets. `vault-pushwriter`'s must allow `create` and `update` on `secret/data/glerp-monitoring/*`, and `read` on `secret/metadata/glerp-monitoring/*` (`IfNotExists` looks before it writes). `vault-backend`'s must allow `read` on `secret/data/glerp-monitoring/*`. Extending a policy that falls short is a Vault change under this task.

**Dev:**

```bash
{
T='{{range .items}}{{if eq .metadata.name "glerp-monitoring"}}{{.metadata.namespace}}: chart {{.spec.chart.metadata.version}}
  value names: {{with .spec.values}}{{range $k, $v := .}}{{$k}}{{if eq (printf "%T" $v) "map[string]interface {}"}}[{{range $k2, $v2 := $v}}{{$k2}} {{end}}]{{end}} {{end}}{{end}}
  cluster: {{with .spec.values}}{{with .cluster}}{{range $k, $v := .}}{{$k}}={{$v}} {{end}}{{end}}{{end}}
  maintenanceAdmin: {{with .spec.values}}{{with .maintenanceAdmin}}hostname={{.hostname}} externalDnsTarget={{.externalDnsTarget}}{{end}}{{end}}
  receiver Secrets: {{with .spec.values}}{{with .alertmanager}}{{with .email}}{{with .passwordSecret}}email={{.name}}/{{.key}} {{end}}{{end}}{{with .telegram}}telegram.enabled={{.enabled}} {{with .botTokenSecret}}telegram={{.name}}/{{.key}}{{end}}{{end}}{{end}}{{end}}
{{end}}{{end}}'
echo "== D1 ESO stores: ready, and which namespaces may use them"
kubectl get clustersecretstore --request-timeout=10s -o custom-columns=NAME:.metadata.name,READY:.status.conditions[0].reason,CONDITIONS:.spec.conditions
echo "== D2 Vault mount, auth mount and role behind each store"
kubectl get clustersecretstore --request-timeout=10s -o jsonpath='{range .items[*]}{.metadata.name}: path={.spec.provider.vault.path} version={.spec.provider.vault.version} authMount={.spec.provider.vault.auth.kubernetes.mountPath} role={.spec.provider.vault.auth.kubernetes.role}{"\n"}{end}'
echo "== D4 Prometheus: extra Alertmanagers and mounted Secrets today"
kubectl -n cattle-monitoring-system get prometheus --request-timeout=10s -o jsonpath='{range .items[*]}{.metadata.name} scrapeConfigSelector={.spec.scrapeConfigSelector} scrapeConfigNs={.spec.scrapeConfigNamespaceSelector} additionalAM={.spec.additionalAlertManagerConfigs} secrets={.spec.secrets}{"\n"}{end}'
echo "== D5 Traefik: image and host networking"
kubectl get pods -A --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,IMAGE:.spec.containers[0].image,HOSTNET:.spec.hostNetwork | grep -i -E '^NS|traefik'
kubectl get svc -A --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.type,POLICY:.spec.externalTrafficPolicy | grep -i -E '^NS|traefik'
echo "== D7 Grafana admin Secret: key names only"
kubectl -n cattle-monitoring-system get secret rancher-monitoring-grafana --request-timeout=10s -o go-template='{{range $k, $v := .data}}{{$k}} {{end}}{{"\n"}}'
echo "== D9 glerp releases in Rancher, and glerp-monitoring's value names (no values)"
kubectl get apps.catalog.cattle.io -A --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,VERSION:.spec.chart.metadata.version | grep -E '^NS|glerp'
kubectl get apps.catalog.cattle.io -A --request-timeout=10s -o go-template="$T"
echo "== D10 Namespace labels, and would a pod like Vector's be admitted (dry run, nothing is created)"
kubectl get ns glerp-monitoring --request-timeout=10s --show-labels
kubectl create --dry-run=server --request-timeout=10s -o name -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: psa-check, namespace: glerp-monitoring}
spec:
  containers: [{name: c, image: busybox, volumeMounts: [{name: h, mountPath: /h, readOnly: true}]}]
  volumes: [{name: h, hostPath: {path: /var/log}}]
EOF
echo "== D11 Production's names as dev's nodes see them, and whether production's ingress answers"
for h in ingest.greenllama.tech made-up-name-q11.greenllama.tech greenllama.tech; do n=$(getent ahostsv4 $h | awk 'NR==1{print $1}'); printf '%-36s node: %s\n' $h "${n:--}"; done
curl -s -o /dev/null -m 10 -w 'https://greenllama.tech from this node: HTTP %{http_code} via %{remote_ip}\n' https://greenllama.tech/
echo "== D12 APIs the charts use: versions served; ESO and operator images"
for c in externalsecrets.external-secrets.io secretstores.external-secrets.io pushsecrets.external-secrets.io passwords.generators.external-secrets.io grafanas.generators.external-secrets.io alertmanagerconfigs.monitoring.coreos.com scrapeconfigs.monitoring.coreos.com middlewares.traefik.io; do
  printf '%-46s ' $c; kubectl get crd $c --request-timeout=10s -o jsonpath='{range .spec.versions[?(@.served==true)]}{.name} {end}{"\n"}' 2>&1 | tail -1
done
kubectl get deploy -A --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image | grep -E '^NS|external-secrets|monitoring-operator'
} 2>&1 | tee /tmp/dev-checks-3.0.txt
```

**Vault (dev):** the same for D2's read store: its policy must allow `read` on `secret/data/glerp-monitoring/*`, where dev's agent reads its intake password.

**Management cluster** (its kubeconfig, before step 8):

```bash
{
echo "== M1 Monitoring installed, and its rule selectors"
kubectl -n cattle-monitoring-system get prometheus -o jsonpath='{range .items[*]}{.metadata.name} ruleSelector={.spec.ruleSelector} ruleNs={.spec.ruleNamespaceSelector}{"\n"}{end}'
echo "== M2 Objects applied by hand for the 2.x email digest, and every AlertmanagerConfig"
kubectl get prometheusrule,podmonitor,servicemonitor -A -l app.kubernetes.io/managed-by=manual --request-timeout=10s
kubectl get clusterrole,clusterrolebinding -l app.kubernetes.io/managed-by=manual --request-timeout=10s
kubectl get alertmanagerconfig -A --show-labels --request-timeout=10s
echo "== M3 Longhorn, Velero, rancher-backup present?"
kubectl get ns longhorn-system velero cattle-resources-system --request-timeout=10s
echo "== M4 The green-llama chart repository in Rancher"
kubectl get clusterrepos.catalog.cattle.io --request-timeout=10s -o custom-columns=NAME:.metadata.name,URL:.spec.url
echo "== M5 node-exporter disk metrics: the two numbers must be equal"
P=/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-prometheus:9090/proxy/api/v1/query
kubectl get --raw "$P?query=sum(node_scrape_collector_success%7Bcollector%3D%22filesystem%22%7D)" --request-timeout=30s; echo
kubectl get --raw "$P?query=count(node_scrape_collector_success%7Bcollector%3D%22filesystem%22%7D)" --request-timeout=30s; echo
} 2>&1 | tee /tmp/mgmt-checks-3.0.txt
```

**Harvester:** the batch in [harvester.md](harvester.md) section 0, run again just before step 9.

What the answers decide:
- **Q1/D1, Q2/D2 and the Vault policies:** the store names (`eso.readStore`, `eso.pushStore`, `ingestClient.eso.store`), that `glerp-monitoring` and `cattle-monitoring-system` may use them, and that their Vault roles may do what the charts need.
- **Q3:** `matcher` must be `{"type":"None"}`, as set for 2.x. Without it Alertmanager would only route alerts whose `namespace` is `cattle-monitoring-system`.
- **Q4/D4:** the ScrapeConfig selector must match `release: rancher-monitoring` (dev's does, checked 2026-12-24), or iDRAC isn't scraped. Dev's extra Alertmanagers and mounted Secrets should be empty before step 7 adds them.
- **Q5/D5:** if Traefik runs with host networking (`HOSTNET true`), Maintenance Admin's NetworkPolicy needs the node addresses instead of the namespace (`maintenanceAdmin.networkPolicy.from` with an `ipBlock`). The intake's address filter (step 5) needs Traefik 2.11 or later, and Traefik must see the caller's own address: yes with host networking or `POLICY Local`; with `POLICY Cluster` it sees a node's address, and the filter can't be used.
- **Q6/Q11:** how public names get DNS, and whether a wildcard record exists (the made-up name resolves). With a wildcard, `alerts.` and `logs.` work at once, and `ingest.` resolves from outside too: then the address filter is what keeps the intake office-only. Without one, each name needs a record, made the way Maintenance Admin's was.
- **Q7/D7:** `admin-user` and `admin-password` (`maintenanceAdmin.grafanaAdmin`).
- **Q8:** the key names for `alertmanager.importExisting`. If Q9's "receiver Secrets" names other Secrets, those are the ones to import.
- **Q9/D9:** the release namespace and chart version, which value blocks move (upgrade-3.0.0.md has the map; a release still on 2.6.x also gets 2.7.0's changes, in upgrade-2.7.0.md), and `cluster.name`: 3.0 requires it, and its value becomes the cluster's `cluster` label in every chart.
- **Q10/D10:** Vector reads node logs through host paths. If the dry run is refused, the namespace needs `pod-security.kubernetes.io/enforce=privileged` before Vector is turned on.
- **Q12/D12:** ESO must serve `external-secrets.io/v1` (ExternalSecret, SecretStore) and `v1alpha1` PushSecret, Password and Grafana generators; the operator must have ScrapeConfig. A missing kind fails that part of the install.
- **Q13:** the encrypted class's key must come from one fixed Secret. If its name is per volume (`${pvc.name}`), each new log volume needs its own key Secret first.
- **D11:** dev's nodes must resolve `ingest.greenllama.tech` to production's ingress and reach it, or dev can't send alerts or logs.
- **M1–M4:** where the agent goes on the management cluster and what it replaces.
- **M5:** if the sum is lower than the count, node-exporter can't read disk metrics there (SELinux), and the disk alerts would stay silent. The `spc_t` setting (README, "Node disk metrics") is then its own change, before step 8.

## 1. Rehearsal on dev

The hub is meant for production only, but it is installed on dev first, on dev's own Vault, so every piece meets the real operator, ESO, Vault and Traefik before production. Dev's alerts keep flowing through dev's hub meanwhile. Step 7 removes dev's hub and points dev at production.

The hub writes generated values with a write store. If D1 shows none on dev (only `vault-backend` is known), make one first, as on production: a ClusterSecretStore on dev's Vault whose role may create and update `secret/data/glerp-monitoring/*` and read `secret/metadata/glerp-monitoring/*`. That is a dev Vault change within this task. Without it, the hub's PushSecrets fail and nothing is generated.

1. **Install glerp-alerting-hub** (`1.0.0-rc.1`; namespace `glerp-monitoring`). Copy the email and Telegram settings from dev's glerp-monitoring values today:
   ```yaml
   cluster: {name: devl-pec-cluster}
   routes:
     tlsSecretName: <dev wildcard Secret>        # D11
   eso: {readStore: <store>, pushStore: <store>} # D1
   alertmanager:
     email: {smarthost: <as today>, from: <as today>, to: <as today>, authUsername: <as today>, requireTLS: true}
     telegram: {enabled: <as today>, chatId: <as today>}
     importExisting:
       smtp: {enabled: true, secret: alertmanager-smtp-secret, key: smtp_auth_password}         # D8
       telegram: {enabled: <as today>, secret: telegram-alertmanager-secret, key: bot_token}
   emailDigest: {schedule: <as today>, heartbeatDay: monday}
   healthchecks: {enabled: false}
   karma: {enabled: true, host: alerts.dev.greenllama.tech, publicUrl: "https://alerts.dev.greenllama.tech:10443"}
   ingest: {enabled: true, host: ingest.dev.greenllama.tech, senders: [rehearsal]}
   glerpIssue: {baseUrl: https://greenllama.tech}
   ```
   Until 1.3, dev has two alert configurations (2.7.0's and the hub's), so an alert can arrive twice. Go on to 1.2 and 1.3 right away.
2. **Install glerp-monitoring-agent** (`1.0.0-rc.1`; namespace `glerp-monitoring`):
   ```yaml
   cluster: {name: devl-pec-cluster}
   directpv: {enabled: true}
   emailDigest: {schedule: <as today>, velero: true}
   healthchecks: {enabled: false}
   glerpIssue: {baseUrl: https://greenllama.tech}
   ```
3. **Upgrade glerp-monitoring to `3.0.0-rc.1`.** Remove the moved blocks (Q9/D9 and upgrade-3.0.0.md), and `maintenanceAdmin.grafanaToken` and `maintenanceAdmin.auth.password`. If D5 showed host networking, set `maintenanceAdmin.networkPolicy.from` as described above.
4. **Check:**
   - `kubectl get externalsecret,pushsecret -n glerp-monitoring` and `-n cattle-monitoring-system`: all `SecretSynced` / `Synced`. In dev's Vault, `vault kv list secret/glerp-monitoring` lists `smtp`, `ingest-rehearsal` (and `telegram`).
   - `kubectl -n cattle-monitoring-system get alertmanagerconfig`: only `glerp-alerting-hub`. Alertmanager's status page shows its routes. The operator's log has no "invalid" line for it.
   - Prometheus, Status, Rules: no errors. Every GLerp alert in Alerts has a `cluster` label.
   - Karma asks for Google sign-in, lists dev's alerts, and a silence made in Karma shows your email as its author.
   - Maintenance Admin: the page opens after Google sign-in with no second password. Create a window for one site, starting now and lasting 10 minutes. Its silence shows in Karma with your email and the matchers `site` and `cluster="devl-pec-cluster"`. Delete the window: the silence is expired (2.x left it running). From a pod in another namespace the form doesn't answer (the NetworkPolicy).
   - Intake, from the office network:
     ```bash
     I=https://ingest.dev.greenllama.tech:10443/alertmanager/api/v2
     U=rehearsal; P=$(vault kv get -field=password secret/glerp-monitoring/ingest-$U)        # dev's Vault
     curl -s -o /dev/null -w '%{http_code}\n' -X POST $I/alerts -d '[]'                     # 401: no password
     printf 'user = "%s:%s"\n' $U "$P" | curl -s -o /dev/null -w '%{http_code}\n' -K - -H 'Content-Type: application/json' -X POST $I/alerts \
       -d '[{"labels":{"alertname":"IntakeRehearsal","alert_type":"test","severity":"info","cluster":"rehearsal"}}]'   # 200
     printf 'user = "%s:%s"\n' $U "$P" | curl -s -o /dev/null -w '%{http_code}\n' -K - $I/alerts   # 404 or 405: nothing can be read back
     unset P
     ```
     The password goes to curl through its standard input (`-K -`), so it never appears on a command line. IntakeRehearsal shows in Karma for 5 minutes, with cluster `rehearsal`.
   - The next morning's daily email arrives, each item marked with its cluster.

**Back-out:** roll glerp-monitoring back to 2.7.0 in Rancher (it restores 2.7.0's alert configuration and rules); uninstall the agent and the hub. Values the hub wrote to Vault stay; they are harmless.

## 2. Production: alerting moves to the three charts

Same as step 1, for real. Nothing new is turned on yet: the same alerts, routes and receivers, now from the hub and the agent.

1. **Install glerp-alerting-hub** (`1.0.0`). As in 1.1, with production's settings: `cluster.name` as in glerp-monitoring today, `routes.tlsSecretName: letsencrypt-greenllama-tech-tls`, the stores from Q1, email and Telegram from today's values, `importExisting` with the key names from Q8, and `karma.enabled: false`, `ingest.enabled: false`, `healthchecks: {enabled: true, clusters: []}`.
2. **Install glerp-monitoring-agent** (`1.0.0`): as in 1.2, with production's `cluster.name` and `healthchecks.enabled: true`. (Its ping goes nowhere until step 3 lists production.)
3. **Upgrade glerp-monitoring to `3.0.0`**, as in 1.3.
4. **Check:** the checks of 1.4, without the intake. In Alertmanager's status page, the `email-alerts` and `messaging-critical` receivers come from `glerp-alerting-hub` only.
5. **After a day of normal email:** in the hub's values set both `alertmanager.importExisting.*.enabled: false`. Then delete `alertmanager-smtp-secret` and `telegram-alertmanager-secret` from `cattle-monitoring-system`, and the old Maintenance Admin token in Grafana (Administration, Service accounts).

**Back-out:** as in step 1 (roll glerp-monitoring back to 2.7.0, uninstall the agent and the hub). Keep the old Secrets until step 2.5 is done.

## 3. healthchecks.io dead-man switch

1. **Account (owner):** sign up at healthchecks.io with a shared staff address, not a personal one. Create a project "Green Llama infrastructure" and turn on two-factor sign-in.
2. **Integrations:** email (the staff address), and Telegram: follow the integration's steps to add its bot to the existing Telegram group.
3. **Checks:** one per cluster, **named exactly as the cluster's `cluster.name`**: production's, `devl-pec-cluster`, the management cluster's, and `harvester`. Each: period 5 minutes, grace 10 minutes, both integrations.
4. **Vault (production):** production's ping URL now, the others when their cluster joins (steps 7 to 9):
   ```bash
   vault kv put secret/glerp-monitoring/healthchecks <prod cluster.name>=-       # paste the URL, Enter, Ctrl-D
   # later, one cluster at a time (patch keeps the others):
   vault kv patch secret/glerp-monitoring/healthchecks devl-pec-cluster=-
   ```
5. **Hub values:** `healthchecks.clusters: [<prod cluster.name>]`. List a cluster only once its alerts reach production; until then its check would go red.
6. **Check:** the check turns green within 10 minutes, and `kubectl -n cattle-monitoring-system get alertmanagerconfig` lists `glerp-alerting-hub-healthchecks-<cluster>`. In an agreed window, silence `HealthchecksPing` (cluster = production) in Karma for 20 minutes: healthchecks.io sends the email and the Telegram message, and turns green again after the silence ends.

Each cluster's ping has its own small Alertmanager configuration. If one cluster's URL is missing from Vault, only that cluster's pings stop, and its check goes red, which shows the problem.

**Back-out:** `healthchecks.clusters: []`; pause the checks in healthchecks.io.

## 4. Karma

1. **DNS** for `alerts.greenllama.tech` the same way as the Maintenance Admin hostname **(Q6)**. If that is through external-dns, set `karma.externalDnsTarget` to the same target as `maintenanceAdmin.externalDnsTarget`; otherwise leave it empty and add the record the way the Maintenance Admin one was added.
2. **Hub values:**
   ```yaml
   karma:
     enabled: true
     host: alerts.greenllama.tech
     publicUrl: https://alerts.greenllama.tech
     externalDnsTarget: <only if Maintenance Admin uses one>
   glerpIssue: {baseUrl: https://greenllama.tech}
   ```
   Also set `glerpIssue.baseUrl` in glerp-monitoring and the agent, so every alert has the GLerp Issue link.
3. **Check:** the page asks for Google sign-in and lists the alerts; Telegram messages carry the Karma link. Silence a test alert, check your email is its author, then expire it. The glerp_issue link opens a filled-in new Issue.

**Back-out:** `karma.enabled: false`.

## 5. Intake route

DNS alone doesn't keep the route office-only: anyone who reaches production's public address can send a request with `Host: ingest.greenllama.tech`, and a wildcard public record would even resolve the name. The route is still safe then (one 32-character password per sender, and nothing can be read through it), but the address filter makes office-only real.

1. **DNS:** an internal record for `ingest.greenllama.tech` pointing at production's ingress, in the office DNS only. The route itself tells external-dns to leave it alone; check Cloudflare after a few minutes that no record appeared.
2. **Hub values:** the hub generates one password per sender (`dev`, `management`, `harvester`) into Vault and builds the route's user list from them.
   ```yaml
   ingest:
     enabled: true
     host: ingest.greenllama.tech
     allowedSourceRanges: [<office network>, <dev, management and Harvester node networks>]   # only if Q5 allows it
   ```
   Set `allowedSourceRanges` only if Q5 shows Traefik 2.11 or later and that it sees callers' own addresses. Otherwise leave it out, and note on huns8akihk that the route relies on DNS and the passwords.
3. **Check** from a workstation on the office network: the lines of step 1.4 with `I=https://ingest.greenllama.tech/alertmanager/api/v2` and `U=dev`, signed in to production's Vault. Expect 401, 200 (the test alert shows in Karma), and 404 or 405. From a node of each sending cluster (dev, management, Harvester), `getent hosts ingest.greenllama.tech` gives production's ingress address. A cluster whose nodes use another DNS server needs the record there too, or it can't send. With the address filter: from outside the office network (a phone off Wi-Fi, with `curl --resolve ingest.greenllama.tech:443:<production public address>`), the first line gets 403 instead of 401.

**Back-out:** `ingest.enabled: false` (or remove `allowedSourceRanges` if the filter blocks a sender); remove the DNS record.

## 6. iDRAC hardware alerts

The full procedure, with the reasons: [idrac-snmp.md](idrac-snmp.md).
1. **Hub values:**
   ```yaml
   snmpExporter:
     enabled: true
     targets:
       - {name: ds730-0, address: <idrac-address>}
       - {name: ds620-0, address: <idrac-address>}
       - {name: ds620-1, address: <idrac-address>}
       - {name: ds740-0, address: <idrac-address>}
   ```
   The hub generates the SNMPv3 user name and password into Vault.
2. **On each of the four iDRACs (owner):** a read-only user with SNMPv3 enabled, SHA authentication and AES privacy, using the generated name and password. Read them on a workstation with `vault kv get -field=username secret/glerp-monitoring/idrac-snmp-username` and `vault kv get -field=password secret/glerp-monitoring/idrac-snmp-password`, and type them into the iDRAC page. If an iDRAC's password policy refuses the password, put one it accepts at the same path (`vault kv put secret/glerp-monitoring/idrac-snmp-password password=-`, reading it from stdin): the chart never overwrites an existing value. Turn the SNMP agent on, SNMPv3 only, traps off. Don't limit the iDRAC's IP range to the cluster nodes: it applies to the web page and SSH too, and would lock admins out (idrac-snmp.md step 2.3).
3. **Check:** in Prometheus, `up{job="idrac-snmp"}` is 1 for all four and `globalSystemStatus` is 3. No IdracUnreachable alert. The end-to-end test is the iDRAC's test event, in an agreed window (idrac-snmp.md section 3).

**Back-out:** `snmpExporter.enabled: false`; on the iDRACs, turn the SNMP agent off and delete the user.

## 7. Dev joins production

1. **Copy dev's intake password** from production's Vault to dev's, without printing it:
   ```bash
   # signed in to production's Vault:
   P=$(vault kv get -field=password secret/glerp-monitoring/ingest-dev)
   # now signed in to dev's Vault (VAULT_ADDR and login as usual):
   printf %s "$P" | vault kv put secret/glerp-monitoring/ingest-dev password=-
   unset P
   ```
2. **Agent values (dev):**
   ```yaml
   forwarding: {enabled: true}
   ingestClient:
     username: dev
     eso: {enabled: true, store: <store>}       # D1
   healthchecks: {enabled: true}
   ```
   Check: `kubectl get externalsecret glerp-ingest-client -n cattle-monitoring-system` and `-n glerp-monitoring` show `SecretSynced`.
3. **Rancher Monitoring values (dev)** (Apps, Installed Apps, rancher-monitoring, Edit YAML). Prometheus restarts once:
   ```yaml
   prometheus:
     prometheusSpec:
       secrets: [glerp-ingest-client]
       additionalAlertManagerConfigsSecret: {name: glerp-alert-forwarding, key: alertmanagers.yaml}
   ```
4. **glerp-monitoring values (dev):** Maintenance Admin's silences go to production from now on:
   ```yaml
   maintenanceAdmin:
     alertmanagerUrl: https://ingest.greenllama.tech/alertmanager
     alertmanagerAuthSecret: glerp-ingest-client
   ```
5. **Check:** in Prometheus (dev), Status, Runtime: two Alertmanagers, the second `https://ingest.greenllama.tech/alertmanager/api/v2/alerts`. Dev's alerts show in production's Karma with `cluster="devl-pec-cluster"`. A Maintenance Admin window on dev makes its silence in production's Alertmanager (Karma shows it), and deleting the window expires it.
6. **Uninstall dev's hub** (the rehearsal). Until then, dev's alerts are sent by both hubs.
7. **healthchecks:** `vault kv patch` dev's ping URL (step 3.4), and add `devl-pec-cluster` to the production hub's `healthchecks.clusters`. Its check turns green within 10 minutes.

**Back-out:** remove the two Rancher Monitoring lines and set `forwarding.enabled: false`; reinstall dev's hub as in step 1.1.

## 8. Rancher management cluster

1. **Intake password as a Secret** (no Vault on this cluster). On a workstation with production's Vault and the management cluster's kubeconfig:
   ```bash
   P=$(vault kv get -field=password secret/glerp-monitoring/ingest-management)
   printf %s "$P" | kubectl --context <mgmt> -n cattle-monitoring-system create secret generic glerp-ingest-client \
     --from-literal=username=management --from-file=password=/dev/stdin
   unset P
   ```
2. **Install glerp-monitoring-agent** through Rancher Apps on the management cluster (`local`), namespace `cattle-monitoring-system`. If M4 doesn't list the green-llama repository, add it first (`https://green-llama.github.io/helm-charts/`):
   ```yaml
   cluster: {name: <mgmt cluster.name>}
   namespace: cattle-monitoring-system
   longhorn: {enabled: <true if M3 lists longhorn-system>}
   emailDigest: {schedule: <as production>, velero: <true if M3 lists velero>, rancherBackup: true}
   healthchecks: {enabled: true}
   forwarding: {enabled: true}
   ingestClient: {username: management}
   glerpIssue: {baseUrl: https://greenllama.tech}
   ```
3. **Rancher Monitoring values (management):** the same two lines as step 7.3.
4. **Remove the 2.x objects** that M2 listed, now that the agent's are in place: the email-digest rules, monitors and RBAC applied by hand, and the cluster's own AlertmanagerConfig. Save them first, without Secrets: `kubectl get <kind/name ...> -o yaml > mgmt-2x-alerting.yaml`, then `kubectl delete` the same list. Delete the SMTP Secret that AlertmanagerConfig used last.
5. **healthchecks:** patch its ping URL into Vault, and add it to `healthchecks.clusters`.
6. **Check:** its alerts show in Karma with its cluster name; the next daily email includes its backup checks (`RancherBackupMissed` only if a backup is late); its healthchecks.io check is green.

**Back-out:** uninstall the agent, remove the Rancher Monitoring lines, `kubectl apply -f mgmt-2x-alerting.yaml`, and make the SMTP Secret again from production's Vault (`smtp`), as in step 8.1.

## 9. Harvester

How it fits together: [harvester.md](harvester.md).
1. **Run harvester.md section 0 again** and review it.
2. **Steps 1.1 to 1.5 of harvester.md:** the intake password as a Secret, render and apply the agent, add-on values, healthchecks, checks.
3. **Metrics:** harvester.md section 2 (add-on `remoteWrite`, and its check).

**Back-out:** delete the rendered objects (`kubectl delete -f`), and remove the add-on lines.

## 10. Central logs (February)

How it works: [logging.md](logging.md).
1. **Hub values (production):**
   ```yaml
   victoriaLogs:
     enabled: true
     storageClass: longhorn-crypto-mariadb-rwo   # encrypted (Q6 of 2.7.0's checks)
     alerts: {enabled: true}
   ```
2. **Each cluster's Vector namespace must allow privileged pods** (Q10/D10): `kubectl label ns glerp-monitoring pod-security.kubernetes.io/enforce=privileged --overwrite` if it enforces anything else. Record the old value on the task.
3. **Agent values, production** (in-cluster, no password):
   ```yaml
   vector:
     enabled: true
     sink:
       generalUrl: http://glerp-alerting-hub-vlogs.glerp-monitoring.svc:9428
       auditUrl: http://glerp-alerting-hub-vlogs-audit.glerp-monitoring.svc:9428
   ```
4. **Agent values, dev and the management cluster** (through the intake route). Dev's agent already makes `glerp-ingest-client` in its namespace. On the management cluster, `cattle-monitoring-system` already has it from step 8:
   ```yaml
   vector:
     enabled: true
     sink:
       generalUrl: https://ingest.greenllama.tech/vlogs
       auditUrl: https://ingest.greenllama.tech/vlogs-audit
       basicAuthSecret: glerp-ingest-client
   ```
5. **Check** ([logging.md](logging.md), "Checks after install"): both stores Running on encrypted volumes, retention 90d and 365d; Vector on every node with no errors; vmalert loaded 3 rules; in vmui, `* | stats by (cluster, log_source) count()` over 15 minutes lists each cluster; a failed SSH login to a node shows up within a minute.

**Back-out:** `vector.enabled: false` on each cluster, `victoriaLogs.enabled: false`. The log volumes stay until deleted by hand. Restore the namespace labels.

## After each step

Comment on huns8akihk with what was done, the check results, and anything that differed from this runbook. Update this runbook if a step changed.
