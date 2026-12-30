# How-to: from an alert to a GLerp Issue (and a Task)

The steps behind "Open a GLerp Issue for every real problem" in the [alert response standard](alert-response.md). Issues are opened by hand; nothing is created automatically.

**Needs:** the Issue Type **Infrastructure Alert** on greenllama.tech (Support, Issue Type), and `glerpIssue.baseUrl: https://greenllama.tech` in the chart values on each cluster. The Issue Type name must match `glerpIssue.issueType`.

## 1. From the alert

1. In Karma, open the alert and acknowledge it (a silence with a short comment, for example "looking at it").
2. Click the **glerp_issue** link shown on the alert (since glerp-monitoring 3.0.0-rc.18; before, it was in the menu behind the alert's time). greenllama.tech opens a new Issue with:
   - **Issue Type:** Infrastructure Alert
   - **Priority:** from the alert's severity: critical is High, warning is Medium, anything else Low (`glerpIssue.priority`)
   - **Subject:** `[cluster] AlertName site-or-node`, for example `[prod-pec-cluster] GLerpSiteDown beltonparks`
   - **Description:** what the alert knows: its summary and details, the condition (PromQL) and how long it must hold, its labels, and its value at the rule's last evaluation. Written for the person, or LLM, working the Issue: enough to find, isolate and fix the fault.

   Priority, the full Subject and the Description since glerp-monitoring 3.0.0-rc.19 and glerp-monitoring-agent 1.0.0-rc.18. Before, the link set only the Issue Type and a Subject without the cluster or alert name.
3. Below the filled-in text, add what you saw and what you did. Don't paste client data, passwords or tokens.
4. Check the priority and save.

One Issue per problem, not per alert: if several alerts have the same cause, open one Issue and mention the others in it.

## 2. If it needs planned work

- **A change to production, the Rancher management cluster or Harvester:** create a Change Management task (PROJ-0034) with What, Why, Risk, Planned date, Back-out and Check. Put the Issue number in the task. The work waits for the approval comment.
- **Anything else** (a dashboard, a rule threshold, a doc): a task in the relevant project, with the Issue number in it.

Link back: add a comment on the Issue with the task number.

## 3. Closing

Close the Issue when the alert has resolved and the cause is understood or accepted. Say which in the resolution, for example "disk cleaned up, rule threshold unchanged" or "ISP outage, nothing to fix on our side". If the alert was noise, note what was tuned (threshold, `for:` time) so the quarterly noise review can see it.

## Checked

2026-12-30, by the owner, signed in to greenllama.tech: the link's form route (`/app/issue/new?issue_type=Infrastructure+Alert&subject=...`) opened a new Issue with the Issue Type and Subject already filled in.

2026-12-30, by the owner, from Karma: the Subject came out as `[]` plus only the site, node or host. In an annotation, Prometheus's `$labels` holds only the query result's labels, not the rule's own `cluster` label or the alert name. Since glerp-monitoring 3.0.0-rc.19 and agent 1.0.0-rc.18 the chart writes them into each link when it renders the rule.
