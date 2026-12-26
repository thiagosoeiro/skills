# Scheduled workflows are triggered by cron-job.org, not by GitHub's cron

GitHub disables `schedule:` in a public repository after 60 days without activity, and this repository can go that long between changes. Its cron also runs hours late. So a scheduled workflow here has only `workflow_dispatch`, and cron-job.org calls it at the times in `automation/cronjobs.json`. A push that changes that file runs `cronjobs-sync.yml`, which applies it.

## Considered options

- **`schedule:` in the workflow:** no secrets, but it stops without a word exactly when nobody is looking at the repository.
- **One central list for all of the owner's repositories:** one copy of the sync script, but one token would reach every repository, and this one's schedule would live elsewhere.

## Consequences

- cron-job.org holds a fine-grained GitHub token with no expiry, limited to this repository and to Actions read/write: it can start and cancel workflows, not change code. The token and the cron-job.org API key live in the repository secrets, which pull requests from forks do not receive.
- The API key belongs to an account other repositories use too. The sync only touches jobs whose title starts with `skills/`.
- A failed or disabled job is reported by e-mail from cron-job.org. Nothing watches cron-job.org itself; the date in the README still shows how old the comparison is.
