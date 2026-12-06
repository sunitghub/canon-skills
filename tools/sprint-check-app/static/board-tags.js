// t-37e8: ticket tags — the chips on cards and in the modal, and the board's use of the one dropdown (tag-menu.js, t-4bbd) shared by
// the New Ticket dialog and the ticket modal. All tag text reaches the page through esc() or textContent, never as markup.
import { esc, escAttr } from './board-helpers.js';
import { loadTagCatalog, openTagMenu as openMenu, tagLabel } from './tag-menu.js';
import { postWrite, renderBoard } from './board-render.js';

// Chips for a list of tags: at most `max` of them, then "+n". Empty list: nothing.
export function tagChipsHTML(tags, max = 3) {
  if (!tags.length) return '';
  const shown = tags.slice(0, max).map(t => `<span class="tag-chip" data-tag="${escAttr(t)}">${esc(tagLabel(t))}</span>`).join('');
  return shown + (tags.length > max ? `<span class="tag-more" title="${escAttr(tags.slice(max).map(tagLabel).join(', '))}">+${tags.length - max}</span>` : '');
}

// The board's menu: the shared checklist, writing through the board's postWrite, whose toast reports a failed write.
export function openTagMenu(opts) {
  return openMenu({ ...opts, post: postWrite });
}

// Saves a ticket's tags (the modal's change handler). True when the server kept them.
export async function saveTicketTags(t, tags) {
  const res = await postWrite(`/api/ticket/${t.id}/tags`, { tags }, `tag ${t.id}`);
  if (!res.ok) return false;
  t.tags = tags.join(',');
  renderBoard();
  return true;
}

export function initTags() {
  loadTagCatalog().then(() => renderBoard());
}
