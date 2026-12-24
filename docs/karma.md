# Karma: one screen for every cluster's alerts

Karma shows the alerts of every cluster in one place: dev, production, the Rancher management cluster and Harvester. It groups and de-duplicates them, and colours each alert by its cluster. It also lets staff **acknowledge** or **defer** an alert. Both are Alertmanager silences:

| Action | In Karma | Effect |
|---|---|---|
| Acknowledge | silence the alert with a comment ("looking at it") for a few hours | no more emails or Telegram messages for it; the silence shows who and why |
| Defer | silence with a longer expiry and a reason | returns by itself when the silence ends |
| Make a GLerp Issue | the **glerp_issue** link on the alert | opens a new Issue on greenllama.tech with the subject filled in; save it by hand |

Karma doesn't route or send anything: Alertmanager is still the only thing that sends email and Telegram.

Since glerp-monitoring 3.0, every cluster's alerts reach **production's Alertmanager** ([upgrade-3.0.0.md](upgrade-3.0.0.md)). So Karma reads that one Alertmanager, in the same cluster. It doesn't need Rancher's cluster proxy, a Rancher user or a token. Karma is part of glerp-alerting-hub, on production.

## Values (glerp-alerting-hub)

```yaml
karma:
  enabled: true
  host: alerts.greenllama.tech
  publicUrl: https://alerts.greenllama.tech     # also the link in Telegram messages
  externalDnsTarget: ""                         # set only if public DNS comes from external-dns
  middlewares: [{name: google-mfa, namespace: traefik-system}]   # the default
  authHeader: X-Forwarded-User                  # the default
glerpIssue:
  baseUrl: https://greenllama.tech              # the glerp_issue link on the hub's alerts
```

Set `glerpIssue.baseUrl` in glerp-monitoring and in each cluster's glerp-monitoring-agent too: each chart adds the link to its own rules.

The route lives in `traefik-system` beside the other public routes, with the wildcard certificate, and points at Karma's Service in `glerp-monitoring`.

## Who made a silence

Karma sits behind the same Google sign-in as Maintenance Admin (`google-mfa`). That middleware passes the signed-in email in `X-Forwarded-User`, checked on production on 2026-12-24. Karma takes it as the author of each silence, so silences carry the person's email rather than a typed name.

Silences that Maintenance Admin makes for maintenance windows are signed with the email of the person who scheduled the window. They carry a `cluster` matcher, so a window on dev never mutes production.

## Checks after install

- The page asks for the Google sign-in, then lists the alerts with no red banner (top right: one Alertmanager, connected).
- Each cluster that sends shows up: `cluster=<name>` in the filter bar lists its alerts. `HealthchecksPing` and `Watchdog` are hidden by default; search for `alertname=HealthchecksPing` to see one per cluster.
- A silence made in Karma shows your email as its author in Alertmanager's UI, and expiring it in Karma ends it.
- The **glerp_issue** link on an alert opens a filled-in "new Issue" page on greenllama.tech.

## How it was tested

- 2026-12-23, dev, namespace glerp-alerting-dev:
  - Karma v0.134 ran with the chart's rendered config. It read the dev cluster's real Alertmanager (read-only) and a test Alertmanager running the chart's routing config.
  - Both Alertmanagers' alerts showed together with the default filters.
  - A silence made in Karma reached the test Alertmanager.
- 2026-12-24 (3.0):
  - The hub's rendered Karma objects passed a server-side dry run against dev's API.
  - Alerts forwarded through a copy of the intake route arrived in one Alertmanager with their own `cluster` labels, which is what Karma reads.
