# How-to: from an alert to a GLerp Issue (and a Task)

The steps behind "Open a GLerp Issue for every real problem" in the [alert response standard](alert-response.md). Issues are opened by hand; nothing is created automatically.

**Needs:** the Issue Type **Infrastructure Alert** on greenllama.tech (Support, Issue Type), and `glerpIssue.baseUrl: https://greenllama.tech` in the chart values on each cluster. The Issue Type name must match `glerpIssue.issueType`.

## 1. From the alert

1. In Karma, open the alert and acknowledge it (a silence with a short comment, for example "looking at it").
2. Click the **glerp_issue** link shown on the alert (since glerp-monitoring 3.0.0-rc.18; before, it was in the menu behind the alert's time). greenllama.tech opens a new Issue with:
   - **Issue Type:** Infrastructure Alert
   - **Subject:** `[cluster] AlertName site-or-node`, for example `[prod] GLerpSiteDown beltonparks`
3. Fill in the description: what the alert said, what you saw, and what you did. Don't paste client data, passwords or tokens.
4. Set the priority (a site down is High) and save.

One Issue per problem, not per alert: if several alerts have the same cause, open one Issue and mention the others in it.

## 2. If it needs planned work

- **A change to production, the Rancher management cluster or Harvester:** create a Change Management task (PROJ-0034) with What, Why, Risk, Planned date, Back-out and Check. Put the Issue number in the task. The work waits for the approval comment.
- **Anything else** (a dashboard, a rule threshold, a doc): a task in the relevant project, with the Issue number in it.

Link back: add a comment on the Issue with the task number.

## 3. Closing

Close the Issue when the alert has resolved and the cause is understood or accepted. Say which in the resolution, for example "disk cleaned up, rule threshold unchanged" or "ISP outage, nothing to fix on our side". If the alert was noise, note what was tuned (threshold, `for:` time) so the quarterly noise review can see it.

## Checked

2026-12-30, by the owner, signed in to greenllama.tech: the link's form route (`/app/issue/new?issue_type=Infrastructure+Alert&subject=...`) opened a new Issue with the Issue Type and Subject already filled in.
