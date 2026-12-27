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
request logs (which record the URL).

Telegram: Cloud Monitoring's webhook channel calls

    POST /notify          (HTTP Basic: user "monitoring", the password in DEADMAN_NOTIFY)

when a dead-man incident opens or closes, and this sends a short message to the GLerp outage
chat. DEADMAN_NOTIFY is a JSON object {"password", "telegram_bot_token", "telegram_chat_id"}
from Secret Manager (gcp/notify.py writes it). Without it, or if it is invalid, /notify answers
503 and pings still work; the alert email doesn't depend on this service.

Standard library only. See docs/dead-man-switch.md.
"""

import base64
import hmac
import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NOTIFY_USER = "monitoring"
TELEGRAM_API = "https://api.telegram.org"


def load_tokens(raw):
    tokens = json.loads(raw or "{}")
    if not isinstance(tokens, dict) or not all(
        isinstance(k, str) and isinstance(v, str) and len(v) >= 32 for k, v in tokens.items()
    ):
        raise ValueError("DEADMAN_TOKENS must be a JSON object of cluster name to token (32+ characters)")
    return tokens


def load_notify(raw):
    """The Telegram settings, or None when DEADMAN_NOTIFY is unset. ValueError if invalid."""
    if not raw:
        return None
    try:
        cfg = json.loads(raw)
    except json.JSONDecodeError:
        raise ValueError("DEADMAN_NOTIFY is not JSON") from None
    if not isinstance(cfg, dict):
        raise ValueError("DEADMAN_NOTIFY must be a JSON object")
    cfg = {k: str(v) for k, v in cfg.items()}
    if len(cfg.get("password", "")) < 32:
        raise ValueError("DEADMAN_NOTIFY: password must be 32+ characters")
    if not re.fullmatch(r"\d+:[A-Za-z0-9_-]{30,}", cfg.get("telegram_bot_token", "")):
        raise ValueError("DEADMAN_NOTIFY: telegram_bot_token is not a bot token")
    if not re.fullmatch(r"-?\d+|@[A-Za-z0-9_]{5,}", cfg.get("telegram_chat_id", "")):
        raise ValueError("DEADMAN_NOTIFY: telegram_chat_id must be a chat number or @channel")
    cfg.setdefault("telegram_api", TELEGRAM_API)  # tests only: a fake Telegram
    return cfg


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


def notify_auth(cfg, authorization):
    """None if the Basic credentials match, else the reason. "" means none were sent."""
    scheme, _, value = (authorization or "").partition(" ")
    if scheme.lower() != "basic":
        return ""
    try:
        user, _, password = base64.b64decode(value.strip(), validate=True).decode().partition(":")
    except ValueError:
        return "unreadable credentials"
    ok_user = hmac.compare_digest(user.encode(), NOTIFY_USER.encode())
    ok_password = hmac.compare_digest(password.encode(), cfg["password"].encode())
    return None if ok_user and ok_password else "wrong notify user or password"


def utc(epoch):
    try:
        return time.strftime("%H:%M UTC", time.gmtime(int(epoch)))
    except (TypeError, ValueError):
        return "?"


def message(payload):
    """(Telegram HTML text, incident state, cluster) for a Cloud Monitoring webhook payload.

    Uses the incident fields of schema 1.2. A payload without an incident (the console's Test
    Connection) gives a test message."""
    inc = payload.get("incident") if isinstance(payload, dict) else None
    if not isinstance(inc, dict):
        return ("🧪 <b>Dead-man switch</b>: test message. Google Cloud can reach this chat.", "test", "")
    labels = inc.get("policy_user_labels") if isinstance(inc.get("policy_user_labels"), dict) else {}
    cluster = str(labels.get("cluster") or inc.get("policy_name") or "?")[:63]
    state = str(inc.get("state") or "?")
    e = lambda v: html.escape(str(v), quote=True)
    if state == "closed":
        text = (f"✅ UP <b>Dead-man switch</b>\nCluster: {e(cluster)} · back at {utc(inc.get('ended_at'))}\n"
                "Its Alertmanager is checking in again.")
    else:
        head = "🔴 STILL DOWN" if inc.get("renotify") else "🔴 DOWN"
        why = inc.get("condition_name") or "No heartbeat"
        text = (f"{head} <b>Dead-man switch</b>\nCluster: {e(cluster)} · since {utc(inc.get('started_at'))}\n"
                f"{e(why)}: its other alerts may not be reaching you.")
    if str(inc.get("url", "")).startswith("https://"):
        text += f'\n<a href="{e(inc["url"])}">Open in Google Cloud</a>'
    return text, state, cluster


def telegram(cfg, text):
    """None if Telegram accepted the message, else the reason (never contains the bot token)."""
    body = json.dumps({"chat_id": cfg["telegram_chat_id"], "text": text, "parse_mode": "HTML",
                       "disable_web_page_preview": True}).encode()
    req = urllib.request.Request(f"{cfg['telegram_api']}/bot{cfg['telegram_bot_token']}/sendMessage",
                                 data=body, method="POST", headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=6) as r:
            return None if json.load(r).get("ok") else "Telegram answered ok=false"
    except urllib.error.HTTPError as err:
        try:
            reason = f"Telegram {err.code}: {json.load(err).get('description', '')}"
        except (ValueError, AttributeError):
            reason = f"Telegram {err.code}"
    except (urllib.error.URLError, OSError, ValueError) as err:
        reason = f"Telegram unreachable: {type(err).__name__}"
    return reason.replace(cfg["telegram_bot_token"], "<token>")[:300]


class Handler(BaseHTTPRequestHandler):
    tokens = {}
    notify = None

    def _reply(self, code):
        self.send_response(code)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(min(length, 1 << 20)) if length else b""
        if self.path.split("?", 1)[0].rstrip("/") == "/notify":
            return self.notify_post(body)
        cluster, refused = check(self.tokens, self.path, self.headers.get("Authorization"))
        if not refused:
            log("INFO", event="ping", cluster=cluster, message=f"heartbeat from {cluster}")
            self._reply(204)
        else:
            # "claimed" is never a label of the ping metric, so a stranger can't add series.
            log("WARNING", event="rejected", claimed=cluster, reason=refused,
                message=f"ping refused ({refused}) for {cluster or '-'}")
            self._reply(404)

    def notify_post(self, body):
        if not self.notify:
            log("WARNING", event="notify_failed", reason="DEADMAN_NOTIFY not set or invalid",
                message="Telegram notification not sent: DEADMAN_NOTIFY not set or invalid")
            return self._reply(503)
        refused = notify_auth(self.notify, self.headers.get("Authorization"))
        if refused is not None:
            # Google sends no credentials until it is challenged (HTTP Basic, RFC 7617).
            if refused:
                log("WARNING", event="rejected", claimed="notify", reason=refused,
                    message=f"notify refused ({refused})")
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="glerp-deadman", charset="UTF-8"')
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        try:
            payload = json.loads(body or b"{}")
        except ValueError:
            payload = {}
        text, state, cluster = message(payload)
        failed = telegram(self.notify, text)
        if failed:
            log("ERROR", event="notify_failed", state=state, cluster=cluster, reason=failed,
                message=f"Telegram notification for {cluster or 'test'} ({state}) not sent: {failed}")
            return self._reply(502)
        log("INFO", event="notify", state=state, cluster=cluster,
            message=f"Telegram notification sent for {cluster or 'test'} ({state})")
        self._reply(200)

    def do_GET(self):
        self._reply(404)

    def log_message(self, *args):
        pass  # no default access log; Cloud Run writes its own request log


def main():
    Handler.tokens = load_tokens(os.environ.get("DEADMAN_TOKENS"))
    try:
        Handler.notify = load_notify(os.environ.get("DEADMAN_NOTIFY"))
    except ValueError as e:
        # Pings matter more than Telegram: keep serving them, and say so in the log.
        log("ERROR", event="config", message=f"{e}; /notify disabled, pings still served")
    port = int(os.environ.get("PORT", "8080"))
    log("INFO", event="start", message=f"listening on {port} for {sorted(Handler.tokens)}; "
                                       f"Telegram {'on' if Handler.notify else 'off'}")
    ThreadingHTTPServer(("", port), Handler).serve_forever()


if __name__ == "__main__":
    try:
        main()
    except ValueError as e:
        log("ERROR", event="config", message=str(e))
        sys.exit(1)
