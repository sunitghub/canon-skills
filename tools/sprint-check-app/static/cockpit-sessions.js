// t-565f: the Cockpit shell's sessions code (was part of cockpit.html's one script). Declarations only: the
// load-time code is initSessions(), which cockpit-main.js runs in order once every module has loaded.
import { esc, escAttr, IS_DESKTOP, toast } from './cockpit-core.js';
import { withBusy } from './busy.js';
import { fetchSessions } from './sessions-api.js';
import { fmtUptime, renderAdminSessions } from './cockpit-admin.js';
import { _removeTab, activeTab, boardActive, openSessionInTab, openTabs, renderTabs } from './cockpit-tabs.js';
import { getProjects } from './cockpit-projects.js';
import { openSessionMenu } from './cockpit-end.js';

const groupRank=new Map();   // t-7456: project key -> the rank its sidebar group got when it first appeared (the page's life)
let nextGroupRank=0;
export let liveTabIds=new Set();   // t-0db3: open tab ids whose project has a live agent session
export let needsTabIds=new Set();  // t-824e: open tab ids whose project has a session waiting on you
let lastSessions=[];        // t-824e: last /api/v1/sessions rows, shared by every surface
let pendingCloseId=null;    // tab awaiting the close-warn decision
let closingTabs=new Set();  // tabs told to Save&End/End — removed once their session ends

// ── Live agent-session guard (t-0db3) ──────────────────────────────────────
// Detect which open tabs have a running agent by polling the existing
// /api/v1/sessions (daemon truth across all projects) and matching a
// session's project_root to the tab's registered project path. No cross-origin
// messaging needed for detection. Drives the tab .live dot + the close/refresh
// guard. Idle tabs are never trapped.
export function _normPath(p){ return String(p||'').replace(/[\\/]+$/,''); }
export async function pollSessions(){
  const { rows: sessions, up } = await fetchSessions();   // up: the daemon really answered (t-27bc), so an empty list means no sessions and not a failed poll
  const liveRoots=new Set(sessions.map(s=>_normPath(s&&s.project_root)).filter(Boolean));
  const needRoots=new Set(sessions.filter(s=>sessionView(s).state==='needs-you').map(s=>_normPath(s.project_root)).filter(Boolean));
  const byId=new Map(getProjects().map(p=>[p.id,_normPath(p.path)]));
  const next=new Set(), nextNeeds=new Set();
  for(const t of openTabs){
    const path=byId.get(t.id);
    if(path && liveRoots.has(path)) next.add(t.id);
    if(path && needRoots.has(path)) nextNeeds.add(t.id);
  }
  // only re-render if the live or needs-you set actually changed
  const differs=(a,b)=>a.size!==b.size || [...a].some(id=>!b.has(id));
  const changed = differs(next,liveTabIds) || differs(nextNeeds,needsTabIds);
  liveTabIds=next; needsTabIds=nextNeeds;
  lastSessions=sessions;
  document.dispatchEvent(new CustomEvent('canon-sessions',{detail:{rows:sessions}}));   // t-ac13: the desktop shell draws from this same poll
  renderSessionSurfaces();
  // t-90f5: every open board renders its header chip and cards from this same answer, so they agree with the Agents list.
  for(const t of openTabs){
    const ifr=document.getElementById('view-'+t.id)?.querySelector('iframe');
    try{ ifr?.contentWindow?.postMessage({source:'canon-cockpit-shell', type:'sessions', rows:sessions, up}, location.origin); }catch(e){}
  }
  // A tab awaiting close (Save&End/End) is removed once its session has ended
  // — the daemon finished the save/end turn, so no orphan and no premature
  // iframe teardown.
  for(const id of [...closingTabs]){ if(!next.has(id)){ closingTabs.delete(id); _removeTab(id); } }
  if(changed) renderTabs();
}
// t-a4f8: the Terminal row's second line while su is on. m:ss left; amber in the last 30 s; '' once the time is up (the line goes).
export function suLine(untilMs, nowMs){
  const left=Math.ceil((untilMs-nowMs)/1000);
  if(!(left>0)) return '';
  return 'su \u00b7 '+Math.floor(left/60)+':'+String(left%60).padStart(2,'0');
}
// Only the line's text and class change each second; the list is not rendered again.
export function tickSu(){
  document.querySelectorAll('#ag-list .ag-su').forEach(el=>{
    const until=+el.dataset.su, txt=suLine(until,Date.now());
    if(!txt){ el.remove(); return; }
    el.textContent=txt; el.classList.toggle('warn',until-Date.now()<=30000);
  });
}
export function startSessionPoll(){ setInterval(tickSu,1000); pollSessions(); setInterval(pollSessions, 5000); pollInterrupted(); setInterval(pollInterrupted, 15000); }

// ── t-d9e6: sessions that were running when the daemon stopped ─────────────
// The board server lists them (resumable, or why not); Resume dismisses the entry and
// opens the ticket's cockpit, where Resume is one click — nothing starts by itself.
export let interrupted=[];
let adminViews=null;   // last live rows (null until the first sessions poll), so the Admin card can redraw when stopped ones change
// A project banner's Dismiss only hides the entry there (remembered per browser); Admin keeps it
// until it is dismissed there, which is the one real dismissal (plus Resume). Keyed id|started.
const HIDE_KEY='ck-intr-hidden';
let hiddenHere=new Set();
const intrKey=e=>e.id+'|'+e.started;
function saveHidden(){ try{ localStorage.setItem(HIDE_KEY,JSON.stringify([...hiddenHere])); }catch(e){} }
function pruneHidden(){ const live=new Set(interrupted.map(intrKey)), kept=[...hiddenHere].filter(k=>live.has(k)); if(kept.length===hiddenHere.size) return; hiddenHere=new Set(kept); saveHidden(); }
function hideInterrupted(e){ hiddenHere.add(intrKey(e)); saveHidden(); renderInterrupted(); }
export async function pollInterrupted(){
  let list=[], ok=false;
  try{ const r=await fetch('/api/cockpit-interrupted'); if(r.ok){ list=await r.json(); ok=true; } }catch(e){}
  interrupted=(Array.isArray(list)?list:[]).filter(e=>e && (TICKET_ID_RE.test(e.id)||SCRATCH_ID_RE.test(e.id)) && typeof e.project_root==='string');
  if(ok) pruneHidden();
  refreshInterrupted();
}
export async function dismissInterrupted(id){
  try{
    const r=await fetch('/api/cockpit-interrupted-dismiss',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({id})});
    if(!r.ok) throw new Error();
  }catch(e){ toast('Could not dismiss '+id); return false; }
  interrupted=interrupted.filter(e=>e.id!==id);
  refreshInterrupted();
  return true;
}
export async function resumeInterrupted(e){
  const proj=getProjects().find(p=>_projKey(p.path)===_projKey(e.project_root));
  if(!proj){ toast('Project not registered: '+e.project_root); return; }
  if(await dismissInterrupted(e.id)) openSessionInTab({proot:e.project_root, ticket:e.id});
}
export const intrProj=e=>getProjects().find(p=>_projKey(p.path)===_projKey(e.project_root));
export const intrSince=e=>{ const d=new Date(e.started); return isNaN(d)?'':d.toLocaleString([],{month:'short',day:'numeric',hour:'numeric',minute:'2-digit'}); };
// A stopped session belongs to its project: the banner sits in that project's tab, and the
// Admin card lists every one (an unregistered project has no tab, so Admin is its only home).
export function renderInterrupted(){
  ensureTicketTitles(interrupted.map(e=>({pid:(intrProj(e)||{}).id||'', ticket:TICKET_ID_RE.test(e.id)?e.id:''})));
  for(const t of openTabs){
    const v=document.getElementById('view-'+t.id); if(!v) continue;
    let box=v.querySelector(':scope > .intr-banner');
    const mine=interrupted.filter(e=>(intrProj(e)||{}).id===t.id && !hiddenHere.has(intrKey(e)));
    if(!mine.length){ if(box) box.remove(); v.classList.remove('has-intr'); continue; }
    if(!box){ box=document.createElement('div'); box.className='intr-banner'; v.insertBefore(box,v.firstChild); }
    v.classList.add('has-intr');
    fillInterrupted(box,mine,t.id);
  }
}
function refreshInterrupted(){ renderInterrupted(); if(adminViews) renderAdminSessions(adminViews); paintStopped(); }
// Attention outside the banner: a count bubble on the Admin nav item, and a Stopped row on each
// project's card. Both count every entry the daemon still lists, hidden-in-project or not.
function paintStopped(){
  const b=document.getElementById('admin-bubble');
  if(b){ b.hidden=interrupted.length===0; b.textContent=interrupted.length; b.title=interrupted.length+' stopped agent session'+(interrupted.length===1?'':'s')+' waiting for you'; }
  for(const p of getProjects()){
    const sel=window.CSS&&CSS.escape?CSS.escape(p.id):p.id;
    const meta=document.querySelector('.meta[data-stats="'+sel+'"]');
    const row=meta&&meta.querySelector('[data-f="stopped-row"]'); if(!row) continue;
    const n=interrupted.filter(e=>_projKey(e.project_root)===_projKey(p.path)).length;
    row.hidden=n===0;
    row.querySelector('[data-f="stopped"]').textContent=n?String(n):'';
  }
}
function fillInterrupted(box,list,pid){
  box.textContent='';
  const el=(tag,cls,text)=>{ const n=document.createElement(tag); if(cls) n.className=cls; if(text!=null) n.textContent=text; return n; };
  const head=el('div','intr-head');
  const n=list.length;
  head.append(el('span','',n+' session'+(n===1?' was':'s were')+' running when the daemon stopped'));
  const resumable=list.filter(e=>e.resumable===true);
  if(resumable.length>1){
    const all=el('button','intr-btn b-accent','Resume all');
    all.dataset.act='resume-all';
    all.addEventListener('click',()=>withBusy(all,'Resuming\u2026',async()=>{ for(const e of resumable) await resumeInterrupted(e); }));
    head.append(all);
  }
  box.append(head);
  for(const e of list){
    const row=el('div','intr-row'); row.dataset.id=e.id;
    const what=el('div','intr-what');
    what.append(el('b','',e.id));
    const title=TICKET_ID_RE.test(e.id)?ticketTitle(pid,e.id):'';
    if(title) what.append(document.createTextNode(title));
    what.append(el('span','intr-meta',[e.agent,intrSince(e)&&'since '+intrSince(e)].filter(Boolean).join(' \u00b7 ')));
    if(e.resumable!==true && e.reason) what.append(el('span','intr-reason','Can\u2019t resume: '+e.reason));
    row.append(what);
    if(e.resumable===true){
      const b=el('button','intr-btn b-accent','Resume'); b.dataset.act='resume';
      b.addEventListener('click',()=>withBusy(b,'Resuming\u2026',()=>resumeInterrupted(e))); row.append(b);
    }
    const d=el('button','intr-btn b-neutral','Dismiss'); d.dataset.act='dismiss';
    d.title='Hides it here \u2014 Admin keeps it until you dismiss it there.';
    d.addEventListener('click',()=>hideInterrupted(e)); row.append(d);
    box.append(row);
  }
}

// ── Session state (t-824e) ─────────────────────────────────────────────────
// The daemon owns each session's state (/sessions "state"); every surface below
// reads it through sessionView. A daemon older than t-824e sends only "status",
// so fall back to needs-you / running with no working/idle split or countdown.
const STATE_LABEL={'needs-you':'needs you','done':'done \u00b7 waiting for your next prompt','working':'working','idle':'idle','running':'running'};
const STATE_SHORT={'needs-you':'needs you','done':'done','working':'working','idle':'idle','running':'running'};
const SIGNAL_LABEL={'hook':'Claude Code notification hook','copilot-menu':'Copilot approval menu','activity':'terminal activity only (no question signal)'};
// Session durations: unlike fmtUptime (where 0 means "no value"), 0 s is a real time here.
export function fmtDur(secs){ return secs<60 ? Math.floor(secs)+'s' : fmtUptime(secs); }
// t-e69b: ticket titles, fetched once per (project, ticket) from the ticket's own
// ticket.md — /api/tickets carries every body and is far too big to poll. A failed
// lookup caches '' (the row shows the id alone); null marks one in flight.
const ticketTitles=new Map();
export function ticketTitle(pid, ticket){ return ticketTitles.get(pid+'/'+ticket)||''; }
function ensureTicketTitles(views){
  for(const v of views){
    if(!v.pid || !v.ticket) continue;
    const key=v.pid+'/'+v.ticket;
    if(ticketTitles.has(key)) continue;
    ticketTitles.set(key,null);
    fetch('/api/doc/'+encodeURIComponent(v.ticket)+'/ticket.md?project='+encodeURIComponent(v.pid))
      .then(r=>r.ok?r.json():null)
      .then(j=>{
        // Frontmatter `title:` wins (as the board reads it), else the first `# ` heading.
        const text=String((j&&j.content)||'');
        const fm=text.match(/^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/);
        const fmTitle=fm && fm[1].match(/^title:[ \t]*(.+)$/m);
        const h1=text.slice(fm?fm[0].length:0).match(/^# +(.+)$/m);
        const title=((fmTitle?fmTitle[1].trim().replace(/^(['"])(.*)\1$/,'$2'):'') || (h1?h1[1]:'')).trim().slice(0,200);
        ticketTitles.set(key, title);
        if(title) renderSessionSurfaces();
      })
      .catch(()=>ticketTitles.set(key,''));
  }
}
// t-d00c: the ambient meter line: cache %, LLM calls, tool calls, sub-agents. Hidden (not 0) when the daemon sends none.
export function meterText(m){
  if(!m || typeof m!=='object') return '';
  const n=v=>(typeof v==='number' && isFinite(v) && v>=0) ? Math.round(v) : 0;
  return n(m.cache_pct)+'% cache \u00b7 '+n(m.llm_calls)+' calls \u00b7 '+n(m.tool_calls)+' tools \u00b7 '+n(m.sub_agents)+' sub-agents';
}
export function sessionView(s){
  s=s||{};
  const state=(typeof s.state==='string' && STATE_LABEL[s.state]) ? s.state : (s.status==='needs-you' ? 'needs-you' : 'running');
  const num=v=>(typeof v==='number' && isFinite(v) && v>=0) ? v : null;
  const since=num(s.state_secs);
  const proot=String(s.project_root||''), ticket=String(s.ticket||'');
  const proj=getProjects().find(p=>_projKey(p.path)===_projKey(proot));
  const startMs=Date.parse(s.started);   // t-aca6: the daemon's session start (RFC 3339); missing on old daemons
  return {
    elapsed:isNaN(startMs)?null:Math.max(0,Math.round((Date.now()-startMs)/1000)), startMs:isNaN(startMs)?null:startMs,
    state, label:STATE_LABEL[state], short:STATE_SHORT[state], since, pid:proj?proj.id:'', projName:proj?proj.name:'',
    signal:SIGNAL_LABEL[s.signal]||'',
    ticket:TICKET_ID_RE.test(ticket)?ticket:'',
    scratch:SCRATCH_ID_RE.test(ticket)?ticket:'',   // t-47f1: a scratch session (s-xxxx), no ticket
    scrTitle:SCRATCH_ID_RE.test(ticket)?String(s.title||(s.agent==='term'?'Terminal':'')).slice(0,80):'',   // t-f553: its user-given title
    proot, name:proot.split(/[\\/]/).filter(Boolean).pop()||proot,
    agent:String(s.agent||''), cwd:String(s.cwd||''), sid:String(s.session||''),
    suUntilMs:(()=>{ const t=Date.parse(s.su_until); return (s.agent==='term' && !isNaN(t)) ? t : null; })(),   // t-a4f8: a Terminal whose full shell (su) is on: when it ends
    meter:meterText(s.meter),   // t-d00c: '' on a daemon or agent without one
    shared:s.shared===true,   // t-5a4b: another live session works in this same folder, and there is no git to keep them apart
  };
}
// t-f553: open scratch tabs the daemon doesn't report yet — the agent picker is still up.
function notStartedScratch(live){
  const out=[];
  for(const [pid,tabs] of boardScratch){
    const proj=getProjects().find(p=>p.id===pid);
    if(!proj) continue;
    for(const t of tabs) if(!live.has(t.id)) out.push({
      state:'not-started', label:'not started \u00b7 pick an agent to start it', short:'not started', since:null, elapsed:null, startMs:null,
      pid, projName:proj.name, signal:'', ticket:'', scratch:t.id, scrTitle:t.title, proot:proj.path,
      name:String(proj.path).split(/[\\/]/).filter(Boolean).pop()||proj.path, agent:'', cwd:'', sid:'',
    });
  }
  return out;
}
// t-aca6: a row's accessible name and Admin's sub-line: the project and the time spent in the session so far.
// tip spells everything out (the row's accessible name); dur is the one-unit-pair duration the Admin table reuses.
export function sessionTime(v){
  const proj=v.projName||v.name;
  if(v.elapsed===null) return { tip:proj, dur:'' };
  const dur=fmtDur(v.elapsed);
  const at=new Date(v.startMs).toLocaleTimeString([],{hour:'numeric',minute:'2-digit'});
  return { tip:proj+' \u2014 '+dur+' in session (started '+at+')', dur };
}
// t-d0ed: the Agents row's pieces. The agent's name in words, the age in one unit, and the state as a glyph (ring working, solid done,
// hollow idle or not started, an orange "Needs you" pill); the words move into the row's accessible name (agentLine).
const AGENT_NAME={claude:'Claude',copilot:'Copilot',pi:'Pi',term:'Terminal'};
// t-10ac: the mark that leads a Claude row, inline SVG in its brand orange, the same in both themes. A simplified shape: swap in the official
// asset and check its usage rules before a release leans on it. (The bare GitHub mark for the cloud rows is t-761b's.)
const CLAUDE_ORANGE='#d97757';   // a brand colour, the same in both themes: not a theme variable (the theme guard reads CSS; this is an SVG attribute)
// t-f183: an agent's mark in one place, for ticket rows and scratch rows. A new agent's own icon is one entry here; an agent without one
// gets the lettered tile.
const agentTile=agent=>`<span class="ag-badge">${esc(agentName(agent).charAt(0)||'?')}</span>`;
const AGENT_MARK={claude:()=>markClaude(),copilot:()=>markCopilot()};
export const agentMark=agent=>(AGENT_MARK[agent]||(()=>agentTile(agent)))();
const markClaude=()=>'<svg class="ag-mark ag-mk-claude" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 2v6M12 16v6M2 12h6M16 12h6M5 5l4 4M15 15l4 4M19 5l-4 4M5 19l4-4" fill="none" stroke="'+CLAUDE_ORANGE+'" stroke-width="2.6" stroke-linecap="round"/></svg>';
// t-4358: Copilot CLI's mark is canon's own glyph (t-3e06: `>C`, so it reads as Copilot, not any terminal agent) on a violet tile that
// fills the box as Claude's mark does, not GitHub's mascot or icon: GitHub's brand rules need
// its Brand team's approval for any public use of a mascot, and Copilot has no standalone logo (brand.github.com, checked 2026-11-17).
const COPILOT_VIOLET='#8957e5';   // the same in both themes (an SVG attribute, like CLAUDE_ORANGE); white glyph on it reads in both
const markCopilot=()=>'<svg class="ag-mark ag-mk-copilot" viewBox="0 0 24 24" aria-hidden="true"><rect x="2" y="2" width="20" height="20" rx="5" fill="'+COPILOT_VIOLET+'"/><path d="M6 8.5l3.5 3.5L6 15.5M18 9.2a3.7 3.7 0 1 0 0 5.6" fill="none" stroke="#fff" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
export const agentName=a=>AGENT_NAME[a]||'';
export function ageShort(secs){ return secs<60 ? '<1m' : secs<3600 ? Math.floor(secs/60)+'m' : secs<86400 ? Math.floor(secs/3600)+'h' : Math.floor(secs/86400)+'d'; }
function stateGlyph(state){
  if(state==='needs-you') return '<span class="ag-pill">Needs you</span>';
  if(state==='working' || state==='running') return '<span class="sdot spin ag-ring"></span>';
  return '<span class="sdot"></span>';   // done: solid (the state colour); idle and not-started: hollow (CSS)
}
// Sidebar state line, Herdr-style: state (+ age), then the agent. t-deff: no reap countdown (no idle timer).
function agentLine(v){
  const since=v.since!==null ? fmtDur(v.since) : '';
  const agent=v.agent ? ' \u00b7 '+v.agent : '';
  if(v.state==='needs-you') return 'needs you'+(since?' \u00b7 '+since:'')+agent;
  if(v.state==='not-started') return 'not started';
  if(v.state==='idle' || v.state==='done') return v.short+(since?' '+since:'')+agent;
  return v.short+agent;
}
// t-5a4b: two sessions in one folder without git can overwrite each other — say so, once, under
// the project. t-a1ac: dismissing hides it for good, per project, kept in this browser (storage can be refused: then for the page's life).
const LS_SHARED='canon-shared-warn-dismissed';
const sharedDismissed=new Set((()=>{ try{ const a=JSON.parse(localStorage.getItem(LS_SHARED)||'[]'); return Array.isArray(a)?a.filter(x=>typeof x==='string'):[]; }catch(e){ return []; } })());
function syncSharedWarnings(views){
  const sharing=new Set(views.filter(v=>v.shared&&v.pid).map(v=>v.pid));
  document.querySelectorAll('.shared-warn').forEach(b=>{ if(!sharing.has(b.dataset.pid)||sharedDismissed.has(b.dataset.pid)){ const v=b.parentElement; b.remove(); if(v) v.classList.remove('has-shared'); } });
  for(const id of sharing){
    const v=document.getElementById('view-'+id);
    if(!v||sharedDismissed.has(id)||v.querySelector('.shared-warn')) continue;
    const bar=document.createElement('div'); bar.className='shared-warn'; bar.dataset.pid=id; bar.setAttribute('role','status');
    const msg=document.createElement('span'); msg.className='sn-msg';
    msg.textContent='More than one agent is working in this folder. They can overwrite each other\u2019s changes \u2014 fine for reading and running tests, risky if both edit the same files.';
    const x=document.createElement('button'); x.className='sn-x'; x.title='Dismiss'; x.textContent='\u2715';
    x.addEventListener('click',()=>{ sharedDismissed.add(id); try{ localStorage.setItem(LS_SHARED,JSON.stringify([...sharedDismissed])); }catch(e){} bar.remove(); v.classList.remove('has-shared'); });
    bar.appendChild(msg); bar.appendChild(x);
    v.classList.add('has-shared'); v.insertBefore(bar,v.firstChild);
  }
}
// ── Cloud group (t-761b): a row per ticket out on GitHub, from the send until Check & merge ──────────────────────────────────────
// The board server owns the state (/api/remote-agents, project-scoped, an empty 304 when nothing changed, never waiting on GitHub); the
// shell only asks. One answer per open project is kept: a failed poll keeps it. A hidden page does not poll.
const CLOUD_POLL_MS=60000, CLOUD_FAST_MS=5000, CLOUD_FAST_MAX=12;   // fast while a row's status is still loading on the server
const CLOUD_STATES={sent:'st-idle',starting:'st-working',working:'st-working',unknown:'st-unknown','results-ready':'','imported':'','closed-here':'st-idle',stalled:'st-idle',unfinished:'st-idle',quiet:'st-idle'};   // the row's colour class; the two pills carry their own accent (t-cd57: quiet is dim)
const cloudRows=new Map();   // project id -> {rows:[{pid,id,title,state,issue,since,pending}], at}
// t-73da: the desktop sidebar reads the same rows (one poller, one owner); `canon-cloud` (no data) says a poll landed
export function cloudRowsFor(pid){ return ((cloudRows.get(pid)||{}).rows||[]).slice(); }
// which projects the poll asks: the desktop sidebar lists every registered project, the web Cockpit only its open tabs
const cloudIds=()=>IS_DESKTOP ? getProjects().map(p=>p.id) : openTabs.map(t=>t.id).filter(id=>getProjects().some(p=>p.id===id));
let cloudTimer=0, cloudFast=0;
let cloudNextAt=0, cloudInflight=false;   // t-a7e0: when the next poll is due, and whether one is running (the row's "next look" line)
// The bare GitHub mark (Octicons mark-github, MIT, (c) GitHub): currentColor, no disc, centred in the 18px icon slot.
export function markGitHub(){
  return '<svg class="ag-mark" viewBox="0 0 16 16" aria-hidden="true" focusable="false"><path fill="currentColor" d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z"/></svg>';
}
function cloudRow(pid,r){
  if(!r || typeof r!=='object' || !TICKET_ID_RE.test(String(r.id||'')) || !Object.prototype.hasOwnProperty.call(CLOUD_STATES,r.state)) return null;
  const since=typeof r.since==='string' ? Date.parse(r.since) : NaN;   // the server's newest activity; the age is read at render time, so a repeat poll's body is unchanged (an empty 304)
  const checked=typeof r.checked==='string' ? Date.parse(r.checked) : NaN;   // t-a7e0: the server's last real GitHub read for this ticket
  return { pid, id:r.id, title:String(r.title||'').slice(0,200), state:r.state, issue:/^\d{1,7}$/.test(String(r.issue||''))?String(r.issue):'', since:isNaN(since)?null:since, pending:r.pending===true, checked:isNaN(checked)?null:checked };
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
  renderSessionSurfaces();
  document.dispatchEvent(new Event('canon-cloud'));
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
// t-1148: closed-here (the ticket is closed here and only a branch or a send is left on GitHub) and stalled (7 days without activity) are dim, never "working"; t-b99b: so is unfinished (results imported, the ticket still open)
const CLOUD_LABEL={quiet:'no activity for over an hour: the session may have stopped (the card offers Close here)',sent:'sent to GitHub, waiting for a cloud session',starting:'cloud session launched, waiting for its first push',working:'working on GitHub',unfinished:'imported; the cloud sprint did not finish: Continue here (tkt land <id>)','results-ready':'results ready: Import results',imported:'imported: Check & merge','closed-here':'closed here; nothing is open on GitHub (tkt take-back <id> clears this)',stalled:'no activity for 7 days; if the session is gone, tkt take-back <id> clears this'};
// what a Cloud row's state says in words (the Agents row and the desktop sidebar's cloud row, t-73da)
export function cloudWhat(r){ return r.state==='unknown' ? (r.pending?'checking GitHub':'GitHub could not be checked') : CLOUD_LABEL[r.state]; }
function cloudHtml(rows){
  if(!rows.length) return '';
  return `<div class="ag-cloudh"><b>Cloud</b><span>${rows.length}</span></div>`+rows.map(r=>{
    const what=cloudWhat(r);
    const at=cloudAt(r);   // t-7d84 (user): no native tooltip: it covered the row's own status line; the aria-label carries the same
    const glyph=r.state==='working'||r.state==='starting' ? '<span class="sdot spin ag-ring"></span>'
      : r.state==='results-ready' ? '<span class="ag-pill ag-pill-go"><span class="ag-pl">Results ready</span><span class="ag-ps">Results</span></span>'
      : r.state==='imported' ? '<span class="ag-pill ag-pill-go"><span class="ag-pl">Merge ready</span><span class="ag-ps">Merge</span></span>'
      : '<span class="sdot"></span>';
    return `<button class="ag-row ag-cloud st ${CLOUD_STATES[r.state]}" data-cloud="${escAttr(r.pid+'/'+r.id)}" data-state="${escAttr(r.state)}" aria-label="${escAttr(r.id+(r.title?' '+r.title:'')+': '+what+(r.issue?', GitHub issue #'+r.issue:'')+(at?', '+at:''))}">`+
      `<span class="ag-i">${markGitHub()}</span><span class="ag-t1"><span class="ag-id">${esc(r.id)}</span><span class="ag-d">${esc(r.title)}</span></span>`+
      `<span class="ag-at"></span><span class="ag-age">${esc(at||'–')}</span><span class="ag-g">${glyph}</span><span class="ag-cloud-tip" data-cloud-tip role="tooltip">${esc(cloudTipText(r))}</span></button>`;
  }).join('');
}
function cloudAt(r){ return r.since===null ? '' : ageShort(Math.max(0,Math.round((Date.now()-r.since)/1000))); }
// t-a7e0 (item 7): what a Cloud row's hover/focus line says: when GitHub was last read for this ticket (the server's checked) and when
// the shell next asks, counted live while the line is shown. Never negative: a poll that is due says "now", one running "checking now…".
export function cloudTipText(r, now=Date.now()){ return cloudTipLine(r.checked, cloudNextAt, cloudInflight, now); }
// The line itself, from plain values (the spec checks each case with exact times): a due or overdue poll says "now", never a count below 1.
export function cloudTipLine(checked, nextAt, inflight, now){
  const ago=checked===null ? 'Not checked on GitHub yet' : 'Checked GitHub '+secsAgo(Math.max(0,Math.round((now-checked)/1000)))+' ago';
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
function openCloudRow(key){
  const i=key.indexOf('/'), pid=key.slice(0,i), id=key.slice(i+1), proj=getProjects().find(p=>p.id===pid);
  if(proj && TICKET_ID_RE.test(id)) openSessionInTab({proot:proj.path,ticket:id,show:true});   // t-4456: the project's tab, then its board pulses the card: no session view opens, nothing starts
}
// t-565f: lastSessions is written from Admin's refresh too; the owner exports this instead of the binding.
export function setLastSessions(rows){ lastSessions=rows; }
export function renderSessionSurfaces(){
  const views=lastSessions.map(sessionView);
  ensureTicketTitles(views);
  // Sidebar Agents, grouped by project.
  const live=new Set(views.map(v=>v.scratch).filter(Boolean));
  const rail=views.concat(notStartedScratch(live));
  // t-7456: the order is the order the agents were opened and never changes: rows by start time (a not-started scratch row has none:
  // it goes last, in the order the board listed it; the sort is stable), groups by a rank fixed when the group first appears.
  const opened=v=>v.startMs===null ? Infinity : v.startMs;
  rail.sort((a,b)=>opened(a)<opened(b) ? -1 : opened(a)>opened(b) ? 1 : 0);
  const groups=new Map();
  for(const v of rail){ const k=_projKey(v.proot); if(!groups.has(k)) groups.set(k,[]); groups.get(k).push(v); }
  const heads=new Map(), cloudBy=new Map();   // t-761b: a group's header facts, and its Cloud rows
  for(const [k,g] of groups) heads.set(k,{proot:g[0].proot,projName:g[0].projName,name:g[0].name,pid:g[0].pid});
  for(const p of getProjects()){
    const c=cloudRows.get(p.id); if(!c || !c.rows.length) continue;
    const k=_projKey(p.path); cloudBy.set(k,c.rows);
    if(!groups.has(k)){ groups.set(k,[]); heads.set(k,{proot:p.path,projName:p.name,name:p.name,pid:p.id}); }   // cloud rows and no local agent
  }
  if(views.length) for(const k of [...groupRank.keys()]) if(!groups.has(k)) groupRank.delete(k);   // a group that left comes back at the bottom (an empty list is a failed poll or nothing running: keep every rank)
  const firstSeen=[...groups.keys()].filter(k=>!groupRank.has(k)).map(k=>{
    const g=groups.get(k), at=openTabs.findIndex(t=>t.id===heads.get(k).pid);
    return { k, start:Math.min(...g.map(opened)), tab:at<0 ? Infinity : at };
  }).sort((a,b)=>a.start<b.start ? -1 : a.start>b.start ? 1 : a.tab<b.tab ? -1 : a.tab>b.tab ? 1 : 0);   // a group with only not-started rows: the project tabs' opening order
  for(const f of firstSeen) groupRank.set(f.k,nextGroupRank++);
  const ordered=[...groups.entries()].sort((a,b)=>groupRank.get(a[0])-groupRank.get(b[0])).map(e=>({g:e[1],h:heads.get(e[0]),cloud:cloudBy.get(e[0])||[]}));
  const list=document.getElementById('ag-list');
  list.innerHTML=ordered.length===0 ? '<div class="ag-empty">No agents running</div>' : ordered.map(({g,h,cloud})=>
    `<div class="ag-proj" title="${escAttr(h.proot)}"><b>${esc(h.projName||h.name)}</b>${g.length?`<span>${g.length}</span>`:''}</div>`+g.map(v=>{
      const title=ticketTitle(v.pid,v.ticket), time=sessionTime(v);
      const inView=!!v.pid && v.pid===activeTab && (v.ticket||v.scratch)===boardActive.get(activeTab) && document.getElementById('view-'+activeTab)?.classList.contains('active');   // t-7456
      // t-d0ed: one line (icon, name, agent type, age, state glyph). The tooltip is the title alone (the glyph, type and age are on the row);
      // the detail the old three lines carried is the accessible name, so a screen reader still gets state, time, meter and signal.
      const tip=title||v.scrTitle||(v.scratch?'Scratch session':v.ticket);
      const su=v.suUntilMs!==null ? suLine(v.suUntilMs,Date.now()) : '';
      const aria=[(title||v.scrTitle||v.ticket||'Scratch session')+': '+agentLine(v), time.tip, su?'full shell on':'', v.meter, v.signal?'state from: '+v.signal:''].filter(Boolean).join(' \u00b7 ');
      const name=v.ticket?`<span class="ag-id">${esc(v.ticket)}</span><span class="ag-d">${esc(title)}</span>`:(v.scratch?esc(v.scrTitle||'Scratch session'):'<span class="ag-none">no ticket</span>');
      const icon=v.scratch?scratchIcon(v.agent):agentMark(v.agent);
      return `<button class="ag-row st st-${v.state}${inView?' on':''}"${inView?' aria-current="true"':''} data-i="${rail.indexOf(v)}" title="${escAttr(tip)}" aria-label="${escAttr(aria)}">`+
      `<span class="ag-i">${icon}</span>`+
      `<span class="ag-t1">${name}</span>`+
      `<span class="ag-at">${esc(agentName(v.agent))}</span>`+
      `<span class="ag-age">${esc(v.elapsed===null?'\u2013':ageShort(v.elapsed))}</span>`+
      `<span class="ag-g">${stateGlyph(v.state)}</span>`+
      (su?`<span class="ag-su${v.suUntilMs-Date.now()<=30000?' warn':''}" data-su="${v.suUntilMs}">${esc(su)}</span>`:'')+`</button>`;
    }).join('')+cloudHtml(cloud)
  ).join('');
  syncSharedWarnings(views);
  list.querySelectorAll('.ag-cloud').forEach(b=>b.addEventListener('click',()=>openCloudRow(b.dataset.cloud)));
  list.querySelectorAll('.ag-row:not(.ag-cloud)').forEach(b=>{
    const v=rail[+b.dataset.i];
    b.addEventListener('click',()=>openSessionInTab(v));
    // t-3c9a: Open / Save & End / Kill — right-click, or Shift+F10 / the ContextMenu key on the focused row.
    b.addEventListener('contextmenu',e=>{ e.preventDefault(); openSessionMenu(v,e.clientX,e.clientY); });
    b.addEventListener('keydown',e=>{
      if(!(e.key==='ContextMenu'||(e.key==='F10'&&e.shiftKey))) return;
      e.preventDefault(); const r=b.getBoundingClientRect(); openSessionMenu(v,r.left+24,r.bottom-4);
    });
  });
  // Projects cards: counts by state.
  for(const p of getProjects()){
    const sel=window.CSS&&CSS.escape?CSS.escape(p.id):p.id;
    const meta=document.querySelector('.meta[data-stats="'+sel+'"]');
    if(!meta) continue;
    const mine=views.filter(v=>_projKey(v.proot)===_projKey(p.path));
    const counts=new Map();
    for(const v of mine) counts.set(v.short,(counts.get(v.short)||0)+1);
    meta.querySelector('[data-f="sessions-row"]').hidden=mine.length===0;
    meta.querySelector('[data-f="sessions"]').textContent=[...counts].map(([k,n])=>n+' '+k).join(' \u00b7 ');
  }
  paintStopped();
  adminViews=views;
  renderAdminSessions(views);
  if(interrupted.length) renderInterrupted();   // t-d9e6: ticket titles arrive late
}
export function openCloseWarn(id){
  pendingCloseId=id;
  const t=openTabs.find(x=>x.id===id);
  const msg=document.getElementById('closeWarnMsg');
  if(msg && t) msg.textContent='“'+t.name+'” has a live agent session. Closing it will end the session. Save the sprint state first, or keep working.';
  document.getElementById('closeWarn').classList.add('show');
}
export function hideCloseWarn(){ pendingCloseId=null; document.getElementById('closeWarn').classList.remove('show'); }
// Save & End (save=true) or End without saving (save=false): drive the board's
// EXISTING daemon save-and-end / end flow via a same-origin postMessage into the
// tab's board iframe (the board owns the terminal + session token). The daemon
// stays the sole PTY owner — the shell never talks to the daemon session API.
export function confirmCloseTab(save){
  const id=pendingCloseId;
  document.getElementById('closeWarn').classList.remove('show');
  pendingCloseId=null;
  if(!id) return;
  const v=document.getElementById('view-'+id);
  const ifr=v&&v.querySelector('iframe');
  if(!(ifr&&ifr.contentWindow)){ _removeTab(id); return; }  // no board frame — just close
  try{ ifr.contentWindow.postMessage({source:'canon-cockpit-shell', type: save?'save-and-end':'end'}, location.origin); }catch(e){}
  // Do NOT remove the tab yet — the board runs the save/end turn against the
  // daemon (up to ~90s) inside this iframe; tearing it down now would orphan
  // the session (the exact bug this guard prevents). Mark it closing; the
  // poller removes the tab once its daemon session actually ends.
  closingTabs.add(id);
  toast(save?'Saving & ending session…':'Ending session…');
  setTimeout(pollSessions, 800);
}

// t-2d2e: a board's Cockpit-sessions row for ANOTHER project asks the shell to
// open that project's tab, then hands the ticket to that tab's board. Same-origin
// only, sender must be one of our tab iframes, and the ticket id shape is checked
// on both hops (the board re-checks before openCockpit).
export const TICKET_ID_RE=/^t-[a-z0-9]{4}$/;
// t-47f1: scratch sessions — an agent in a project with no ticket. The shell mints the id.
export const SCRATCH_ID_RE=/^s-[a-z0-9]{4}$/;
// t-8d72: the Git status icon on a project card (a branch: three nodes and a curve).
export const GIT_ICON='<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><line x1="6" y1="3" x2="6" y2="15"/><circle cx="18" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M18 9a9 9 0 0 1-9 9"/></svg>';
// t-f553: a scribble and a pencil, the scratch session mark on the rail, Admin and the Scratch buttons.
export const TERMINAL_ICON='<svg class="scr-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" role="img" aria-label="Terminal"><rect x="2.5" y="3.5" width="19" height="17" rx="2.5"/><path d="M2.5 8.5h19"/><path d="M8.5 12.5l3 2.5-3 2.5"/></svg>';
// A Terminal is a scratch session whose agent is "term": it gets the Terminal button's icon, not the pencil.
// A scratch session shows its agent's mark with the pencil as a badge (t-f553's "no ticket" cue); a Terminal keeps its own icon; no agent yet
// (the picker is still up) is the plain pencil.
export const scratchIcon=agent=>agent==='term'?TERMINAL_ICON:!agent?SCRATCH_ICON:
  `<span class="scr-id" role="img" aria-label="Scratch session">${agentMark(agent)}${SCRATCH_ICON.replace('class="scr-ico"','class="scr-ico scr-badge" aria-hidden="true"').replace(' role="img" aria-label="Scratch session"','')}</span>`;
export const SCRATCH_ICON='<svg class="scr-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" role="img" aria-label="Scratch session"><path d="M1.5 19c1.2-1.5 2.3-1.5 3.3 0s2.2 1.5 3.3 0 2-1 2.9.2"/><path d="M19.3 3.9a1.9 1.9 0 0 1 2.7 2.7L12.3 16.3l-3.6 1 1-3.6z"/><path d="M17.6 5.6l2.7 2.7"/></svg>';
// t-f553: scratch tabs each board has open, keyed by project id — shown on the rail before
// their agent starts (the daemon only reports running sessions).
export const boardScratch=new Map();
function newScratchId(){
  const a='abcdefghijklmnopqrstuvwxyz0123456789', b=new Uint8Array(4);
  crypto.getRandomValues(b);
  return 's-'+[...b].map(x=>a[x%36]).join('');
}
export function startScratch(projectId, offer){
  const proj=getProjects().find(p=>p.id===projectId);
  if(!proj) return;
  // t-e162: always a new session — several per project, each extra one in its own worktree;
  // reopening an existing scratch is the Agents row's job.
  openSessionInTab({proot:proj.path, scratch:newScratchId(), offer});
}
export const _projKey=p=>String(p||'').replace(/\\/g,'/').replace(/\/+$/,'').toLowerCase();
// t-565f: sessions's load-time code, run once at the end (the module version keeps it in initSessions()).
export function initSessions(){
try{ hiddenHere=new Set(JSON.parse(localStorage.getItem(HIDE_KEY)||'[]')); }catch(e){}
startCloudPolling();
}
