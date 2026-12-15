---
name: skill-updates
description: Check now which installed Claude Code skills and plugins have a newer version upstream, and show the command that applies each update. Use when the user runs /skill-updates or asks whether their skills or plugins are up to date. Reports only; never updates.
disable-model-invocation: true
allowed-tools: Bash
---

# /skill-updates

Run the check and show its output as it came:

```bash
bash "${CLAUDE_SKILL_DIR}/scripts/skill-updates.sh"
```

No output means every skill and plugin it can check is up to date.

Do not run the update commands it prints. Each one changes the skills or plugins Claude runs, so it is the user's call: offer them, and run one only when the user asks for it.
