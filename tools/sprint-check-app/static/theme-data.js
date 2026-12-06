// t-4fa5: the Cockpit's themes (slice B). Declares only: imported by the shell (cockpit-theme.js) and the board
// (board-ui.js). A theme is 12 colours; derive() turns them into the shell's and the board's variables. Canon Dark and
// Canon Light are owned by the CSS (cockpit-shell.css, board-base.css): their entries here only feed the cards and the
// contrast test, and nothing is derived for them. Every third-party value comes from that project's own palette
// (THEMES.md: sources, licences, and the slots that took another palette colour to pass contrast).
export const THEMES = [
  { id: 'canon-light', name: 'Canon Light', mode: 'light', css: true,
    c: { bg: '#e8e8f0', surface: '#ffffff', border: '#dcdce8', text: '#1a1a2e', body: '#424269', muted: '#52527a', accent: '#6c5cf7', ok: '#16a34a', warn: '#b45309', bad: '#dc2626', info: '#2563eb', term: '#ffffff' } },
  { id: 'canon-dark', name: 'Canon Dark', mode: 'dark', css: true,
    c: { bg: '#1b2330', surface: '#232d3c', border: '#313d50', text: '#e6ebf2', body: '#a7b0c0', muted: '#97a1b4', accent: '#7c6af7', ok: '#4ade80', warn: '#fbbf24', bad: '#f87171', info: '#60a5fa', term: '#0d131c' } },
  // Catppuccin (palette.json): Latte base/mantle/surface0/text/subtext1/subtext1/mauve/green/yellow/red/blue/base
  // (muted: subtext1, not subtext0, which reads 4.06 on mantle)
  { id: 'catppuccin-latte', name: 'Catppuccin Latte', mode: 'light',
    c: { bg: '#eff1f5', surface: '#e6e9ef', border: '#ccd0da', text: '#4c4f69', body: '#5c5f77', muted: '#5c5f77', accent: '#8839ef', ok: '#40a02b', warn: '#df8e1d', bad: '#d20f39', info: '#1e66f5', term: '#eff1f5' } },
  // Mocha base/surface0/surface1/text/subtext1/subtext0/mauve/green/yellow/red/blue/mantle
  { id: 'catppuccin-mocha', name: 'Catppuccin Mocha', mode: 'dark',
    c: { bg: '#1e1e2e', surface: '#313244', border: '#45475a', text: '#cdd6f4', body: '#bac2de', muted: '#a6adc8', accent: '#cba6f7', ok: '#a6e3a1', warn: '#f9e2af', bad: '#f38ba8', info: '#89b4fa', term: '#181825' } },
  // Tokyo Night (enkia README): night bg, storm bg, terminal black, terminal white, editor fg, markdown text, blue,
  // green(strings), yellow, red, cyan, night bg
  { id: 'tokyo-night', name: 'Tokyo Night', mode: 'dark',
    c: { bg: '#1a1b26', surface: '#24283b', border: '#414868', text: '#c0caf5', body: '#a9b1d6', muted: '#9aa5ce', accent: '#7aa2f7', ok: '#9ece6a', warn: '#e0af68', bad: '#f7768e', info: '#7dcfff', term: '#1a1b26' } },
  // Nord: nord0/nord1/nord3/nord6/nord5/nord4/nord8/nord14/nord13/nord11/nord9/nord0
  { id: 'nord', name: 'Nord', mode: 'dark',
    c: { bg: '#2e3440', surface: '#3b4252', border: '#4c566a', text: '#eceff4', body: '#e5e9f0', muted: '#d8dee9', accent: '#88c0d0', ok: '#a3be8c', warn: '#ebcb8b', bad: '#bf616a', info: '#81a1c1', term: '#2e3440' } },
  // Dracula (spec): Background/Background Light/Selection/Foreground/Foreground/Cyan/Purple/Green/Yellow/Red/Cyan/
  // Background Dark
  { id: 'dracula', name: 'Dracula', mode: 'dark',
    c: { bg: '#282a36', surface: '#343746', border: '#44475a', text: '#f8f8f2', body: '#f8f8f2', muted: '#8be9fd', accent: '#bd93f9', ok: '#50fa7b', warn: '#f1fa8c', bad: '#ff5555', info: '#8be9fd', term: '#21222c' } },
  // Gruvbox (gruvbox.vim): dark0/dark1/dark2/light1/light2/light3/bright_yellow/bright_green/bright_orange/bright_red/
  // bright_blue/dark0_hard (muted: light3, not light4, which reads 4.17 on dark1)
  { id: 'gruvbox-dark', name: 'Gruvbox Dark', mode: 'dark',
    c: { bg: '#282828', surface: '#3c3836', border: '#504945', text: '#ebdbb2', body: '#d5c4a1', muted: '#bdae93', accent: '#fabd2f', ok: '#b8bb26', warn: '#fe8019', bad: '#fb4934', info: '#83a598', term: '#1d2021' } },
];

const rgb = (h) => [1, 3, 5].map(i => parseInt(h.slice(i, i + 2), 16));
const hex = (a) => '#' + a.map(v => Math.round(v).toString(16).padStart(2, '0')).join('');
// WCAG 2.x relative luminance and contrast ratio
const lum = (h) => { const c = rgb(h).map(v => v / 255).map(v => (v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4))); return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]; };
export function contrast(a, b) { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); }
const mix = (a, b, t) => { const x = rgb(a), y = rgb(b); return hex(x.map((v, i) => v + (y[i] - v) * t)); };
const alpha = (h, a) => `rgba(${rgb(h).join(',')},${a})`;
// text on a fill: whichever of the theme's own text and bg reads better on it
export const ink = (c, fill) => (contrast(c.text, fill) >= contrast(c.bg, fill) ? c.text : c.bg);

// t-1f4a: --text-dim is text, so it holds 4.5:1 on every surface it sits on (--bg, --panel, --border-muted): the dimmest
// step from muted toward bg (0.5 down to 0) that does; muted itself when even that fails (never lighter than muted)
const dimText = (c) => {
  const surfaces = [c.bg, c.surface, mix(c.surface, c.border, 0.5)];
  for (let i = 50; i >= 0; i--) { const v = mix(c.muted, c.bg, i / 100); if (surfaces.every(s => contrast(v, s) >= 4.5)) return v; }
  return c.muted;
};

// derive(theme) -> { shell, board }: the shell's and the board's variables. The `--th-*` names are set only here:
// the CSS reads them as var(--th-x, <Canon's colour>), so Canon, which never sets them, keeps its exact colours.
export function derive(t) {
  const c = t.c, dark = t.mode === 'dark';
  const shared = {
    '--bg': c.bg, '--border': c.border, '--border-hover': mix(c.border, c.muted, 0.3), '--border-muted': mix(c.surface, c.border, 0.5),
    '--text': c.text, '--text-body': c.body, '--text-muted': c.muted, '--text-dim': dimText(c),
    '--accent': c.accent, '--col-done': c.ok, '--col-progress': c.info, '--col-discarded': c.bad,
    '--st-need': c.bad, '--st-work': c.warn, '--st-done': c.info, '--st-idle': c.ok,
    // both pages: the desktop shell reads the surfaces too (t-4bbd: without them a theme's sidebar kept Canon's slate)
    '--surface': c.surface, '--surface-raised': mix(c.surface, c.border, 0.5), '--surface-hover': c.border,
  };
  const th = {
    '--th-text': c.text, '--th-title': c.text,
    '--th-on-accent': ink(c, c.accent), '--th-on-bad': ink(c, c.bad), '--th-on-ok': ink(c, c.ok),
    '--th-on-ok-dim': alpha(ink(c, c.ok), 0.65),
    '--th-knob': dark ? c.text : c.surface, '--th-hover-soft': alpha(c.text, 0.05),
    '--th-accent': c.accent, '--th-accent-soft': alpha(c.accent, 0.12), '--th-accent-line': alpha(c.accent, 0.4),
    '--th-muted-fill': c.muted, '--th-muted-ink': ink(c, c.muted), '--th-info-soft': alpha(c.info, 0.1),
  };
  for (const k of ['ok', 'warn', 'bad']) {
    if (k !== 'bad') th[`--th-${k}`] = c[k];   // t-e523: no CSS reads a bare --th-bad (the red is --col-discarded)
    th[`--th-${k}-soft`] = alpha(c[k], dark ? 0.1 : 0.14);
    th[`--th-${k}-line`] = alpha(c[k], dark ? 0.35 : 0.6);
    th[`--th-${k}-ink`] = dark ? c[k] : mix(c[k], c.text, 0.45);
  }
  const shell = { ...shared, ...th,
    '--panel': c.surface, '--accent-dim': alpha(c.accent, dark ? 0.14 : 0.1), '--amber': c.warn,
    '--card-stat': mix(c.accent, c.text, 0.4), '--scrim': dark ? 'rgba(0,0,0,.6)' : alpha(c.text, 0.35),
  };
  const board = { ...shared, ...th,
    '--st-ink': dark ? c.bg : c.surface,
    '--modal-border': mix(c.border, c.muted, 0.2), '--panel-border': mix(c.surface, c.border, 0.7),
    '--accent-dim': alpha(c.accent, dark ? 0.12 : 0.1), '--glow-tint': alpha(c.accent, dark ? 0.09 : 0.05),
    '--card-shadow': dark ? 'inset 0 1px 0 rgba(255,255,255,.04), 0 2px 10px rgba(0,0,0,.35)' : 'inset 0 1px 0 rgba(255,255,255,.6), 0 1px 5px rgba(0,0,0,.08)',
    '--scenario-bg': mix(c.surface, c.accent, 0.06), '--scenario-border': mix(c.border, c.accent, 0.25), '--scenario-keyword': c.accent,
    '--col-open': c.muted, '--col-done-contrast': ink(c, c.ok), '--badge-fg': dark ? c.bg : c.surface,
  };
  return { shell, board };
}

// The saved choice: { mode, light, dark } under 'canon-theme' (an older 'dark'/'light' still reads). readChoice turns
// whatever is stored into a valid one; a theme of the wrong mode or an unknown id falls back to Canon's.
export const KEY = 'canon-theme', CACHE_KEY = 'canon-theme-vars', CACHE_V = 1;
export const MODES = ['system', 'light', 'dark'];
const DEFAULT = { mode: 'dark', light: 'canon-light', dark: 'canon-dark' };
export function readChoice(raw) {
  if (raw === 'dark' || raw === 'light') return { ...DEFAULT, mode: raw };
  let c = null;
  try { c = JSON.parse(raw); } catch (e) {}
  if (!c || typeof c !== 'object' || !MODES.includes(c.mode)) return { ...DEFAULT };
  // a user theme's id is kept even before (or without) its file: themeFor shows Canon until it is there (t-f889, user)
  const pick = (m) => (THEMES.some(t => t.id === c[m] && t.mode === m) || (typeof c[m] === 'string' && USER_ID.test(c[m])) ? c[m] : DEFAULT[m]);
  return { mode: c.mode, light: pick('light'), dark: pick('dark') };
}
export const effectiveMode = (choice, osDark) => (choice.mode === 'system' ? (osDark ? 'dark' : 'light') : choice.mode);
export const themeById = (id) => THEMES.find(t => t.id === id) || userThemes.find(t => t.id === id);
// The theme to show for mode m: the pick, or Canon's for that mode when the pick is a user theme whose file is gone,
// broken or now of the other mode. null while the user themes have not loaded yet: the caller keeps what is painted.
export function themeFor(choice, m) {
  const t = themeById(choice[m]);
  if (t && t.mode === m) return t;
  if (!userLoaded && USER_ID.test(choice[m])) return null;
  return themeById(DEFAULT[m]);
}
// What theme-boot.js re-applies before the first paint: the derived variables of the choice's third-party themes
// (both of them under System, so an OS change between visits still paints right). Canon needs none: its CSS owns it.
export function cacheFor(choice) {
  const themes = {};
  for (const m of ['light', 'dark']) { const t = themeById(choice[m]); if (t && !t.css && t.mode === m) themes[t.id] = { mode: t.mode, ...derive(t) }; }
  return { v: CACHE_V, themes };
}

// ── User themes (t-f889) ──
// Files in $CANON_HOME/themes, listed by GET /api/themes. The board checks them (sprint-check-go); the
// page checks every entry again here before using it, with the same rules and reasons (tests/theme-files-parity.sh
// holds the two to theme.schema.json). Only checked entries reach derive(), the cards or the cache.
const THEME_KEYS = ['bg', 'surface', 'border', 'text', 'body', 'muted', 'accent', 'ok', 'warn', 'bad', 'info', 'term'];
const USER_FILE = /^[a-z0-9][a-z0-9-]{0,29}\.json$/, USER_ID = /^user-[a-z0-9][a-z0-9-]{0,29}$/;
const USER_NAME = /^[A-Za-z0-9 ._()+-]{1,40}$/, USER_HEX = /^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/;
const own = (o, k) => Object.prototype.hasOwnProperty.call(o, k);
const isObj = (o) => !!o && typeof o === 'object' && !Array.isArray(o);
// a parsed theme file -> '' (valid) or the reason, as the servers word it
export function checkTheme(o) {
  if (!isObj(o) || Object.keys(o).length !== 3 || !own(o, 'name') || !own(o, 'mode') || !own(o, 'colors')) return 'must be an object with exactly name, mode and colors';
  if (typeof o.name !== 'string' || !USER_NAME.test(o.name)) return 'name must be 1-40 letters, digits, spaces or . _ ( ) + -';
  if (o.mode !== 'light' && o.mode !== 'dark') return 'mode must be light or dark';
  const c = o.colors;
  if (!isObj(c) || Object.keys(c).length !== THEME_KEYS.length || !THEME_KEYS.every(k => own(c, k))) return 'colors must have exactly the 12 keys';
  for (const k of THEME_KEYS) if (typeof c[k] !== 'string' || !USER_HEX.test(c[k])) return `colors.${k} must be #rgb or #rrggbb`;
  return '';
}
const long = (h) => (h.length === 4 ? '#' + [1, 2, 3].map(i => h[i] + h[i]).join('') : h).toLowerCase();
// one /api/themes entry -> a theme like the built-ins (6-digit colours), or null
export function validateTheme(e) {
  if (!isObj(e) || typeof e.file !== 'string' || !USER_FILE.test(e.file) || e.id !== 'user-' + e.file.slice(0, -5)) return null;
  if (checkTheme({ name: e.name, mode: e.mode, colors: e.colors })) return null;
  const c = {};
  for (const k of THEME_KEYS) c[k] = long(e.colors[k]);
  return { id: e.id, name: e.name, mode: e.mode, user: true, file: e.file, c };
}
// the readability floor the built-ins are held to (THEMES.md): the failing pair with the lowest ratio, or null
export function lowContrast(t) {
  const c = t.c, pairs = [['text on background', c.text, c.bg, 4.5], ['muted text on panels', c.muted, c.surface, 4.5],
    ['accent on background', c.accent, c.bg, 3], ['text on the accent', ink(c, c.accent), c.accent, 3]];
  let worst = null;
  for (const [what, a, b, min] of pairs) { const r = contrast(a, b); if (r < min && (!worst || r < worst.ratio)) worst = { what, ratio: r, min }; }
  return worst;
}
let userThemes = [], userLoaded = false, userLoading = null;
export const userThemeList = () => userThemes;
// fetch and check the list; resolves to { themes, rejected, dir, error }. A failed fetch counts as loaded with no
// user themes (a saved pick then shows Canon, and stays saved).
export function loadUserThemes() {
  if (userLoading) return userLoading;
  userLoading = fetch('/api/themes').then(r => r.json()).catch(() => null).then(d => {
    const ok = isObj(d) && Array.isArray(d.themes) && Array.isArray(d.rejected);
    const themes = [], rejected = [];
    if (ok) {
      for (const e of d.themes.slice(0, 50)) { const t = validateTheme(e); if (t) themes.push(t); else rejected.push({ file: isObj(e) && typeof e.file === 'string' ? e.file.slice(0, 80) : '?', reason: 'failed the page\'s own check' }); }
      for (const r of d.rejected.slice(0, 200)) if (isObj(r) && typeof r.file === 'string' && typeof r.reason === 'string') rejected.push({ file: r.file.slice(0, 80), reason: r.reason.slice(0, 120) });
    }
    userThemes = themes; userLoaded = true; userLoading = null;
    return { themes, rejected, dir: ok && typeof d.dir === 'string' ? d.dir : '', exists: ok && d.exists === true, error: !ok ? 'could not read the theme list' : (typeof d.error === 'string' ? d.error : '') };
  });
  return userLoading;
}
// The names a theme may set: derive()'s vocabulary and nothing else, so the page's own inline variables (the sidebar's
// --side-w) are never touched (break-it). theme-boot.js carries the same pattern; tests/sprint-check-theme.js keeps
// the two equal and checks every derive() name matches and no layout name does.
export const THEME_NAME = /^--(th-[a-z0-9-]+|bg|panel|panel-border|surface|surface-[a-z]+|border|border-[a-z]+|modal-border|text|text-[a-z]+|accent|accent-dim|glow-tint|card-stat|card-shadow|scrim|amber|badge-fg|col-[a-z-]+|st-[a-z]+|scenario-[a-z]+)$/;
// Set a derived map on an element's style, after removing the theme variables set before (switching back to Canon).
export function setVars(el, vars) {
  for (const p of [...el.style]) if (THEME_NAME.test(p)) el.style.removeProperty(p);
  if (vars) for (const [k, v] of Object.entries(vars)) el.style.setProperty(k, v);
}
