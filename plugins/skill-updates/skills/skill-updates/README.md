# /skill-updates

**Tells you, when Claude Code starts, which of your installed skills and plugins have a newer version upstream, with the command that applies each one. It never updates anything itself.**

Claude Code updates nothing in `~/.claude/skills`, and leaves auto-update off for third-party plugin marketplaces. A skill installed with `npx skills`, a skill that ships with a CLI tool, a third-party plugin: each goes stale on its own schedule, without a word. This plugin works out where each one came from, asks that source for its latest version, and puts what changed in front of you:

```text
skill-updates (2026-12-15):
Updates available:
  - composio-cli (0.6.4 -> 0.6.7): composio upgrade
  - grilling (npx skills, mattpocock/skills): npx skills update -g grilling
  - graphify (uv tool graphifyy 0.9.115 -> 0.9.130): uv tool upgrade graphifyy && graphify install
  - ponytail@ponytail (5.3.3 -> 5.4.0): claude plugin marketplace update ponytail && claude plugin update ponytail@ponytail
Pinned, not upgraded:
  - browser-use: uv tool browser-use 1.0.8 is pinned by "==1.0.8", 1.0.12 available
Not checked:
  - my-skill: no update source (add it to ~/.claude/skill-updates.json, or reinstall it with an installer that records where it came from)
Check failures:
  - lost@broken: could not fetch its marketplace broken (network, or git credentials that need a prompt)
```

When everything is current it prints nothing.

## Install

```text
/plugin marketplace add thiagosoeiro/skills
/plugin install skill-updates@thiagosoeiro
```

That is all. There is nothing to configure: tools it knows are in its own catalog, and the report tells you when something needs your attention.

Needs `bash`, `git`, `jq` and `curl`. When `gh` is logged in, GitHub's rate limit goes from 60 to 5000 requests an hour. On Windows, Claude Code runs the hook in Git Bash. Without `jq`, the hook says so at session start instead of failing silently.

`/skill-updates` runs the check on demand. For skills it cannot check, it can also work out where they came from and propose a config entry, which it writes only after you approve it.

## Why it reports and never updates

A skill is instructions Claude follows, often with broad permissions. An update applied in the background changes what Claude does without anyone reading the change. That includes an update from a repository that was compromised. So the plugin only reports. You apply the commands it prints when you choose to, after reading what changed if you want to.

For the same reason, its catalog of known tools is declarative and ships inside the plugin. It is never downloaded at check time, and it never holds a shell command that runs.

The report also reaches Claude (see [Where the report appears](#where-the-report-appears)), and its versions come from registries and repositories nobody here controls. So a version is accepted only as a plain version string: letters, digits and `. + - _`, up to 40 characters. Anything else, such as a release tag carrying text meant for Claude, becomes a check failure and its text is dropped. Control characters, such as terminal escapes, are removed from the whole report. The commands in the report are built only from local data: the catalog, your config and the names of what is installed.

## What it checks

It reads every skill in `~/.claude/skills` (following symlinks) and every user-scope plugin Claude Code has installed. For each skill it tries these **update sources** in order, and uses the first that matches:

| Update source | How it is recognized | How it is compared | Command shown |
|---|---|---|---|
| Your config | an entry in `~/.claude/skill-updates.json` with `current` and `latest` | the versions the two commands print | the entry's `update` |
| The catalog | the skill is listed in the plugin's `known-tools.json` with `current` and `latest` | the version in a file of the skill, or printed by the tool, against PyPI, npm or the latest stable GitHub release | the catalog's `update` |
| `npx skills` | an entry in `~/.agents/.skill-lock.json` from a GitHub source | the installed folder hash against the folder's git tree hash on the default branch | `npx skills update -g <skill>` |
| uv tool | a `uv tool` whose package, or one of whose commands, has the skill's name | installed version against PyPI | `uv tool upgrade <package>`, plus the tool's step that rewrites its skill |
| pip package | a pip package with the skill's name (case-insensitive) | installed version against PyPI | `pip install -U <package>`, plus the same step |
| git clone | the skill folder is its own git clone, or sits inside one | commits on the remote's default branch that touch the skill | `git -C <clone> pull` |

Plugins are compared with the version their marketplace publishes, unless the marketplace auto-updates:

| Plugin publishes | Compared with |
|---|---|
| a `version` in the marketplace entry | the installed version |
| no version in the entry | the `version` in the plugin's own `plugin.json`, in the marketplace or in another GitHub repository |
| no version at all | commits that touched the plugin's folder since the installed commit (Claude Code versions such plugins by commit) |

A marketplace that auto-updates is trusted to keep its plugins current, but its updates can fail without a word: when git needs to prompt, Claude Code keeps the last checkout. So the check reads when Claude Code last updated it (`lastUpdated` in `~/.claude/plugins/known_marketplaces.json`, which moves on every successful update, even one that found nothing new). Over 7 days old, and older than the previous check, so Claude Code ran since and did not update it, it is a stalled auto-update and shows under **Check failures** with the command that shows why. The first session after days away does not count: its own auto-update may still be running.

The marketplace is read from the git clone Claude Code keeps of it in `~/.claude/plugins/marketplaces/`, after a `git fetch` of its default branch (or of the `ref` it was added with). The fetch uses the same git credentials Claude Code installs with, so private and non-GitHub marketplaces work. It never prompts: a credential that would need a prompt becomes a check failure. The fetch only moves `FETCH_HEAD`; the checkout Claude Code loads plugins from stays as it is.

The report has four sections:
- **Updates available**: each with its command.
- **Pinned, not upgraded**: a version the installer fixed, such as uv's `==1.0.8` or `<2`. It is shown with the newer release and no command.
- **Not checked**: skills with no update source, plugins whose marketplace has no git clone or was removed, broken links in `~/.claude/skills`. So a new skill never goes stale silently.
- **Check failures**: whatever could not be read, each with its reason.

Skipped on purpose:
- `~/.claude/skills/synced/`, which Claude Code syncs from claude.ai itself;
- skills inside a project, which that project versions;
- `~/.agents/skills`, which belongs to other agents;
- disabled plugins and project-scope installs;
- the versions of plugins from Anthropic's official marketplace, and from any marketplace with auto-update on; only that their auto-update still runs is checked.

## When it checks

The hook runs when Claude Code starts. It checks again when:
- the day changed since the last check;
- something installed changed since then, such as a skill folder, the `npx skills` lock, the installed plugins, the marketplaces, your settings or config, or a uv tool. So an update you applied leaves the report at the next session;
- the last check could not reach a source, and an hour has passed.

Otherwise it shows the last report, which costs a fraction of a second.

A check has a 40-second budget, under the hook's 60-second limit. When the budget runs out, what is left is reported as incomplete and checked within the hour. Two sessions that start together do not both check: one takes a lock, and the other shows the last report. A lock left by a session that died is taken over after two minutes. Without network, the report says so in one line and tries again within the hour. When GitHub's rate limit is spent, it says when the limit resets. A corrupt or old-format JSON file is reported, and everything else is still checked. If the cache folder cannot be written, the check runs without a cache.

## Where the report appears

The hook hands the same report over twice:
- as a message on your screen at session start;
- as context for Claude, with a note to mention it briefly in its first reply, in your language, and never to run the commands unless you ask.

Some interfaces that run Claude Code, such as Orca's chat, drop the on-screen message of a hook that succeeded. The second copy reaches you there through Claude's first reply. In a terminal you see both. When there is nothing to report, neither is sent, so a session with everything current costs no context.

## Configuration

Optional, for what neither the catalog nor the installers reveal. `~/.claude/skill-updates.json`:

```json
{
  "skills": {
    "my-tool": {
      "current": "my-tool --version",
      "latest": "curl -fsSL https://example.com/my-tool/latest.txt",
      "update": "my-tool self-update"
    },
    "other-tool": { "refresh": "other-tool install-skill" },
    "pipskill": { "update": "pipx upgrade pipskill" },
    "scratch": { "ignore": true }
  }
}
```

- `current` and `latest` are shell commands. The first version number each one prints is compared.
- `refresh` is the step that rewrites a tool's skill. It is shown after the installer's own update command.
- `update` replaces the whole command shown. The source is still detected as usual.
- `ignore` drops the skill from the report. Use it for a skill you wrote and keep by hand.

The commands in this file run on every check, so treat the file as code. `/skill-updates` can write entries for you, each one only after you approve it.

## Catalog

`known-tools.json` lists tools that install their own skill, so nobody has to configure them. Entries are declarative:

```json
{
  "skills": ["composio-cli"],
  "current": { "command": ["composio", "--version"] },
  "latest": { "github-release": "ComposioHQ/composio", "tag-prefix": "@composio/cli@" },
  "update": "composio upgrade"
}
```

- `current` is the tool's own version command, given as a list of arguments, which runs without a shell. It is never a file in the skill: an installer can stop writing that file and leave the old one behind, and the check would then show a false update forever.
- `latest` names one registry: `pypi`, `npm`, or `github-release`, optionally with a `tag-prefix`. Drafts and pre-releases are skipped.
- `update` and `refresh` are only shown, never run.
- A tool already found through uv or pip needs only `refresh`, the step that rewrites its skill (`graphify install`, `browser-use skill install`).

The catalog updates with the plugin. To add a tool, open a pull request with its entry. The selftest checks the catalog's shape, not the real tools.

When a tool changes how it reports its version, its entry stops working on every machine until a plugin version with the entry fixed is installed. The failure says which case it is: the command is not on the PATH the check runs with, or it ran and printed no version, which means the catalog may be outdated. Until the fix ships, set `current` and `latest` for that skill in `~/.claude/skill-updates.json`, which is read before the catalog.

## Keep new skills checkable

When you install a skill, prefer an installer that records where it came from: a plugin marketplace (`/plugin install`), `npx skills add`, or the tool's own command that installs its skill. A folder copied by hand has no update source. It shows under **Not checked** until you reinstall it one of those ways, or describe it in the config.

## Limits

- The first check of the day holds Claude Code's start for a few seconds: 5 to 10 on Windows, where starting each process is slow. Every other start reads the last report.
- A marketplace added from claude.ai auto-updates but leaves no trace in the local files, so its plugins are checked like a third-party marketplace's.
- `npx skills` sources are compared on GitHub only. One from elsewhere shows under **Not checked**.
- A plugin whose code lives outside its marketplace's repository is read from GitHub over HTTPS without credentials, so a private one shows under **Check failures**.
- When uv or pip upgrades a tool that is not in the catalog, the command comes with a reminder to re-run the tool's own skill install. The plugin cannot know that command.
- Version order follows semantic versioning, with PEP 440 pre-releases sorted before their release. Post-releases (`1.0.post1`) are compared as pre-releases. A PEP 440 epoch (`1!2.0`) is outside the accepted characters and shows under **Check failures**.
- The plugin reports its own updates like any other plugin's. A version that broke the check itself could not report the fix: if the report stops appearing, update it by hand with `claude plugin marketplace update thiagosoeiro && claude plugin update skill-updates@thiagosoeiro`.

## Testing the skill itself

```bash
bash plugins/skill-updates/skills/skill-updates/tests/selftest.sh
```

About 90 checks with fake `gh`, `curl`, `uv` and `pip` answering from fixtures, and marketplaces that are real git clones. The fake home has a space in its path. No network. It takes under a minute on Linux and about three on Windows.
