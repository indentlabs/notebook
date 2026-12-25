// Find and replace for the document editor, used by Wordsmith (document_wordsmith.js).
//
// The text helpers at the top work on plain strings and are tested under Node
// (test/javascript/document_find_replace_test.js). The DOM helpers below them turn
// those string matches into Ranges over the editor's text nodes, highlight them
// with the CSS Custom Highlight API (so the document's HTML is never touched just
// to show a match), and edit the text nodes in place for Replace all.
//
// Usage: DocumentFind.find(editorElement, 'John', { matchCase: false, wholeWord: true })
(function (root, factory) {
  var api = factory();
  if (typeof module === 'object' && module.exports) { module.exports = api; }
  if (root) { root.DocumentFind = api; }
})(typeof window !== 'undefined' ? window : null, function () {
  'use strict';

  var MAX_TERM_LENGTH = 100;
  var WORD_CHAR = '[\\p{L}\\p{N}\\p{M}]';
  var IS_WORD_CHAR = new RegExp('^' + WORD_CHAR + '$', 'u');
  var STARTS_WITH_WORD_CHAR = /^[\p{L}\p{N}]/u;
  var ENDS_WITH_WORD_CHAR = /[\p{L}\p{N}]$/u;

  // ---------------------------------------------------------------------------
  // Text helpers
  // ---------------------------------------------------------------------------

  // Curly apostrophes become straight ones and every kind of space but "\n" (which
  // stands for a paragraph break here) becomes a plain space, one character for one,
  // so offsets in the folded text are offsets in the original. Searching for "don't"
  // then finds "don’t", and "two words" finds them with a non-breaking space between.
  function fold(text) {
    return (text || '').replace(/[\u2018\u2019\u02BC]/g, "'").replace(/[^\S\n]/g, ' ');
  }

  // Sentence punctuation and quotes that a highlight often catches by accident
  var EDGE_PUNCTUATION = /^[\s.,;:!?"'()\[\]{}\u201C\u201D\u2026\u2013\u2014-]+|[\s.,;:!?"'()\[\]{}\u201C\u201D\u2026\u2013\u2014-]+$/g;

  // What to search for, from a highlight or the search box: trimmed, spaces
  // collapsed, and with sentence punctuation dropped from either end ("John,"
  // finds "John"), unless the term is nothing but punctuation.
  function cleanTerm(text) {
    var term = fold(text).replace(/\s+/g, ' ').trim().slice(0, MAX_TERM_LENGTH);
    return term.replace(EDGE_PUNCTUATION, '') || term;
  }

  function escapeRegExp(text) {
    return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }

  // A regex for the term. With wholeWord, a term that ends with a letter can't run
  // into other letters, but a possessive 's may follow it ("John" finds "John's" but
  // not "Johnson"). An apostrophe inside a word counts as part of it, so "don"
  // doesn't find "don't". The start of the word is checked in findInText, since a
  // regex lookbehind would break the editor in Safari before 16.4.
  function buildPattern(term, options) {
    options = options || {};
    var source = escapeRegExp(fold(term)).replace(/ +/g, ' +');

    if (options.wholeWord) {
      if (ENDS_WITH_WORD_CHAR.test(term)) {
        source += '(?!' + WORD_CHAR + "|'(?![sS](?!" + WORD_CHAR + '))' + WORD_CHAR + ')';
      }
    }

    return new RegExp(source, options.matchCase ? 'gu' : 'giu');
  }

  // Whether the text just before an offset is part of a word: a letter, or an
  // apostrophe after one ("clock" in "o'clock").
  function continuesWord(text, offset) {
    var before = text.charAt(offset - 1);
    if (IS_WORD_CHAR.test(before)) return true;
    return before === "'" && IS_WORD_CHAR.test(text.charAt(offset - 2));
  }

  // Every match of the term in the text, as { start, end } offsets.
  function findInText(text, term, options) {
    var matches = [];
    term = cleanTerm(term);
    if (!term || !text) return matches;

    var pattern = buildPattern(term, options);
    var checkStart = options && options.wholeWord && STARTS_WITH_WORD_CHAR.test(term);
    var folded = fold(text);
    var match;
    while ((match = pattern.exec(folded))) {
      if (match[0].length === 0) { pattern.lastIndex++; continue; }
      if (checkStart && continuesWord(folded, match.index)) { pattern.lastIndex = match.index + 1; continue; }
      matches.push({ start: match.index, end: match.index + match[0].length });
    }
    return matches;
  }

  // Every match of any of several terms (the forms of a word, say), in document
  // order. Where two overlap, the one that starts first wins, then the longer.
  function findAnyInText(text, terms, options) {
    var all = [];
    terms.forEach(function (term) { all = all.concat(findInText(text, term, options)); });
    all.sort(function (a, b) { return a.start - b.start || b.end - a.end; });

    var matches = [];
    all.forEach(function (match) {
      if (!matches.length || match.start >= matches[matches.length - 1].end) matches.push(match);
    });
    return matches;
  }

  var CLOSING_PUNCTUATION = /[.,;:!?)\]}"'”’…—-]/;
  var OPENING_PUNCTUATION = /[(\[{"'“‘]/;

  // Deleting a word shouldn't leave two spaces, or a space before a comma, behind.
  // Widens [start, end) to take one neighbouring space with it where that's needed.
  function deletionSpan(text, start, end) {
    var before = start > 0 ? text[start - 1] : '';
    var after = end < text.length ? text[end] : '';
    var isSpace = function (c) { return c !== '' && c !== '\n' && /\s/.test(c); };

    if (isSpace(before) && (after === '' || after === '\n' || isSpace(after) || CLOSING_PUNCTUATION.test(after))) {
      return { start: start - 1, end: end };
    }
    if (isSpace(after) && (before === '' || before === '\n' || OPENING_PUNCTUATION.test(before))) {
      return { start: start, end: end + 1 };
    }
    return { start: start, end: end };
  }

  // The spans to change for each match, last first. Deletions are widened by
  // deletionSpan, then trimmed so no two spans overlap ("John John" deleted whole
  // would otherwise claim the space between them twice).
  function editSpans(text, matches, replacement) {
    var spans = matches.map(function (m) {
      return replacement === '' ? deletionSpan(text, m.start, m.end) : { start: m.start, end: m.end };
    });
    for (var i = 1; i < spans.length; i++) {
      if (spans[i].start >= spans[i - 1].end) continue;
      // The space before this match went with the previous one: take the one after instead
      spans[i].start = spans[i - 1].end;
      if (replacement === '' && spans[i].end === matches[i].end && text[spans[i].end] === ' ') spans[i].end++;
    }
    return spans.filter(function (s) { return s.end > s.start; }).reverse();
  }

  var LOWERCASE_LETTER = /\p{Ll}/u;
  var UPPERCASE_LETTER = /\p{Lu}/u;
  var SENTENCE_END = /(^|[.!?\u2026:]\s+|\n)$/;
  var OPENING_QUOTES = /["'\u201C\u2018(\[]+$/;

  // A replacement typed in lowercase takes the capitals of the text it replaces, so
  // swapping "walked" for "strode" also turns "Walked" at the start of a sentence into
  // "Strode" and a shouted "WALKED" into "STRODE". A capital in the middle of a sentence
  // is a name ("John" replaced with "the captain" stays lowercase), and a replacement
  // typed with capitals of its own is used exactly as typed.
  function matchCapitals(text, start, end, replacement) {
    if (!replacement || UPPERCASE_LETTER.test(replacement) || !LOWERCASE_LETTER.test(replacement)) return replacement;

    var original = text.slice(start, end);
    if (!UPPERCASE_LETTER.test(original)) return replacement;

    if (!LOWERCASE_LETTER.test(original)) {
      // All capitals: only copy them when the rest of the line is in capitals too,
      // which tells shouting and headings from an acronym in an ordinary sentence
      var lineStart = text.lastIndexOf('\n', start - 1) + 1;
      var lineEnd = text.indexOf('\n', end);
      var rest = text.slice(lineStart, start) + text.slice(end, lineEnd === -1 ? text.length : lineEnd);
      if (!LOWERCASE_LETTER.test(rest)) return replacement.toUpperCase();
    }

    if (!UPPERCASE_LETTER.test(original.charAt(0))) return replacement;

    var before = text.slice(Math.max(0, start - 12), start);
    var unquoted = before.replace(OPENING_QUOTES, '');
    if (unquoted.length < before.length || SENTENCE_END.test(unquoted)) {
      return replacement.charAt(0).toUpperCase() + replacement.slice(1);
    }
    return replacement;
  }

  // The text around a match, for showing it out of context: { before, match, after }.
  function snippet(text, start, end, radius) {
    radius = radius || 40;
    var lineStart = text.lastIndexOf('\n', start - 1) + 1;
    var lineEnd = text.indexOf('\n', end);
    if (lineEnd === -1) lineEnd = text.length;

    var from = Math.max(lineStart, start - radius);
    var to = Math.min(lineEnd, end + radius);
    // Don't cut a word in half at either end
    if (from > lineStart) { var space = text.indexOf(' ', from); if (space !== -1 && space < start) from = space + 1; }
    if (to < lineEnd) { var lastSpace = text.lastIndexOf(' ', to); if (lastSpace > end) to = lastSpace; }

    return {
      before: (from > lineStart ? '…' : '') + text.slice(from, start).replace(/^ +/, ''),
      match: text.slice(start, end),
      after: text.slice(end, to).replace(/ +$/, '') + (to < lineEnd ? '…' : '')
    };
  }

  // ---------------------------------------------------------------------------
  // DOM helpers
  // ---------------------------------------------------------------------------

  var BLOCK_TAGS = {};
  ('ADDRESS ARTICLE ASIDE BLOCKQUOTE DD DIV DL DT FIGCAPTION FIGURE FOOTER H1 H2 H3 H4 H5 H6 HEADER HR ' +
   'LI OL P PRE SECTION TABLE TBODY TD TH THEAD TR UL').split(' ').forEach(function (name) { BLOCK_TAGS[name] = true; });
  var SKIPPED_TAGS = { SCRIPT: true, STYLE: true, TEMPLATE: true };

  // The editor's text as one folded string, with "\n" between blocks and at line
  // breaks so nothing matches across paragraphs, plus where each text node starts in
  // it. A plain recursive walk: a TreeWalker with a filter was ten times slower on a
  // novel-length document.
  function indexText(root) {
    var nodes = [];
    var pieces = [];
    var length = 0;
    var endsWithBreak = true;
    var lastBlock = null;

    function add(piece) {
      pieces.push(piece);
      length += piece.length;
      endsWithBreak = piece.charAt(piece.length - 1) === '\n';
    }

    function walk(parent, block) {
      for (var child = parent.firstChild; child; child = child.nextSibling) {
        if (child.nodeType === 3) {
          if (block !== lastBlock && !endsWithBreak) add('\n');
          lastBlock = block;
          nodes.push({ node: child, start: length });
          add(fold(child.nodeValue).replace(/\n/g, ' '));
        } else if (child.nodeType === 1) {
          var name = child.nodeName;
          if (name === 'BR') { add('\n'); continue; }
          if (SKIPPED_TAGS[name] || child.getAttribute('contenteditable') === 'false') continue;
          walk(child, BLOCK_TAGS[name] ? child : block);
        }
      }
    }

    walk(root, root);
    return { root: root, text: pieces.join(''), nodes: nodes };
  }

  // Which text node (by its place in index.nodes) an offset falls in. An end offset
  // that falls between two nodes belongs to the earlier one, a start offset to the later one.
  function nodeIndexAt(index, offset, isEnd) {
    var nodes = index.nodes;
    var low = 0;
    var high = nodes.length - 1;
    while (low < high) {
      var mid = (low + high + 1) >> 1;
      if (nodes[mid].start < offset || (!isEnd && nodes[mid].start === offset)) low = mid; else high = mid - 1;
    }
    return low;
  }

  function locate(index, offset, isEnd) {
    var entry = index.nodes[nodeIndexAt(index, offset, isEnd)];
    return { node: entry.node, offset: Math.min(offset - entry.start, entry.node.nodeValue.length) };
  }

  // Where a point in the editor (a node and an offset in it, as Ranges have) falls in
  // the indexed text.
  function offsetAt(index, node, offset) {
    var nodes = index.nodes;
    if (!nodes.length) return 0;

    var point = index.root.ownerDocument.createRange();
    point.setStart(node, offset);

    // The last text node that starts at or before the point
    var low = 0;
    var high = nodes.length - 1;
    if (point.comparePoint(nodes[0].node, 0) > 0) return 0;
    while (low < high) {
      var mid = (low + high + 1) >> 1;
      if (point.comparePoint(nodes[mid].node, 0) <= 0) low = mid; else high = mid - 1;
    }

    var entry = nodes[low];
    var length = entry.node.nodeValue.length;
    return entry.start + (node === entry.node ? Math.min(offset, length) : length);
  }

  // A live Range over [start, end) of the indexed text, for selecting or editing it.
  function rangeFor(index, start, end) {
    var range = index.root.ownerDocument.createRange();
    var from = locate(index, start, false);
    var to = locate(index, end, true);
    range.setStart(from.node, from.offset);
    range.setEnd(to.node, to.offset);
    return range;
  }

  // The same as a StaticRange, which the browser doesn't have to keep up to date as the
  // document changes. With thousands of matches, live Ranges made every keystroke and
  // edit slow, and Replace all take seconds.
  function staticRangeFor(index, start, end) {
    if (typeof StaticRange !== 'function') return rangeFor(index, start, end);
    var from = locate(index, start, false);
    var to = locate(index, end, true);
    return new StaticRange({ startContainer: from.node, startOffset: from.offset, endContainer: to.node, endOffset: to.offset });
  }

  // A live Range from a StaticRange (or a copy of a live one).
  function toLiveRange(range) {
    var live = range.startContainer.ownerDocument.createRange();
    live.setStart(range.startContainer, range.startOffset);
    live.setEnd(range.endContainer, range.endOffset);
    return live;
  }

  // Every match in the editor: { index, matches: [{ start, end, range }] }, where each
  // range is a StaticRange that's only good until the editor next changes. The term
  // can be a list of terms, to find any of them.
  function find(root, term, options) {
    var index = indexText(root);
    var found = Array.isArray(term) ? findAnyInText(index.text, term, options) : findInText(index.text, term, options);
    var matches = found.map(function (m) {
      m.range = staticRangeFor(index, m.start, m.end);
      return m;
    });
    return { index: index, matches: matches };
  }

  // The same shape as find()'s matches for spans worked out some other way (the
  // document checks): [{ start, end, range }].
  function matchesAt(index, spans) {
    return spans.map(function (span) {
      return { start: span.start, end: span.end, range: staticRangeFor(index, span.start, span.end) };
    });
  }

  // Removes an emptied text node, and any inline element it leaves empty (a <b> that
  // only held the deleted word, say), so no empty formatting is left in the document.
  function removeIfEmpty(node, root) {
    while (node && node !== root && node.parentNode) {
      var empty = node.nodeType === 3 ? node.nodeValue === '' : (node.childNodes.length === 0 && !BLOCK_TAGS[node.nodeName] && !/^(IMG|BR|HR|IFRAME|VIDEO|AUDIO|INPUT)$/.test(node.nodeName));
      if (!empty) return;
      var parent = node.parentNode;
      parent.removeChild(node);
      node = parent;
    }
  }

  // Replaces every match of the term in the editor and returns how many it replaced.
  // A replacement takes the formatting of the first letter it replaces, and its
  // capitals too (see matchCapitals).
  //
  // The edits are made on a copy of the editor's contents, which then replaces them
  // in one go, so the editor changes once rather than once per match.
  function replaceAll(root, term, options, replacement) {
    var copy = root.cloneNode(true);
    var index = indexText(copy);
    var matches = findInText(index.text, term, options);
    if (!matches.length) return 0;

    // Last first, so earlier offsets stay put
    var spans = editSpans(index.text, matches, replacement);

    spans.forEach(function (span) {
      var pieces = [];
      for (var i = nodeIndexAt(index, span.start); i < index.nodes.length && index.nodes[i].start < span.end; i++) {
        var entry = index.nodes[i];
        var from = Math.max(span.start, entry.start);
        var to = Math.min(span.end, entry.start + entry.node.nodeValue.length);
        if (to > from) pieces.push({ node: entry.node, from: from - entry.start, to: to - entry.start });
      }
      if (!pieces.length) return;

      pieces.forEach(function (piece, i) {
        if (i === 0) {
          piece.node.replaceData(piece.from, piece.to - piece.from, matchCapitals(index.text, span.start, span.end, replacement));
        } else {
          piece.node.deleteData(piece.from, piece.to - piece.from);
        }
      });
      pieces.forEach(function (piece) { removeIfEmpty(piece.node, index.root); });
    });

    var contents = root.ownerDocument.createDocumentFragment();
    while (copy.firstChild) contents.appendChild(copy.firstChild);
    root.replaceChildren(contents);

    return matches.length;
  }

  // Highlights: every match in one colour, the current one in another. Without the
  // Highlight API (older browsers), matches simply aren't highlighted; the current
  // one is still scrolled to and named in the panel.
  var supportsHighlights = typeof CSS !== 'undefined' && CSS.highlights && typeof Highlight === 'function';

  function highlight(ranges, currentRange) {
    if (!supportsHighlights) return;
    var all = new Highlight();
    ranges.forEach(function (range) { if (range !== currentRange) all.add(range); });
    var current = new Highlight();
    if (currentRange) current.add(currentRange);
    current.priority = 1;
    CSS.highlights.set('wordsmith-match', all);
    CSS.highlights.set('wordsmith-current', current);
  }

  // Groups of ranges, each group in its own colour (line endings that rhyme, say):
  // the first group as wordsmith-tint-0, and so on up to wordsmith-tint-5. Any tint
  // not given is cleared.
  var TINTS = 6;

  function highlightTints(groups) {
    if (!supportsHighlights) return;
    for (var i = 0; i < TINTS; i++) {
      var ranges = groups && groups[i];
      if (ranges && ranges.length) {
        var tint = new Highlight();
        ranges.forEach(function (range) { tint.add(range); });
        CSS.highlights.set('wordsmith-tint-' + i, tint);
      } else {
        CSS.highlights.delete('wordsmith-tint-' + i);
      }
    }
  }

  function clearHighlights() {
    if (!supportsHighlights) return;
    CSS.highlights.delete('wordsmith-match');
    CSS.highlights.delete('wordsmith-current');
    highlightTints(null);
  }

  // Scrolls the window just enough to show the range clear of the fixed nav bar
  // and the save indicator, putting it a third of the way down the screen.
  function scrollIntoView(range) {
    range = toLiveRange(range);
    var rect = range.getBoundingClientRect();
    if (!rect.width && !rect.height) {
      var el = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
      if (el) el.scrollIntoView({ block: 'center' });
      return;
    }
    var top = 80;
    var bottom = window.innerHeight - 80;
    if (rect.top < top || rect.bottom > bottom) {
      window.scrollBy({ top: rect.top - window.innerHeight / 3 });
    }
  }

  return {
    fold: fold,
    cleanTerm: cleanTerm,
    buildPattern: buildPattern,
    findInText: findInText,
    findAnyInText: findAnyInText,
    deletionSpan: deletionSpan,
    editSpans: editSpans,
    matchCapitals: matchCapitals,
    snippet: snippet,
    indexText: indexText,
    rangeFor: rangeFor,
    offsetAt: offsetAt,
    toLiveRange: toLiveRange,
    find: find,
    matchesAt: matchesAt,
    replaceAll: replaceAll,
    highlight: highlight,
    highlightTints: highlightTints,
    clearHighlights: clearHighlights,
    scrollIntoView: scrollIntoView,
    supportsHighlights: supportsHighlights
  };
});
