// t-73da: cloud tickets, one code path for every shell surface: the web Cockpit's Agents list (its Cloud group) and the desktop
// sidebar's cloud rows read the rows, the states and the hover line from here. Moved out of cockpit-sessions.js (t-761b, t-a7e0, t-cd57,
// t-1148, t-b99b). A provider is an entry in PROVIDERS (GitHub today; a Copilot cloud later is one more entry and its server rows).
// The board server owns each row's state (/api/remote-agents, project-scoped, an empty 304 when nothing changed, never waiting on the
// provider); the shell only asks. One answer per project asked is kept: a failed poll keeps it. A hidden page does not poll.
// Declarations only: cockpit-sessions.js's initSessions() calls startCloudPolling().
import { IS_DESKTOP } from './cockpit-core.js';
import { getProjects } from './cockpit-projects.js';
import { openSessionInTab, openTabs } from './cockpit-tabs.js';
import { TICKET_ID_RE, ageShort } from './cockpit-sessions.js';

// A provider: its name in words and its mark (currentColor, no disc, centred in an 18px icon slot).
// GitHub's mark: Octicons mark-github, MIT, (c) GitHub.
export const PROVIDERS={
  github:{ name:'GitHub', mark:'<svg class="ag-mark" viewBox="0 0 16 16" aria-hidden="true" focusable="false"><path fill="currentColor" d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z"/></svg>' },
};
export function providerOf(r){ return PROVIDERS[(r && r.provider) || 'github'] || PROVIDERS.github; }
export function cloudMark(r){ return providerOf(r).mark; }

// Each state, once: cls the row's colour class (the two pills carry their own accent; t-cd57: quiet is dim), glyph the row's mark (a
// branch and an open PR are both `working`: the ring), label what it means (n: the provider's name). t-1148: closed-here and stalled are
// dim, never working; t-b99b: so is unfinished.
const CLOUD={
  sent:{cls:'st-idle',label:n=>'sent to '+n+', waiting for a cloud session'},
  starting:{cls:'st-working',glyph:'ring',label:()=>'cloud session launched, waiting for its first push'},
  working:{cls:'st-working',glyph:'ring',label:n=>'working on '+n},
  quiet:{cls:'st-idle',label:()=>'no activity for over an hour: the session may have stopped (the card offers Close here)'},
  unknown:{cls:'st-unknown'},
  'results-ready':{cls:'',glyph:'results',label:()=>'results ready: Import results'},
  imported:{cls:'',glyph:'merge',label:()=>'imported: Check & merge'},
  unfinished:{cls:'st-idle',label:()=>'imported; the cloud sprint did not finish: Continue here (tkt land <id>)'},
  'closed-here':{cls:'st-idle',label:n=>'closed here; nothing is open on '+n+' (tkt take-back <id> clears this)'},
  stalled:{cls:'st-idle',label:()=>'no activity for 7 days; if the session is gone, tkt take-back <id> clears this'},
};
export function cloudClass(r){ return CLOUD[r.state].cls; }
// the row's glyph, on both surfaces (user 12-09: the desktop row as the Agents row): the ring while a session works, the accent pill
// when the next step is the person's (a narrow list shows its short word), else the state's dot
export function cloudGlyphHTML(r){
  const g=CLOUD[r.state].glyph;
  if(g==='ring') return '<span class="sdot spin ag-ring"></span>';
  if(g==='results') return '<span class="ag-pill ag-pill-go"><span class="ag-pl">Results ready</span><span class="ag-ps">Results</span></span>';
  if(g==='merge') return '<span class="ag-pill ag-pill-go"><span class="ag-pl">Merge ready</span><span class="ag-ps">Merge</span></span>';
  return '<span class="sdot"></span>';
}
// what a row's state says in words (the row's accessible name)
export function cloudWhat(r){ const n=providerOf(r).name; return r.state==='unknown' ? (r.pending ? 'checking '+n : n+' could not be checked') : CLOUD[r.state].label(n); }
export function cloudAge(r, now=Date.now()){ return r.since===null ? '' : ageShort(Math.max(0,Math.round((now-r.since)/1000))); }

const CLOUD_POLL_MS=60000, CLOUD_FAST_MS=5000, CLOUD_FAST_MAX=12;   // fast while a row's status is still loading on the server
const cloudRows=new Map();   // project id -> {rows:[{pid,provider,id,title,state,issue,since,pending,checked}], at}
// t-73da: the rows of one project; `canon-cloud` (no data) says a poll landed
export function cloudRowsFor(pid){ return ((cloudRows.get(pid)||{}).rows||[]).slice(); }
// which projects the poll asks: the desktop sidebar lists every registered project, the web Cockpit only its open tabs
const cloudIds=()=>IS_DESKTOP ? getProjects().map(p=>p.id) : openTabs.map(t=>t.id).filter(id=>getProjects().some(p=>p.id===id));
let cloudTimer=0, cloudFast=0;
let cloudNextAt=0, cloudInflight=false;   // t-a7e0: when the next poll is due, and whether one is running (the row's "next look" line)
function cloudRow(pid,r){
  if(!r || typeof r!=='object' || !TICKET_ID_RE.test(String(r.id||'')) || !Object.prototype.hasOwnProperty.call(CLOUD,r.state)) return null;
  const provider=r.provider===undefined ? 'github' : r.provider;   // today's server rows name none: GitHub
  if(!Object.prototype.hasOwnProperty.call(PROVIDERS,provider)) return null;   // a provider this shell cannot draw is not shown as another
  const since=typeof r.since==='string' ? Date.parse(r.since) : NaN;   // the server's newest activity; the age is read at render time, so a repeat poll's body is unchanged (an empty 304)
  const checked=typeof r.checked==='string' ? Date.parse(r.checked) : NaN;   // t-a7e0: the server's last real GitHub read for this ticket
  return { pid, provider, id:r.id, title:String(r.title||'').slice(0,200), state:r.state, issue:/^\d{1,7}$/.test(String(r.issue||''))?String(r.issue):'', since:isNaN(since)?null:since, pending:r.pending===true, checked:isNaN(checked)?null:checked };
}
async function pollCloud(){
  cloudTimer=0;
  if(document.hidden){ scheduleCloud(CLOUD_POLL_MS); return; }
  const ids=cloudIds();
  let pending=false;
  cloudInflight=true; cloudTipTick();
  await Promise.all(ids.map(async id=>{
    try{
      const r=await fetch('/api/remote-agents?project='+encodeURIComponent(id));
      if(!r.ok) return;
      const j=await r.json();
      if(!j || !Array.isArray(j.rows)) return;
      const rows=j.rows.slice(0,50).map(x=>cloudRow(id,x)).filter(Boolean);
      cloudRows.set(id,{rows,at:Date.now()});
      if(rows.some(x=>x.pending)) pending=true;
    }catch(e){ /* a failed poll keeps the last answer */ }
  }));
  for(const k of [...cloudRows.keys()]) if(!ids.includes(k)) cloudRows.delete(k);   // a project no longer asked (its tab closed; on the desktop, deregistered) loses its rows (a slow poll can delete a just-opened tab's rows; the next poll puts them back)
  cloudInflight=false;
  document.dispatchEvent(new Event('canon-cloud'));   // the Agents list and the desktop sidebar redraw from it
  cloudFast=pending ? cloudFast+1 : 0;
  scheduleCloud(pending && cloudFast<=CLOUD_FAST_MAX ? CLOUD_FAST_MS : CLOUD_POLL_MS);
}
function scheduleCloud(ms){ if(!cloudTimer){ cloudTimer=setTimeout(pollCloud,ms); cloudNextAt=Date.now()+ms; } cloudTipTick(); }
// A project opened (or closed) in a tab, or (desktop) registered: ask now, not at the next minute. renderTabs and the desktop's
// canon-projects call this; the same set of projects asks nothing.
let cloudKey='';
export function cloudTabsChanged(){
  const key=cloudIds().join(',');
  if(key===cloudKey) return;
  cloudKey=key; clearTimeout(cloudTimer); cloudTimer=setTimeout(pollCloud,200); cloudNextAt=Date.now()+200;
}
export function startCloudPolling(){
  // t-a7e0: the hovered or focused Cloud row's line counts each second; rows are rebuilt on each poll, so the listeners are delegated.
  // t-73da: any [data-cloud] row with a [data-cloud-tip] line (the Agents list's, the desktop sidebar's) shares this one ticker
  document.addEventListener('mouseover',e=>{ const row=e.target.closest&&e.target.closest('[data-cloud]'); if(row) cloudTipShow(row); });
  document.addEventListener('mouseout',e=>{ const row=e.target.closest&&e.target.closest('[data-cloud]'); if(row && !row.contains(e.relatedTarget)) cloudTipHide(row); });
  document.addEventListener('focusin',e=>{ const row=e.target.closest&&e.target.closest('[data-cloud]'); if(row) cloudTipShow(row); });
  document.addEventListener('focusout',e=>{ const row=e.target.closest&&e.target.closest('[data-cloud]'); if(row) cloudTipHide(row); });
  document.addEventListener('visibilitychange',()=>{ if(!document.hidden){ clearTimeout(cloudTimer); cloudTimer=0; pollCloud(); } });
  pollCloud();
}
// t-a7e0 (item 7): what a Cloud row's hover/focus line says: when the provider was last read for this ticket (the server's checked)
// and when the shell next asks, counted live while the line is shown. Never negative: a poll that is due says "now", one running "checking now…".
export function cloudTipText(r, now=Date.now()){ return cloudTipLine(r.checked, cloudNextAt, cloudInflight, now, providerOf(r).name); }
// The line itself, from plain values (the spec checks each case with exact times): a due or overdue poll says "now", never a count below 1.
export function cloudTipLine(checked, nextAt, inflight, now, name='GitHub'){
  const ago=checked===null ? 'Not checked on '+name+' yet' : 'Checked '+name+' '+secsAgo(Math.max(0,Math.round((now-checked)/1000)))+' ago';
  if(inflight) return ago+' · checking now…';
  const n=Math.ceil((nextAt-now)/1000);
  return ago+' · next look '+(nextAt && n>0 ? 'in '+n+'s' : 'now');
}
function secsAgo(s){ return s<60 ? s+'s' : ageShort(s); }
let cloudTipRow=null, cloudTipTimer=0;   // the row whose line is shown (hovered or focused), and the 1 s ticker while it is
function cloudTipTick(){
  if(!cloudTipRow || !cloudTipRow.isConnected){ cloudTipRow=document.querySelector('[data-cloud]:hover, [data-cloud]:focus-visible'); }
  if(!cloudTipRow){ clearInterval(cloudTipTimer); cloudTipTimer=0; return; }
  const key=cloudTipRow.dataset.cloud||'', i=key.indexOf('/'), pid=key.slice(0,i), id=key.slice(i+1);
  const r=((cloudRows.get(pid)||{}).rows||[]).find(x=>x.id===id), tip=cloudTipRow.querySelector('[data-cloud-tip]');
  if(r && tip) tip.textContent=cloudTipText(r);
}
function cloudTipShow(row){ cloudTipRow=row; cloudTipTick(); if(!cloudTipTimer) cloudTipTimer=setInterval(cloudTipTick,1000); }
function cloudTipHide(row){ if(cloudTipRow===row){ cloudTipRow=null; clearInterval(cloudTipTimer); cloudTipTimer=0; } }
// A cloud row's click, on both surfaces (t-4456): the project's tab, then its board pulses the card: no session view opens, nothing starts
export function showCloudTicket(pid, id){
  const proj=getProjects().find(p=>p.id===pid);
  if(proj && TICKET_ID_RE.test(id)) openSessionInTab({proot:proj.path,ticket:id,show:true});
}
