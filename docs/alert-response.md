# Alert response standard

How Green Llama staff receive, acknowledge and follow up on infrastructure alerts, from glerp-monitoring 2.7.0 on (3.0: one Alertmanager for every cluster). It applies to the dev, production and Rancher management clusters and to Harvester.

## Where alerts go

Production's Alertmanager (glerp-alerting-hub) is the only thing that sends notifications, for every cluster: the other clusters send their alerts to it. Karma shows everything from every cluster in one place, and every message names the cluster.

| What | Telegram group | Email | Karma |
|---|---|---|---|
| **Outage** (rule labelled `page: telegram`: site down, internet down, Harvester host down, server hardware critical) | yes, repeats every 2 h while open | yes | yes |
| Our rules, severity `critical` | – | yes, repeats every 2 h | yes |
| Our rules, severity `warning` | – | yes, repeats every 4 h | yes |
| Our rules, severity `info` | – | yes, at most once a week | yes |
| Backup and daily-check rules (`alert_type: emaildigest`) | – | one email a day listing everything open | yes |
| Rancher's built-in Kubernetes alerts (no `alert_type` label) | – | – | yes |
| "Alerting works" heartbeat | – | weekly email | hidden by default |

"Our rules" means the rules in glerp-monitoring, glerp-monitoring-agent and glerp-alerting-hub, which all carry `alert_type` and `cluster` labels: sites, internet, storage, backups, Harvester, server hardware, and alerts from logs.

**If alerting itself stops**, healthchecks.io notices. Every cluster has a check there, which production's Alertmanager pings every 5 minutes from that cluster's always-firing `HealthchecksPing`. When a cluster's pings stop, healthchecks.io notifies the Telegram group and email on its own. That happens when the cluster, its Prometheus, the intake route or production's Alertmanager is down.

When the ISP is down, that cluster's per-site alerts are held back, so only one "internet down" alert goes out.

## Responding

The Telegram group is **best effort**: whoever sees it first takes it. There is no on-call rota.

1. **Acknowledge in Karma.** Silence the alert with a short comment ("looking at it") and an expiry of a few hours. The silence records who and why, and stops repeat notifications.
2. **Defer** an alert that can wait, e.g. a disk filling slowly or a fix planned next week: silence it until that date with the reason. It comes back by itself when the silence ends.
3. **Open a GLerp Issue for every real problem.** Use the **glerp_issue** link on the alert in Karma; it opens a new Issue on greenllama.tech with the subject filled in. Step by step: [alert-to-issue.md](alert-to-issue.md). Save it with what was seen and done. Not every alert needs an Issue: skip it for a blip that cleared by itself, a known maintenance or a duplicate.
4. **Planned work goes to a Project Task.** If the fix needs a change to production, the management cluster or Harvester, it is a Change Management task (PROJ-0034), approved before the work.
5. **Close the Issue** once the alert has resolved and the cause is understood or accepted.

Planned maintenance on a GLerp site is set in Maintenance Admin beforehand, so site alerts don't fire during it.

## Keeping alerts useful

- An alert that fires again and again without anyone acting on it is a bug in the alert. Fix the cause or tune the rule (threshold, `for:` time); don't just silence it for weeks.
- Telegram stays for outages only. Adding `page: telegram` to another rule is a change to this standard.
- Review alert noise each quarter using the alert history in VictoriaMetrics, and record what changed and why.

## What alert messages may contain

- **Telegram**: alert name, site or server name, cluster, start time and a Karma link. Nothing else: no error text, IP addresses or client data. The group is staff only.
- **Email**: the alert's summary and description. Rules never put client data in them.
