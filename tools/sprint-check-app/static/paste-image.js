// Clipboard image helpers shared by the board's ticket editors (board-panels.js) and the desktop composer (desktop-compose.js).

export const PASTE_IMAGE_EXT = { 'image/png': 'png', 'image/jpeg': 'jpg', 'image/gif': 'gif', 'image/webp': 'webp' };
export function readClipboardImages(e) {
  const items = e.clipboardData && e.clipboardData.items;
  if (!items) return [];
  const out = [];
  for (const item of items) {
    if (item.kind !== 'file') continue;
    const ext = PASTE_IMAGE_EXT[item.type];
    if (!ext) continue;
    const blob = item.getAsFile();
    if (blob) out.push({ blob, ext });
  }
  return out;
}

export function blobToBase64(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result).split(',')[1] || '');
    reader.onerror = () => reject(reader.error);
    reader.readAsDataURL(blob);
  });
}

export function insertPlainText(textarea, text) {
  textarea.focus();
  textarea.setSelectionRange(textarea.selectionStart, textarea.selectionEnd);
  document.execCommand('insertText', false, text);
}
