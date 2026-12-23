// Run with: node --test test/javascript/document_find_replace_test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');

const DocumentFind = require(path.join(__dirname, '../../app/assets/javascripts/document_find_replace.js'));

const found = (text, term, options = {}) =>
  DocumentFind.findInText(text, term, options).map(m => text.slice(m.start, m.end));

test('finds every match, ignoring case by default', () => {
  assert.deepEqual(found('John met john and JOHN.', 'John'), ['John', 'john', 'JOHN']);
  assert.deepEqual(found('John met john and JOHN.', 'John', { matchCase: true }), ['John']);
});

test('whole word skips matches inside other words', () => {
  const text = 'John Johnson and St.John met johnny.';
  assert.deepEqual(found(text, 'John', { wholeWord: true }), ['John', 'John']);
  assert.deepEqual(found(text, 'John'), ['John', 'John', 'John', 'john']);
});

test('whole word keeps possessives but not contractions', () => {
  assert.deepEqual(found("John's hat and John’s coat", 'John', { wholeWord: true }), ['John', 'John']);
  assert.deepEqual(found("Don't go, don", 'don', { wholeWord: true }), ['don']);
  assert.deepEqual(found("It's five o'clock, not a clock", 'clock', { wholeWord: true }), ['clock']);
  assert.deepEqual(found("Johnsville and John'sville", 'John', { wholeWord: true }), []);
});

test('whole word allows quotes and dashes around a word', () => {
  assert.deepEqual(found("'John' said John-like things (John)", 'John', { wholeWord: true }), ['John', 'John', 'John']);
});

test('letters with accents count as letters', () => {
  assert.deepEqual(found('café cafés Zoë', 'café', { wholeWord: true }), ['café']);
  assert.deepEqual(found('Zoë and Zoe', 'Zoë', { wholeWord: true }), ['Zoë']);
});

test('straight and curly apostrophes match each other', () => {
  assert.deepEqual(found("don’t and don't", "don't"), ['don’t', "don't"]);
  assert.deepEqual(found("don’t and don't", 'don’t'), ['don’t', "don't"]);
});

test('spaces in a phrase match any run of spaces, including non-breaking ones', () => {
  assert.deepEqual(found('the old man and the old  man', 'old man'), ['old man', 'old  man']);
});

test('a phrase never matches across a paragraph break', () => {
  assert.deepEqual(found('the old\nman', 'old man'), []);
});

test('regex characters in the term are searched for literally', () => {
  assert.deepEqual(found('Is it (maybe) $5.00? Or $500?', '$5.00'), ['$5.00']);
  assert.deepEqual(found('a+b and ab', 'a+b'), ['a+b']);
});

test('cleanTerm trims punctuation and spaces from a highlight', () => {
  assert.equal(DocumentFind.cleanTerm('  John, '), 'John');
  assert.equal(DocumentFind.cleanTerm('“Hello  there!”'), 'Hello there');
  assert.equal(DocumentFind.cleanTerm('...'), '...');
  assert.equal(DocumentFind.cleanTerm(''), '');
});

test('deleting a word takes one neighbouring space with it', () => {
  const remove = (text, word) => {
    const [m] = DocumentFind.findInText(text, word, { wholeWord: true });
    const span = DocumentFind.deletionSpan(text, m.start, m.end);
    return text.slice(0, span.start) + text.slice(span.end);
  };
  assert.equal(remove('a very good day', 'very'), 'a good day');
  assert.equal(remove('it was very, very good', 'very'), 'it was, very good');
  assert.equal(remove('Very good.', 'Very'), 'good.');
  assert.equal(remove('so good very', 'very'), 'so good');
  assert.equal(remove('(very good)', 'very'), '(good)');
});

test('deleting every match never removes the same space twice', () => {
  const text = 'John John John met';
  const matches = DocumentFind.findInText(text, 'John', { wholeWord: true });
  let result = text;
  DocumentFind.editSpans(text, matches, '').forEach(span => {
    result = result.slice(0, span.start) + result.slice(span.end);
  });
  assert.equal(result, 'met');
});

test('replacement spans come back last first so earlier offsets stay valid', () => {
  const text = 'a John b John c';
  const matches = DocumentFind.findInText(text, 'John');
  let result = text;
  DocumentFind.editSpans(text, matches, 'Jim').forEach(span => {
    result = result.slice(0, span.start) + 'Jim' + result.slice(span.end);
  });
  assert.equal(result, 'a Jim b Jim c');
});

test('snippet shows the match in its sentence without crossing paragraphs', () => {
  const text = 'First paragraph.\nOnce upon a time there was a knight named John who lived in a castle by the sea.\nNext.';
  const [m] = DocumentFind.findInText(text, 'John');
  const s = DocumentFind.snippet(text, m.start, m.end, 20);
  assert.equal(s.match, 'John');
  assert.ok(s.before.startsWith('…'), s.before);
  assert.ok(s.after.endsWith('…'), s.after);
  assert.ok(!s.before.includes('\n') && !s.after.includes('\n'));
  assert.ok(s.before.endsWith('named '));
});

test('finding is fast on a long document', () => {
  const text = ('It was a dark and stormy night; John’s horse was restless. '.repeat(20) + '\n').repeat(1000);
  const started = Date.now();
  const matches = DocumentFind.findInText(text, 'John', { wholeWord: true });
  assert.equal(matches.length, 20000);
  assert.ok(Date.now() - started < 1000, 'took ' + (Date.now() - started) + 'ms');
});

test('a lowercase replacement takes the capitals of what it replaces', () => {
  const swap = (text, term, replacement) => {
    const [m] = DocumentFind.findInText(text, term, { wholeWord: true });
    return DocumentFind.matchCapitals(text, m.start, m.end, replacement);
  };

  assert.equal(swap('She walked home.', 'walked', 'strode'), 'strode');
  assert.equal(swap('Walked all night.', 'walked', 'strode'), 'Strode');
  assert.equal(swap('It was late. Walked all night.', 'walked', 'strode'), 'Strode');
  assert.equal(swap('First line\nWalked all night.', 'walked', 'strode'), 'Strode');
  assert.equal(swap('He said, “Walked all night.”', 'walked', 'strode'), 'Strode');
  assert.equal(swap('I SAID I WALKED HOME', 'walked', 'strode'), 'STRODE');
});

test('names and acronyms in a sentence do not capitalise their replacement', () => {
  const swap = (text, term, replacement) => {
    const [m] = DocumentFind.findInText(text, term, { wholeWord: true });
    return DocumentFind.matchCapitals(text, m.start, m.end, replacement);
  };

  assert.equal(swap('Then John left.', 'John', 'the captain'), 'the captain');
  assert.equal(swap('John left.', 'John', 'the captain'), 'The captain');
  assert.equal(swap('We called NASA today.', 'NASA', 'the agency'), 'the agency');
  // A replacement with capitals of its own is used as typed
  assert.equal(swap('he left. he came back.', 'he', 'Marcus'), 'Marcus');
  assert.equal(swap('WALKED HOME', 'walked', 'McStride'), 'McStride');
  assert.equal(swap('Walked home', 'walked', ''), '');
});

test('finding any of several forms returns them in document order without overlaps', () => {
  const text = 'He ran. She runs, and running is what runners do. Run!';
  const matches = DocumentFind.findAnyInText(text, ['run', 'ran', 'runs', 'running'], { wholeWord: true });
  assert.deepEqual(matches.map(m => text.slice(m.start, m.end)), ['ran', 'runs', 'running', 'Run']);

  // Without whole words, "run" is inside "running": the longer match is the one kept
  const loose = DocumentFind.findAnyInText('running', ['run', 'running'], {});
  assert.deepEqual(loose.map(m => 'running'.slice(m.start, m.end)), ['running']);
});
