# Learnings

learnings-sweep last run: 12-16-2026 21:57

<!-- canon:learnings:BEGIN -->
| Date | Ticket | Finding | Status |
|---|---|---|---|
| 2026-12-17 | [t-87bd](.tickets/t-87bd/learnings.md) | A gate case runs under `env -i`, so a check that skips itself without `CLAUDECODE` passes vacuously: the case must set it with a fixture config dir, be paired (unshown refused, shown passes) and be revert-proved with the check neutered. | UNPROMOTED |
| 2026-12-16 | [t-2f0b](.tickets/t-2f0b/learnings.md) | A guard held by two overlapping defences stays green when either is reverted: the revert-proof must remove both (the re-run marker's `cksum` check and `pre`'s marker removal). | UNPROMOTED |
<!-- canon:learnings:END -->
