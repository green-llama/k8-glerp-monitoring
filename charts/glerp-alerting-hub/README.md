# glerp-alerting-hub

Central alerting for every GLerp cluster. **Install it on production only.**

It is one of three charts (glerp-monitoring 3.0):

| Chart | Installed on |
|---|---|
| [glerp-monitoring-agent](../glerp-monitoring-agent/README.md) | every cluster: the alert rules its own Prometheus evaluates, and sending its alerts to production |
| glerp-monitoring | dev and production: site probes, dashboards, Maintenance Admin, security scans |
| **glerp-alerting-hub** (this chart) | production: where every cluster's alerts are routed and delivered |

Upgrading from glerp-monitoring 2.x: [docs/upgrade-3.0.0.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/upgrade-3.0.0.md). Production rollout with checks: [docs/rollout-production.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/rollout-production.md).

## What it does

- **One Alertmanager configuration for every cluster** (an AlertmanagerConfig in Rancher Monitoring's namespace):
  - email by severity
  - Telegram for outages only (rules labelled `page: telegram`)
  - a daily email of problems that can wait, and a weekly "alerting works" email
  - an internet-outage rule that mutes site alerts per cluster

  Every GLerp alert carries a `cluster` label, and every message names it.
- **Dead-man switch with healthchecks.io:** each cluster's always-firing `HealthchecksPing` pings that cluster's own check. If a cluster, its Prometheus, the intake or this Alertmanager stops, the check goes red and healthchecks.io alerts the team on its own.
- **Karma**, the alert console for every cluster, behind the Google sign-in. A silence records who made it.
- **Intake route** (`ingest.greenllama.tech`), where the other clusters send their alerts, their maintenance-window silences, logs and metrics. It uses HTTPS, one generated password per sender, and write paths only, so nothing can be read back through it.
- **Server hardware alerts** from the iDRACs over SNMPv3, with generated credentials.
- **Central logs** (off until enabled):
  - two VictoriaLogs stores on encrypted volumes: general logs for 90 days, audit logs for 365 days
  - vmalert for log alerts: failed SSH logins, root SSH logins, Secret and RBAC changes by people

## Before installing

- Rancher Monitoring, with Alertmanager's `alertmanagerConfigMatcherStrategy` set to `None`. The install notes show how. Without it every alert goes to the empty default receiver.
- External Secrets Operator, with two ClusterSecretStores on production's Vault:
  - a read store (`eso.readStore`, default `vault-backend`)
  - a write store (`eso.pushStore`, default `vault-pushwriter`). Its Vault role must be allowed to create and update `secret/data/glerp-monitoring/*`, and to read `secret/metadata/glerp-monitoring/*`.

  Both stores must allow the `glerp-monitoring` and `cattle-monitoring-system` namespaces.
- The `glerp-monitoring` namespace. It already exists where glerp-monitoring runs; no chart creates it.
- Traefik with the `google-mfa` middleware, for Karma.

## Secrets

No password, token or URL goes in values. Everything lives in production's Vault under `secret/glerp-monitoring/` (`eso.mount`, `eso.path`). ESO makes the Kubernetes Secrets from it:

| Vault path | Property | Gets there by | Kubernetes Secret (keys) |
|---|---|---|---|
| `ingest-<sender>` | `password` | generated | `<release>-ingest-htpasswd` (`users`, bcrypt) in `namespace` |
| `idrac-snmp-username` | `username` | generated | `idrac-snmp-credentials` (`SNMP_USERNAME`) in `namespace` |
| `idrac-snmp-password` | `password` | generated | `idrac-snmp-credentials` (`SNMP_AUTH_PASSWORD`, `SNMP_PRIV_PASSWORD`) |
| `smtp` | `password` | imported once, or put by hand | `glerp-alerting-smtp` (`password`) in `prometheusNamespace` |
| `telegram` | `bot_token` | imported once, or put by hand | `glerp-alerting-telegram` (`bot_token`) |
| `slack` | `webhook_url` | put by hand | `glerp-alerting-slack` (`webhook_url`) |
| `healthchecks` | one per cluster name | put by hand | `glerp-healthchecks-ping` (one key per cluster) |

**Generated values.** Each one comes from an ESO Password generator, pushed once by a PushSecret with `updatePolicy: IfNotExists` and `deletionPolicy: None`:
- An upgrade, a reinstall or an uninstall never changes or deletes a value already in Vault.
- ExternalSecrets read the values back every `eso.refreshInterval` (1 hour).
- Uninstalling deletes the Kubernetes Secrets, and leaves Vault as it is.

**Imported values.** `alertmanager.importExisting` copies the SMTP password and the Telegram bot token from the Secrets that glerp-monitoring 2.x used. The copy happens once, and a value already in Vault wins. Turn it off after the first install, then delete the old Secrets.

**Putting a value by hand.** Never put it on the command line, where it would stay in the shell history. Vault reads `-` from standard input: paste the value, press Enter, then Ctrl-D.

```bash
vault kv put   secret/glerp-monitoring/slack webhook_url=-
vault kv put   secret/glerp-monitoring/healthchecks prod-pec-cluster=-    # the first cluster
vault kv patch secret/glerp-monitoring/healthchecks devl-pec-cluster=-    # later ones; patch keeps the others
```

**Making a new password** (for example after someone leaves, or for a suspected leak):

```bash
vault kv metadata delete secret/glerp-monitoring/ingest-dev               # every version
kubectl -n glerp-monitoring annotate pushsecret glerp-alerting-hub-push-ingest-dev force-sync="$(date +%s)" --overwrite
kubectl -n glerp-monitoring annotate externalsecret glerp-alerting-hub-ingest-htpasswd force-sync="$(date +%s)" --overwrite
```

Then give the sender its new copy (see "Senders"). The iDRAC values work the same way: set the new ones on the iDRACs first, then refresh `idrac-snmp-credentials`.

**Without ESO** (`eso.enabled: false`), create the Secrets in the table yourself, with those names and keys. Only for a cluster without ESO.

## First install (production)

```yaml
cluster:
  name: prod-pec-cluster              # the same name in every chart on this cluster
alertmanager:
  email: {smarthost: "<host>:587", from: alerts@greenllama.tech, to: alerts@greenllama.tech, authUsername: alerts@greenllama.tech}
  telegram: {enabled: true, chatId: <chat id>}
  importExisting:
    smtp: {enabled: true}             # the 2.x Secret and key names are the defaults
    telegram: {enabled: true}
healthchecks:
  clusters: []                        # add each cluster once its alerts arrive
```

After the install:

1. Check the ESO objects, as the install notes show. Everything should be `SecretSynced` or `Synced`.
2. If `glerp-alerting-smtp` shows an error at first, the import hadn't reached Vault yet. ESO retries on its own; to retry now: `kubectl -n cattle-monitoring-system annotate externalsecret glerp-alerting-smtp force-sync="$(date +%s)" --overwrite`.
3. Check that the routes appear in Alertmanager's status page. While the SMTP Secret is missing, the operator skips the whole AlertmanagerConfig, and alerts reach only the empty default receiver.

## Email, Telegram and Slack

**Email:** set `alertmanager.email`. The password is at `smtp` in Vault. With Gmail and 2-Step Verification it must be an App Password, and `from` must be the account that owns it (or a verified "Send mail as" alias). Using the recipient mailbox as the login fails with `535 Username and Password not accepted`.

**Telegram** gets outages only, from rules labelled `page: telegram`. Each message is short: alert, site or server, cluster, start time, and the Karma link. For a new bot:
1. Message `@BotFather` on Telegram, send `/newbot`, and keep the bot token.
2. Add the bot to the group, and get the group's chat ID: add `@userinfobot` to the group. Group IDs are negative numbers.
3. Put the token in Vault: `vault kv put secret/glerp-monitoring/telegram bot_token=-`.
4. Set `alertmanager.telegram: {enabled: true, chatId: <chat id>}`.

**Slack** also gets the outages, if enabled:
1. Make an incoming webhook (Slack, Manage apps, Incoming Webhooks) for the channel.
2. Put its URL in Vault: `vault kv put secret/glerp-monitoring/slack webhook_url=-`.
3. Set `alertmanager.slack: {enabled: true, channel: "#alerts"}`.

## Senders: the other clusters

Each sending cluster has a user name (`ingest.senders`; default `dev`, `management`, `harvester`) and a generated password at `secret/glerp-monitoring/ingest-<sender>`. On the sending cluster, glerp-monitoring-agent (`forwarding.enabled`) needs the password in a Secret `glerp-ingest-client` (keys `username` and `password`), in its Prometheus namespace. The password is copied there once.

The commands below hold the password in a shell variable for a moment. They never print it, and it never appears on a command line.

**A cluster with its own Vault and ESO** (dev). Copy the password into that Vault once, at the same path; the agent's ExternalSecret reads it from there (`ingestClient.eso.enabled`):

```bash
# signed in to production's Vault:
P=$(vault kv get -field=password secret/glerp-monitoring/ingest-dev)
# now signed in to dev's Vault (VAULT_ADDR and login as usual):
printf %s "$P" | vault kv put secret/glerp-monitoring/ingest-dev password=-
unset P
```

**A cluster without Vault** (the Rancher management cluster, Harvester). Make the Secret once:

```bash
P=$(vault kv get -field=password secret/glerp-monitoring/ingest-management)
printf %s "$P" | kubectl --context <management cluster> -n cattle-monitoring-system create secret generic glerp-ingest-client \
  --from-literal=username=management --from-file=password=/dev/stdin
unset P
```

To remove a sender, take it out of `ingest.senders`. Its password stays in Vault unless you delete it.

## Karma

```yaml
karma:
  enabled: true
  host: alerts.greenllama.tech
  publicUrl: https://alerts.greenllama.tech     # the link in Telegram messages
  externalDnsTarget: ""                         # set only if public DNS comes from external-dns
```

Karma reads this cluster's Alertmanager, which holds every cluster's alerts. It needs no Rancher user and no token. The `google-mfa` middleware signs people in and passes their email in `X-Forwarded-User` (`karma.authHeader`). Karma records that email as the author of each silence. Each alert's colour is set by its cluster.

## Intake route

```yaml
ingest:
  enabled: true
  host: ingest.greenllama.tech
  allowedSourceRanges: []    # e.g. the office and cluster networks
```

The route accepts only these requests:

| Request | Goes to |
|---|---|
| `POST /alertmanager/api/v2/alerts` | alerts into this cluster's Alertmanager |
| `POST /alertmanager/api/v2/silences`, `DELETE /alertmanager/api/v2/silence/<id>` | maintenance windows from Maintenance Admin on the other clusters (`ingest.silences`) |
| `/vlogs/insert/...`, `/vlogs-audit/insert/...` | logs into the stores (`victoriaLogs.enabled`) |
| `POST /vm/api/v1/write` | metrics into VictoriaMetrics (`ingest.victoriaMetricsService`) |

Everything else gets 404 or 405, and a wrong password gets 401.

**Office network only:**
- Give the host an internal DNS record. The route tells external-dns to leave it alone, so it never gets a public record.
- DNS alone doesn't stop someone outside who knows the address. `allowedSourceRanges` makes Traefik refuse callers from other networks (403).
  - It needs Traefik 2.11 or later.
  - It needs a Traefik that sees the caller's own address: host networking, or a Service with `externalTrafficPolicy: Local`.

**Who can silence what.** Any sender's password can make a silence here. Maintenance Admin limits each silence to its own cluster with a `cluster` matcher, and Karma shows the user who made it.

## healthchecks.io

1. In healthchecks.io, make one check per cluster, named exactly as the cluster's `cluster.name`. Period 5 minutes, grace 10 minutes.
2. Put each check's ping URL in Vault under its cluster name (see "Secrets").
3. Add the name to `healthchecks.clusters`.

Each cluster gets its own small AlertmanagerConfig. If one cluster's URL is missing, only that cluster's pings stop: its check goes red, and the rest of alerting carries on.

## Server hardware (iDRAC)

```yaml
snmpExporter:
  enabled: true
  targets:
    - {name: ds730-0, address: <idrac address>}
```

The SNMPv3 user name and password are generated into Vault. Read them there once and set them on each iDRAC: [docs/idrac-snmp.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/idrac-snmp.md). Prometheus scrapes the exporter through a ScrapeConfig object, so Rancher Monitoring's `scrapeConfigSelector` must match `release: rancher-monitoring`.

## Central logs

```yaml
victoriaLogs:
  enabled: true
  alerts: {enabled: true}
```

The stores use `victoriaLogs.storageClass`, which must be an encrypted class, because logs can contain client content. Each cluster's Vector (glerp-monitoring-agent) sends to them: from production directly, from the other clusters through the intake route. Log alerts take `cluster` from the log, so they name the cluster where the event happened: [docs/logging.md](https://github.com/green-llama/k8-glerp-monitoring/blob/main/docs/logging.md).

## Tests

[tests/README.md](tests/README.md) runs the hardware alert rule tests with promtool.
