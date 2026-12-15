# /skill-updates

**Tells you, once a day when Claude Code starts, which of your installed skills and plugins have a newer version upstream, with the command that applies each one. It never updates anything itself.**

Claude Code updates nothing in `~/.claude/skills`, and leaves auto-update off for third-party plugin marketplaces. Skills installed with `npx skills`, a skill that ships with a CLI tool, a third-party plugin: each goes stale on its own schedule, without a word. This plugin reads where each one came from, asks that source for its current version, and puts what changed in front of you:

```text
skill-updates (2026-12-15):
Updates available:
  - grilling (npx skills, mattpocock/skills): npx skills update -g grilling
  - graphify (uv tool graphifyy 0.9.115 -> 0.9.130): uv tool upgrade graphifyy
  - ponytail@ponytail (5.3.3 -> 5.4.0): claude plugin marketplace update ponytail && claude plugin update ponytail@ponytail
Pinned, not upgraded:
  - browser-use: uv tool browser-use pinned at 1.0.8, 1.0.12 available
Not checked:
  - my-skill: no update source (add it to ~/.claude/skill-updates.json, or reinstall it with an installer that records where it came from)
Check failures:
  - lost@broken: could not read the version published in b/market
```

When everything is up to date it prints nothing.

## Install

```text
/plugin marketplace add thiagosoeiro/skills
/plugin install skill-updates@thiagosoeiro
```

Needs `bash`, `git`, `jq` and `curl`. `gh`, when logged in, raises GitHub's rate limit from 60 to 5000 requests an hour. On Windows, Claude Code runs the hook in Git Bash.

`/skill-updates` runs the check on demand, without waiting for the next day.

## Why it reports and never updates

A skill is instructions Claude follows, often with broad permissions. An update applied in the background changes what Claude does without anyone reading the change. That includes an update from a repository that was compromised. So the plugin only reports. You apply the commands it prints, when you choose to, after reading what changed if you want to.

Your own marketplaces are a different case: you wrote the change. Turning on auto-update for them in `/plugin` > **Marketplaces** takes them off this report.

## What it checks

It reads every skill in `~/.claude/skills` (following symlinks), and every user-scope plugin Claude Code has installed. For each skill it tries these **update sources**, in order, and uses the first that matches:

| Update source | How it is recognized | How it is compared | Command shown |
|---|---|---|---|
| Your config | an entry in `~/.claude/skill-updates.json` with `current` and `latest` | the versions the two commands print | the entry's `update` |
| `npx skills` | an entry in `~/.agents/.skill-lock.json` from a GitHub source | the installed folder hash against the folder's git tree hash on the default branch | `npx skills update -g <skill>` |
| uv tool | a `uv tool` whose package or one of whose commands has the skill's name | installed version against PyPI | `uv tool upgrade <package>` |
| pip package | a pip package with the skill's name | installed version against PyPI | `pip install -U <package>` |
| Plugin marketplace | every installed plugin, unless its marketplace auto-updates | installed version against the version the marketplace publishes on its default branch (the entry, or the plugin's `plugin.json`) | `claude plugin marketplace update ... && claude plugin update ...` |

A skill that matches none of them is listed under **Not checked**, so a new skill never goes stale silently.

A **pin** is respected. When the uv receipt pins a version (`uv tool install tool==1.0.8`), a newer release shows under **Pinned, not upgraded**, with no command.

A marketplace is read from the git clone Claude Code keeps of it in `~/.claude/plugins/marketplaces/`, after a `git fetch` of its default branch. The fetch uses the same git credentials Claude Code installs with, so private and non-GitHub marketplaces work, and it never prompts: a credential that needs a prompt is a check failure. The fetch only moves `FETCH_HEAD`; the checkout Claude Code loads plugins from stays as it is.

A source it cannot reach is reported under **Check failures** and never skipped quietly.

Skipped on purpose:
- `~/.claude/skills/synced/`, which Claude Code syncs from claude.ai itself;
- skills inside a project, which that project versions;
- `~/.agents/skills`, which belongs to other agents;
- disabled plugins;
- plugins from Anthropic's official marketplace, or from any marketplace with auto-update on.

## Configuration

Optional. `~/.claude/skill-updates.json` covers what it cannot recognize on its own, and adjusts what it does:

```json
{
  "skills": {
    "composio-cli": {
      "current": "composio --version",
      "latest": "curl -fsSL 'https://api.github.com/repos/ComposioHQ/composio/releases?per_page=50' | jq -r '[.[] | select(.prerelease | not) | .tag_name | select(startswith(\"@composio/cli@\"))][0]'",
      "update": "composio upgrade"
    },
    "graphify": { "update": "uv tool upgrade graphifyy && graphify install" },
    "scratch": { "ignore": true }
  }
}
```

- `current` and `latest` are shell commands. The first version number each one prints is compared.
- `update` alone keeps the detected source and replaces the command shown. Use it when a tool needs a second step to refresh its skill.
- `ignore` drops the skill from the report.

The commands in this file run on every check, so treat the file as code.

## Limits

- The daily check runs when Claude Code starts and holds the start for a few seconds, once a day. Most of that time goes to starting processes on Git Bash. Later sessions that day reuse the report.
- A marketplace added from claude.ai auto-updates but leaves no trace in the local files, so its plugins are checked like a third-party marketplace's.
- `npx skills` sources are compared on GitHub only; one elsewhere shows under **Not checked**.
- A plugin hosted outside its marketplace's repository is read from GitHub over HTTPS without credentials, so a private one shows under **Check failures**.

## Testing the skill itself

```bash
bash plugins/skill-updates/skills/skill-updates/tests/selftest.sh
```

Fake `gh`, `curl`, `uv` and `pip` answer from fixtures. No network, runs in seconds.
