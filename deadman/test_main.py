"""Tests for the dead-man receiver: python3 -m unittest -v (from this directory)."""

import base64
import json
import os
import subprocess
import sys
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import main

TOKEN = "t" * 40
TOKENS = {"devl-pec-cluster": TOKEN, "prod-pec-cluster": "p" * 40}
BOT = "123456:" + "B" * 35
PASSWORD = "w" * 40
NOTIFY = {"password": PASSWORD, "telegram_bot_token": BOT, "telegram_chat_id": "-1001234567890"}
OPENED = {"version": "1.2", "incident": {
    "incident_id": "0.abc", "state": "open", "started_at": 1798329900, "ended_at": None,
    "policy_name": "GLerp dead-man: prod-pec-cluster stopped checking in",
    "policy_user_labels": {"cluster": "prod-pec-cluster", "app": "glerp-deadman"},
    "condition_name": "No heartbeat from prod-pec-cluster for 15 minutes",
    "url": "https://console.cloud.google.com/monitoring/alerting/incidents/0.abc?project=x",
    "summary": "No data for 15 minutes."}}
CLOSED = {"version": "1.2", "incident": dict(OPENED["incident"], state="closed", ended_at=1798332000)}


def basic(user, password):
    return "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()


class CheckTests(unittest.TestCase):
    def test_valid(self):
        self.assertEqual(main.check(TOKENS, "/ping/devl-pec-cluster", f"Bearer {TOKEN}"), ("devl-pec-cluster", None))

    def test_refused(self):
        wrong = ("devl-pec-cluster", "wrong or missing token")
        self.assertEqual(main.check(TOKENS, "/ping/devl-pec-cluster", "Bearer " + "x" * 40), wrong)
        self.assertEqual(main.check(TOKENS, "/ping/devl-pec-cluster", None), wrong)
        self.assertEqual(main.check(TOKENS, "/ping/devl-pec-cluster", f"Basic {TOKEN}"), wrong)
        self.assertEqual(main.check(TOKENS, "/ping/prod-pec-cluster", f"Bearer {TOKEN}"),  # dev's token
                         ("prod-pec-cluster", "wrong or missing token"))
        self.assertEqual(main.check(TOKENS, "/ping/unknown", f"Bearer {TOKEN}"), ("unknown", "unknown cluster"))
        self.assertEqual(main.check(TOKENS, "/ping/<script>", f"Bearer {TOKEN}"), ("?", "unknown cluster"))
        self.assertEqual(main.check(TOKENS, "/ping/" + "a" * 500, None)[0], "a" * 63)
        self.assertEqual(main.check(TOKENS, "/other/devl-pec-cluster", f"Bearer {TOKEN}"), ("", "not /ping/<cluster>"))
        self.assertEqual(main.check(TOKENS, "/ping/devl-pec-cluster/x", f"Bearer {TOKEN}"), ("", "not /ping/<cluster>"))

    def test_bad_config(self):
        for raw in ('[]', '{"a": "short"}', '{"a": 1}'):
            with self.assertRaises(ValueError):
                main.load_tokens(raw)
        self.assertEqual(main.load_tokens(""), {})


class NotifyTests(unittest.TestCase):
    def test_config(self):
        self.assertIsNone(main.load_notify(""))
        cfg = main.load_notify(json.dumps(NOTIFY))
        self.assertEqual((cfg["telegram_chat_id"], cfg["telegram_api"]), ("-1001234567890", main.TELEGRAM_API))
        self.assertEqual(main.load_notify(json.dumps(dict(NOTIFY, telegram_chat_id=-100123)))["telegram_chat_id"], "-100123")
        for bad in ("nope", "[]", dict(NOTIFY, password="short"), dict(NOTIFY, telegram_bot_token="x"),
                    dict(NOTIFY, telegram_chat_id="chat 1"), {k: v for k, v in NOTIFY.items() if k != "telegram_chat_id"}):
            with self.assertRaises(ValueError):
                main.load_notify(bad if isinstance(bad, str) else json.dumps(bad))

    def test_auth(self):
        cfg = main.load_notify(json.dumps(NOTIFY))
        self.assertIsNone(main.notify_auth(cfg, basic("monitoring", PASSWORD)))
        self.assertEqual(main.notify_auth(cfg, None), "")
        self.assertEqual(main.notify_auth(cfg, f"Bearer {PASSWORD}"), "")
        self.assertEqual(main.notify_auth(cfg, basic("monitoring", "x" * 40)), "wrong notify user or password")
        self.assertEqual(main.notify_auth(cfg, basic("admin", PASSWORD)), "wrong notify user or password")
        self.assertEqual(main.notify_auth(cfg, "Basic !!!"), "unreadable credentials")

    def test_messages(self):
        text, state, cluster = main.message(OPENED)
        self.assertEqual((state, cluster), ("open", "prod-pec-cluster"))
        self.assertTrue(text.startswith("🔴 DOWN <b>Dead-man switch</b>\nCluster: prod-pec-cluster · since "))
        self.assertIn("No heartbeat from prod-pec-cluster for 15 minutes: its other alerts", text)
        self.assertIn('<a href="https://console.cloud.google.com/monitoring/alerting/incidents/0.abc?project=x">', text)
        self.assertTrue(main.message({"incident": dict(OPENED["incident"], renotify=True)})[0].startswith("🔴 STILL DOWN"))
        text, state, _ = main.message(CLOSED)
        self.assertEqual(state, "closed")
        self.assertTrue(text.startswith("✅ UP <b>Dead-man switch</b>\nCluster: prod-pec-cluster · back at "))
        self.assertEqual(main.message({"version": "1.2"})[1], "test")
        self.assertEqual(main.message([])[1], "test")
        # Everything from the payload is escaped; only https links are kept.
        text = main.message({"incident": {"state": "open", "policy_name": "<b>x</b>", "condition_name": "a&b",
                                          "url": "javascript:alert(1)"}})[0]
        self.assertIn("&lt;b&gt;x&lt;/b&gt;", text)
        self.assertIn("a&amp;b", text)
        self.assertNotIn("href", text)


class FakeTelegram(BaseHTTPRequestHandler):
    calls, fail = [], False

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        FakeTelegram.calls.append((self.path, body))
        out = (b'{"ok":false,"error_code":400,"description":"Bad Request: chat not found"}' if FakeTelegram.fail
               else b'{"ok":true,"result":{}}')
        self.send_response(400 if FakeTelegram.fail else 200)
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def log_message(self, *args):
        pass


class ServerTests(unittest.TestCase):
    """Runs the real server on a local port, as Cloud Run would, then checks what it logged."""

    def post(self, path, token=None, data=b'{"status":"firing"}', auth=None, headers=False):
        req = urllib.request.Request(f"http://127.0.0.1:18089{path}", data=data, method="POST")
        if token:
            req.add_header("Authorization", f"Bearer {token}")
        if auth:
            req.add_header("Authorization", auth)
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                return (r.status, r.headers) if headers else r.status
        except urllib.error.HTTPError as e:
            return (e.code, e.headers) if headers else e.code

    def run_server(self, **env):
        env = dict(os.environ, DEADMAN_TOKENS=json.dumps(TOKENS), PORT="18089", **env)
        proc = subprocess.Popen([sys.executable, "main.py"], env=env, stdout=subprocess.PIPE, text=True)
        time.sleep(0.7)
        return proc

    def stop(self, proc):
        proc.terminate()
        return [json.loads(l) for l in proc.communicate(timeout=5)[0].splitlines() if l.strip()]

    def test_notify(self):
        fake = ThreadingHTTPServer(("127.0.0.1", 18090), FakeTelegram)
        threading.Thread(target=fake.serve_forever, daemon=True).start()
        FakeTelegram.calls, FakeTelegram.fail = [], False
        cfg = dict(NOTIFY, telegram_api="http://127.0.0.1:18090")
        proc = self.run_server(DEADMAN_NOTIFY=json.dumps(cfg))
        try:
            # Google's first try carries no credentials and must get the Basic challenge.
            code, hdrs = self.post("/notify", data=json.dumps(OPENED).encode(), headers=True)
            self.assertEqual(code, 401)
            self.assertTrue(hdrs["WWW-Authenticate"].startswith('Basic realm="glerp-deadman"'))
            self.assertEqual(self.post("/notify", data=b"{}", auth=basic("monitoring", "x" * 40)), 401)
            ok = basic("monitoring", PASSWORD)
            self.assertEqual(self.post("/notify", data=json.dumps(OPENED).encode(), auth=ok), 200)
            self.assertEqual(self.post("/notify", data=json.dumps(CLOSED).encode(), auth=ok), 200)
            self.assertEqual(self.post("/notify", data=b"not json", auth=ok), 200)  # test message
            self.assertEqual(self.post("/ping/devl-pec-cluster", TOKEN), 204)  # pings unaffected
            FakeTelegram.fail = True
            self.assertEqual(self.post("/notify", data=json.dumps(OPENED).encode(), auth=ok), 502)
        finally:
            lines = self.stop(proc)
            fake.shutdown()
            fake.server_close()
        self.assertEqual(len(FakeTelegram.calls), 4)
        path, body = FakeTelegram.calls[0]
        self.assertEqual(path, f"/bot{BOT}/sendMessage")
        self.assertEqual((body["chat_id"], body["parse_mode"]), ("-1001234567890", "HTML"))
        self.assertIn("🔴 DOWN", body["text"])
        self.assertIn("✅ UP", FakeTelegram.calls[1][1]["text"])
        self.assertIn("🧪", FakeTelegram.calls[2][1]["text"])
        events = [l["event"] for l in lines]
        self.assertEqual([events.count(e) for e in ("notify", "notify_failed", "rejected", "ping")], [3, 1, 1, 1])
        failed = next(l for l in lines if l["event"] == "notify_failed")
        self.assertEqual((failed["reason"], failed["severity"]), ("Telegram 400: Bad Request: chat not found", "ERROR"))
        self.assertTrue(all(BOT not in json.dumps(l) and PASSWORD not in json.dumps(l) for l in lines))

    def test_bad_notify_config_keeps_pings(self):
        proc = self.run_server(DEADMAN_NOTIFY='{"password": "short"}')
        try:
            self.assertEqual(self.post("/ping/devl-pec-cluster", TOKEN), 204)
            self.assertEqual(self.post("/notify", data=b"{}", auth=basic("monitoring", "short")), 503)
        finally:
            lines = self.stop(proc)
        events = [l["event"] for l in lines]
        self.assertEqual([events.count(e) for e in ("config", "ping", "notify_failed")], [1, 1, 1])

    def test_server_and_logs(self):
        proc = self.run_server()
        try:
            self.assertEqual(self.post("/ping/devl-pec-cluster", TOKEN), 204)
            self.assertEqual(self.post("/ping/devl-pec-cluster", "x" * 40), 404)
            self.assertEqual(self.post("/ping/devl-pec-cluster"), 404)
        finally:
            lines = self.stop(proc)
        # JSON lines only: one start, one ping, two rejections, and never a token.
        events = [l["event"] for l in lines]
        self.assertEqual((events.count("start"), events.count("ping"), events.count("rejected")), (1, 1, 2))
        self.assertTrue(all(TOKEN not in json.dumps(l) for l in lines))
        self.assertEqual(sorted(l["reason"] for l in lines if l["event"] == "rejected"), ["wrong or missing token"] * 2)
        ping = next(l for l in lines if l["event"] == "ping")
        self.assertEqual((ping["cluster"], ping["severity"]), ("devl-pec-cluster", "INFO"))


if __name__ == "__main__":
    unittest.main()
