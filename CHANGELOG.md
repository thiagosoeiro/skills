# Changelog

All notable changes to this repository are recorded here. Versions follow [Semantic Versioning](https://semver.org); each skill is versioned on its own.

## autopilot 0.1.0 — unreleased

- First public version, generalized from a loop proven on a Go + PostgreSQL service.
- Planning session: brief (PDF, DOCX, Markdown, text or inline) → `spec.md` + phased plan, validated by code and sent back to the planner when invalid.
- Task loop with zero-context sessions, independent verification, fix sessions, phase gates, read-only code review before each PR, PR → CI → merge or local merge.
- Local-only paths driven by `.git/info/exclude`: commit guards, session deny rules, integrity hashes, blocked terms (from `CLAUDE.local.md`, `--block-term` and the brief) and `--self-contained`.
- Engineering defaults for the planner: decisions weighed against the brief's stated priorities, one-command Docker environment, HTTP errors as Problem Details (RFC 9457), and an AI-usage document from a template when the brief asks for one.
- Detached runs on Windows (Git Bash), macOS and Linux; budget cap; usage-limit waits; resumable after crashes.
