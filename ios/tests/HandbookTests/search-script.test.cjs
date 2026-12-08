// Tests the shipped host-side script, not a retyped copy of its expression.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const source = fs.readFileSync(path.join(__dirname, '../../OpenCommander/CommanderHandbook.swift'), 'utf8');
const script = source.split('static let searchScript = #"""')[1].split('"""#')[0];
assert.doesNotThrow(() => new Function('needle', 'backwards', 'advance', script));
const expressionLine = script.split('\n').find(line => line.includes('const expression ='));
const expression = new Function('needle', expressionLine + 'return expression;');
for (const [query, negative] of [['a.b', 'axb'], ['[x]', 'x'], ['a\\b', 'ab'], ['.*', 'anything'], ['a+b?', 'aaab'], ['(x)$', 'x']]) {
  assert.equal(expression(query).test(query), true, query + ' matches literally');
  assert.equal(expression(query).test(negative), false, query + ' cannot become regex code');
}
for (const query of ['Rückgängig', '東京', 'Grüsse', '\u{1F4C1}', '<script>', '";throw 1;//']) {
  assert.equal(expression(query).test(query), true, 'Unicode and markup remain text');
}
assert.equal(expression('rückgängig').test('Rückgängig'), true, 'case-insensitive default');
assert(!script.includes('innerHTML') && !script.includes('eval(') && !script.includes('fetch('));
console.log('PASS shipped handbook search syntax, literal metacharacters/Unicode, case-insensitive default and text-node-only highlighting');

const heading = textContent => {
  const active = new Set();
  return {
    textContent,
    classList: { remove: value => active.delete(value), add: value => active.add(value) },
    scrollIntoView() { this.visits = (this.visits || 0) + 1; },
    isCurrent: () => active.has('commander-current-hit')
  };
};
const chapter = (id, innerText, title) => ({ id, innerText, querySelector: selector => {
  assert.equal(selector, 'h2');
  return title;
} });
const first = heading('Übertragungen'), second = heading('Fortsetzen'), unrelated = heading('Fenster');
const chapters = [
  chapter('transfers', 'Übertragungen\nIm Auftragsfenster kannst du eine Datei pausieren.', first),
  chapter('resume', 'Pausieren und später die ausstehenden Übertragungen fortsetzen.', second),
  chapter('window', 'Schaltfläche für Übertragungen öffnen.', unrelated)
];
const createElement = tag => ({
  tag,
  children: [],
  append(...children) { this.children.push(...children); },
  replaceChildren() { this.children = []; },
  scrollIntoView() { this.visits = (this.visits || 0) + 1; }
});
const results = createElement('ol');
const window = {};
const document = {
  body: {},
  createElement,
  getElementById: id => {
    assert.equal(id, 'handbook-search-results');
    return results;
  },
  createTreeWalker: () => ({ nextNode: () => false }),
  querySelectorAll: selector => selector === 'section[id]' ? chapters : []
};
const search = new Function('window', 'document', 'NodeFilter', 'needle', 'backwards', 'advance', script);
const run = (needle, backwards = false, advance = false) =>
  search(window, document, { SHOW_TEXT: 4 }, needle, backwards, advance);
assert.deepEqual(run('  pausieren UBERTRAGUNGEN '), { count: 2, index: 0 });
assert.equal(first.isCurrent(), true);
assert.equal(results.visits, 1);
assert.equal(results.hidden, false);
assert.deepEqual(results.children.map(row => row.children[0].href), ['#transfers', '#resume']);
assert.equal(results.children[0].children[0].textContent, 'Übertragungen');
assert.match(results.children[0].children[1].textContent, /Datei pausieren/);
assert.deepEqual(run('  pausieren UBERTRAGUNGEN ', true, true), { count: 2, index: 1 });
assert.equal(first.isCurrent(), false);
assert.equal(second.isCurrent(), true);
assert.equal(second.visits, 1);
assert.equal(unrelated.isCurrent(), false);
assert.deepEqual(run('ubertragungen neu'), { count: 0, index: 0 });
assert.equal(second.isCurrent(), false);
assert.equal(results.hidden, true);
assert.equal(results.children.length, 0);
assert.deepEqual(run(''), { count: 0, index: 0 });
console.log('PASS accent-insensitive chapter results with excerpts, previous-hit navigation and clearing');
