---
name: skill-updates
description: Check now which installed Claude Code skills and plugins have a newer version upstream, show the command that applies each update, and help make unchecked skills checkable. Use when the user runs /skill-updates or asks whether their skills or plugins are up to date. Reports only; never updates.
disable-model-invocation: true
allowed-tools: Bash, Read, Write, Edit
---

# /skill-updates

## 1. Run the check

```bash
bash "${CLAUDE_SKILL_DIR}/scripts/skill-updates.sh"
```

Show its output exactly as it came. No output means everything it can check is current. The run also refreshes the report the daily hook shows.

**Never run the update commands it prints.** Each one changes the skills or plugins Claude runs, so it is the user's call. Offer them, and run one only when the user asks for that one.

## 2. Make unchecked skills checkable

When the report has skills under **Not checked** with "no update source", offer to find out where each came from. Do it only if the user says yes. For each skill:

1. **Find the facts.** Read its folder: the `SKILL.md` frontmatter, any README, and any file that records a version or a release (for example `.composio-skill-meta.json`). Check whether a CLI with the same or a similar name is installed (`command -v`), and how: uv, pip, npm, Homebrew, or a binary of its own. Look for a command that prints its version. Find where its releases are published: PyPI, npm, or GitHub releases with a tag prefix. Run read-only commands only.
2. **Propose an entry** for `~/.claude/skill-updates.json` (format in `${CLAUDE_SKILL_DIR}/README.md`, section Configuration). Use the shape `current` + `latest` + `update`, or `ignore: true` for a skill the user wrote and keeps by hand. Show the entry and run its `current` and `latest` commands once, so the user sees that both print a version.
3. **Write it only after the user approves that entry.** Merge it into the existing file and keep the other entries. The commands in that file run on every check, so never write one the user has not seen.
4. If the tool would be useful to everyone, say that it could go into the plugin's catalog (`known-tools.json`) through a pull request, and show the declarative entry it would need.

When a skill was copied by hand and the same skill exists in a marketplace or through `npx skills`, also say that reinstalling it that way makes it checkable without any config.

If anything goes wrong, show the error line as it came. Do not retry with other flags.
