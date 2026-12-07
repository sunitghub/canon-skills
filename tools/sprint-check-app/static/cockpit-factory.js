// t-9641: the Cockpit shell's Factory page (per project; GitHub moved here from Admin, t-90a3). Declarations only:
// the load-time code is initFactory(), which cockpit-main.js runs in order once every module has loaded.
import { esc, escAttr, toast } from './cockpit-core.js';
import { withBusy } from './busy.js';
import { activeTab, isProjectTab, openProject } from './cockpit-tabs.js';
import { getProjects } from './cockpit-projects.js';
import { showView } from './cockpit-views.js';
import { loadPipeline } from './cockpit-pipeline.js';

// ── Doctor cache ─────────────────────────────────────────────────────────
// `tkt github-doctor --json` via GET /api/github/doctor, the one readiness source (t-90a3). gh runs per check, so each
// project's answer is fetched once per shell load (the Projects card and this page share it) and again only on
// Check again, never on a poll.
const doctors=new Map();   // project id -> Promise<{ok, doctor?, output?}>
let doctorQueue=Promise.resolve();   // one doctor at a time: a page of cards never starts N gh runs at once
function fetchDoctor(pid, force){
  if(force || !doctors.has(pid)){
    const run=()=>fetch('/api/github/doctor?project='+encodeURIComponent(pid))
      .then(r=>r.ok?r.json():{ok:false,output:'HTTP '+r.status}, e=>({ok:false,output:String(e.message||e)}));
    const p=doctorQueue.then(run,run)
      .then(res=>{ if(!(res&&res.ok&&res.doctor)) doctors.delete(pid); return res; });   // a failed read is tried again next time
    doctors.set(pid,p); doctorQueue=p;
    return p;
  }
  return doctors.get(pid);
}
function checksOf(res){ return res&&res.ok&&res.doctor&&Array.isArray(res.doctor.checks)?res.doctor.checks:null; }

// The Projects card's Factory row (t-9641): "GitHub ready · agentic off ›", "GitHub needs setup · …", or muted
// "Not set up" when the project has no GitHub origin. The agentic line is not built yet, so it always reads off.
function factoryRow(res){
  const checks=checksOf(res);
  if(!checks) return {text:'GitHub · could not check ›', muted:true};
  if(checks.some(c=>(c.id==='origin'||c.id==='repo')&&c.status==='bad')) return {text:'Not set up', muted:true};
  return {text:(checks.some(c=>c.status==='bad')?'GitHub needs setup':'GitHub ready')+' · agentic off ›', muted:false};
}
export function fillCardFactory(pid, el){
  const v=el.querySelector('[data-f="factory"]');
  if(!v) return;
  fetchDoctor(pid,false).then(res=>{ const r=factoryRow(res); v.textContent=r.text; v.classList.toggle('muted',r.muted); });
}
function refreshCardRow(pid){
  const el=document.querySelector('.meta[data-stats="'+(window.CSS&&CSS.escape?CSS.escape(pid):pid)+'"]');
  if(el) fillCardFactory(pid,el);
}

// ── The Factory project (t-6276) ─────────────────────────────────────────
// One owner for the project Factory's GitHub and Pipeline tabs (and desktop Settings' Project tab) show. Both selects are views:
// their change handlers call the setter, and the canon-factory-project subscribers write .value back from the getter.
let facPid='';
export function factoryProject(){   // an empty or deregistered value falls back to the active project tab, else the first project
  const projects=getProjects();
  if(!projects.some(p=>p.id===facPid)) facPid=(isProjectTab(activeTab)&&projects.some(p=>p.id===activeTab)?activeTab:(projects[0]&&projects[0].id))||'';
  return facPid;
}
export function setFactoryProject(pid){   // the only writer: refuses an unknown or unchanged id; the event carries no data, readers call the getter
  if(pid===factoryProject()||!getProjects().some(p=>p.id===pid)) return false;
  facPid=pid;
  document.dispatchEvent(new CustomEvent('canon-factory-project'));
  return true;
}
const shown=id=>{ const el=document.getElementById(id); return !!el&&el.offsetParent!==null; };   // rendered: desktop Settings keeps hidden=false inside a hidden page

// ── Factory > GitHub ─────────────────────────────────────────────────────
let ghPid=null, ghDoctor=null, ghGen=0;
// t-24b1: a board's "GitHub · set up first" row, or a Projects card's Factory row, asks for that project's checks.
export function openFactoryGithub(pid){ ghPid=null; setFactoryProject(pid); facTab('gh'); showView('factory'); }   // ghPid first: one fresh read, whether or not the project changed
export function loadFactory(){   // opening the Factory page loads the tab that is showing
  const a=document.querySelector('[data-fac-tab][aria-selected="true"]'), w=a&&a.dataset.facTab;
  if(w==='pipe') loadPipeline(true); else if(w!=='line') ghLoad(false);
}
export function ghPickProject(){   // t-4bbd: desktop Settings' Project picker is this select, moved

  const sel=document.getElementById('fac-gh-project'), projects=getProjects(), pid=factoryProject();
  sel.innerHTML=projects.map(p=>`<option value="${escAttr(p.id)}">${esc(p.name)}</option>`).join('');
  sel.value=pid;
  const p=projects.find(x=>x.id===pid);
  document.getElementById('fac-gh-proj').innerHTML=p?`Project <b>${esc(p.name)}</b> · <code>${esc(p.path)}</code><span class="fac-proj-note">These settings apply to this project only.</span>`:'No project registered.';
  return sel.value;
}
async function ghLoad(force){
  const pid=ghPickProject();
  if(!pid || (!force && pid===ghPid)) return;
  ghPid=pid; const gen=++ghGen;
  // the one spinner (.spin), in the header and, through withBusy, on the button; the rows stay until the answer lands
  const again=document.getElementById('fac-gh-recheck');
  document.getElementById('fac-gh-count').innerHTML='<span class="spin" aria-hidden="true"></span>Checks · checking…';
  intakeWaiting('Checking…');
  const res=await withBusy(again,'Checking…',()=>fetchDoctor(pid,force));
  if(gen!==ghGen) return;
  if(force) refreshCardRow(pid);
  ghDoctor=res.ok&&res.doctor?res.doctor:null;
  if(!ghDoctor) ghPid=null;   // a failed read is tried again the next time Factory opens
  ghRender(res);
  intakeLoad(pid,gen);
}
function ghRender(res){
  const box=document.getElementById('fac-gh-checks'), count=document.getElementById('fac-gh-count');
  if(!ghDoctor){ count.textContent='Checks'; document.getElementById('fac-gh-copy-domains').disabled=document.getElementById('fac-gh-copy-script').disabled=true; box.innerHTML=`<div class="gh-row gh-bad"><i></i><em class="gh-n"></em><div><b>Could not run the checks</b><pre>${esc(res.output||'')}</pre></div></div>`; return; }
  const checks=ghDoctor.checks||[];
  // t-d287: only required checks count toward ready; an optional one (the test command) is said apart, never as ready or as missing
  const req=checks.filter(c=>!c.optional), opt=checks.length-req.length;
  count.textContent=opt?`Checks · ${req.filter(c=>c.status!=='bad').length} of ${req.length} required ready · ${opt} optional`
    :`Checks · ${req.filter(c=>c.status!=='bad').length} of ${req.length} ready on this machine`;   // t-32f9: the cloud setup is not one of them
  // t-d287: a check with a group is a sub-step of the step it opens: 2.1, 2.2, 2.3 (the grouping comes from the doctor, not from ids)
  let top=0, sub=0, lastg='';
  const labels=checks.map(c=>{ if(c.group){ if(c.group===lastg) sub++; else { top++; sub=1; } lastg=c.group; return top+'.'+sub; } lastg=''; top++; sub=0; return top+'.'; });
  box.innerHTML=checks.map((c,i)=>{
    const f=c.fix||{};
    const fix=f.cmd?`<code>${esc(f.cmd)}</code><button type="button" class="btn b-primary" data-gh-copy="${escAttr(f.cmd)}">Copy</button>`
      :/^https:\/\//.test(f.url||'')?`<a href="${escAttr(f.url)}" target="_blank" rel="noopener">${esc(f.url)} \u2197</a>`:'';
    // numbered like the steps below; the fix sits under the text so a long command never squeezes the title
    return `<div class="gh-row gh-${escAttr(c.status)}" data-check="${escAttr(c.id)}"><i></i><em class="gh-n">${esc(labels[i])}</em><div><b>${esc(c.title)}</b><span>${esc(c.detail||'')}</span>${fix?`<div class="gh-fix">${fix}</div>`:''}</div></div>`;
  }).join('');
  const cloud=ghDoctor.cloud||{};
  document.getElementById('fac-gh-copy-domains').disabled=!(cloud.domains||[]).length;
  document.getElementById('fac-gh-copy-script').disabled=!cloud.setup_script;
  document.getElementById('fac-gh-domains').innerHTML=(cloud.domains||[]).map(d=>`<code>${esc(d)}</code>`).join('');
}
function ghCopy(text){
  try{ navigator.clipboard.writeText(text).then(()=>toast('Copied'),()=>toast('Copy failed')); }catch(e){ toast('Copy failed'); }
}

// ── Intake (t-9641) ──────────────────────────────────────────────────────
// GET /api/github/intake: `tkt sync-issues --dry-run --json` (issues labelled canon that no ticket links to yet) and the
// newest github.synced event. Issue titles and event values are untrusted: text only, through esc().
function intakeWaiting(html){ document.getElementById('fac-in-wait').innerHTML=html; }
async function intakeLoad(pid, gen){
  const repo=document.getElementById('fac-in-repo'), last=document.getElementById('fac-in-last');
  repo.textContent=last.textContent='—';
  if(!ghDoctor || (ghDoctor.checks||[]).some(c=>c.status==='bad')){
    intakeWaiting('Unavailable until the checks above pass. GitHub Sync on the board is disabled meanwhile.');
    return;
  }
  intakeWaiting('Checking…');
  let res;
  try{ const r=await fetch('/api/github/intake?project='+encodeURIComponent(pid)); res=r.ok?await r.json():{ok:false,output:'HTTP '+r.status,old:r.status===404}; }
  catch(e){ res={ok:false,output:String(e.message||e)}; }
  if(gen!==ghGen) return;
  const ls=res&&res.last_synced;
  if(ls&&ls.ts){
    const n=+ls.count, when=new Date(ls.ts);
    last.textContent=(isNaN(when)?ls.ts:when.toLocaleString())+' · '+n+' ticket'+(n===1?'':'s')+' made';
  } else last.textContent=res&&res.ok?(res.keep_days?'none in the last '+Number(res.keep_days)+' days':'never'):'—';   // a failed read is not "never" (t-f053)
  const d=res&&res.ok&&res.intake;
  // a 404 is a board started before this route existed (the page files are newer than the running binary)
  if(!d){ intakeWaiting(res&&res.old?'This board is older than the page. Restart <code>canon</code> (Ctrl+C, then <code>canon</code>) to read the waiting issues.':`<pre>${esc((res&&res.output)||'')}</pre>`); return; }
  repo.textContent=String(d.repo||'—')+' (origin)';
  const w=Array.isArray(d.waiting)?d.waiting:[];
  // t-9955: labelled issues Sync skips (a ticket already links to them, canon sent them, or t-fe22 their author is not trusted) are named, so Waiting's count reads true
  const k=Array.isArray(d.skipped)?d.skipped:[];
  const skipped=!k.length?'':`<div class="fac-skipped">${k.length} skipped: `+k.map(x=>{
    const m=/^already (t-[0-9a-z]+)$/.exec(String(x.reason||''));
    return `#${esc(String(x.issue))} (${esc(m?m[1]:String(x.reason||''))})`;
  }).join(', ')+'</div>';
  intakeWaiting((!w.length?'No open issue labelled <code>canon</code> is waiting.'
    :`${w.length} open issue${w.length===1?'':'s'} labelled <code>canon</code>:<ul class="fac-wait">`+
      w.map(i=>`<li><b>#${esc(String(i.issue))}</b> ${esc(String(i.title||''))}</li>`).join('')+'</ul>')+skipped);
}

// ── Tabs ─────────────────────────────────────────────────────────────────
export function facTab(which){
  document.querySelectorAll('[data-fac-tab]').forEach(t=>{
    const on=t.dataset.facTab===which;
    t.classList.toggle('active',on); t.setAttribute('aria-selected',String(on)); t.tabIndex=on?0:-1;
  });
  document.getElementById('fac-gh').hidden=which!=='gh';
  document.getElementById('fac-pipe').hidden=which!=='pipe';   // t-3a58
  document.getElementById('fac-line').hidden=which!=='line';
  if(which==='gh') ghLoad(false);   // follows the project the Pipeline tab may have changed
  if(which==='pipe') loadPipeline(true);   // t-c543: Admin's model and the file are read again on every visit
}

// t-a811: Factory › GitHub's workflow as a looping flowchart: one box lit, its text below, Next/Back, and Play (one stage every
// FLOW_STEP_MS, looping) that any other control stops. The step text comes from the list (#gh-steps), which stays in the DOM.
export const FLOW_STEP_MS=3000;   // user, 2026-11-17: 3 s per stage
let flowAt=0, flowPlay=0, flowLeft=0;
function flowSteps(){ return [...document.querySelectorAll('#gh-steps > li')]; }
function flowRender(){
  const steps=flowSteps(), flow=document.getElementById('gh-flow'), note=document.getElementById('gh-flow-note');
  if(!steps.length || !flow || !note) return;
  flow.innerHTML=steps.map((li,i)=>`<span class="gh-flow-box${i===flowAt?' on':''}" data-i="${i}"><b>${esc((li.querySelector('b')||li).textContent.replace(/\.$/,''))}</b></span>`+(i<steps.length-1?'<span class="gh-flow-arrow">&rarr;</span>':'')).join('')
    +'<span class="gh-flow-loop" title="and back to the first step">&#8635; back to '+esc((steps[0].querySelector('b')||steps[0]).textContent.replace(/\.$/,''))+'</span>';
  note.innerHTML=`<span class="gh-flow-n">${flowAt+1} of ${steps.length}</span> `+steps[flowAt].innerHTML;
  flowPlayLabel();
}
// the Play button's own label: the tick changes only this, so the aria-live step note is not re-announced every second
function flowPlayLabel(){
  const play=document.getElementById('gh-flow-play'); if(!play) return;
  play.textContent=flowPlay ? `❚❚ Pause · ${flowLeft}s` : '▶ Play'; play.setAttribute('aria-pressed',String(!!flowPlay));
}
export function flowGo(d){ const n=flowSteps().length; if(!n) return; flowAt=((flowAt+d)%n+n)%n; flowRender(); }
function flowStop(){ if(flowPlay){ clearInterval(flowPlay); flowPlay=0; } flowRender(); }
function flowToggle(){
  if(flowPlay){ flowStop(); return; }
  flowLeft=FLOW_STEP_MS/1000;
  flowPlay=setInterval(()=>{
    if(!document.getElementById('gh-flow')?.offsetParent){ flowStop(); return; }   // the Factory tab left: Play stops, it never runs unseen
    flowLeft--; if(flowLeft<=0){ flowLeft=FLOW_STEP_MS/1000; flowGo(1); } else flowPlayLabel();
  },1000);
  flowRender();
}
function initFlow(){
  const by=id=>document.getElementById(id);
  if(!by('gh-flow')) return;
  by('gh-flow-next').addEventListener('click',()=>{ flowStop(); flowGo(1); });
  by('gh-flow-back').addEventListener('click',()=>{ flowStop(); flowGo(-1); });
  by('gh-flow-play').addEventListener('click',flowToggle);
  by('gh-flow-all').addEventListener('click',()=>{ flowStop(); const ol=by('gh-steps'), open=ol.hidden; ol.hidden=!open; by('gh-flow-all').setAttribute('aria-expanded',String(open)); by('gh-flow-all').textContent=open?'Hide steps':'All steps'; });
  flowRender();
}

// t-9641: factory's load-time code, run once at the end.
export function initFactory(){
document.addEventListener('DOMContentLoaded',()=>{
  initFlow();
  document.querySelectorAll('[data-fac-tab]').forEach(t=>{
    t.addEventListener('click',()=>facTab(t.dataset.facTab));
    t.addEventListener('keydown',e=>{   // Left and Right walk the tabs in order and wrap (t-3a58: three of them now)
      if(e.key!=='ArrowLeft'&&e.key!=='ArrowRight') return;
      e.preventDefault();
      const tabs=[...document.querySelectorAll('[data-fac-tab]')], i=tabs.indexOf(t);
      const next=tabs[(i+(e.key==='ArrowRight'?1:-1)+tabs.length)%tabs.length];
      facTab(next.dataset.facTab); next.focus();
    });
  });
  document.getElementById('fac-gh-project').addEventListener('change',e=>setFactoryProject(e.target.value));
  document.addEventListener('canon-factory-project',()=>{   // t-6276: both selects follow the owner; only a panel on screen reloads
    const pid=factoryProject();
    for(const id of ['fac-gh-project','fac-pipe-project']){ const sel=document.getElementById(id); if(sel&&[...sel.options].some(o=>o.value===pid)) sel.value=pid; }
    if(shown('fac-gh')) ghLoad(false);
    if(shown('fac-pipe')) loadPipeline(false);
  });
  document.getElementById('fac-gh-recheck').addEventListener('click',()=>ghLoad(true));
  document.getElementById('fac-gh-checks').addEventListener('click',e=>{ const b=e.target.closest('[data-gh-copy]'); if(b) ghCopy(b.dataset.ghCopy); });
  document.getElementById('fac-gh-copy-domains').addEventListener('click',()=>ghCopy(((ghDoctor&&ghDoctor.cloud&&ghDoctor.cloud.domains)||[]).join('\n')));
  document.getElementById('fac-gh-copy-script').addEventListener('click',()=>ghCopy((ghDoctor&&ghDoctor.cloud&&ghDoctor.cloud.setup_script)||''));
  document.getElementById('fac-in-board').addEventListener('click',()=>{
    const p=getProjects().find(x=>x.id===factoryProject());
    if(p) openProject(p.id,p.name);
  });
});
}
