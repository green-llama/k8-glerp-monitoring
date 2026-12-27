#!/usr/bin/env python3
"""Set up the dead-man switch's Telegram messages (docs/dead-man-switch.md, step 9).

Run in Cloud Shell from the deadman directory (or anywhere gcloud is signed in), with the
dead-man project selected:

    python3 gcp/notify.py setup    first time, and to rotate the password or change the bot or chat
    python3 gcp/notify.py test     send one test message to the Telegram chat through the service

setup asks for the Telegram bot token (hidden) and chat ID of the GLerp outage chat; press Enter
to keep the current ones. It generates a new password for Cloud Monitoring's webhook, writes all
three to the Secret Manager secret deadman-notify (created on first run, readable only by the
service's account), points the Cloud Run service at that version, creates or updates the
notification channel "GLerp dead-man Telegram" (webhook with HTTP Basic, URL <service>/notify),
then disables the old version. Nothing is printed or written to disk except a temporary
channel file, readable only by you, that is deleted at once.

Environment: DEADMAN_REGION (default us-central1), DEADMAN_SERVICE (glerp-deadman),
DEADMAN_NOTIFY_SECRET (deadman-notify).
"""

import base64
import getpass
import json
import os
import secrets
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from main import NOTIFY_USER, load_notify  # noqa: E402  the service's own validation

REGION = os.environ.get("DEADMAN_REGION", "us-central1")
SERVICE = os.environ.get("DEADMAN_SERVICE", "glerp-deadman")
SECRET = os.environ.get("DEADMAN_NOTIFY_SECRET", "deadman-notify")
CHANNEL = "GLerp dead-man Telegram"


def gcloud(*args, data=None, check=True):
    r = subprocess.run(["gcloud", *args], input=data, capture_output=True, text=True)
    if r.returncode and check:
        sys.exit(f"gcloud {' '.join(args[:3])} failed:\n{r.stderr.strip()}")
    return r.stdout.strip() if not r.returncode else None


def service(field):
    return gcloud("run", "services", "describe", SERVICE, f"--region={REGION}", f"--format=value({field})")


def current():
    """(version number, settings) of the secret's newest enabled version; (None, {}) if none."""
    if gcloud("secrets", "describe", SECRET, "--format=value(name)", check=False) is None:
        return None, {}
    version = gcloud("secrets", "versions", "list", SECRET, "--filter=state=ENABLED",
                     "--sort-by=~createTime", "--limit=1", "--format=value(name)")
    if not version:
        return None, {}
    version = version.rsplit("/", 1)[-1]
    return version, json.loads(gcloud("secrets", "versions", "access", version, f"--secret={SECRET}"))


def channel_file(labels):
    fd, path = tempfile.mkstemp(suffix=".json")  # mode 0600
    with os.fdopen(fd, "w") as f:
        json.dump({"type": "webhook_basicauth", "displayName": CHANNEL, "labels": labels}, f)
    return path


def setup():
    url = service("status.url")
    if not url:
        sys.exit(f"Cloud Run service {SERVICE} not found in {REGION}; deploy it first (step 4)")
    version, cfg = current()
    bot = getpass.getpass("Telegram bot token" + (" (Enter keeps the current one)" if cfg else "") + ": ").strip()
    chat = input("Telegram chat ID" + (f" (Enter keeps {cfg['telegram_chat_id']})" if cfg else "") + ": ").strip()
    new = {"password": secrets.token_urlsafe(32),
           "telegram_bot_token": bot or cfg.get("telegram_bot_token", ""),
           "telegram_chat_id": chat or cfg.get("telegram_chat_id", "")}
    try:
        load_notify(json.dumps(new))
    except ValueError as e:
        sys.exit(str(e).replace("DEADMAN_NOTIFY: ", ""))

    if version is None and gcloud("secrets", "describe", SECRET, "--format=value(name)", check=False) is None:
        account = service("spec.template.spec.serviceAccountName")
        gcloud("secrets", "create", SECRET, "--replication-policy=automatic", "--quiet")
        gcloud("secrets", "add-iam-policy-binding", SECRET, f"--member=serviceAccount:{account}",
               "--role=roles/secretmanager.secretAccessor", "--condition=None", "--quiet")
        print(f"Secret {SECRET} created; only {account} can read it.")
    n = gcloud("secrets", "versions", "add", SECRET, "--data-file=-", "--format=value(name)",
               data=json.dumps(new, sort_keys=True)).rsplit("/", 1)[-1]
    print(f"Secret {SECRET}: version {n} written. Deploying a revision that reads it...")
    gcloud("run", "services", "update", SERVICE, f"--region={REGION}",
           f"--update-secrets=DEADMAN_NOTIFY={SECRET}:{n}", "--quiet")

    path = channel_file({"url": f"{url}/notify", "username": NOTIFY_USER, "password": new["password"]})
    try:
        name = gcloud("beta", "monitoring", "channels", "list", f"--filter=displayName=\"{CHANNEL}\"",
                      "--format=value(name)").split("\n")[0]
        if name:
            gcloud("beta", "monitoring", "channels", "update", name, f"--channel-content-from-file={path}", "--quiet")
            print(f"Channel \"{CHANNEL}\" updated with the new password.")
        else:
            name = gcloud("beta", "monitoring", "channels", "create", f"--channel-content-from-file={path}",
                          "--format=value(name)")
            print(f"Channel \"{CHANNEL}\" created.")
    finally:
        os.remove(path)
    if version:
        gcloud("secrets", "versions", "disable", version, f"--secret={SECRET}", "--quiet")
        print(f"Version {version} disabled.")
    print(f"\nChannel: {name}\nAdd it to each dead-man policy (step 9), then: python3 gcp/notify.py test")
    return 0


def test():
    _, cfg = current()
    if not cfg:
        sys.exit(f"No {SECRET} yet: run setup first")
    auth = base64.b64encode(f"{NOTIFY_USER}:{cfg['password']}".encode()).decode()
    req = urllib.request.Request(f"{service('status.url')}/notify", data=b'{"version": "test"}', method="POST",
                                 headers={"Authorization": f"Basic {auth}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            code = r.status
    except urllib.error.HTTPError as e:
        code = e.code
    hint = {200: "sent; check the Telegram chat", 401: "password refused: the revision may still be starting",
            502: "Telegram refused it: see the service's notify_failed log line",
            503: "the service has no valid DEADMAN_NOTIFY: see its config log line"}
    print(f"{code}: {hint.get(code, 'unexpected')}")
    return 0 if code == 200 else 1


if __name__ == "__main__":
    if sys.argv[1:] == ["setup"]:
        sys.exit(setup())
    if sys.argv[1:] == ["test"]:
        sys.exit(test())
    sys.exit(__doc__)
