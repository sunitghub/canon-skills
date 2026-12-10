// The one owner of the work-beat label's text (t-187e): the board card's ● Working and the desktop sidebar's working mark (t-e7b9) both
// import it. w is a ticket's `working`: {at, here} from /api/v1/tickets, plus host and pid from the board's /api/tickets.
function workingAgo(sec) { return sec < 90 ? 'moments ago' : sec < 5400 ? `${Math.round(sec / 60)} min ago` : `${Math.round(sec / 3600)} h ago`; }
export function workingTip(w) {
  return `An agent was last active on this ticket ${workingAgo(Math.max(0, Date.now() / 1000 - w.at))}, ${w.here ? 'on this machine' : `on ${w.host || 'another machine'}`}${w.pid ? ` (process ${w.pid})` : ''}.`;
}
