// Wordsmith: a word-choice reference panel for the document editor.
//
// While the panel is open, whatever the writer highlights in the editor is
// looked up against Notebook's own offline dictionary, thesaurus and rhyming
// data (see WordsmithController), and every place it appears in the document is
// highlighted, with Word/Google Docs style find and replace on top. With no word
// in the search box the panel is about the whole document instead: a short list of
// checks (see CHECKS below), each of which lights up its findings the way Find does.
// State lives in a shared Alpine store so the desktop and mobile copies of the
// panel always show the same thing. The text matching lives in
// document_find_replace.js and the checks' analysis in document_checks.js.

(function() {
  const MAX_SELECTION_LENGTH = 60;
  const MAX_SELECTION_WORDS = 4;
  const MAX_SPOKEN_LENGTH = 2000;
  const RELATED_PREVIEW_COUNT = 30;
  const COLLAPSED_SECTIONS_KEY = 'wordsmithCollapsedSections';
  const FIND_OPTIONS_KEY = 'wordsmithFindOptions';
  const WATCH_HIDDEN_KEY = 'wordsmithWatchHidden';
  const REMATCH_DELAY_MS = 200;
  const RECHECK_DELAY_MS = 500;
  const IS_MAC = /Mac|iPhone|iPad|iPod/.test(navigator.platform || navigator.userAgent);

  function normalize(text) {
    return (text || '')
      .replace(/[\u2018\u2019]/g, "'")
      .replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '')
      .replace(/\s+/g, ' ')
      .toLowerCase();
  }

  function readStoredJSON(key, fallback) {
    try {
      return Object.assign({}, fallback, JSON.parse(localStorage.getItem(key)));
    } catch (e) {
      return Object.assign({}, fallback);
    }
  }

  function writeStoredJSON(key, value) {
    try {
      localStorage.setItem(key, JSON.stringify(value));
    } catch (e) {}
  }

  function editorElement() {
    return document.getElementById('editor');
  }

  // The text highlighted in the editor, or '' if nothing there is highlighted.
  function editorSelectionText() {
    const editor = editorElement();
    const selection = window.getSelection();
    if (!editor || !selection || selection.isCollapsed || !selection.rangeCount) return '';
    if (!editor.contains(selection.anchorNode)) return '';

    return selection.toString().trim();
  }

  // The visible copy of a panel control (the panel is rendered twice: desktop and mobile).
  function visibleElement(selector) {
    return Array.from(document.querySelectorAll(selector)).find(el => el.offsetParent !== null);
  }

  function focusVisible(selector, { select = false } = {}) {
    // Wait for x-show to reveal the panel (or the replace row) before focusing it
    requestAnimationFrame(() => {
      const el = visibleElement(selector);
      if (!el) return;
      el.focus({ preventScroll: true });
      if (select && el.select) el.select();
    });
  }

  // Find state that can't live in the Alpine store: Ranges and DOM nodes break when
  // Alpine wraps them in reactive proxies.
  const findState = {
    found: null,        // DocumentFind.find() result: { index, matches }, matches holding StaticRanges
    marker: null,       // collapsed live Range at the current match, so edits elsewhere don't lose our place
    caret: null,        // collapsed live Range where the writer last was, so "next" starts from there
    scope: null,        // live Range the Verse check is limited to, or null for the whole document
    lastCheckMs: 0,     // how long the document checks last took to run
    undoSnapshot: null, // editor HTML from before the last Replace all
    applyingEdit: false // true while we tell the editor about our own edit
  };

  // A collapsed live Range at the start of a range (live or static).
  function startOf(range) {
    const point = document.createRange();
    point.setStart(range.startContainer, range.startOffset);
    return point;
  }

  // Where a point is relative to a collapsed Range: -1 before, 0 at, 1 after. A point
  // in a node that's left the document (matches go stale until the next rematch) is
  // treated as after, so it's never picked.
  function comparePoint(position, node, offset) {
    try {
      return position.comparePoint(node, offset);
    } catch (e) {
      return 1;
    }
  }

  // Index of the first match at or after a position (a collapsed Range), or -1.
  function matchIndexFrom(position) {
    const matches = findState.found ? findState.found.matches : [];
    for (let i = 0; i < matches.length; i++) {
      const start = matches[i].range;
      if (comparePoint(position, start.startContainer, start.startOffset) >= 0) return i;
    }
    return -1;
  }

  // Index of the match a position falls in, or -1.
  function matchIndexAt(position) {
    const matches = findState.found ? findState.found.matches : [];
    return matches.findIndex(({ range }) =>
      comparePoint(position, range.startContainer, range.startOffset) <= 0 &&
      comparePoint(position, range.endContainer, range.endOffset) > 0);
  }

  // Tell MediumEditor the document changed, so autosave, the word count and the TK
  // markers all pick it up, without treating our own change as the writer typing.
  function notifyEditorChanged() {
    const editor = editorElement();
    if (!window.editor || !editor) return;
    findState.applyingEdit = true;
    try {
      window.editor.trigger('editableInput', {}, editor);
    } finally {
      findState.applyingEdit = false;
    }
  }

  function plural(count, one, many) {
    return count === 1 ? '1 ' + one : count.toLocaleString() + ' ' + many;
  }

  // The words in the names of the writer's pages, which the checks leave alone: a
  // character's name is supposed to repeat.
  let pageNameWords = null;
  function namesOfPages() {
    if (!pageNameWords) {
      pageNameWords = Object.create(null);
      (window.notebookLinkables || []).forEach(page => {
        DocumentChecks.tokenize(DocumentFind.fold(page.name || '')).forEach(token => { pageNameWords[token.word] = true; });
      });
    }
    return pageNameWords;
  }

  // The writer's pages, as the editor already loads them for linking: { id: "Character-12",
  // name, type, icon, textColor, url }. The document being edited isn't one of them.
  let pages = null;
  let pagesIndex = null;
  function notebookPages() {
    if (!pages) {
      const root = document.querySelector('[data-document-id]');
      const self = root ? 'Document-' + root.dataset.documentId : null;
      pages = (window.notebookLinkables || [])
        .map(page => ({ id: page.raw_value, name: (page.name || '').trim(), type: page.type, icon: page.icon, textColor: page.textColor, url: page.url }))
        .filter(page => page.name && page.id !== self);
    }
    return pages;
  }

  function pageById(id) {
    return notebookPages().find(page => page.id === id);
  }

  // Which pages are linked to this document, read off the Linked pages panel: { id: true }
  function linkedPageIds() {
    const linked = {};
    document.querySelectorAll('.linked-entity[data-entity-type][data-linked-entity-id]').forEach(card => {
      linked[card.dataset.entityType + '-' + card.dataset.linkedEntityId] = true;
    });
    return linked;
  }

  // The document checks, in the order the panel lists them. Each one's run(index)
  // takes DocumentFind.indexText's result and returns:
  //   groups    [{ id, items: [{ key, word, count }] }] to list, titled by `groups` here
  //   spans     { item key: [{ start, end }] } to highlight when an item is picked
  //   overview  [{ start, end }] to highlight before one is
  // and summary(result) is its one line on the panel's home view.
  const CHECKS = {
    repeats: {
      title: 'Repeated words',
      icon: 'repeat',
      groups: {
        close: { title: 'Close together', hint: 'Used again within a few sentences.', empty: 'No words repeated close together.' },
        most:  { title: 'Most used', hint: 'Not counting everyday words and names.', empty: 'Nothing stands out yet.' }
      },
      run(index) {
        return DocumentChecks.repeatedWords(index.text, { ignore: namesOfPages() });
      },
      summary(result) {
        const close = result.groups[0].items.length;
        return close ? plural(close, 'word', 'words') + ' repeated close together' : 'No words repeated close together';
      }
    },

    watch: {
      title: 'Words to watch',
      icon: 'visibility',
      canDelete: true,
      groups: {
        fillers: { title: 'Fillers', hint: 'Words that often add nothing.', empty: 'None in this document.', toggle: true },
        hedges:  { title: 'Hedges', hint: 'Phrases that soften what happens.', empty: 'None in this document.', toggle: true },
        mine:    { title: 'Your own', hint: 'Saved to your account.', empty: 'Add words you tend to overuse.', toggle: true, editable: true }
      },
      run(index, store) {
        return DocumentChecks.wordsToWatch(index.text, { mine: store.watchWords, hidden: store.watchHidden });
      },
      summary(result) {
        const count = result.overview.length;
        return count ? plural(count, 'word', 'words') + ' you might cut' : 'Nothing to cut';
      }
    },

    mentions: {
      title: 'Mentions',
      icon: 'alternate_email',
      groups: {
        unlinked: { title: 'Not linked yet', hint: 'Your pages named in this document.', empty: 'Every page named here is linked.', linkable: true },
        linked:   { title: 'Linked', hint: 'Named here and linked to this document.', empty: 'None of the linked pages are named yet.' }
      },
      run(index, store) {
        if (!pagesIndex) pagesIndex = DocumentChecks.mentionIndex(notebookPages());
        store.linkedPages = linkedPageIds();

        const result = DocumentChecks.mentions(index.text, pagesIndex, store.linkedPages);
        result.groups.forEach(group => {
          group.items = group.items.map(item => Object.assign(item, { page: pageById(item.key) }));
        });
        return result;
      },
      summary(result) {
        const unlinked = result.groups[0].items.length;
        const linked = result.groups[1].items.length;
        if (unlinked) return plural(unlinked, 'page', 'pages') + ' named but not linked';
        return linked ? plural(linked, 'linked page', 'linked pages') + ' named' : 'None of your pages are named';
      }
    },

    verse: {
      title: 'Verse',
      icon: 'music_note',
      summaryText: 'Syllables, stress and rhyme, line by line',
      groups: {},
      run(index, store) {
        let scope = null;
        if (findState.scope) {
          const from = DocumentFind.offsetAt(index, findState.scope.startContainer, findState.scope.startOffset);
          const to = DocumentFind.offsetAt(index, findState.scope.endContainer, findState.scope.endOffset);
          if (to > from) scope = { from: from, to: to };
        }

        store.loadSounds(DocumentChecks.verseWords(index.text, scope));

        const result = DocumentChecks.verse(index.text, verseSounds, scope);
        store.verseLines = result.lines.map(line => ({
          text: line.text,
          letter: line.letter + (line.near ? '\u2032' : ''),
          tint: line.tint,
          syllables: (line.estimated ? '~' : '') + line.syllables,
          // A big dot for a stressed syllable, a small one for an unstressed one
          rhythm: line.stress.map(word => word.replace(/1/g, '\u25CF').replace(/0/g, '\u00B7')).join(' ')
        }));
        store.verseTruncated = result.truncated;

        return { groups: [], spans: {}, overview: result.spans, tints: result.tints };
      }
    }
  };

  // How words sound, as the server has told us so far: { word: { syllables, stress,
  // rhyme, near } }, or null for a word the pronouncing dictionary doesn't know.
  const verseSounds = Object.create(null);

  function fetchSounds(words) {
    const token = document.querySelector('meta[name="csrf-token"]');
    return fetch('/wordsmith/sounds', {
      method: 'POST',
      headers: { 'Accept': 'application/json', 'Content-Type': 'application/json', 'X-CSRF-Token': token ? token.content : '' },
      credentials: 'same-origin',
      body: JSON.stringify({ words: words })
    }).then(response => {
      if (!response.ok) throw new Error('Wordsmith sounds failed: HTTP ' + response.status);
      return response.json();
    });
  }

  // The writer's own words to watch come with the page, on the panel itself.
  function storedWatchWords() {
    const panel = document.querySelector('.js-wordsmith-panel[data-watch-words]');
    try {
      return panel ? JSON.parse(panel.dataset.watchWords) : [];
    } catch (e) {
      return [];
    }
  }

  function sendWatchWord(method, word) {
    const token = document.querySelector('meta[name="csrf-token"]');
    return fetch('/wordsmith/watch_words', {
      method: method,
      headers: { 'Accept': 'application/json', 'Content-Type': 'application/json', 'X-CSRF-Token': token ? token.content : '' },
      credentials: 'same-origin',
      body: JSON.stringify({ word: word })
    }).then(response => response.json().then(data => {
      if (!response.ok) throw new Error(data.error || 'Could not save that word.');
      return data.words;
    }));
  }

  document.addEventListener('alpine:init', function() {
    const findOptions = readStoredJSON(FIND_OPTIONS_KEY, { matchCase: false, wholeWord: true, otherForms: false });

    Alpine.store('wordsmith', {
      active: false,
      status: 'idle', // idle, loading, found, not_found, unavailable, error
      query: '',
      input: '',
      result: null,
      history: [],
      showAllRelated: false,
      collapsed: readStoredJSON(COLLAPSED_SECTIONS_KEY, {}),
      cache: {},
      requestId: 0,
      lastSelection: '',
      selectionAtTabPress: '',

      // Find and replace
      findTerm: '',
      matchCase: findOptions.matchCase,
      wholeWord: findOptions.wholeWord,
      otherForms: findOptions.otherForms, // also find "runs", "running" and "ran" for "run"
      formsFound: 0,     // how many different forms the matches are, while otherForms is on
      matchCount: 0,
      current: -1,       // index of the current match, or -1 before the writer steps through them
      currentSnippet: null,
      replaceOpen: false,
      replacement: '',
      replacedCount: 0,  // matches the last Replace all changed, while it can still be undone
      replacedDeleted: false,
      searchInputTimer: null,

      // Document checks
      check: null,       // id of the open check (a key of CHECKS), or null
      checkItem: null,   // key of the item picked in it, or null while its overview is lit
      checkGroups: [],   // what the open check found: [{ id, title, hint, empty, items }]
      checkSummaries: {},

      // Verse
      verseLines: [],        // [{ text, letter, tint, syllables, rhythm }]
      verseScoped: false,    // only the lines that were selected when the check was opened
      verseTruncated: false,
      verseLoading: false,
      verseUnavailable: false,

      // Hear it
      canSpeak: typeof window.speechSynthesis !== 'undefined' && typeof window.SpeechSynthesisUtterance === 'function',
      speaking: false,
      selectedText: '',  // what's highlighted in the editor right now

      // The writer's Notebook pages
      linkedPages: {},   // { "Character-12": true } for the pages linked to this document
      linkingPages: {},  // the same, for links being made right now

      // Words to watch
      watchWords: storedWatchWords(), // the writer's own list
      watchHidden: readStoredJSON(WATCH_HIDDEN_KEY, {}),
      watchInput: '',
      watchError: '',

      // What the panel is showing: one word, one document check, or the list of checks.
      get view() {
        if (this.findTerm || this.status !== 'idle') return 'word';
        return this.check ? 'check' : 'home';
      },

      setActive(active) {
        this.active = active;
        if (active) {
          this.linkedPages = linkedPageIds();
          this.lastSelection = '';
          // Tapping the tab on a touch screen can clear the highlight before the panel
          // opens, so fall back to what was highlighted when the tab was pressed.
          this.lookupSelection(editorSelectionText() || this.selectionAtTabPress);
          this.refreshMatches();
        } else {
          DocumentFind.clearHighlights();
        }
        this.selectionAtTabPress = '';
      },

      // Look up the editor's current selection, if it's short enough to be a word or phrase.
      lookupSelection(text = editorSelectionText()) {
        // selectionchange also fires when clicking a word in the panel moves focus out of
        // the editor, with the old highlight still in place. Only a new highlight counts,
        // or it would yank the panel straight back to the word that's highlighted.
        if (text === this.lastSelection) return;
        this.lastSelection = text;

        if (!text || text.length > MAX_SELECTION_LENGTH || text.split(/\s+/).length > MAX_SELECTION_WORDS) return;

        this.lookup(text, { fromSelection: true });
      },

      lookup(text, options = {}) {
        if (text) this.setFindTerm(text, { fromSelection: options.fromSelection });

        const word = normalize(text);
        if (!word || (word === this.query && this.status !== 'error')) return;

        if (this.query && this.status === 'found' && !options.fromHistory) {
          this.history.push(this.query);
          if (this.history.length > 25) this.history.shift();
        }

        this.query = word;
        this.input = DocumentFind.cleanTerm(text);
        this.showAllRelated = false;

        // The name of one of the writer's pages gets names that sound like it, even
        // when it's also an ordinary word
        const isPageName = notebookPages().some(page => page.name.toLowerCase() === word);
        const cacheKey = word + (isPageName ? ' (name)' : '');

        if (this.cache[cacheKey]) {
          this.show(this.cache[cacheKey]);
          return;
        }

        this.status = 'loading';
        const requestId = ++this.requestId;

        fetch('/wordsmith/lookup?q=' + encodeURIComponent(word) + (isPageName ? '&names=1' : ''), {
          headers: { 'Accept': 'application/json' },
          credentials: 'same-origin'
        })
          .then(response => {
            if (!response.ok) throw new Error('Wordsmith lookup failed: HTTP ' + response.status);
            return response.json();
          })
          .then(data => {
            if (data.available) this.cache[cacheKey] = data;
            if (requestId === this.requestId) this.show(data);
          })
          .catch(error => {
            console.error(error);
            if (requestId === this.requestId) this.status = 'error';
          });
      },

      retry() {
        const word = this.query;
        this.query = '';
        this.lookup(word, { fromHistory: true });
      },

      show(data) {
        this.result = data;
        this.status = !data.available ? 'unavailable' : (data.found ? 'found' : 'not_found');
        // The entry says which other forms the word has; find those too if that's switched on
        if (this.includingForms) this.refreshMatches();
      },

      // Back to the word before this one, or out of the word view when there wasn't one.
      back() {
        const previous = this.history.pop();
        if (previous) {
          this.lookup(previous, { fromHistory: true });
        } else {
          this.closeWord();
        }
      },

      get backLabel() {
        const previous = this.history[this.history.length - 1];
        if (previous) return 'Back to \u201C' + previous + '\u201D';
        return 'Back to ' + (this.check ? CHECKS[this.check].title : 'this document');
      },

      // Leave the word view for the document: the open check, or the list of them.
      closeWord() {
        clearTimeout(this.searchInputTimer);
        this.requestId++;
        this.status = 'idle';
        this.query = '';
        this.input = '';
        this.result = null;
        this.history = [];
        this.findTerm = '';
        this.replaceOpen = false;
        findState.marker = null;
        this.refreshMatches();
      },

      // A word in the results was clicked: with Replace open it becomes the
      // replacement; otherwise it's looked up next.
      pick(word) {
        if (this.replaceOpen) {
          this.replacement = word;
          focusVisible('.js-wordsmith-replace');
        } else {
          this.lookup(word);
        }
      },

      isCollapsed(section) {
        return !!this.collapsed[section];
      },

      toggleSection(section) {
        this.collapsed[section] = !this.collapsed[section];
        writeStoredJSON(COLLAPSED_SECTIONS_KEY, this.collapsed);
      },

      // ---------------------------------------------------------------------
      // Find and replace
      // ---------------------------------------------------------------------

      setFindTerm(text, { fromSelection = false } = {}) {
        const term = DocumentFind.cleanTerm(text);
        if (term === this.findTerm && !fromSelection) return;

        this.findTerm = term;
        findState.marker = null;
        this.refreshMatches();

        // Looked up from a highlight: that occurrence is the current match
        if (fromSelection && findState.found) {
          const selection = window.getSelection();
          if (selection.rangeCount && editorElement().contains(selection.anchorNode)) {
            const index = matchIndexAt(startOf(selection.getRangeAt(0)));
            if (index !== -1) this.goTo(index, { scroll: false });
          }
        }
      },

      // Typing in the search box finds as you type; the dictionary waits for Enter.
      onSearchInput() {
        clearTimeout(this.searchInputTimer);
        this.searchInputTimer = setTimeout(() => {
          if (this.input.trim() === '') {
            this.closeWord();
          } else {
            this.setFindTerm(this.input);
          }
        }, 150);
      },

      // Enter in the search box looks the word up and moves to the next match;
      // Shift+Enter moves to the previous one.
      onSearchEnter(backwards) {
        clearTimeout(this.searchInputTimer);
        if (!this.input.trim()) return;

        if (normalize(this.input) !== this.query || this.status === 'error') this.lookup(this.input);
        this.setFindTerm(this.input);
        backwards ? this.previous() : this.next();
      },

      // Find every match again (of the word, or of the open check), keeping the current
      // match if it's still there (or moving on to the next one if it was edited away).
      refreshMatches() {
        const editor = editorElement();
        const view = this.view;
        findState.found = null;

        if (editor && typeof DocumentFind !== 'undefined') {
          if (view === 'word') {
            if (this.findTerm) findState.found = DocumentFind.find(editor, this.includingForms ? this.formsToFind : this.findTerm, { matchCase: this.matchCase, wholeWord: this.wholeWord });
          } else if (this.active) {
            const started = performance.now();
            const index = DocumentFind.indexText(editor);
            if (view === 'check') {
              findState.found = this.runCheck(index);
            } else {
              this.summarizeChecks(index);
            }
            findState.lastCheckMs = performance.now() - started;
          }
        }

        this.matchCount = findState.found ? findState.found.matches.length : 0;
        this.formsFound = this.includingForms && findState.found
          ? new Set(findState.found.matches.map(m => findState.found.index.text.slice(m.start, m.end).toLowerCase())).size
          : 0;

        let current = -1;
        if (findState.marker && this.matchCount) {
          current = matchIndexFrom(findState.marker);
          if (current === -1) current = 0; // the last match went away: wrap around
        }
        this.setCurrent(current);
      },

      setCurrent(index) {
        this.current = index;
        const match = index >= 0 && findState.found ? findState.found.matches[index] : null;
        findState.marker = match ? startOf(match.range) : null;
        this.currentSnippet = match ? DocumentFind.snippet(findState.found.index.text, match.start, match.end) : null;
        this.renderHighlights();
      },

      renderHighlights() {
        if (!this.active || !findState.found) {
          DocumentFind.clearHighlights();
          return;
        }
        const matches = findState.found.matches;
        const current = this.current >= 0 ? matches[this.current].range : null;
        if (findState.found.tints) {
          DocumentFind.highlight([], current);
          DocumentFind.highlightTints(findState.found.tints);
        } else {
          DocumentFind.highlight(matches.map(m => m.range), current);
          DocumentFind.highlightTints(null);
        }
      },

      goTo(index, { scroll = true } = {}) {
        if (!this.matchCount) return;
        this.setCurrent(((index % this.matchCount) + this.matchCount) % this.matchCount);
        if (scroll) DocumentFind.scrollIntoView(findState.found.matches[this.current].range);
      },

      // The first press starts from wherever the writer was in the document.
      next() {
        if (!this.matchCount) return;
        if (this.current >= 0) return this.goTo(this.current + 1);

        const fromCaret = findState.caret ? matchIndexFrom(findState.caret) : -1;
        this.goTo(fromCaret === -1 ? 0 : fromCaret);
      },

      previous() {
        if (!this.matchCount) return;
        if (this.current >= 0) return this.goTo(this.current - 1);

        const fromCaret = findState.caret ? matchIndexFrom(findState.caret) : -1;
        this.goTo(fromCaret === -1 ? this.matchCount - 1 : fromCaret - 1);
      },

      toggleMatchCase() {
        this.matchCase = !this.matchCase;
        this.saveFindOptions();
      },

      toggleWholeWord() {
        this.wholeWord = !this.wholeWord;
        this.saveFindOptions();
      },

      toggleOtherForms() {
        this.otherForms = !this.otherForms;
        this.saveFindOptions();
      },

      saveFindOptions() {
        writeStoredJSON(FIND_OPTIONS_KEY, { matchCase: this.matchCase, wholeWord: this.wholeWord, otherForms: this.otherForms });
        findState.marker = null;
        this.refreshMatches();
      },

      // The forms of the word in the search box, when the dictionary entry showing is
      // for that word: ["run", "ran", "runs", "running"]. Null when there's only one.
      get formsToFind() {
        const forms = this.status === 'found' && this.result && this.result.forms;
        if (!forms || forms.length < 2 || !forms.includes(normalize(this.findTerm))) return null;
        return forms;
      },

      get includingForms() {
        return this.otherForms && !!this.formsToFind;
      },

      get otherFormsLabel() {
        const forms = this.formsToFind;
        const other = forms && forms.filter(form => form !== normalize(this.findTerm))[0];
        // Kept short: the tooltip opens leftwards and the panel is narrow.
        return other ? 'Also find \u201c' + other + '\u201d\u2026' : 'Include other forms';
      },

      toggleReplace(open = !this.replaceOpen) {
        this.replaceOpen = open;
        if (open) focusVisible('.js-wordsmith-replace', { select: true });
      },

      // Esc in the replace box: hide it and go back to the search box.
      closeReplace() {
        this.replaceOpen = false;
        focusVisible('.js-wordsmith-search');
      },

      // Opens the panel on the highlighted word (Ctrl/Cmd+F, or Ctrl+H / Cmd+Shift+H for replace).
      openFind({ replace = false } = {}) {
        const text = editorSelectionText();
        window.dispatchEvent(new CustomEvent('wordsmith-open', { detail: { text: text } }));
        if (replace) this.replaceOpen = true;

        Alpine.nextTick(() => {
          const replaceReady = replace && this.findTerm;
          focusVisible(replaceReady ? '.js-wordsmith-replace' : '.js-wordsmith-search', { select: true });
        });
      },

      // Esc in the find bar: back to the editor with the current match highlighted.
      returnToEditor() {
        const editor = editorElement();
        if (!editor) return;
        const match = this.current >= 0 && findState.found ? findState.found.matches[this.current] : null;

        editor.focus({ preventScroll: true });
        if (match) {
          // Selecting the match mustn't look it up again (it's already showing)
          this.lastSelection = DocumentFind.toLiveRange(match.range).toString().trim();
          const selection = window.getSelection();
          selection.removeAllRanges();
          selection.addRange(DocumentFind.toLiveRange(match.range));
        }
      },

      get matchLabel() {
        const total = this.matchCount.toLocaleString();
        if (this.view === 'check' && this.check === 'verse') {
          return this.current >= 0 ? 'Line ' + (this.current + 1).toLocaleString() + ' of ' + total : plural(this.matchCount, 'line', 'lines');
        }
        if (this.current >= 0) return (this.current + 1).toLocaleString() + ' of ' + total;
        if (this.view === 'check') return this.matchCount ? total + ' highlighted' : 'Nothing to highlight';
        if (!this.matchCount) return 'Not in this document';
        if (this.formsFound > 1) return plural(this.matchCount, 'use', 'uses') + ', ' + plural(this.formsFound, 'form', 'forms');
        return this.matchCount === 1 ? 'Used once' : 'Used ' + total + ' times';
      },

      // ---------------------------------------------------------------------
      // Document checks
      // ---------------------------------------------------------------------

      // The checks for the home view: [{ id, title, icon, summary }]
      get checkList() {
        return Object.keys(CHECKS).map(id => ({
          id: id,
          title: CHECKS[id].title,
          icon: CHECKS[id].icon,
          summary: this.checkSummaries[id] || ''
        }));
      },

      get checkInfo() {
        return this.check ? CHECKS[this.check] : { title: '', icon: '' };
      },

      summarizeChecks(index) {
        const summaries = {};
        Object.keys(CHECKS).forEach(id => {
          summaries[id] = CHECKS[id].summaryText || CHECKS[id].summary(CHECKS[id].run(index, this));
        });
        this.checkSummaries = summaries;
      },

      // Runs the open check and returns what to highlight, in the shape find() does.
      runCheck(index) {
        const check = CHECKS[this.check];
        const result = check.run(index, this);

        this.checkGroups = result.groups.map(group => Object.assign({}, group, check.groups[group.id]));
        if (this.checkItem && !result.spans[this.checkItem]) this.checkItem = null;

        const spans = this.checkItem ? result.spans[this.checkItem] : result.overview;
        return {
          index: index,
          matches: DocumentFind.matchesAt(index, spans),
          // Groups of ranges to colour instead of the usual highlight (rhymes)
          tints: result.tints ? result.tints.map(group => DocumentFind.matchesAt(index, group).map(m => m.range)) : null
        };
      },

      openCheck(id) {
        // Verse opened with several lines selected checks just those lines
        if (id === 'verse') {
          const selection = window.getSelection();
          const range = selection.rangeCount && editorElement().contains(selection.anchorNode) ? selection.getRangeAt(0) : null;
          findState.scope = range && !range.collapsed && /\n/.test(selection.toString().trim()) ? range.cloneRange() : null;
          this.verseScoped = !!findState.scope;
          // Drop the selection itself, which would cover the rhyme colours
          if (findState.scope) {
            this.lastSelection = '';
            selection.collapseToStart();
          }
        }

        this.check = id;
        this.checkItem = null;
        findState.marker = null;
        this.refreshMatches();
      },

      closeCheck() {
        this.check = null;
        this.checkItem = null;
        this.checkGroups = [];
        findState.marker = null;
        this.refreshMatches();
      },

      // Picking an item lights only its uses and goes to the nearest one; picking it
      // again goes back to the check's overview.
      pickCheckItem(key) {
        this.checkItem = this.checkItem === key ? null : key;
        findState.marker = null;
        this.refreshMatches();
        if (this.checkItem) this.next();
      },

      // What the speaker button would read: a passage highlighted in the editor (to hear
      // how a line sounds), or else the word being looked at.
      get textToSpeak() {
        const selected = this.selectedText;
        if (selected && normalize(selected) !== this.query) return selected.slice(0, MAX_SPOKEN_LENGTH);
        return this.input || (this.result && this.result.word) || '';
      },

      get speakLabel() {
        if (this.speaking) return 'Stop';
        return this.selectedText && normalize(this.selectedText) !== this.query ? 'Hear the selected text' : 'Hear it';
      },

      // Read it aloud with the device's own voice; pressing again stops.
      speak() {
        if (!this.canSpeak) return;

        window.speechSynthesis.cancel();
        if (this.speaking) {
          this.speaking = false;
          return;
        }

        const utterance = new SpeechSynthesisUtterance(this.textToSpeak);
        utterance.lang = document.documentElement.lang || 'en';
        utterance.rate = 0.9;
        utterance.onend = utterance.onerror = () => { this.speaking = false; };
        this.speaking = true;
        window.speechSynthesis.speak(utterance);
      },

      // The writer's pages called what's in the search box, for the card above the
      // dictionary entry. Names match whatever their capitals: this is a lookup.
      get pagesForWord() {
        const term = this.findTerm.toLowerCase();
        if (!term) return [];
        return notebookPages().filter(page => page.name.toLowerCase() === term).slice(0, 3);
      },

      isPageLinked(id) {
        return !!this.linkedPages[id];
      },

      // Link pages to this document, the way picking them in the Linked pages panel does.
      linkPages(list) {
        list.filter(page => page && !this.linkedPages[page.id] && !this.linkingPages[page.id]).forEach(page => {
          const separator = page.id.indexOf('-');
          this.linkingPages[page.id] = true;

          Promise.resolve(window.autoLinkEntityToDocument({ type: page.id.slice(0, separator), id: page.id.slice(separator + 1), name: page.name }))
            .then(() => {
              delete this.linkingPages[page.id];
              this.linkedPages = linkedPageIds();
              if (this.active && this.view !== 'word') this.refreshMatches();
            });
        });
      },

      linkAllMentions() {
        const group = this.checkGroups.find(g => g.linkable);
        if (group) this.linkPages(group.items.map(item => item.page));
      },

      // Verse: check the whole document after all.
      clearVerseScope() {
        findState.scope = null;
        this.verseScoped = false;
        findState.marker = null;
        this.refreshMatches();
      },

      // Ask the server how any words we haven't heard yet sound, then check again.
      loadSounds(words) {
        const unknown = words.filter(word => !(word in verseSounds));
        if (!unknown.length || this.verseLoading) return;

        this.verseLoading = true;
        fetchSounds(unknown.slice(0, 1500))
          .then(data => {
            this.verseUnavailable = !data.available;
            unknown.slice(0, 1500).forEach(word => { verseSounds[word] = data.sounds[word] || null; });
          })
          .catch(error => {
            console.error(error);
            this.verseUnavailable = true;
            unknown.forEach(word => { verseSounds[word] = null; });
          })
          .then(() => {
            this.verseLoading = false;
            if (this.active && this.view === 'check' && this.check === 'verse') this.refreshMatches();
          });
      },

      // Delete the current match of a check that allows it, and go to the next.
      deleteCurrent() {
        this.replaceCurrentWith('');
      },

      // Switch one of the Words to watch lists off or on.
      toggleWatchList(id) {
        this.watchHidden[id] = !this.watchHidden[id];
        writeStoredJSON(WATCH_HIDDEN_KEY, this.watchHidden);
        this.checkItem = null;
        findState.marker = null;
        this.refreshMatches();
      },

      // Add what's in the box to the writer's own list. It shows at once; the account
      // is updated behind it, and the word comes back out if that fails.
      addWatchWord() {
        const word = DocumentFind.cleanTerm(this.watchInput).toLowerCase();
        if (!word) return;

        this.watchInput = '';
        this.watchError = '';
        if (this.watchWords.includes(word)) return;

        this.setWatchWords(this.watchWords.concat(word));
        sendWatchWord('POST', word)
          .then(words => this.setWatchWords(words))
          .catch(error => {
            this.setWatchWords(this.watchWords.filter(w => w !== word));
            this.watchError = error.message;
          });
      },

      removeWatchWord(word) {
        this.watchError = '';
        this.setWatchWords(this.watchWords.filter(w => w !== word));
        sendWatchWord('DELETE', word)
          .then(words => this.setWatchWords(words))
          .catch(error => {
            this.setWatchWords(this.watchWords.concat(word));
            this.watchError = error.message;
          });
      },

      setWatchWords(words) {
        this.watchWords = words;
        if (this.active) this.refreshMatches();
      },

      // Whether results can be swapped straight into the document: the word is in it.
      get canSwap() {
        return this.matchCount > 0;
      },

      // Whether the word's entry offers anything to swap in: the hint about swapping
      // only makes sense above a list of words.
      get hasWordsToSwap() {
        const result = this.result || {};
        const names = this.soundsLike;
        return (result.senses || []).some(sense => sense.synonyms.length + sense.similar.length + sense.antonyms.length > 0) ||
          this.relatedWords.length > 0 || (result.rhymes || []).length > 0 || (result.near_rhymes || []).length > 0 ||
          names.ends.length + names.starts.length > 0;
      },

      get isDeleting() {
        return this.replacement === '';
      },

      get findShortcut() {
        return IS_MAC ? '\u2318F' : 'Ctrl+F';
      },

      get replaceShortcut() {
        // Cmd+H hides the browser on a Mac, so Mac uses Cmd+Shift+H, as Google Docs does
        return IS_MAC ? '\u21E7\u2318H' : 'Ctrl+H';
      },

      // Replace the current match and move on to the next. With no current match yet,
      // the first press just moves to one, as in Word and Google Docs.
      replaceCurrent() {
        this.replaceCurrentWith(this.replacement);
      },

      // A word in the results was sent straight into the sentence: it takes the place
      // of the current match, without going through the Replace box.
      swap(word) {
        this.replaceCurrentWith(word);
      },

      replaceCurrentWith(replacement) {
        this.refreshMatches();
        if (this.current < 0) return this.next();

        const editor = editorElement();
        const found = findState.found;
        const match = found.matches[this.current];
        const deleting = replacement === '';
        const span = deleting ? DocumentFind.deletionSpan(found.index.text, match.start, match.end) : match;
        const range = DocumentFind.rangeFor(found.index, span.start, span.end);
        const returnFocus = document.activeElement;

        // execCommand puts the change on the browser's own undo stack, so Ctrl+Z undoes it
        editor.focus({ preventScroll: true });
        const selection = window.getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
        this.lastSelection = '';
        if (deleting) {
          document.execCommand('delete');
        } else {
          document.execCommand('insertText', false, DocumentFind.matchCapitals(found.index.text, match.start, match.end, replacement));
        }

        // Carry on from just after the replacement
        findState.marker = selection.rangeCount ? startOf(selection.getRangeAt(0)) : null;
        this.refreshMatches();
        if (this.current >= 0) DocumentFind.scrollIntoView(findState.found.matches[this.current].range);

        // Back to where the writer was in the panel, once Alpine has caught up. If that
        // button has gone (the last match was just swapped), focus stays in the writing.
        if (returnFocus && returnFocus !== editor && !editor.contains(returnFocus)) {
          Alpine.nextTick(() => { if (returnFocus.offsetParent !== null) returnFocus.focus({ preventScroll: true }); });
        }
      },

      // "ran" and "running" can't all become the same word, so Replace all is for one form
      get canReplaceAll() {
        return this.matchCount > 0 && !this.includingForms;
      },

      replaceAll() {
        this.refreshMatches();
        if (!this.canReplaceAll) return;

        const editor = editorElement();
        findState.undoSnapshot = editor.innerHTML;
        const count = DocumentFind.replaceAll(editor, this.findTerm, { matchCase: this.matchCase, wholeWord: this.wholeWord }, this.replacement);
        notifyEditorChanged();

        this.replacedCount = count;
        this.replacedDeleted = this.isDeleting;
        findState.marker = null;
        this.refreshMatches();

        // The buttons are disabled now there's nothing left to replace, which would drop
        // focus to the page; keep it in the panel so the keyboard still works there.
        Alpine.nextTick(() => {
          const focused = document.activeElement;
          if (!focused || focused === document.body || focused.disabled) focusVisible('.js-wordsmith-replace');
        });
      },

      get replacedMessage() {
        const matches = this.replacedCount === 1 ? '1 match' : this.replacedCount.toLocaleString() + ' matches';
        return (this.replacedDeleted ? 'Deleted ' : 'Replaced ') + matches;
      },

      get canUndoReplaceAll() {
        return this.replacedCount > 0;
      },

      undoReplaceAll() {
        const editor = editorElement();
        if (!editor || findState.undoSnapshot === null) return;

        editor.innerHTML = findState.undoSnapshot;
        this.forgetReplaceAll();
        notifyEditorChanged();
        this.refreshMatches();
      },

      forgetReplaceAll() {
        findState.undoSnapshot = null;
        this.replacedCount = 0;
      },

      // Senses grouped by part of speech, keeping the server's order.
      get meaningGroups() {
        const groups = [];
        ((this.result && this.result.senses) || []).forEach(sense => {
          const last = groups[groups.length - 1];
          if (last && last.pos === sense.pos) {
            last.senses.push(sense);
          } else {
            groups.push({ pos: sense.pos, senses: [sense] });
          }
        });
        return groups;
      },

      // Names that sound like the word, when it's a name: { ends: [...], starts: [...] }
      get soundsLike() {
        const names = (this.status === 'found' || this.status === 'not_found') && this.result && this.result.names;
        return names || { ends: [], starts: [] };
      },

      get relatedWords() {
        const words = (this.result && this.result.related) || [];
        return this.showAllRelated ? words : words.slice(0, RELATED_PREVIEW_COUNT);
      },

      get hiddenRelatedCount() {
        const words = (this.result && this.result.related) || [];
        return this.showAllRelated ? 0 : Math.max(words.length - RELATED_PREVIEW_COUNT, 0);
      }
    });
  });

  // While the panel is closed, a new highlight pulls the Wordsmith tab out and back
  // to point the writer at it. Shares lastSelection with lookupSelection, so closing
  // the panel over a word it just looked up doesn't set the tab off.
  function nudgeTab(store) {
    const text = editorSelectionText();
    if (text === store.lastSelection) return;
    store.lastSelection = text;
    if (!text) return;

    document.querySelectorAll('.js-sidebar-toggle-tab[data-panel="wordsmith"]').forEach(tab => {
      tab.classList.remove('wordsmith-tab-nudge');
      void tab.offsetWidth; // restart the animation if it's already playing
      tab.classList.add('wordsmith-tab-nudge');
      tab.addEventListener('animationend', () => tab.classList.remove('wordsmith-tab-nudge'), { once: true });
    });
  }

  // Remember what was highlighted when the Wordsmith tab is pressed (see setActive). Pressing
  // comes before a tap clears the highlight, so this catches it even when the click can't.
  document.addEventListener('pointerdown', function(event) {
    if (!window.Alpine || !event.target.closest('.js-sidebar-toggle-tab[data-panel="wordsmith"]')) return;

    Alpine.store('wordsmith').selectionAtTabPress = editorSelectionText();
  }, true);

  // Follow the writer's highlighting while the panel is open, or nudge its tab while it's
  // closed. Also remember where they are, so stepping through matches starts there.
  let selectionTimer = null;
  document.addEventListener('selectionchange', function() {
    const editor = editorElement();
    if (!window.Alpine || !editor) return;

    const store = Alpine.store('wordsmith');
    if (!store) return;

    const selection = window.getSelection();
    if (selection.rangeCount && editor.contains(selection.anchorNode)) {
      findState.caret = startOf(selection.getRangeAt(0));
    }
    if (store.active) store.selectedText = editorSelectionText();

    clearTimeout(selectionTimer);
    selectionTimer = setTimeout(() => store.active ? store.lookupSelection() : nudgeTab(store), 300);
  });

  // Keyboard shortcuts:
  //   Ctrl/Cmd+F           find (pressed again in the search box, the browser's own find)
  //   Ctrl+H, Cmd+Shift+H  find and replace
  //   Ctrl/Cmd+Z           right after Replace all, undoes it (unless in a text field elsewhere);
  //                        on a button in the panel, undoes the last change to the writing
  // Find and replace only take over the browser's shortcuts in the editor and the panel.
  document.addEventListener('keydown', function(event) {
    const editor = editorElement();
    if (!window.Alpine || !editor || event.altKey || !(IS_MAC ? event.metaKey : event.ctrlKey)) return;

    const store = Alpine.store('wordsmith');
    if (!store) return;

    const key = event.key.toLowerCase();
    const focused = document.activeElement || document.body;
    const inEditor = editor.contains(focused);
    const inPanel = !!focused.closest('.js-wordsmith-panel');
    const inOtherTextField = !inEditor && !inPanel && (focused.matches('input, textarea, select') || focused.isContentEditable);

    if (key === 'z' && !event.shiftKey && store.canUndoReplaceAll && !inOtherTextField) {
      event.preventDefault();
      store.undoReplaceAll();
      return;
    }

    if (!inEditor && !inPanel) return;

    // Undo and redo pressed on a button in the panel (after Replace or Swap, say) are
    // meant for the writing. The panel's own text boxes keep their own undo.
    if (key === 'z' && inPanel && !focused.matches('input, textarea')) {
      event.preventDefault();
      editor.focus({ preventScroll: true });
      document.execCommand(event.shiftKey ? 'redo' : 'undo');
      // Undo leaves what it put back highlighted; that isn't the writer picking a word
      store.lastSelection = editorSelectionText();
      focused.focus({ preventScroll: true });
      return;
    }

    if (key === 'f' && !event.shiftKey) {
      if (focused.matches('.js-wordsmith-search')) return;
      event.preventDefault();
      store.openFind();
    } else if (key === 'h' && (event.shiftKey || !IS_MAC)) {
      event.preventDefault();
      store.openFind({ replace: true });
    }
  }, true);

  document.addEventListener('DOMContentLoaded', function() {
    if (!editorElement() || !window.editor) return;

    // Keep the matches up to date as the writer edits. Any edit of theirs also ends
    // the chance to undo the last Replace all, since the snapshot would wipe it out.
    let rematchTimer = null;
    window.editor.subscribe('editableInput', function() {
      if (!window.Alpine) return;
      const store = Alpine.store('wordsmith');
      if (!store) return;

      if (!findState.applyingEdit && store.canUndoReplaceAll) store.forgetReplaceAll();

      if (!store.active) return;
      clearTimeout(rematchTimer);
      // The checks read the whole document, so on a very long one they wait for a
      // longer pause in the typing: several times what the last run took.
      const delay = store.view === 'word' ? REMATCH_DELAY_MS : Math.max(RECHECK_DELAY_MS, findState.lastCheckMs * 6);
      rematchTimer = setTimeout(() => store.refreshMatches(), delay);
    });
  });

  // Fired by the toolbar button and openFind; documentEditController opens the panel on the same event.
  window.addEventListener('wordsmith-open', function(event) {
    if (!window.Alpine) return;
    const text = event.detail && event.detail.text;
    if (text) Alpine.store('wordsmith').lookup(text, { fromSelection: true });
  });

  // Hammer button for the Medium Editor toolbar. Built lazily because
  // MediumEditor is loaded after this file.
  window.createWordsmithToolbarButton = function() {
    const icon = '<i class="material-icons text-lg">hardware</i>';
    const WordsmithButton = MediumEditor.extensions.button.extend({
      name: 'wordsmith',
      action: 'wordsmith',
      aria: 'Look up in Wordsmith',
      contentDefault: icon,
      contentFA: icon,

      handleClick: function(event) {
        event.preventDefault();
        event.stopPropagation();

        const text = window.getSelection().toString();
        window.dispatchEvent(new CustomEvent('wordsmith-open', { detail: { text: text } }));
      }
    });

    return new WordsmithButton();
  };
})();
