// t-565f: the Cockpit shell's core code (was part of cockpit.html's one script). Declarations only: the
// load-time code is initCore(), which cockpit-main.js runs in order once every module has loaded.
import { hideCloseWarn } from './cockpit-sessions.js';
import { toggleKeysSheet } from './cockpit-keys.js';
import { closeTabMenu } from './cockpit-tabs.js';

// esc/escAttr live in html-escape.js (shared with the board); re-exported so importers keep one path.
import { esc, escAttr } from './html-escape.js';
import { withBusy } from './busy.js';
export { esc, escAttr };
// t-ac13: /desktop serves this shell as the desktop app's window (desktop-shell.js); one test for it.
export const IS_DESKTOP=location.pathname==='/desktop';
export function toast(msg){const t=document.getElementById('toast');t.textContent=msg;t.classList.add('show');setTimeout(()=>t.classList.remove('show'),2600);}

// ── Reusable canon-styled confirm (t-5849) ─────────────────────────────────
// Replaces native confirm()/prompt(). Returns a Promise<bool> (true=OK).
// opts: {title, body, okLabel, cancelLabel, danger, okOnly, code, focusCancel, action, busyLabel}.
// t-89b1: with `action` (async), OK keeps the dialog open and runs it under withBusy on OK (Cancel disabled; Escape, Enter
// and a scrim click wait), then closes: the promise resolves true, or rejects with what the action threw.
let _ccResolve=null, _ccReject=null, _ccAction=null, _ccBusyLabel='', _ccBusy=false;
function _ccHide(){
  document.getElementById('cconfirm').classList.remove('show');
  document.removeEventListener('keydown',_ccKey,true);
  const r=_ccResolve, j=_ccReject; _ccResolve=_ccReject=_ccAction=null;
  return [r,j];
}
async function _ccRun(){
  _ccBusy=true;
  const cancel=document.getElementById('cc-cancel');
  cancel.disabled=true;
  let failed=false, err;
  try{ await withBusy(document.getElementById('cc-ok'),_ccBusyLabel,_ccAction); }catch(e){ failed=true; err=e; }
  _ccBusy=false; cancel.disabled=false;
  const [r,j]=_ccHide();
  if(failed){ if(j) j(err); } else if(r) r(true);
}
function _ccClose(val){
  if(_ccBusy) return;   // the action is running: nothing closes the dialog under it
  if(!document.getElementById('cconfirm').classList.contains('show')) return;
  if(val && _ccAction){ _ccRun(); return; }
  const [r]=_ccHide();
  if(r) r(val);
}
function _ccKey(e){
  if(!document.getElementById('cconfirm').classList.contains('show')) return;
  if(e.key==='Escape'){ e.stopPropagation(); _ccClose(false); }
  // t-3c9a: Enter presses the focused button, so a dialog that opens on Cancel (Kill) isn't one keystroke from OK.
  else if(e.key==='Enter'){ e.stopPropagation(); _ccClose(document.activeElement!==document.getElementById('cc-cancel')); }
}
export function cockpitConfirm(opts){
  opts=opts||{};
  if(_ccBusy) return Promise.resolve(false);   // t-89b1: a save is running in the dialog; never swap it out from under it
  if(_ccResolve){ const prev=_ccResolve; _ccResolve=null; prev(false); }  // resolve any orphaned prior confirm
  _ccAction=typeof opts.action==='function'?opts.action:null; _ccBusyLabel=opts.busyLabel||'Saving\u2026';
  const s=document.getElementById('cconfirm');
  document.getElementById('cc-title').textContent=opts.title||'Are you sure?';
  document.getElementById('cc-body').textContent=opts.body||'';
  const ok=document.getElementById('cc-ok'), cancel=document.getElementById('cc-cancel');
  ok.textContent=opts.okLabel||'OK';
  ok.className='btn '+(opts.danger?'b-danger-main':'b-primary');   // the dialog's main action
  document.getElementById('cc-icon').classList.toggle('ci-danger',!!opts.danger);   // t-71c8: a danger confirm shows a red !
  cancel.textContent=opts.cancelLabel||'Cancel';
  cancel.style.display=opts.okOnly?'none':'';
  // optional read-only copyable command field (replaces the old prompt())
  const wrap=document.getElementById('cc-code-wrap'), code=document.getElementById('cc-code');
  if(opts.code){ code.value=opts.code; wrap.style.display=''; } else { code.value=''; wrap.style.display='none'; }
  s.classList.add('show');
  (opts.focusCancel&&!opts.okOnly?cancel:ok).focus();
  document.addEventListener('keydown',_ccKey,true);
  return new Promise((res,rej)=>{ _ccResolve=res; _ccReject=rej; });
}

// ── Help/tour overlay (t-c5e7) ────────────────────────────────────────────
let _helpVersionsLoaded=false;
export let _helpVersionsDone=Promise.resolve();   // settles when the Versions fetches have been applied (the specs await it before asserting an "unchanged" row)
export function openHelp(){
  document.getElementById('help-overlay').classList.add('open');
  if(!_helpVersionsLoaded){ _helpVersionsLoaded=true; _helpVersionsDone=loadHelpVersions(); }
}
function closeHelp(){ document.getElementById('help-overlay').classList.remove('open'); }
async function loadHelpVersions(){
  // Only stay "loaded" once /api/version arrived (it fills the canon row; /api/cockpit can fill the daemon row alone): a fetch that failed (the board restarting) must retry on the next open.
  setTimeout(()=>{ if(document.getElementById('hv-canon').textContent.trim()==='\u2014') _helpVersionsLoaded=false; },4000);
  return fillVersions({canon:'hv-canon', board:'hv-board', daemon:'hv-daemon'});
}
// canon, board build and cockpit-daemon build into the three elements named by ids: the Help panel and Admin's daemon panel show the same rows from here.
export async function fillVersions(ids){
  const set=(id,txt)=>{ const e=document.getElementById(id); if(e) e.textContent=txt; };
  try{ const v=await (await fetch('/api/version')).json();
    if(v&&v.version) set(ids.canon,v.version);
    if(v&&v.commit) set(ids.board,v.commit);
    if(v&&v.daemon) set(ids.daemon,v.daemon);
    if(ids.machine&&v&&v.machine){   // t-c542, t-8381: the hostname; OS, architecture, cores and RAM in its tooltip
      set(ids.machine,v.machine.host||'\u2014');
      const e=document.getElementById(ids.machine); if(e&&v.machine_line) e.title=v.machine_line+' \u00b7 every event names this host';
    }
  }catch(e){}
  // daemon build (best-effort) from /api/cockpit running_build
  try{ const ck=await (await fetch('/api/cockpit')).json();
    const rb=ck&&ck.running_build;
    if(rb&&rb.version){
      // t-4487: show the same string `cockpit-daemon --version` prints. A running build without a commit (an older daemon) must not
      // wipe a stamped string /api/version already filled in; it only fills an empty row.
      const el=document.getElementById(ids.daemon);
      if(el&&rb.commit&&rb.commit!=='dev') el.textContent=rb.version+' ('+rb.commit+')';   // a dev build prints bare, as --version does
      else if(el&&el.textContent.trim()==='\u2014') el.textContent=rb.version;
    }
  }catch(e){}
}
// t-565f: core's load-time code, run once at the end (the module version keeps it in initCore()).
export function initCore(){
document.addEventListener('DOMContentLoaded',()=>{
  document.getElementById('cc-ok').addEventListener('click',()=>_ccClose(true));
  document.getElementById('cc-cancel').addEventListener('click',()=>_ccClose(false));
  document.getElementById('cconfirm').addEventListener('click',e=>{ if(e.target.id==='cconfirm') _ccClose(false); });
  const copyBtn=document.getElementById('cc-copy');
  if(copyBtn) copyBtn.addEventListener('click',()=>{
    const v=document.getElementById('cc-code').value;
    try{ navigator.clipboard.writeText(v); toast('Copied'); }
    catch(e){ const i=document.getElementById('cc-code'); i.focus(); i.select(); }
  });
});
document.addEventListener('DOMContentLoaded',()=>{
  const hc=document.getElementById('help-close'); if(hc) hc.addEventListener('click',closeHelp);
  document.getElementById('help-btn').addEventListener('click',()=>openHelp());
  const ov=document.getElementById('help-overlay');
  if(ov) ov.addEventListener('click',e=>{ if(e.target===ov) closeHelp(); });
});
document.addEventListener('keydown',e=>{
  if(e.key==='Escape'){
    const cw=document.getElementById('closeWarn');
    if(cw&&cw.classList.contains('show')){ hideCloseWarn(); return; }
    const ov=document.getElementById('help-overlay'); if(ov&&ov.classList.contains('open')){ closeHelp(); }
    const ks=document.getElementById('keys-sheet'); if(ks&&ks.classList.contains('show')){ toggleKeysSheet(false); }
    closeTabMenu();
  }
});
}
