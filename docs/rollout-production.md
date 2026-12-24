# Runbook: turning on alert and log management (glerp-monitoring 2.7.0)

The steps of Change Management task **huns8akihk**, ready to run. Each step needs the task's approval comment first, and gets a comment on the task when done. Do them in this order: 1 to 3 are due by 2027-01-29, 4 to 7 follow in February.

**Before any step:** production runs the final 2.7.0 (task 458isg7rb3), and the read-only checks in section 0 have been run and reviewed. Their output fills in the parts marked **(P*n*)** below.

Conventions used here:
- Secrets live in Vault and reach the cluster through an ExternalSecret. Vault paths are written without the mount prefix, as ESO expects (`glerp-monitoring/karma` is `secret/glerp-monitoring/karma` in the Vault CLI).
- `<...>` is a value to fill in. Never put a password, token or ping URL in values, cards or evidence files.
- Production chart values are changed in Rancher (Apps, Installed Apps, glerp-monitoring, Upgrade, Edit YAML): add the block shown and change nothing else.

## 0. Read-only checks on production

Run with the production kubeconfig. Nothing is changed. Paste the output back for review.

```bash
{
echo "== P1 ESO stores (name and status)"
kubectl get clustersecretstore --request-timeout=10s
kubectl get externalsecret -A --request-timeout=10s -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,STORE:.spec.secretStoreRef.name,KEY:.spec.data[0].remoteRef.key,READY:.status.conditions[0].reason | head -15
echo "== P2 Google sign-in middleware: headers it passes on"
kubectl -n traefik-system get middleware google-mfa -o jsonpath='{.spec.forwardAuth.authResponseHeaders}{"\n"}'
echo "== P3 Traefik: cross-namespace references and default certificate"
kubectl get deploy -A -l app.kubernetes.io/name=traefik -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}: {.spec.template.spec.containers[0].args}{"\n"}{end}' | tr ',' '\n' | grep -i -E 'crossnamespace|/.*:'
kubectl get tlsstore -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} default={.spec.defaultCertificate.secretName}{"\n"}{end}'
echo "== P4 How hostnames get DNS today"
kubectl get ingressroute -A -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,DNS-TARGET:.metadata.annotations.external-dns\.alpha\.kubernetes\.io/target --request-timeout=10s
kubectl get deploy -A --no-headers --request-timeout=10s | grep -i -E 'external-dns|cloudflared' | awk '{print $1, $2}'
echo "== P5 glerp-monitoring namespace (Pod Security labels)"
kubectl get ns glerp-monitoring --show-labels
echo "== P6 Encrypted storage classes"
kubectl get sc --no-headers | grep -i crypto | awk '{print $1, $2}'
echo "== P7 Longhorn disks (2.7.0 per-disk alert)"
P=/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-prometheus:9090/proxy/api/v1/query
kubectl get --raw "$P?query=count%20by%20(node)(longhorn_disk_capacity_bytes)"; echo
kubectl get --raw "$P?query=topk(5%2Clonghorn_disk_usage_bytes%2Flonghorn_disk_capacity_bytes)"; echo
} 2>&1 | tee /tmp/prod-checks.txt
```

What each answer decides:
- **P1:** the store name for every ExternalSecret below (`<store>`; dev uses `vault-backend`).
- **P2:** if it lists a header with the user's email (for example `X-Auth-Request-Email`), Karma signs silences with it (`karma.authHeader`).
- **P3:** Karma's and the intake's routes live in the glerp-monitoring namespace and use the sign-in middleware in traefik-system, which needs cross-namespace references allowed. The Maintenance Admin route already relies on that. If a default certificate covers `*.greenllama.tech`, leave `tlsSecretName` empty. Otherwise a copy of the wildcard certificate Secret is needed in glerp-monitoring.
- **P4:** how to create the DNS names `alerts.greenllama.tech` (Karma) and `ingest.greenllama.tech` (intake).
- **P5:** Vector needs privileged pods. If the namespace enforces `baseline` or `restricted`, step 4 changes that label first.
- **P6:** the class for the log stores (default `longhorn-crypto-mariadb-rwo`).
- **P7:** whether the new per-disk alert will fire on the first day.

## 1. Karma on production

How it works: [karma.md](karma.md). Karma reads every Alertmanager through Rancher, with a token that can only reach the Alertmanager service.

1. **Rancher (owner, Rancher admin):**
   1. Users & Authentication, Role Templates, Cluster, Create: name `alertmanager-proxy`. One rule: API group `""` (core), resource `services/proxy`, resource name `http:rancher-monitoring-alertmanager:9093`, verbs `get`, `create`, `delete`. If the form has no resource-name field, create the role on the management cluster with kubectl instead:
      ```yaml
      apiVersion: management.cattle.io/v3
      kind: RoleTemplate
      metadata: {name: alertmanager-proxy}
      displayName: Alertmanager proxy (Karma)
      context: cluster
      rules:
        - apiGroups: [""]
          resources: [services/proxy]
          resourceNames: ["http:rancher-monitoring-alertmanager:9093"]
          verbs: [get, create, delete]
      ```
   2. Users, Create: local user `karma-reader`, global role "User-Base" only.
   3. In each of dev, production, local (management) and Harvester: Cluster Members, Add, `karma-reader`, role `alertmanager-proxy` only.
   4. Sign in as `karma-reader`, Account & API Keys, Create: no scope, expiry 1 year. Put a reminder for the renewal on the board.
   5. Write down each cluster's ID (in its Rancher URL, for example `c-abc12`; the management cluster is `local`), and Rancher's internal address: the one staff use when the internet link is down. Not the public hostname, which goes through Cloudflare.
2. **Check the token** from a workstation on the office network (the first should print JSON, the second `403`):
   ```bash
   R=https://<rancher-internal>; C=<dev-cluster-id>
   curl -s -H "Authorization: Bearer $TOKEN" "$R/k8s/clusters/$C/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-alertmanager:9093/proxy/api/v2/status" | head -c 200; echo
   curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $TOKEN" "$R/k8s/clusters/$C/api/v1/namespaces/default/pods"
   ```
3. **Vault:** `vault kv put secret/glerp-monitoring/karma rancher_token=<token>`. If Rancher's internal certificate is not from a public CA, also store its CA (`ca_crt=@ca.pem`).
4. **ExternalSecret** (production, glerp-monitoring): the manifest in [karma.md](karma.md), with `secretStoreRef.name: <store>` **(P1)**, the Rancher address and the four cluster IDs filled in. `kubectl apply -f`, then `kubectl -n glerp-monitoring get externalsecret karma-config` shows `SecretSynced`.
5. **DNS** for `alerts.greenllama.tech`, the same way as the Maintenance Admin hostname **(P4)**.
6. **Values** (production):
   ```yaml
   karma:
     enabled: true
     publicUrl: https://alerts.greenllama.tech
     existingConfigSecret: karma-config
     authHeader: ""            # the email header from P2, if there is one
     ingress:
       enabled: true
       host: alerts.greenllama.tech
       middlewares: [{name: google-mfa, namespace: traefik-system}]
       tlsSecretName: ""       # see P3
   glerpIssue:
     baseUrl: https://greenllama.tech
   ```
   Also set `glerpIssue.baseUrl` on dev, and in the management and Harvester renders, so every alert has the GLerp Issue link.
7. **Check:** the Karma page asks for Google sign-in and then lists four Alertmanagers, all connected. Silence a test alert in Karma, and check it shows in that cluster's Alertmanager. Then delete the silence. The glerp_issue link on an alert opens a filled-in new Issue.

**Back-out:** `karma.enabled: false`; delete the ExternalSecret; delete the `karma-reader` user (that revokes the token).

## 2. healthchecks.io dead-man switch

1. **Account (owner):** sign up at healthchecks.io with a shared staff address, not a personal one. Create a project "Green Llama infrastructure". Turn on two-factor sign-in.
2. **Integrations:** Email (the staff address), and Telegram: follow the integration's steps to add its bot to the existing Telegram group.
3. **Checks:** four checks, named `dev`, `production`, `management`, `harvester`. Each has period 5 minutes, grace 10 minutes, and both integrations. Copy each check's ping URL.
4. **Vault:** `vault kv put secret/glerp-monitoring/healthchecks dev=<url> production=<url> management=<url> harvester=<url>`.
5. **Secret on each RKE2 cluster** (cattle-monitoring-system), from Vault. Use `property: dev` on dev and `property: production` on production:
   ```yaml
   apiVersion: external-secrets.io/v1
   kind: ExternalSecret
   metadata: {name: healthchecks-ping, namespace: cattle-monitoring-system}
   spec:
     refreshInterval: 1h
     secretStoreRef: {kind: ClusterSecretStore, name: <store>}
     target: {name: healthchecks-ping}
     data:
       - secretKey: url
         remoteRef: {key: glerp-monitoring/healthchecks, property: production}
   ```
   On the management cluster use the same manifest if it has a ClusterSecretStore. If it doesn't, create the Secret by hand: `kubectl -n cattle-monitoring-system create secret generic healthchecks-ping --from-literal=url=<url>`. On Harvester, always create it by hand ([harvester.md](harvester.md) section 1).
6. **Values:** `healthchecks: {enabled: true}` on dev and production. The management cluster gets it in its re-rendered manifests (task 4596i42rhj, add `--set healthchecks.enabled=true`), and Harvester in its render (task 45cfh7k1cl).
7. **Check:** each check turns green within 10 minutes. On dev, in an agreed window: silence `HealthchecksPing` in dev's Alertmanager for 20 minutes. healthchecks.io should send the email and the Telegram message, and turn green again after the silence ends.

**Back-out:** `healthchecks.enabled: false`; pause the checks in healthchecks.io.

## 3. iDRAC hardware alerts

The full procedure, with the reasons, is in [idrac-snmp.md](idrac-snmp.md). In short:
1. **On each of the four iDRACs (owner):** a read-only user `snmp-monitor` with SNMPv3 enabled, SHA authentication and AES privacy. Turn the SNMP agent on, SNMPv3 only, traps off. Record the IP range decision on the task.
2. **Test from a production node:** the `snmpget` in idrac-snmp.md section 1.4, for each iDRAC. It should print `3`.
3. **Vault:** `vault kv put secret/glerp-monitoring/idrac-snmp username=snmp-monitor password=<password>`.
4. **ExternalSecret** (production, glerp-monitoring). iDRAC uses one password for authentication and privacy, so both keys get it:
   ```yaml
   apiVersion: external-secrets.io/v1
   kind: ExternalSecret
   metadata: {name: idrac-snmp-credentials, namespace: glerp-monitoring}
   spec:
     refreshInterval: 1h
     secretStoreRef: {kind: ClusterSecretStore, name: <store>}
     target: {name: idrac-snmp-credentials}
     data:
       - {secretKey: SNMP_USERNAME, remoteRef: {key: glerp-monitoring/idrac-snmp, property: username}}
       - {secretKey: SNMP_AUTH_PASSWORD, remoteRef: {key: glerp-monitoring/idrac-snmp, property: password}}
       - {secretKey: SNMP_PRIV_PASSWORD, remoteRef: {key: glerp-monitoring/idrac-snmp, property: password}}
   ```
5. **Values** (production):
   ```yaml
   snmpExporter:
     enabled: true
     targets:
       - {name: ds730-0, address: <idrac-address>}
       - {name: ds620-0, address: <idrac-address>}
       - {name: ds620-1, address: <idrac-address>}
       - {name: ds740-0, address: <idrac-address>}
   ```
6. **Check:** in Prometheus, `up{job="idrac-snmp"}` is 1 for all four, and `globalSystemStatus` is 3. No IdracUnreachable alert. For the end-to-end test, use the iDRAC's test event in an agreed window (idrac-snmp.md section 4).

**Back-out:** `snmpExporter.enabled: false`; on the iDRACs, turn the SNMP agent off and delete the user.

## 4. Central logs on production

How it works: [logging.md](logging.md).
1. If P5 shows an enforced Pod Security level other than `privileged`: `kubectl label ns glerp-monitoring pod-security.kubernetes.io/enforce=privileged --overwrite`. Record the old value on the task, for the back-out.
2. **Values** (production):
   ```yaml
   victoriaLogs:
     enabled: true
     storageClass: longhorn-crypto-mariadb-rwo   # from P6
     alerts:
       enabled: true
   vector:
     enabled: true
   ```
3. **Check** ([logging.md](logging.md), "Checks after install"):
   - Both stores are Running, on encrypted PVCs.
   - `retentionPeriod` is 90d and 365d.
   - Vector runs on every node and logs no errors.
   - vmalert has loaded 3 rules.
   - In vmui, `* | stats by (log_source) count()` over 15 minutes lists `k8s` and `auth`, and `k8s-audit` once the audit policy (PROJ-0032 psev6ftvi0) is in place.
   - A failed SSH login to a node shows up within a minute.

**Back-out:** `vector.enabled: false`, `victoriaLogs.enabled: false`. The log volumes stay until you delete them by hand. Restore the namespace label.

## 5. Intake route on production

1. **DNS** for `ingest.greenllama.tech`. All senders (dev, management, Harvester) are on the office network. If the office DNS can point the name at production's ingress, keep it off the public DNS and the Cloudflare tunnel. Record the choice on the task.
2. **Passwords**, one per sender. On a workstation:
   ```bash
   for c in dev management harvester; do p=$(openssl rand -base64 30); echo "$c $p"; htpasswd -nbB "$c" "$p"; done
   ```
   Then in Vault: `vault kv put secret/glerp-monitoring/ingest users=@htpasswd.txt dev=<p> management=<p> harvester=<p>`. Here `htpasswd.txt` holds the three `htpasswd` lines. Delete the local files afterwards.
3. **ExternalSecret** for the route's user list (production, glerp-monitoring):
   ```yaml
   apiVersion: external-secrets.io/v1
   kind: ExternalSecret
   metadata: {name: ingest-htpasswd, namespace: glerp-monitoring}
   spec:
     refreshInterval: 1h
     secretStoreRef: {kind: ClusterSecretStore, name: <store>}
     target: {name: ingest-htpasswd}
     data:
       - {secretKey: users, remoteRef: {key: glerp-monitoring/ingest, property: users}}
   ```
4. **Values** (production):
   ```yaml
   ingest:
     enabled: true
     host: ingest.greenllama.tech
     tlsSecretName: ""        # see P3
   ```
5. **Check** from dev or a workstation on the office network: `curl -s -o /dev/null -w '%{http_code}\n' -X POST https://ingest.greenllama.tech/vlogs/insert/jsonline` prints `401`. With the dev user, the same with `-u dev:<p> -d '{"_msg":"ingest test"}'` prints a 2xx code, and the line shows up in vmui. `https://ingest.greenllama.tech/vlogs/select/logsql/query` returns `404`: only insert paths have a route.

**Back-out:** `ingest.enabled: false`; delete the ExternalSecret.

## 6. Vector on dev and the management cluster

1. **Client Secret on each sender** (glerp-monitoring namespace), from Vault. On the management cluster, change both `dev` values to `management`; without a ClusterSecretStore there, create the Secret by hand with keys `username` and `password`:
   ```yaml
   apiVersion: external-secrets.io/v1
   kind: ExternalSecret
   metadata: {name: ingest-client, namespace: glerp-monitoring}
   spec:
     refreshInterval: 1h
     secretStoreRef: {kind: ClusterSecretStore, name: <store>}
     target:
       name: ingest-client
       template:
         data: {username: dev, password: "{{ .password }}"}
     data:
       - {secretKey: password, remoteRef: {key: glerp-monitoring/ingest, property: dev}}
   ```
2. **Dev values:**
   ```yaml
   vector:
     enabled: true
     sink:
       generalUrl: https://ingest.greenllama.tech/vlogs
       auditUrl: https://ingest.greenllama.tech/vlogs-audit
       basicAuthSecret: ingest-client
   ```
3. **Management cluster** (no Helm install): render, review, apply. The namespace must exist and allow privileged pods:
   ```bash
   helm template glerp-monitoring charts/glerp-monitoring -s templates/vector.yaml \
     --set cluster.name=<mgmt-cluster-name> --set vector.enabled=true \
     --set vector.sink.generalUrl=https://ingest.greenllama.tech/vlogs \
     --set vector.sink.auditUrl=https://ingest.greenllama.tech/vlogs-audit \
     --set vector.sink.basicAuthSecret=ingest-client > mgmt-vector.yaml
   sed -i 's/app.kubernetes.io\/managed-by: Helm/app.kubernetes.io\/managed-by: manual/' mgmt-vector.yaml
   kubectl diff -f mgmt-vector.yaml; kubectl apply -f mgmt-vector.yaml
   ```
4. **Check:** in production's vmui, `* | stats by (cluster, log_source) count()` over 15 minutes lists dev and the management cluster. Each sender's Vector pods log no errors.

**Back-out:** dev `vector.enabled: false`; management `kubectl delete -f mgmt-vector.yaml`.

## 7. Harvester metrics to production

Follow [harvester.md](harvester.md) section 2, with the `harvester` password from step 5. The Secret `glerp-ingest-client` on Harvester is created by hand (keys `username` = `harvester`, `password`).

**Check:** in production's VictoriaMetrics, `count by (__name__) ({cluster_name="harvester"})` lists the metrics within a few minutes. The Disks dashboard's Cluster selector shows Harvester's disks.

**Back-out:** remove the `remoteWrite` entry from the add-on values.

## After each step

Comment on huns8akihk with what was done, the check results, and anything that differed from this runbook. Update this runbook if a step changed.
