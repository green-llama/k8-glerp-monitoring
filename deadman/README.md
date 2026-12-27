# glerp-deadman

The receiver for the dead-man switch: a Cloud Run service that every cluster's Alertmanager pings
every 5 minutes. Google Cloud Monitoring alerts when a cluster's pings stop, by email and, through
this service's `/notify`, in the GLerp outage Telegram chat.
Everything about it (setup, what the alert means, snoozing, changes): [docs/dead-man-switch.md](../docs/dead-man-switch.md).

| File | What |
|---|---|
| `main.py` | the service: Python standard library only |
| `test_main.py` | its tests: `python3 -m unittest -v` |
| `Procfile`, `requirements.txt` | for Cloud Run's Python buildpack (`gcloud run deploy --source .`) |
| `gcp/log-metric.yaml` | the log-based metric that counts pings per cluster |
| `gcp/alert-policy.yaml` | the alert policy, one per cluster, with the text of the alert email |
| `gcp/tokens.py` | adds, rotates and removes cluster tokens, and sends a test ping |
| `gcp/notify.py` | sets up and rotates the Telegram settings and the webhook channel, and sends a test message |
