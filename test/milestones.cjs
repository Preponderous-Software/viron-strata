// The arcade milestones the browser page announces (web/shell.html): each at its
// moment, not before, and once. Runs the page's own block under Node.
'use strict';
const assert = require('assert');
const fs = require('fs');
const path = require('path');

const page = fs.readFileSync(path.join(__dirname, '..', 'web', 'shell.html'), 'utf8');
const block = page.split('// BEGIN milestones')[1].split('// END milestones')[0];

const sent = [];
const window = { dispatchEvent: (e) => sent.push(e.detail) };
class CustomEvent { constructor(type, init) { assert.strictEqual(type, 'arcade:reached'); this.detail = init.detail; } }
const { milestones, reached } = new Function('window', 'CustomEvent', block + '; return { milestones, reached };')(window, CustomEvent);

const live = { mode: 'live', state: 'live', poll: 3, pick: null };
milestones(live, 'public');  // the world the page opens on
milestones({ ...live, state: 'connecting', poll: 0 }, 'live');
milestones({ mode: 'demo', state: 'live', poll: 3, pick: null }, 'demo');  // also the fallback
assert.deepStrictEqual(sent, []);
milestones({ ...live, pick: { grid: 0 } }, 'public');
assert.deepStrictEqual(sent.splice(0), ['picked-cell']);
milestones(live, 'live');
assert.deepStrictEqual(sent.splice(0), ['watched-own-viron']);
milestones({ ...live, pick: { grid: 1 } }, 'live');
assert.deepStrictEqual(sent, []);
reached('chose-demo');
reached('chose-demo');
assert.deepStrictEqual(sent, ['chose-demo']);

console.log('ok   arcade milestones');
