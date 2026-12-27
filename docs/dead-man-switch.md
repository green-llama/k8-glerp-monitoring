# Dead-man switch (Google Cloud Monitoring)

**Status: approved, not set up yet** (change task bphku5dpg9 in PROJ-0034). The code is in [`deadman/`](../deadman/). The chart side is `deadManSwitch` in glerp-monitoring-agent (from 1.0.0-rc.11, published as a pre-release).

**Production only.** Only production carries client SLAs. Dev, the Rancher management cluster and Harvester share production's site: the same internet, power and Harvester hosts. So production's pings stopping also covers a site-wide failure, and one switch is enough. A failure inside one of the other clusters alone is left to that cluster's own alerting. The service is built for several clusters, so one can be added later in four steps ([Add a cluster](#add-a-cluster)).

Every alert a cluster sends goes out through that cluster's own Prometheus, Alertmanager and internet connection. If any of those stop, its alerts stop too, and nothing tells you. The dashboards' internet check can't help here: it looks from the cluster out to the internet, so when the site's internet is down, the alert about it can't get out either.

The dead-man switch turns this around. Production tells Google "I'm alive" every 5 minutes. Google is outside the site, so when the messages stop, it sends the alert itself, whatever broke: a message in the GLerp outage Telegram chat and, as a backstop, an email to the owner's mailbox. No app is needed.

## Contents

- [How it works](#how-it-works)
- [Where everything is](#where-everything-is)
- [When the alert comes](#when-the-alert-comes)
- [Silencing it](#silencing-it)
- [Who can see and change it](#who-can-see-and-change-it)
- [Setting it up](#setting-it-up) (one time)
- [Testing it](#testing-it)
- [Changes later](#changes-later): add or remove a cluster, rotate a token, Telegram settings, change the code
- [Cost](#cost)
- [Security and SOC 2](#security-and-soc-2)
- [Limits](#limits)

## How it works

```
 production (another cluster could be added the same way)
 ┌──────────────────────────────────────────────────────────────┐
 │ Prometheus: DeadManSwitch alert, always firing               │
 │      │       (stops if every email in the last 30 min failed)│
 │      ▼                                                       │
 │ Alertmanager: POST /ping/<cluster> every 5 min,              │
 │               token in the Authorization header              │
 └──────┬───────────────────────────────────────────────────────┘
        │ the site's internet
        ▼
 Google Cloud (project of its own)
   Cloud Run "glerp-deadman": checks the token, writes one log line per ping
        ▼
   Log-based metric glerp_deadman_ping, counted per cluster
        ▼
   Alert policy per cluster: no ping for 15 minutes
        ├─▶ email channel → the owner's Workspace mailbox (sent by Google itself)
        └─▶ webhook channel → Cloud Run "glerp-deadman" POST /notify → Telegram outage chat
```

What a Google alert can mean:
- Prometheus is down, or stopped evaluating rules.
- Alertmanager is down.
- Production is down, or the site's power, internet or Harvester is. Dev and the other clusters are then most likely down too.
- Every email production tried in the last 30 minutes failed. Email carries every other alert, so the switch stops on purpose: broken email then reaches you through Google.
- The token doesn't match (after a rotation).

The pieces:
- **The alert rule** is `DeadManSwitch` in glerp-monitoring-agent (`templates/prometheusrule-deadman.yaml`). Karma hides it by default.
- **The ping** is a small AlertmanagerConfig of its own (`<release>-deadman`), so a missing Secret stops only the pings, not the rest of alerting. Alertmanager's own retry and repeat logic does the timing: every 5–6 minutes.
- **The receiver** is [`deadman/main.py`](../deadman/main.py): Python standard library only, about 250 lines. Each cluster has its own token. The token travels in a header, so it never appears in Cloud Run's request log. Anything without a valid token gets 404.
- **The alert** is a Cloud Monitoring "metric absence" policy per cluster ([`deadman/gcp/alert-policy.yaml`](../deadman/gcp/alert-policy.yaml)). Its email says what it means and what to check first. When the pings come back, Google sends a second email saying the incident is closed.
- **Telegram:** Google can't post to Telegram itself, so the policy's second channel is a webhook to the same receiver (`POST /notify`, HTTP Basic sign-in). The receiver turns the incident into a short message in the same chat and format as GLerp outages: `🔴 DOWN Dead-man switch`, cluster, time and a link to the incident, then `✅ UP` when it closes. The email doesn't depend on this: if the receiver or Telegram fails, the email still arrives.

## Where everything is

The repository is public, so the project ID, the service address and email addresses are not written here. Look them up in the Google Cloud console, or in Vault.

| What | Where |
|---|---|
| Google Cloud project | its own project, "GLerp dead-man switch" (not the Vertex AI project). Region us-central1. |
| Receiver | Cloud Run service `glerp-deadman` |
| Tokens (Google side) | Secret Manager secret `deadman-tokens`: one JSON object, cluster name → token. Managed only with [`deadman/gcp/tokens.py`](../deadman/gcp/tokens.py). |
| Tokens (cluster side) | production's Vault, `secret/glerp-monitoring/deadman`, properties `url` and `token`. ESO copies them into the Secret `glerp-deadman-ping` in `cattle-monitoring-system`. Clusters without Vault: that Secret, made by hand. |
| Metric | log-based metric `glerp_deadman_ping` (`logging.googleapis.com/user/glerp_deadman_ping`), label `cluster` |
| Alert policies | "GLerp dead-man: \<cluster\> stopped checking in", one per cluster (production only, for now), severity Critical |
| Who gets the alert | notification channels "GLerp dead-man Telegram" (a webhook to the receiver's `/notify`, which posts to the GLerp outage chat) and "GLerp dead-man email" (the owner's Workspace mailbox, a backstop that doesn't depend on the receiver) |
| Telegram settings | Secret Manager secret `deadman-notify`: the bot token and chat ID (the same bot and chat as production's Alertmanager) and the webhook's password. Managed only with [`deadman/gcp/notify.py`](../deadman/gcp/notify.py). |
| Chart settings | glerp-monitoring-agent `deadManSwitch.enabled`, `deadManSwitch.pingEvery` (5m) |
| Code | [`deadman/`](../deadman/) in this repository |

In the console: **Monitoring → Alerting** shows the policies, open incidents and snoozes. **Logging → Logs Explorer** shows the pings (queries below). **Cloud Run → glerp-deadman** shows the service, its revisions and its request log.

## When the alert comes

The email subject is `[GLerp dead-man] prod-pec-cluster has not checked in for 15 minutes`, and the Telegram chat gets `🔴 DOWN Dead-man switch, Cluster: prod-pec-cluster`. Treat it as "production's alerts may not be reaching us, and clients may be affected".

**1. Is the site up?** From your phone, off the office network:
- Does `alerts.greenllama.tech` (production's Karma) open? Does a client site, for example `greenllama.tech`, open?
- **Neither opens:** the site's internet, power or Harvester is down, or production is. Every cluster is most likely affected. Start with the site's internet and the Harvester hosts, then Rancher and production's nodes.
- **Both open:** production is up, but its pings aren't arriving. Go on.

Also check [status.cloud.google.com](https://status.cloud.google.com) for Cloud Run, Cloud Logging or Cloud Monitoring incidents. A problem there can raise a false alarm.

**2. Is the service itself refusing or failing?** In Logs Explorer:
```
resource.type="cloud_run_revision" AND resource.labels.service_name="glerp-deadman" AND severity>=WARNING
```
A bad deploy shows here as `config` errors, or as refusals of every ping. Roll back as in [Changing the receiver code](#changing-the-receiver-code). Nothing there: go on.

(The email came but no Telegram message, or the reverse? See [Only one of the two arrived](#only-one-of-the-two-arrived).)

**3. Is `DeadManSwitch` firing?** In Rancher → production → Monitoring → Prometheus Graph:
```
ALERTS{alertname="DeadManSwitch", alertstate="firing"}
```
- **No result:** the rule stopped it, because every email failed for 30 minutes. Check:
  ```
  sum(increase(alertmanager_notifications_failed_total{integration="email"}[30m]))
  sum(increase(alertmanager_notifications_total{integration="email"}[30m]))
  ```
  If both are equal and above 0, email is broken. Look at Alertmanager's log (below) for `smtp` errors, and at the SMTP password in Vault (`secret/glerp-monitoring/smtp`). Once email works again, the pings resume, and Google sends the "closed" email.
  If there were no email failures, check that the rule exists: `kubectl -n glerp-monitoring get prometheusrule | grep deadman`, and that `deadManSwitch.enabled` is still `true` in the agent's values.
- **Firing:** Alertmanager is sending pings, but they fail or get refused. Go on.

**4. Are the pings failing?**
```
sum(increase(alertmanager_notifications_failed_total{integration="webhook"}[30m]))
```
Above 0 means they are failing. Alertmanager's log gives the reason:
```bash
kubectl -n cattle-monitoring-system logs alertmanager-rancher-monitoring-alertmanager-0 -c alertmanager --since=1h --request-timeout=20s | grep -i -E 'deadman|webhook' | tail -20
kubectl -n cattle-monitoring-system get externalsecret glerp-deadman-ping --request-timeout=10s
```
- **`404`, "unexpected status code":** Google refused the ping. In Logs Explorer:
  ```
  resource.type="cloud_run_revision" AND resource.labels.service_name="glerp-deadman" AND jsonPayload.event="rejected"
  ```
  - `reason: wrong or missing token`: the cluster's token doesn't match Google's (often after a rotation). Put the current token in Vault and force-sync ESO ([step 7](#7-put-the-url-and-token-in-the-clusters-vault)). If it's lost, rotate it (`tokens.py add <cluster>`).
  - `reason: unknown cluster`: the URL names a cluster Google has no token for. Run `python3 tokens.py list`, and compare it with the URL in Vault.
- **Timeouts, "no such host", connection refused:** the cluster can't reach Google. Check whether Alertmanager can reach the service at all. A `404 Not Found` answer here is good: it means Google answered.
  ```bash
  kubectl -n cattle-monitoring-system exec alertmanager-rancher-monitoring-alertmanager-0 -c alertmanager --request-timeout=30s -- \
    wget -q -O /dev/null --post-data= https://<service address>/ping/test
  ```
- **ExternalSecret not `SecretSynced`:** ESO can't read `secret/glerp-monitoring/deadman` from Vault, so the Secret is missing or stale.

**5. Nothing fails and nothing is refused, but Google still sees no pings?** In Logs Explorer, check whether pings arrive at all:
```
resource.type="cloud_run_revision" AND resource.labels.service_name="glerp-deadman" AND jsonPayload.event="ping" AND jsonPayload.cluster="<cluster>"
```
If pings arrive but the alert stays open, the metric or the policy has been changed. Compare them with [`log-metric.yaml`](../deadman/gcp/log-metric.yaml) and [`alert-policy.yaml`](../deadman/gcp/alert-policy.yaml), and check the audit log ([below](#who-can-see-and-change-it)) for who changed what.

**When it's fixed:** the pings resume within 5 minutes, and Google sends the "closed" email and the `✅ UP` message within about 10 more. Note the cause in the incident (Monitoring → Alerting → the incident → add a comment), and in GLerp if it was a real outage.

### Only one of the two arrived

- **Email but no Telegram message:** in Logs Explorer:
  ```
  resource.type="cloud_run_revision" AND resource.labels.service_name="glerp-deadman" AND jsonPayload.event=~"notify"
  ```
  - `notify_failed` with `Telegram 401` or `chat not found`: the bot token or chat ID changed. Run `python3 gcp/notify.py setup` with the current ones ([Telegram settings](#telegram-settings)).
  - `notify_failed` with `DEADMAN_NOTIFY not set or invalid`, or a `config` error at start: the revision has no valid Telegram settings. Run `setup` again.
  - `rejected` with `wrong notify user or password`: the channel's password and the secret's differ. Run `setup` again; it sets both.
  - Nothing at all: Google didn't call the receiver. Check that the policy lists the "GLerp dead-man Telegram" channel (the policy → Edit → Notifications), and the incident's page, which shows each notification sent.
- **Telegram message but no email:** check the mailbox's spam folder (`in:anywhere from:alerting-noreply@google.com`), and that the email channel names a person's mailbox, not a Google Group ([step 9](#9-who-gets-the-alert-and-the-alert-policy)). Workspace's Email Log Search (Admin console → Reporting) shows whether Google's message was delivered or refused.

## Silencing it

**Planned work on production or the site** (a production upgrade or restart, Harvester maintenance, work on the site's internet): snooze production's policy in Google, for the length of the work. Work on dev or the management cluster alone needs no snooze.

In the console: **Monitoring → Alerting → Snoozes → Create snooze**. Pick the policy ("GLerp dead-man: \<cluster\> …"), set the start and end times, and name it after the change task.

From Cloud Shell:
```bash
C=prod-pec-cluster
POLICY=$(gcloud monitoring policies list --filter="displayName=\"GLerp dead-man: $C stopped checking in\"" --format='value(name)')
gcloud monitoring snoozes create --display-name="$C maintenance (PROJ-0034 <task>)" --criteria-policies="$POLICY" \
  --start-time="$(date -u -d '+1 min' +%Y-%m-%dT%H:%M:%SZ)" --end-time="$(date -u -d '+3 hours' +%Y-%m-%dT%H:%M:%SZ)"
```
- To end a snooze early, edit it and set its end time to now. A snooze's policies can't be changed after it's made: make a new one instead.
- An incident that is already open is left as it is. Acknowledge it (the incident → **Acknowledge**) so the team knows someone is on it. Google doesn't repeat the email or the Telegram message while an incident is open.

**Don't silence `DeadManSwitch` in Karma.** A silence there stops the pings, and Google alerts 15 minutes later. That's useful only for the test below. Maintenance Admin's windows don't affect it: they match `GLerp…` alerts or a site, and `DeadManSwitch` has neither.

**Turn a cluster's switch off for a long time** (a cluster being rebuilt over several days): disable its policy, under Monitoring → Alerting → the policy → toggle **Enabled** off. Turn it back on afterwards. Retiring a cluster for good is under [Changes later](#remove-a-cluster).

## Who can see and change it

- **People:** grant access to a Google Group of the team, never to individuals. Then adding a person is a change in Google Groups only:
  - **Monitoring Editor** (`roles/monitoring.editor`): see and acknowledge incidents, make snoozes, change policies.
  - **Logs Viewer** (`roles/logging.viewer`): read the ping logs.
  - **Cloud Run Viewer** (`roles/run.viewer`): see the service and its revisions.
  - Only the owner (project Owner) can read the tokens and the Telegram settings, or deploy the service.
- **Who changed what:** every change in the project is in its Admin Activity audit log, kept by Google for 400 days at no cost. This covers policies, snoozes, the metric, the service, secrets and IAM. In Logs Explorer:
  ```
  logName:"cloudaudit.googleapis.com%2Factivity"
  ```
  Each entry names the person (`protoPayload.authenticationInfo.principalEmail`) and the method, for example `google.monitoring.v3.AlertPolicyService.UpdateAlertPolicy` or `CreateSnooze`.
- **Changes Google makes:** Google sends notices of deprecations, price changes and security issues to the project's Essential Contacts. Set the owner's mailbox ([step 10](#10-team-access-and-essential-contacts)). Not a Google Group: our Groups accept posts from members only, so Google's notices would be refused without a trace. The ones that matter here:
  - Cloud Monitoring will start charging for alert policies, no sooner than 1 September 2027 (see [Cost](#cost)).
  - The Python runtime end-of-support date, which would need a redeploy with a newer `--base-image`. Security patches to the runtime are applied automatically (`--automatic-updates`).
  - API or `gcloud` changes to the commands in this document.

## Setting it up

One time, by the owner. About an hour. Cloud Shell has `gcloud`, signed in already, so nothing is installed on the workstation. The steps were written against Google's documentation and tested locally with a stand-in for `gcloud`. Where a Google step fails, the error message usually names the missing permission or API.

Before starting, the change task needs the owner's approval comment (PROJ-0034).

### 1. Open Cloud Shell and get the code

In [console.cloud.google.com](https://console.cloud.google.com), open Cloud Shell (the `>_` button), then:
```bash
git clone --depth 1 -b alerting-3.0.0 https://github.com/green-llama/k8-glerp-monitoring.git
cd k8-glerp-monitoring/deadman
```
After 3.0.0 is merged, use `-b main`.

### 2. Make the project

Put it in the same organization or folder as the Vertex AI project. `gcloud projects describe <vertex project> --format='value(parent)'` shows which one that is. The project ID must be unique in all of Google Cloud: for example `glerp-deadman-` followed by a few letters.
```bash
P=<new project id>
R=us-central1
gcloud projects create $P --name="GLerp dead-man switch" --organization=<org id>   # or --folder=<folder id>
gcloud billing projects link $P --billing-account=<billing account id>             # gcloud billing accounts list
gcloud config set project $P
gcloud services enable run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com \
  secretmanager.googleapis.com logging.googleapis.com monitoring.googleapis.com
```

### 3. The service account and the token secret

The service runs as its own account, which can read only this one secret. The first version of the secret is empty, so every ping is refused until step 6.
```bash
gcloud iam service-accounts create glerp-deadman --display-name="glerp-deadman Cloud Run service"
printf '{}' | gcloud secrets create deadman-tokens --replication-policy=automatic --data-file=-
gcloud secrets add-iam-policy-binding deadman-tokens \
  --member="serviceAccount:glerp-deadman@$P.iam.gserviceaccount.com" --role=roles/secretmanager.secretAccessor
```

### 4. Deploy the receiver

The build runs as the project's Compute Engine default account. New organizations give that account no roles, so the build fails with an empty build log (it can't even write its log). Give it the Cloud Run builder role first:
```bash
PN=$(gcloud projects describe $P --format='value(projectNumber)')
gcloud projects add-iam-policy-binding $P --member="serviceAccount:$PN-compute@developer.gserviceaccount.com" \
  --role=roles/run.builder --condition=None
```
Not the `glerp-deadman` account: that one runs the service and reads only its secrets. Then:
```bash
gcloud run deploy glerp-deadman --source . --region=$R \
  --base-image=python313 --automatic-updates \
  --service-account="glerp-deadman@$P.iam.gserviceaccount.com" \
  --set-secrets=DEADMAN_TOKENS=deadman-tokens:1 \
  --no-invoker-iam-check --ingress=all \
  --max-instances=2 --concurrency=20 --cpu=1 --memory=256Mi --timeout=10s
```
- Say yes when it offers to create an Artifact Registry repository: that's where the built image goes.
- `--no-invoker-iam-check` makes the address reachable without a Google sign-in. That's needed because Alertmanager can't sign in to Google. The token check in the code does the gatekeeping instead. If an organization policy refuses it, ask before changing the policy.
- `--max-instances=2` caps what a flood of junk requests could cost.
- If the build still fails, `gcloud builds list --region=$R --limit=1` gives the build ID, and `gcloud builds log <id> --region=$R` the reason. An empty log means the build account is missing `roles/run.builder` (above); a minute after granting it, deploy again.
- If `python313` is refused, use the newest `python3xx` listed in [Cloud Run's base images](https://cloud.google.com/run/docs/configuring/services/runtime-base-images). The code needs only Python 3.9 or later.

Check it: `gcloud run services describe glerp-deadman --region=$R --format='value(status.url)'` prints the service address, and `curl -s -o /dev/null -w '%{http_code}\n' -X POST <address>/ping/test` prints `404`.

### 5. The metric

```bash
gcloud logging metrics create glerp_deadman_ping --config-from-file=gcp/log-metric.yaml
```
It counts only pings that arrive after it exists, so make it before the first ping.

### 6. A token for production

```bash
python3 gcp/tokens.py add prod-pec-cluster
```
It prints production's ping URL and token once, for step 7. Leave them on screen until then, and clear the screen afterwards (`clear`). The tokens stay in Secret Manager, so `tokens.py` can always make a new one. It never shows an old one again.

### 7. Put the URL and token in the cluster's Vault

On the machine where you use production's Vault, as for the other alerting secrets. The URL is typed in, and the token is read at a hidden prompt and passed without a newline:
```bash
read -r -p 'URL: ' U; read -rs -p 'Token: ' T; echo
printf %s "$T" | vault kv put secret/glerp-monitoring/deadman url="$U" token=-; unset U T
```
On a cluster without Vault (later: the management cluster, Harvester), make the Secret by hand instead:
```bash
read -r -p 'URL: ' U; read -rs -p 'Token: ' T; echo
kubectl -n cattle-monitoring-system create secret generic glerp-deadman-ping --from-literal=url="$U" --from-file=token=<(printf %s "$T"); unset U T
```

### 8. Turn it on in production

In Rancher → production → Apps → glerp-monitoring-agent → Edit YAML: upgrade to 1.0.0-rc.11 or later and set `deadManSwitch.enabled: true`. Dev gets the same chart versions with the switch left off (the default). Then, on production:
```bash
kubectl -n cattle-monitoring-system get externalsecret glerp-deadman-ping --request-timeout=10s       # SecretSynced
kubectl -n cattle-monitoring-system get alertmanagerconfig --request-timeout=10s | grep deadman
```
Within about 5 minutes, Logs Explorer shows production's pings (the query in [When the alert comes](#when-the-alert-comes), step 5).

### 9. Who gets the alert, and the alert policy

**Email**, the backstop: Telegram depends on the receiver, which is also what receives the pings, so a broken receiver would stop both. Google sends this email itself. Use a person's Workspace mailbox (the owner's), **not a Google Group**: our Groups accept posts from members only, and the organization doesn't allow outside members or posts, so Google's alert email (from `alerting-noreply@google.com`) is refused without a bounce or a pending message (found in the first test, 2026-12-27).
```bash
gcloud beta monitoring channels create --display-name="GLerp dead-man email" --type=email \
  --channel-labels=email_address=<owner's mailbox>
```

**Telegram.** The same bot and chat production's Alertmanager uses for outages. Take the bot token from production's Vault (`secret/glerp-monitoring/telegram`, property `bot_token`) and the chat ID from the agent's values (`alertmanager.telegram.chatId`). Then, from the `deadman` directory:
```bash
python3 gcp/notify.py setup     # asks for the bot token (hidden) and chat ID
python3 gcp/notify.py test      # the chat gets "🧪 Dead-man switch: test message"
```
`setup` stores both, with a password it generates for Google's webhook, in the secret `deadman-notify` (readable only by the service's account), deploys a revision that reads it, and creates the notification channel "GLerp dead-man Telegram". Nothing secret is printed.

**Production's policy**, sent to both channels:
```bash
CH=$(gcloud beta monitoring channels list --filter='displayName:"GLerp dead-man"' --format='value(name)' | paste -sd, -)
C=prod-pec-cluster
sed -e "s|@CLUSTER@|$C|g" -e "s|@CHANNELS@|$CH|g" gcp/alert-policy.yaml > /tmp/policy-$C.yaml
gcloud monitoring policies create --policy-from-file=/tmp/policy-$C.yaml
```
Check that the policy lists both channels: Monitoring → Alerting → the policy → Notifications.

If the policy already exists with the email channel only, add the Telegram channel: the policy → Edit → Notifications → add "GLerp dead-man Telegram" → Save.

### 10. Team access and Essential Contacts

A Group is right for access (IAM sends no mail); Essential Contacts get mail, so they name a person's mailbox:
```bash
G=<team group address>
for r in roles/monitoring.editor roles/logging.viewer roles/run.viewer; do
  gcloud projects add-iam-policy-binding $P --member="group:$G" --role=$r --condition=None
done
gcloud essential-contacts create --email=<owner's mailbox> --notification-categories=suspension,security,technical --project=$P
```

Then do [Testing it](#testing-it), and record the result in the change task.

## Testing it

On production after setup, and after any change to the receiver, the metric or the policies:

1. In production's Karma (`alerts.greenllama.tech`), clear the `alertname!=DeadManSwitch` filter, then silence `DeadManSwitch` for 30 minutes, with the comment "dead-man test".
2. Within about 20 minutes, the Google alert email arrives, `[GLerp dead-man] prod-pec-cluster has not checked in for 15 minutes`, and the Telegram chat gets `🔴 DOWN Dead-man switch`.
3. Delete the silence. Within about 10 minutes, the "closed" email and `✅ UP` arrive.

Quick checks of the Google side alone: `python3 gcp/tokens.py ping <cluster>` sends one ping as that cluster (`204 (accepted)`), and `python3 gcp/notify.py test` sends one Telegram test message (`200`).

## Changes later

Every change in the Google project is an infrastructure change: give it a PROJ-0034 task, as for the clusters. The audit log records it either way.

### Add a cluster

For example dev, if the GLerp AI services it runs for production sites come under an SLA:
1. `python3 gcp/tokens.py add <cluster.name>`, which deploys a new revision with the new token.
2. [Step 7](#7-put-the-url-and-token-in-the-clusters-vault) for that cluster, and `deadManSwitch.enabled: true` in its agent.
3. Its policy: the commands in [step 9](#9-who-gets-the-alert-and-the-alert-policy) under "Production's policy", with that cluster's name. It gets both channels.
4. [Test it](#testing-it).

### Rotate a token

If a token may have leaked, or once a year (the SOC 2 key-rotation check):
1. Snooze that cluster's policy for 2 hours: until the cluster has the new token, its pings are refused.
2. `python3 gcp/tokens.py add <cluster>`. The old token stops working as soon as the new revision serves, about a minute.
3. [Step 7](#7-put-the-url-and-token-in-the-clusters-vault) with the new token, then force ESO to read it:
   ```bash
   kubectl -n cattle-monitoring-system annotate externalsecret glerp-deadman-ping force-sync="$(date +%s)" --overwrite --request-timeout=10s
   ```
4. Check that pings arrive in Logs Explorer, then end the snooze.

### Telegram settings

Run `python3 gcp/notify.py setup` again when:
- the Telegram bot token changes (rotated or leaked): it's kept in two places, production's Vault for Alertmanager and `deadman-notify` here, so change both;
- the outage chat changes;
- once a year, to rotate the webhook's password (the SOC 2 key-rotation check). Press Enter at both questions to keep the bot and chat.

`setup` writes a new version, deploys a revision that reads it, updates the channel's password, then disables the old version. A dead-man notification sent during the minute this takes may be refused; the email is unaffected. Finish with `python3 gcp/notify.py test`.

### Remove a cluster

1. `deadManSwitch.enabled: false` in its agent (or uninstall it), and `vault kv delete secret/glerp-monitoring/deadman` on its Vault.
2. `python3 gcp/tokens.py remove <cluster>`.
3. Delete its policy: Monitoring → Alerting → the policy → Delete.

### Changing the receiver code

Change and test it in [`deadman/`](../deadman/) (`python3 -m unittest -v`), commit, then in Cloud Shell:
```bash
cd ~/k8-glerp-monitoring && git pull && cd deadman
gcloud run deploy glerp-deadman --source . --region=us-central1
```
The other settings, the secrets included, carry over from the first deploy. Then run `tokens.py ping prod-pec-cluster` and `notify.py test`. To go back to the previous revision:
```bash
gcloud run revisions list --service=glerp-deadman --region=us-central1
gcloud run services update-traffic glerp-deadman --region=us-central1 --to-revisions=<previous revision>=100
```

## Cost

| Part | Use | Cost |
|---|---|---|
| Cloud Run | about 8,600 requests a month (12 an hour), plus a few notifications | within the free tier |
| Cloud Logging | a few MB a month | within the free tier (50 GiB a month) |
| Secret Manager | two secrets, a few versions | within the free tier |
| Cloud Build, Artifact Registry | one build per deploy; one small image | within the free tiers, or cents |
| Cloud Monitoring alert policies | one condition (production) | free now. From no sooner than 1 September 2027: about $0.35 a month per condition, plus a negligible amount for data read. |

So about nothing today, and about $0.35 a month from late 2027. A budget alert of $5 on the project (Billing → Budgets & alerts) catches surprises.

## Security and SOC 2

- **Vendor:** Google Cloud is already an approved vendor (Vertex AI, through Workload Identity Federation). No new vendor; healthchecks.io was considered and not used (a one-person service). The SOC 2 records are kept by the SOC 2 owner; this document is the technical description.
- **No client data:** a ping carries Alertmanager's standard JSON for the `DeadManSwitch` alert (its labels: alert name, cluster name, severity). The receiver reads and discards it. Only the cluster name is logged.
- **A public address, on purpose:** Alertmanager can't present a Google identity. So the service is open to the internet, and each cluster proves itself with its own 256-bit token. The token is sent in a header, compared in constant time, and never logged. Everything else gets 404. At most 2 instances run, so junk traffic costs nothing noticeable.
- **Tokens at rest:** Secret Manager (Google-encrypted), production's Vault, and the Kubernetes Secret ESO makes. Each cluster's token works only for that cluster's name. The token in Vault and the one in Secret Manager are the only copies. Rotate with `tokens.py`.
- **Telegram:** the bot token is also kept in `deadman-notify`, next to production's Vault: change both when it changes ([Telegram settings](#telegram-settings)). Google signs in to `/notify` with HTTP Basic over HTTPS, a 256-bit password generated by `notify.py` (Google shows it obfuscated). Without it, `/notify` answers 401 and sends nothing. The message holds the cluster name, the times and the incident link, never client data. Neither the bot token nor the password is logged.
- **Least privilege:** the service account can read only its two secrets. The team's Group can't read them or deploy.
- **Audit:** Admin Activity audit logs, kept 400 days ([above](#who-can-see-and-change-it)). Changes also go through PROJ-0034.
- **Runtime patching:** Google applies security patches to the service's base image automatically (`--automatic-updates`).

## Limits

- **Up to about 20–25 minutes** from the failure to the email: 15 minutes of no pings, plus Google's 5-minute counting window and alert delay. That fits a safety net. Fast outage alerts still come from the cluster's own alerting while it works.
- **A policy watches only after that cluster's first ping.** Google's absence check needs data to have existed. A cluster that never pings after setup raises nothing, so [test](#testing-it) after setup.
- **The Telegram message depends on the receiver and on Telegram;** the email doesn't. If the receiver is broken or Telegram is down, only the email arrives ([Only one of the two arrived](#only-one-of-the-two-arrived)).
- **A Google outage** of Cloud Run, Logging or Monitoring can cause a false alarm or a missed one. That's rare, and status.cloud.google.com shows it.
- **It watches production only.** A failure inside dev, the management cluster or Harvester alone (its Alertmanager down, say, with the site fine) raises nothing here. Each has its own alerting, and dev also sends the weekly "alerting works" email. Note that the GLerp AI services production sites call run on dev: if they come under an SLA, add dev ([Add a cluster](#add-a-cluster)).
