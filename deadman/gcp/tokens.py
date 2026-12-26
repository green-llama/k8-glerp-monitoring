#!/usr/bin/env python3
"""Manage the dead-man switch's per-cluster tokens (docs/dead-man-switch.md).

Run in Cloud Shell (or anywhere gcloud is signed in), with the dead-man project selected
(gcloud config set project <project>):

    python3 tokens.py add <cluster.name>      new token for a cluster; also rotates an existing one
    python3 tokens.py remove <cluster.name>   the cluster's pings are refused from then on
    python3 tokens.py list                    cluster names only
    python3 tokens.py ping <cluster.name>     send one test ping, as that cluster's Alertmanager would

The tokens are one JSON object in the Secret Manager secret deadman-tokens. add and remove write
a new version of it, point the Cloud Run service at that version (a new revision), and disable
the version before, so an old token stops working once the new revision serves. add prints the
ping URL and token once, for that cluster's Vault; nothing else prints a token.

Environment: DEADMAN_REGION (default us-central1), DEADMAN_SERVICE (glerp-deadman),
DEADMAN_SECRET (deadman-tokens).
"""

import json
import os
import re
import secrets
import subprocess
import sys
import urllib.error
import urllib.request

REGION = os.environ.get("DEADMAN_REGION", "us-central1")
SERVICE = os.environ.get("DEADMAN_SERVICE", "glerp-deadman")
SECRET = os.environ.get("DEADMAN_SECRET", "deadman-tokens")
NAME = re.compile(r"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")


def gcloud(*args, data=None):
    r = subprocess.run(["gcloud", *args], input=data, capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"gcloud {' '.join(args[:3])} failed:\n{r.stderr.strip()}")
    return r.stdout.strip()


def current():
    """(version number, tokens) of the secret's newest enabled version."""
    version = gcloud("secrets", "versions", "list", SECRET, "--filter=state=ENABLED",
                     "--sort-by=~createTime", "--limit=1", "--format=value(name)")
    if not version:
        return None, {}
    version = version.rsplit("/", 1)[-1]
    return version, json.loads(gcloud("secrets", "versions", "access", version, f"--secret={SECRET}"))


def publish(old_version, tokens):
    new = gcloud("secrets", "versions", "add", SECRET, "--data-file=-", "--format=value(name)",
                 data=json.dumps(tokens, sort_keys=True)).rsplit("/", 1)[-1]
    print(f"Secret {SECRET}: version {new} written. Deploying a revision that reads it...")
    gcloud("run", "services", "update", SERVICE, f"--region={REGION}",
           f"--update-secrets=DEADMAN_TOKENS={SECRET}:{new}", "--quiet")
    if old_version:
        gcloud("secrets", "versions", "disable", old_version, f"--secret={SECRET}", "--quiet")
        print(f"Revision serving. Version {old_version} disabled, so its tokens no longer work.")


def url():
    return gcloud("run", "services", "describe", SERVICE, f"--region={REGION}", "--format=value(status.url)")


def main(argv):
    if len(argv) < 1 or argv[0] not in ("add", "remove", "list", "ping") or (argv[0] != "list") != (len(argv) == 2):
        sys.exit(__doc__)
    action, cluster = argv[0], (argv[1] if len(argv) == 2 else None)
    if cluster and not NAME.match(cluster):
        sys.exit(f"{cluster!r} is not a cluster name: lower-case letters, digits and dashes")
    version, tokens = current()

    if action == "list":
        print("\n".join(sorted(tokens)) or "(no clusters)")
    elif action == "add":
        rotating = cluster in tokens
        tokens[cluster] = secrets.token_urlsafe(32)
        publish(version, tokens)
        print(f"\n{'Rotated' if rotating else 'Added'} {cluster}. Put these in {cluster}'s Vault "
              f"(docs/dead-man-switch.md, step 7), then clear this screen:\n")
        print(f"  url:   {url()}/ping/{cluster}")
        print(f"  token: {tokens[cluster]}\n")
        if rotating:
            print(f"Until that cluster's Vault has the new token and ESO syncs it (up to an hour, or "
                  f"force-sync), {cluster}'s pings are refused and its alert will open.")
    elif action == "remove":
        if cluster not in tokens:
            sys.exit(f"{cluster} has no token")
        del tokens[cluster]
        publish(version, tokens)
        print(f"Removed {cluster}. Delete or disable its alert policy too (docs/dead-man-switch.md).")
    elif action == "ping":
        if cluster not in tokens:
            sys.exit(f"{cluster} has no token")
        req = urllib.request.Request(f"{url()}/ping/{cluster}", data=b"{}", method="POST",
                                     headers={"Authorization": f"Bearer {tokens[cluster]}"})
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                code = r.status
        except urllib.error.HTTPError as e:
            code = e.code
        print(f"{cluster}: {code} ({'accepted' if code == 204 else 'refused'})")
        return 0 if code == 204 else 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
