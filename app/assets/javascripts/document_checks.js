// Document checks for Wordsmith (document_wordsmith.js): things worth a second look
// across the whole document, such as words repeated close together.
//
// Everything here works on the plain text that DocumentFind.indexText builds, so it
// runs in the browser without sending the writing anywhere, and is tested under Node
// (test/javascript/document_checks_test.js). Each check returns groups of items for
// the panel to list, and for each item the { start, end } spans to highlight.
(function (root, factory) {
  var api = factory();
  if (typeof module === 'object' && module.exports) { module.exports = api; }
  if (root) { root.DocumentChecks = api; }
})(typeof window !== 'undefined' ? window : null, function () {
  'use strict';

  // Lookup tables keyed by words from the document are made with Object.create(null),
  // so a word such as "constructor" is never mistaken for something already in them.

  // ---------------------------------------------------------------------------
  // Words
  // ---------------------------------------------------------------------------

  var WORD = /[\p{L}\p{N}]+(?:'[\p{L}]+)*/gu;
  var SENTENCE_END = /[.!?…]/;
  var SKIPPED_BEFORE_WORD = /[\s"'“‘(\[*_-]/;

  // Every word in the text: { word (lowercase, without a possessive 's), start, end,
  // capital, opensSentence }. Expects text folded by DocumentFind (straight apostrophes).
  function tokenize(text) {
    var tokens = [];
    var match;
    WORD.lastIndex = 0;
    while ((match = WORD.exec(text))) {
      var raw = match[0];
      var word = raw.replace(/'s$/i, '');
      var first = raw.charAt(0);

      // Look back past quotes and spaces for what the word follows
      var i = match.index - 1;
      while (i >= 0 && text.charAt(i) !== '\n' && SKIPPED_BEFORE_WORD.test(text.charAt(i))) i--;
      var before = i < 0 ? '\n' : text.charAt(i);

      tokens.push({
        word: word.toLowerCase(),
        start: match.index,
        end: match.index + word.length,
        capital: first !== first.toLowerCase(),
        opensSentence: before === '\n' || SENTENCE_END.test(before) || before === ':'
      });
    }
    return tokens;
  }

  // Words that carry no meaning of their own and repeat in any writing.
  var STOP_WORDS = Object.create(null);
  ('a about above across after again against all almost along already also although always am among an and another any ' +
   'anyone anything are around as at away back be because been before behind being below beneath beside between beyond ' +
   'both but by came can cannot come could did do does doing done down during each either else enough even ever every ' +
   'everyone everything few for from further get gets getting go goes going gone got had has have having he her here hers ' +
   'herself him himself his how however i if in inside into is it its itself just know last least less let like made make ' +
   'many may maybe me might mine more most much must my myself near neither never no nobody none nor not nothing now of ' +
   'off often on once one only onto or other others our ours ourselves out outside over own perhaps quite rather really ' +
   'said same say says see seem seemed seems shall she should since so some someone something sometimes soon still such ' +
   'take than that the their theirs them themselves then there these they thing things this those though three through ' +
   'thus to too toward towards two under until up upon us very was way we well went were what whatever when where whether ' +
   'which while who whom whose why will with within without would yes yet you your yours yourself ' +
   'mr mrs ms dr st').split(' ').forEach(function (word) { STOP_WORDS[word] = true; });

  function isStopWord(word) {
    return word.length < 3 || STOP_WORDS[word] === true || word.indexOf("'") !== -1 || /^\d+$/.test(word);
  }

  // Past tenses and plurals that don't follow the rules, so "ran" counts with "run".
  var IRREGULAR = Object.create(null);
  ('ran:run ate:eat eaten:eat began:begin begun:begin bit:bite bitten:bite blew:blow blown:blow broke:break broken:break ' +
   'brought:bring built:build bought:buy caught:catch chose:choose chosen:choose crept:creep dealt:deal drew:draw ' +
   'drawn:draw drank:drink drunk:drink drove:drive driven:drive fell:fall fallen:fall felt:feel fought:fight found:find ' +
   'fled:flee flew:fly flown:fly forgot:forget forgotten:forget froze:freeze frozen:freeze gave:give given:give grew:grow ' +
   'grown:grow heard:hear held:hold hid:hide hidden:hide kept:keep knelt:kneel knew:know known:know laid:lay led:lead ' +
   'left:leave lost:lose meant:mean met:meet paid:pay rode:ride ridden:ride rang:ring rung:ring rose:rise risen:rise ' +
   'sang:sing sung:sing sank:sink sunk:sink sat:sit saw:see seen:see sent:send shook:shake shaken:shake shone:shine ' +
   'shot:shoot slept:sleep slid:slide sold:sell sought:seek spoke:speak spoken:speak spent:spend stood:stand stole:steal ' +
   'stolen:steal struck:strike stuck:stick sung:sing swam:swim swore:swear sworn:swear swung:swing taught:teach ' +
   'thought:think threw:throw thrown:throw told:tell took:take taken:take tore:tear torn:tear understood:understand ' +
   'woke:wake woken:wake wore:wear worn:wear wept:weep won:win wrote:write written:write ' +
   'children:child feet:foot teeth:tooth mice:mouse geese:goose men:man women:woman people:person lives:life ' +
   'knives:knife wives:wife wolves:wolf leaves:leaf selves:self shelves:shelf thieves:thief halves:half')
    .split(' ').forEach(function (pair) { var parts = pair.split(':'); IRREGULAR[parts[0]] = parts[1]; });

  var HAS_VOWEL = /[aeiouy]/;
  var DOUBLED_CONSONANT = /([b-df-hj-np-tv-z])\1$/;

  // What a word is counted under, so "glance", "glanced", "glances" and "glancing"
  // are one word. `known` says whether a spelling is a word in this document: there
  // is no dictionary here, so "hoping" goes with "hope" when the document uses
  // "hope", and "hopping" with "hop".
  function baseOf(word, known) {
    if (IRREGULAR[word]) return IRREGULAR[word];

    var pick = function (candidates, fallback) {
      for (var i = 0; i < candidates.length; i++) {
        if (candidates[i].length >= 3 && known(candidates[i])) return candidates[i];
      }
      return fallback;
    };
    var usable = function (stem) { return stem.length >= 3 && HAS_VOWEL.test(stem); };
    var stem;

    if (word.length > 4 && /ies$/.test(word)) return word.slice(0, -3) + 'y';
    if (/(ss|us|is|ous)$/.test(word)) return word;

    if (/(ches|shes|sses|xes|zes)$/.test(word)) return word.slice(0, -2);
    if (/s$/.test(word) && usable(word.slice(0, -1))) return word.slice(0, -1);

    if (/ied$/.test(word) && word.length > 4) return word.slice(0, -3) + 'y';

    var suffix = /ing$/.test(word) ? 3 : (/ed$/.test(word) ? 2 : 0);
    if (suffix) {
      stem = word.slice(0, -suffix);
      if (!usable(stem)) return word;
      if (DOUBLED_CONSONANT.test(stem) && !/(ll|ss|ff|zz)$/.test(stem)) return pick([stem.slice(0, -1), stem], stem.slice(0, -1));
      return pick([stem + 'e', stem], stem);
    }

    return word;
  }

  // Several lists of spans as one, in document order, without overlaps.
  function mergeSpans(lists) {
    var all = [].concat.apply([], lists).sort(function (a, b) { return a.start - b.start || b.end - a.end; });
    var merged = [];
    all.forEach(function (span) {
      if (!merged.length || span.start >= merged[merged.length - 1].end) merged.push(span);
    });
    return merged;
  }

  // ---------------------------------------------------------------------------
  // Repeated words
  // ---------------------------------------------------------------------------

  var ECHO_DISTANCE = 30;  // a word used again within this many words is "close together"
  var MAX_CLOSE = 40;
  var MAX_MOST_USED = 15;
  var MIN_MOST_USED = 3;

  // options.ignore: lowercase words to leave out (the names of the writer's pages).
  //
  // Returns { words, groups: [{ id, items: [{ key, word, count }] }], spans: { key: [{ start, end }] }, overview }
  // with a "close" group (words that come back within a few sentences, counting only
  // the uses that are close to another) and a "most" group (the words used most).
  function repeatedWords(text, options) {
    var ignore = (options && options.ignore) || Object.create(null);
    var tokens = tokenize(text);

    var vocabulary = Object.create(null);
    tokens.forEach(function (token) { vocabulary[token.word] = true; });
    var known = function (word) { return vocabulary[word] === true; };

    var bases = Object.create(null);
    var words = Object.create(null);
    var order = [];

    tokens.forEach(function (token, position) {
      if (isStopWord(token.word) || ignore[token.word]) return;

      var base = bases[token.word] || (bases[token.word] = baseOf(token.word, known));
      if (isStopWord(base) || ignore[base]) return;

      // A stem that isn't itself a word ("glanc") still has to meet the plain form
      var key = known(base) || !known(base + 'e') ? base : base + 'e';
      var entry = words[key];
      if (!entry) {
        entry = words[key] = { key: key, uses: [], forms: Object.create(null), lowercase: 0, midSentenceCapitals: 0, close: {} };
        order.push(entry);
      }

      var previous = entry.uses[entry.uses.length - 1];
      if (previous && position - previous.position <= ECHO_DISTANCE) {
        entry.close[entry.uses.length - 1] = true;
        entry.close[entry.uses.length] = true;
      }
      entry.uses.push({ start: token.start, end: token.end, position: position });
      entry.forms[token.word] = (entry.forms[token.word] || 0) + 1;
      if (!token.capital) entry.lowercase++;
      else if (!token.opensSentence) entry.midSentenceCapitals++;
    });

    // A word that's only ever capitalised, even mid-sentence, is a name: it's meant to repeat
    var candidates = order.filter(function (entry) {
      return !(entry.lowercase === 0 && entry.midSentenceCapitals > 0);
    });

    // Shown as the form the writer used most
    var display = function (entry) {
      return Object.keys(entry.forms).sort(function (a, b) {
        return entry.forms[b] - entry.forms[a] || a.length - b.length || (a < b ? -1 : 1);
      })[0];
    };
    var span = function (use) { return { start: use.start, end: use.end }; };
    var byCount = function (a, b) { return b.count - a.count || (a.word < b.word ? -1 : 1); };
    var spans = Object.create(null);

    var close = candidates.map(function (entry) {
      var uses = entry.uses.filter(function (use, i) { return entry.close[i]; });
      return { key: 'close:' + entry.key, word: display(entry), count: uses.length, uses: uses };
    }).filter(function (item) { return item.count > 0; }).sort(byCount).slice(0, MAX_CLOSE);

    var most = candidates.map(function (entry) {
      return { key: 'most:' + entry.key, word: display(entry), count: entry.uses.length, uses: entry.uses };
    }).filter(function (item) { return item.count >= MIN_MOST_USED; }).sort(byCount).slice(0, MAX_MOST_USED);

    close.concat(most).forEach(function (item) {
      spans[item.key] = item.uses.map(span);
      delete item.uses;
    });

    return {
      words: tokens.length,
      groups: [{ id: 'close', items: close }, { id: 'most', items: most }],
      spans: spans,
      // Lit before a word is picked: the close repeats, which is what a reader notices
      overview: mergeSpans(close.map(function (item) { return spans[item.key]; }))
    };
  }

  // ---------------------------------------------------------------------------
  // Words to watch
  // ---------------------------------------------------------------------------

  // The text matching lives in document_find_replace.js, which loads after this file
  // in the browser, so it's looked up when first needed.
  function finder() {
    return typeof DocumentFind !== 'undefined' ? DocumentFind : require('./document_find_replace.js');
  }

  // Words writers commonly cut in revision.
  var WATCH_LISTS = {
    fillers: ('very really just quite rather actually basically literally simply totally completely absolutely ' +
              'definitely suddenly somehow somewhat').split(' '),
    hedges: ['seem to', 'seems to', 'seemed to', 'begin to', 'begins to', 'began to', 'start to', 'starts to', 'started to',
             'tried to', 'managed to', 'appeared to', 'sort of', 'kind of', 'a bit', 'a little', 'almost', 'nearly',
             'slightly', 'perhaps', 'maybe', 'could see', 'could hear', 'could feel']
  };

  // options.mine: the writer's own words and phrases; options.hidden: { group id: true }
  // for the lists the writer has switched off.
  //
  // Returns the same shape as repeatedWords, with a group per list. The built-in lists
  // only include words the document uses; the writer's own list includes them all, so
  // each can be removed.
  function wordsToWatch(text, options) {
    options = options || {};
    var hidden = options.hidden || {};
    var lists = { fillers: WATCH_LISTS.fillers, hedges: WATCH_LISTS.hedges, mine: options.mine || [] };
    var claimed = Object.create(null);
    var spans = Object.create(null);

    var groups = ['mine', 'fillers', 'hedges'].map(function (id) {
      var items = [];
      lists[id].forEach(function (word) {
        // A word on the writer's own list isn't listed again under a built-in one
        if (claimed[word]) return;
        claimed[word] = true;

        var found = hidden[id] ? [] : finder().findInText(text, word, { wholeWord: true });
        if (!found.length && id !== 'mine') return;

        var key = id + ':' + word;
        spans[key] = found;
        items.push({ key: key, word: word, count: found.length });
      });
      items.sort(function (a, b) { return b.count - a.count || (a.word < b.word ? -1 : 1); });
      return { id: id, items: items, hidden: !!hidden[id] };
    });

    // Listed as fillers, hedges, then the writer's own
    groups.push(groups.shift());

    return {
      groups: groups,
      spans: spans,
      overview: mergeSpans(Object.keys(spans).map(function (key) { return spans[key]; }))
    };
  }

  // ---------------------------------------------------------------------------
  // Mentions
  // ---------------------------------------------------------------------------

  var MIN_NAME_LENGTH = 3;
  var WORD_CHARACTER = /[\p{L}\p{N}]/u;

  // Prepares the writer's pages ([{ id, name }]) for mentions(): their names by first
  // word, so a document is checked against thousands of pages in one pass over its words.
  function mentionIndex(pages) {
    var byFirstWord = Object.create(null);
    pages.forEach(function (page) {
      var name = finder().fold(page.name || '').replace(/\s+/g, ' ').trim();
      if (name.length < MIN_NAME_LENGTH) return;

      WORD.lastIndex = 0;
      var first = WORD.exec(name);
      if (!first) return;

      var word = first[0].replace(/'s$/i, '');
      (byFirstWord[word] = byFirstWord[word] || []).push({ id: page.id, name: name, offset: first.index });
    });

    // Longest first, so "Mara Voss" is found before "Mara"
    Object.keys(byFirstWord).forEach(function (word) {
      byFirstWord[word].sort(function (a, b) { return b.name.length - a.name.length; });
    });
    return byFirstWord;
  }

  // Where the writer's pages are named in the text. Names match as whole words with
  // their capitals ("Hope" the character, not "hope"), and a possessive still counts.
  // linked: { page id: true } for the pages already linked to the document.
  //
  // Returns the same shape as repeatedWords, with items { key, word, count } keyed by
  // page id, in an "unlinked" and a "linked" group.
  function mentions(text, index, linked) {
    linked = linked || {};
    var found = Object.create(null);
    var order = [];
    var match;
    var coveredUntil = 0;

    WORD.lastIndex = 0;
    while ((match = WORD.exec(text))) {
      if (match.index < coveredUntil) continue;

      var candidates = index[match[0].replace(/'s$/i, '')];
      if (!candidates) continue;

      for (var i = 0; i < candidates.length; i++) {
        var candidate = candidates[i];
        var start = match.index - candidate.offset;
        var end = start + candidate.name.length;
        if (start < 0 || text.substr(start, candidate.name.length) !== candidate.name) continue;
        if (WORD_CHARACTER.test(text.charAt(end)) || (start > 0 && WORD_CHARACTER.test(text.charAt(start - 1)))) continue;

        // Pages that share a name are all mentioned by it
        candidates.forEach(function (page) {
          if (page.name !== candidate.name) return;
          if (!found[page.id]) { found[page.id] = { key: page.id, word: page.name, spans: [] }; order.push(found[page.id]); }
          found[page.id].spans.push({ start: start, end: end });
        });
        coveredUntil = end;
        break;
      }
    }

    var spans = Object.create(null);
    var groups = { unlinked: [], linked: [] };
    order.forEach(function (item) {
      spans[item.key] = item.spans;
      groups[linked[item.key] ? 'linked' : 'unlinked'].push({ key: item.key, word: item.word, count: item.spans.length });
    });
    var byCount = function (a, b) { return b.count - a.count || (a.word < b.word ? -1 : 1); };
    groups.unlinked.sort(byCount);
    groups.linked.sort(byCount);

    return {
      groups: [{ id: 'unlinked', items: groups.unlinked }, { id: 'linked', items: groups.linked }],
      spans: spans,
      overview: mergeSpans((groups.unlinked.length ? groups.unlinked : groups.linked).map(function (item) { return spans[item.key]; }))
    };
  }

  // ---------------------------------------------------------------------------
  // Verse
  // ---------------------------------------------------------------------------

  var MAX_VERSE_LINES = 300;
  var TINTS = 6;

  // A rough syllable count for a word the pronouncing dictionary doesn't know, such as
  // an invented name: its groups of vowels, less a silent ending.
  function estimateSyllables(word) {
    var letters = word.toLowerCase().replace(/[^a-z]/g, '');
    if (letters.length <= 3) return 1;
    var groups = letters.replace(/(?:[^laeiouy]es|[^dt]ed|[^laeiouy]e)$/, '').replace(/^y/, '').match(/[aeiouy]{1,2}/g);
    return groups ? groups.length : 1;
  }

  // The lines of the text that have words in them, within options.from..options.to
  // (offsets in the text) when given: [{ start, end, tokens }], at most MAX_VERSE_LINES.
  function verseLines(text, options) {
    var from = options && options.from != null ? options.from : 0;
    var to = options && options.to != null ? options.to : text.length;
    var lines = [];
    var start = 0;

    while (start <= text.length && lines.length < MAX_VERSE_LINES) {
      var end = text.indexOf('\n', start);
      if (end === -1) end = text.length;

      if (end > from && start < to) {
        var tokens = tokenize(text.slice(start, end));
        if (tokens.length) {
          tokens.forEach(function (token) { token.start += start; token.end += start; });
          lines.push({ start: start, end: end, tokens: tokens });
        }
      }
      start = end + 1;
    }
    return lines;
  }

  // The words whose sounds verse() needs, to ask the server for.
  function verseWords(text, options) {
    var seen = Object.create(null);
    verseLines(text, options).forEach(function (line) {
      line.tokens.forEach(function (token) { seen[token.word] = true; });
    });
    return Object.keys(seen);
  }

  // Rhythm and rhyme, line by line. sounds: { word: { syllables, stress, rhyme, near } }
  // from the server (see Wordsmith::Lookup.sounds); a word that's missing gets an
  // estimated syllable count and no stress or rhyme.
  //
  // Returns { lines, spans, tints, truncated }:
  //   lines  [{ text, syllables, estimated, stress, letter, tint, near }], where stress
  //          has a string per word with a character per syllable ("1" stressed, "0"
  //          unstressed, "?" unknown), letter is the rhyme scheme letter, tint the
  //          colour (0..5) shared by the lines it rhymes with (null if none), and near
  //          says the rhyme is a near rhyme
  //   spans  the last word of each line, to step through and to tint
  //   tints  those spans grouped by tint
  function verse(text, sounds, options) {
    sounds = sounds || {};
    var all = verseLines(text, options);
    var letters = [];              // rhyme keys in order of appearance; a line's letter is its key's place
    var byRhyme = Object.create(null);
    var byNear = Object.create(null);
    var counts = [];

    var lines = all.map(function (line) {
      var syllables = 0;
      var estimated = false;
      var stress = line.tokens.map(function (token) {
        var sound = sounds[token.word];
        if (!sound) {
          var guess = estimateSyllables(token.word);
          syllables += guess;
          estimated = true;
          return new Array(guess + 1).join('?');
        }
        syllables += sound.syllables;
        // Little words ("the", "of") are said without stress in a line, whatever the dictionary's
        if (sound.syllables === 1) return STOP_WORDS[token.word] ? '0' : '1';
        return sound.stress.replace(/2/g, '1');
      });

      var last = line.tokens[line.tokens.length - 1];
      var sound = sounds[last.word];
      var rhyme = sound && sound.rhyme ? 'rhyme:' + sound.rhyme : 'word:' + last.word;
      var near = false;
      var letter = byRhyme[rhyme];

      if (letter === undefined && sound && sound.near && byNear[sound.near] !== undefined) {
        letter = byNear[sound.near];
        near = true;
      }
      if (letter === undefined) {
        letter = letters.length;
        letters.push(rhyme);
        counts.push(0);
      }
      byRhyme[rhyme] = letter;
      if (sound && sound.near && byNear[sound.near] === undefined) byNear[sound.near] = letter;
      counts[letter]++;

      return {
        text: text.slice(line.start, line.end).trim(),
        syllables: syllables,
        estimated: estimated,
        stress: stress,
        letterIndex: letter,
        near: near,
        span: { start: last.start, end: last.end }
      };
    });

    // Only endings that rhyme with another line get a colour
    var tintOf = [];
    var nextTint = 0;
    var tints = [];
    lines.forEach(function (line) {
      var index = line.letterIndex;
      if (counts[index] > 1 && tintOf[index] === undefined) tintOf[index] = nextTint++ % TINTS;
      line.letter = letterName(index);
      line.tint = tintOf[index] === undefined ? null : tintOf[index];
      if (line.tint !== null) (tints[line.tint] = tints[line.tint] || []).push(line.span);
      delete line.letterIndex;
    });
    for (var i = 0; i < TINTS; i++) tints[i] = tints[i] || [];

    return {
      lines: lines,
      spans: lines.map(function (line) { return line.span; }),
      tints: tints,
      truncated: all.length === MAX_VERSE_LINES
    };
  }

  // A, B ... Z, then AA, BB ...
  function letterName(index) {
    return new Array(Math.floor(index / 26) + 2).join(String.fromCharCode(65 + index % 26));
  }

  return {
    estimateSyllables: estimateSyllables,
    verseWords: verseWords,
    verse: verse,
    mentionIndex: mentionIndex,
    mentions: mentions,
    wordsToWatch: wordsToWatch,
    tokenize: tokenize,
    isStopWord: isStopWord,
    baseOf: baseOf,
    mergeSpans: mergeSpans,
    repeatedWords: repeatedWords
  };
});
