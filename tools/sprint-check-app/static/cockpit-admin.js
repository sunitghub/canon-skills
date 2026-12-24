// t-565f: the Cockpit shell's admin code (was part of cockpit.html's one script). Declarations only: the
// load-time code is initAdmin(), which cockpit-main.js runs in order once every module has loaded.
import { cockpitConfirm, esc, escAttr, fillVersions, IS_DESKTOP, toast as coreToast } from './cockpit-core.js';
// t-3a9c: a save that dropped duplicate presets says so in the toast that follows it (one toast element: a second would hide the
// first); with no toast after the save, the note shows alone
let mtDedupeNote='';
function toast(msg){ if(mtDedupeNote){ msg+=' \u00b7 '+mtDedupeNote; mtDedupeNote=''; } coreToast(msg); }
import { withBusy } from './busy.js';
import { fetchSessions } from './sessions-api.js';
import { scratchIcon, TICKET_ID_RE, _projKey, dismissInterrupted, fmtDur, interrupted, intrProj, intrSince, renderSessionSurfaces, resumeInterrupted, sessionTime, sessionView, setLastSessions, ticketTitle } from './cockpit-sessions.js';
import { openSessionInTab, openTabs } from './cockpit-tabs.js';
import { getProjects } from './cockpit-projects.js';
import { checkName, checkState, isCheck } from './cockpit-pipeline.js';
import { facTab } from './cockpit-factory.js';
import { GROUPS, TAG, groupRows } from './sprint-progress-card.js';
import { showView } from './cockpit-views.js';
import { canKill, canReap, confirmEnd } from './cockpit-end.js';
import { safeMd } from './markdown.js';

export function renderAdminSessions(views){
  const box=document.getElementById('ad-sessions');
  if(!box) return;
  const needs=views.filter(v=>v.state==='needs-you').length;
  document.getElementById('ad-tile-agents').textContent=views.length;
  document.getElementById('ad-tile-needs').textContent=needs;
  if(!views.length && !interrupted.length){ box.innerHTML='<div class="srow snone">No active sessions.</div>'; return; }
  // The board holds no session token (t-391a): Answer/Open jumps to the session's tab, and Save & End / Kill go
  // through the daemon's /relay page (t-3c9a), never a token here.
  box.innerHTML='<div class="ad-table-wrap"><table class="ad-table"><thead><tr>'+
    '<th>State</th><th>Session</th><th></th></tr></thead><tbody>'+
    views.map((v,i)=>{
      const title=ticketTitle(v.pid,v.ticket);
      const dur=sessionTime(v).dur, inSession=dur ? ' \u00b7 '+dur+' in session' : '';
      const dir=!v.cwd || _projKey(v.cwd)===_projKey(v.proot) ? 'main checkout' : (v.cwd.split(/[\\/]/).filter(Boolean).pop()||v.cwd);
      const since=v.since!==null ? ' \u00b7 '+fmtDur(v.since) : '';
      return `<tr class="st st-${v.state}">`+
      `<td title="${escAttr(v.label+(v.signal?' \u00b7 state from: '+v.signal:''))}"><span class="stcell"><span class="sdot"></span>${esc(v.short+since)}</span></td>`+
      `<td class="sess"><div class="s1" title="${escAttr(title)}">${v.ticket?`<span class="ag-id">${esc(v.ticket)}</span>${esc(title)}`:(v.scratch?`${scratchIcon(v.agent)}${esc(v.scrTitle||'Scratch session')}`:'no ticket')}</div>`+
      `<div class="s2" title="${escAttr(v.proot+' \u00b7 '+v.agent+' \u00b7 '+v.cwd+inSession)}">${esc((v.projName||v.name)+' \u00b7 '+v.agent+' \u00b7 '+dir+inSession)}</div></td>`+
      `<td><div class="acts"><button class="ad-open b-accent${v.state==='needs-you'?' answer':''}" data-i="${i}">${v.state==='needs-you'?'Answer':'Open'}</button>`+
      (canReap(v)?`<button class="ad-end b-danger" data-end="reap" data-i="${i}" title="Ask it to save its state, then end it">Save &amp; End</button>`:'')+
      (canKill(v)?`<button class="ad-end kill b-danger" data-end="kill" data-i="${i}" title="End now, without saving">Kill</button>`:'')+`</div></td></tr>`;
    }).join('')+
    interrupted.map(e=>{
      const proj=intrProj(e), pid=(proj||{}).id||'';
      const title=TICKET_ID_RE.test(e.id)?ticketTitle(pid,e.id):'';
      const who=TICKET_ID_RE.test(e.id)?`<span class="ag-id">${esc(e.id)}</span>${esc(title)}`:`${scratchIcon(e.agent)}${esc(e.agent==='term'?'Terminal':'Scratch session')} <span class="ag-id">${esc(e.id)}</span>`;
      const meta=[proj?proj.name:e.project_root,e.agent,intrSince(e)&&'since '+intrSince(e)].filter(Boolean).join(' \u00b7 ');
      return `<tr class="st st-stopped" data-id="${escAttr(e.id)}">`+
      `<td><span class="stcell"><span class="sdot"></span>stopped</span></td>`+
      `<td class="sess"><div class="s1" title="${escAttr(e.project_root)}">${who}<span class="s1meta">${esc(meta)}</span></div>`+
      (e.resumable!==true&&e.reason?`<div class="s3">${esc('Can\u2019t resume: '+e.reason)}</div>`:'')+`</td>`+
      `<td><div class="acts">${e.resumable===true?`<button class="intr-btn b-accent" data-act="resume" data-id="${escAttr(e.id)}">Resume</button>`:''}<button class="intr-btn b-neutral" data-act="dismiss" data-id="${escAttr(e.id)}">Dismiss</button></div></td></tr>`;
    }).join('')+
    '</tbody></table></div>';
  box.querySelectorAll('.ad-open').forEach(b=>b.addEventListener('click',()=>openSessionInTab(views[+b.dataset.i])));
  box.querySelectorAll('.ad-end').forEach(b=>b.addEventListener('click',()=>confirmEnd(views[+b.dataset.i],b.dataset.end)));
  box.querySelectorAll('.intr-btn[data-id]').forEach(b=>b.addEventListener('click',()=>{
    const e=interrupted.find(x=>x.id===b.dataset.id); if(!e) return;
    if(b.dataset.act==='resume') withBusy(b,'Resuming\u2026',()=>resumeInterrupted(e)); else withBusy(b,'Dismissing\u2026',()=>dismissInterrupted(e.id));
  }));
}

export function fmtUptime(secs){
  secs=parseInt(secs||0,10); if(!secs||secs<0) return '—';
  const h=Math.floor(secs/3600), m=Math.floor((secs%3600)/60);
  if(h>0) return h+'h '+m+'m';
  if(m>0) return m+'m';
  return secs+'s';
}

export async function loadAdmin(){
  mtLoad();   // t-d40b: first, not last: the registry is a local file read, and it used to wait behind the daemon, version and session requests below
  const projects=getProjects();
  const setTxt=(id,val)=>{const e=document.getElementById(id); if(e) e.textContent=val;};
  setTxt('ad-tile-projects',projects.length);
  // daemon health + version + uptime from /api/cockpit (+ /api/version)
  let ck={}, ckRead=false; try{ const r=await fetch('/api/cockpit'); if(r.ok){ ck=await r.json(); ckRead=true; } }catch(e){}
  // t-aa60: the chip is the Cockpit's own state (this page is served, so it runs); the daemon's not-started state lives in its rows
  const st=document.getElementById('ad-status');
  if(ck.running&&ck.stale){ st.className='dstatus stale'; st.textContent='Daemon out of date'; }
  else { st.className='dstatus healthy'; st.textContent='Running'; }
  fillVersions({canon:'ad-ver-canon', board:'ad-ver-board', daemon:'ad-ver-daemon', machine:'ad-machine'});   // not awaited: the uptime rows below must not wait behind two fetches
  document.getElementById('ad-shell-uptime').textContent=fmtUptime(ck.shell_uptime_secs);
  const up=(ck.running_build&&ck.running_build.uptime_secs);
  const upEl=document.getElementById('ad-uptime');
  if(ck.running) upEl.textContent=fmtUptime(up);
  else if(ckRead) upEl.textContent='Not started';
  else upEl.textContent='—';
  // t-ffb9: reflect the daemon's REAL debug_enabled value (from /version via
  // /api/cockpit's running_build) on every poll — never trust only this
  // browser tab's last action, since another tab or a daemon restart could
  // have changed it. Disabled with no running daemon to toggle.
  const dbgToggle=document.getElementById('ad-debug-toggle');
  if(dbgToggle && !dbgToggle.dataset.pending){
    dbgToggle.checked=!!(ck.running_build&&ck.running_build.debug_enabled);
    dbgToggle.disabled=!ck.running;
  }
  // sessions (cross-project) → running agents count + list
  const { rows: sessions } = await fetchSessions();
  setLastSessions(sessions);
  renderSessionSurfaces();
  // t-ade9: a per-state hint under the daemon panel \u2014 "Running" alone doesn't
  // say whether any agent is actually running, which reads as a contradiction
  // once you know the daemon spawns lazily on first Start/Resume.
  const hint=document.getElementById('ad-daemon-hint');
  if(!ckRead){
    hint.textContent='—';   // t-aa60: an unread status must not read as "not started"
  } else if(!ck.running){
    hint.textContent='Daemon: starts with the first session.';   // t-864c (user): short, so the panel stays small
  } else if(sessions.length===0){
    hint.textContent='Daemon is idle \u2014 no agents currently running.';
  } else {
    const needs=sessions.filter(s=>sessionView(s).state==='needs-you').length;
    hint.textContent=sessions.length+' agent'+(sessions.length===1?'':'s')+' running \u00b7 '+needs+' needs you';
  }
  // Active projects = projects currently open in a tab (shell state).
  document.getElementById('ad-tile-active').textContent = openTabs.length;
}

// ── Admin > Model Tiers (t-7e36) ────────────────────────────────────────
// Board-wide registry (not per-project, not daemon state) backing this
// panel and the board's per-ticket Gate-model dropdown. t-8f6d + t-2cc8: one
// default per step and agent, defaults.<step>.<agent>. t-aba6: the steps, the
// agents and every picker's options are the board's (GET /api/admin/model-tiers/
// options, internal/board/modeltiers.go tierOptions); this file renders them.
let mtData=null, mtProvider='anthropic', mtAgent='claude', mtCopilot={models:[],source:'fallback',read_at:''}, mtCopilotErr='', mtCopilotBusy=false, mtOpts={steps:[],agents:[],options:{}};
const MT_PROVIDER_LABEL={anthropic:'Anthropic',openai:'OpenAI'};
// MT_STEP_UI is this page's own wording per step (where it is used, and t-a811's runs tag: your session, fresh subagent or light work); names and roles are the board's.
const MT_STEP_UI={
  plan:{runs:'your session',used:'Used by: a Cockpit session until its plan is approved (research, acceptance criteria, the plan).'},
  build:{runs:'your session',used:'Used by: a Cockpit session after sprint approve (it switches with /model when the turn ends).'},
  close:{runs:'your session',used:'Used by: a Cockpit session once the close begins (sprint pre-gate-check records close.started; it switches with /model when the turn ends): wrapup, security-review, the gate relays and the close records. Never the gates\' own model.'},
  speccheck:{runs:'fresh subagent',used:'Used by: sprint start, before you approve: a fresh agent grades acceptance.md and plan.md. Advisory: it never blocks.'},
  reviewer:{runs:'fresh subagent',used:'Used by: sprint complete step 2, the fresh reviewer.'},
  evaluator:{runs:'fresh subagent',used:'Used by: sprint complete step 3, the binding evaluator. Never a Haiku model.'},
  evaluator2:{runs:'fresh subagent',used:'Used by: sprint complete, after the binding evaluator passes: a second opinion on another model, on high-risk tickets (or Second eval: on). Off until you pick one; never the Evaluator\'s model.'},
  light:{runs:'light work',used:'Used by: explore and orient, light implement steps and Factory Build. Any model; Haiku 5.5 is the default.'}};
const mtRegistryAgent=()=>mtOpts.registry_agent||'claude';   // whose picks are registry ids (the board's registryAgent): the registry cards' Default badge and Remove's holders
const mtStepLabel=st=>(st.seq?st.seq+'. ':'')+st.label+(st.role?` (${st.role})`:'');   // t-864c (user): numbered in the order a sprint runs them
const mtAgentLabel=id=>((mtOpts.agents||[]).find(a=>a.id===id)||{}).label||id;
let mtOptsErr='';
async function mtLoadOptions(){
  try{ const r=await fetch('/api/admin/model-tiers/options'); if(!r.ok) throw new Error(r.status); mtOpts=await r.json(); mtOptsErr=''; }
  catch(e){ mtOptsErr='The model lists could not be loaded from the board; reload the page.'; }
}

async function mtLoad(){
  mtChecksCache={};   // t-1d4a: the check list is read again on every visit (canon may have updated)
  try{ mtData=await (await fetch('/api/admin/model-tiers')).json(); }
  catch(e){ mtData={defaults:{plan:{},build:{},reviewer:{},evaluator:{},light:{}},models:{anthropic:[],openai:[]}}; }
  try{ mtCopilot=await (await fetch('/api/admin/copilot-models')).json(); }catch(e){}
  await mtLoadOptions();
  mtRender();
}

// t-3a9c: one name is one preset (ignoring case and surrounding spaces); a file that already holds duplicates keeps the first of each
function mtDedupePresets(){
  const kept={}, dropped={};
  mtData.my_presets=(mtData.my_presets||[]).filter(p=>{ const k=String(p.name||'').trim().toLowerCase(); if(!(k in kept)){ kept[k]=p.name; return true; } dropped[kept[k]]=(dropped[kept[k]]||0)+1; return false; });
  const parts=Object.entries(dropped).map(([n,c])=>`Removed ${c} duplicate preset${c===1?'':'s'} named ${n}, kept the first`);
  // t-525d: "Custom" and a canon preset's name are reserved (the board refuses them); a saved preset that has one is renamed, never blocking the save
  const reserved=new Set(['custom',...mtCanonPresets().map(p=>String(p.name).trim().toLowerCase())]);
  for(const p of (mtData.my_presets||[])) if(reserved.has(String(p.name||'').trim().toLowerCase())){
    const old=p.name; let n=`${String(old).trim()} (yours)`.slice(-40), k=2;
    while((mtData.my_presets||[]).some(q=>q!==p&&String(q.name||'').trim().toLowerCase()===n.toLowerCase())) n=`${String(old).trim().slice(0,30)} (yours ${k++})`;
    p.name=n; parts.push(`Renamed the preset ${old} to ${n}: that name is reserved`);
  }
  return parts.join('; ');
}
async function mtSave(){
  const note=mtDedupePresets();
  // t-525d: the first save from this page stores the checks tier in effect, so a later pick edit never changes which checks run
  if(!mtCanonPresets().some(p=>p.id===mtData.checks_tier) && mtOpts.checks_tier) mtData.checks_tier=mtOpts.checks_tier;
  try{
    const r=await fetch('/api/admin/model-tiers',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(mtData)});
    const res=await r.json();
    if(!res.ok){ toast(res.error||"Couldn't save — reverting"); await mtLoad(); return false; }
    (res.released||[]).forEach(id=>Object.values(mtData.models).flat().forEach(m=>{ if(m.id===id) delete m.price_only; }));   // t-4ab3: adopted, so the next save from this copy must not bring the flag back
    delete mtData.retired_api_sources;   // t-a324: the file is now written without the retired sources, so the Sources note goes
    await mtLoadOptions();   // a saved card (a new model, a legacy one) changes what the pickers offer
    if(note){ mtDedupeNote=note; setTimeout(()=>{ if(mtDedupeNote){ coreToast(mtDedupeNote); mtDedupeNote=''; } },0); }   // no toast followed the save
    return true;
  }catch(e){ toast("Couldn't reach the board"); await mtLoad(); return false; }
}

function mtSlugify(name,existing,field='id'){
  let base=String(name||'model').toLowerCase().replace(/[^a-z0-9._-]+/g,'-').replace(/^-+|-+$/g,'')||'model';
  let val=base, n=2;
  while(existing.some(m=>m[field]===val)){ val=base+'-'+n; n++; }
  return val;
}
// Only Anthropic's alias field feeds the per-ticket Gate-model dropdown
// (`models.filter(m => m.alias)` in static/board-docs.js) — OpenAI has no equivalent
// consumer yet (t-ef27), so its cards carry no alias field at all.
const MT_ALIAS_PROVIDERS=new Set(['anthropic']);

function mtRender(){
  if(!mtData) return;
  // Defaults: one card per step, for the agent chosen above
  const agentSel=document.getElementById('mt-agent');
  if(agentSel){
    if((mtOpts.agents||[]).length) agentSel.innerHTML=mtOpts.agents.map(a=>`<option value="${escAttr(a.id)}">${esc(a.label)}</option>`).join('');   // the board names the agents
    agentSel.value=mtAgent; agentSel.onchange=()=>{ mtAgent=agentSel.value; mtRender(); };
  }
  mtRenderCopilotRead();
  mtRenderPresets();
  const box=document.getElementById('mt-defaults');
  if(box&&mtOptsErr){ box.innerHTML=`<div class="setting-d" role="alert" id="mt-opts-err">${esc(mtOptsErr)}</div>`; }
  else if(box){
    box.innerHTML=(mtOpts.steps||[]).map(st=>{
      const ui=MT_STEP_UI[st.id]||{}, cur=(mtData.defaults[st.id]||{})[mtAgent]||'';
      const list=((mtOpts.options||{})[st.id]||{})[mtAgent]||[];
      const off=list.filter(o=>o.id===''), models=list.filter(o=>o.id!=='');   // t-864c: Off stands alone, above the model groups
      const groups=[...new Set(models.map(o=>o.group))];
      const opt=o=>`<option value="${escAttr(o.id)}"${o.id===cur?' selected':''}>${esc(o.name+(o.usage?' \u00b7 '+o.usage:'')+(o.saved_only?' (saved, not offered)':''))}</option>`;
      const body=off.map(opt).join('')+(groups.length>1?groups.map(g=>`<optgroup label="${escAttr(g)}">${models.filter(o=>o.group===g).map(opt).join('')}</optgroup>`).join(''):models.map(opt).join(''));
      // t-3425: a checker on the builder's model is allowed, only noted (the step it checks is the board's, steps[].checks)
      const built=st.checks?(mtData.defaults[st.checks]||{})[mtAgent]||'':'';
      const cheapNote=st.id==='plan'?'<div class="setting-d mt-cheap">Two-way tickets on the cheap path (sprint start --quick) fold this step into Start, and their session starts on the Build model. Close keeps its own pick.</div>':'';
      const note=cheapNote+(built&&built===cur?`<div class="setting-d mt-used mt-same">Same model as ${esc(((mtOpts.steps||[]).find(x=>x.id===st.checks)||{}).label||st.checks)}: the check runs on the model that made what it checks.</div>`:'');
      // t-b809 (user): while a preset waits for Apply, each card says what it becomes or that it stays (never disabled: it stays editable)
      const pend=mtPresetPend?(mtOpts.presets||[]).find(p=>p.id===mtPresetPend):null, to=pend?((pend.picks||{})[st.id]||{})[mtAgent]:undefined;
      const will=pend&&to!==undefined&&to!==cur;
      const pendNote=!pend?'':will?`<div class="setting-d mt-pend mt-pend-to">\u2192 ${esc(mtModelName(st.id,mtAgent,to))} on Apply</div>`:'<div class="setting-d mt-pend mt-pend-same">No change</div>';
      return `<div class="mt-default-card${will?' mt-will':''}" id="mt-step-${st.id}"><div class="mt-card-h"><div class="setting-k">${esc(mtStepLabel(st))}</div>${ui.runs?`<span class="mt-runs${ui.runs==='fresh subagent'?' sub':''}">${esc(ui.runs)}</span>`:''}</div><div class="setting-d">${esc(ui.used||'')}</div><div class="mt-picker-row"><div class="mt-picker"><select data-step="${st.id}" data-agent="${mtAgent}" aria-label="${escAttr(mtStepLabel(st)+' model for '+mtAgentLabel(mtAgent))}">${body}</select><span class="mt-prov">${esc(mtAgentLabel(mtAgent))}</span></div>${pendNote}</div>${note}</div>`;   // inside the picker row: the card's subgrid keeps 4 rows
    }).join('');
    box.querySelectorAll('select').forEach(sel=>sel.addEventListener('change',()=>mtSetDefault(sel)));
  }
  // Provider tabs
  const tabs=document.getElementById('mt-tabs');
  tabs.innerHTML=Object.entries(MT_PROVIDER_LABEL).map(([prov,label])=>
    `<div class="mt-tab${prov===mtProvider?' active':''}" data-prov="${prov}">${label} <span style="color:var(--text-dim);font-weight:400">· ${mtActive(prov).length}</span></div>`
  ).join('');
  tabs.querySelectorAll('.mt-tab').forEach(t=>t.addEventListener('click',()=>mtSwitchProvider(t.dataset.prov)));
  // Card grid
  const grid=document.getElementById('mt-grid');
  const models=mtActive(mtProvider);
  const defaultIds=new Set(Object.values(mtData.defaults||{}).map(per=>(per||{})[mtRegistryAgent()]).filter(Boolean));   // registry cards: registry picks only
  const hasAlias=MT_ALIAS_PROVIDERS.has(mtProvider);
  grid.innerHTML = models.map(m=>{
    const badge=defaultIds.has(m.id)?'<span class="mt-badge">Default</span>':'';
    if(m.id===mtEditing) return mtEditCard(m,badge,hasAlias);
    const aliasRow=hasAlias
      ? `<div class="mt-card-id"><span class="mt-alias-label">Gate-model alias</span> <span>${esc(m.alias||'')}</span></div>`
      : '';
    return `<div class="mt-card" data-id="${escAttr(m.id)}">
        <div class="mt-card-top"><span class="mt-card-name">${esc(m.name)}</span>${badge}</div>
        <div class="mt-card-desc">${esc(m.desc||'')}</div>
        <div class="mt-card-id">${esc(m.id)}</div>
        ${aliasRow}
        <div class="mt-card-price"><span>Input/MTok</span><span>$${esc(m.input_price)}</span></div>
        <div class="mt-card-price"><span>Output/MTok</span><span>$${esc(m.output_price)}</span></div>
        ${m.cache_read_rate==null?'':`<div class="mt-card-price mt-card-rate"><span>Cache read × input</span><span>${esc(m.cache_read_rate)}</span></div>`}
        <div class="mt-card-actions"><button type="button" class="mt-edit b-neutral"${mtEditing?' disabled':''} aria-label="Edit ${escAttr(m.name)}">Edit</button><a class="b-danger">Remove</a></div>
      </div>`;
  }).join('') + `<div class="mt-add-card b-accent">+ Add ${esc(MT_PROVIDER_LABEL[mtProvider])} model</div>`;
  // t-783a: wired after each render; the ids come back from data-id, so no JS sits inside an attribute.
  grid.querySelectorAll('.mt-card:not(.editing)').forEach(card=>{
    card.querySelector('.mt-edit').addEventListener('click',()=>mtStartEdit(card.dataset.id));
    card.querySelector('.b-danger').addEventListener('click',()=>mtRemoveModel(card.dataset.id));
  });
  const editing=grid.querySelector('.mt-card.editing');
  if(editing){
    editing.addEventListener('keydown',e=>mtEditKey(e));
    editing.querySelector('.mt-cancel').addEventListener('click',()=>mtCancelEdit());
    editing.querySelector('.mt-save').addEventListener('click',()=>mtSaveEdit());
  }
  grid.querySelector('.mt-add-card').addEventListener('click',e=>mtAddModel(e.currentTarget));
  mtRenderSources(); mtRenderProposal(); mtRenderAlert(); mtRenderMove(); mtRenderLegacy();
}

// t-aba6: Read Copilot's models: a click runs `copilot --acp` once (no model call) and saves the list; each read leaves one empty session
// in Copilot's own history (~/.copilot/session-state), so it never runs by itself.
// t-f5fa: presets. The board resolves every preset for the agents it lists (GET options .presets, common.ResolvePreset: the one owner of
// the rule); this page compares, confirms and saves through the usual route. Nothing is saved until Apply.
let mtPresetPend='', mtPresetSaving=false, mtPresetLast='';   // Last: the preset last applied, named while the picks still match it
const mtAgentsListed=()=>(mtOpts.agents||[]).map(a=>a.id);
const mtModelName=(step,agent,id)=>id===''?'Off':((((mtOpts.options||{})[step]||{})[agent]||[]).find(o=>o.id===id)||{}).name||id;
// t-4bbd: the one rule for "these saved picks are preset p", shared with the desktop composer's Models chip
export function presetMatches(p,defaults,agents){
  return agents.every(ag=>Object.entries(p.picks||{}).every(([st,per])=>!(ag in per)||(((defaults[st]||{})[ag])||'')===per[ag]));
}
// t-4bbd: the one rule for applying preset picks to the saved defaults (Admin's Apply and the desktop composer's Models menu)
export function applyPresetPicks(defaults,picks,agents){
  for(const [st,per] of Object.entries(picks||{})) for(const ag of agents) if(ag in per){ defaults[st]=defaults[st]||{}; defaults[st][ag]=per[ag]; }
}
// t-525d: the one rule for applying a preset to a document: its picks and its checks tier (a canon preset's own id; a person's preset keeps
// what it saved, or leaves the stored one). Admin's Apply and Reset and the desktop composer's Models menu all call it.
export function applyPresetTo(data,preset,agents){
  applyPresetPicks(data.defaults=data.defaults||{},preset.picks,agents);
  if(preset.checks_tier) data.checks_tier=preset.checks_tier;
}
// t-6276: a writer outside this page (the desktop composer) changes the saved document here, on a fresh read, never from a copy it
// kept: a copy read when it opened lost what Settings saved meanwhile. Returns the route's answer, or {ok:false, error}; no POST after a failed read.
export async function saveTierPicks(mutate){
  let data;
  try{ const r=await fetch('/api/admin/model-tiers'); if(!r.ok) return {ok:false,error:'the board answered '+r.status}; data=await r.json(); }
  catch(e){ return {ok:false,error:"the board server didn't answer"}; }
  if(!data||typeof data!=='object') return {ok:false,error:'the board sent no model-tiers document'};
  mutate(data);
  try{ const r=await fetch('/api/admin/model-tiers',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data)}); return (await r.json().catch(()=>null))||{ok:false,error:'the board answered '+r.status}; }
  catch(e){ return {ok:false,error:"the board server didn't answer"}; }
}
function mtPresetMatches(p){ return presetMatches(p,mtData.defaults,mtAgentsListed()); }
const mtCanonPresets=()=>(mtOpts.presets||[]).filter(p=>p.source==='canon');
const mtChecks=()=>mtOpts.checks_tier||'';   // the checks tier in effect: stored, else what the board derives for a file saved before it existed
const mtChecksName=()=>{ const p=mtCanonPresets().find(x=>x.id===mtChecks()); return p?p.name:mtChecks(); };
// t-3a9c: the pickers that change from one set of picks to another, for the listed agents: [label, from model, to model]
function mtPickChanges(fromPicks,toPicks){
  const rows=[];
  for(const st of (mtOpts.steps||[])) for(const ag of mtAgentsListed()){
    const to=((toPicks||{})[st.id]||{})[ag]; if(to===undefined) continue;
    const from=((fromPicks||{})[st.id]||{})[ag]||'';
    if(to!==from) rows.push([`${mtStepLabel(st)} \u00b7 ${mtAgentLabel(ag)}`, mtModelName(st.id,ag,from), mtModelName(st.id,ag,to)]);
  }
  return rows;
}
// t-3a9c: the name a new preset is offered: <agent>-<canon preset> (one agent listed), the preset's own name (one of yours), else (t-525d) the
// base preset plus what changed: "Economy + Fable 5.2 plan" (one step), "Economy + Opus 5.5" (every changed step on one model), else "Economy (edited)".
// Base: the preset applied this visit, else the canon preset the stored Checks value names. Never "Custom", never a canon name (both reserved).
function mtPresetNameGuess(){
  const list=mtOpts.presets||[], ags=mtAgentsListed(), p=list.find(mtPresetMatches);
  const fit=n=>n.length>40?n.slice(0,40).trim():n;
  if(p) return p.source==='canon' ? (ags.length===1?`${String(mtAgentLabel(ags[0])).split(' ')[0]}-${p.name}`:`${p.name} (yours)`) : p.name;
  const base=list.find(x=>x.id===mtPresetLast)||mtCanonPresets().find(x=>x.id===mtChecks())||mtCanonPresets()[0];
  if(!base) return 'My preset';
  const ch=[];
  for(const st of (mtOpts.steps||[])) for(const ag of ags){
    const to=(mtData.defaults[st.id]||{})[ag]||'', want=((base.picks||{})[st.id]||{})[ag];
    if(want!==undefined&&to!==want) ch.push({step:st.label,model:mtModelName(st.id,ag,to)});
  }
  const models=new Set(ch.map(c=>c.model));
  if(ch.length===1) return fit(`${base.name} + ${ch[0].model} ${String(ch[0].step).toLowerCase()}`);
  if(ch.length>1&&models.size===1) return fit(`${base.name} + ${ch[0].model}`);
  return fit(`${base.name} (edited)`);
}
// t-1d4a: the read-only list of what the Checks tier runs, beside the Checks control: GET /api/pipeline/tier?as=<tier> (the reader's own answer for a
// project with no setting of its own, the table Factory > Pipeline shows), never a copy of the tier's rules. Collapsed: chips; open: search, summary, rows.
let mtChecksCache={}, mtChecksOpen=false, mtChecksQuery='', mtChecksGen=0;
const MT_PILL={always:'always on',on:'on when it applies','high-risk':'high-risk sprints only',off:'off'};
async function mtChecksLoad(tier){
  if(mtChecksCache[tier]) return mtChecksCache[tier];
  try{ const r=await fetch('/api/pipeline/tier?as='+encodeURIComponent(tier)); const d=r.ok?await r.json():null; if(d&&d.ok&&Array.isArray(d.nodes)) return mtChecksCache[tier]=d; }catch(e){}
  return null;
}
function mtChecksSummary(name,checks){
  const n=st=>checks.filter(c=>checkState(c)===st).length, always=checks.filter(c=>checkState(c)==='always').map(c=>checkName(c.id));
  return `${name}: ${n('on')} on \u00b7 ${n('high-risk')} on high-risk sprints only \u00b7 ${n('off')} off.${always.length?` Always on: ${always.join(', ')}.`:''}`;
}
// The checks as Factory > Pipeline's card groups them (groupRows, the card's own split): a check outside the two groups (the spec check) stays a
// row of its own; each group is a heading over its indented checks. Locked steps and You rows are not checks, so they are not listed.
function mtChecksTree(nodes){
  return groupRows(nodes).map(e=>e.kids?{...e,kids:e.kids.filter(isCheck)}:e).filter(e=>e.kids?e.kids.length:isCheck(e));
}
function mtChecksRowsHtml(nodes){
  const q=mtChecksQuery.trim().toLowerCase();
  const hit=c=>!q||(checkName(c.id)+' '+(c.about||'')).toLowerCase().includes(q);
  const row=(c,sub)=>{
    const st=checkState(c), nm=checkName(c.id);
    return `<li class="mt-cl-row${sub?' sub':''}" data-mt-check="${escAttr(c.id)}" data-state="${st}"><span class="mt-cl-tag"><span class="pl-k ${c.kind==='agent'?'agent':''}">${esc(TAG[c.kind]||c.kind)}</span></span><input type="checkbox" disabled${st==='off'?'':' checked'} aria-label="${escAttr(nm+': '+MT_PILL[st])}">
      <div class="mt-cl-main"><b>${esc(nm)}</b><span class="setting-d">${esc(c.about||'')}</span></div>
      <div class="mt-cl-st"><span class="mt-cl-pill s-${st}">${esc(MT_PILL[st])}</span>${st==='always'?'':'<button type="button" class="mt-cl-sw" data-mt-pipe>switch on Pipeline</button>'}</div></li>`;
  };
  const html=mtChecksTree(nodes).map(e=>{
    if(!e.kids) return hit(e)?row(e,false):'';
    const kids=e.kids.filter(hit);
    return kids.length?`<li class="mt-cl-grp" data-mt-group="${escAttr(e.group)}">${esc(GROUPS[e.group]||e.label)}</li>`+kids.map(c=>row(c,true)).join(''):'';
  }).join('');
  return html||'<li class="mt-cl-none setting-d">No check matches.</li>';
}
// The desktop app keeps Factory's Pipeline as a Settings page (it listens for canon-open-settings, no import: it imports this file); the browser
// Cockpit has the Factory view.
function mtOpenPipeline(){
  if(IS_DESKTOP) document.dispatchEvent(new CustomEvent('canon-open-settings',{detail:{page:'pipeline'}}));
  else { facTab('pipe'); showView('factory'); }
}
function mtChecksDraw(el,d){
  const checks=d.nodes.filter(isCheck), name=d.tier_name||d.tier;
  const lead=[...checks.filter(c=>checkState(c)==='high-risk'),...checks.filter(c=>checkState(c)==='on')].slice(0,3);
  const chip=c=>`<span class="mt-cl-chip">${esc(checkName(c.id))}${checkState(c)==='high-risk'?' (high-risk)':''}</span>`;
  el.innerHTML=`<button type="button" class="mt-cl-head" id="mt-cl-toggle" aria-expanded="${mtChecksOpen}" aria-controls="mt-cl-body">
      ${mtChecksOpen?'<span class="setting-k">Hide the checks</span>':`${lead.map(chip).join('')}<span class="mt-cl-more">+${checks.length-lead.length} more</span>`}<span class="mt-cl-car" aria-hidden="true">${mtChecksOpen?'\u25b4':'\u25be'}</span></button>
    <div class="mt-cl-body" id="mt-cl-body"${mtChecksOpen?'':' hidden'}>
      <input type="search" id="mt-cl-q" placeholder="Search checks" aria-label="Search checks" autocomplete="off" value="${escAttr(mtChecksQuery)}">
      <div class="setting-d" id="mt-cl-sum">${esc(mtChecksSummary(name,checks))}</div>
      <ul class="mt-cl-rows" id="mt-cl-rows">${mtChecksRowsHtml(d.nodes)}</ul>
      <div class="setting-d mt-cl-foot">Read-only here. A project switches a check on Factory &gt; Pipeline.</div></div>`;
  el.querySelector('#mt-cl-toggle').onclick=()=>{ mtChecksOpen=!mtChecksOpen; mtChecksDraw(el,d); if(mtChecksOpen){ const q=el.querySelector('#mt-cl-q'); if(q) q.focus(); } else el.querySelector('#mt-cl-toggle').focus(); };
  // typing redraws only the rows: the box keeps its focus
  el.querySelector('#mt-cl-q').oninput=e=>{ mtChecksQuery=e.target.value; el.querySelector('#mt-cl-rows').innerHTML=mtChecksRowsHtml(d.nodes); };
  el.querySelector('#mt-cl-rows').onclick=e=>{ if(e.target.closest('[data-mt-pipe]')) mtOpenPipeline(); };
}
function mtRenderChecks(){
  const el=document.getElementById('mt-checks-list'); if(!el) return;
  const tier=mtChecks(), gen=++mtChecksGen;
  if(mtChecksCache[tier]){ mtChecksDraw(el,mtChecksCache[tier]); return; }
  el.innerHTML='<div class="setting-d">Reading the checks\u2026</div>';
  mtChecksLoad(tier).then(d=>{ if(gen!==mtChecksGen||!el.isConnected) return; if(d) mtChecksDraw(el,d); else el.innerHTML='<div class="setting-d">The check list could not be read from the board.</div>'; });
}
// t-525d: "<now> \u2192 <to>" when a preset would change the checks tier, else ''
function mtChecksChange(p){
  const to=p.checks_tier; if(!to||to===mtChecks()) return '';
  const name=id=>(mtCanonPresets().find(x=>x.id===id)||{name:id}).name;
  return `${name(mtChecks())} \u2192 ${name(to)}`;
}
const mtDiffersFromDefault=dp=>mtPickChanges(mtData.defaults,dp.picks).length>0||!!mtChecksChange(dp);
function mtCurrentPicks(){
  const picks={}; for(const st of (mtOpts.steps||[])){ picks[st.id]={}; for(const ag of mtAgentsListed()) picks[st.id][ag]=(mtData.defaults[st.id]||{})[ag]||''; }
  return picks;
}
function mtRenderPresets(){
  const el=document.getElementById('mt-preset'); if(!el) return;
  const list=mtOpts.presets||[], last=list.find(p=>p.id===mtPresetLast&&mtPresetMatches(p)), cur=last||list.find(mtPresetMatches), shown=list.find(p=>p.id===mtPresetPend)||cur;
  const opt=p=>`<option value="${escAttr(p.id)}"${shown&&shown===p?' selected':''}>${esc(p.name)}${p.default?' (default)':''}</option>`;   // default: the preset a fresh install equals
  const group=(src,label)=>{ const g=list.filter(p=>p.source===src); return g.length?`<optgroup label="${escAttr(label)}">${g.map(opt).join('')}</optgroup>`:''; };
  const dp=list.find(p=>p.default);
  let h=`<div class="mt-preset-row"><label class="setting-k" for="mt-preset-sel">Preset</label>
    <select id="mt-preset-sel" aria-describedby="mt-preset-d"><option value=""${shown?'':' selected'}>${mtOpts.checks_tier?esc(`Custom (${mtChecksName()} checks)`):'Custom'}</option>${group('canon','canon')}${group('yours','Yours')}</select>
    <span class="setting-d" id="mt-preset-d">${shown?esc(shown.desc||(shown.source==='yours'?'Your saved picks.':'')):'Your own picks: they match no preset.'}</span>
    <button type="button" class="btn b-neutral" id="mt-preset-save">Save current as preset\u2026</button>${dp&&mtDiffersFromDefault(dp)?`<button type="button" class="btn b-neutral" id="mt-reset">Reset to default</button>`:''}${shown&&shown.source==='yours'&&!mtPresetPend?`<button type="button" class="btn b-danger" id="mt-preset-del">Delete</button>`:''}</div>`;
  // t-96f1 (user): where it saves goes on its own line under the Save button's row, not squeezed beside the name input.
  if(mtPresetSaving) h+=`<p class="setting-d mt-preset-where" id="mt-preset-where">Saves the current picks for ${esc(mtAgentsListed().map(mtAgentLabel).join(' and '))}${mtOpts.user_file?` in <code>${esc(mtOpts.user_file)}</code>, your own file for every project`:''}.</p>`;
  if(mtPresetSaving) h+=`<div class="mt-preset-row"><input type="text" id="mt-preset-name" maxlength="40" placeholder="Preset name" aria-label="Preset name" autocomplete="off" value="${escAttr(mtPresetNameGuess())}"><button type="button" class="btn b-primary" id="mt-preset-name-ok">Save</button><button type="button" class="btn b-close" id="mt-preset-name-x">Cancel</button></div>`;
  // t-525d: which checks run is its own setting (stored as checks_tier), set by a preset and editable here; never read off the picks
  if(mtOpts.checks_tier) h+=`<div class="mt-preset-row"><label class="setting-k" for="mt-checks">Checks</label><select id="mt-checks" aria-describedby="mt-preset-checks">${mtCanonPresets().map(p=>`<option value="${escAttr(p.id)}"${p.id===mtChecks()?' selected':''}>${esc(p.name)}</option>`).join('')}</select></div><div class="mt-checks-list" id="mt-checks-list"></div>`;
  h+=`<div class="setting-d" id="mt-preset-checks">A project you have not changed on Factory &gt; Pipeline runs the ${esc(mtChecksName())} checks (the Checks setting, not your picks).</div>`;
  const pend=list.find(p=>p.id===mtPresetPend);
  if(pend){
    const rows=mtPickChanges(mtData.defaults,pend.picks).map(([l,f,t])=>`<li><b>${esc(l)}</b> <span>${esc(f)} \u2192 ${esc(t)}</span></li>`);
    h+=`<div class="mt-preset-box" id="mt-preset-box" role="dialog" aria-label="Apply ${escAttr(pend.name)}"><div class="setting-k">Apply ${esc(pend.name)}? ${rows.length} picker${rows.length===1?'':'s'} change</div>
      ${rows.length?`<ul class="mt-preset-rows">${rows.join('')}</ul>`:'<div class="setting-d">Your picks already match.</div>'}
      ${mtChecksChange(pend)?`<div class="setting-d" id="mt-preset-checks-change">Checks: ${esc(mtChecksChange(pend))}</div>`:''}
      ${(pend.notes||[]).length?`<ul class="mt-preset-notes">${pend.notes.map(n=>`<li>${esc(n)}</li>`).join('')}</ul>`:''}
      <div class="mt-preset-actions"><button type="button" class="btn b-close" id="mt-preset-cancel">Cancel</button><button type="button" class="btn b-primary" id="mt-preset-apply">Apply</button></div></div>`;
  }
  el.innerHTML=h;
  mtRenderChecks();
  el.querySelector('#mt-preset-sel').onchange=e=>{
    const p=list.find(x=>x.id===e.target.value);
    // t-3a9c: a preset whose picks already match is selected at once; the Apply panel is for a change
    if(p&&!mtPickChanges(mtData.defaults,p.picks).length&&!mtChecksChange(p)){ mtPresetLast=p.id; mtPresetPend=''; } else mtPresetPend=e.target.value;
    mtRender();
  };
  el.querySelector('#mt-preset-save').onclick=()=>{ mtPresetSaving=true; mtRender(); const i=document.getElementById('mt-preset-name'); if(i){ i.focus(); i.select(); } };
  const del=el.querySelector('#mt-preset-del'); if(del) del.onclick=async()=>{ mtData.my_presets=(mtData.my_presets||[]).filter(p=>p.id!==shown.id); if(await withBusy(del,'Deleting\u2026',()=>mtSave())) toast('Preset deleted'); mtRender(); };
  const ok=el.querySelector('#mt-preset-name-ok'); if(ok) ok.onclick=async()=>{
    const name=document.getElementById('mt-preset-name').value.trim(); if(!name) return;
    const picks=mtCurrentPicks(), key=name.toLowerCase();
    const taken=(mtData.my_presets||[]).find(p=>String(p.name||'').trim().toLowerCase()===key);
    const where=mtOpts.user_file?` in ${mtOpts.user_file}`:'';
    if(taken){
      // t-3a9c (user: the standard confirm, with a dry run): one name is one preset; Yes overwrites it in place
      const ch=mtPickChanges(taken.picks,picks);
      let saved=false;
      const yes=await cockpitConfirm({title:`Replace the preset ${taken.name}?`, okLabel:'Replace', busyLabel:'Saving\u2026',
        body: ch.length ? ch.map(([l,f,t])=>`${l}: ${f} \u2192 ${t}`).join('; ') : 'No picker changes: the same picks.',
        action:async()=>{
          for(const [st,per] of Object.entries(picks)){ taken.picks=taken.picks||{}; taken.picks[st]={...(taken.picks[st]||{}), ...per}; }   // other agents' picks stay
          taken.checks_tier=mtChecks();
          saved=await mtSave();
        }});
      if(!yes) return;   // Cancel: nothing saved, the name field stays open
      if(saved){ mtPresetLast=taken.id; mtPresetSaving=false; mtRender(); toast(`Saved preset ${taken.name}${where}`); } else mtRender();
      return;
    }
    const id='p'+Date.now().toString(36);
    mtData.my_presets=[...(mtData.my_presets||[]),{id,name,picks,checks_tier:mtChecks()}];
    if(await withBusy(ok,'Saving\u2026',()=>mtSave())){ mtPresetLast=id; mtPresetSaving=false; mtRender(); toast(`Saved preset ${name}${where}`); } else mtRender();   // a refused save: mtSave already reloaded what the board holds
  };
  const nx=el.querySelector('#mt-preset-name-x'); if(nx) nx.onclick=()=>{ mtPresetSaving=false; mtRender(); };
  const ck=el.querySelector('#mt-checks'); if(ck) ck.onchange=async()=>{
    mtData.checks_tier=ck.value;   // alone: the picks stay as they are
    if(await withBusy(ck,'',()=>mtSave())) toast('Checks: '+mtChecksName());
    mtRender();
  };
  const rs=el.querySelector('#mt-reset'); if(rs) rs.onclick=async()=>{
    const ch=mtPickChanges(mtData.defaults,dp.picks).map(([l,f,t])=>`${l}: ${f} \u2192 ${t}`), cc=mtChecksChange(dp);
    if(cc) ch.push('Checks: '+cc);
    const yes=await cockpitConfirm({title:`Reset to ${dp.name}?`, okLabel:'Reset', busyLabel:'Resetting\u2026',
      body: ch.join('; ')+'. Your saved presets, models and sources stay.',
      action:async()=>{ applyPresetTo(mtData,dp,mtAgentsListed()); mtPresetLast=dp.id; mtPresetPend=''; await mtSave(); }});
    if(yes) toast('Reset to '+dp.name);
    mtRender();
  };
  const c=el.querySelector('#mt-preset-cancel'); if(c) c.onclick=()=>{ mtPresetPend=''; mtRender(); };
  const a=el.querySelector('#mt-preset-apply'); if(a) a.onclick=async()=>{
    applyPresetTo(mtData,pend,mtAgentsListed());
    mtPresetPend=''; mtPresetLast=pend.id;
    if(await withBusy(a,'Applying\u2026',()=>mtSave())) toast('Applied '+pend.name);
    mtRender();   // a refused save: mtSave already reloaded the saved picks
  };
}

function mtRenderCopilotRead(){
  const el=document.getElementById('mt-copilot-read'); if(!el) return;
  el.hidden=mtAgent!=='copilot';
  if(el.hidden){ el.innerHTML=''; return; }
  const when=mtCopilot.source==='copilot'&&mtCopilot.read_at?`Copilot's list, read ${esc(String(mtCopilot.read_at).replace('T',' ').slice(0,16))} UTC`:'A starter list (not read from Copilot yet)';
  const stale=mtCopilot.source==='copilot'&&mtCopilot.read_at&&(Date.now()-Date.parse(mtCopilot.read_at))>864e5?' \u00b7 more than a day old':'';
  el.innerHTML=`<button type="button" class="btn b-refresh" id="mt-cp-read"${mtCopilotBusy?' disabled':''}>${mtCopilotBusy?'<span class="spin" aria-hidden="true"></span>Reading\u2026':'Read Copilot\u2019s models'}</button><span id="mt-cp-when">${when}${stale}</span><span id="mt-cp-note">Each read leaves one empty session in Copilot's own history; no model is called.</span>${mtCopilotErr?`<span class="mt-cp-err" role="alert" id="mt-cp-err">Could not read Copilot's models: ${esc(mtCopilotErr)}. The list below is kept.</span>`:''}`;
  el.querySelector('#mt-cp-read').addEventListener('click',mtReadCopilot);
}
async function mtReadCopilot(){
  if(mtCopilotBusy) return;
  mtCopilotBusy=true; mtCopilotErr=''; mtRenderCopilotRead();
  try{
    const r=await (await fetch('/api/admin/copilot-models/read',{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'})).json();
    if(r.models) mtCopilot=r;
    if(!r.ok) mtCopilotErr=r.error||'no answer';
  }catch(e){ mtCopilotErr='the board could not be reached'; }
  mtCopilotBusy=false;
  try{ mtData=await (await fetch('/api/admin/model-tiers')).json(); }catch(e){}
  await mtLoadOptions();   // the pickers offer what was just read
  mtRender();
}

function mtSwitchProvider(prov){ mtProvider=prov; mtEditing=null; mtMoving=null; mtRender(); }

// t-294b: one card at a time is editable; nothing is saved until Save.
let mtEditing=null;
function mtEditCard(m,badge,hasAlias){
  const f=(key,label,val,type='text')=>`<label class="mt-field">${label}<input type="${type}" data-field="${key}"${type==='number'?' min="0" step="any"':''} value="${escAttr(val==null?'':String(val))}"></label>`;
  return `<div class="mt-card editing" data-id="${escAttr(m.id)}">
      <div class="mt-card-top"><span class="mt-card-name">Editing</span>${badge}</div>
      ${f('name','Name',m.name)}
      ${f('desc','Description',m.desc||'')}
      <div class="mt-card-id">${esc(m.id)}</div>
      ${hasAlias?f('alias','Gate-model alias',m.alias||''):''}
      <div class="mt-field-row">${f('input_price','Input $/MTok',m.input_price,'number')}${f('output_price','Output $/MTok',m.output_price,'number')}</div>
      ${f('cache_read_rate','Cache read × input',m.cache_read_rate,'number')}
      <div class="mt-card-err" role="alert"></div>
      <div class="mt-card-actions"><button type="button" class="mt-cancel b-close">Cancel</button><button type="button" class="mt-save b-primary">Save</button></div>
    </div>`;
}
function mtStartEdit(id){
  mtEditing=id; mtRender();
  const input=document.querySelector('.mt-card.editing input');
  if(input) input.focus();
}
function mtCancelEdit(){ mtEditing=null; mtRender(); }
function mtEditKey(e){
  if(e.key==='Escape'){ e.preventDefault(); mtCancelEdit(); }
  else if(e.key==='Enter' && e.target.tagName==='INPUT'){ e.preventDefault(); mtSaveEdit(); }
}
async function mtSaveEdit(){
  const card=document.querySelector('.mt-card.editing');
  const model=(mtData.models[mtProvider]||[]).find(m=>m.id===mtEditing);
  if(!card||!model) return;
  const v={};
  card.querySelectorAll('input[data-field]').forEach(i=>{ v[i.dataset.field]=i.value.trim(); });
  const price=x=>(x!==''&&isFinite(Number(x))&&Number(x)>=0)?Number(x):null;
  let err='';
  if(!v.name) err='Name can’t be empty.';
  else if('alias' in v && v.alias && !MT_ID_RE.test(v.alias)) err='Alias may only contain letters, digits, "." "_" "-".';
  else if(price(v.input_price)===null||price(v.output_price)===null) err='Prices must be numbers of 0 or more.';
  else if(card.querySelector('[data-field="cache_read_rate"]').validity.badInput||(v.cache_read_rate!==''&&!(Number(v.cache_read_rate)>0&&Number(v.cache_read_rate)<=1))) err=model.id+': the cache read rate must be above 0 and at most 1.';
  if(err){ card.querySelector('.mt-card-err').textContent=err; return; }
  model.name=v.name; model.desc=v.desc;
  if('alias' in v) model.alias=v.alias;
  model.input_price=price(v.input_price); model.output_price=price(v.output_price);
  if(v.cache_read_rate==='') delete model.cache_read_rate; else model.cache_read_rate=Number(v.cache_read_rate);   // blank: the shipped rate, else 0.1 (t-8cdd)
  mtEditing=null;
  if(await withBusy(card.querySelector('.mt-save'),'Saving\u2026',()=>mtSave())){ mtRender(); toast('Saved'); }
}

async function mtSetDefault(sel){
  const step=sel.dataset.step, agent=sel.dataset.agent;
  mtData.defaults[step]=mtData.defaults[step]||{};
  mtData.defaults[step][agent]=sel.value;
  mtPresetPend='';   // t-f5fa: a hand edit leaves any preset being chosen (the dropdown then reads Custom unless the picks match one)
  if(await mtSave()){ mtRender(); toast('Default updated'); }   // t-3425: the same-model note follows the pick; mtSave reloads the lists (t-864c: Second eval leaves out the Evaluator's pick)
}

const MT_ID_RE=/^[A-Za-z0-9._-]+$/; // mirrors main.go's modelIDRe

async function mtAddModel(btn){
  mtData.models[mtProvider]=mtData.models[mtProvider]||[];
  const id=mtSlugify('new-model',mtData.models[mtProvider]);
  const entry={id,name:'New Model',desc:'',reasoning:[],input_price:0,output_price:0};
  // Seed a usable alias immediately so a UI-added Anthropic model reaches the
  // per-ticket Gate-model dropdown without a manual edit step (t-7e36 review
  // finding: a model added via this button previously had no alias at all,
  // so it could never appear there).
  if(MT_ALIAS_PROVIDERS.has(mtProvider)){
    entry.alias=mtSlugify('new-model',mtData.models[mtProvider],'alias');
  }
  mtData.models[mtProvider].push(entry);
  if(await withBusy(btn,'Adding\u2026',()=>mtSave())){ mtStartEdit(id); } else await mtLoad();
}

// t-d40b: a model that is not legacy and holds an alias or a default is not removed until the user says which model
// takes them over (the board does the move: POST /api/admin/model-tiers/remove or /retire); one that holds nothing,
// or a legacy one, is deleted outright after a confirm.
let mtMoving=null;
const MT_ALIASES=['fable','opus','sonnet','haiku'];   // the names Claude Code resolves; only Anthropic entries carry one
const mtActive=prov=>(mtData.models[prov]||[]).filter(m=>!m.legacy);
const mtLegacy=prov=>(mtData.models[prov]||[]).filter(m=>m.legacy);
function mtHeld(prov,m){
  const held=[]; if(m.alias) held.push('the alias '+m.alias);
  (mtOpts.steps||[]).forEach(st=>{ if(((mtData.defaults[st.id]||{})[mtRegistryAgent()])===m.id) held.push('the '+st.label+' default for '+mtAgentLabel(mtRegistryAgent())); });   // registry moves touch these picks only (t-aba6)
  return held;
}
// The newest active Anthropic model of an alias's line (claude-<alias>-<version>), if none holds the alias yet.
function mtLineModel(alias){
  const ver=id=>(id.match(/\d+/g)||[]).map(Number).filter(n=>n<100);
  const cmp=(a,b)=>{ for(let i=0;i<Math.max(a.length,b.length);i++){ const d=(a[i]||0)-(b[i]||0); if(d) return d; } return 0; };
  const c=mtActive('anthropic').filter(m=>m.id.startsWith('claude-'+alias+'-')&&!m.alias&&!m.price_only);
  return c.sort((x,y)=>cmp(ver(y.id),ver(x.id)))[0]||null;
}
function mtUnbound(){ const held=new Set(mtActive('anthropic').map(m=>m.alias).filter(Boolean)); return MT_ALIASES.filter(a=>!held.has(a)); }
function mtRenderAlert(){
  const el=document.getElementById('mt-alias-alert'); if(!el) return;
  const ub=mtUnbound();
  if(!ub.length){ el.innerHTML=''; return; }
  el.innerHTML=`<div class="mt-alert" role="status"><b>${ub.length} alias${ub.length>1?'es':''} unbound: ${ub.map(esc).join(', ')}</b><p>No active model answers to ${ub.length>1?'these aliases':'this alias'}, so the per-ticket Gate model dropdown does not offer ${ub.length>1?'them':'it'} and a gate falls back to the model its agent definition names.</p><div class="mt-alert-acts">${ub.map(a=>{ const m=mtLineModel(a); return m?`<button type="button" class="b-neutral" data-bind="${escAttr(a)}">Bind ${esc(a)} \u2192 ${esc(m.name)}</button>`:`<span>${esc(a)}: no ${esc(a)} model in the registry; add one first.</span>`; }).join('')}</div></div>`;
  el.querySelectorAll('[data-bind]').forEach(b=>b.addEventListener('click',()=>mtBind(b.dataset.bind,b)));
}
async function mtBind(alias,btn){
  const m=mtLineModel(alias); if(!m) return;
  m.alias=alias;
  if(await withBusy(btn,'Binding\u2026',()=>mtSave())){ mtRender(); toast('Alias '+alias+' now points at '+m.name); }
}
function mtRenderLegacy(){
  const el=document.getElementById('mt-legacy'); if(!el) return;
  const old=mtLegacy(mtProvider);
  if(!old.length){ el.innerHTML=''; return; }
  el.innerHTML=`<details class="mt-legacy"><summary>Legacy \u00b7 ${old.length}</summary><p>Replaced by a newer model. A ticket that pins one of these ids still runs; they just no longer appear in the pickers or as a default.</p><div class="mt-legacy-grid">${old.map(m=>`<div class="mt-card legacy" data-id="${escAttr(m.id)}"><div class="mt-card-top"><span class="mt-card-name">${esc(m.name)}</span></div><div class="mt-card-id">${esc(m.id)}</div><div class="mt-card-price"><span>Input/MTok</span><span>$${esc(m.input_price)}</span></div><div class="mt-card-price"><span>Output/MTok</span><span>$${esc(m.output_price)}</span></div><div class="mt-card-actions"><button type="button" class="mt-restore b-neutral">Restore</button><a class="b-danger">Remove</a></div></div>`).join('')}</div></details>`;
  el.querySelectorAll('.mt-card').forEach(card=>{
    card.querySelector('.mt-restore').addEventListener('click',e=>mtRestore(card.dataset.id,e.currentTarget));
    card.querySelector('.b-danger').addEventListener('click',()=>mtRemoveModel(card.dataset.id));
  });
}
async function mtRestore(id,btn){
  const m=(mtData.models[mtProvider]||[]).find(x=>x.id===id); if(!m) return;
  delete m.legacy;
  if(await withBusy(btn,'Restoring\u2026',()=>mtSave())){ mtRender(); toast('Restored '+m.name); }
}
async function mtMove(action,body){
  try{
    const res=await mtPost('/api/admin/model-tiers/'+action,body);
    if(res.old){ toast(MT_OLD_BOARD); return false; }
    if(!res.ok){ toast(res.error||"Couldn't change the registry"); await mtLoad(); return false; }
    mtData=res.data; mtMoving=null; await mtLoadOptions(); return true;   // a retire makes a model legacy, which the pickers no longer offer
  }catch(e){ toast("Couldn't reach the board"); await mtLoad(); return false; }
}
function mtRenderMove(){
  const el=document.getElementById('mt-move'); if(!el) return;
  const m=mtMoving&&(mtData.models[mtProvider]||[]).find(x=>x.id===mtMoving);
  if(!m){ el.innerHTML=''; return; }
  const held=mtHeld(mtProvider,m);
  // an alias holder may only move to a model with no alias of its own: one entry carries one alias
  const others=mtActive(mtProvider).filter(x=>x.id!==m.id&&!(m.alias&&x.alias));
  el.innerHTML=`<div class="mt-move" role="group" aria-label="Move before removing ${escAttr(m.name)}"><b>${esc(m.name)} holds ${esc(held.join(' and '))}.</b><p>${others.length?'Pick the model that takes over before it goes. A ticket that pins this id keeps running.':'No other '+esc(MT_PROVIDER_LABEL[mtProvider])+' model can take '+(m.alias?'the alias':'it')+', so it stays. Add a model first.'}</p><div class="mt-move-acts">${others.length?`<select aria-label="Move to">${others.map(x=>`<option value="${escAttr(x.id)}">${esc(x.name)}</option>`).join('')}</select><button type="button" class="mt-move-retire b-neutral">Move, keep in Legacy</button><button type="button" class="mt-move-remove b-danger-main">Move and remove</button>`:''}<button type="button" class="mt-move-cancel b-close">Cancel</button></div></div>`;
  const to=()=>el.querySelector('select').value;
  const go=async(btn,action,body,msg)=>{ if(await withBusy(btn,'Moving\u2026',()=>mtMove(action,body))){ mtRender(); toast(msg); } };
  const rt=el.querySelector('.mt-move-retire'), rm=el.querySelector('.mt-move-remove');
  if(rt) rt.addEventListener('click',()=>go(rt,'retire',{old:m.id,new:to()},m.name+' moved to Legacy'));
  if(rm) rm.addEventListener('click',()=>go(rm,'remove',{id:m.id,move_to:to()},'Removed '+m.name));
  el.querySelector('.mt-move-cancel').addEventListener('click',()=>{ mtMoving=null; mtRender(); });
}
// t-d40b: these calls only exist in a board built after this page. An older board answers 404 (plain text, not JSON), which must not read as
// "unreachable": it means the board needs updating and restarting.
const MT_OLD_BOARD="This board is older than this page and can't do that yet. Update canon and restart the board.";
async function mtPost(url,body){
  const r=await fetch(url,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});
  if(r.status===404||r.status===405) return {old:true};
  return await r.json();
}
// t-d40b: Sources and Refresh. Refresh only PROPOSES; nothing is written until Apply. The sources come from the saved registry (the request
// never carries a URL) and the board does the fetching. t-a324: a source is a docs page; the Models API kind is retired, and a read that
// left such sources out of an older file says so (retired_api_sources) until a save writes the file without them.
let mtStatus={}, mtBusy=false, mtProp=null, mtSel={};
const MT_SRC_KIND=s=>'Docs page \u00b7 '+(s.provider==='openai'?'OpenAI':'Anthropic');
// When a source was last checked and how it went is kept with the source (the board records it on every Refresh), so it survives a reload.
function mtAgo(iso){
  const t=Date.parse(iso); if(isNaN(t)) return '';
  const m=Math.round((Date.now()-t)/60000);
  if(m<1) return 'just now'; if(m<60) return m+' min ago';
  const h=Math.round(m/60); if(h<24) return h+' h ago';
  return new Date(t).toLocaleDateString(undefined,{month:'short',day:'numeric'});
}
function mtSaved(s){
  if(!s.checked_at) return {status:'never checked',ok:false,checked:false};
  const when=mtAgo(s.checked_at), full=new Date(s.checked_at).toLocaleString();
  if(s.last_ok&&/^no /.test(s.last_status||'')) return {status:s.last_status+' \u00b7 '+when,ok:false,checked:true,title:s.last_status+' \u00b7 '+full};   // t-8cdd: read, nothing to use
  if(s.last_ok) return {status:'checked '+when,ok:true,checked:true,title:'checked '+full};
  return {status:'failed \u00b7 '+when,ok:false,checked:true,title:(s.last_status||'failed')+' \u00b7 '+full};
}
function mtRenderSources(){
  const el=document.getElementById('mt-sources'); if(!el) return;
  const srcs=mtData.sources||[];
  const row=(s,i)=>{ const st=mtStatus[i]||mtSaved(s); const cls=st.ok?'ok':(st.checked?'warn':'');
    return `<div class="mt-src-row"><div><div class="mt-src-u">${esc(s.url)}</div><span class="mt-src-k">${esc(MT_SRC_KIND(s))}</span></div><span class="mt-tag ${cls}" title="${escAttr(st.title||st.status)}">${esc(st.status.length>34?st.status.slice(0,32)+'\u2026':st.status)}</span><button type="button" class="mt-src-rf b-refresh" data-i="${i}" aria-label="Refresh ${escAttr(s.url)}"${mtBusy?' disabled':''}>\u21bb</button><button type="button" class="mt-src-rm b-close" data-i="${i}" aria-label="Remove ${escAttr(s.url)}">\u2715</button></div>`; };
  el.innerHTML=`<div class="mt-sources"><header><h3>Sources</h3>${mtData.retired_api_sources?'<span class="mt-tag warn mt-src-retired">Retired the Models API sources (docs pages only now)</span>':''}<span class="mt-tag">checked only when you press Refresh</span><button type="button" class="mt-rf-all b-primary"${mtBusy?' disabled':''}>${mtBusy?'<span class="spin" aria-hidden="true"></span>Checking\u2026':'\u21bb Refresh all'}</button></header>${srcs.map(row).join('')}<div class="mt-src-add"><input type="text" id="mt-src-url" placeholder="https://\u2026 a docs page that lists models and prices" aria-label="Source URL"><select id="mt-src-kind" aria-label="Source type"><option value="anthropic">Docs page \u00b7 Anthropic</option><option value="openai">Docs page \u00b7 OpenAI</option></select><button type="button" class="mt-src-addbtn b-neutral">+ Add source</button></div></div>`;
  el.querySelector('.mt-rf-all').addEventListener('click',()=>mtRefresh(-1));
  el.querySelectorAll('.mt-src-rf').forEach(b=>b.addEventListener('click',()=>mtRefresh(Number(b.dataset.i))));
  el.querySelectorAll('.mt-src-rm').forEach(b=>b.addEventListener('click',()=>mtRemoveSource(Number(b.dataset.i),b)));
  el.querySelector('.mt-src-addbtn').addEventListener('click',e=>mtAddSource(e.currentTarget));
}
async function mtAddSource(btn){
  const inp=document.getElementById('mt-src-url'), url=inp.value.trim();
  if(!/^https:\/\//.test(url)){ inp.value=''; inp.placeholder='Use an https:// address'; return; }
  mtData.sources=(mtData.sources||[]).concat([{url,kind:'docs',provider:document.getElementById('mt-src-kind').value}]);
  if(await withBusy(btn,'Adding\u2026',()=>mtSave())){ mtRender(); toast('Source added'); }
}
async function mtRemoveSource(i,btn){
  mtData.sources=(mtData.sources||[]).filter((_,k)=>k!==i); mtStatus={};
  if(await withBusy(btn,'',()=>mtSave())) mtRender();
}
async function mtRefresh(index){
  if(mtBusy) return;
  mtBusy=true; mtRender();
  try{
    const res=await mtPost('/api/admin/model-tiers/refresh',index>=0?{index}:{});
    if(res.old){ toast(MT_OLD_BOARD); }
    else if(!res.ok){ toast(res.error||"Couldn't refresh"); }
    else{
      if(res.data){ mtData=res.data; mtStatus={}; }   // the registry now carries when each source was checked
      else (res.sources||[]).forEach(s=>{ mtStatus[s.index]={status:s.status,ok:s.ok,checked:true}; });
      mtProp=res.proposal||null; mtSel={};
      if(mtProp&&res.seed_error) mtProp.seed_error=res.seed_error;
      if(mtProp){ mtProp.add.filter(a=>!a.price_only).forEach(a=>{ mtSel['a:'+a.id]=true; if(a.replaces) mtSel['r:'+a.id]=true; }); mtProp.retire.forEach(x=>{ mtSel['t:'+x.old]=true; }); }
    }
  }catch(e){ toast("Couldn't reach the board"); }
  mtBusy=false; mtRender();
}
function mtPriceNote(a){ const rate=a.cache_read_rate?' · cache read '+a.cache_read_rate+' × input':''; return a.price_known?(a.price_from?'the page says "from $'+a.input_price+' / $'+a.output_price+'"':'$'+a.input_price+' in / $'+a.output_price+' out per MTok')+rate:'no price found; set it with Edit after adding'; }
function mtRenderProposal(){
  const el=document.getElementById('mt-proposal'); if(!el) return;
  if(!mtProp){ el.innerHTML=''; return; }
  const prices=mtProp.price||[], n=mtApplyCount(), none=!mtProp.add.length&&!mtProp.retire.length&&!prices.length;
  const priceRows=prices.map(p=>`<label class="mt-chg"><input type="checkbox" data-sel="p:${escAttr(p.id)}"${mtSel['p:'+p.id]?' checked':''}><span><b>Price of ${esc(p.name)}</b>${p.price_from?' <span class="mt-tag warn">confirm price</span>':''}<small>$${esc(p.old_input_price||0)} / $${esc(p.old_output_price||0)} \u2192 $${esc(p.input_price)} / $${esc(p.output_price)}</small></span></label>`).join('');
  const addRows=mtProp.add.map(a=>`<label class="mt-chg"><input type="checkbox" data-sel="a:${escAttr(a.id)}"${mtSel['a:'+a.id]?' checked':''}><span><b>Add ${esc(a.name)}</b>${(a.price_from||!a.price_known)?' <span class="mt-tag warn">confirm price</span>':''}<small>${esc(a.id)} \u00b7 ${esc(mtPriceNote(a))}</small></span></label>${a.replaces?`<label class="mt-chg sub"${mtSel['a:'+a.id]?'':' style="opacity:.45"'}><input type="checkbox" data-sel="r:${escAttr(a.id)}"${mtSel['r:'+a.id]&&mtSel['a:'+a.id]?' checked':''}${mtSel['a:'+a.id]?'':' disabled'}><span><b>Replaces ${esc(a.replaces_name)}</b>${a.changes_gate_model?' <span class="mt-tag warn">changes the gate model</span>':''}<small>Moves its alias and any default to ${esc(a.name)}; the old entry goes to Legacy.</small></span></label>`:''}`).join('');
  const chain={}; mtPairs().retire.forEach(r=>{ chain[r.old]=r.new; });
  const endOf=id=>{ const seen=new Set([id]); while(chain[id]&&!seen.has(chain[id])){ id=chain[id]; seen.add(id); } return id; };   // t-f094: where Apply sends it
  const retRows=mtProp.retire.map(x=>{ const end=endOf(x.new), endA=end!==x.new&&mtProp.add.find(a=>a.id===end);
    const note=endA?`${esc(x.new_name)} is replaced by ${esc(endA.name)} in this batch; its alias and defaults move to ${esc(endA.name)} and the old entry goes to Legacy.`:`${esc(x.new_name)} is already in your registry; its alias and defaults move there and the old entry goes to Legacy.`;
    return `<label class="mt-chg"><input type="checkbox" data-sel="t:${escAttr(x.old)}"${mtSel['t:'+x.old]?' checked':''}><span><b>Retire ${esc(x.old_name)}</b>${x.changes_gate_model?' <span class="mt-tag warn">changes the gate model</span>':''}<small>${note}</small></span></label>`; }).join('');
  const cur=mtProp.current.length?`<div class="mt-prop-h">Already current</div>${mtProp.current.map(c=>`<div class="mt-chg"><span>\u2713</span><span><b>${esc(c)}</b><small>no newer model of its line</small></span></div>`).join('')}`:'';
  el.innerHTML=`<div class="mt-prop" role="group" aria-label="Refresh proposal"><header><b>${none?'Nothing new found':[mtProp.add.length?mtProp.add.length+' new model'+(mtProp.add.length===1?'':'s'):'',prices.length?prices.length+' price change'+(prices.length===1?'':'s'):'',mtProp.retire.length?mtProp.retire.length+' to retire':''].filter(Boolean).join(', ')}</b><span class="mt-tag">nothing is saved until you apply</span></header>${mtProp.seed_error?`<div class="mt-chg mt-seed-err" role="alert"><span class="mt-tag warn">not read</span><span>${esc(mtProp.seed_error)}</span></div>`:''}${addRows}${priceRows}${retRows}${cur}<footer><span>Adding comes first, so a model exists before anything moves to it. A ticket that pins a model id is never changed. Saved to this machine's registry, not the tracked seed.</span><button type="button" class="mt-prop-dismiss b-close">Dismiss</button>${none?'':`<button type="button" class="mt-prop-apply b-primary"${n?'':' disabled'}>Apply ${n} selected</button>`}</footer></div>`;
  el.querySelectorAll('[data-sel]').forEach(b=>b.addEventListener('change',()=>{ mtSel[b.dataset.sel]=b.checked; if(b.dataset.sel.startsWith('a:')&&!b.checked) mtSel['r:'+b.dataset.sel.slice(2)]=false; mtRenderProposal(); }));
  el.querySelector('.mt-prop-dismiss').addEventListener('click',()=>{ mtProp=null; mtRenderProposal(); });
  const ap=el.querySelector('.mt-prop-apply'); if(ap) ap.addEventListener('click',()=>withBusy(ap,'Applying\u2026',()=>mtApply()));
}
function mtApplyCount(){
  if(!mtProp) return 0;
  const {adds,retire}=mtPairs();
  return adds.length+retire.length+mtPrices().length;
}
// t-8cdd: the ticked price rows; a price row is never ticked by Refresh itself.
function mtPrices(){ return (mtProp.price||[]).filter(p=>mtSel['p:'+p.id]); }
// The ticked adds and the retire pairs Apply sends. A replace whose old model is another add left unticked moves to the model that add
// would have replaced (t-f094), so no pair names a model that is never added; the board resolves chains (X -> X.1 -> X.2) itself.
function mtPairs(){
  const adds=mtProp.add.filter(a=>mtSel['a:'+a.id]), byId={};
  mtProp.add.forEach(a=>{ byId[a.id]=a; });
  const seen=new Set(), retire=[];
  const pair=(o,nw)=>{ if(!seen.has(o)){ seen.add(o); retire.push({old:o,new:nw}); } };
  adds.forEach(a=>{ if(!a.replaces||!mtSel['r:'+a.id]) return; let o=a.replaces; const hop=new Set(); while(o&&byId[o]&&!mtSel['a:'+o]&&!hop.has(o)){ hop.add(o); o=byId[o].replaces; } if(o&&!(byId[o]&&!mtSel['a:'+o])) pair(o,a.id); });
  mtProp.retire.forEach(x=>{ if(mtSel['t:'+x.old]) pair(x.old,x.new); });
  return {adds,retire};
}
async function mtApply(){
  const {adds,retire}=mtPairs();
  const n=mtApplyCount();
  try{
    const res=await mtPost('/api/admin/model-tiers/apply',{add:adds.map(a=>({id:a.id,provider:a.provider,name:a.name,input_price:a.input_price,output_price:a.output_price,price_only:a.price_only,cache_read_rate:a.cache_read_rate})),retire,...(mtPrices().length?{price:mtPrices().map(p=>({id:p.id,input_price:p.input_price,output_price:p.output_price}))}:{})});
    if(res.old){ toast(MT_OLD_BOARD); return; }
    if(!res.ok){ toast(res.error||"Couldn't apply"); await mtLoad(); return; }
    mtData=res.data; mtProp=null; mtSel={}; await mtLoadOptions(); mtRender(); toast('Saved '+n+' change'+(n===1?'':'s'));   // reload the options: an add or a moved default changes what the pickers offer (t-9bc6)
  }catch(e){ toast("Couldn't reach the board"); await mtLoad(); }
}
async function mtRemoveModel(id){
  const m=(mtData.models[mtProvider]||[]).find(x=>x.id===id); if(!m) return;
  if(!m.legacy&&(MT_ALIASES.includes(m.alias)||mtHeld(mtProvider,m).some(h=>!h.startsWith('the alias ')))){ mtMoving=id; mtRender(); const g=document.getElementById('mt-move'); if(g) g.scrollIntoView({block:'nearest'}); return; }
  let moved=false;
  const ok=await cockpitConfirm({title:'Remove model?',body:'Removes "'+id+'" from the registry. Any ticket whose Gate model: still names it keeps that value as a hand-edit override.',okLabel:'Remove',danger:true,busyLabel:'Removing\u2026',
    action:async()=>{ moved=await mtMove('remove',{id}); }});
  if(ok&&moved) mtRender();
}
// t-ffb9: never assume the request succeeded — disable during the round
// trip, then set checked/disabled from the actual response (or the next
// loadAdmin poll on failure), matching this panel's existing
// don't-trust-client-state convention (see the poll's own reflect logic).
async function onDebugToggleChange(e){
  const box=e.target, wanted=box.checked, prior=!wanted;
  box.disabled=true; box.dataset.pending='1';
  try{
    const r=await fetch('/api/cockpit-debug',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({enabled:wanted})});
    const res=await r.json();
    if(res&&res.ok){
      box.checked=!!res.enabled;
      toast(res.enabled?'Verbose logging on':'Verbose logging off');
    } else {
      box.checked=prior; // revert — the request didn't actually take effect
      toast("Couldn't reach the daemon — no change made");
    }
  }catch(err){
    box.checked=prior;
    toast("Couldn't reach the board");
  }
  delete box.dataset.pending;
  box.disabled=false;
}
async function _cockpitLiveSessionCount(){
  return (await fetchSessions()).rows.length;
}
export async function restartDaemon(){
  const n=await _cockpitLiveSessionCount();
  // t-89b1: the restart runs inside the confirm when sessions are live, else under the Restart button's spinner
  if(n>0){ if(!(await cockpitConfirm({title:'Restart the Cockpit daemon?', body:n+' active agent session'+(n===1?'':'s')+' across all projects will be ended.', okLabel:'Restart', danger:true, busyLabel:'Restarting\u2026', action:()=>daemonPost('restart',n)}))) return; }
  else await withBusy(document.getElementById('ad-restart'),'Restarting\u2026',()=>daemonPost('restart',n));
  setTimeout(loadAdmin,600);
}
async function daemonPost(what,n){
  try{
    const r=await fetch(what==='restart'?'/api/cockpit-restart':'/api/cockpit-stop',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({force:n>0})});
    const res=await r.json();
    if(what==='restart') toast(res&&res.restarted ? '✓ Daemon restarted' : (res&&res.running ? 'Daemon still running (older build?)' : "Couldn't restart daemon"));
    else toast(res&&res.stopped ? '✓ Daemon stopped' : (res&&res.running===false ? 'Daemon was not running' : "Couldn't stop daemon"));
  }catch(e){ toast("Couldn't reach the board"); }
}
// t-a30c: same shape as restartDaemon, minus the relaunch — the daemon comes
// back on its own next time a cockpit tab is opened (ensure_cockpit). Unlike
// Restart, Stop ALWAYS confirms (not just when sessions are live) — it's
// presented as a destructive action (red hover), so the confirm shouldn't
// disappear just because the daemon happens to be idle right now.
export async function stopDaemon(){
  const n=await _cockpitLiveSessionCount();
  const body=n>0 ? (n+' active agent session'+(n===1?'':'s')+' across all projects will be ended.') : 'The daemon will exit. It restarts automatically next time a cockpit tab is opened.';
  if(!(await cockpitConfirm({title:'Stop the Cockpit daemon?', body, okLabel:'Stop', danger:true, busyLabel:'Stopping\u2026', action:()=>daemonPost('stop',n)}))) return;
  setTimeout(loadAdmin,600);
}
// ── Admin > Integrity (t-2af0): read-only. GET /api/integrity; "Check again" re-reads getcanon.dev (?refresh=1). No write route.
const IG_STATE={
  'verified':['ok','Verified','These files were compared with the hashes published for this release.'],
  'not-from-release':['mute','Not a release install','There is no released copy to compare with, so nothing is shown as checked.'],
  'not-checked':['warn','Not checked','The published hashes could not be read or did not verify, so nothing is shown as checked.'],
  'list-pending':['mute','List pending','This release has no published hash list yet.'],
  'git-error':['warn','Git error','git could not read this install, so it cannot be compared with its release and sprint complete refuses to close until git answers.'],   // t-591b
};
const igCardFiles=r=>new Set((r.agents||[]).map(a=>a.graded_by));   // a protocol file shown in an agent's card is not listed twice
const IG_GROUPS=[['agents','Agents'],['prompts','Prompts and protocol'],['tools','Gate files'],['programs','Programs'],['scripts','Scripts and launchers']];
async function igLoad(refresh){
  const box=document.getElementById('ig-body'); if(!box) return;
  box.innerHTML='<div class="setting-d">Checking\u2026</div>';
  let r; try{ r=await (await fetch('/api/integrity'+(refresh?'?refresh=1':''))).json(); }catch(e){ box.innerHTML='<div class="setting-d">Could not reach the board.</div>'; return; }
  const dflt={}; try{ const m=await (await fetch('/api/admin/model-tiers')).json(); Object.keys(m.defaults||{}).forEach(st=>{ const id=((m.defaults||{})[st]||{}).claude; const e=(m.models.anthropic||[]).find(x=>x.id===id); if(e) dflt[st]=e.name; }); }catch(e){}   // t-8f6d: each gate's Claude Code pick in Admin; the agent file's own model is only the floor
  let [cls,label,note]=IG_STATE[r.state]||['mute',r.state,''];
  // t-dccb: a differing file is said at the top: the strip leaves green, and the note under it names the files and whether the close is blocked
  const differ=r.state==='verified'?(r.files||[]).filter(x=>x.status!=='match'):[];
  if(differ.length){ cls='warn'; label='Files differ'; }
  // the sentence follows what differs, not r.blocking alone: gate files first (they block), then scripts, else just "differs" (the programs manifest)
  const badNote=()=>{ const ordered=differ.filter(x=>x.gate).concat(differ.filter(x=>!x.gate));
    const names=ordered.slice(0,3).map(x=>`<code>${esc(x.path)}</code>`).join(', ')+(ordered.length>3?` +${ordered.length-3} more`:'');
    const what=ordered[0].gate?'A gate file or gate prompt differs, so <code>sprint complete</code> will refuse to close until it is put back'
      :differ.some(x=>x.group==='scripts')?'A script or launcher differs from the release. It was changed after install: put it back unless you made the change'
      :'A file differs from the release';
    return `<div class="setting-d ig-block">${what}: ${names}.</div>`; };
  let h=`<div class="ig-strip ig-${cls}"><b>${esc(label)}</b>${r.tag?' \u00b7 '+esc(r.tag):''}${r.state==='verified'?` \u00b7 ${r.match} of ${r.total} files match${differ.length?` \u00b7 ${differ.length} differ${differ.length===1?'s':''}`:''}${r.source==='cached'?' \u00b7 saved list':''}`:''}`+
    `<button type="button" class="ig-again b-accent" id="ig-again">Check again</button></div>`+
    (differ.length?badNote():`<div class="setting-d">${esc(r.reason||note)}</div>`);
  {
    const files=r.files||[];
    const stateLabel=(IG_STATE[r.state]||[0,r.state])[1];
    const pill=rows=>{ if(r.state!=='verified') return `<span class="ig-pill ig-pill-mute">${esc(stateLabel)}</span>`; const bad=rows.filter(x=>x.status!=='match').length; return bad?`<span class="ig-pill ig-pill-bad">${bad} differ${bad===1?'s':''}</span>`:`<span class="ig-pill ig-pill-ok">Matches ${esc(r.tag)}</span>`; };
    const fileRow=x=>`<div class="ig-frow ig-${x.status}"><span class="ig-dot"></span><code>${esc(x.path)}</code>`+(x.gate?'<span class="ig-gate">gate file</span>':'')+
      (x.status==='changed'||x.status==='missing'?`<span class="ig-st">${esc(x.status)}</span>`:'')+
      (x.restore?`<div class="ig-fix">Put it back: <code>${esc(x.restore)}</code> <button type="button" class="ig-copy b-neutral" data-cmd="${escAttr(x.restore)}">Copy</button></div>`:'')+`</div>`;
    h+=IG_GROUPS.map(([g,name])=>{
      const rows=files.filter(x=>x.group===g&&!(g==='prompts'&&igCardFiles(r).has(x.path))); if(!rows.length) return '';
      let body;
      if(g==='agents'){
        body=(r.agents||[]).map(a=>{
          const own=rows.filter(x=>x.path===a.file)[0];
          const extra=files.filter(x=>x.path===a.graded_by);
          const list=[own].concat(extra).filter(Boolean);
          const kv=(k,v,c)=>v?`<div class="ig-kv"><span class="ig-k">${k}</span><span${c?` class="${c}"`:''}>${v}</span></div>`:'';
          return `<div class="ig-card ig-agent"><div class="ig-card-h"><b class="ig-name">${esc(a.name)}</b>`+
            (a.role?`<span class="ig-badge">${esc(a.role)}</span>`:'')+(a.read_only?'<span class="ig-badge" title="No Edit or Write tool. The shell can still write.">read-only</span>':'')+
            `<span class="ig-card-pill">${pill(list)}</span></div>`+
            kv('Model',esc(a.model)+(a.step&&dflt[a.step]?` <span class="ig-note">\u00b7 Admin default: ${esc(dflt[a.step])} (${esc(a.step_label||a.step)}, Claude Code)</span>`:''),'ig-mono')+kv('Effort',esc(a.effort))+kv('Tools',esc(a.tools))+kv('Writes',a.writes?`<code class="ig-mono">${esc(a.writes)}</code> only`:'')+
            `<div class="ig-files">${list.map(fileRow).join('')}</div>`+
            (a.prompt?`<details class="ig-prompt"><summary>Prompt \u00b7 ${esc(a.file)}</summary><div class="ig-md">${safeMd(a.prompt)}</div></details>`:'')+`</div>`;
        }).join('')||rows.map(fileRow).join('');
        const shown=new Set((r.agents||[]).flatMap(a=>[a.file,a.graded_by]));
        const rest=rows.filter(x=>!shown.has(x.path)); if(rest.length) body+=`<div class="ig-card"><div class="ig-files">${rest.map(fileRow).join('')}</div></div>`;
      } else if(g==='scripts'){   // t-16f5: about 240 files; a differing one is always on show, the rest sit in a closed list
        const bad=rows.filter(x=>x.status!=='match'), ok=rows.filter(x=>x.status==='match');
        body=`<div class="ig-card"><div class="ig-files">${bad.map(fileRow).join('')}</div>`+(ok.length?`<details class="ig-prompt"><summary>${bad.length?'Matching':'All'} ${ok.length} file${ok.length===1?'':'s'}</summary><div class="ig-files">${ok.map(fileRow).join('')}</div></details>`:'')+`</div>`;
      } else body=`<div class="ig-card"><div class="ig-files">${rows.map(fileRow).join('')}</div></div>`;
      const inAgents=g==='agents'?rows.concat(files.filter(x=>(r.agents||[]).some(a=>a.graded_by===x.path))):rows;
      return `<div class="ig-ghead"><span class="ig-group">${esc(name)}</span><span class="ig-count">${rows.length} file${rows.length===1?'':'s'}</span>${pill(inAgents)}</div>${body}`;
    }).join('');
    if(r.state==='verified'&&!r.scripts_listed) h+='<div class="setting-d">This release\u2019s list does not name its scripts, so they are not checked.</div>';
  }
  box.innerHTML=h;
  document.getElementById('ig-again').addEventListener('click',()=>igLoad(true));
  box.querySelectorAll('.ig-copy').forEach(b=>b.addEventListener('click',async()=>{
    try{ await navigator.clipboard.writeText(b.dataset.cmd); toast('Copied'); }catch(e){ toast('Select the command and copy it'); }
  }));
}
// t-565f: admin's load-time code, run once at the end (the module version keeps it in initAdmin()).
// t-d40b: Admin's own tabs; t-4bbd: top level, so desktop Settings can show one panel at a time too.
const AD_TABS=['tiers','logging','integrity'];
export function showAdminPanel(name){   // t-4bbd: also desktop Settings' Model tiers, Logging, Integrity pages
  document.querySelectorAll('.ad-tab').forEach(b=>{ const on=b.dataset.adtab===name; b.classList.toggle('active',on); b.setAttribute('aria-selected',String(on)); b.tabIndex=on?0:-1; });
  AD_TABS.forEach(n=>{ const p=document.getElementById('ad-panel-'+n); if(p) p.hidden=n!==name; });
  if(name==='integrity') igLoad(false);
  if(name==='logging') lgLoad();
}
export function initAdmin(){

// Restart/Stop both reuse the daemon's token-free /api/cockpit-restart|-stop
// (busy-confirm + re-poll) — OS pid-kill only, never the daemon's own
// token-gated shutdown route (t-ddc8).
// t-d40b: Admin's own tabs. The daemon panel and the agent list above stay on every tab; Model tiers is the default.
function initAdminTabs(){
  const strip=document.querySelector('.ad-tabs'); if(!strip) return;
  strip.addEventListener('click',e=>{ const b=e.target.closest('.ad-tab'); if(b) showAdminPanel(b.dataset.adtab); });
  strip.addEventListener('keydown',e=>{   // the tablist keys: arrows step, Home and End jump
    const cur=AD_TABS.indexOf((strip.querySelector('.ad-tab.active')||{dataset:{}}).dataset.adtab); let n=cur;
    if(e.key==='ArrowRight') n=(cur+1)%AD_TABS.length; else if(e.key==='ArrowLeft') n=(cur-1+AD_TABS.length)%AD_TABS.length;
    else if(e.key==='Home') n=0; else if(e.key==='End') n=AD_TABS.length-1; else return;
    e.preventDefault(); showAdminPanel(AD_TABS[n]); document.getElementById('ad-tab-'+AD_TABS[n]).focus();
  });
}
document.addEventListener('DOMContentLoaded',()=>{
  initAdminTabs();
  const rb=document.getElementById('ad-restart');
  if(rb) rb.addEventListener('click',restartDaemon);
  const sb=document.getElementById('ad-stop');
  if(sb) sb.addEventListener('click',stopDaemon);
  const db=document.getElementById('ad-debug-toggle');
  if(db) db.addEventListener('change',onDebugToggleChange);
});
}

// ── t-1bd5: Admin > Logging ──────────────────────────────────────────────
// The activity log's settings and checks. Everything written to the page below is text (textContent), never HTML: a day name or a
// reason comes from files anyone who can write ~/.canon/events controls.
let lgState=null;
const lgLabel=n=>n===365?'1 year':n+' days';
const lgPlural=(n,w)=>n+' '+w+(n===1?'':'s');
function lgSize(n){ return n>=1048576?(n/1048576).toFixed(1)+' MB':n>=1024?Math.round(n/1024)+' KB':n+' bytes'; }
async function lgCall(path,body){
  try{
    const r=await fetch(path,body===undefined?{}:{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});
    let j=null; try{ j=await r.json(); }catch(e){}
    return {code:r.status,j};
  }catch(e){ return {code:0,j:null}; }
}
function lgRender(st){
  lgState=st;
  const $=id=>document.getElementById(id);
  $('lg-dir').textContent=st.dir;
  const sel=$('lg-keep');
  sel.textContent='';
  (st.retention_options||[]).forEach(n=>{
    const o=document.createElement('option'); o.value=String(n);
    o.textContent=lgLabel(n)+(n===st.retention_default?' (default)':'');
    o.selected=n===st.retention_days; sel.appendChild(o);
  });
  sel.disabled=false;
  const note=$('lg-keep-note');
  if(st.settings_error) note.textContent='The settings file cannot be read ('+st.settings_error+'), so '+lgLabel(st.retention_days)+' applies.';
  else if(!st.days) note.textContent='Nothing is stored yet. Days older than this are removed once a day.';
  else{
    const age=Math.max(0,Math.round((Date.now()-Date.parse(st.oldest+'T00:00:00Z'))/86400000));
    note.textContent=age<st.retention_days?'Nothing to remove yet: the oldest day is '+lgPlural(age,'day')+' old.':'Days older than this are removed once a day.';
  }
  const c=$('lg-compress'); c.checked=!!st.compress; c.disabled=false;
  $('lg-where').textContent=st.dir+(st.days?' \u00b7 '+lgPlural(st.days,'day')+', '+lgPlural(st.files,'file')+', '+lgSize(st.bytes)+', '+st.oldest+' to '+st.newest:' \u00b7 empty');
  $('lg-delete').disabled=!st.files;
}
async function lgLoad(){
  const {j}=await lgCall('/api/admin/logging');
  if(j&&j.ok) lgRender(j); else document.getElementById('lg-keep-note').textContent="Couldn't read the activity log's state.";
  lgVerify(true);
}
async function lgSave(body,label){
  const {code,j}=await lgCall('/api/admin/logging',body);
  if(code===409&&j&&j.needs_confirm){
    const ok=await cockpitConfirm({title:'Keep for '+label+'?',body:'The next maintenance will remove '+lgPlural(j.would_remove_days,'day')+' ('+lgPlural(j.would_remove_files,'file')+') older than that. It cannot be undone. Maintenance runs when the first event of a day is written, and every hour while the Cockpit daemon runs.',okLabel:'Keep '+label,danger:true,focusCancel:true});
    if(!ok){ lgRender(lgState); return; }
    return lgSave(Object.assign({},body,{confirm_remove:true}),label);
  }
  if(j&&j.ok){ lgRender(j); toast('Saved'); }
  else{ toast((j&&j.error)||"Couldn't reach the board \u2014 no change made"); if(lgState) lgRender(lgState); }
}
async function lgVerify(quiet){
  const seal=document.getElementById('lg-seal'), out=document.getElementById('lg-out');
  seal.className='lg-seal'; seal.textContent='Checking\u2026';
  const {j}=await lgCall('/api/admin/logging/verify');
  if(!j||!j.ok){ seal.textContent='Not checked'; seal.className='lg-seal lg-seal-warn'; return; }
  seal.textContent=j.summary;
  seal.className='lg-seal '+(j.intact?'lg-seal-ok':'lg-seal-bad');
  out.textContent='';
  const rows=(j.results||[]).filter(r=>r.result!=='intact');
  rows.forEach(r=>{
    const d=document.createElement('div'); d.className='lg-row lg-row-'+r.result;
    d.textContent=r.day+'  '+r.result+(r.why?'  ('+r.why+')':''); out.appendChild(d);
  });
  out.hidden=!rows.length;
  if(!quiet) toast(j.summary);
}
async function lgDelete(){
  const st=lgState||{};
  const ok=await cockpitConfirm({title:'Delete the activity log?',body:'This removes '+lgPlural(st.days||0,'day')+(st.oldest?' ('+st.oldest+' to '+st.newest+')':'')+' and the seal file from this computer. It cannot be undone. A new log starts with a note that this one was deleted.',okLabel:'Delete',danger:true,focusCancel:true,busyLabel:'Deleting\u2026',
    action:async()=>{ const {j}=await lgCall('/api/admin/logging/delete',{confirm:'delete'});
      if(j&&j.ok) toast('Activity log deleted');
      else toast((j&&j.error)||"Couldn't reach the board \u2014 nothing deleted"); }});
  if(ok) lgLoad();
}
async function lgReveal(e){
  const {j}=await withBusy(e.currentTarget,'Opening\u2026',()=>lgCall('/api/admin/logging/reveal',{}));
  if(!(j&&j.ok)) toast((j&&j.error)||"Couldn't open the folder");
}
document.addEventListener('DOMContentLoaded',()=>{
  const on=(id,ev,fn)=>{ const el=document.getElementById(id); if(el) el.addEventListener(ev,fn); };
  on('lg-keep','change',e=>{ e.target.disabled=true; const n=Number(e.target.value); lgSave({retention_days:n},lgLabel(n)); });
  on('lg-compress','change',e=>{ e.target.disabled=true; lgSave({compress:e.target.checked},'compress'); });
  on('lg-verify','click',()=>lgVerify(false));
  on('lg-delete','click',lgDelete);
  on('lg-reveal','click',lgReveal);
});
