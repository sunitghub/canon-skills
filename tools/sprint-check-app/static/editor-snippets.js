// t-d1e0: the Gherkin snippets of the editor toolbar and their line-start insert, one copy for the web editor (board-docs.js) and the desktop composer.
export const SCENARIO_SNIPPET = '- [ ] **Scenario name**\n```gherkin\nScenario: Scenario name\n  Given \n  And \n  When \n  Then \n  And \n```\n';
export const SCENARIO_FILE_SNIPPET = '- [ ] **Scenario name**\n```gherkin-file\nfeatures/name.feature\nrunner: python dsl_runner.py\n```\n';

// the prefix, led by a newline when the caret is not at a line start
export function linePrefixForTextarea(textarea, prefix) {
  const start = textarea.selectionStart;
  const needsNewline = start > 0 && textarea.value[start - 1] !== '\n';
  return (needsNewline ? '\n' : '') + prefix;
}

// insert at the caret (the selection is kept in the text) and keep the box focused; the caller reacts to the box's `input` event
export function insertSnippetAtLine(textarea, snippet) {
  textarea.focus();
  const start = textarea.selectionStart, end = textarea.selectionEnd;
  const text = linePrefixForTextarea(textarea, snippet) + textarea.value.slice(start, end);
  textarea.setSelectionRange(start, end);
  document.execCommand('insertText', false, text);
}
