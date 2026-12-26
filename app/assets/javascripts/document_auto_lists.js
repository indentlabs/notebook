// Auto-lists for the document editor.
// Typing "* " at the start of a paragraph turns it into a bulleted list, and
// "1. " or "1) " into a numbered one. Ctrl+Z, or Backspace straight away, puts
// back what was typed.
//
// "- " is left alone on purpose: writers in many languages open dialogue with a
// dash, and every line of it would become a bullet.

document.addEventListener('DOMContentLoaded', function() {
  const editorElement = document.getElementById('editor');
  if (!editorElement) return;

  const MARKERS = [
    { pattern: /^\*[ \u00a0]$/, tag: 'ul' },
    { pattern: /^1[.)][ \u00a0]$/, tag: 'ol' }
  ];
  const LONGEST_MARKER = 3;
  const BLOCKS = 'p, div, li, h1, h2, h3, h4, h5, h6, blockquote, pre, td, th, dt, dd, figcaption, summary';
  const NOT_IN = 'li, blockquote, pre, table';

  // Firefox leaves an empty paragraph behind unless the whole element is
  // replaced; the others pull the next paragraph in if it is.
  const REPLACES_WHOLE_ELEMENT = /Firefox\//.test(navigator.userAgent);
  // ...and it adds its own <br> to an empty item, where the others need one.
  const EMPTY_ITEM = REPLACES_WHOLE_ELEMENT ? '' : '<br>';

  let newItem = null;      // The list item the last conversion made
  let justMade = false;    // Whether nothing has happened since that conversion
  let converting = false;  // Our own edits fire input events too

  const closest = function(node, selector) {
    const element = node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
    const match = element && element.closest(selector);
    return match && match !== editorElement && editorElement.contains(match) ? match : null;
  };

  const caret = function() {
    const selection = window.getSelection();
    if (!selection.rangeCount || !selection.isCollapsed) return null;
    return editorElement.contains(selection.anchorNode) ? selection.getRangeAt(0) : null;
  };

  // The paragraph the caret is in, if it's one that can become a list
  const paragraphAt = function(range) {
    const block = closest(range.startContainer, BLOCKS);
    if (!block || !block.matches('p, div')) return null;
    if (closest(block, NOT_IN) || block.querySelector(BLOCKS)) return null;
    return block;
  };

  const edit = function(changes) {
    converting = true;
    try {
      changes();
    } finally {
      converting = false;
    }
  };

  const convert = function(range, block, tag) {
    const rest = document.createRange();
    rest.setStart(range.startContainer, range.startOffset);
    rest.setEnd(block, block.childNodes.length);
    const contents = document.createElement('div');
    contents.appendChild(rest.cloneContents());
    const isEmpty = !contents.textContent && !contents.querySelector('img, iframe');

    // One insertHTML rather than MediumEditor's list command: that one moves the
    // list out of its paragraph behind the browser's back, and undoing it then
    // loses the paragraph's text.
    edit(function() {
      const selection = window.getSelection();
      if (REPLACES_WHOLE_ELEMENT) {
        const whole = document.createRange();
        whole.selectNode(block);
        selection.removeAllRanges();
        selection.addRange(whole);
      } else {
        selection.selectAllChildren(block);
      }
      document.execCommand('insertHTML', false, `<${tag}><li>${isEmpty ? EMPTY_ITEM : contents.innerHTML}</li></${tag}>`);

      newItem = selection.rangeCount ? closest(selection.anchorNode, 'li') : null;
      if (newItem) selection.collapse(newItem, 0);
    });
    justMade = !!newItem;
  };

  // Undoing a conversion leaves the whole paragraph selected, because that's what
  // convert() replaced, and the next key typed would wipe it out. Put the caret
  // back after the marker instead.
  const placeCaretAfterMarker = function() {
    const selection = window.getSelection();
    if (!selection.rangeCount || selection.isCollapsed) return;

    const range = selection.getRangeAt(0);
    const walker = document.createTreeWalker(range.commonAncestorContainer, NodeFilter.SHOW_TEXT);
    let text = range.startContainer;
    if (text.nodeType !== Node.TEXT_NODE) {
      while ((text = walker.nextNode()) && !range.intersectsNode(text)) { /* keep looking */ }
    }
    const block = text && editorElement.contains(text) && closest(text, BLOCKS);
    const marker = block && /^(\*|1[.)])[ \u00a0]/.exec(text.data);
    if (marker && range.toString() === block.textContent) selection.collapse(text, marker[0].length);
  };

  // Goes back to what was typed, before the new list. It can take a few undos:
  // anything typed in the list since is one, and Safari counts the list as two.
  const undoConversion = function(textToAdd) {
    const item = newItem;
    newItem = null;
    justMade = false;
    edit(function() {
      for (let i = 0; i < 4 && item.isConnected; i++) document.execCommand('undo');
      placeCaretAfterMarker();
      if (textToAdd && !item.isConnected) document.execCommand('insertText', false, textToAdd);
    });
  };

  editorElement.addEventListener('input', function(e) {
    if (converting) return;
    if (e.inputType === 'historyUndo') {
      if (justMade && newItem.isConnected) undoConversion();
      placeCaretAfterMarker();
    }
    justMade = false;
    if (e.isComposing || e.inputType !== 'insertText' || e.data !== ' ') return;

    const range = caret();
    if (!range) return;

    if (newItem && newItem.isConnected && newItem.contains(range.startContainer)) {
      const list = newItem.parentElement;
      if (list.matches('ul') && list.children.length === 1 && /^\*[ \u00a0]$/.test(newItem.textContent)) {
        // "* * *" is a scene break, not a bullet that starts with an asterisk
        undoConversion('* ');
        return;
      }
    }

    // Cheap check first: this runs on every space typed
    if (range.startContainer.nodeType !== Node.TEXT_NODE || range.startOffset > LONGEST_MARKER) return;
    const block = paragraphAt(range);
    if (!block) return;

    const typed = document.createRange();
    typed.setStart(block, 0);
    typed.setEnd(range.startContainer, range.startOffset);
    const marker = MARKERS.find(({ pattern }) => pattern.test(typed.toString()));
    if (!marker || typed.cloneContents().querySelector('br, img, iframe')) return;

    convert(range, block, marker.tag);
  });

  // Capturing, so this runs before MediumEditor's own Backspace handling
  editorElement.addEventListener('keydown', function(e) {
    if (e.key !== 'Backspace' || !justMade) return;

    const range = caret();
    if (!range || !newItem || !newItem.contains(range.startContainer)) return;
    e.preventDefault();
    e.stopPropagation();
    undoConversion();
  }, true);

  // Clicking or moving away means Backspace is no longer about the new list
  editorElement.addEventListener('mousedown', function() { justMade = false; });
  editorElement.addEventListener('keyup', function(e) {
    if (/^(Arrow|Home|End|Page)/.test(e.key)) justMade = false;
  });
});
