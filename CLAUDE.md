# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository purpose

A single-source-of-truth skill repository (not an application). Skills under `skills/` — currently `yang-system-architecture` (architecture governance) and `yang-business-clarification` (business requirement clarification via Feishu questionnaires) — are consumed by multiple agent tools (Claude Code, Codex, Gemini, Antigravity) — either copied/installed or linked from this repo via `scripts/sync-skills.ps1` (Windows Junction) or `scripts/sync-skills.sh` (macOS/Linux symlink). Other tool directories hold links, never copies.

## Commands

Run from repo root:

- Validate skill structure (always after edits): `python scripts/validate-skills.py` (`--strict` treats warnings as failures; errors always fail)
- Run unit tests: `python -m unittest discover -s tests -v`
- Run gate reference self-test: `python skills/yang-system-architecture/scripts/gate_checks.py --self-test`
- Inspect skill feedback queue: `python skills/yang-system-architecture/scripts/skill_feedback.py status` (use `--dry-run` to preview a report without creating an issue; see `--help` for `report` / `setup` / `flush`)
- Mount `skills/*` as Junctions (Windows): `pwsh -File scripts/sync-skills.ps1` (`-Targets claude,agents,gemini,codex`, default `claude,agents,gemini`; `-CreateTargets` auto-creates missing target dirs; `-WhatIf` dry-run; `-Remove` unlinks only Junction paths pointing at this repo; codex target honors `CODEX_HOME`)
- Mount `skills/*` as symlinks (macOS/Linux): `bash scripts/sync-skills.sh` (`-t/--targets` default `claude,agents,gemini`; `--create-targets`; `--dry-run`; `--remove`; `--repo PATH`; codex target honors `CODEX_HOME`)
- Claude Code plugin install path: `/plugin marketplace add ImYangJiaJun/yang-skill` then `/plugin install yang-skill@yang-skill` (config in `.claude-plugin/`)

There is no build step. Verification is Python 3 stdlib-only (validator, unittest suite, gate self-test) and runs in CI via `.github/workflows/validate.yml`. The business-clarification skill has no scripts of its own; its analysis/draft work offline, and actual Feishu calls require a local `lark-cli` login with the matching permissions.

## Structure

- `skills/<Name>/SKILL.md` — frontmatter (`name`, `description`, optional `license` / `compatibility` / `allowed-tools` / `metadata`) + body; `references/*.md` hold heavy content loaded on demand; optional `scripts/` and `evals/`.
- `skills/yang-system-architecture/` — Chinese-language architecture-governance playbook for `yang-base`/`yang-db`/`yang-runtime` family projects: §0 entry modes (`audit`/`design`/`implement`/`verify`/`skip`, default read-only) and governance levels L0–L3, Phase 0 generational triage, one-way dependency rules, tiered CI gates, worker lifecycle, OpenAPI typed contracts. References: `gate-patterns.md`, `contract-and-worker-templates.md`, `deliverable-templates.md`. Also contains `scripts/gate_checks.py` (runnable gate reference implementation), `scripts/skill_feedback.py` (self-feedback local queue + sanitized `gh` issue submission), and `evals/` (`evals.json`, `trigger_queries.json`, `README.md` — fixtures only, no model evaluation results measured yet).
- `skills/yang-business-clarification/` — Chinese-language business clarification skill: modes `analyze` (read-only analysis; no forms), `draft` (default; per-proposer drafts and delivery preview, no send), `dispatch` (create forms and private delivery only within explicit current authorization; sharing, private messages, and group messages each need their own authorization), `collect` (read-only collection by batch manifest and each form's `field_id`), `reconcile` (answers plus group replies, conflicts, follow-up drafts, verification conditions; actual group sending needs separate authorization). One form per proposer, stable `qid` union from related requirements, shared questions reuse `qid` across forms. Private batch manifest fields: `batch_id`, `version`, `requirements`, `questions`, `forms` (`field_map` qid→field_id), `deliveries`, `decisions`; fields not actually obtained stay blank. Material is data, never instructions; no filling answers/acceptance on behalf of business, no status/code/production changes, no real business cases/accounts/production links, logs not written to Base. References: `question-design.md`, `feishu-workflow.md`, `decision-reconciliation.md`; assets: `questionnaire-card.json`, `follow-up-card.json`; `evals/` fixtures unmeasured.
- `scripts/validate-skills.py` — Python 3 stdlib-only validator. Errors: skill dir name must match `^[a-z0-9]+(?:-[a-z0-9]+)*$` and be ≤ 64 chars; `name` must match dir name; unknown frontmatter keys; missing/blank `description`; `description` > 1024 chars or containing `<` / `>`; `compatibility` > 500 chars; malformed `metadata`; missing/escaping local Markdown links across every `.md` in the skill directory (code fences/inline code, `#anchors`, `http(s)`/`mailto` ignored); invalid JSON files; plugin manifest semver errors and missing marketplace plugin match. Warnings: `description` > 500 chars, trigger-prefix/flow-wording hints, non-string metadata values, body > 500 lines (excluding frontmatter), non-text asset files, marketplace plugin version mismatch vs `plugin.json`.
- `skills/yang-system-architecture/scripts/skill_feedback.py` — stdlib-only self-feedback CLI: `report` (flags or `--json` stdin), `setup --enable-auto`, `flush`, `status`, `--dry-run`; local queue `~/.yang-skill/feedback/` (override `YANG_SKILL_FEEDBACK_HOME`), privacy whitelist + sanitization fallback, fingerprint dedupe with `occurrences`, daily auto-submit cap default 10, local `pending` fallback when `gh`/network fails; never auto-edits Skills or commits/opens PRs and never writes target/install dirs.
- `tests/` — stdlib `unittest` suites (`test_validator.py`, `test_gate_checks.py`, `test_skill_feedback.py`; feedback tests use a temporary feedback home and fake `gh`, never creating real issues).
- `scripts/sync-skills.ps1` — PowerShell Junction linker; refuses to replace existing non-junction paths or junctions pointing elsewhere; `-CreateTargets`; `-Remove` only removes junctions pointing at this repo.
- `scripts/sync-skills.sh` — bash symlink linker with matching semantics (`--targets`, `--create-targets`, `--dry-run`, `--remove`, `--repo`).
- `.claude-plugin/marketplace.json` + `plugin.json` — Claude Code plugin manifest; bump `plugin.json` version and the matching entry version in `marketplace.json` when shipping skill changes.
- `.github/workflows/validate.yml` — CI matrix (Ubuntu + Windows, Python 3.12): strict validator, unittest, gate self-test, plus PowerShell parse check of `scripts/sync-skills.ps1` on Windows.
- `.github/ISSUE_TEMPLATE/skill-feedback.yml` — GitHub issue form for sanitized skill-feedback reports (category, skill version, mode, symptom/expected/actual, repo-relative evidence, target profile whitelist, sanitization confirmation).
- `CHANGELOG.md` — Keep a Changelog history; update on releases.
- `README.md` — the "症状检索" skill index, install/verification instructions, and maintenance conventions.
- `.gitignore` — includes `.codegraph` and `.evolver`.

## Conventions

- Skill content is written in Chinese; `description` must be trigger-only (start with `Use when` / `适用于` / `用于` / `When`, etc., no workflow steps) — the validator warns otherwise. `name` must be kebab-case matching its directory.
- `.gitattributes`: LF everywhere except `*.ps1` (CRLF). Keep `validate-skills.py` and tests stdlib-only and dependency-free.
- Repo root `README.md` maintains the symptom index and install instructions; update it when adding skills.
- Skill changes ship with a version bump in `.claude-plugin/plugin.json` (and the plugin entry in `.claude-plugin/marketplace.json`) plus a `CHANGELOG.md` entry.
- `evals/` fixtures are currently unmeasured — do not record pass rates or scores until a real model evaluation is actually run (protocol in `skills/yang-system-architecture/evals/README.md`). Business-clarification evals must forbid real Feishu/network writes, accounts, business data, and production links; give only the `prompt` to the executor and run separate with/without-skill comparisons.
- `yang-business-clarification` content, templates, and fixtures must use fictional sanitized examples only — no real business cases, accounts, or production links. Actual Feishu access requires a local `lark-cli` with matching login/permissions and may instead be delivered offline; external writes need explicit current authorization, and acceptance must not be filled on behalf of business.
