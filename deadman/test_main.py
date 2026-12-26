"""Tests for the dead-man receiver: python3 -m unittest -v (from this directory)."""

import json
import os
import subprocess
import sys
import time
import unittest
import urllib.error
import urllib.request

import main

TOKEN = "t" * 40
TOKENS = {"devl-pec-cluster": TOKEN, "prod-pec-cluster": "p" * 40}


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


class ServerTests(unittest.TestCase):
    """Runs the real server on a local port, as Cloud Run would, then checks what it logged."""

    def post(self, path, token=None, data=b'{"status":"firing"}'):
        req = urllib.request.Request(f"http://127.0.0.1:18089{path}", data=data, method="POST")
        if token:
            req.add_header("Authorization", f"Bearer {token}")
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.status
        except urllib.error.HTTPError as e:
            return e.code

    def test_server_and_logs(self):
        env = dict(os.environ, DEADMAN_TOKENS=json.dumps(TOKENS), PORT="18089")
        proc = subprocess.Popen([sys.executable, "main.py"], env=env, stdout=subprocess.PIPE, text=True)
        try:
            time.sleep(0.7)
            self.assertEqual(self.post("/ping/devl-pec-cluster", TOKEN), 204)
            self.assertEqual(self.post("/ping/devl-pec-cluster", "x" * 40), 404)
            self.assertEqual(self.post("/ping/devl-pec-cluster"), 404)
        finally:
            proc.terminate()
            out = proc.communicate(timeout=5)[0]
        # JSON lines only: one start, one ping, two rejections, and never a token.
        lines = [json.loads(l) for l in out.splitlines() if l.strip()]
        events = [l["event"] for l in lines]
        self.assertEqual((events.count("start"), events.count("ping"), events.count("rejected")), (1, 1, 2))
        self.assertTrue(all(TOKEN not in json.dumps(l) for l in lines))
        self.assertEqual(sorted(l["reason"] for l in lines if l["event"] == "rejected"), ["wrong or missing token"] * 2)
        ping = next(l for l in lines if l["event"] == "ping")
        self.assertEqual((ping["cluster"], ping["severity"]), ("devl-pec-cluster", "INFO"))


if __name__ == "__main__":
    unittest.main()
