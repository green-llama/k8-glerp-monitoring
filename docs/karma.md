# Karma: the alert console, one per cluster

Karma shows a cluster's alerts on one screen. It groups and de-duplicates them, and lets staff **acknowledge** or **defer** an alert. Both are Alertmanager silences:

| Action | In Karma | Effect |
|---|---|---|
| Acknowledge | silence the alert with a comment ("looking at it") for a few hours | no more emails or Telegram messages for it; the silence shows who and why |
| Defer | silence with a longer expiry and a reason | returns by itself when the silence ends |
| Make a GLerp Issue | the **glerp_issue** link shown on the alert | opens a new Issue on greenllama.tech with the type, priority, subject and description filled in; save it by hand |

Karma doesn't route or send anything: Alertmanager is still the only thing that sends email and Telegram.

Since glerp-monitoring 3.0, each cluster routes its own alerts ([upgrade-3.0.0.md](upgrade-3.0.0.md)), so each of dev and production runs its own Karma, reading its own Alertmanager in the same cluster:

| Cluster | Karma |
|---|---|
| dev | `https://alerts.dev.greenllama.tech:10443` |
| production | `https://alerts.greenllama.tech` |

It doesn't need Rancher's cluster proxy, a Rancher user or a token. A problem on one cluster can't take the other's console down.

## Values (glerp-monitoring)

```yaml
karma:
  enabled: true
  host: alerts.greenllama.tech                                   # dev: alerts.dev.greenllama.tech
  middlewares: [{name: google-mfa, namespace: traefik-system}]   # the default
  authHeader: X-Forwarded-User                                   # the default
tlsSecretName: letsencrypt-greenllama-tech-tls                   # the default; dev: its wildcard Secret
glerpIssue:
  baseUrl: https://greenllama.tech       # the glerp_issue link on this chart's alerts
```

- Set `glerpIssue.baseUrl` in glerp-monitoring-agent too: each chart adds the link to its own rules.
- The Telegram messages link to Karma through the agent's `alertmanager.consoleUrl`.
- The route lives in `traefik-system` beside the other public routes, with the wildcard certificate, and points at Karma's Service in `glerp-monitoring`.
- On production, external-dns publishes the name by itself. Set `externalDnsTarget` only where external-dns needs telling, as for the report server.

## One row per alert

Karma lists an alert once for each receiver it goes to. An outage alert (`page: telegram`) goes to both the Telegram receiver and email, so it showed twice. `karma.hiddenReceivers` (since 3.0.0-rc.17) leaves out every receiver whose full name matches one of its regular expressions. The name is `<namespace>/<AlertmanagerConfig name>/<receiver>`, and a pattern must match all of it, hence the leading `.*/`:

```yaml
karma:
  hiddenReceivers: [".*/messaging-critical"]   # the default
```

An alert whose only receivers are hidden doesn't show at all. Every `page: telegram` rule also has a severity, so it always reaches `email-alerts` and stays visible. A new outage rule needs a severity too.

Tested 2026-12-30 with Karma v0.134 and Alertmanager v0.30.0, with receivers named the way the agent's AlertmanagerConfig names them:
- An outage alert showed once, under email.
- A warning still showed.
- An alert sent only to Telegram was hidden.
- A bare `messaging-critical` matched nothing.

## Who made a silence

Karma sits behind the same Google sign-in as Maintenance Admin (`google-mfa`). That middleware passes the signed-in email in `X-Forwarded-User`, checked on production on 2026-12-24. Karma takes it as the author of each silence, so silences carry the person's email rather than a typed name.

No other pod can set that header or reach Karma's silence pass-through: a NetworkPolicy lets only Traefik reach Karma (`karma.networkPolicy`, since 3.0.0-rc.8). Alertmanager has one too (`alertmanagerNetworkPolicy`): only Rancher Monitoring's namespace (Prometheus) and glerp-monitoring (Karma, Maintenance Admin, the log alerts) may reach it. Rancher's own Alertmanager pages go through the Kubernetes API's proxy, which that policy refuses, so they no longer open. Use Karma, or kubectl port-forward for Alertmanager's API ([rollout.md](rollout.md)).

`google-mfa` sends each host back to its own `https://<host>/_oauth`, so a new or changed `karma.host` needs that callback added to the Google OAuth client first ([rollout.md](rollout.md#google-sign-in-callbacks-one-time-both-clusters)).

Silences that Maintenance Admin makes for maintenance windows are signed with the email of the person who scheduled the window, and carry a `cluster` matcher.

## Checks after install

- The page asks for the Google sign-in, then lists the alerts with no red banner (top right: one Alertmanager, connected).
- `DeadManSwitch` ([dead-man-switch.md](dead-man-switch.md)), `Watchdog` and `InfoInhibitor` are hidden by default (`karma.defaultFilters`).
- An outage alert (for example `ServerHardwareCritical`) shows once, under the email receiver.
- A silence made in Karma shows your email as its author, and expiring it in Karma ends it.
- The **glerp_issue** link on an alert opens a filled-in "new Issue" page on greenllama.tech.

## How it was tested

- 2026-12-23, dev, namespace glerp-alerting-dev:
  - Karma v0.134 ran with the chart's rendered config. It read the dev cluster's real Alertmanager (read-only) and a test Alertmanager running the chart's routing config.
  - Both Alertmanagers' alerts showed together with the default filters.
  - A silence made in Karma reached the test Alertmanager.
- 2026-12-24: the rendered Karma objects passed a server-side dry run against dev's API (3.0.0-rc.1 in glerp-alerting-hub, rc.2 in glerp-monitoring).
