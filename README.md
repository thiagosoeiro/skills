# skills

**Claude Code skills for shipping real software with agents, where the result is verified by code rather than taken on the model's word.**

Each skill here does one job end to end and holds the same bar: deterministic checks decide whether the work is done, not the model's own report.

| Skill | What it does |
|---|---|
| [**/autopilot**](plugins/autopilot/skills/autopilot/README.md) | Give it a brief (a PDF, DOCX, Markdown or plain text) and get back reviewed, tested, merged pull requests, one phase at a time. A bash loop runs one fresh Claude Code session per task, re-runs your gates, reviews every phase before its PR, keeps local-only files out of git and survives usage limits and crashes. |
| [**/skill-updates**](plugins/skill-updates/skills/skill-updates/README.md) | Once a day at session start, tells you which installed skills and plugins have a newer version upstream (`npx skills`, uv and pip tools, git clones, tools in its own catalog, and plugin marketplaces without auto-update, private ones included, and auto-updating marketplaces whose updates stopped), with the command that applies each one. It reports and never updates: a skill changes what Claude does, so you decide when. |

## Install

As a Claude Code plugin (recommended):

```text
/plugin marketplace add thiagosoeiro/skills
/plugin install autopilot@thiagosoeiro
/plugin install skill-updates@thiagosoeiro
```

Or copy the skill folder by hand:

```bash
git clone https://github.com/thiagosoeiro/skills
cp -R skills/plugins/autopilot/skills/autopilot ~/.claude/skills/autopilot
```

## Layout

```text
.claude-plugin/marketplace.json      the marketplace: one plugin per skill
plugins/<name>/.claude-plugin/       the plugin manifest
plugins/<name>/skills/<name>/        the skill: SKILL.md, scripts, prompts, tests and its README
automation/                          scheduled jobs of this repository, not shipped with any plugin
GLOSSARY.md                          the words these skills use, defined once
```

## Contributing

Issues and pull requests are welcome. Run the skill's selftest (`bash plugins/<name>/skills/<name>/tests/selftest.sh`) and shellcheck before opening a PR. CI runs both on Ubuntu; macOS is not checked by CI (see [ADR 0001](docs/adr/0001-macos-out-of-ci.md)).

## License

[MIT](LICENSE)
