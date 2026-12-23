// Tests for the document checks behind Wordsmith's "This document" view
// (app/assets/javascripts/document_checks.js). Run with:
//
//   node --test test/javascript/document_checks_test.js
//
// CI runs it through test/controllers/document_editor_wordsmith_test.rb.
const test = require('node:test');
const assert = require('node:assert/strict');
const DocumentChecks = require('../../app/assets/javascripts/document_checks.js');

const group = (result, id) => result.groups.find(g => g.id === id).items;
const item = (result, id, word) => group(result, id).find(i => i.word === word);
const textsOf = (text, result, key) => result.spans[key].map(s => text.slice(s.start, s.end));

test('tokenize splits words, drops possessives and notices sentence starts', () => {
  const tokens = DocumentChecks.tokenize('"Hello," said John\'s dog. Don\'t run!\nThe end');
  assert.deepEqual(tokens.map(t => t.word), ['hello', 'said', 'john', 'dog', "don't", 'run', 'the', 'end']);
  assert.deepEqual(tokens.filter(t => t.opensSentence).map(t => t.word), ['hello', "don't", 'the']);
  assert.deepEqual(tokens.filter(t => t.capital).map(t => t.word), ['hello', 'john', "don't", 'the']);
});

test('forms of a word are counted together', () => {
  const known = words => w => words.includes(w);
  assert.equal(DocumentChecks.baseOf('glanced', known(['glance'])), 'glance');
  assert.equal(DocumentChecks.baseOf('glancing', known(['glance'])), 'glance');
  assert.equal(DocumentChecks.baseOf('glances', known([])), 'glance');
  assert.equal(DocumentChecks.baseOf('walked', known([])), 'walk');
  assert.equal(DocumentChecks.baseOf('running', known([])), 'run');
  assert.equal(DocumentChecks.baseOf('hoping', known(['hope', 'hop'])), 'hope');
  assert.equal(DocumentChecks.baseOf('hopping', known(['hope', 'hop'])), 'hop');
  assert.equal(DocumentChecks.baseOf('cities', known([])), 'city');
  assert.equal(DocumentChecks.baseOf('ran', known([])), 'run');
  assert.equal(DocumentChecks.baseOf('watches', known([])), 'watch');
  // Not everything that ends like a suffix is one
  assert.equal(DocumentChecks.baseOf('thing', known([])), 'thing');
  assert.equal(DocumentChecks.baseOf('glass', known([])), 'glass');
  assert.equal(DocumentChecks.baseOf('red', known([])), 'red');
  assert.equal(DocumentChecks.baseOf('falling', known([])), 'fall');
});

test('words that come back within a few sentences are close together', () => {
  const text = 'She glanced at the door. He glanced back, and then she was glancing away again.\n' +
    'Much later, after a very long stretch of other writing that goes on and on about nothing in particular at all, ' +
    'filled with plenty of different vocabulary to pad the distance between one place and another far-off place, ' +
    'somebody finally glanced up.';
  const result = DocumentChecks.repeatedWords(text);

  const glanced = item(result, 'close', 'glanced');
  assert.ok(glanced, JSON.stringify(group(result, 'close')));
  assert.equal(glanced.count, 3);
  assert.deepEqual(textsOf(text, result, glanced.key), ['glanced', 'glanced', 'glancing']);

  // "place" repeats nearby too; everyday words such as "she" and "the" never count
  assert.ok(item(result, 'close', 'place'));
  assert.ok(!item(result, 'close', 'she'));
  assert.ok(!item(result, 'close', 'the'));
});

test('the most used words count every use', () => {
  const text = ('The storm rolled in. ' + 'Filler sentence number one goes here now. '.repeat(3) + '\n').repeat(4);
  const result = DocumentChecks.repeatedWords(text);
  const storm = item(result, 'most', 'storm');
  assert.equal(storm.count, 4);
  assert.equal(result.spans[storm.key].length, 4);
  assert.ok(!item(result, 'most', 'the'));
});

test('names are left out, whether they are the writer\'s pages or just always capitalised', () => {
  const text = 'Then Marcus drew his sword. The sword felt heavy, and Marcus let the sword drop while Alia watched. Alia said Alia would go.';
  const result = DocumentChecks.repeatedWords(text, { ignore: { alia: true } });
  assert.ok(item(result, 'close', 'sword'));
  assert.ok(!item(result, 'close', 'marcus'));
  assert.ok(!item(result, 'close', 'alia'));
  assert.ok(!item(result, 'most', 'marcus'));
});

test('a word that only opens sentences with a capital is still an ordinary word', () => {
  const text = 'Rain fell. Rain kept falling. Rain soaked everything.';
  const result = DocumentChecks.repeatedWords(text);
  assert.equal(item(result, 'close', 'rain').count, 3);
});

test('checking a novel-length document is fast', () => {
  const text = ('It was a dark and stormy night; the knight’s horse was restless and the rain fell hard. '.repeat(20) + '\n').repeat(250);
  const started = Date.now();
  const result = DocumentChecks.repeatedWords(text.replace(/’/g, "'"));
  assert.ok(result.words > 80000, String(result.words));
  assert.ok(Date.now() - started < 1500, 'took ' + (Date.now() - started) + 'ms');
});

test('words to watch lists the fillers and hedges a document uses', () => {
  const text = 'She was very tired. Very, very tired, and she just began to cry. It was sort of sad.';
  const result = DocumentChecks.wordsToWatch(text);

  assert.deepEqual(result.groups.map(g => g.id), ['fillers', 'hedges', 'mine']);
  assert.deepEqual(group(result, 'fillers').map(i => [i.word, i.count]), [['very', 3], ['just', 1]]);
  assert.deepEqual(group(result, 'hedges').map(i => i.word).sort(), ['began to', 'sort of']);
  assert.deepEqual(textsOf(text, result, 'fillers:very'), ['very', 'Very', 'very']);
  assert.equal(result.overview.length, 6);
});

test('the writer\'s own words to watch are always listed, and never listed twice', () => {
  const text = 'He nodded. She nodded back, really slowly.';
  const result = DocumentChecks.wordsToWatch(text, { mine: ['nodded', 'really', 'shrugged'] });

  assert.deepEqual(group(result, 'mine').map(i => [i.word, i.count]), [['nodded', 2], ['really', 1], ['shrugged', 0]]);
  assert.deepEqual(group(result, 'fillers'), []);
});

test('a list that is switched off is not searched or highlighted', () => {
  const text = 'She was very tired and almost asleep.';
  const result = DocumentChecks.wordsToWatch(text, { hidden: { fillers: true } });

  assert.deepEqual(group(result, 'fillers'), []);
  assert.equal(result.groups[0].hidden, true);
  assert.equal(result.overview.length, 1);
});

test('mentions finds the writer\'s pages by name, longest name first', () => {
  const pages = [
    { id: 'Character-1', name: 'Mara' },
    { id: 'Character-2', name: 'Mara Voss' },
    { id: 'Location-3', name: 'Aldermoor' },
    { id: 'Character-4', name: 'Hope' },
    { id: 'Item-5', name: 'Al' },
    { id: 'Group-6', name: 'The Order' }
  ];
  const text = 'Mara Voss rode for Aldermoor. Mara\'s horse was slow, but there was hope yet.\nAl said The Order was watching Maraville.';
  const result = DocumentChecks.mentions(text, DocumentChecks.mentionIndex(pages), { 'Location-3': true });

  assert.deepEqual(group(result, 'unlinked').map(i => [i.key, i.word, i.count]),
    [['Character-1', 'Mara', 1], ['Character-2', 'Mara Voss', 1], ['Group-6', 'The Order', 1]]);
  assert.deepEqual(group(result, 'linked').map(i => [i.key, i.count]), [['Location-3', 1]]);
  assert.deepEqual(textsOf(text, result, 'Character-1'), ['Mara']);
  assert.deepEqual(textsOf(text, result, 'Character-2'), ['Mara Voss']);
  // Not "hope" in lowercase, not the two-letter "Al", not "Mara" inside "Maraville"
  assert.ok(!result.spans['Character-4'] && !result.spans['Item-5']);
  assert.equal(result.overview.length, 3);
});

test('pages that share a name are both mentioned, and odd names are safe', () => {
  const pages = [{ id: 'Character-1', name: 'Ash' }, { id: 'Location-2', name: 'Ash' }, { id: 'Item-3', name: 'constructor' }, { id: 'Item-4', name: '' }];
  const result = DocumentChecks.mentions('Ash walked to Ash. The constructor toString was there.', DocumentChecks.mentionIndex(pages));
  assert.deepEqual(group(result, 'unlinked').map(i => [i.key, i.count]), [['Character-1', 2], ['Location-2', 2], ['Item-3', 1]]);
});

test('checking mentions against thousands of pages is fast', () => {
  const pages = [];
  for (let i = 0; i < 5000; i++) pages.push({ id: 'Character-' + i, name: 'Name' + i + ' Surname' });
  pages.push({ id: 'Character-x', name: 'John' });
  const text = ('It was a dark and stormy night; John\'s horse was restless. '.repeat(20) + '\n').repeat(400);
  const started = Date.now();
  const result = DocumentChecks.mentions(text, DocumentChecks.mentionIndex(pages));
  assert.equal(group(result, 'unlinked')[0].count, 8000);
  assert.ok(Date.now() - started < 1500, 'took ' + (Date.now() - started) + 'ms');
});

test('words that are also JavaScript property names are counted like any other', () => {
  const text = 'The constructor met the constructor. A prototype of the prototype, toString and hasOwnProperty.';
  const result = DocumentChecks.repeatedWords(text, { ignore: { __proto__: null } });
  assert.equal(item(result, 'close', 'constructor').count, 2);
  assert.equal(item(result, 'close', 'prototype').count, 2);
  assert.doesNotThrow(() => DocumentChecks.wordsToWatch(text, { mine: ['constructor', '__proto__'] }));
});

const SOUNDS = {
  the: { syllables: 1, stress: '0', rhyme: 'AH', near: 'AH' },
  river: { syllables: 2, stress: '10', rhyme: 'IH V ER', near: 'IH fric ER' },
  runs: { syllables: 1, stress: '1', rhyme: 'AH N Z', near: 'AH nas fric' },
  beneath: { syllables: 2, stress: '01', rhyme: 'IY TH', near: 'IY fric' },
  stone: { syllables: 1, stress: '1', rhyme: 'OW N', near: 'OW nas' },
  and: { syllables: 1, stress: '1', rhyme: 'AE N D', near: 'AE nas stop' },
  carries: { syllables: 2, stress: '10', rhyme: 'EH R IY Z', near: 'EH liq IY fric' },
  what: { syllables: 1, stress: '1', rhyme: 'AH T', near: 'AH stop' },
  night: { syllables: 1, stress: '1', rhyme: 'AY T', near: 'AY stop' },
  has: { syllables: 1, stress: '1', rhyme: 'AE Z', near: 'AE fric' },
  known: { syllables: 1, stress: '1', rhyme: 'OW N', near: 'OW nas' },
  a: { syllables: 1, stress: '0', rhyme: 'AH', near: 'AH' },
  lantern: { syllables: 2, stress: '10', rhyme: 'AE N T ER N', near: 'AE nas stop ER nas' },
  in: { syllables: 1, stress: '1', rhyme: 'IH N', near: 'IH nas' },
  rain: { syllables: 1, stress: '1', rhyme: 'EY N', near: 'EY nas' },
  home: { syllables: 1, stress: '1', rhyme: 'OW M', near: 'OW nas' },
  back: { syllables: 1, stress: '1', rhyme: 'AE K', near: 'AE stop' }
};

test('verse counts syllables, marks stress and letters the rhyme scheme', () => {
  const text = 'The river runs beneath the stone\nAnd carries what the night has known\nA lantern in the rain\n\nThe river runs back home';
  const result = DocumentChecks.verse(text, SOUNDS);

  assert.deepEqual(result.lines.map(l => l.syllables), [8, 8, 6, 6]);
  assert.deepEqual(result.lines.map(l => l.letter), ['A', 'A', 'B', 'A']);
  assert.deepEqual(result.lines.map(l => l.near), [false, false, false, true], '"home" is a near rhyme for "stone"');
  assert.deepEqual(result.lines.map(l => l.tint), [0, 0, null, 0]);
  assert.deepEqual(result.lines[0].stress, ['0', '10', '1', '01', '0', '1']);
  assert.deepEqual(result.spans.map(s => text.slice(s.start, s.end)), ['stone', 'known', 'rain', 'home']);
  assert.equal(result.tints.length, 6);
  assert.deepEqual(result.tints[0].map(s => text.slice(s.start, s.end)), ['stone', 'known', 'home']);
  assert.ok(result.lines.every(l => !l.estimated));
});

test('verse estimates words the dictionary does not know, and says so', () => {
  const result = DocumentChecks.verse('Aldermoor in the rain\nThe towers of Aldermoor', SOUNDS);
  assert.equal(result.lines[0].estimated, true);
  assert.equal(result.lines[0].syllables, 6);
  assert.deepEqual(result.lines[0].stress[0], '???');
  // The same unknown word at two line ends still counts as a rhyme
  assert.deepEqual(DocumentChecks.verse('to Aldermoor\nfrom Aldermoor', SOUNDS).lines.map(l => l.letter), ['A', 'A']);

  assert.deepEqual(['the', 'lantern', 'queue', 'make', 'jumped', 'wanted', 'Aldermoor', 'syllable'].map(DocumentChecks.estimateSyllables),
    [1, 2, 2, 1, 1, 2, 3, 3]);
});

test('verse can be limited to part of the text, and asks only for the words it needs', () => {
  const text = 'A long chapter of prose.\nThe river runs\nBeneath the stone\nMore prose after.';
  const from = text.indexOf('The river');
  const to = text.indexOf('More prose') - 1;

  assert.deepEqual(DocumentChecks.verse(text, SOUNDS, { from, to }).lines.map(l => l.text), ['The river runs', 'Beneath the stone']);
  assert.deepEqual(DocumentChecks.verseWords(text, { from, to }).sort(), ['beneath', 'river', 'runs', 'stone', 'the']);
});
