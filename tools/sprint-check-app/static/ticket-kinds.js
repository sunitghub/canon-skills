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

// t-be64: the badge, the switch, the New-ticket pill and the model hint name the reason (demo, docs, UX work), not the
// effect. The ticket flag stays `demo: true` (CLI, route, docs); only this text is "Lite".
export const LITE_LABEL = 'Lite';
export const LITE_TIP = 'Lite close — for live demos or docs/research/UX-mockup work: sprint complete runs security-review + the binding evaluator only (on Admin\'s Light work pick), skipping the advisory reviewer + rest of wrapup. Never drops below the evaluator.';

// t-51c6: Manual, Lite's sibling: the user tests by hand and signs off; the ticket flag is `manual: true`.
export const MANUAL_LABEL = 'Manual';
// t-6027: the light check's override up (full_check: true): every check runs at this ticket's close
export const FULL_LABEL = 'Full check';
export const FULL_TIP = 'Run every check at the close, even for a small change that is easy to undo.';
export const MANUAL_TIP = 'Manual close — you test by hand: the reviewer, mutation sweep and full-suite stamp are skipped, the evaluator only audits your recorded testing (read-only), and your yes at the close is the sign-off. Not for high-risk or gate-file work.';
