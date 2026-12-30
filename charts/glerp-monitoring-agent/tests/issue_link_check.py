"""Check the glerp_issue links as Prometheus fills them in (both charts).

  prepare DIR < rendered.yaml   every alert rule, with its annotations, on a test alert with
                                sample labels; writes DIR/rules.yaml and DIR/test.yaml
  (run promtool test rules in DIR; its "got" output is the evaluated alerts, saved to DIR/out.txt)
  check DIR                     each link: Subject "[cluster] AlertName ...", Priority set,
                                Description present, nothing left unfilled
"""
import re, sys, urllib.parse
import yaml

SAMPLE = ('label_replace(label_replace(vector(3725.5), "node", "node-1", "", ""), '
          '"instance", "https://x.test/<a>&b", "", "")')

def prepare(d):
    rules = []
    for doc in yaml.safe_load_all(sys.stdin):
        if not doc or doc.get("kind") != "PrometheusRule":
            continue
        for g in doc["spec"]["groups"]:
            for r in g["rules"]:
                if "alert" in r:
                    rules.append({"alert": r["alert"], "expr": SAMPLE, "labels": r.get("labels", {}),
                                  "annotations": r.get("annotations", {})})
    yaml.safe_dump({"groups": [{"name": "links", "rules": rules}]}, open(d + "/rules.yaml", "w"))
    tests = [{"eval_time": "1m", "alertname": r["alert"], "exp_alerts": []} for r in rules]
    yaml.safe_dump({"rule_files": ["rules.yaml"], "evaluation_interval": "1m",
                    "tests": [{"interval": "1m", "input_series": [], "alert_rule_test": tests}]},
                   open(d + "/test.yaml", "w"))
    print(len(rules), "alert rules")

def check(d):
    rules = yaml.safe_load(open(d + "/rules.yaml"))["groups"][0]["rules"]
    out = open(d + "/out.txt").read()
    links = dict(re.findall(r'alertname="([^"]+)".*?glerp_issue="((?:[^"\\]|\\.)*)"', out, re.S))
    bad = []
    for r in rules:
        u = links.get(r["alert"])
        if u is None:
            bad.append((r["alert"], "no link")); continue
        u = u.encode().decode("unicode_escape")
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(u).query)
        want = "[%s] %s node-1" % (r["labels"].get("cluster", ""), r["alert"])
        if q.get("subject", [""])[0] != want: bad.append((r["alert"], "subject", q.get("subject")))
        if not q.get("priority"): bad.append((r["alert"], "no priority"))
        if "<p><b>Summary:</b>" not in q.get("description", [""])[0]: bad.append((r["alert"], "description"))
        if "{{" in u or "<no value>" in u: bad.append((r["alert"], "unfilled"))
    print(len(links), "links, longest", max(map(len, links.values()), default=0), "characters")
    print("problems:", bad or "none")
    sys.exit(1 if bad else 0)

{"prepare": prepare, "check": check}[sys.argv[1]](sys.argv[2])
