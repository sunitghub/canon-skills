// t-3c9a: Reap now / Kill a session from the shell (the Agents row menu and Admin). The shell holds no daemon token
// (t-ddc8): it frames the daemon's /relay page hidden and asks it, by postMessage, to call /end-session. The daemon
// re-checks everything; the shell re-checks the session after the confirm so an answer about one state can't act on another.
import { cockpitConfirm, toast } from './cockpit-core.js';
import { fetchSessions } from './sessions-api.js';
import { openMenu, openSessionInTab } from './cockpit-tabs.js';
import { _projKey, fmtDur, pollSessions, sessionView, ticketTitle } from './cockpit-sessions.js';
import { getProjects } from './cockpit-projects.js';

let relay=null;          // {frame, origin, ready: Promise}
const pending=new Map(); // request id -> resolve
let seq=0;
const RELAY_TIMEOUT=10000;

function mountRelay(){
  if(relay) return relay.ready;
  const ready=(async()=>{
    const ck=await (await fetch('/api/cockpit')).json();
    if(!ck||!ck.running||!ck.addr) throw new Error('The Cockpit daemon isn\u2019t running.');
    const frame=document.createElement('iframe');
    frame.id='end-relay'; frame.hidden=true; frame.setAttribute('aria-hidden','true'); frame.tabIndex=-1;
    frame.src='http://'+ck.addr+'/relay';
    relay.frame=frame; relay.origin='http://'+ck.addr;
    await new Promise((res,rej)=>{ frame.addEventListener('load',res,{once:true}); frame.addEventListener('error',rej,{once:true}); document.body.appendChild(frame); });
  })();
  relay={frame:null, origin:'', ready};
  ready.catch(dropRelay);   // try again next time
  return ready;
}
window.addEventListener('message',e=>{
  if(!relay||!relay.frame||e.source!==relay.frame.contentWindow||e.origin!==relay.origin) return;
  const d=e.data;
  if(!d||d.source!=='canon-relay'||d.type!=='end-session-result'||!pending.has(d.id)) return;
  pending.get(d.id)({status:d.status, text:String(d.text||'')}); pending.delete(d.id);
});
function dropRelay(){ if(relay&&relay.frame) relay.frame.remove(); relay=null; }
function sendOnce(v,mode){
  const id='e'+(++seq)+'-'+Date.now();
  return new Promise(res=>{
    const t=setTimeout(()=>{ if(pending.delete(id)) res({status:0, timedOut:true, text:'The Cockpit daemon didn\u2019t answer. If it is older than this page, restart it from Admin.'}); },RELAY_TIMEOUT);
    pending.set(id,r=>{ clearTimeout(t); res(r); });
    relay.frame.contentWindow.postMessage({source:'canon-cockpit-shell', type:'end-session', id, session:v.sid, ticket:v.ticket||v.scratch, project_root:v.proot, mode}, relay.origin);
  });
}
async function sendEnd(v,mode){
  for(let attempt=0;;attempt++){
    try{ await mountRelay(); }catch(err){ return {status:0, text:err.message||'The Cockpit daemon isn\u2019t reachable.'}; }
    const r=await sendOnce(v,mode);
    // A relay framed before a daemon restart holds the old boot token (401), or its fetch never reached a daemon
    // (status 0 from the relay itself): nothing was done, so drop it and try once more with a fresh one (break-it).
    // No answer at all is different: the daemon may have acted, so don't resend (review) — only re-frame next time.
    if(r.timedOut){ dropRelay(); return r; }
    if((r.status===401||r.status===0)&&attempt===0){ dropRelay(); continue; }
    return r;
  }
}

// A scratch session can't be resumed, so once Kill or Reap now has ended it its chip in the project's board closes too
// (user, t-3c9a). The project tab and any ticket cockpit stay open.
function closeScratchChip(v){
  const proj=getProjects().find(p=>_projKey(p.path)===_projKey(v.proot)); if(!proj) return;
  const f=document.querySelector('#view-'+(window.CSS&&CSS.escape?CSS.escape(proj.id):proj.id)+' iframe');
  if(f){ try{ f.contentWindow.postMessage({source:'canon-cockpit-shell', type:'close-scratch', id:v.scratch}, location.origin); }catch(e){} }
}

// What the idle reaper would act on: a live session at its prompt. Never needs-you or working (the daemon says why).
export function canReap(v){ return !!v.sid && v.agent!=='term' && (v.state==='idle'||v.state==='done'); }   // a Terminal has nothing to save, so Reap now would only be Kill
export function canKill(v){ return !!v.sid; }
function reapWhyNot(v){
  if(!v.sid) return 'Not started yet';
  if(v.agent==='term') return 'A Terminal has nothing to save \u2014 use Kill';
  if(v.state==='needs-you') return 'Waiting on you \u2014 answer it first';
  if(v.state==='working') return 'Working \u2014 the agent isn\u2019t at its prompt';
  return '';
}
function sessionName(v){
  if(v.ticket){ const t=ticketTitle(v.pid,v.ticket); return v.ticket+(t?' '+t:''); }
  return v.scrTitle||'Scratch session';
}

export async function confirmEnd(v,mode){
  const name=sessionName(v), where=(v.projName||v.name)+' \u00b7 '+v.agent;
  const scratchNote=' Uncommitted changes stay in the folder and are noted in HANDOFF.md ## Scratch.';
  // t-89b1: the re-check and the end request run inside the confirm, whose OK spins until the daemon answers
  let msg='';
  const action=async()=>{
    // Re-check after the confirm: the session may have ended, or started working or asking, while the dialog was open.
    const { answered, rows } = await fetchSessions();
    if(!answered){ msg='Couldn\u2019t check \u201c'+name+'\u201d with the Cockpit daemon; nothing was ended.'; return; }
    const now=rows.map(sessionView).find(x=>x.sid===v.sid);
    if(!now){ msg='\u201c'+name+'\u201d has already ended.'; return; }
    if(mode==='reap'&&!canReap(now)){ msg='Can\u2019t reap \u201c'+name+'\u201d now: '+reapWhyNot(now).toLowerCase()+'.'; return; }
    const r=await sendEnd(now,mode);
    if(r.status===200||r.status===202){
      let note='';
      try{ note=JSON.parse(r.text).note_error||''; }catch(e){}
      msg=mode==='kill' ? 'Killed \u201c'+name+'\u201d.'+(note?' '+note:'') : 'Reaping \u201c'+name+'\u201d: saving, then ending.';
      if(now.scratch) closeScratchChip(now);
    } else msg=r.status===0 ? r.text : 'Didn\u2019t '+(mode==='kill'?'kill':'reap')+' \u201c'+name+'\u201d: '+(r.text.trim()||('error '+r.status));
  };
  const ok=mode==='kill'
    ? await cockpitConfirm({title:'Kill \u201c'+name+'\u201d?', okLabel:'Kill', danger:true, focusCancel:true, busyLabel:'Killing\u2026', action,
        body:'Ends '+where+' now, without saving.'+(v.scratch?scratchNote:' Anything the agent hasn\u2019t written down is lost.')})
    : await cockpitConfirm({title:'Reap \u201c'+name+'\u201d now?', okLabel:'Reap now', busyLabel:'Reaping\u2026', action,
        body:v.scratch ? 'Ends '+where+' now, as the idle reaper would.'+scratchNote
          : 'Asks '+where+' to save its state, then ends it \u2014 what the idle reaper would do'+(v.reapIn!==null?' in '+fmtDur(v.reapIn):'')+'.'});
  if(!ok) return;
  if(msg) toast(msg);
  pollSessions();
}

// The Agents row menu (right-click, Shift+F10 or the ContextMenu key).
export function openSessionMenu(v,x,y){
  const why=reapWhyNot(v);
  // Name the session the menu acts on (user: from a tab with ctrl+. t, nothing else on screen says which).
  const head=v.ticket ? sessionName(v) : (v.scrTitle||'Scratch session')+(v.scratch?' \u00b7 '+v.scratch:'');
  openMenu([
    {head, sub:[v.projName||v.name, v.agent, v.short].filter(Boolean).join(' \u00b7 ')},
    {sep:true},
    {label:'Open', fn:()=>openSessionInTab(v)},
    {label:'Reap now', hint:'save & end', disabled:!canReap(v), title:why||'Do now what the idle reaper would do', fn:()=>confirmEnd(v,'reap')},
    {sep:true},
    {label:'Kill\u2026', hint:'no save', danger:true, disabled:!canKill(v), title:canKill(v)?'End now, without saving':'Not started yet', fn:()=>confirmEnd(v,'kill')},
  ],x,y);
}

// Prefix then t (t-3c9a): the menu for a project tab's agent session, under that tab. id is the session the tab's
// board has open (a ticket or scratch id, or '' for none); with none open, a project with one live session uses it.
export async function openTabSessionMenu(pid,id){
  const proj=getProjects().find(p=>p.id===pid); if(!proj) return;
  const { answered, rows } = await fetchSessions();
  if(!answered){ toast('Couldn\u2019t reach the Cockpit daemon.'); return; }
  const here=rows.map(sessionView).filter(v=>v.sid&&_projKey(v.proot)===_projKey(proj.path));
  const v=(id&&here.find(x=>x.ticket===id||x.scratch===id))||(here.length===1?here[0]:null);
  if(!v){ toast(here.length ? 'Several agent sessions in '+proj.name+': open one in this tab, or right-click its row under Agents.' : 'No agent session in '+proj.name+'.'); return; }
  const tab=document.querySelector('.tab.project[data-tab="'+(window.CSS&&CSS.escape?CSS.escape(pid):pid)+'"]');
  const r=tab?tab.getBoundingClientRect():{left:240,bottom:40};
  openSessionMenu(v,r.left,r.bottom+4);
}
