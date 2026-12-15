// t-4bbd: the pure ticket-kind facts both the board's New Ticket dialog and the desktop window's New task composer use.
// No imports and no DOM: the Cockpit shell can load it without pulling in the board (board-core/board-helpers re-export it).
export const TICKET_TYPES = ['feature', 'task', 'bug', 'chore', 'epic'];

export function detectTicketType(title) {
  const t = title.toLowerCase();
  if (/\b(fix|bug|error|crash|broken|regression|failing|cannot|can'?t)\b/.test(t))
    return { type: 'bug',     reason: 'looks like a bug fix' };
  if (/\b(epic|initiative|milestone|programme|program)\b/.test(t))
    return { type: 'epic',    reason: 'looks like an epic' };
  if (/\b(chore|cleanup|clean up|remove|delete|deprecat|upgrade|bump|renovate)\b/.test(t))
    return { type: 'chore',   reason: 'looks like maintenance' };
  if (/\b(add|build|implement|create|introduce|new|design|support)\b/.test(t))
    return { type: 'feature', reason: 'looks like a new feature' };
  return   { type: 'task',    reason: 'general task' };
}

// t-51c6: Manual: the user tests by hand and signs off; the ticket flag is `manual: true`.
export const MANUAL_LABEL = 'Manual';
// t-f38f: the modal's CI switch (`ci: true`: headless grading in CI may pick the ticket up; `tkt ci <id> on` also commits its docs).
export const CI_LABEL = 'CI';
export const CI_TIP = 'CI \u2014 the ticket is eligible for headless grading in CI (sprint-headless). Turning it on here only marks the ticket; `tkt ci <id> on` also commits its docs so CI can read them.';
export const MANUAL_TIP = 'Manual close — you test by hand: the reviewer, mutation sweep and full-suite stamp are skipped, the evaluator only audits your recorded testing (read-only), and your yes at the close is the sign-off. Not for high-risk or gate-file work.';

// t-b0c9: the intent skeleton a new ticket starts with. The same text lives in tools/tkt (ticket_skeleton) and
// sprint-check-go; tests/ticket-skeleton.sh keeps the three identical. Hints are HTML comments, which the board does not render.
const SKELETON_REST = `## Outcome\n<!-- What is true when this is done? -->\n\n## Constraints\n<!-- Limits the solution must respect. -->\n\n## Open questions\n<!-- Anything to decide before planning. The plan answers or carries forward each one. -->\n`;
const SKELETON = `## Problem\n<!-- What is wrong or missing, and for whom? -->\n\n` + SKELETON_REST;
const BUG_SKELETON = `## Problem\n<!-- What is broken, and for whom? -->\n\n## Expected\n<!-- What should happen. -->\n\n## Actual\n<!-- What happens instead, and the steps to see it. -->\n\n` + SKELETON_REST;

export const TYPE_TEMPLATES = {
  feature: SKELETON,
  task:    SKELETON,
  bug:     BUG_SKELETON,
  chore:   SKELETON,
  epic:    SKELETON,
};
