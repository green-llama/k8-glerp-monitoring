# Karma: one screen for every Alertmanager

Karma shows the alerts from all our Alertmanagers in one place: dev, prod, the Rancher management cluster and Harvester. It groups and de-duplicates them. It also lets staff **acknowledge** or **defer** an alert, both of which are Alertmanager silences:

| Action | In Karma | Effect |
|---|---|---|
| Acknowledge | silence the alert with a comment ("looking at it, <name>") for a few hours | no more emails or Telegram messages for it; the silence shows who and why |
| Defer | silence with a longer expiry and a reason | returns by itself when the silence ends |
| Make a GLerp Issue | the **glerp_issue** link on the alert | opens a new Issue on greenllama.tech with the subject filled in; save it by hand |

Karma doesn't route or send anything. Alertmanager is still the only thing that sends email and Telegram. Install Karma on **one** cluster (production).

## Values

```yaml
karma:
  enabled: true
  publicUrl: https://alerts.greenllama.tech     # also used for the link in Telegram messages
  existingConfigSecret: karma-config           # see below; needed for the other clusters
  authHeader: ""                               # header with the signed-in user's email (see below)
  ingress:
    enabled: true
    host: alerts.greenllama.tech
    middlewares: [{name: google-mfa, namespace: traefik-system}]
glerpIssue:
  baseUrl: https://greenllama.tech             # turns on the glerp_issue link on all alert rules
```

With only the local Alertmanager, leave `existingConfigSecret` empty and the chart writes Karma's config from `karma.alertmanagers`.

## Reading the other clusters' Alertmanagers (Rancher proxy)

Karma reaches the other Alertmanagers through Rancher's cluster proxy. Nothing new is exposed on those clusters.

```
https://<rancher-internal>/k8s/clusters/<cluster-id>/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-alertmanager:9093/proxy/
```

**Which Rancher address.** Don't use the public hostname (rancher.greenllama.tech). It goes through the Cloudflare tunnel, and every request through it, API tokens included, must pass Cloudflare Access. Use Rancher's **internal address** on the office network instead: the same name or address staff use for emergency access, which reaches the Rancher ingress directly. Two reasons:
- Karma keeps working when the internet link is down. That is when the outage alerts matter most.
- No Cloudflare service token to create, store and rotate.

If the internal address's certificate isn't signed by a public CA, add the CA as a `ca.crt` key in the same Secret and set `tls: {ca: /etc/karma/ca.crt}` on those server entries (the whole Secret is mounted at `/etc/karma`). Don't turn verification off. Only if Karma can't reach the internal address, use a Cloudflare Access service token instead: add `CF-Access-Client-Id` and `CF-Access-Client-Secret` to the server's `headers`, from the same ExternalSecret.

One Rancher token works for all clusters (owner, one Change Management task):

1. In Rancher, create a local user `karma-reader`. It has no global permissions besides "User-Base".
2. Create a **cluster role template** `alertmanager-proxy` with one rule. Silences are POSTs, which is why `create` and `delete` are needed:
   - API group `""`, resource `services/proxy`
   - resource name `http:rancher-monitoring-alertmanager:9093`
   - verbs `get`, `create`, `delete`
3. Add `karma-reader` to each cluster (dev, prod, local/management, Harvester) with that role only.
4. Sign in as `karma-reader`. Create an API key with no cluster scope and an expiry (e.g. 1 year), and store it in Vault, e.g. `secret/glerp-monitoring/karma` key `rancher_token`.
5. Check it from a workstation. The first command should return JSON; the second should be refused:
   ```bash
   curl -s -H "Authorization: Bearer $TOKEN" "https://<rancher-internal>/k8s/clusters/<id>/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-alertmanager:9093/proxy/api/v2/status"
   curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $TOKEN" "https://<rancher-internal>/k8s/clusters/<id>/api/v1/namespaces/default/pods"   # expect 403
   ```

Then let ESO build Karma's whole config as a Secret, so the token never appears in values:

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: {name: karma-config, namespace: glerp-monitoring}
spec:
  refreshInterval: 1h
  secretStoreRef: {kind: ClusterSecretStore, name: vault}
  target:
    name: karma-config
    template:
      data:
        karma.yaml: |
          alertmanager:
            interval: 30s
            servers:
              - {name: prod, uri: "http://rancher-monitoring-alertmanager.cattle-monitoring-system.svc:9093", proxy: true, timeout: 20s}
              - name: dev
                uri: "https://<rancher-internal>/k8s/clusters/<dev-id>/api/v1/namespaces/cattle-monitoring-system/services/http:rancher-monitoring-alertmanager:9093/proxy"
                proxy: true
                timeout: 20s
                headers: {Authorization: "Bearer {{ .token }}"}
              # same for mgmt (cluster id "local") and harvester
          annotations: {actions: [glerp_issue]}
          filters: {default: ["alertname!=Watchdog", "alertname!=HealthchecksPing", "alertname!=InfoInhibitor"]}
          listen: {address: "0.0.0.0", port: 8080}
  data:
    - secretKey: token
      remoteRef: {key: glerp-monitoring/karma, property: rancher_token}
```

`remoteRef.key` is the path without the mount prefix. Use the store name and API version the cluster already uses for its other ExternalSecrets.

`proxy: true` makes Karma send silence requests itself, through the proxy with the token. Browsers never talk to the Alertmanagers. For a read-only server, use `readonly: true` instead; Karma refuses `proxy` and `readonly` together.

## Who made a silence

Karma sits behind the same Google sign-in middleware as Maintenance Admin (`google-mfa`). If that middleware passes the signed-in email in a header, put the header name in `karma.authHeader`. Silences are then signed with the person's email, not a name typed by hand. Check which headers `google-mfa` passes on (`authResponseHeaders` in its Middleware) before setting this.

## Checks after install

- Karma's page lists every Alertmanager as connected (top right), with no red banner.
- A silence made in Karma shows up in that cluster's Alertmanager: `amtool silence query` or the Alertmanager UI.
- The **glerp_issue** link on an alert opens a filled-in "new Issue" page on greenllama.tech.
- Watchdog and HealthchecksPing are hidden by default; searching `alertname=Watchdog` shows one per Alertmanager.

## How it was tested (2026-12-23, dev, namespace glerp-alerting-dev)

- Karma v0.134 ran with the chart's rendered config. It read the dev cluster's real Alertmanager (read-only) and a test Alertmanager running the chart's routing config.
- The two Alertmanagers' alerts showed together with the default filters. A silence made in Karma reached the test Alertmanager.
- The Rancher proxy and token haven't been tested yet: making the token needs Rancher admin. That is part of the production rollout, through Rancher's internal address.
