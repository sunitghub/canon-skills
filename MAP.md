# Repo Map

Quick orientation for arriving agents. One line per directory.

| Directory | Purpose |
|---|---|
| `bin/` | npm installer entry point — `install.js` (resolves the target dir, clones/updates canon, runs `skills.sh init`) |
| `docs/` | User-facing documentation — how-it-works, sprint-check, setup, learnings (capture and promote flow), agent-playbook (agentic-app build practices), headless-ci, and the `docs/index.html` landing page |
| `extensions/` | Runtime-specific integrations — Pi agent handoff extension |
| `meta/` | Repo meta-assets — screenshots, demo GIF recorder (`meta/package.json`); gitignored output |
| `posts` | Symlink to the private `canon-content` repo (`~/Developer/canon-content`): `linkedin/`, `product-notes/`, `slides/`, `Reports/`. Not tracked here |
| `PRs/` | Tracking notes for external PR review |
| `scripts/` | Lifecycle shell scripts — `pre-commit-hook-template.sh` (git-native pre-commit hook body), `test.sh` |
| `skills/` | On-demand agent skills — each in `skills/<name>/SKILL.md`; loaded via `skills.sh add` |
| `standards/` | Always-injected agent standards — `efficiency.md` (code/git/token rules; its domain rules are in the on-demand `efficiency-notes.md`), `skill-setup-std.md` |
| `tests/` | Shell + Playwright test suite — `npm test` runs shell suite; `npm run test:ui` runs Playwright |
| `tools/` | CLI tools and the sprint-check app — `tkt`, `sprint`, `skills.sh`, `canon-dev.sh`, `sprint-check-app/` |
