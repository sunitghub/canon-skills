# Learnings

learnings-sweep last run: 12-20-2026 08:00

<!-- canon:learnings:BEGIN -->
| Date | Ticket | Finding | Status |
|---|---|---|---|
| 2026-12-20 | [t-1d4a](.tickets/t-1d4a/learnings.md) | B5 [manual] (Admin list vs mockup) closed partial: the user checked the dark theme only, light theme and the link click n/a; the criterion text was narrowed to what was checked. | UNPROMOTED |
| 2026-12-19 | [t-d4e3](.tickets/t-d4e3/learnings.md) | A Playwright `page.evaluate` that calls `document.querySelector` returns null for an element rendered after the board's report: `waitFor({state:'attached'})` on the locator first, so a missing element times out naming its selector, not a null-node TypeError (WebKit flake, 1 in 4 runs). | UNPROMOTED |
| 2026-12-19 | [t-e69e](.tickets/t-e69e/learnings.md) | A fixture-git env pin has three config channels (`GIT_CONFIG_COUNT/KEY/VALUE`, `GIT_CONFIG_PARAMETERS`, the global file) and each needs its own hostile run and its own mutant; `GIT_CONFIG_NOSYSTEM` is a hermeticity pin no test here can catch (a mutant removing it still passed). | UNPROMOTED |
| 2026-12-18 | [t-b47f](.tickets/t-b47f/learnings.md) | A keyword regex run on every keystroke over unbounded text is quadratic on long hyphenated or single-word input (14 s on 60k characters): cap what it reads, and time the handler inside the page, since a Playwright poll on the result passes on a frozen page once it unfreezes | UNPROMOTED |
| 2026-12-18 | [t-a76d](.tickets/t-a76d/learnings.md) | A guard that compares two `git rev-parse` answers must require a non-empty one: with no tag or no commit both are empty and compare equal, so the hook read "no tag" as "at the tag"; only the evaluator's own scratch repos found it, the builder's fixtures always had both. | UNPROMOTED |
| 2026-12-17 | [t-15e9](.tickets/t-15e9/learnings.md) | A stage switch that types `/model` also rewrites the user's saved default, so the daemon puts it back: probe the live CLI first (the restore did not flip the live session), take the shared lock only after a first at-rest check (a busy session must not hold it), and restore only when the file holds the value it typed | UNPROMOTED |
| 2026-12-17 | [t-525d](.tickets/t-525d/learnings.md) | A read-only gate's ref snapshot refused the close when the user's own Cockpit Scratch session added a `scratch/<n>` worktree mid-gate: a guard must exempt the harness's own side effects by name (C17), and a stored value that steers gates (`checks_tier`, the pin's `tier=`) is validated at every reader, not only at save | UNPROMOTED |
| 2026-12-17 | [t-9f75](.tickets/t-9f75/learnings.md) | An observer-only emitter fails silently when its writer adds a field the schema lacks (emit-errors.log only): the e2e check must read the stored event, not the call's arguments, as t-87bd's spy did. | UNPROMOTED |
| 2026-12-17 | [t-87bd](.tickets/t-87bd/learnings.md) | A gate case runs under `env -i`, so a check that skips itself without `CLAUDECODE` passes vacuously: the case must set it with a fixture config dir, be paired (unshown refused, shown passes) and be revert-proved with the check neutered. | UNPROMOTED |
| 2026-12-16 | [t-2f0b](.tickets/t-2f0b/learnings.md) | A guard held by two overlapping defences stays green when either is reverted: the revert-proof must remove both (the re-run marker's `cksum` check and `pre`'s marker removal). | UNPROMOTED |
<!-- canon:learnings:END -->
