// Applies automation/cronjobs.json to cron-job.org (ADR 0002). Each job calls the workflow_dispatch of one workflow
// of this repository. It only touches jobs whose title starts with titlePrefix: creates what is missing, updates what
// exists (always, because the API does not return the token to compare) and deletes what left the list. Runs in
// Actions (.github/workflows/cronjobs-sync.yml) with the secrets CRONJOB_ORG_API_KEY and DISPATCH_PAT.
// DRY_RUN=1 only prints the plan.
import { readFileSync } from "node:fs";

const cfg = JSON.parse(readFileSync(new URL("./cronjobs.json", import.meta.url), "utf8"));
const KEY = process.env.CRONJOB_ORG_API_KEY;
const PAT = process.env.DISPATCH_PAT;
const DRY = process.env.DRY_RUN === "1";
if (!KEY || (!PAT && !DRY)) {
  console.error("::error::Missing secret CRONJOB_ORG_API_KEY and/or DISPATCH_PAT (repository Settings > Secrets).");
  process.exit(1);
}

const API = "https://api.cron-job.org";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function api(method, path, body, attempt = 1) {
  await sleep(1100); // the API allows about one request per second
  const res = await fetch(API + path, {
    method,
    headers: { Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  // the API also limits how many jobs are created per minute
  if (res.status === 429 && attempt < 6) {
    console.log(`  429 on ${method} ${path}, trying again in ${15 * attempt} s`);
    await sleep(15000 * attempt);
    return api(method, path, body, attempt + 1);
  }
  if (!res.ok) throw new Error(`${method} ${path}: HTTP ${res.status} ${text.slice(0, 300)}`);
  return text ? JSON.parse(text) : {};
}

function jobBody(j) {
  return {
    title: cfg.titlePrefix + j.workflow.replace(/\.ya?ml$/, ""),
    url: `https://api.github.com/repos/${cfg.repo}/actions/workflows/${j.workflow}/dispatches`,
    enabled: true,
    saveResponses: true,
    requestMethod: 1, // POST
    requestTimeout: 30,
    schedule: {
      timezone: cfg.timezone, expiresAt: 0, hours: j.hours, minutes: j.minutes,
      mdays: j.mdays ?? [-1], months: j.months ?? [-1], wdays: j.wdays,
    },
    extendedData: {
      headers: {
        Authorization: `Bearer ${PAT ?? "DRY_RUN"}`,
        Accept: "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "cron-job.org-dispatch",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ ref: cfg.ref }),
    },
    notification: { onFailure: true, onSuccess: false, onDisable: true },
  };
}

const { jobs: existing = [] } = await api("GET", "/jobs");
const mine = existing.filter((e) => e.title?.startsWith(cfg.titlePrefix));
const wanted = cfg.jobs.map(jobBody);
let errors = 0;
for (const w of wanted) {
  const cur = mine.find((e) => e.title === w.title);
  const s = w.schedule;
  const when = `${s.hours.join(",")}h${s.minutes.join(",")} mdays=${s.mdays.join(",")} months=${s.months.join(",")} wdays=${s.wdays.join(",")}`;
  try {
    if (cur) {
      console.log(`update ${w.title} (${cur.jobId}) ${when}`);
      if (!DRY) await api("PATCH", `/jobs/${cur.jobId}`, { job: w });
    } else {
      console.log(`create ${w.title} ${when}`);
      if (!DRY) await api("PUT", "/jobs", { job: w });
    }
  } catch (e) { errors++; console.error(`::error::${w.title}: ${e.message}`); }
}
for (const e of mine.filter((e) => !wanted.some((w) => w.title === e.title))) {
  console.log(`delete ${e.title} (${e.jobId}), no longer in cronjobs.json`);
  try { if (!DRY) await api("DELETE", `/jobs/${e.jobId}`); } catch (err) { errors++; console.error(`::error::${e.title}: ${err.message}`); }
}
console.log(`${wanted.length} jobs in the list, ${mine.length} already on cron-job.org${DRY ? " (DRY_RUN, nothing applied)" : ""}`);
if (errors) process.exit(1);
