"""GLerp dead-man switch receiver (Google Cloud Run).

Each cluster's Alertmanager POSTs here every 5 minutes:

    POST /ping/<cluster.name>
    Authorization: Bearer <that cluster's token>

A valid ping writes one structured log line ({"event": "ping", "cluster": ...}). A log-based
metric counts those lines per cluster, and a Cloud Monitoring alert policy per cluster fires when
its pings stop for 15 minutes. Anything else gets 404 and a "rejected" log line with the claimed
cluster and the reason.

Tokens: the environment variable DEADMAN_TOKENS, a JSON object {"<cluster.name>": "<token>"},
filled from Secret Manager. The token travels in a header, so it never appears in Cloud Run's
request logs (which record the URL). Standard library only. See docs/dead-man-switch.md.
"""

import hmac
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def load_tokens(raw):
    tokens = json.loads(raw or "{}")
    if not isinstance(tokens, dict) or not all(
        isinstance(k, str) and isinstance(v, str) and len(v) >= 32 for k, v in tokens.items()
    ):
        raise ValueError("DEADMAN_TOKENS must be a JSON object of cluster name to token (32+ characters)")
    return tokens


def log(severity, **fields):
    # Cloud Run turns a JSON line on stdout into a structured log entry (jsonPayload).
    print(json.dumps({"severity": severity, **fields}), flush=True)


def check(tokens, path, authorization):
    """(cluster, None) for a valid ping, else (claimed cluster or "", reason refused)."""
    parts = path.split("?", 1)[0].strip("/").split("/")
    if len(parts) != 2 or parts[0] != "ping":
        return "", "not /ping/<cluster>"
    cluster = parts[1][:63]
    expected = tokens.get(cluster)
    if not expected:
        return (cluster if cluster.replace("-", "").isalnum() else "?"), "unknown cluster"
    scheme, _, token = (authorization or "").partition(" ")
    if scheme.lower() != "bearer" or not hmac.compare_digest(token.strip().encode(), expected.encode()):
        return cluster, "wrong or missing token"
    return cluster, None


class Handler(BaseHTTPRequestHandler):
    tokens = {}

    def _reply(self, code):
        self.send_response(code)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(min(length, 1 << 20))  # Alertmanager's payload; not needed
        cluster, refused = check(self.tokens, self.path, self.headers.get("Authorization"))
        if not refused:
            log("INFO", event="ping", cluster=cluster, message=f"heartbeat from {cluster}")
            self._reply(204)
        else:
            # "claimed" is never a label of the ping metric, so a stranger can't add series.
            log("WARNING", event="rejected", claimed=cluster, reason=refused,
                message=f"ping refused ({refused}) for {cluster or '-'}")
            self._reply(404)

    def do_GET(self):
        self._reply(404)

    def log_message(self, *args):
        pass  # no default access log; Cloud Run writes its own request log


def main():
    Handler.tokens = load_tokens(os.environ.get("DEADMAN_TOKENS"))
    port = int(os.environ.get("PORT", "8080"))
    log("INFO", event="start", message=f"listening on {port} for {sorted(Handler.tokens)}")
    ThreadingHTTPServer(("", port), Handler).serve_forever()


if __name__ == "__main__":
    try:
        main()
    except ValueError as e:
        log("ERROR", event="config", message=str(e))
        sys.exit(1)
